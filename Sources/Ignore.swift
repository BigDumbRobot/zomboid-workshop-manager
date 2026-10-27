// .workshopignore support: files left out of an upload.
//
// Same idea as .gitignore, and compatible with the ZBetterWorkshopUpload mod:
// - a .workshopignore can sit in the project folder (next to workshop.txt) or
//   in any folder inside Contents; its patterns apply to that folder and below
// - blank lines and lines starting with # are skipped
// - `*` matches within one path part, `**` across parts, `?` one character
// - a pattern without a slash matches a file or folder name at any depth
// - a pattern with a slash (or a leading /) matches the path from the ignore file's folder
// - a trailing / matches folders only; a leading ! brings back something excluded earlier

import Foundation

struct IgnoreRules {
  struct Rule {
    var base: String        // folder of the .workshopignore, relative to Contents ("" = Contents or above)
    var regex: NSRegularExpression
    var anchored: Bool
    var dirOnly: Bool
    var negate: Bool
    var source: String      // pattern as written, for display
  }

  /// Junk nobody wants on the Workshop, always left out.
  static let builtIn = [".DS_Store", ".git", ".gitignore", ".gitattributes", ".gitmodules", ".workshopignore",
                        ".gradle", ".idea", ".vscode", "Thumbs.db", "desktop.ini", "*.log", "*.tmp", "*.swp", "*~"]

  var rules: [Rule] = []

  /// Reads built-in rules, `<project>/.workshopignore`, and every .workshopignore inside Contents.
  init(project: URL, contents: URL) {
    for p in IgnoreRules.builtIn { add(p, base: "") }
    load(project.appendingPathComponent(".workshopignore"), base: "")
    let fm = FileManager.default
    if let walker = fm.enumerator(at: contents, includingPropertiesForKeys: nil) {
      let root = contents.standardizedFileURL.path + "/"
      for case let u as URL in walker where u.lastPathComponent == ".workshopignore" {
        let dir = u.deletingLastPathComponent().standardizedFileURL.path + "/"
        load(u, base: String(dir.dropFirst(root.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/")))
      }
    }
  }

  var userRuleCount: Int { rules.count - IgnoreRules.builtIn.count }

  private mutating func load(_ file: URL, base: String) {
    guard let text = try? String(contentsOf: file, encoding: .utf8) else { return }
    for line in text.components(separatedBy: .newlines) { add(line, base: base) }
  }

  private mutating func add(_ raw: String, base: String) {
    var p = raw.trimmingCharacters(in: .whitespaces)
    if p.isEmpty || p.hasPrefix("#") { return }
    var negate = false
    if p.hasPrefix("!") { negate = true; p.removeFirst() }
    if p.hasPrefix("\\") { p.removeFirst() }
    var dirOnly = false
    if p.hasSuffix("/") { dirOnly = true; p.removeLast() }
    let anchored = p.contains("/")
    if p.hasPrefix("/") { p.removeFirst() }
    if p.isEmpty { return }
    guard let re = try? NSRegularExpression(pattern: "^" + IgnoreRules.globToRegex(p) + "$") else { return }
    rules.append(Rule(base: base, regex: re, anchored: anchored, dirOnly: dirOnly, negate: negate, source: raw))
  }

  static func globToRegex(_ glob: String) -> String {
    var out = ""
    var chars = Array(glob)[...]
    while let c = chars.first {
      chars = chars.dropFirst()
      switch c {
      case "*":
        if chars.first == "*" {
          chars = chars.dropFirst()
          if chars.first == "/" { chars = chars.dropFirst(); out += "(?:.*/)?" } else { out += ".*" }
        } else {
          out += "[^/]*"
        }
      case "?": out += "[^/]"
      case ".", "+", "(", ")", "^", "$", "|", "{", "}", "[", "]", "\\": out += "\\" + String(c)
      default: out.append(c)
      }
    }
    return out
  }

  /// Whether a path (relative to Contents) is left out. A file inside an
  /// excluded folder is excluded too.
  func isIgnored(_ path: String, isDirectory: Bool) -> Bool {
    let parts = path.split(separator: "/").map(String.init)
    // Check each parent folder first: an excluded folder excludes everything in it.
    for i in 0..<parts.count {
      let sub = parts[0...i].joined(separator: "/")
      let isDir = i < parts.count - 1 || isDirectory
      if matches(sub, isDirectory: isDir) { return true }
    }
    return false
  }

  private func matches(_ path: String, isDirectory: Bool) -> Bool {
    var ignored = false
    for r in rules {
      if r.dirOnly && !isDirectory { continue }
      var rel = path
      if !r.base.isEmpty {
        guard path.hasPrefix(r.base + "/") else { continue }
        rel = String(path.dropFirst(r.base.count + 1))
      }
      let target = r.anchored ? rel : String(rel.split(separator: "/").last ?? "")
      if r.regex.firstMatch(in: target, range: NSRange(target.startIndex..., in: target)) != nil {
        ignored = !r.negate
      }
    }
    return ignored
  }
}

/// Every file in Contents that will be uploaded, and every one that is left out.
struct UploadFiles {
  var included: [String: URL] = [:]
  var excluded: [String] = []

  init(contents: URL, rules: IgnoreRules) {
    let fm = FileManager.default
    guard let walker = fm.enumerator(at: contents, includingPropertiesForKeys: [.isDirectoryKey]) else { return }
    let root = contents.standardizedFileURL.path + "/"
    for case let u as URL in walker {
      let rel = String(u.standardizedFileURL.path.dropFirst(root.count))
      let isDir = (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
      if rules.isIgnored(rel, isDirectory: isDir) {
        if u.lastPathComponent != ".DS_Store" { excluded.append(isDir ? rel + "/" : rel) }
        if isDir { walker.skipDescendants() }
        continue
      }
      if !isDir { included[rel] = u }
    }
    excluded.sort()
  }

  /// Copies the included files to a fresh folder for upload (APFS clones, so it is fast and takes no space).
  func stage(at dir: URL) throws {
    let fm = FileManager.default
    try? fm.removeItem(at: dir)
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    for (rel, src) in included {
      let dst = dir.appendingPathComponent(rel)
      try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
      try fm.copyItem(at: src, to: dst)
    }
  }
}
