// The comments section on the Engagement tab: Steam's comments with new ones
// marked, and a box to reply with Steam's formatting.

import AppKit
import SwiftUI
import WebKit

/// Steam's little comment images, such as :steamthumbsup:.
@MainActor
final class EmoticonImages: ObservableObject {
  static let shared = EmoticonImages()
  @Published private(set) var images: [String: NSImage] = [:]
  private var asked: Set<String> = []

  static func url(_ name: String) -> URL? {
    name.addingPercentEncoding(withAllowedCharacters: .alphanumerics).flatMap { URL(string: "https://community.fastly.steamstatic.com/economy/emoticon/\($0)") }
  }

  func load(_ name: String) {
    guard asked.insert(name).inserted, let url = Self.url(name) else { return }
    Task {
      guard let (d, _) = try? await URLSession.shared.data(from: url), let i = NSImage(data: d) else { asked.remove(name); return }
      i.size = NSSize(width: 18, height: 18)
      images[name] = i
    }
  }
}

struct RichTextView: View {
  var runs: [RichText.Run]
  @ObservedObject private var emoticons = EmoticonImages.shared
  @State private var revealed = false

  init(html: String) { runs = RichText.runs(html) }

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      runs.reduce(Text("")) { Text("\($0)\(piece($1))") }
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
      if runs.contains(where: \.spoiler) {
        Button(revealed ? "Hide Spoiler" : "Show Spoiler") { revealed.toggle() }.controlSize(.small)
      }
    }
    .task(id: runs.compactMap(\.emoticon)) { runs.compactMap(\.emoticon).forEach(emoticons.load) }
  }

  func piece(_ r: RichText.Run) -> Text {
    if let e = r.emoticon, let i = emoticons.images[e] { return Text(Image(nsImage: i)).baselineOffset(-4) }
    let hidden = r.spoiler && !revealed
    var a = AttributedString(hidden ? String(r.text.map { $0.isWhitespace ? $0 : "█" }) : r.text)
    if let l = r.link, !hidden { a.link = l }
    var t = Text(a)
    if r.heading > 0 { t = t.font(r.heading == 1 ? .title2 : r.heading == 2 ? .title3 : .headline) }
    if r.code { t = t.font(.system(.body, design: .monospaced)) }
    if r.bold || r.heading > 0 { t = t.bold() }
    if r.italic || r.quote { t = t.italic() }
    if r.underline { t = t.underline() }
    if r.strike { t = t.strikethrough() }
    return r.quote ? t.foregroundColor(.secondary) : t
  }
}

/// A small count, for new comments.
struct CountBadge: View {
  var count: Int
  var body: some View {
    Text(count.formatted()).font(.caption2.bold().monospacedDigit()).foregroundStyle(.white)
      .padding(.horizontal, 6).padding(.vertical, 1)
      .background(.red, in: Capsule())
      .help("\(count) new comment\(count == 1 ? "" : "s")")
      .accessibilityLabel("\(count) new comment\(count == 1 ? "" : "s")")
  }
}

struct CommentsBox: View {
  @EnvironmentObject var center: CommentCenter
  @ObservedObject var item: ItemState
  let wid: String
  @StateObject private var composer = Composer()

  var thread: CommentThread { center.threads[wid] ?? CommentThread() }

