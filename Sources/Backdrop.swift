// City, suburb and park backdrops built from Project Zomboid's own tile sprites and drawn
// in the game's projection, so 3D characters line up with the tile grid.
//
// Tile (x, y) covers world X ∈ [x, x+1], Z ∈ [y, y+1]. A 2x sprite frame is 128×256 with the
// floor diamond in its bottom 64 rows; the diamond's top corner (frame 64,192) sits on the
// world point (x, 0, y). Higher floors are 192 frame pixels further up.

import AppKit
import simd

enum Setting: String, CaseIterable, Identifiable {
  case city, suburb, park
  var id: String { rawValue }
  var label: String {
    switch self {
    case .city: return "City street"
    case .suburb: return "Suburb"
    case .park: return "Park"
    }
  }
}

struct TileItem {
  var x: Int, y: Int, z = 0
  var sprite: String
  var seq = 0
}

struct TileMap {
  var items: [TileItem] = []
  private var next = 0

  mutating func put(_ x: Int, _ y: Int, _ sprite: String, z: Int = 0) {
    items.append(TileItem(x: x, y: y, z: z, sprite: sprite, seq: next))
    next += 1
  }

  /// Back to front, the way the game draws: by floor, then diagonal row, then square, then in order placed.
  private(set) lazy var drawOrder: [TileItem] = {
    items.sorted { a, b in
      if a.z != b.z { return a.z < b.z }
      if a.x + a.y != b.x + b.y { return a.x + a.y < b.x + b.y }
      if a.x != b.x { return a.x < b.x }
      return a.seq < b.seq
    }
  }()
}

/// A small seeded random generator so the same seed gives the same layout.
struct SeededRandom: RandomNumberGenerator {
  var state: UInt64
  init(_ seed: Int) { state = UInt64(truncatingIfNeeded: seed) &* 0x9E3779B97F4A7C15 | 1 }
  mutating func next() -> UInt64 {
    state ^= state << 13; state ^= state >> 7; state ^= state << 17
    return state
  }
}

enum Backdrop {
  static let radius = 42
  /// World units per tile. The game draws its 3D characters larger than one tile per metre;
  /// at this size a player stands about two thirds of a wall's height, as in the game.
  static let tileSize: Float = 0.4

  // MARK: building blocks

  struct WallSet { var sheet: String; var base: Int }
  static func wallWest(_ w: WallSet) -> String { "\(w.sheet)_\(w.base)" }
  static func wallNorth(_ w: WallSet) -> String { "\(w.sheet)_\(w.base + 1)" }
  static func wallCorner(_ w: WallSet) -> String { "\(w.sheet)_\(w.base + 2)" }
  static func windowWest(_ w: WallSet) -> String { "\(w.sheet)_\(w.base + 8)" }
  static func windowNorth(_ w: WallSet) -> String { "\(w.sheet)_\(w.base + 9)" }
  static func doorNorth(_ w: WallSet) -> String { "\(w.sheet)_\(w.base + 11)" }

  static let brick = [WallSet(sheet: "walls_exterior_house_01", base: 4), WallSet(sheet: "walls_exterior_house_01", base: 20),
                      WallSet(sheet: "walls_exterior_house_01", base: 52), WallSet(sheet: "walls_exterior_house_01", base: 16)]
  static let siding = [WallSet(sheet: "walls_exterior_house_01", base: 0), WallSet(sheet: "walls_exterior_house_01", base: 32),
                       WallSet(sheet: "walls_exterior_house_01", base: 48)]

  static func grass<R: RandomNumberGenerator>(_ r: inout R) -> String { "blends_natural_01_\([16, 21, 22, 23].randomElement(using: &r)!)" }
  static func asphalt<R: RandomNumberGenerator>(_ r: inout R) -> String { "floors_exterior_street_01_\(Int.random(in: 0...14, using: &r))" }
  static let sidewalk = "floors_exterior_tilesandstone_01_3"
  static let paving = "floors_exterior_tilesandstone_01_0"
  static let roofGravel = "floors_exterior_street_01_16"
  static let bigTrees = ["e_americanlinden_1_11", "e_americanlinden_1_15", "e_redmaple_1_11", "e_redmaple_1_15", "e_riverbirch_1_11",
                         "e_dogwood_1_11", "e_yellowwood_1_15", "e_carolinasilverbell_1_15"]
  static let jumboTrees = ["e_americanlindenJUMBO_1_1", "e_redmapleJUMBO_1_1", "e_riverbirchJUMBO_1_1", "e_yellowwoodJUMBO_1_1"]

