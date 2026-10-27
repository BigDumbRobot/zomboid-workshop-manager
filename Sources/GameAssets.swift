// Catalog of the characters, looks, clothing, animations and objects in the player's
// Project Zomboid install, read from its data files (media/).

import Foundation

struct ClipRef: Hashable, Identifiable {
  var group: String   // anims_X folder: Bob, Zombie, Kate, Cow…
  var name: String
  var url: URL
  var id: String { group + "/" + name }
}

struct HairStyle: Hashable, Identifiable {
  var name: String
  var model: String   // model path as written in the game files ("" = bald)
  var texture: String
  var id: String { name }
}

struct ClothingItem: Identifiable, Hashable {
  var name: String
  var guid: String
  var maleModel: String
  var femaleModel: String
  var isStatic: Bool
  var attachBone: String
  var textures: [String]       // textureChoices, or m_BaseTextures for texture-only items
  var textureOnly: Bool        // painted onto the body instead of a separate model
  var allowTint: Bool
  var id: String { name }

  /// "Jacket_Black" → "Jacket"
  var category: String { String(name.split(separator: "_").first ?? Substring(name)) }

  /// Painting order for items drawn onto the body: underwear and socks first, shoes and gloves last.
  var layer: Int {
    let n = name.lowercased()
    if ["underwear", "bra", "boxers", "briefs", "socks", "tights", "stockings", "frillyunderpants"].contains(where: n.hasPrefix) { return 0 }
    if ["shoes", "boots", "gloves", "trainer"].contains(where: n.hasPrefix) { return 3 }
    if ["tshirt", "shirt", "trousers", "shorts", "skirt", "dress", "tanktop", "vest_undershirt"].contains(where: n.hasPrefix) { return 1 }
    return 2
  }
}

/// An item model defined in the game's scripts (`model Name { mesh = …, texture = …, scale = … }`).
struct ScriptModel: Hashable {
  var name: String
  var mesh: String
  var texture: String
  var scale: Double
}

struct Outfit: Identifiable, Hashable {
  struct Entry: Hashable { var guid: String; var probability: Double; var alternatives: [String] }
  var name: String
  var female: Bool
  var entries: [Entry]
  var id: String { (female ? "F/" : "M/") + name }
}

struct Species: Identifiable, Hashable {
  var name: String            // anims_X folder
  var bodies: [String]        // model paths relative to models_X
  var skins: [String]         // texture paths relative to textures
  var id: String { name }
}

final class GameAssets {
  let media: URL
  private(set) var files: [String: URL] = [:]       // "models_x/skinned/malebody" → url (lowercased, no extension)
  private(set) var byBase: [String: URL] = [:]      // "malebody" → url, textures only
  private(set) var clips: [String: [ClipRef]] = [:] // set → clips
  private(set) var maleSkins: [String] = [], femaleSkins: [String] = []
  private(set) var maleZombieSkins: [String] = [], femaleZombieSkins: [String] = []
  private(set) var maleHair: [HairStyle] = [], femaleHair: [HairStyle] = [], beards: [HairStyle] = []
  private(set) var clothing: [ClothingItem] = []
  private(set) var clothingByGUID: [String: ClothingItem] = [:]
  private(set) var outfits: [Outfit] = []
  private(set) var species: [Species] = []
  private(set) var models: [String: ScriptModel] = [:]
  private(set) var props: [String] = []             // ScriptModel names usable as objects
  private(set) var tiles: TilePacks?                 // tile sprites for city/suburb/park backdrops

  static func load(gameApp: String) -> GameAssets? {
    let media = URL(fileURLWithPath: gameApp).appendingPathComponent("Contents/Java/media")
    guard FileManager.default.fileExists(atPath: media.appendingPathComponent("models_X").path) else { return nil }
    let a = GameAssets(media: media)
    a.scan()
    return a
  }

  private init(media: URL) { self.media = media }

  // MARK: lookups

  static func key(_ path: String) -> String {
    var k = path.lowercased().replacingOccurrences(of: "\\", with: "/")
    if k.hasPrefix("media/") { k.removeFirst(6) }
    if let dot = k.lastIndex(of: "."), !k[dot...].contains("/") { k = String(k[..<dot]) }
    return k
  }

  /// A model path from the game files, e.g. "skinned\clothes\bob_trousers" or "media\models_X\Skinned\…\X.X".
  func model(_ path: String) -> URL? {
    guard !path.isEmpty, path.lowercased() != "null" else { return nil }
    let k = Self.key(path)
    return files[k] ?? files["models_x/" + k]
  }

  /// A texture path from the game files, e.g. "clothes\hat\baseballcapred" or "F_Hair_White".
  func texture(_ path: String) -> URL? {
    guard !path.isEmpty else { return nil }
    let k = Self.key(path)
    return files[k] ?? files["textures/" + k] ?? byBase[String(k.split(separator: "/").last ?? "")]
  }