  var body: some View {
    let unread = center.unread(item)
    GroupBox {
      VStack(alignment: .leading, spacing: 12) {
        HStack {
          Text("\(thread.total) comment\(thread.total == 1 ? "" : "s")").foregroundStyle(.secondary)
          if unread > 0 { Text("\(unread) new").bold().foregroundStyle(.red) }
          if center.loading.contains(wid) { ProgressView().controlSize(.small) }
          Spacer()
          if unread > 0 { Button("Mark All as Read") { center.markAllRead(wid) } }
          Button("Refresh") { Task { try? await center.load(item) } }.disabled(center.loading.contains(wid) || item.steam == nil)
          Button("Open on Steam") { NSWorkspace.shared.open(URL(string: "https://steamcommunity.com/sharedfiles/filedetails/comments/\(wid)")!) }
        }
        .controlSize(.small)
        if let e = center.errors[wid] { Banner(color: .red, symbol: "exclamationmark.octagon", text: e) { center.errors[wid] = nil } }
        CommentComposer(item: item, wid: wid, composer: composer, session: center.session)
        Divider()
        if thread.comments.isEmpty {
          Text(center.loading.contains(wid) ? "Reading comments…" : item.steam == nil ? "Steam hasn't been checked yet." : "No comments yet.")
            .foregroundStyle(.secondary)
        }
        LazyVStack(alignment: .leading, spacing: 10) {
          ForEach(thread.comments) { c in row(c) }
        }
        if thread.comments.count < thread.total, !thread.comments.isEmpty {
          Button("Load Older Comments") { Task { try? await center.load(item, older: true) } }.disabled(center.loading.contains(wid))
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(6)
    } label: {
      HStack {
        Label("Comments", systemImage: "bubble.left.and.bubble.right")
        if unread > 0 { CountBadge(count: unread) }
      }
    }
    // Runs again when the first Steam check arrives.
    .task(id: item.steam == nil) { await center.loadIfOld(item) }
  }

  func row(_ c: WorkshopComment) -> some View {
    let new = center.isUnread(c, wid, owner: item.steam?.owner)
    let mine = item.steam.map { c.profile.hasSuffix("/profiles/\($0.owner)") } ?? false
    return HStack(alignment: .top, spacing: 10) {
      AsyncImage(url: URL(string: c.avatar)) { $0.resizable() } placeholder: { Color.secondary.opacity(0.2) }
        .frame(width: 32, height: 32).clipShape(RoundedRectangle(cornerRadius: 3))
      VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 6) {
          if let u = URL(string: c.profile) { Link(c.author, destination: u).bold() } else { Text(c.author).bold() }
          if mine {
            Text("Creator").font(.caption2.bold()).padding(.horizontal, 5).padding(.vertical, 1).background(.quaternary, in: Capsule())
          }
          Text(c.time, format: .relative(presentation: .named)).font(.caption).foregroundStyle(.secondary)
            .help(c.time.formatted(date: .abbreviated, time: .shortened))
          if new { Text("NEW").font(.caption2.bold()).foregroundStyle(.white).padding(.horizontal, 5).padding(.vertical, 1).background(.red, in: Capsule()) }
          Spacer()
          if new { Button("Mark as Read") { center.markRead(c.id, in: wid) } }
          Button("Reply", systemImage: "arrowshape.turn.up.left") {
            composer.reply(to: c.author)
            center.markRead(c.id, in: wid)
          }
          .help("Steam has no threaded replies on Workshop items, so this starts your comment with @\(c.author)")
        }
        .controlSize(.small)
        RichTextView(html: c.html)
      }
    }
    .padding(8)
    .background(new ? Color.accentColor.opacity(0.14) : Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
    .overlay(alignment: .leading) { if new { Rectangle().fill(Color.accentColor).frame(width: 3) } }
    .clipShape(RoundedRectangle(cornerRadius: 6))
  }
}

// MARK: writing

/// Lets the toolbar and Reply buttons work on the comment box at the cursor.
@MainActor
final class Composer: ObservableObject {
  weak var view: NSTextView?

  var selected: String {
    guard let v = view else { return "" }
    return (v.string as NSString).substring(with: v.selectedRange())
  }

  func insert(_ text: String) {
    guard let v = view else { return }
    v.insertText(text, replacementRange: v.selectedRange())
    v.window?.makeFirstResponder(v)
  }

  /// Puts tags around the selection, or around a sample word that stays selected for typing over.
  func wrap(_ open: String, _ close: String, sample: String) {
    guard let v = view else { return }
    let r = v.selectedRange(), inner = selected.isEmpty ? sample : selected
    v.insertText(open + inner + close, replacementRange: r)
    v.setSelectedRange(NSRange(location: r.location + open.utf16.count, length: inner.utf16.count))
    v.window?.makeFirstResponder(v)
  }

