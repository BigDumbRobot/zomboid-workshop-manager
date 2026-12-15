// A Workshop upload project: ~/Zomboid/Workshop/<folder>/ with workshop.txt,
// preview.png and Contents/. Reading, writing and checking follow the game's
// own uploader (zombie.core.znet.SteamWorkshopItem) so results match it.

import AppKit
import CryptoKit
import Foundation

enum Visibility: Int32, CaseIterable, Identifiable, Codable {
  case `public` = 0, friendsOnly = 1, `private` = 2, unlisted = 3
  var id: Int32 { rawValue }
  /// The word workshop.txt uses.
  var word: String {
    switch self {
    case .public: return "public"
    case .friendsOnly: return "friendsOnly"
    case .private: return "private"
    case .unlisted: return "unlisted"
    }
  }
  var label: String {
    switch self {
    case .public: return "Public"
    case .friendsOnly: return "Friends only"
    case .private: return "Private"
    case .unlisted: return "Unlisted"
    }
  }
  /// Same mapping as the game: anything unknown counts as public.
  init(word: String) {
    self = Visibility.allCases.first { $0.word == word } ?? .public
  }
}

/// The text fields of a Workshop page.
struct PageText: Codable, Equatable {
  var title: String
  var description: String
  var tags: [String]
  var visibility: Visibility

  /// Compare the way Steam stores them: line endings, trailing spaces, tag
  /// order and tag case do not count.
  func normalized() -> PageText {
    PageText(
      title: title.trimmingCharacters(in: .whitespacesAndNewlines),
      description: stripIDBlocks(description)
        .replacingOccurrences(of: "\r\n", with: "\n")
        .split(separator: "\n", omittingEmptySubsequences: false)
        .map { $0.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression) }
        .joined(separator: "\n")
        .trimmingCharacters(in: .whitespacesAndNewlines),
      tags: tags.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }.sorted(),
      visibility: visibility)
  }

  func same(as other: PageText) -> Bool { normalized() == other.normalized() }

  /// Names of the fields that differ.
  func differences(from other: PageText) -> [String] {
    let a = normalized(), b = other.normalized()
    var out: [String] = []
    if a.title != b.title { out.append("title") }
    if a.description != b.description { out.append("description") }
    if a.tags != b.tags { out.append("tags") }
    if a.visibility != b.visibility { out.append("visibility") }
    return out
  }
}

/// The game appends "Workshop ID / Mod ID / Map Folder" lines to the
/// description on every upload. Remove every copy of that block from the end.
func stripIDBlocks(_ text: String) -> String {
  var s = text.replacingOccurrences(of: "\r\n", with: "\n")
  let pattern = "(?:\\n\\n|^)Workshop ID: \\d*(?:\\nMod ID: [^\\n]*)*(?:\\nMap Folder: [^\\n]*)*\\s*$"
  while let range = s.range(of: pattern, options: .regularExpression) {
    s.removeSubrange(range)
  }
  return s
}

func countIDBlocks(_ text: String) -> Int {
  text.components(separatedBy: "Workshop ID: ").count - 1
}

/// The lines that must end every Workshop description, in the game's format
/// (SteamWorkshopItem.getSubmitDescription).
struct IDLines: Equatable {
  var workshopID: String
  var modIDs: [String]
  var mapFolders: [String]

  /// Steam's description limit is 8000 bytes including the terminator.
  static let maxBytes = 7999

  var text: String {
    (["Workshop ID: \(workshopID)"] + modIDs.map { "Mod ID: \($0)" } + mapFolders.map { "Map Folder: \($0)" })
      .joined(separator: "\n")
  }

  /// `body` with exactly one copy of this item's lines, at the bottom.
  func appended(to body: String) -> String {
    let b = Self.removeOwn(from: body, workshopID: workshopID)
    return b.isEmpty ? text : b + "\n\n" + text
  }

  /// Steam's own text with only its ID lines corrected.
  func repaired(_ steamText: String) -> String { appended(to: Self.body(of: steamText, workshopID: workshopID)) }

