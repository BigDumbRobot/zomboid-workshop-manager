// The GIF maker's scene: characters, props and pictures, lit and drawn with SceneKit,
// and exported as a looping GIF that fits Steam's preview limit.

import AppKit
import ImageIO
import SceneKit
import simd
import UniformTypeIdentifiers

// MARK: scene description

struct RGB: Hashable, Codable {
  var r: Double, g: Double, b: Double
  var ns: NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: 1) }
  init(_ r: Double, _ g: Double, _ b: Double) { self.r = r; self.g = g; self.b = b }
  init(_ c: NSColor) {
    let s = c.usingColorSpace(.sRGB) ?? c
    r = Double(s.redComponent); g = Double(s.greenComponent); b = Double(s.blueComponent)
  }
  static let white = RGB(1, 1, 1)
}

enum ActorKind: String, CaseIterable, Identifiable {
  case man, woman, maleZombie, femaleZombie, animal
  var id: String { rawValue }
  var label: String {
    switch self {
    case .man: return "Player (male)"
    case .woman: return "Player (female)"
    case .maleZombie: return "Zombie (male)"
    case .femaleZombie: return "Zombie (female)"
    case .animal: return "Animal"
    }
  }
  var female: Bool { self == .woman || self == .femaleZombie }
  var human: Bool { self != .animal }
  var zombie: Bool { self == .maleZombie || self == .femaleZombie }
}

struct WornItem: Identifiable, Hashable {
  var id = UUID()
  var item: String          // ClothingItem.name
  var texture = 0           // index into its texture choices
  var tint: RGB?
}

struct Actor: Identifiable, Hashable {
  var id = UUID()
  var name = "Zombie"
  var kind = ActorKind.maleZombie
  var body = "Skinned/MaleBody.x"     // relative to models_X
  var skin = ""                       // relative to textures
  var hair = "Bald"
  var hairColor = RGB(0.35, 0.25, 0.18)
  var beard = "None"
  var clothes: [WornItem] = []
  var clip = ""                       // ClipRef.id
  var speed = 1.0
  var offset = 0.0                    // seconds into the animation
  var inPlace = true
  var x = 0.0, z = 0.0
  var facing = 200.0                  // degrees
  var scale = 1.0

  /// Everything that needs the model rebuilt when it changes.
  var lookKey: [AnyHashable] { [kind, body, skin, hair, hairColor, beard, clothes, clip] }
}

struct Prop: Identifiable, Hashable {
  enum Source: Hashable { case image(URL), file(URL), game(String) }
  var id = UUID()
  var name: String
  var source: Source
  var x = 0.6, y = 0.0, z = 0.6
  var facing = 0.0                    // degrees around the vertical axis
  var tilt = 0.0                      // degrees forward
  var scale = 1.0
  var size = 0.8                      // pictures: height in metres
  var billboard = false               // pictures: always face the camera
  var castsShadow = true

  var isImage: Bool { if case .image = source { return true }; return false }
}

/// Words drawn over every frame. Position and size are fractions of the picture.
struct TextOverlay: Identifiable, Hashable {
  var id = UUID()
  var text = "Your Mod"
  var x = 0.5, y = 0.12               // centre, from the top-left
  var size = 0.1                      // letter height, as a share of the picture
  var color = RGB.white
  var bold = true
  var outline = true
}

enum Ground: String, CaseIterable, Identifiable {
  case grass, dirt, asphalt, concrete, wood, snow, none
  var id: String { rawValue }
  var label: String { rawValue.capitalized }
  var color: RGB {
    switch self {
    case .grass: return RGB(0.29, 0.34, 0.20)
    case .dirt: return RGB(0.36, 0.29, 0.21)
    case .asphalt: return RGB(0.20, 0.20, 0.21)
    case .concrete: return RGB(0.48, 0.47, 0.44)
    case .wood: return RGB(0.42, 0.29, 0.17)
    case .snow: return RGB(0.86, 0.88, 0.90)
    case .none: return RGB(0, 0, 0)
    }
  }
}