  func reply(to name: String) {
    guard let v = view else { return }
    v.window?.makeFirstResponder(v)
    let end = (v.string as NSString).length
    let lead = v.string.isEmpty || v.string.hasSuffix("\n") ? "" : "\n"
    v.insertText("\(lead)@\(name) ", replacementRange: NSRange(location: end, length: 0))
    v.enclosingScrollView.map { _ = $0.superview?.scrollToVisible($0.frame) }
  }
}

struct CommentTextEditor: NSViewRepresentable {
  @Binding var text: String
  var composer: Composer

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  func makeNSView(context: Context) -> NSScrollView {
    let scroll = NSTextView.scrollableTextView()
    let v = scroll.documentView as! NSTextView
    v.delegate = context.coordinator
    v.isRichText = false
    v.allowsUndo = true
    v.font = .systemFont(ofSize: NSFont.systemFontSize)
    v.textContainerInset = NSSize(width: 4, height: 6)
    // Curly quotes and long dashes would break [url=…] tags.
    v.isAutomaticQuoteSubstitutionEnabled = false
    v.isAutomaticDashSubstitutionEnabled = false
    v.isContinuousSpellCheckingEnabled = true
    v.string = text
    v.setAccessibilityLabel("Comment")
    composer.view = v
    return scroll
  }

  func updateNSView(_ scroll: NSScrollView, context: Context) {
    context.coordinator.parent = self
    guard let v = scroll.documentView as? NSTextView else { return }
    composer.view = v
    if v.string != text { v.string = text }
    v.isEditable = context.environment.isEnabled
  }

  final class Coordinator: NSObject, NSTextViewDelegate {
    var parent: CommentTextEditor
    init(_ p: CommentTextEditor) { parent = p }
    func textDidChange(_ n: Notification) { if let v = n.object as? NSTextView { parent.text = v.string } }
  }
}

struct CommentComposer: View {
  @EnvironmentObject var center: CommentCenter
  @ObservedObject var item: ItemState
  let wid: String
  @ObservedObject var composer: Composer
  @ObservedObject var session: SteamSession
  @State private var signingIn = false
  @State private var linking = false
  @State private var linkText = ""
  @State private var linkURL = ""
  @State private var picking = false
  @State private var showHelp = false