  func clips(for set: String) -> [ClipRef] { clips[set] ?? [] }

  var humanClipSets: [String] { ["Bob", "Zombie", "Kate"].filter { clips[$0] != nil } }

  // MARK: scan

  private func scan() {
    let fm = FileManager.default
    for dir in ["models_X", "textures", "anims_X"] {
      let root = media.appendingPathComponent(dir)
      guard let e = fm.enumerator(at: root, includingPropertiesForKeys: nil) else { continue }
      for case let u as URL in e {
        let ext = u.pathExtension.lowercased()
        guard ["x", "png", "fbx"].contains(ext) else { continue }
        let rel = dir + "/" + u.path.dropFirst(root.path.count + 1)
        let k = Self.key(String(rel))
        if files[k] == nil || ext == "x" { files[k] = u }
        if dir == "textures" { byBase[u.deletingPathExtension().lastPathComponent.lowercased()] = u }
        if dir == "anims_X", ext == "x" {
          let set = u.deletingLastPathComponent().lastPathComponent
          clips[set, default: []].append(ClipRef(group: set, name: u.deletingPathExtension().lastPathComponent, url: u))
        }
      }
    }
    for k in clips.keys { clips[k]!.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending } }
    readScriptModels()
    tiles = TilePacks.load(media: media)

    let body = (try? fm.contentsOfDirectory(atPath: media.appendingPathComponent("textures/Body").path)) ?? []
    func skins(_ test: (String) -> Bool) -> [String] {
      body.filter { $0.hasSuffix(".png") && test($0) }.sorted().map { "Body/" + $0 }
    }
    maleSkins = skins { $0.hasPrefix("MaleBody") }
    femaleSkins = skins { $0.hasPrefix("FemaleBody") }
    maleZombieSkins = skins { $0.hasPrefix("M_ZedBody") }
    femaleZombieSkins = skins { $0.hasPrefix("F_ZedBody") }

