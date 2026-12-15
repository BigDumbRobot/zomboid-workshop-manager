// The extra images and YouTube videos on a Workshop page. They live only on
// Steam (workshop.txt has no place for them), so the list shown is Steam's,
// with changes queued here until they are sent.

import AppKit
import SwiftUI
import WebKit

struct PendingMedia: Equatable {
  var images: [URL] = []
  var videos: [String] = []
  var remove: Set<SteamMedia> = []
  /// The new order of what's on Steam, when it was changed.
  var order: [SteamMedia]?
  var isEmpty: Bool { images.isEmpty && videos.isEmpty && remove.isEmpty && order == nil }

  var summary: [String] {
    (order == nil ? [] : ["• Change the order"])
      + images.map { "• Add image \($0.lastPathComponent)" }
      + videos.map { "• Add YouTube video \($0)" }
      + remove.sorted { $0.index < $1.index }.map { "• Remove \($0.label)" }
  }

  /// What a send has to do to get from `before` to this. Entries from the
  /// first one that moves or goes are taken off; the moved ones are added back.
  func plan(from before: [SteamMedia]) -> (remove: [SteamMedia], readd: [SteamMedia]) {
    // Without a new order, entries can simply be removed where they are.
    guard let order else { return (before.filter { remove.contains($0) }, []) }
    let kept = order.filter { !remove.contains($0) }
    var k = 0
    while k < before.count, k < kept.count, before[k] == kept[k] { k += 1 }
    let off = Array(before[k...])
    return (off, Array(kept[k...]))
  }
}

extension SteamMedia {
  var label: String {
    isVideo ? "YouTube video \(value)" : "image \(index + 1)" + (fileName.isEmpty ? "" : " (\(fileName))")
  }
}

/// The video id in a YouTube link (watch, youtu.be, shorts, embed, live) or a bare id.
func youtubeID(_ text: String) -> String? {
  let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
  func valid(_ s: String) -> Bool {
    s.count == 11 && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
  }
  if valid(t) { return t }
  guard let c = URLComponents(string: t.contains("://") ? t : "https://" + t), let host = c.host?.lowercased() else { return nil }
  let parts = c.path.split(separator: "/").map(String.init)
  var candidate: String?
  if host == "youtu.be" || host.hasSuffix(".youtu.be") {
    candidate = parts.first
  } else if host.hasSuffix("youtube.com") || host.hasSuffix("youtube-nocookie.com") {
    if let v = c.queryItems?.first(where: { $0.name == "v" })?.value { candidate = v }
    else if parts.count >= 2, ["shorts", "embed", "live", "v"].contains(parts[0]) { candidate = parts[1] }
  }
  return candidate.flatMap { valid($0) ? $0 : nil }
}

/// One thing in the gallery: on Steam now, or waiting to be sent.
enum MediaEntry: Hashable {
  case steam(SteamMedia), image(URL), video(String)

  var isVideo: Bool {
    switch self {
    case .steam(let m): return m.isVideo
    case .image: return false
    case .video: return true
    }
  }
  var youtube: String? {
    switch self {
    case .steam(let m): return m.isVideo ? m.value : nil
    case .image: return nil
    case .video(let id): return id
    }
  }
}

/// The mod's media, laid out as on its Workshop page: a large player with a
/// strip of thumbnails, and the main preview on the right.
struct MediaBox: View {
  @EnvironmentObject var store: Store
  @ObservedObject var item: ItemState
  @State private var videoText = ""
  @State private var videoError: String?
  /// What was on Steam and queued when the confirmation opened.
  @State private var review: (shown: [SteamMedia], pending: PendingMedia)?
  @State private var fitting = false
  @State private var selected: MediaEntry?
  @State private var playing = false

  var pending: PendingMedia { item.pendingMedia }

  /// Steam shows every video first, then every image, each in its saved order.
  var entries: [MediaEntry] {
    let order = pending.order ?? item.steam?.media ?? []
    return order.filter(\.isVideo).map { .steam($0) } + pending.videos.map { .video($0) }
      + order.filter { !$0.isVideo }.map { .steam($0) } + pending.images.map { .image($0) }
  }