enum Lighting: String, CaseIterable, Identifiable {
  case day, golden, overcast, night, horror
  var id: String { rawValue }
  var label: String {
    switch self {
    case .day: return "Day"
    case .golden: return "Golden hour"
    case .overcast: return "Overcast"
    case .night: return "Night"
    case .horror: return "Blood moon"
    }
  }
  var sun: (RGB, CGFloat) {
    switch self {
    case .day: return (RGB(1, 0.95, 0.86), 950)
    case .golden: return (RGB(1, 0.72, 0.42), 1000)
    case .overcast: return (RGB(0.85, 0.88, 0.92), 450)
    case .night: return (RGB(0.55, 0.65, 0.95), 420)
    case .horror: return (RGB(1, 0.25, 0.18), 800)
    }
  }
  var ambient: (RGB, CGFloat) {
    switch self {
    case .day: return (RGB(0.62, 0.70, 0.82), 380)
    case .golden: return (RGB(0.55, 0.50, 0.65), 330)
    case .overcast: return (RGB(0.75, 0.78, 0.80), 650)
    case .night: return (RGB(0.25, 0.30, 0.50), 220)
    case .horror: return (RGB(0.35, 0.12, 0.15), 260)
    }
  }
  var sky: RGB {
    switch self {
    case .day: return RGB(0.16, 0.17, 0.15)
    case .golden: return RGB(0.20, 0.15, 0.12)
    case .overcast: return RGB(0.22, 0.23, 0.24)
    case .night: return RGB(0.04, 0.05, 0.08)
    case .horror: return RGB(0.10, 0.02, 0.03)
    }
  }
}

struct StageSettings: Hashable {
  var cameraYaw = 45.0          // degrees around the scene
  var elevation = 30.0          // degrees above the ground
  var zoom = 1.1                // half the visible height, in metres
  var lookHeight = 0.85
  var ground = Ground.grass
  var lighting = Lighting.day
  var sunAngle = 35.0           // degrees around the scene
  var shadows = true
  var background: RGB? = nil    // nil = from the lighting

  /// The game's tiles are drawn for one view, so a setting fixes the camera to it.
  var effectiveYaw: Double { setting != nil ? 45 : cameraYaw }
  var effectiveElevation: Double { setting != nil ? 30 : elevation }
  var photo: URL? = nil         // a picture behind everything, instead of the ground
  var setting: Setting? = nil   // a game-tile backdrop (locks the camera to the game's angle)
  var settingSeed = 1
  var photoShadows = true       // characters cast shadows onto the picture
}

// MARK: renderer

final class GifStage: NSObject, SCNSceneRendererDelegate {
  let scene = SCNScene()
  let camera = SCNNode()
  private let sun = SCNNode(), ambient = SCNNode(), ground = SCNNode()
  private let actorRoot = SCNNode(), propRoot = SCNNode()
  private var rigs: [UUID: Rig] = [:]
  private var propNodes: [UUID: (Prop.Source, SCNNode)] = [:]
  private let lock = NSLock()
  private(set) var assets: GameAssets?
  var playing = true
  private var texts: [TextOverlay] = []
  private var spans: [UUID: Span] = [:]
  private var length = 2.0
  /// The scene or timeline changed while paused, so the frame must be posed again.
  private var stale = false
  private var clockStart: TimeInterval?
  private var pausedAt: Double = 0

  override init() {
    super.init()
    scene.rootNode.addChildNode(actorRoot)
    scene.rootNode.addChildNode(propRoot)
    ground.geometry = SCNPlane(width: 60, height: 60)
    ground.eulerAngles.x = -.pi / 2
    ground.name = "ground"
    scene.rootNode.addChildNode(ground)
    sun.light = SCNLight()
    sun.light!.type = .directional
    sun.light!.shadowMode = .deferred
    sun.light!.shadowSampleCount = 8
    sun.light!.shadowRadius = 2
    sun.light!.shadowColor = NSColor(white: 0, alpha: 0.55)
    sun.light!.automaticallyAdjustsShadowProjection = false
    sun.light!.shadowMapSize = CGSize(width: 2048, height: 2048)
    sun.light!.zNear = 1
    sun.light!.zFar = CGFloat(Self.cameraDistance) * 3
    scene.rootNode.addChildNode(sun)
    ambient.light = SCNLight()
    ambient.light!.type = .ambient
    scene.rootNode.addChildNode(ambient)
    camera.camera = SCNCamera()
    camera.camera!.usesOrthographicProjection = true
    camera.camera!.zNear = 1
    camera.camera!.zFar = Double(Self.cameraDistance) * 2
    scene.rootNode.addChildNode(camera)
  }

  func setAssets(_ a: GameAssets?) { assets = a }

  // MARK: apply the description

  // Layers: the camera is orthographic, so sliding something along the view direction
  // doesn't change where it appears or its size, only what it covers. Each layer gets its
  // own depth band in front of the ground. In the shadow pass the "view" is the light,
  // so the same slide runs along the light and shadows stay where they belong.
  static let cameraDistance: Float = 2000
  static let layerSpacing: Float = 40
  static let layerModifier = """
  #pragma arguments
  float layerShift;
  #pragma body
  float4 towardViewer = scn_node.inverseModelViewTransform * float4(0.0, 0.0, 1.0, 0.0);
  _geometry.position.xyz += towardViewer.xyz * layerShift;
  """