    readHair()
    readClothing()
    readOutfits()
    findSpecies(bodyTextures: body)
  }

  private func xmlFields(_ text: String) -> [(String, String)] {
    var out: [(String, String)] = []
    let ns = text as NSString
    let re = try! NSRegularExpression(pattern: "<([A-Za-z_]+)>([^<]*)</\\1>")
    for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
      out.append((ns.substring(with: m.range(at: 1)), ns.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespacesAndNewlines)))
    }
    return out
  }

  private func readScriptModels() {
    let root = media.appendingPathComponent("scripts")
    let re = try! NSRegularExpression(pattern: "\\bmodel\\s+(\\w+)\\s*\\{")
    let field = try! NSRegularExpression(pattern: "(\\w+)\\s*=\\s*([^,\\n]+)")
    guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return }
    for case let u as URL in e where u.pathExtension.lowercased() == "txt" {
      guard let text = try? String(contentsOf: u, encoding: .utf8) else { continue }
      let ns = text as NSString
      for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
        // the block's own lines, leaving out nested blocks (attachments)
        var depth = 1, i = m.range.location + m.range.length, top = ""
        while i < ns.length && depth > 0 {
          let c = ns.character(at: i)
          if c == 123 { depth += 1 } else if c == 125 { depth -= 1 } else if depth == 1 { top.append(Character(UnicodeScalar(c) ?? " ")) }
          i += 1
        }
        let body = top as NSString
        var f: [String: String] = [:]
        for g in field.matches(in: top, range: NSRange(location: 0, length: body.length)) {
          f[body.substring(with: g.range(at: 1)).lowercased()] = body.substring(with: g.range(at: 2)).trimmingCharacters(in: .whitespaces)
        }
        guard let mesh = f["mesh"], !mesh.lowercased().hasPrefix("skinned/") else { continue }
        let name = ns.substring(with: m.range(at: 1))
        models[name] = ScriptModel(name: name, mesh: mesh, texture: f["texture"] ?? "", scale: Double(f["scale"] ?? "") ?? 1)
      }
    }
    props = models.keys.filter { model("models_X/" + models[$0]!.mesh) != nil }
      .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
  }

  private func readHair() {
    func styles(_ text: String, tag: String) -> [HairStyle] {
      text.components(separatedBy: "<\(tag)>").dropFirst().map { chunk in
        let body = chunk.components(separatedBy: "</\(tag)>").first ?? ""
        let f = Dictionary(xmlFields(body), uniquingKeysWith: { a, _ in a })
        return HairStyle(name: f["name"] ?? "?", model: f["model"] ?? "", texture: f["texture"] ?? "F_Hair_White")
      }
    }
    let hair = (try? String(contentsOf: media.appendingPathComponent("hairStyles/hairStyles.xml"), encoding: .utf8)) ?? ""
    maleHair = styles(hair, tag: "male")
    femaleHair = styles(hair, tag: "female")
    let beard = (try? String(contentsOf: media.appendingPathComponent("hairStyles/beardStyles.xml"), encoding: .utf8)) ?? ""
    beards = [HairStyle(name: "None", model: "", texture: "")] + styles(beard, tag: "style")
  }

  private func readClothing() {
    let dir = media.appendingPathComponent("clothing/clothingItems")
    let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasSuffix(".xml") }.sorted()
    for n in names {
      guard let text = try? String(contentsOf: dir.appendingPathComponent(n), encoding: .utf8) else { continue }
      let f = xmlFields(text)
      func one(_ k: String) -> String { f.first { $0.0 == k }?.1 ?? "" }
      let choices = f.filter { $0.0 == "textureChoices" }.map(\.1)
      let base = f.filter { $0.0 == "m_BaseTextures" }.map(\.1)
      let male = one("m_MaleModel"), female = one("m_FemaleModel")
      let item = ClothingItem(
        name: String(n.dropLast(4)), guid: one("m_GUID").lowercased(), maleModel: male, femaleModel: female,
        isStatic: one("m_Static") == "true", attachBone: one("m_AttachBone"),
        textures: choices.isEmpty ? base : choices,
        textureOnly: male.isEmpty && female.isEmpty,
        allowTint: one("m_AllowRandomTint") == "true")
      guard !item.textures.isEmpty || !item.textureOnly else { continue }
      clothing.append(item)
      clothingByGUID[item.guid] = item
    }
  }

  private func readOutfits() {
    guard let text = try? String(contentsOf: media.appendingPathComponent("clothing/clothing.xml"), encoding: .utf8) else { return }
    for (tag, female) in [("m_MaleOutfits", false), ("m_FemaleOutfits", true)] {
      for chunk in text.components(separatedBy: "<\(tag)>").dropFirst() {
        let body = chunk.components(separatedBy: "</\(tag)>").first ?? ""
        let name = xmlFields(body).first { $0.0 == "m_Name" }?.1 ?? "?"
        var entries: [Outfit.Entry] = []
        for item in body.components(separatedBy: "<m_items>").dropFirst() {
          let b = item.components(separatedBy: "</m_items>").first ?? ""
          let f = xmlFields(b)
          let guids = f.filter { $0.0 == "itemGUID" }.map { $0.1.lowercased() }
          guard let first = guids.first else { continue }
          let prob = Double(f.first { $0.0 == "probability" }?.1 ?? "") ?? 1
          entries.append(Outfit.Entry(guid: first, probability: prob, alternatives: Array(guids.dropFirst())))
        }
        outfits.append(Outfit(name: name, female: female, entries: entries))
      }
    }
    outfits.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
  }

  /// Animal body models and skins, matched to their animation folders by name.
  private func findSpecies(bodyTextures: [String]) {
    let skinned = ((try? FileManager.default.contentsOfDirectory(atPath: media.appendingPathComponent("models_X/Skinned").path)) ?? [])
      .filter { $0.lowercased().hasSuffix(".x") }
    let rules: [(set: String, body: [String], skin: [String])] = [
      ("Chicken", ["Chicken_Hen", "Chicken_Cockrel", "Chicken_Chick"], ["Chicken", "Cockerel", "Chick"]),
      ("Cow", ["CowBody", "Bull_Body", "CowCalf_Body"], ["Cow_", "Bull_", "CowB"]),
      ("Deer", ["DeerDoe", "DeerStag", "DeerFawn"], ["Deer"]),
      ("DeerDead", ["DeerDoe", "DeerStag", "DeerFawn"], ["Deer"]),
      ("Pig", ["FarmPig_SowBody", "FarmPig_BoarBody", "FarmPig_PigletBody"], ["FarmPig", "Pig"]),
      ("Rabbit", ["Rab_Body", "RabKitten_Body"], ["Rabbit"]),
      ("Raccoon", ["Raccoon_Body"], ["Raccoon"]),
      ("Rat", ["Rat_Body"], ["Rat"]),
      ("Mouse", ["Mouse_Body"], ["Mouse"]),
      ("Sheep", ["Sheep_EweFleece", "Sheep_RamFleece", "Sheep_EweSheared", "Sheep_RamSheared", "Sheep_Lamb"], ["Sheep"]),
      ("Turkey", ["Turkey"], ["Turkey"]),
      ("Turkey_Poult", ["Turkey_Poult"], ["Turkey"]),
    ]
    for r in rules where clips[r.set] != nil {
      let bodies = r.body.compactMap { b in skinned.first { $0.lowercased() == b.lowercased() + ".x" } }.map { "Skinned/" + $0 }
      let skins = bodyTextures.filter { t in t.hasSuffix(".png") && r.skin.contains { t.hasPrefix($0) } }.sorted().map { "Body/" + $0 }
      if !bodies.isEmpty { species.append(Species(name: r.set, bodies: bodies, skins: skins)) }
    }
  }
}