  var draft: String { center.drafts[wid] ?? "" }
  var posting: Bool { center.posting.contains(wid) }

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      toolbar
      CommentTextEditor(text: Binding(get: { draft }, set: { center.drafts[wid] = $0.isEmpty ? nil : $0 }), composer: composer)
        .frame(height: 90)
        .overlay(alignment: .topLeading) {
          if draft.isEmpty { Text("Add a comment").foregroundStyle(.tertiary).padding(.leading, 9).padding(.top, 6).allowsHitTesting(false) }
        }
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(.quaternary))
      if draft.contains("[") || draft.contains("http") || draft.contains(":") {
        VStack(alignment: .leading, spacing: 2) {
          Text("Preview").font(.caption).foregroundStyle(.secondary)
          RichTextView(html: previewHTML)
        }
        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 4))
      }
      HStack {
        account
        Spacer()
        if posting { ProgressView().controlSize(.small) }
        Text("\(draft.count) characters").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        if session.steamID == nil {
          Button("Sign In to Steam to Post…") { signingIn = true }
        } else {
          Button("Post Comment") { Task { await center.post(item) } }
            .buttonStyle(.borderedProminent)
            .disabled(posting || item.steam == nil || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .help("Posts this publicly on the mod's Workshop page")
        }
      }
    }
    .disabled(posting)
    .sheet(isPresented: $signingIn) { SteamSignInSheet(session: session) { signingIn = false } }
  }

  @ViewBuilder var account: some View {
    if let id = session.steamID {
      Text("Posting as \(session.name ?? id)").font(.caption).foregroundStyle(.secondary)
      if let owner = item.steam?.owner, owner != id {
        Label("Not the account that owns this mod", systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
      }
      Button("Sign Out") { Task { await session.signOut() } }.controlSize(.small)
    }
  }

  var previewHTML: String {
    BBCode.replace(BBCode.html(draft), ":([A-Za-z0-9_]+):") { m in
      center.emoticons.contains(m[1]) ? "<img class=\"emoticon\" alt=\"\(m[0])\">" : m[0]
    }
  }

  // MARK: formatting (the tags Steam allows in comments)

  var toolbar: some View {
    HStack(spacing: 4) {
      tool("bold", "Bold") { composer.wrap("[b]", "[/b]", sample: "bold text") }
      tool("italic", "Italic") { composer.wrap("[i]", "[/i]", sample: "italic text") }
      tool("underline", "Underline") { composer.wrap("[u]", "[/u]", sample: "underlined text") }
      tool("strikethrough", "Strikethrough") { composer.wrap("[strike]", "[/strike]", sample: "text") }
      tool("eye.slash", "Spoiler: hidden until the reader points at it") { composer.wrap("[spoiler]", "[/spoiler]", sample: "spoiler") }
      Menu {
        ForEach(1...3, id: \.self) { n in Button("Heading \(n)") { composer.wrap("[h\(n)]", "[/h\(n)]", sample: "Heading") } }
        Divider()
        Button("Horizontal Line") { composer.insert("\n[hr][/hr]\n") }
        Button("Show Tags as Typed") { composer.wrap("[noparse]", "[/noparse]", sample: "[b]text[/b]") }
      } label: { Image(systemName: "textformat.size") }
        .menuStyle(.borderlessButton).fixedSize().help("Headings and more").accessibilityLabel("Headings and more")
      Divider().frame(height: 16)
      Button { openLink() } label: { Label("Add Link", systemImage: "link") }
        .help("Add a link, with your own text if you like")
        .popover(isPresented: $linking) { linkForm }
      Button { picking = true; Task { await center.loadEmoticons() } } label: { Label("Emoticon", systemImage: "face.smiling") }
        .disabled(session.steamID == nil)
        .help(session.steamID == nil ? "Sign in to Steam to use your emoticons" : "Insert one of your Steam emoticons")
        .popover(isPresented: $picking) { emoticonPicker }
      Spacer()
      Button("Formatting Help") { showHelp = true }.buttonStyle(.link)
        .popover(isPresented: $showHelp) { help }
    }
    .controlSize(.small)
  }

  func tool(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
    Button(action: action) { Image(systemName: symbol).frame(width: 14, height: 14) }.help(label).accessibilityLabel(label)
  }

  func openLink() {
    linkText = composer.selected
    linkURL = ""
    if let u = Self.cleanLink(linkText) { linkURL = u; linkText = "" }
    else if let p = NSPasteboard.general.string(forType: .string), p.hasPrefix("http"), let u = Self.cleanLink(p) { linkURL = u }
    linking = true
  }

  /// A usable web address, with https:// added if it's missing, or nil.
  static func cleanLink(_ s: String) -> String? {
    var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !t.isEmpty, !t.contains(where: { $0.isWhitespace || $0 == "[" || $0 == "]" }) else { return nil }
    if !t.lowercased().hasPrefix("http://") && !t.lowercased().hasPrefix("https://") {
      if t.contains("://") { return nil }
      t = "https://" + t
    }
    guard let host = URL(string: t)?.host, host.contains("."), !host.hasSuffix(".") else { return nil }
    return t
  }

  var linkForm: some View {
    let url = Self.cleanLink(linkURL)
    func add() {
      guard let url else { return }
      let text = linkText.trimmingCharacters(in: .whitespacesAndNewlines)
      composer.insert(text.isEmpty ? url : "[url=\(url)]\(text)[/url]")
      linking = false
    }
    return VStack(alignment: .leading, spacing: 8) {
      Text("Add a link").font(.headline)
      TextField("Web address", text: $linkURL).onSubmit(add)
      TextField("Text to show (optional)", text: $linkText).onSubmit(add)
      if !linkURL.isEmpty, url == nil { Text("That isn't a web address.").font(.caption).foregroundStyle(.red) }
      HStack {
        Spacer()
        Button("Cancel") { linking = false }.keyboardShortcut(.cancelAction)
        Button("Add Link", action: add).keyboardShortcut(.defaultAction).disabled(url == nil)
      }
    }
    .padding(14).frame(width: 340)
  }

  var emoticonPicker: some View {
    ScrollView {
      if center.emoticons.isEmpty {
        Text("No emoticons to show. They come from your Steam account.").foregroundStyle(.secondary).padding()
      }
      LazyVGrid(columns: Array(repeating: GridItem(.fixed(30)), count: 8), spacing: 6) {
        ForEach(center.emoticons, id: \.self) { e in
          Button { composer.insert(":\(e):"); picking = false } label: {
            AsyncImage(url: EmoticonImages.url(e)) { $0.resizable() } placeholder: { Color.secondary.opacity(0.1) }.frame(width: 22, height: 22)
          }
          .buttonStyle(.plain).help(":\(e):").accessibilityLabel(e)
        }
      }
      .padding(10)
    }
    .frame(width: 320, height: 220)
  }

  var help: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("Formatting Steam allows in comments").font(.headline)
      ForEach(["[b]bold[/b]", "[i]italic[/i]", "[u]underlined[/u]", "[strike]struck out[/strike]", "[spoiler]hidden text[/spoiler]",
               "[url=https://example.com]link text[/url]", "[h1]heading[/h1], also h2 and h3", "[hr][/hr] for a line",
               "[noparse][b]tags shown as typed[/b][/noparse]"], id: \.self) {
        Text($0).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
      }
    }
    .padding(14)
  }
}