  static func setLayer(_ node: SCNNode, shift: Float) {
    node.enumerateHierarchy { n, _ in
      for m in n.geometry?.materials ?? [] {
        var mods = m.shaderModifiers ?? [:]
        if mods[.geometry] == nil { mods[.geometry] = layerModifier; m.shaderModifiers = mods }
        m.setValue(NSNumber(value: shift), forKey: "layerShift")
      }
    }
  }

  /// `order` lists every actor and prop id, front first.
  func apply(actors: [Actor], props: [Prop], order: [UUID] = [], settings s: StageSettings) {
    lock.lock(); defer { lock.unlock() }
    stale = true
    // lights, ground, camera
    let (sc, si) = s.lighting.sun, (ac, ai) = s.lighting.ambient
    sun.light!.color = sc.ns; sun.light!.intensity = si
    sun.light!.castsShadow = s.shadows
    ambient.light!.color = ac.ns; ambient.light!.intensity = ai
    sun.eulerAngles = SCNVector3(-0.95, CGFloat(s.sunAngle * .pi / 180), 0)
    // shadows are drawn from far along the sun, past every layer
    sun.simdPosition = SIMD3(0, Float(s.lookHeight), 0) - sun.simdWorldFront * Self.cameraDistance * 1.5
    sun.light!.orthographicScale = CGFloat(max(3, s.zoom * 2.2))
    let yaw = s.effectiveYaw * .pi / 180, el = s.effectiveElevation * .pi / 180
    let target = SIMD3<Float>(0, Float(s.lookHeight), 0)
    let dir = SIMD3<Float>(Float(sin(yaw) * cos(el)), Float(sin(el)), Float(cos(yaw) * cos(el)))
    camera.simdPosition = target + dir * Self.cameraDistance
    camera.simdLook(at: target)
    camera.camera!.orthographicScale = s.zoom

    var backdrop: Any? = nil
    var backdropTransform = SCNMatrix4Identity
    lastSettings = s
    if let setting = s.setting {
      (backdrop, backdropTransform) = settingImage(setting, s)
    } else if let u = s.photo {
      backdrop = photoCache?.0 == u ? photoCache!.1 : Self.squarePhoto(u).map { photoCache = (u, $0); return $0 }
    }
    // SceneKit can keep showing an old picture when it's swapped for a colour, so clear it first.
    scene.background.contents = nil
    scene.background.contentsTransform = SCNMatrix4Identity
    scene.background.contents = backdrop ?? (s.background ?? s.lighting.sky).ns
    scene.background.contentsTransform = backdropTransform
    let hasBackdrop = s.setting != nil || (s.photo != nil && backdrop != nil)
    let groundKey = hasBackdrop ? "photo" : s.ground.rawValue
    ground.isHidden = hasBackdrop ? !s.photoShadows : s.ground == .none
    if ground.geometry?.firstMaterial?.value(forKey: "ground") as? String != groundKey {
      let m = SCNMaterial()
      if hasBackdrop {
        m.lightingModel = .shadowOnly   // only the characters' shadows show on the picture
      } else {
        m.diffuse.contents = Self.groundTexture(s.ground)
        m.diffuse.wrapS = .repeat; m.diffuse.wrapT = .repeat
        m.diffuse.contentsTransform = SCNMatrix4MakeScale(30, 30, 1)
        m.lightingModel = .lambert
      }
      m.setValue(groundKey, forKey: "ground")
      ground.geometry!.materials = [m]
    }

    // actors
    let ids = Set(actors.map(\.id))
    for (id, r) in rigs where !ids.contains(id) { r.node.removeFromParentNode(); rigs[id] = nil }
    for a in actors {
      if rigs[a.id]?.actor.lookKey != a.lookKey {
        rigs[a.id]?.node.removeFromParentNode()
        if let assets, let r = Rig(a, assets) { rigs[a.id] = r; actorRoot.addChildNode(r.node) } else { rigs[a.id] = nil }
      }
      if let r = rigs[a.id] {
        r.actor = a
        r.node.simdTransform = Self.placement(x: a.x, y: 0, z: a.z, facing: a.facing, tilt: 0, scale: a.scale)
      }
    }

    // props
    let pids = Set(props.map(\.id))
    for (id, p) in propNodes where !pids.contains(id) { p.1.removeFromParentNode(); propNodes[id] = nil }
    for p in props {
      if propNodes[p.id]?.0 != p.source {
        propNodes[p.id]?.1.removeFromParentNode()
        let n = makeProp(p)
        n.name = "prop:\(p.id.uuidString)"
        propNodes[p.id] = (p.source, n)
        propRoot.addChildNode(n)
      }
      guard let n = propNodes[p.id]?.1 else { continue }
      if p.isImage, let plane = n.childNodes.first, let g = plane.geometry as? SCNPlane, let aspect = n.value(forKey: "aspect") as? CGFloat {
        g.height = CGFloat(p.size); g.width = CGFloat(p.size) * aspect
        plane.position = SCNVector3(0, CGFloat(p.size) / 2, 0)
        n.constraints = p.billboard ? [{ let c = SCNBillboardConstraint(); c.freeAxes = .Y; return c }()] : nil
      }
      n.simdTransform = Self.placement(x: p.x, y: p.y, z: p.z, facing: p.facing, tilt: p.tilt, scale: p.scale)
      n.enumerateHierarchy { c, _ in c.castsShadow = p.castsShadow }
    }

    // layers: back of the list nearest the ground
    let ranked = order + actors.map(\.id).filter { !order.contains($0) } + props.map(\.id).filter { !order.contains($0) }
    for (i, id) in ranked.reversed().enumerated() {
      let shift = 1 + Float(i) * Self.layerSpacing
      if let r = rigs[id] { Self.setLayer(r.node, shift: shift) }
      if let n = propNodes[id]?.1 { Self.setLayer(n, shift: shift) }
    }
  }

