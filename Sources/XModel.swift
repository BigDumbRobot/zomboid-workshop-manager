// Reads Project Zomboid's text DirectX (.X) files: skeletons, skinned meshes and animations.
// Only data files from the player's own install are read; nothing from the game is bundled.

import Foundation
import simd

// MARK: parser

final class XNode {
  let type: String, name: String
  var values: [String] = []
  var children: [XNode] = []
  init(_ type: String, _ name: String) { self.type = type; self.name = name }
  func child(_ t: String) -> XNode? { children.first { $0.type == t } }
  func all(_ t: String) -> [XNode] { children.filter { $0.type == t } }
}

enum XFile {
  private static var cache: [URL: XNode] = [:]
  private static let lock = NSLock()

  static func load(_ url: URL) -> XNode? {
    lock.lock(); if let n = cache[url] { lock.unlock(); return n }; lock.unlock()
    guard let data = try? Data(contentsOf: url), data.starts(with: Array("xof ".utf8)),
          data.count > 12, String(decoding: data[8..<11], as: UTF8.self) == "txt" else { return nil }
    let node = parse(tokens(data))
    lock.lock(); cache[url] = node; lock.unlock()
    return node
  }

  static func tokens(_ data: Data) -> [String] {
    var out: [String] = []
    out.reserveCapacity(data.count / 6)
    data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
      let b = raw.bindMemory(to: UInt8.self)
      var i = (b.firstIndex(of: 10) ?? 0) + 1  // skip the "xof 0303txt 0032" line
      var start = -1
      func flush(_ end: Int) {
        if start >= 0 { out.append(String(decoding: UnsafeBufferPointer(rebasing: b[start..<end]), as: UTF8.self)); start = -1 }
      }
      while i < b.count {
        let c = b[i]
        switch c {
        case 34:  // "string"
          flush(i)
          var j = i + 1
          while j < b.count && b[j] != 34 { j += 1 }
          out.append("\"" + String(decoding: UnsafeBufferPointer(rebasing: b[(i + 1)..<min(j, b.count)]), as: UTF8.self))
          i = j
        case 123: flush(i); out.append("{")
        case 125: flush(i); out.append("}")
        case 59, 44, 32, 9, 10, 13: flush(i)
        case 60:  // <guid>
          flush(i)
          while i < b.count && b[i] != 62 { i += 1 }
        default: if start < 0 { start = i }
        }
        i += 1
      }
      flush(b.count)
    }
    return out
  }

  static func parse(_ t: [String]) -> XNode {
    var p = 0
    func isIdent(_ s: String) -> Bool { guard let f = s.utf8.first else { return false }; return (f >= 65 && f <= 90) || (f >= 97 && f <= 122) || f == 95 }
    func block(_ node: XNode) {
      while p < t.count {
        let s = t[p]
        if s == "}" { p += 1; return }
        if s == "{" {  // reference: { Name }
          if p + 2 < t.count, t[p + 2] == "}" { node.children.append(XNode("ref", t[p + 1])); p += 3 } else { p += 1 }
          continue
        }
        if isIdent(s), p + 1 < t.count {
          if s == "template" { while p < t.count && t[p] != "}" { p += 1 }; p += 1; continue }
          var name = ""
          if t[p + 1] == "{" { p += 2 } else if p + 2 < t.count, t[p + 2] == "{" { name = t[p + 1]; p += 3 } else { node.values.append(s); p += 1; continue }
          let c = XNode(s, name)
          block(c)
          node.children.append(c)
          continue
        }
        node.values.append(s); p += 1
      }
    }
    let root = XNode("root", "")
    block(root)
    return root
  }
}

// MARK: model data

/// .X matrices are row-vector; reading the rows as simd columns gives the column-vector form.
func xMatrix(_ v: [String], _ at: Int) -> simd_float4x4 {
  guard v.count >= at + 16 else { return matrix_identity_float4x4 }
  let f = (0..<16).map { Float(v[at + $0]) ?? 0 }
  return simd_float4x4(columns: (SIMD4(f[0], f[1], f[2], f[3]), SIMD4(f[4], f[5], f[6], f[7]),
                                 SIMD4(f[8], f[9], f[10], f[11]), SIMD4(f[12], f[13], f[14], f[15])))
}

struct Skeleton {
  struct Bone { var name: String; var parent: Int; var bind: simd_float4x4 }
  var bones: [Bone] = []
  var index: [String: Int] = [:]

  init(_ root: XNode) {
    func walk(_ n: XNode, _ parent: Int) {
      for f in n.all("Frame") {
        let m = f.child("FrameTransformMatrix").map { xMatrix($0.values, 0) } ?? matrix_identity_float4x4
        bones.append(Bone(name: f.name, parent: parent, bind: m))
        index[f.name] = bones.count - 1
        walk(f, bones.count - 1)
      }
    }
    walk(root, -1)
  }

