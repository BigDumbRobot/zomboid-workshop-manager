// The extra images and YouTube videos on a Workshop page. They live only on
// Steam (workshop.txt has no place for them), so the list shown is Steam's,
// with changes queued here until they are sent.

import AppKit
import SwiftUI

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

struct MediaBox: View {
  @EnvironmentObject var store: Store
  @ObservedObject var item: ItemState
  @State private var videoText = ""
  @State private var videoError: String?
  /// What was on Steam and queued when the confirmation opened.
  @State private var review: (shown: [SteamMedia], pending: PendingMedia)?
  @State private var fitting = false

  private let columns = [GridItem(.adaptive(minimum: 170, maximum: 220), spacing: 12)]
  var pending: PendingMedia { item.pendingMedia }

  var body: some View {
    GroupBox {
      VStack(alignment: .leading, spacing: 10) {
        if let media = item.steam?.media {
          if media.isEmpty && pending.isEmpty {
            Text("No extra images or videos on Steam yet.").foregroundStyle(.secondary)
          }
          LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
            ForEach(pending.order ?? media, id: \.self) { m in steamTile(m) }
            ForEach(pending.images, id: \.self) { url in newImageTile(url) }
            ForEach(pending.videos, id: \.self) { v in newVideoTile(v) }
          }
          controls
        } else {
          Text("Not checked on Steam yet.").foregroundStyle(.secondary)
        }
        Text("These show under the main preview on the Workshop page. They're kept on Steam only and are sent on their own, not with uploads.")
          .font(.caption).foregroundStyle(.secondary)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(6)
    } label: {
      Label("Images and Videos", systemImage: "photo.on.rectangle")
    }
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

  // MARK: tiles

  func steamTile(_ m: SteamMedia) -> some View {
    let removing = pending.remove.contains(m)
    return tile(caption: m.isVideo ? "YouTube" : (m.fileName.isEmpty ? "Image \(m.index + 1)" : m.fileName),
                badge: removing ? ("Will be removed", .red) : nil, video: m.isVideo) {
      AsyncImage(url: m.thumbnail) { phase in
        if let image = phase.image { image.resizable().scaledToFill() } else { Color.secondary.opacity(0.15) }
      }
    } action: {
      Button { move(m, by: -1) } label: { Image(systemName: "chevron.left") }.help("Move earlier")
      Button { move(m, by: 1) } label: { Image(systemName: "chevron.right") }.help("Move later")
      Button(removing ? "Keep" : "Remove") {
        if removing { item.pendingMedia.remove.remove(m) } else { item.pendingMedia.remove.insert(m) }
      }
    }
    .opacity(removing ? 0.5 : 1)
    .contextMenu {
      if let link = m.link { Button(m.isVideo ? "Open on YouTube" : "Open Image") { NSWorkspace.shared.open(link) } }
    }
  }

  func newImageTile(_ url: URL) -> some View {
    let tooBig = MediaFit.problem(url) != nil
    return tile(caption: url.lastPathComponent, badge: tooBig ? ("Too big for Steam", .red) : ("New", .blue), video: false) {
      if let image = NSImage(contentsOf: url) { Image(nsImage: image).resizable().scaledToFill() }
      else { Color.secondary.opacity(0.15) }
    } action: {
      Button("Don't Add") { item.pendingMedia.images.removeAll { $0 == url } }
    }
  }

  func newVideoTile(_ id: String) -> some View {
    tile(caption: "YouTube \(id)", badge: ("New", .blue), video: true) {
      AsyncImage(url: URL(string: "https://img.youtube.com/vi/\(id)/mqdefault.jpg")) { phase in
        if let image = phase.image { image.resizable().scaledToFill() } else { Color.secondary.opacity(0.15) }
      }
    } action: {
      Button("Don't Add") { item.pendingMedia.videos.removeAll { $0 == id } }
    }
  }

  func tile<Picture: View, Action: View>(caption: String, badge: (String, Color)?, video: Bool,
                                         @ViewBuilder picture: () -> Picture, @ViewBuilder action: () -> Action) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      picture()
        .frame(height: 100).frame(maxWidth: .infinity)
        .clipped()
        .overlay { if video { Image(systemName: "play.circle.fill").font(.largeTitle).foregroundStyle(.white).shadow(radius: 3) } }
        .overlay(alignment: .topLeading) {
          if let badge {
            Text(badge.0).font(.caption2.bold()).padding(.horizontal, 5).padding(.vertical, 2)
              .background(badge.1, in: RoundedRectangle(cornerRadius: 3)).foregroundStyle(.white).padding(4)
          }
        }
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(.quaternary))
      HStack {
        Text(caption).font(.caption).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
        Spacer(minLength: 4)
        action().controlSize(.small)
      }
    }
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

  /// Moves an entry on Steam one place in the queued order.
  func move(_ m: SteamMedia, by step: Int) {
    guard let media = item.steam?.media else { return }
    var order = pending.order ?? media
    guard let i = order.firstIndex(of: m), order.indices.contains(i + step) else { return }
    order.swapAt(i, i + step)
    item.pendingMedia.order = order == media ? nil : order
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