  private var photoCache: (URL, NSImage)?
  private var lastSettings = StageSettings()

  static let backdropSize = 1024

  // Backdrops are drawn on a background queue (a redraw can take half a second). Until the
  // new one is ready, the last one is scaled to the new zoom so dragging stays smooth.
  private let backdropQueue = DispatchQueue(label: "gif-maker.backdrop", qos: .userInitiated)
  private var backdropRequest = 0
  private var shown: (key: [AnyHashable], zoom: Double, image: CGImage?)?
  private var mapCache: (key: [AnyHashable], map: TileMap)?   // only touched on backdropQueue

  private struct BackdropJob {
    var key: [AnyHashable], setting: Setting, seed: Int, zoom: Double, lookHeight: Float, tint: RGB?
    var right: SIMD3<Float>, up: SIMD3<Float>
  }

  private func backdropJob(_ setting: Setting, _ s: StageSettings) -> BackdropJob {
    let tint: RGB? = {
      switch s.lighting {
      case .day: return nil
      case .golden: return RGB(1, 0.86, 0.7)
      case .overcast: return RGB(0.8, 0.82, 0.86)
      case .night: return RGB(0.32, 0.38, 0.58)
      case .horror: return RGB(0.75, 0.32, 0.3)
      }
    }()
    return BackdropJob(key: [setting, s.settingSeed, s.zoom, s.lookHeight, s.lighting], setting: setting, seed: s.settingSeed,
                       zoom: s.zoom, lookHeight: Float(s.lookHeight), tint: tint, right: camera.simdWorldRight, up: camera.simdWorldUp)
  }

  /// Runs on backdropQueue.
  private func draw(_ j: BackdropJob) -> CGImage? {
    guard let packs = assets?.tiles else { return nil }
    let mk: [AnyHashable] = [j.setting, j.seed]
    var map = mapCache?.key == mk ? mapCache!.map : Backdrop.build(j.setting, seed: j.seed)
    let img = Backdrop.render(&map, packs: packs, size: Self.backdropSize, right: j.right, up: j.up,
                              target: SIMD3(0, j.lookHeight, 0), zoom: j.zoom, tint: j.tint)
    mapCache = (mk, map)
    return img
  }

  /// What to show now for the setting, and a texture transform that scales an older drawing to fit.
  private func settingImage(_ setting: Setting, _ s: StageSettings) -> (CGImage?, SCNMatrix4) {
    let job = backdropJob(setting, s)
    if let shown, shown.key == job.key { return (shown.image, SCNMatrix4Identity) }
    backdropRequest += 1
    let request = backdropRequest
    backdropQueue.async { [weak self] in
      guard let self, request == self.backdropRequest else { return }
      let img = self.draw(job)
      DispatchQueue.main.async {
        guard request == self.backdropRequest else { return }
        self.shown = (job.key, job.zoom, img)
        if self.lastSettings.setting == setting {
          self.scene.background.contents = img
          self.scene.background.contentsTransform = SCNMatrix4Identity
        }
      }
    }
    guard let shown, shown.key.prefix(2) == job.key.prefix(2), shown.image != nil else { return (nil, SCNMatrix4Identity) }
    let r = CGFloat(s.zoom / shown.zoom)
    let t = SCNMatrix4Mult(SCNMatrix4Mult(SCNMatrix4MakeTranslation(-0.5, -0.5, 0), SCNMatrix4MakeScale(r, r, 1)), SCNMatrix4MakeTranslation(0.5, 0.5, 0))
    return (shown.image, t)
  }

  /// Makes sure the backdrop matches the camera exactly (before exporting or a snapshot).
  func finishBackdrop() {
    guard let setting = lastSettings.setting else { return }
    let job = backdropJob(setting, lastSettings)
    if shown?.key == job.key { return }
    backdropRequest += 1
    let img = backdropQueue.sync { draw(job) }
    shown = (job.key, job.zoom, img)
    scene.background.contents = img
    scene.background.contentsTransform = SCNMatrix4Identity
  }