  var current: MediaEntry? { selected.flatMap { entries.contains($0) ? $0 : nil } ?? entries.first }

  /// The main preview on Steam, or the local one before publishing.
  var mainPreview: URL {
    if let s = item.steam, s.result == 1, let u = URL(string: s.previewURL), !s.previewURL.isEmpty { return u }
    return item.project.preview
  }

  var body: some View {
    GroupBox {
      VStack(alignment: .leading, spacing: 14) {
        gallery
        if let p = item.previewChange {
          HStack(spacing: 10) {
            AnimatedImage(url: item.project.preview).frame(width: 64, height: 64)
            Text("Your main preview (\(p.path)) isn't on Steam yet. It goes with the next upload.").foregroundStyle(.orange)
          }
        }
        if item.project.workshopID == nil {
          Text("You can add more images and videos after the mod's first upload.").foregroundStyle(.secondary)
        } else if item.steam?.media == nil {
          Text("Not checked on Steam yet.").foregroundStyle(.secondary)
        } else {
          Divider()
          controls
          Text("This is how the Workshop page shows them: videos first, then images. They're kept on Steam only and are sent on their own, not with uploads.")
            .font(.caption).foregroundStyle(.secondary)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(6)
    } label: {
      Label("Images and Videos", systemImage: "photo.on.rectangle")
    }
    .onChange(of: current) { playing = false }
    .sheet(isPresented: $fitting) { FitMediaSheet(item: item) { fitting = false } }
    .alert("Change images and videos on Steam?", isPresented: Binding(get: { review != nil }, set: { if !$0 { review = nil } })) {
      Button("Send to Steam") {
        if let r = review { store.sendMedia(item, reviewed: r.shown, pending: r.pending) }
        review = nil
      }
      Button("Cancel", role: .cancel) { review = nil }
    } message: {
      Text((review?.pending.summary ?? []).joined(separator: "\n")
        + "\n\nIf the list on Steam changes before this is sent, nothing is sent.")
    }
  }

  // MARK: gallery (sizes and colours from Steam's Workshop page)

  var gallery: some View {
    HStack(alignment: .top, spacing: 16) {
      VStack(alignment: .leading, spacing: 0) {
        Group {
          if let c = current { player(c) } else { AnimatedImage(url: mainPreview) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black)
        .aspectRatio(636 / 358, contentMode: .fit)
        if !entries.isEmpty {
          ScrollView(.horizontal) {
            HStack(spacing: 3) { ForEach(entries, id: \.self) { thumb($0) } }.padding(7)
          }
          .background(.black.opacity(0.5))
          if let c = current { actions(c) }
        }
      }
      .frame(minWidth: 380, maxWidth: 636)
      // Without extra images Steam shows the main preview in the player instead.
      if !entries.isEmpty {
        VStack(spacing: 6) {
          AnimatedImage(url: mainPreview).frame(width: 268, height: 268)
          Text("Main preview").font(.caption).foregroundStyle(.white.opacity(0.7))
        }
      }
    }
    .padding(.horizontal, 15).padding(.vertical, 10)
    .background(LinearGradient(colors: [Self.steamBlue.opacity(0.4), Self.steamBlue.opacity(0.2)], startPoint: .top, endPoint: .bottom))
    .background(Color(red: 0x1b / 255, green: 0x28 / 255, blue: 0x38 / 255))
    .clipShape(RoundedRectangle(cornerRadius: 3))
    .environment(\.colorScheme, .dark)
  }

  static let steamBlue = Color(red: 64 / 255, green: 128 / 255, blue: 183 / 255)

  @ViewBuilder func player(_ e: MediaEntry) -> some View {
    if let id = e.youtube {
      if playing {
        YouTubePlayer(id: id)
      } else {
        Button { playing = true } label: {
          AnimatedImage(url: URL(string: "https://img.youtube.com/vi/\(id)/hqdefault.jpg"))
            .overlay { Image(systemName: "play.circle.fill").font(.system(size: 60)).foregroundStyle(.white).shadow(radius: 4) }
        }
        .buttonStyle(.plain).help("Play").accessibilityLabel("Play video")
      }
    } else {
      switch e {
      case .steam(let m): AnimatedImage(url: URL(string: m.value + "?imw=1274&imh=716&ima=fit"))
      case .image(let url): AnimatedImage(url: url)
      case .video: EmptyView()
      }
    }
  }

  func badge(_ e: MediaEntry) -> (String, Color)? {
    switch e {
    case .steam(let m): return pending.remove.contains(m) ? ("Will be removed", .red) : nil
    case .image(let url): return MediaFit.problem(url) != nil ? ("Too big for Steam", .red) : ("New", .blue)
    case .video: return ("New", .blue)
    }
  }

  func thumb(_ e: MediaEntry) -> some View {
    let removing = { if case .steam(let m) = e { return pending.remove.contains(m) }; return false }()
    return Button { selected = e } label: {
      Group {
        if let id = e.youtube {
          AnimatedImage(url: URL(string: "https://img.youtube.com/vi/\(id)/default.jpg"))
            .overlay { Image(systemName: "play.circle.fill").font(.title).foregroundStyle(.white).shadow(radius: 3) }
        } else if case .steam(let m) = e {
          AnimatedImage(url: URL(string: m.value + "?imw=232&imh=130&ima=fit"))
        } else if case .image(let url) = e {
          AnimatedImage(url: url)
        }
      }
      .frame(width: 116, height: 65)
      .background(.black)
      .opacity(removing ? 0.4 : 1)
      .overlay(alignment: .topLeading) {
        if let b = badge(e) {
          Text(b.0).font(.caption2.bold()).padding(.horizontal, 4).padding(.vertical, 1)
            .background(b.1, in: RoundedRectangle(cornerRadius: 3)).foregroundStyle(.white).padding(3)
        }
      }
      .overlay { if e == current { Rectangle().stroke(Color(red: 0.4, green: 0.75, blue: 0.96), lineWidth: 3) } }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(caption(e))
  }

  func caption(_ e: MediaEntry) -> String {
    switch e {
    case .steam(let m): return m.isVideo ? "YouTube \(m.value)" : (m.fileName.isEmpty ? "Image \(m.index + 1)" : m.fileName)
    case .image(let url): return url.lastPathComponent
    case .video(let id): return "YouTube \(id)"
    }
  }

  /// What can be done with the one in the player.
  func actions(_ e: MediaEntry) -> some View {
    HStack {
      Text(caption(e)).font(.caption).lineLimit(1).truncationMode(.middle).foregroundStyle(.white.opacity(0.7))
      Spacer(minLength: 4)
      switch e {
      case .steam(let m):
        let removing = pending.remove.contains(m)
        Button { move(m, by: -1) } label: { Image(systemName: "chevron.left") }
          .help("Move earlier").accessibilityLabel("Move earlier").disabled(neighbour(m, -1) == nil)
        Button { move(m, by: 1) } label: { Image(systemName: "chevron.right") }
          .help("Move later").accessibilityLabel("Move later").disabled(neighbour(m, 1) == nil)
        if let link = m.link { Button(m.isVideo ? "Open on YouTube" : "Open Image") { NSWorkspace.shared.open(link) } }
        Button(removing ? "Keep" : "Remove") {
          if removing { item.pendingMedia.remove.remove(m) } else { item.pendingMedia.remove.insert(m) }
        }
      case .image(let url): Button("Don't Add") { item.pendingMedia.images.removeAll { $0 == url } }
      case .video(let id): Button("Don't Add") { item.pendingMedia.videos.removeAll { $0 == id } }
      }
    }
    .controlSize(.small)
    .padding(8)
  }

  // MARK: controls

  var controls: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Button("Add Images…") { pickImages() }
        TextField("YouTube link", text: $videoText).frame(maxWidth: 320).onSubmit(addVideo)
        Button("Add Video") { addVideo() }.disabled(videoText.trimmingCharacters(in: .whitespaces).isEmpty)
        Spacer()
        Button("Discard Changes") { item.pendingMedia = PendingMedia() }.disabled(pending.isEmpty)
        Button("Send to Steam…") {
          // Steam refuses files of 1 MB or more: make them fit before anything is sent.
          if pending.images.contains(where: { MediaFit.problem($0) != nil }) { fitting = true }
          else { review = (item.steam?.media ?? [], pending) }
        }
          .tint(.orange).buttonStyle(.borderedProminent)
          .disabled(pending.isEmpty || item.steam == nil)
      }
      if let videoError { Text(videoError).font(.caption).foregroundStyle(.red) }
    }
  }

  /// The next video (or image) in that direction. The two kinds never mix on the page.
  func neighbour(_ m: SteamMedia, _ step: Int) -> SteamMedia? {
    let same = (pending.order ?? item.steam?.media ?? []).filter { $0.isVideo == m.isVideo }
    guard let i = same.firstIndex(of: m), same.indices.contains(i + step) else { return nil }
    return same[i + step]
  }

  func move(_ m: SteamMedia, by step: Int) {
    guard let media = item.steam?.media, let other = neighbour(m, step) else { return }
    var order = pending.order ?? media
    guard let i = order.firstIndex(of: m), let j = order.firstIndex(of: other) else { return }
    order.swapAt(i, j)
    item.pendingMedia.order = order == media ? nil : order
    selected = .steam(m)
  }

  func addVideo() {
    guard let id = youtubeID(videoText) else {
      videoError = "That isn't a YouTube link or video id."
      return
    }
    if item.steam?.media?.contains(where: { $0.isVideo && $0.value == id }) == true || pending.videos.contains(id) {
      videoError = "That video is already on the page."
      return
    }
    item.pendingMedia.videos.append(id)
    selected = .video(id)
    videoText = ""
    videoError = nil
  }

  func pickImages() {
    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = true
    panel.allowedContentTypes = [.png, .jpeg, .gif]
    panel.message = "Choose screenshots or other images to show under the main preview on the Workshop page."
    guard panel.runModal() == .OK else { return }
    for url in panel.urls where !pending.images.contains(url) && NSImageRep(contentsOf: url) != nil {
      item.pendingMedia.images.append(url)
      selected = .image(url)
    }
  }
}

/// A picture from the web or a file that fits its frame and plays if it's a GIF.
struct AnimatedImage: NSViewRepresentable {
  var url: URL?