  /// What is wrong with the ID lines in Steam's description; nil when they are right.
  func problem(in steamText: String) -> String? {
    let s = Self.trimEnd(steamText.replacingOccurrences(of: "\r\n", with: "\n"))
    let own = Self.ownBlocks(in: s, workshopID: workshopID)
    if own.count > 1 { return "The Workshop ID lines appear \(own.count) times." }
    if own.isEmpty {
      return Self.body(of: s, workshopID: workshopID) == s
        ? "The Workshop ID and Mod ID lines are missing."
        : "The ID lines have the wrong Workshop ID."
    }
    guard own[0].upperBound == s.endIndex else { return "The ID lines are not at the bottom." }
    let found = s[own[0]].split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "\n")
    if found != text { return "The Mod ID or Map Folder lines are wrong." }
    if own[0].lowerBound != s.startIndex, !s[..<own[0].lowerBound].hasSuffix("\n\n") {
      return "There is no blank line above the ID lines."
    }
    return nil
  }

  /// A description without this item's ID lines. Another item's lines (a
  /// required mod, say) are kept, unless they sit where this item's should be.
  static func body(of text: String, workshopID: String) -> String {
    let s = trimEnd(text.replacingOccurrences(of: "\r\n", with: "\n"))
    if !ownBlocks(in: s, workshopID: workshopID).isEmpty { return removeOwn(from: s, workshopID: workshopID) }
    let pattern = "(?:\\n\\n|^)Workshop ID:[^\\n]*(?:\\nMod ID:[^\\n]*)*(?:\\nMap Folder:[^\\n]*)*$"
    guard let r = s.range(of: pattern, options: .regularExpression) else { return s }
    return trimEnd(String(s[..<r.lowerBound]))
  }

  /// Removes every copy of this item's own ID lines, wherever it is.
  static func removeOwn(from text: String, workshopID: String) -> String {
    var s = text.replacingOccurrences(of: "\r\n", with: "\n")
    while let r = ownBlocks(in: s, workshopID: workshopID).last {
      let before = trimEnd(String(s[..<r.lowerBound]))
      let after = String(s[r.upperBound...]).replacingOccurrences(of: "^\\n+", with: "", options: .regularExpression)
      s = before.isEmpty ? after : after.isEmpty ? before : before + "\n\n" + after
    }
    return trimEnd(s)
  }

  private static func ownBlocks(in s: String, workshopID: String) -> [Range<String.Index>] {
    let pattern = "(?m)^Workshop ID:[ \\t]*\(workshopID)[ \\t]*$(?:\\nMod ID:[^\\n]*)*(?:\\nMap Folder:[^\\n]*)*"
    guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
    return re.matches(in: s, range: NSRange(s.startIndex..., in: s)).compactMap { Range($0.range, in: s) }
  }

  private static func trimEnd(_ s: String) -> String {
    s.replacingOccurrences(of: "\\s+\\z", with: "", options: .regularExpression)
  }
}

/// Something that stops an upload, and how to fix it.
struct UploadProblem: Hashable {
  var text: String
  var fix: String
}

struct CheckResult {
  var errors: [UploadProblem] = []
  var warnings: [String] = []
  var excluded: [String] = []
  var modIDs: [String] = []
  /// Mod ids from require= lines in mod.info, not counting this project's own.
  var requires: [String] = []
  var mapFolders: [String] = []

  /// Required mods that are this project's own mods don't count.
  var requiredElsewhere: [String] { requires.filter { !modIDs.contains($0) } }

  mutating func fail(_ text: String, fix: String) { errors.append(UploadProblem(text: text, fix: fix)) }
}

final class Project: Identifiable {
  let folder: URL
  var id: String { folder.lastPathComponent }
  var workshopID: String?
  var page: PageText

  var workshopTxt: URL { folder.appendingPathComponent("workshop.txt") }
  var contents: URL { folder.appendingPathComponent("Contents") }
  var optionsFile: URL { folder.appendingPathComponent("workshop-manager.json") }