  /// The picture cropped to a centred square, since the GIF is square.
  static func squarePhoto(_ url: URL) -> NSImage? {
    guard let img = NSImage(contentsOf: url), let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
    let side = min(cg.width, cg.height)
    guard let crop = cg.cropping(to: CGRect(x: (cg.width - side) / 2, y: (cg.height - side) / 2, width: side, height: side)) else { return nil }
    return NSImage(cgImage: crop, size: NSSize(width: side, height: side))
  }

  static func placement(x: Double, y: Double, z: Double, facing: Double, tilt: Double, scale: Double) -> simd_float4x4 {
    var m = simd_float4x4(simd_quatf(angle: Float(facing * .pi / 180), axis: SIMD3(0, 1, 0))
                          * simd_quatf(angle: Float(tilt * .pi / 180), axis: SIMD3(1, 0, 0)))
    m.columns.0 *= Float(scale); m.columns.1 *= Float(scale); m.columns.2 *= Float(scale)
    m.columns.3 = SIMD4(Float(x), Float(y), Float(z), 1)
    return m
  }

  // MARK: time

  func renderer(_ renderer: SCNSceneRenderer, updateAtTime time: TimeInterval) {
    if clockStart == nil { clockStart = time - pausedAt }
    if playing { pose(at: time - clockStart!) } else {
      clockStart = time - pausedAt
      if stale { pose(at: pausedAt) }
    }
  }

  func setPlaying(_ on: Bool) {
    lock.lock(); defer { lock.unlock() }
    playing = on
    clockStart = nil   // carry on from the frame that's showing
  }

  /// The time showing now, in seconds from the start of the GIF.
  var now: Double { lock.lock(); defer { lock.unlock() }; return pausedAt }

  func seek(_ t: Double) {
    lock.lock(); defer { lock.unlock() }
    pausedAt = t
    clockStart = nil
    stale = true
  }

  func setTimeline(length: Double, spans: [UUID: Span], texts: [TextOverlay]) {
    lock.lock(); defer { lock.unlock() }
    self.length = max(0.1, length)
    self.spans = spans
    self.texts = texts
    stale = true
  }

  /// Shows the GIF at a time: layers outside their span are hidden, and a
  /// character's animation starts when it comes in. Times past the end loop.
  func pose(at time: Double) {
    lock.lock(); defer { lock.unlock() }
    let t = max(0, time).truncatingRemainder(dividingBy: length)
    pausedAt = t
    stale = false
    for (id, r) in rigs {
      let s = spans[id] ?? .whole
      r.node.isHidden = !s.shows(at: t, in: length)
      if !r.node.isHidden { r.pose(at: t - s.times(in: length).start) }
    }
    for (id, p) in propNodes { p.1.isHidden = !(spans[id] ?? .whole).shows(at: t, in: length) }
  }

  /// The texts in the frame that was posed last.
  private var textsNow: [TextOverlay] {
    lock.lock(); defer { lock.unlock() }
    return texts.filter { (spans[$0.id] ?? .whole).shows(at: pausedAt, in: length) }
  }

  /// Length of the longest animation, for a seamless loop.
  func loopLength(actors: [Actor]) -> Double {
    lock.lock(); defer { lock.unlock() }
    let lengths = actors.compactMap { a in rigs[a.id].map { Double($0.clip?.length ?? 0) / max(a.speed, 0.05) } }.filter { $0 > 0.05 }
    return lengths.max() ?? 2
  }

  // MARK: props

  private func makeProp(_ p: Prop) -> SCNNode {
    let holder = SCNNode()
    switch p.source {
    case .image(let url):
      let img = NSImage(contentsOf: url)
      let aspect = img.map { $0.size.height > 0 ? $0.size.width / $0.size.height : 1 } ?? 1
      let plane = SCNNode(geometry: SCNPlane(width: aspect, height: 1))
      let m = SCNMaterial()
      m.diffuse.contents = img ?? NSColor.magenta
      m.isDoubleSided = true
      m.lightingModel = .constant
      m.transparencyMode = .aOne
      plane.geometry!.materials = [m]
      holder.addChildNode(plane)
      holder.setValue(aspect, forKey: "aspect")
    case .file(let url):
      if url.pathExtension.lowercased() == "x" {
        if let n = Self.staticModel(url, assets: assets, textureDir: url.deletingLastPathComponent()) { holder.addChildNode(n) }
      } else if let s = try? SCNScene(url: url, options: [.convertToYUp: true]) {
        for c in s.rootNode.childNodes { holder.addChildNode(c) }
      }
    case .game(let rel):
      if let m = assets?.models[rel], let url = assets?.model("models_X/" + m.mesh),
         let n = Self.staticModel(url, assets: assets, textureDir: nil, texture: m.texture.isEmpty ? nil : assets?.texture(m.texture)) {
        n.simdScale = SIMD3(repeating: Float(m.scale))
        holder.addChildNode(n)
      }
    }
    return holder
  }

