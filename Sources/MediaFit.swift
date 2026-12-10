// Steam's rules for preview and gallery images (PNG, JPG or GIF under 1 MB),
// and two ways to make a file fit: smaller in pixels, or lower in quality
// (JPEG compression for pictures, fewer frames for GIFs). The original is
// never changed; the result is a new file.

import AppKit
import ImageIO
import UniformTypeIdentifiers

enum MediaFit {
  /// Steam refuses preview and gallery files of 1 MB or more. Kept a little under to be safe.
  static let limit = 1_000_000
  static let formats = ["png", "jpg", "jpeg", "gif"]

  struct Info { var bytes: Int; var width: Int; var height: Int; var frames: Int }

  static func info(_ url: URL) -> Info? {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(src) > 0,
          let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return nil }
    let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
    return Info(bytes: bytes, width: props[kCGImagePropertyPixelWidth] as? Int ?? 0,
                height: props[kCGImagePropertyPixelHeight] as? Int ?? 0, frames: CGImageSourceGetCount(src))
  }

  /// Why Steam would refuse this file, or nil if it's fine.
  static func problem(_ url: URL) -> String? {
    let name = url.lastPathComponent
    guard formats.contains(url.pathExtension.lowercased()) else { return "\(name) isn't a PNG, JPG or GIF." }
    guard let i = info(url) else { return "\(name) can't be read as an image." }
    if i.bytes >= limit { return "\(name) is \(kb(i.bytes)). Steam needs it under 1 MB." }
    return nil
  }

  static func kb(_ bytes: Int) -> String {
    bytes >= 1_000_000 ? String(format: "%.1f MB", Double(bytes) / 1_000_000) : "\(bytes / 1000) KB"
  }

  static func isGIF(_ url: URL) -> Bool { url.pathExtension.lowercased() == "gif" }

  /// Where fixed copies go. Kept, because queued gallery images point at them until they're sent.
  static func outputFolder() throws -> URL {
    let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("Zomboid Workshop Manager/steam-ready/\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }

  enum Way { case size, quality }

  /// Makes a copy that fits Steam's limit, keeping the file name (the extension
  /// becomes .jpg when a PNG is compressed). Throws if it can't get small enough.
  static func fit(_ url: URL, way: Way) throws -> URL {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(src) > 0 else {
      throw fail("\(url.lastPathComponent) can't be read as an image.")
    }
    let base = url.deletingPathExtension().lastPathComponent
    let dir = try outputFolder()
    let data: Data
    let ext: String
    if isGIF(url) {
      var frames = gifFrames(src)
      guard let first = frames.first?.image else { throw fail("\(url.lastPathComponent) can't be read as an image.") }
      ext = "gif"
      switch way {
      case .size: data = try shrink(first) { scale in try encodeGIF(frames.map { ($0.image.scaled(scale), $0.delay) }) }
      case .quality:
        // Drop every other frame (keeping the timing) until it fits.
        var out = try encodeGIF(frames.map { ($0.image, $0.delay) })
        while out.count >= limit {
          guard frames.count > 2 else { throw fail("\(url.lastPathComponent) is still \(kb(out.count)) with 2 frames. Use Reduce Size instead.") }
          var kept: [(image: CGImage, delay: Double)] = []
          for i in stride(from: 0, to: frames.count, by: 2) {
            kept.append((frames[i].image, frames[i].delay + (i + 1 < frames.count ? frames[i + 1].delay : 0)))
          }
          frames = kept
          out = try encodeGIF(frames.map { ($0.image, $0.delay) })
        }
        data = out
      }
    } else {
      guard let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else { throw fail("\(url.lastPathComponent) can't be read as an image.") }
      switch way {
      case .size:
        ext = url.pathExtension.lowercased() == "png" ? "png" : "jpg"
        data = try shrink(image) { scale in try encode(image.scaled(scale), jpeg: ext == "jpg" ? 0.92 : nil) }
      case .quality:
        ext = "jpg"
        var out = Data()
        for q in stride(from: 0.92, through: 0.4, by: -0.08) {
          out = try encode(image, jpeg: q)
          if out.count < limit { break }
        }
        guard out.count < limit else { throw fail("\(url.lastPathComponent) is still \(kb(out.count)) at low quality. Use Reduce Size instead.") }
        data = out
      }
    }
    let target = dir.appendingPathComponent("\(base).\(ext)")
    try data.write(to: target, options: .atomic)
    return target
  }

  /// Scales down in 10% steps until `make` fits, or the picture gets too small.
  private static func shrink(_ first: CGImage, _ make: (Double) throws -> Data) throws -> Data {
    var scale = 1.0
    while true {
      let out = try make(scale)
      if out.count < limit { return out }
      scale *= 0.9
      if Double(min(first.width, first.height)) * scale < 128 {
        throw fail("It's still \(kb(out.count)) at \(Int(Double(first.width) * scale)) px wide. Try Reduce Quality, or a shorter GIF.")
      }
    }
  }

  static func gifFrames(_ src: CGImageSource) -> [(image: CGImage, delay: Double)] {
    (0..<CGImageSourceGetCount(src)).compactMap { i in
      guard let img = CGImageSourceCreateImageAtIndex(src, i, nil) else { return nil }
      let gif = (CGImageSourceCopyPropertiesAtIndex(src, i, nil) as? [CFString: Any])?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
      let delay = (gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double) ?? (gif?[kCGImagePropertyGIFDelayTime] as? Double) ?? 0.1
      return (img, delay > 0 ? delay : 0.1)
    }
  }

  static func encodeGIF(_ frames: [(CGImage, Double)]) throws -> Data {
    let data = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(data, UTType.gif.identifier as CFString, frames.count, nil) else {
      throw fail("Could not create the GIF.")
    }
    CGImageDestinationSetProperties(dest, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
    for (f, delay) in frames {
      CGImageDestinationAddImage(dest, f, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay,
                                                                         kCGImagePropertyGIFUnclampedDelayTime: delay]] as CFDictionary)
    }
    guard CGImageDestinationFinalize(dest) else { throw fail("Could not write the GIF.") }
    return data as Data
  }

  static func encode(_ image: CGImage, jpeg quality: Double?) throws -> Data {
    let data = NSMutableData()
    let type = quality == nil ? UTType.png : UTType.jpeg
    guard let dest = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { throw fail("Could not create the image.") }
    var props: [CFString: Any] = [:]
    if let quality { props[kCGImageDestinationLossyCompressionQuality] = quality }
    // JPEG has no transparency, so flatten onto white.
    CGImageDestinationAddImage(dest, quality == nil ? image : image.flattened(), props as CFDictionary)
    guard CGImageDestinationFinalize(dest) else { throw fail("Could not write the image.") }
    return data as Data
  }

  static func fail(_ text: String) -> NSError {
    NSError(domain: "MediaFit", code: 1, userInfo: [NSLocalizedDescriptionKey: text])
  }
}

extension CGImage {
  /// A smoothly resampled copy at `scale` of this size (1 returns self).
  func scaled(_ scale: Double) -> CGImage {
    scale >= 0.999 ? self : resized(width: max(1, Int(Double(width) * scale)), height: max(1, Int(Double(height) * scale)))
  }

  func resized(width w: Int, height h: Int) -> CGImage {
    guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return self }
    ctx.interpolationQuality = .high
    ctx.draw(self, in: CGRect(x: 0, y: 0, width: w, height: h))
    return ctx.makeImage() ?? self
  }

  func flattened() -> CGImage {
    guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return self }
    ctx.setFillColor(.white)
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    ctx.draw(self, in: CGRect(x: 0, y: 0, width: width, height: height))
    return ctx.makeImage() ?? self
  }
}