  func makeCoordinator() -> Coordinator { Coordinator() }
  func makeNSView(context: Context) -> NSImageView {
    let v = NSImageView()
    v.imageScaling = .scaleProportionallyUpOrDown
    v.animates = true
    // The SwiftUI frame decides the size, not the picture.
    for axis in [NSLayoutConstraint.Orientation.horizontal, .vertical] {
      v.setContentHuggingPriority(.init(1), for: axis)
      v.setContentCompressionResistancePriority(.init(1), for: axis)
    }
    return v
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSImageView, context: Context) -> CGSize? {
    proposal.replacingUnspecifiedDimensions(by: CGSize(width: 100, height: 100))
  }

  func updateNSView(_ v: NSImageView, context: Context) {
    // A local file can change under the same name.
    let stamp = url.flatMap { $0.isFileURL ? (try? FileManager.default.attributesOfItem(atPath: $0.path))?[.modificationDate] as? Date : nil }
    let key = "\(url?.absoluteString ?? "") \(stamp?.timeIntervalSince1970 ?? 0)"
    let c = context.coordinator
    guard c.key != key else { return }
    c.key = key
    c.task?.cancel()
    v.image = nil
    guard let url else { return }
    if url.isFileURL { v.image = NSImage(contentsOf: url); return }
    c.task = Task { @MainActor [weak v] in
      guard let (d, _) = try? await URLSession.shared.data(from: url), !Task.isCancelled, c.key == key else { return }
      v?.image = NSImage(data: d)
    }
  }