  /// A building: floor-to-roof walls on the south (front) and east sides, a gravel roof on top.
  static func building<R: RandomNumberGenerator>(_ m: inout TileMap, x0: Int, x1: Int, y0: Int, y1: Int, stories: Int,
                                                 walls: WallSet, door: Int?, roof: String, _ r: inout R) {
    for z in 0..<stories {
      for x in x0...x1 {   // front: north walls on the row in front of the building
        let s: String
        if z == 0, x == door { s = doorNorth(walls) }
        else if (x - x0) % 2 == 1 { s = windowNorth(walls) }
        else { s = wallNorth(walls) }
        m.put(x, y1 + 1, s, z: z)
      }
      for y in y0...y1 {   // east side: west walls on the column past the building
        m.put(x1 + 1, y, (y - y0) % 3 == 1 ? windowWest(walls) : wallWest(walls), z: z)
      }
    }
    for x in x0...x1 { for y in y0...y1 { m.put(x, y, roof, z: stories) } }
  }

  // MARK: settings

  static func build(_ s: Setting, seed: Int) -> TileMap {
    var r = SeededRandom(seed)
    var m = TileMap()
    let R = radius
    switch s {
    case .city:
      for x in -R...R {
        for y in -R...R {
          if (-1...2).contains(y) || y >= 6 { m.put(x, y, asphalt(&r)) }
          else { m.put(x, y, sidewalk) }
        }
        // dashed centre line and lane edges
        if x % 2 == 0 { m.put(x, 1, "street_trafficlines_01_16") }
        // parking bays on the near lot
        if x % 3 == 0 { m.put(x, 7, "street_trafficlines_01_2") }
      }
      // storefronts across the street
      var x = -R
      while x < R {
        let w = Int.random(in: 3...6, using: &r)
        building(&m, x0: x, x1: min(x + w - 1, R), y0: -R, y1: -5, stories: Int.random(in: 2...3, using: &r),
                 walls: brick.randomElement(using: &r)!, door: x + w / 2, roof: roofGravel, &r)
        x += w + (Int.random(in: 0...3, using: &r) == 0 ? 2 : 0)
      }
      for x in stride(from: -R, through: R, by: 6) {
        m.put(x, -2, "lighting_outdoor_01_8")
        m.put(x + 3, 4, "lighting_outdoor_01_10")
      }
      for x in stride(from: -R + 2, through: R, by: 7) {
        let thing = ["street_decoration_01_12", "street_decoration_01_8", "street_decoration_01_84", "street_decoration_01_88",
                     "trashcontainers_01_21", "street_decoration_01_4"].randomElement(using: &r)!
        m.put(x + Int.random(in: 0...2, using: &r), -3, thing)
        m.put(x + Int.random(in: 0...3, using: &r), 4, ["street_decoration_01_12", "trashcontainers_01_17", "street_decoration_01_6"].randomElement(using: &r)!)
      }
      for x in stride(from: -R, through: R, by: 9) { m.put(x, 9, "trashcontainers_01_\([8, 9, 28, 29].randomElement(using: &r)!)") }

    case .suburb:
      for x in -R...R {
        for y in -R...R {
          if (0...2).contains(y) { m.put(x, y, asphalt(&r)) }
          else if y == -1 || y == 3 { m.put(x, y, sidewalk) }
          else { m.put(x, y, grass(&r)) }
        }
      }
      var x = -R
      while x < R - 4 {
        let w = Int.random(in: 5...7, using: &r)
        let walls = siding.randomElement(using: &r)!
        let door = x + Int.random(in: 1...(w - 2), using: &r)
        building(&m, x0: x, x1: x + w - 1, y0: -11, y1: -6, stories: 1, walls: walls, door: door,
                 roof: "roofs_01_96", &r)
        // path to the door, mailbox, fence, garden
        for y in -4 ... -2 { m.put(door, y, paving) }
        m.put(door + 1, -2, "street_decoration_01_\(Int.random(in: 18...21, using: &r))")
        for fx in x...(x + w) where fx != door { m.put(fx, -1, "fencing_01_5") }
        if Bool.random(using: &r) { m.put(x + 1, -4, "vegetation_ornamental_01_\([24, 25, 48, 50, 16, 17].randomElement(using: &r)!)") }
        m.put(x + w, -3, bigTrees.randomElement(using: &r)!)
        for hx in x..<(x + w) where hx != door && Int.random(in: 0...2, using: &r) == 0 { m.put(hx, -5, "vegetation_ornamental_01_\(Int.random(in: 4...7, using: &r))") }
        x += w + 2
      }
      for x in stride(from: -R, through: R, by: 4) {
        m.put(x + Int.random(in: 0...2, using: &r), Int.random(in: 5...9, using: &r), bigTrees.randomElement(using: &r)!)
        if Bool.random(using: &r) { m.put(x + 1, 4, "vegetation_ornamental_01_\(Int.random(in: 0...3, using: &r))") }
      }
      for x in stride(from: -R + 3, through: R, by: 10) { m.put(x, 3, "lighting_outdoor_01_3") }

    case .park:
      for x in -R...R {
        for y in -R...R {
          if (0...1).contains(y) || (0...1).contains(x) { m.put(x, y, paving) } else { m.put(x, y, grass(&r)) }
        }
      }
      for x in stride(from: -R, through: R, by: 5) where !(x >= -1 && x <= 2) {
        m.put(x, -1, "furniture_seating_outdoor_01_\([1, 9].randomElement(using: &r)!)")
        m.put(x + 2, 2, "lighting_outdoor_01_3")
        m.put(x + 1, -1, "trashcontainers_01_21")
      }
      m.put(-4, -5, "location_community_park_01_48")   // fountain
      m.put(5, 5, "location_community_park_01_49"); m.put(8, 4, "location_community_park_01_16"); m.put(6, 8, "location_community_park_01_50")
      for (fx, fy) in [(-5, 3), (-6, 3), (-7, 3), (3, -4), (3, -5)] { m.put(fx, fy, "vegetation_ornamental_01_\(Int.random(in: 16...23, using: &r))") }
      for _ in 0..<(R * R / 5) {
        let tx = Int.random(in: -R...R, using: &r), ty = Int.random(in: -R...R, using: &r)
        if abs(tx) < 3 || abs(ty) < 3 || (tx > 2 && tx < 10 && ty > 2 && ty < 10) || (abs(tx + 4) < 3 && abs(ty + 5) < 3) { continue }
        m.put(tx, ty, Int.random(in: 0...3, using: &r) == 0 ? jumboTrees.randomElement(using: &r)! : bigTrees.randomElement(using: &r)!)
      }
      for _ in 0..<(R * R / 14) {
        let tx = Int.random(in: -R...R, using: &r), ty = Int.random(in: -R...R, using: &r)
        if abs(tx) < 3 || abs(ty) < 3 { continue }
        m.put(tx, ty, "vegetation_ornamental_01_\(Int.random(in: 8...9, using: &r))")
      }
    }
    return m
  }