  /// A non-animated .X model (props, hats).
  static func staticModel(_ url: URL, assets: GameAssets?, textureDir: URL?, texture: URL? = nil, tint: RGB? = nil) -> SCNNode? {
    guard let root = XFile.load(url) else { return nil }
    let node = SCNNode()
    for mesh in MeshData.all(in: root) where !mesh.triangles.isEmpty {
      let p = mesh.positions.map { let v = mesh.frame * SIMD4($0, 1); return SCNVector3(v.x, v.y, v.z) }
      let n = mesh.normals.isEmpty ? mesh.smoothNormals(mesh.positions) : mesh.normals
      let rot = simd_float3x3(SIMD3(mesh.frame.columns.0.x, mesh.frame.columns.0.y, mesh.frame.columns.0.z),
                              SIMD3(mesh.frame.columns.1.x, mesh.frame.columns.1.y, mesh.frame.columns.1.z),
                              SIMD3(mesh.frame.columns.2.x, mesh.frame.columns.2.y, mesh.frame.columns.2.z))
      let g = SCNGeometry(sources: [SCNGeometrySource(vertices: p),
                                    SCNGeometrySource(normals: n.map { SCNVector3(simd_normalize(rot * $0)) }),
                                    Rig.uvSource(mesh)],
                          elements: [SCNGeometryElement(indices: mesh.triangles, primitiveType: .triangles)])
      var tex = texture
      if tex == nil, !mesh.texture.isEmpty {
        let local = textureDir?.appendingPathComponent(mesh.texture)
        tex = (local.map { FileManager.default.fileExists(atPath: $0.path) } ?? false) ? local : assets?.texture(mesh.texture)
      }
      if tex == nil { tex = assets?.texture(url.deletingPathExtension().lastPathComponent) }
      g.materials = [Rig.material(tex.flatMap { NSImage(contentsOf: $0) }, tint: tint)]
      node.addChildNode(SCNNode(geometry: g))
    }
    return node
  }

  static func groundTexture(_ g: Ground) -> NSImage {
    let size = 64
    let c = g.color
    let img = NSImage(size: NSSize(width: size, height: size))
    img.lockFocus()
    var rng = SystemRandomNumberGenerator()
    for y in 0..<size {
      for x in 0..<size {
        let k = 0.88 + Double.random(in: 0...0.24, using: &rng)
        NSColor(srgbRed: c.r * k, green: c.g * k, blue: c.b * k, alpha: 1).setFill()
        NSRect(x: x, y: y, width: 1, height: 1).fill()
      }
    }
    if g == .wood {
      NSColor(white: 0, alpha: 0.25).setFill()
      for y in stride(from: 0, to: size, by: 16) { NSRect(x: 0, y: y, width: size, height: 1).fill() }
    }
    img.unlockFocus()
    return img
  }

  // MARK: export

  struct ExportResult { var bytes: Int; var size: Int; var fps: Int; var frames: Int }

  /// Renders the loop and writes a GIF, shrinking frame rate then size until it fits `maxBytes`.
  func exportGIF(to url: URL, size: Int, fps: Int, seconds: Double, maxBytes: Int?, progress: (Double) -> Void) throws -> ExportResult {
    let renderer = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
    renderer.scene = scene
    renderer.pointOfView = camera
    finishBackdrop()
    let wasPlaying = playing
    playing = false
    let shownAt = now
    defer { seek(shownAt); playing = wasPlaying }

    var fps = fps, size = size
    var frames: [CGImage] = []
    var renderedAt = (fps: 0, size: 0)
    while true {
      let count = max(2, Int((seconds * Double(fps)).rounded()))
      if renderedAt != (fps, size) || frames.count != count {
        frames = []
        for i in 0..<count {
          pose(at: seconds * Double(i) / Double(count))
          if let cg = Self.render(renderer, at: Double(i) / Double(fps), size: size) { frames.append(Self.stamp(cg, textsNow)) }
          progress(Double(i + 1) / Double(count))
        }
        renderedAt = (fps, size)
      }
      let data = try Self.encodeGIF(frames, delay: seconds / Double(frames.count))
      if maxBytes == nil || data.count <= maxBytes! || (fps <= 8 && size <= 192) {
        try data.write(to: url, options: .atomic)
        return ExportResult(bytes: data.count, size: size, fps: fps, frames: frames.count)
      }
      if fps > 10 { fps = max(8, fps * 3 / 4) } else { size = max(192, size * 4 / 5); fps = max(8, fps) }
    }
  }