  static func dismantleNSView(_ v: NSImageView, coordinator: Coordinator) { coordinator.task?.cancel() }

  final class Coordinator {
    var key: String?
    var task: Task<Void, Never>?
  }
}

struct YouTubePlayer: NSViewRepresentable {
  var id: String

  func makeCoordinator() -> Coordinator { Coordinator() }
  func makeNSView(context: Context) -> WKWebView {
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    config.mediaTypesRequiringUserActionForPlayback = []
    let web = WKWebView(frame: .zero, configuration: config)
    web.uiDelegate = context.coordinator
    if let id = youtubeID(id) {
      // YouTube only plays inside a page that has an address, as on Steam.
      web.loadHTMLString("""
        <!doctype html><style>html,body{margin:0;height:100%;background:#000}iframe{border:0;width:100%;height:100%}</style>
        <iframe src="https://www.youtube-nocookie.com/embed/\(id)?autoplay=1" allow="autoplay; encrypted-media" referrerpolicy="strict-origin-when-cross-origin" allowfullscreen></iframe>
        """, baseURL: URL(string: "https://steamcommunity.com/"))
    }
    return web
  }
  func updateNSView(_ web: WKWebView, context: Context) {}

  /// Links that want a new window open in the browser.
  final class Coordinator: NSObject, WKUIDelegate {
    func webView(_ web: WKWebView, createWebViewWith c: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
      if let u = action.request.url, ["http", "https"].contains(u.scheme ?? "") { NSWorkspace.shared.open(u) }
      return nil
    }
  }
}

/// One file that Steam would refuse, with buttons to make a smaller copy.
/// `onFixed` gets the new file; the original is left alone.
struct FitMediaRow: View {
  var url: URL
  var onFixed: (URL) -> Void
  @State private var working = false
  @State private var error: String?