  // MARK: drawing

  /// Draws the map as seen by an orthographic camera (`right`/`up` are its world axes,
  /// `target` the world point at the image centre, `zoom` half the visible height).
  static func render(_ map: inout TileMap, packs: TilePacks, size: Int, right: SIMD3<Float>, up: SIMD3<Float>,
                     target: SIMD3<Float>, zoom: Double, tint: RGB?) -> CGImage? {
    guard let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    ctx.setFillColor(CGColor(gray: 0.1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
    ctx.interpolationQuality = .high
    let k = Double(size) / 2 / zoom                 // screen pixels per world unit
    let s = k * Double(tileSize) * sqrt(2) / 128   // screen pixels per sprite pixel
    let half = Double(size) / 2
    for item in map.drawOrder {
      guard let sp = packs.sprite(item.sprite) else { continue }
      let p = SIMD3<Float>(Float(item.x), 0, Float(item.y)) * tileSize - target
      let ax = half + Double(simd_dot(p, right)) * k
      let ay = half + Double(simd_dot(p, up)) * k   // CG y goes up
      // the frame's anchor: floor diamond's top corner, raised by the floor level
      let anchor = CGPoint(x: sp.frame.width / 2, y: sp.frame.height - 64 + CGFloat(item.z) * 192)
      let w = Double(sp.rect.width) * s, h = Double(sp.rect.height) * s
      let left = ax + Double(sp.offset.x - anchor.x) * s
      let topDown = Double(sp.offset.y - anchor.y) * s          // frame y grows downward
      let rect = CGRect(x: left, y: ay - topDown - h, width: w, height: h)
      guard rect.maxX > 0, rect.minX < Double(size), rect.maxY > 0, rect.minY < Double(size), let img = packs.image(item.sprite) else { continue }
      ctx.draw(img, in: rect)
    }
    if let t = tint {
      ctx.setBlendMode(.multiply)
      ctx.setFillColor(CGColor(srgbRed: t.r, green: t.g, blue: t.b, alpha: 1))
      ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
    }
    return ctx.makeImage()
  }
}