  /// Rest pose, every bone in model space.
  func bindPose() -> [simd_float4x4] {
    var g: [simd_float4x4] = []
    for b in bones { g.append(b.parent >= 0 ? g[b.parent] * b.bind : b.bind) }
    return g
  }
}

struct MeshData {
  struct SkinGroup { var bone: String; var vertices: [Int]; var weights: [Float]; var offset: simd_float4x4 }
  var positions: [SIMD3<Float>] = []
  var normals: [SIMD3<Float>] = []
  var uvs: [SIMD2<Float>] = []
  var triangles: [UInt32] = []
  var skin: [SkinGroup] = []
  var frame = matrix_identity_float4x4   // the mesh frame's place in the model
  var texture = ""

  /// Every mesh in a file, with its frame's transform.
  static func all(in root: XNode) -> [MeshData] {
    var out: [MeshData] = []
    func walk(_ n: XNode, _ m: simd_float4x4) {
      var here = m
      if n.type == "Frame", let t = n.child("FrameTransformMatrix") { here = m * xMatrix(t.values, 0) }
      for c in n.children {
        if c.type == "Mesh" { var d = MeshData(c); d.frame = here; out.append(d) } else if c.type == "Frame" || c.type == "root" { walk(c, here) }
      }
    }
    walk(root, matrix_identity_float4x4)
    return out
  }

  init(_ m: XNode) {
    let v = m.values
    var p = 0
    func int() -> Int { defer { p += 1 }; return p < v.count ? Int(v[p]) ?? 0 : 0 }
    func flt() -> Float { defer { p += 1 }; return p < v.count ? Float(v[p]) ?? 0 : 0 }
    let nv = int()
    positions.reserveCapacity(nv)
    for _ in 0..<nv { positions.append(SIMD3(flt(), flt(), flt())) }
    let nf = int()
    for _ in 0..<nf {
      let k = int()
      let idx = (0..<k).map { _ in UInt32(max(0, int())) }
      if k >= 3 { for j in 1..<(k - 1) { triangles += [idx[0], idx[j], idx[j + 1]] } }
    }
    triangles = triangles.filter { Int($0) < nv }.count == triangles.count ? triangles : []
    if let n = m.child("MeshNormals"), let c = Int(n.values.first ?? ""), c == nv, n.values.count >= 1 + c * 3 {
      for i in 0..<c {
        normals.append(SIMD3(Float(n.values[1 + i * 3]) ?? 0, Float(n.values[2 + i * 3]) ?? 0, Float(n.values[3 + i * 3]) ?? 0))
      }
    }
    if let t = m.child("MeshTextureCoords"), let c = Int(t.values.first ?? ""), t.values.count >= 1 + c * 2 {
      for i in 0..<c { uvs.append(SIMD2(Float(t.values[1 + i * 2]) ?? 0, Float(t.values[2 + i * 2]) ?? 0)) }
    }
    if uvs.count != nv { uvs = Array(repeating: .zero, count: nv) }
    for s in m.all("SkinWeights") {
      let v = s.values
      guard v.count > 2, let n = Int(v[1]), v.count >= 2 + 2 * n + 16 else { continue }
      skin.append(SkinGroup(
        bone: String(v[0].dropFirst()),
        vertices: (0..<n).map { Int(v[2 + $0]) ?? 0 }.map { min(max($0, 0), nv - 1) },
        weights: (0..<n).map { Float(v[2 + n + $0]) ?? 0 },
        offset: xMatrix(v, 2 + 2 * n)))
    }
    if let tf = m.child("MeshMaterialList")?.child("Material")?.child("TextureFilename") {
      texture = String((tf.values.first ?? "").dropFirst())
    }
  }

  /// Skinned positions and normals for a pose (bone name → model-space matrix).
  func skinned(_ pose: [String: simd_float4x4]) -> (positions: [SIMD3<Float>], normals: [SIMD3<Float>]) {
    if skin.isEmpty {
      return (positions.map { let v = frame * SIMD4($0, 1); return SIMD3(v.x, v.y, v.z) }, smoothNormals(positions))
    }
    var p = [SIMD3<Float>](repeating: .zero, count: positions.count)
    var n = p
    var wsum = [Float](repeating: 0, count: positions.count)
    for g in skin {
      guard let bone = pose[g.bone] else { continue }
      let k = bone * g.offset
      for (i, vi) in g.vertices.enumerated() {
        let w = g.weights[i]
        let v = k * SIMD4(positions[vi], 1)
        p[vi] += w * SIMD3(v.x, v.y, v.z)
        if !normals.isEmpty { let q = k * SIMD4(normals[vi], 0); n[vi] += w * SIMD3(q.x, q.y, q.z) }
        wsum[vi] += w
      }
    }
    for i in p.indices where wsum[i] == 0 {
      let v = frame * SIMD4(positions[i], 1); p[i] = SIMD3(v.x, v.y, v.z)
    }
    if normals.isEmpty { return (p, smoothNormals(p)) }
    return (p, n.map { simd_length($0) > 0 ? simd_normalize($0) : SIMD3(0, 1, 0) })
  }