  static func encodeGIF(_ frames: [CGImage], delay: Double) throws -> Data {
    let data = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(data, UTType.gif.identifier as CFString, frames.count, nil) else {
      throw NSError(domain: "GIF", code: 1, userInfo: [NSLocalizedDescriptionKey: "Could not create the GIF."])
    }
    CGImageDestinationSetProperties(dest, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
    for f in frames {
      CGImageDestinationAddImage(dest, f, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay,
                                                                         kCGImagePropertyGIFUnclampedDelayTime: delay]] as CFDictionary)
    }
    guard CGImageDestinationFinalize(dest) else {
      throw NSError(domain: "GIF", code: 2, userInfo: [NSLocalizedDescriptionKey: "Could not write the GIF."])
    }
    return data as Data
  }

  /// The frame now showing (paused, or wherever playback is), with its text, as a square image.
  func frame(size: Int) -> CGImage? {
    finishBackdrop()
    let r = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
    r.scene = scene; r.pointOfView = camera
    pose(at: pausedAt)
    return Self.render(r, at: 0, size: size).map { Self.stamp($0, textsNow) }
  }

  /// Renders at twice the size (up to 2048) and scales down smoothly, for clean
  /// edges and fine detail. Always exactly `size`×`size` pixels.
  static func render(_ r: SCNRenderer, at time: TimeInterval, size: Int) -> CGImage? {
    let big = min(2048, size * 2)
    let img = r.snapshot(atTime: time, with: CGSize(width: big, height: big), antialiasingMode: .multisampling4X)
    guard let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
    return cg.width == size && cg.height == size ? cg : cg.resized(width: size, height: size)
  }

  /// Draws text over one frame.
  static func stamp(_ cg: CGImage, _ texts: [TextOverlay]) -> CGImage {
    let shown = texts.filter { !$0.text.isEmpty }
    guard !shown.isEmpty, let ctx = CGContext(data: nil, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return cg }
    let w = CGFloat(cg.width), h = CGFloat(cg.height)
    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    for t in shown {
      let font = NSFont.systemFont(ofSize: max(4, h * t.size), weight: t.bold ? .heavy : .regular)
      var attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: t.color.ns]
      if t.outline { attrs[.strokeColor] = NSColor.black; attrs[.strokeWidth] = -4.0 }
      let str = NSAttributedString(string: t.text, attributes: attrs)
      let b = str.size()
      str.draw(at: NSPoint(x: w * t.x - b.width / 2, y: h * (1 - t.y) - b.height / 2))
    }
    NSGraphicsContext.restoreGraphicsState()
    return ctx.makeImage() ?? cg
  }

  func snapshot(size: Int) -> NSImage {
    finishBackdrop()
    let r = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
    r.scene = scene; r.pointOfView = camera
    return r.snapshot(atTime: 0, with: CGSize(width: size, height: size), antialiasingMode: .multisampling4X)
  }
}

// MARK: a posed character

final class Rig {
  var actor: Actor
  let node = SCNNode()
  let skeleton: Skeleton
  let clip: AnimClip?
  private var parts: [(mesh: MeshData, uv: SCNGeometrySource, element: SCNGeometryElement, materials: [SCNMaterial], node: SCNNode)] = []
  private var attached: [(bone: String, node: SCNNode)] = []