// MARK: sign-in sheet

struct SteamSignInSheet: View {
  @ObservedObject var session: SteamSession
  var close: () -> Void
  @State private var address = "steamcommunity.com"

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("Sign in to Steam").font(.title2.bold())
      Text("Reading comments needs no sign-in; posting does. This is Steam's own page, so your password goes to Steam and this app never sees it. Steam's sign-in cookies stay on this Mac until you click Sign Out. Tick “Remember me” to stay signed in.")
        .fixedSize(horizontal: false, vertical: true)
      Label(address, systemImage: "lock.fill").font(.caption).foregroundStyle(.secondary)
      SignInWeb(session: session, address: $address, done: close)
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(.quaternary))
      HStack { Spacer(); Button("Cancel", action: close).keyboardShortcut(.cancelAction) }
    }
    .padding(20)
    .frame(width: 820, height: 680)
  }
}

struct SignInWeb: NSViewRepresentable {
  var session: SteamSession
  @Binding var address: String
  var done: () -> Void

  func makeCoordinator() -> Coordinator { Coordinator(self) }
  func makeNSView(context: Context) -> WKWebView {
    let config = WKWebViewConfiguration()
    config.websiteDataStore = session.dataStore
    let web = WKWebView(frame: .zero, configuration: config)
    web.navigationDelegate = context.coordinator
    web.load(URLRequest(url: URL(string: "https://steamcommunity.com/login/home/")!))
    return web
  }
  func updateNSView(_ web: WKWebView, context: Context) {}

  final class Coordinator: NSObject, WKNavigationDelegate {
    let parent: SignInWeb
    private var finished = false
    init(_ p: SignInWeb) { parent = p }
    func webView(_ web: WKWebView, didFinish n: WKNavigation!) {
      parent.address = web.url?.host ?? ""
      Task { @MainActor in
        guard !finished, await parent.session.ensure(), !finished else { return }
        finished = true
        parent.done()
      }
    }
  }
}