  func smoothNormals(_ p: [SIMD3<Float>]) -> [SIMD3<Float>] {
    var n = [SIMD3<Float>](repeating: .zero, count: p.count)
    var i = 0
    while i + 2 < triangles.count {
      let a = Int(triangles[i]), b = Int(triangles[i + 1]), c = Int(triangles[i + 2])
      let f = simd_cross(p[b] - p[a], p[c] - p[a])
      n[a] += f; n[b] += f; n[c] += f
      i += 3
    }
    return n.map { simd_length($0) > 0 ? simd_normalize($0) : SIMD3(0, 1, 0) }
  }
}

// MARK: animation

struct AnimClip {
  struct Track {
    var rotation: [(Float, simd_quatf)] = []
    var scale: [(Float, SIMD3<Float>)] = []
    var translation: [(Float, SIMD3<Float>)] = []
  }
  var tracks: [String: Track] = [:]
  var length: Float = 0

  init(_ root: XNode) {
    let tps = Float(root.child("AnimTicksPerSecond")?.values.first ?? "") ?? 4800
    guard let set = root.child("AnimationSet") else { return }
    for a in set.all("Animation") {
      guard let bone = a.child("ref")?.name else { continue }
      var tr = Track()
      for k in a.all("AnimationKey") {
        let v = k.values
        guard v.count > 2, let type = Int(v[0]), let n = Int(v[1]) else { continue }
        var p = 2
        for _ in 0..<n {
          guard p + 1 < v.count, let tick = Float(v[p]), let c = Int(v[p + 1]), p + 2 + c <= v.count else { break }
          let f = (0..<c).map { Float(v[p + 2 + $0]) ?? 0 }
          p += 2 + c
          let time = tick / tps
          length = max(length, time)
          switch type {
          case 0 where c == 4: tr.rotation.append((time, simd_quatf(ix: -f[1], iy: -f[2], iz: -f[3], r: f[0])))  // stored conjugated
          case 1 where c == 3: tr.scale.append((time, SIMD3(f[0], f[1], f[2])))
          case 2 where c == 3: tr.translation.append((time, SIMD3(f[0], f[1], f[2])))
          default: break
          }
        }
      }
      tracks[bone] = tr
    }
  }

  private func sample<T>(_ keys: [(Float, T)], _ t: Float, _ mix: (T, T, Float) -> T) -> T? {
    guard let first = keys.first else { return nil }
    if t <= first.0 || keys.count == 1 { return first.1 }
    var lo = 0, hi = keys.count - 1
    if t >= keys[hi].0 { return keys[hi].1 }
    while hi - lo > 1 { let mid = (lo + hi) / 2; if keys[mid].0 <= t { lo = mid } else { hi = mid } }
    let a = keys[lo], b = keys[hi]
    return mix(a.1, b.1, (t - a.0) / max(b.0 - a.0, 1e-6))
  }

  /// Model-space matrix per bone name at time `t` (seconds, looped).
  /// `inPlace` holds the root's horizontal position so walks stay on the spot.
  func pose(_ skel: Skeleton, at time: Float, inPlace: Bool) -> [String: simd_float4x4] {
    let t = length > 0 ? time.truncatingRemainder(dividingBy: length) : 0
    var global: [simd_float4x4] = []
    global.reserveCapacity(skel.bones.count)
    var out: [String: simd_float4x4] = [:]
    for b in skel.bones {
      var local = b.bind
      if let tr = tracks[b.name] {
        let r = sample(tr.rotation, t) { simd_slerp($0, $1, $2) } ?? simd_quatf(local)
        let s = sample(tr.scale, t) { simd_mix($0, $1, SIMD3(repeating: $2)) } ?? SIMD3(repeating: 1)
        var tt = sample(tr.translation, t) { simd_mix($0, $1, SIMD3(repeating: $2)) }
          ?? SIMD3(local.columns.3.x, local.columns.3.y, local.columns.3.z)
        if inPlace && b.name == "Bip01", let f = tr.translation.first?.1 { tt.x = f.x; tt.y = f.y }
        var m = simd_float4x4(r)
        m.columns.0 *= s.x; m.columns.1 *= s.y; m.columns.2 *= s.z
        m.columns.3 = SIMD4(tt, 1)
        local = m
      }
      let g = b.parent >= 0 ? global[b.parent] * local : local
      global.append(g)
      out[b.name] = g
    }
    return out
  }
}