  init?(_ a: Actor, _ assets: GameAssets) {
    actor = a
    let bodyPath = a.kind.human ? (a.kind.female ? "Skinned/FemaleBody.x" : "Skinned/MaleBody.x") : a.body
    guard let bodyURL = assets.model("models_X/" + bodyPath), let bodyRoot = XFile.load(bodyURL) else { return nil }
    skeleton = Skeleton(bodyRoot)
    let clipURL = assets.clips.values.lazy.flatMap { $0 }.first { $0.id == a.clip }?.url
    clip = clipURL.flatMap { XFile.load($0) }.map { AnimClip($0) }
    node.name = "actor:\(a.id.uuidString)"

    // body, with painted-on clothes
    var skin = assets.texture(a.skin).flatMap { NSImage(contentsOf: $0) }
    let female = a.kind.female
    let items = a.clothes.compactMap { w in assets.clothing.first { $0.name == w.item }.map { (w, $0) } }
    if a.kind.human {
      let overlays = items.filter { $0.1.textureOnly }.sorted { $0.1.layer < $1.1.layer }.compactMap { (w, item) -> (NSImage, RGB?)? in
        let t = item.textures.isEmpty ? nil : item.textures[min(w.texture, item.textures.count - 1)]
        return t.flatMap { assets.texture($0) }.flatMap { NSImage(contentsOf: $0) }.map { ($0, w.tint) }
      }
      if let base = skin, !overlays.isEmpty { skin = Self.composite(base, overlays) }
    }
    for mesh in MeshData.all(in: bodyRoot) where !mesh.triangles.isEmpty {
      add(mesh, Self.material(skin))
    }
    guard a.kind.human else { return }

    // hair and beard (grey textures tinted to the chosen colour)
    let styles = female ? assets.femaleHair : assets.maleHair
    if let h = styles.first(where: { $0.name == a.hair }), let u = assets.model(h.model), let r = XFile.load(u) {
      let tex = assets.texture(h.texture).flatMap { NSImage(contentsOf: $0) }
      for m in MeshData.all(in: r) where !m.triangles.isEmpty { add(m, Self.material(tex, tint: a.hairColor)) }
    }
    if !female, let b = assets.beards.first(where: { $0.name == a.beard }), let u = assets.model(b.model), let r = XFile.load(u) {
      let tex = assets.texture(b.texture.isEmpty ? "F_Hair_White" : b.texture).flatMap { NSImage(contentsOf: $0) }
      for m in MeshData.all(in: r) where !m.triangles.isEmpty { add(m, Self.material(tex, tint: a.hairColor)) }
    }

    // clothes that are their own models
    for (w, item) in items where !item.textureOnly {
      let path = female ? (item.femaleModel.isEmpty ? item.maleModel : item.femaleModel) : (item.maleModel.isEmpty ? item.femaleModel : item.maleModel)
      guard let u = assets.model(path) else { continue }
      let texPath = item.textures.isEmpty ? nil : item.textures[min(w.texture, item.textures.count - 1)]
      let tex = texPath.flatMap { assets.texture($0) }
      if !item.attachBone.isEmpty {
        if let n = GifStage.staticModel(u, assets: assets, textureDir: nil, texture: tex, tint: w.tint) {
          node.addChildNode(n); attached.append((item.attachBone, n))
        }
      } else if let r = XFile.load(u) {
        let img = tex.flatMap { NSImage(contentsOf: $0) }
        for m in MeshData.all(in: r) where !m.triangles.isEmpty { add(m, Self.material(img, tint: w.tint)) }
      }
    }
    pose(at: 0)
  }

  private func add(_ mesh: MeshData, _ material: SCNMaterial) {
    let n = SCNNode()
    node.addChildNode(n)
    parts.append((mesh, Self.uvSource(mesh), SCNGeometryElement(indices: mesh.triangles, primitiveType: .triangles), [material], n))
  }

  func pose(at t: Double) {
    let time = Float((t * actor.speed + actor.offset))
    let g = clip.map { $0.pose(skeleton, at: time, inPlace: actor.inPlace) }
      ?? Dictionary(uniqueKeysWithValues: zip(skeleton.bones.map(\.name), skeleton.bindPose()))
    for p in parts {
      let (pos, nrm) = p.mesh.skinned(g)
      let geo = SCNGeometry(sources: [SCNGeometrySource(vertices: pos.map { SCNVector3($0) }),
                                      SCNGeometrySource(normals: nrm.map { SCNVector3($0) }), p.uv],
                            elements: [p.element])
      geo.materials = p.materials
      p.node.geometry = geo
    }
    for a in attached { if let m = g[a.bone] { a.node.simdTransform = m } }
  }

  static func uvSource(_ m: MeshData) -> SCNGeometrySource {
    SCNGeometrySource(textureCoordinates: m.uvs.map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) })
  }

  static func material(_ image: NSImage?, tint: RGB? = nil) -> SCNMaterial {
    let m = SCNMaterial()
    m.diffuse.contents = image ?? NSColor(white: 0.7, alpha: 1)
    if let tint { m.multiply.contents = tint.ns }
    m.lightingModel = .lambert
    m.isDoubleSided = true
    // see-through parts of hair and clothing textures are cut out
    m.shaderModifiers = [.surface: "if (_surface.diffuse.a < 0.35) discard_fragment();"]
    return m
  }

  /// The skin with painted-on clothing layered over it, each optionally tinted.
  static func composite(_ base: NSImage, _ layers: [(NSImage, RGB?)]) -> NSImage {
    let size = base.size.width > 0 ? base.size : NSSize(width: 256, height: 256)
    let out = NSImage(size: size)
    out.lockFocus()
    let rect = NSRect(origin: .zero, size: size)
    base.draw(in: rect)
    for (img, tint) in layers {
      if let tint {
        let tinted = NSImage(size: size)
        tinted.lockFocus()
        img.draw(in: rect)
        tint.ns.set()
        rect.fill(using: .multiply)
        img.draw(in: rect, from: .zero, operation: .destinationIn, fraction: 1)
        tinted.unlockFocus()
        tinted.draw(in: rect)
      } else {
        img.draw(in: rect)
      }
    }
    out.unlockFocus()
    return out
  }
}