  /// App-only settings kept next to workshop.txt (the game ignores the file).
  struct Options: Codable, Equatable {
    /// Preview image file name in the project folder.
    var preview = "preview.png"
    /// true: Steam's limits (PNG/JPG/GIF, any size, under 1 MB). false: the game's (square 256/512 PNG).
    var steamPreviewRules = false
  }
  var options = Options()

  var preview: URL { folder.appendingPathComponent(options.preview) }

  func saveOptions() throws {
    if options == Options() {
      try? FileManager.default.removeItem(at: optionsFile)
    } else {
      let e = JSONEncoder()
      e.outputFormatting = [.prettyPrinted, .sortedKeys]
      try e.encode(options).write(to: optionsFile, options: .atomic)
    }
  }

  /// Files to upload and files left out by .workshopignore.
  func uploadFiles() -> UploadFiles {
    UploadFiles(contents: contents, rules: IgnoreRules(project: folder, contents: contents))
  }

  init(folder: URL) {
    self.folder = folder
    page = PageText(title: "", description: "", tags: [], visibility: .public)
    reload()
  }

  /// Same parsing rules as SteamWorkshopItem.readWorkshopTxt.
  func reload() {
    var id: String?, title = "", description = "", tags: [String] = [], visibility = "public"
    var sawDescription = false
    if let text = try? String(contentsOf: workshopTxt, encoding: .utf8) {
      for raw in text.components(separatedBy: .newlines) {
        let line = raw.trimmingCharacters(in: .whitespaces)
        if line.isEmpty || line.hasPrefix("#") || line.hasPrefix("//") { continue }
        if line.hasPrefix("id=") {
          let v = String(line.dropFirst(3))
          id = v.isEmpty || UInt64(v) == nil ? nil : v
        } else if line.hasPrefix("description=") {
          if sawDescription { description += "\n" }
          description += String(line.dropFirst(12))
          sawDescription = true
        } else if line.hasPrefix("tags=") {
          tags += line.dropFirst(5).split(separator: ";").map(String.init)
        } else if line.hasPrefix("title=") {
          title = String(line.dropFirst(6))
        } else if line.hasPrefix("visibility=") {
          visibility = String(line.dropFirst(11))
        }
      }
    }
    workshopID = id
    if let d = try? Data(contentsOf: optionsFile), let o = try? JSONDecoder().decode(Options.self, from: d) {
      options = o
    } else {
      options = Options()
    }
    page = PageText(title: title, description: description, tags: tags, visibility: Visibility(word: visibility))
  }