  var body: some View {
    let info = MediaFit.info(url)
    VStack(alignment: .leading, spacing: 4) {
      Label(MediaFit.problem(url) ?? "\(url.lastPathComponent) is fine.", systemImage: "xmark.octagon").foregroundStyle(.red)
      if let info {
        Text("\(info.width)×\(info.height) px" + (info.frames > 1 ? ", \(info.frames) frames" : "") + ", \(MediaFit.kb(info.bytes))")
          .font(.caption).foregroundStyle(.secondary).padding(.leading, 24)
      }
      HStack {
        Button("Reduce Size") { fix(.size) }
          .help("Make a copy with fewer pixels until it's under 1 MB. Keeps every frame.")
        Button("Reduce Quality") { fix(.quality) }
          .help(MediaFit.isGIF(url) ? "Make a copy with fewer frames (same length and size) until it's under 1 MB."
                                    : "Make a JPG copy at full size with more compression until it's under 1 MB.")
        if working { ProgressView().controlSize(.small) }
      }
      .disabled(working || info == nil)
      .padding(.leading, 24)
      if let error { Text(error).font(.caption).foregroundStyle(.red).padding(.leading, 24) }
    }
    .fixedSize(horizontal: false, vertical: true)
  }

  func fix(_ way: MediaFit.Way) {
    working = true
    error = nil
    let url = url
    DispatchQueue.global(qos: .userInitiated).async {
      let result = Result { try MediaFit.fit(url, way: way) }
      DispatchQueue.main.async {
        working = false
        switch result {
        case .success(let out): onFixed(out)
        case .failure(let e): error = e.localizedDescription
        }
      }
    }
  }
}

/// Shown instead of the send confirmation when queued images are too big for Steam.
struct FitMediaSheet: View {
  @ObservedObject var item: ItemState
  var close: () -> Void
  var bad: [URL] { item.pendingMedia.images.filter { MediaFit.problem($0) != nil } }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("Some images are too big for Steam").font(.title2.bold())
      Text("Steam only takes PNG, JPG or GIF files under 1 MB. Reduce the size or the quality of each one below before sending. Your original files aren't changed.")
        .fixedSize(horizontal: false, vertical: true)
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          ForEach(bad, id: \.self) { url in
            FitMediaRow(url: url) { fixed in
              if let i = item.pendingMedia.images.firstIndex(of: url) { item.pendingMedia.images[i] = fixed }
            }
          }
          if bad.isEmpty { Label("All images fit now. Click Send to Steam… again.", systemImage: "checkmark.circle").foregroundStyle(.green) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .frame(minHeight: 120, maxHeight: 360)
      HStack { Spacer(); Button(bad.isEmpty ? "Done" : "Close", action: close).keyboardShortcut(.defaultAction) }
    }
    .padding(20)
    .frame(width: 560)
  }
}
