// Reads tile sprites from Project Zomboid's texture packs (media/texturepacks/*.pack).
//
// Layout: [ "PZPK" int version ] int pageCount, then per page:
//   string name, int spriteCount, int hasAlpha,
//   per sprite: string name, int x, y, w, h (in the page), int offsetX, offsetY, frameW, frameH,
//   then the page PNG: version 1 gives its length first; older packs end it with 0xDEADBEEF.
// Strings are an int length followed by the bytes.

import AppKit

final class TilePacks {
  struct Sprite {
    var page: Int
    var rect: CGRect        // in the page image
    var offset: CGPoint     // where the trimmed image sits in the full frame
    var frame: CGSize       // full frame size (128×256 for normal 2x tiles)
  }

  private struct Page { var file: Int; var range: Range<Int> }

  private var files: [Data] = []
  private var pages: [Page] = []
  private var sprites: [String: Sprite] = [:]
  private var pageImages: [Int: CGImage] = [:]
  private var cache: [String: CGImage] = [:]
  private let lock = NSLock()

  /// Loads the 2x tile packs the backdrops use.
  static func load(media: URL) -> TilePacks? {
    let dir = media.appendingPathComponent("texturepacks")
    let t = TilePacks()
    for name in ["Tiles2x.floor.pack", "Tiles2x.pack", "JumboTrees2x.pack"] {
      guard let d = try? Data(contentsOf: dir.appendingPathComponent(name), options: .alwaysMapped) else { continue }
      t.read(d)
    }
    return t.sprites.isEmpty ? nil : t
  }

  var count: Int { sprites.count }
  func has(_ name: String) -> Bool { sprites[name] != nil }
  func sprite(_ name: String) -> Sprite? { sprites[name] }

  private func read(_ d: Data) {
    let file = files.count
    files.append(d)
    d.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
      let b = raw.bindMemory(to: UInt8.self)
      var p = 0
      func i32() -> Int {
        guard p + 4 <= b.count else { p = b.count; return 0 }
        let v = Int(Int32(bitPattern: UInt32(b[p]) | UInt32(b[p + 1]) << 8 | UInt32(b[p + 2]) << 16 | UInt32(b[p + 3]) << 24))
        p += 4
        return v
      }
      func str() -> String {
        let n = i32()
        guard n >= 0, p + n <= b.count else { p = b.count; return "" }
        defer { p += n }
        return String(decoding: UnsafeBufferPointer(rebasing: b[p..<(p + n)]), as: UTF8.self)
      }
      var version = 0
      if b.count > 8, b[0] == 0x50, b[1] == 0x5A, b[2] == 0x50, b[3] == 0x4B { p = 4; version = i32() }
      let pageCount = i32()
      for _ in 0..<max(pageCount, 0) {
        guard p < b.count else { break }
        _ = str()
        let n = i32()
        _ = i32()
        let pageIndex = pages.count
        for _ in 0..<max(n, 0) {
          let name = str()
          let v = (0..<8).map { _ in i32() }
          sprites[name] = Sprite(page: pageIndex,
                                 rect: CGRect(x: v[0], y: v[1], width: v[2], height: v[3]),
                                 offset: CGPoint(x: v[4], y: v[5]),
                                 frame: CGSize(width: v[6], height: v[7]))
        }
        if version >= 1 {
          let len = i32()
          pages.append(Page(file: file, range: p..<min(p + len, b.count)))
          p += len
        } else {
          // scan for the end marker EF BE AD DE
          var q = p
          while q + 3 < b.count && !(b[q] == 0xEF && b[q + 1] == 0xBE && b[q + 2] == 0xAD && b[q + 3] == 0xDE) { q += 1 }
          pages.append(Page(file: file, range: p..<q))
          p = q + 4
        }
      }
    }
  }

  private func pageImage(_ i: Int) -> CGImage? {
    if let img = pageImages[i] { return img }
    let pg = pages[i]
    let data = files[pg.file].subdata(in: pg.range) as CFData
    guard let src = CGImageSourceCreateWithData(data, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
    pageImages[i] = img
    return img
  }

  /// The sprite's trimmed image (place it at `offset` inside its frame).
  func image(_ name: String) -> CGImage? {
    lock.lock(); defer { lock.unlock() }
    if let c = cache[name] { return c }
    guard let s = sprites[name], let page = pageImage(s.page), let img = page.cropping(to: s.rect) else { return nil }
    cache[name] = img
    return img
  }

  /// Names of every sprite in a sheet, e.g. "fencing_01" → fencing_01_0, fencing_01_1…
  func sheet(_ prefix: String) -> [String] {
    sprites.keys.filter { $0.hasPrefix(prefix + "_") && Int($0.dropFirst(prefix.count + 1)) != nil }
      .sorted { Int($0.dropFirst(prefix.count + 1))! < Int($1.dropFirst(prefix.count + 1))! }
  }
}