  /// Same format as SteamWorkshopItem.writeWorkshopTxt.
  func write(page newPage: PageText, id newID: String? = nil) throws {
    let id = newID ?? workshopID ?? ""
    // The ID lines are added when the page is sent, so they never belong in workshop.txt.
    let description = id.isEmpty ? newPage.description : IDLines.removeOwn(from: newPage.description, workshopID: id)
    try backupWorkshopTxt()
    var lines = ["version=1", "id=\(id)", "title=\(newPage.title)"]
    for line in description.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
      lines.append("description=\(line)")
    }
    lines.append("tags=" + newPage.tags.joined(separator: ";"))
    lines.append("visibility=\(newPage.visibility.word)")
    try (lines.joined(separator: "\n") + "\n").write(to: workshopTxt, atomically: true, encoding: .utf8)
    reload()
  }

  /// Keeps the previous workshop.txt in
  /// ~/Library/Application Support/Zomboid Workshop Manager/backups/<project>/.
  func backupWorkshopTxt() throws {
    let fm = FileManager.default
    guard fm.fileExists(atPath: workshopTxt.path) else { return }
    let dir = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("Zomboid Workshop Manager/backups/\(id)")
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    let f = DateFormatter()
    f.dateFormat = "yyyy-MM-dd_HH-mm-ss-SSS"
    try fm.copyItem(at: workshopTxt, to: dir.appendingPathComponent("workshop-\(f.string(from: Date())).txt"))
  }

  /// The ID lines for the files in `root` (a Contents folder, or Steam's copy of one).
  /// Same folders as the game's check below.
  static func idLines(workshopID: String, root: URL) -> IDLines {
    let fm = FileManager.default
    func folders(_ u: URL) -> [URL] {
      ((try? fm.contentsOfDirectory(at: u, includingPropertiesForKeys: [.isDirectoryKey])) ?? [])
        .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
    var out = IDLines(workshopID: workshopID, modIDs: [], mapFolders: [])
    for sub in folders(root.appendingPathComponent("mods")).flatMap(folders) {
      let name = sub.lastPathComponent
      guard name == "common" || name.range(of: "^\\d+(\\.\\d+)*$", options: .regularExpression) != nil else { continue }
      if let text = try? String(contentsOf: sub.appendingPathComponent("mod.info"), encoding: .utf8),
         let line = text.components(separatedBy: .newlines).first(where: { $0.hasPrefix("id=") }) {
        let id = line.dropFirst(3).trimmingCharacters(in: .whitespaces)
        if !id.isEmpty, !out.modIDs.contains(id) { out.modIDs.append(id) }
      }
      for map in folders(sub.appendingPathComponent("media/maps"))
      where fm.fileExists(atPath: map.appendingPathComponent("map.info").path) && !out.mapFolders.contains(map.lastPathComponent) {
        out.mapFolders.append(map.lastPathComponent)
      }
    }
    return out
  }

  // MARK: the game's upload checks (SteamWorkshopItem.validateContents)

  func check(allowedTags: [String]) -> CheckResult {
    var r = CheckResult()
    let fm = FileManager.default
    func isDir(_ u: URL) -> Bool { (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
    let rules = IgnoreRules(project: folder, contents: contents)
    let files = UploadFiles(contents: contents, rules: rules)
    let contentsRoot = contents.standardizedFileURL.path + "/"
    func ignored(_ u: URL) -> Bool {
      rules.isIgnored(String(u.standardizedFileURL.path.dropFirst(contentsRoot.count)), isDirectory: isDir(u))
    }
    func entries(_ u: URL) -> [URL] {
      ((try? fm.contentsOfDirectory(at: u, includingPropertiesForKeys: [.isDirectoryKey])) ?? [])
        .filter { $0.lastPathComponent != ".DS_Store" && !ignored($0) }
        .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    if !fm.fileExists(atPath: preview.path) {
      r.fail("\(options.preview) is missing next to workshop.txt.", fix: "Click Choose Preview Image… in the top bar, or make one in the GIF Maker tab.")
    } else if options.steamPreviewRules {
      // Steam: PNG, JPG or GIF under 1 MB, any size.
      let size = (try? fm.attributesOfItem(atPath: preview.path)[.size] as? Int) ?? 0
      if size >= MediaFit.limit { r.fail("\(options.preview) is \(MediaFit.kb(size)). Steam needs it under 1 MB.", fix: "Click Reduce Size or Reduce Quality below, or pick another with Choose Preview Image… in the top bar.") }
      if !["png", "jpg", "jpeg", "gif"].contains(preview.pathExtension.lowercased()) {
        r.fail("\(options.preview): Steam previews must be PNG, JPG or GIF.", fix: "Pick a PNG, JPG or GIF with Choose Preview Image… in the top bar.")
      }
      r.warnings.append("The preview follows Steam's rules, not the game's. The in-game uploader will refuse this project; upload it from this app.")
    } else {
      // Game: PNG, at most 1,024,000 bytes, square 256 or 512 px.
      let size = (try? fm.attributesOfItem(atPath: preview.path)[.size] as? Int) ?? 0
      if size > 1_024_000 { r.fail("preview.png is \(size / 1024) KB. The game allows at most 1000 KB.", fix: "Click Reduce Size or Reduce Quality below (it then follows Steam's rules), or pick another with Choose Preview Image… in the top bar.") }
      if let rep = NSImageRep(contentsOf: preview) {
        let w = rep.pixelsWide, h = rep.pixelsHigh
        if w != h || (w != 256 && w != 512) { r.fail("preview.png is \(w)×\(h). It must be 256×256 or 512×512.", fix: "Resize it, or pick it again with Choose Preview Image… in the top bar. Images of other sizes then use Steam's rules.") }
      } else {
        r.fail("preview.png is not a readable PNG.", fix: "Pick another image with Choose Preview Image… in the top bar.")
      }
    }

    if page.title.trimmingCharacters(in: .whitespaces).isEmpty { r.fail("The title is empty.", fix: "Type a title in the Details tab, then click Save to workshop.txt.") }
    if page.title == "Mod Template" { r.warnings.append("The game always uploads an item titled \"Mod Template\" as private.") }
    let allowed = Set(allowedTags.map { $0.lowercased() })
    if !allowed.isEmpty {
      for t in page.tags where !allowed.contains(t.lowercased()) {
        r.warnings.append("Tag \"\(t)\" is not in the game's tag list.")
      }
    }
    let blocks = countIDBlocks(page.description)
    if blocks > 0 {
      r.warnings.append("workshop.txt's description already contains \(blocks) \"Workshop ID:\" block(s). The game adds one on every upload, so they pile up on Steam. Use \"Clean description\" to remove them.")
    }

    guard isDir(contents) else {
      r.fail("The Contents folder is missing.", fix: "Create a Contents folder next to workshop.txt, with your mod in Contents/mods/<your mod>/.")
      return r
    }
    let top = entries(contents)
    if top.isEmpty { r.fail("The Contents folder is empty.", fix: "Put your mod in Contents/mods/<your mod>/. If it is already there, check that .workshopignore does not leave it out.") }
    for item in top {
      guard isDir(item) else {
        r.fail("Contents/\(item.lastPathComponent): only folders are allowed directly in Contents.", fix: "Move this file into your mod's folder, delete it, or leave it out with .workshopignore.")
        continue
      }
      switch item.lastPathComponent {
      case "buildings", "creative": break
      case "mods":
        let mods = entries(item)
        if mods.isEmpty { r.fail("Contents/mods is empty.", fix: "Put your mod's folder in Contents/mods. If it is already there, check that .workshopignore does not leave it out.") }
        for mod in mods {
          guard isDir(mod) else {
            r.fail("Contents/mods/\(mod.lastPathComponent): only mod folders are allowed in mods.", fix: "Move this file into your mod's folder, delete it, or leave it out with .workshopignore.")
            continue
          }
          var foundInfo = false
          for sub in entries(mod) where isDir(sub) {
            let name = sub.lastPathComponent
            // "common" or a game-version folder such as "42" or "42.12".
            guard name == "common" || name.range(of: "^\\d+(\\.\\d+)*$", options: .regularExpression) != nil else { continue }
            let info = sub.appendingPathComponent("mod.info")
            if fm.fileExists(atPath: info.path) {
              foundInfo = true
              let text = (try? String(contentsOf: info, encoding: .utf8)) ?? ""
              let idLine = text.components(separatedBy: .newlines).first { $0.hasPrefix("id=") }
              let modID = idLine.map { String($0.dropFirst(3)).trimmingCharacters(in: .whitespaces) } ?? ""
              if modID.isEmpty {
                r.fail("\(mod.lastPathComponent)/\(name)/mod.info has no id= line.", fix: "Open this mod.info in a text editor and add a line such as id=MyModID.")
              } else if !r.modIDs.contains(modID) {
                r.modIDs.append(modID)
              }
              if let req = text.components(separatedBy: .newlines).first(where: { $0.hasPrefix("require=") }) {
                for part in req.dropFirst(8).split(separator: ",") {
                  let id = part.replacingOccurrences(of: "\\", with: "").trimmingCharacters(in: .whitespaces)
                  if !id.isEmpty, !r.requires.contains(id) { r.requires.append(id) }
                }
              }
            }
            let maps = sub.appendingPathComponent("media/maps")
            for map in entries(maps) where isDir(map) {
              if fm.fileExists(atPath: map.appendingPathComponent("map.info").path) {
                if !r.mapFolders.contains(map.lastPathComponent) { r.mapFolders.append(map.lastPathComponent) }
              } else {
                r.fail("Map folder \(map.lastPathComponent) has no map.info.", fix: "Add a map.info file to this map folder, or remove the folder if it is not a map.")
              }
            }
          }
          if !foundInfo {
            r.fail("Contents/mods/\(mod.lastPathComponent) has no mod.info in common/ or a version folder like 42/.", fix: "Add a mod.info file with an id= line to this mod's common/ or 42/ folder.")
          }
        }
      default:
        r.fail("Contents/\(item.lastPathComponent): only buildings/, creative/ and mods/ are allowed in Contents.", fix: "Move this folder into your mod's folder, delete it, or leave it out with .workshopignore.")
      }
    }

    // Blocked file types (SteamWorkshopItem.validateFileTypes); excluded files don't count.
    let blocked = [".exe", ".dll", ".bat", ".app", ".dylib", ".sh", ".so", ".zip"]
    for rel in files.included.keys.sorted() {
      let name = (rel as NSString).lastPathComponent
      if name.lowercased().hasSuffix("pyramid.zip") { continue }
      if blocked.contains(where: { name.hasSuffix($0) }) {
        r.fail("\(rel): the game does not allow \(blocked.joined(separator: " ")) files.", fix: "Delete this file, or add it to .workshopignore.")
      }
    }
    // The game loads your local Contents, so an excluded file the game uses
    // exists for you but not for the server: "File doesn't exist on the server".
    let risky = files.excluded.filter { p in
      ["/media/lua/", "/media/scripts/"].contains { p.contains($0) } && !p.hasSuffix("/") || p.hasSuffix("/media/") || p.hasSuffix("/lua/")
    }
    for p in risky.prefix(5) {
      r.warnings.append("\(p) is excluded from the upload but the game loads it from your local copy. Players will be missing it and you may be kicked for a checksum mismatch.")
    }
    r.excluded = files.excluded
    return r
  }
}

// MARK: file differences

struct FileDifference: Identifiable, Hashable {
  enum Kind: String { case changed = "Changed", notOnSteam = "Only on your Mac", onlyOnSteam = "Only on Steam" }
  var kind: Kind
  var path: String
  var id: String { kind.rawValue + path }
}

/// How the preview image differs from the one on Steam; nil when it doesn't, or
/// when that can't be told. Steam's preview URL ends with the image's SHA-1.
func comparePreview(local: URL, steamURL: String) -> FileDifference? {
  guard let data = try? Data(contentsOf: local) else { return nil }
  if steamURL.isEmpty { return FileDifference(kind: .notOnSteam, path: local.lastPathComponent) }
  guard let onSteam = steamURL.split(separator: "/").last,
        onSteam.range(of: "^[0-9A-Fa-f]{40}$", options: .regularExpression) != nil else { return nil }
  let here = Insecure.SHA1.hash(data: data).map { String(format: "%02x", $0) }.joined()
  return here == onSteam.lowercased() ? nil : FileDifference(kind: .changed, path: local.lastPathComponent)
}

func listFiles(_ root: URL) -> [String: URL] {
  var out: [String: URL] = [:]
  guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey]) else { return out }
  let base = root.standardizedFileURL.path + "/"
  for case let u as URL in walker {
    if u.lastPathComponent == ".DS_Store" { continue }
    if (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { continue }
    out[u.standardizedFileURL.path.replacingOccurrences(of: base, with: "")] = u
  }
  return out
}

func compareFolders(local: [String: URL], steam: URL) -> [FileDifference] {
  let a = local, b = listFiles(steam)
  var out: [FileDifference] = []
  for (path, url) in a {
    if let other = b[path] {
      if !FileManager.default.contentsEqual(atPath: url.path, andPath: other.path) { out.append(.init(kind: .changed, path: path)) }
    } else {
      out.append(.init(kind: .notOnSteam, path: path))
    }
  }
  for path in b.keys where a[path] == nil { out.append(.init(kind: .onlyOnSteam, path: path)) }
  return out.sorted { $0.path < $1.path }
}
