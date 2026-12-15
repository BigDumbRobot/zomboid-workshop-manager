// Workshop comments. Steam's game API only gives a comment count, so comments
// are read from the same web address the Workshop page uses, which needs no
// sign-in for public items. Posting needs the user's Steam web sign-in, which
// happens on Steam's own page (see SteamSession) and stays in this app's WebKit store.

import Foundation
import SwiftUI
import WebKit

struct WorkshopComment: Codable, Identifiable, Equatable {
  var id: String
  var author: String
  var profile: String
  var avatar: String
  var time: Date
  /// The text as Steam renders it (HTML).
  var html: String

  /// The comments in Steam's `comments_html`, newest first.
  static func parse(_ html: String) -> [WorkshopComment] {
    let ns = html as NSString
    let starts = matches(html, "id=\"comment_(\\d+)\"")
    return starts.enumerated().compactMap { i, m in
      let end = i + 1 < starts.count ? starts[i + 1].range.location : ns.length
      let part = ns.substring(with: NSRange(location: m.range.location, length: end - m.range.location))
      guard let text = first(part, "id=\"comment_content_\\d+\"[^>]*>([\\s\\S]*?)</div>\\s*<div class=\"comment_footer_ctn"),
            let stamp = first(part, "data-timestamp=\"(\\d+)\"").flatMap(Double.init) else { return nil }
      return WorkshopComment(
        id: ns.substring(with: m.range(at: 1)),
        author: RichText.unescape(first(part, "<bdi>([\\s\\S]*?)</bdi>") ?? "Unknown").trimmingCharacters(in: .whitespacesAndNewlines),
        profile: first(part, "commentthread_author_link\"\\s+href=\"([^\"]+)\"") ?? "",
        avatar: first(part, "<img src=\"(https://avatars[^\"]+)\"") ?? "",
        time: Date(timeIntervalSince1970: stamp),
        html: text.trimmingCharacters(in: .whitespacesAndNewlines))
    }
  }

  private static func matches(_ s: String, _ pattern: String) -> [NSTextCheckingResult] {
    (try? NSRegularExpression(pattern: pattern))?.matches(in: s, range: NSRange(location: 0, length: (s as NSString).length)) ?? []
  }
  static func first(_ s: String, _ pattern: String) -> String? {
    matches(s, pattern).first.map { (s as NSString).substring(with: $0.range(at: 1)) }
  }
}

/// What the app keeps per item, in Application Support/comments.json.
struct CommentThread: Codable {
  var comments: [WorkshopComment] = []
  var total = 0
  /// Steam's comment count when the comments were last read.
  var statCount = 0
  /// Comments up to this time count as read.
  var readBefore = Date()
  var readIDs: Set<String> = []
}

struct SteamWebError: LocalizedError {
  var errorDescription: String?
  init(_ s: String) { errorDescription = s }
}

/// Requests to steamcommunity.com. Redirects are refused, so sign-in cookies go nowhere else.
final class SteamWeb: NSObject, URLSessionTaskDelegate {
  static let shared = SteamWeb()
  private lazy var session: URLSession = {
    let c = URLSessionConfiguration.ephemeral
    c.httpShouldSetCookies = false
    c.httpCookieAcceptPolicy = .never
    c.timeoutIntervalForRequest = 20
    return URLSession(configuration: c, delegate: self, delegateQueue: nil)
  }()

  func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                  newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }

  func send(_ path: String, query: [String: String] = [:], form: [String: String]? = nil, cookies: String? = nil, referer: String? = nil) async throws -> Data {
    var parts = URLComponents(string: "https://steamcommunity.com" + path)!
    if !query.isEmpty { parts.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) } }
    var r = URLRequest(url: parts.url!)
    if let cookies { r.setValue(cookies, forHTTPHeaderField: "Cookie") }
    if let referer { r.setValue(referer, forHTTPHeaderField: "Referer") }
    if let form {
      r.httpMethod = "POST"
      r.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
      r.setValue("https://steamcommunity.com", forHTTPHeaderField: "Origin")
      var ok = CharacterSet.alphanumerics
      ok.insert(charactersIn: "-._~")
      func enc(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: ok) ?? "" }
      r.httpBody = Data(form.map { "\(enc($0.key))=\(enc($0.value))" }.joined(separator: "&").utf8)
    }
    let (data, response) = try await session.data(for: r)
    let code = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard code == 200 else {
      throw SteamWebError(code == 429 ? "Steam is limiting requests. Try again in a few minutes."
        : (300..<400).contains(code) ? "Steam asked for a new sign-in." : "Steam answered with error \(code).")
    }
    return data
  }
}

@MainActor
final class CommentCenter: ObservableObject {
  @Published private(set) var threads: [String: CommentThread] = [:]
  @Published private(set) var loading: Set<String> = []
  @Published var errors: [String: String] = [:]
  /// Unsent comments, kept while switching mods and tabs.
  @Published var drafts: [String: String] = [:]
  @Published private(set) var posting: Set<String> = []
  @Published private(set) var emoticons: [String] = []
  let session = SteamSession()
  private var fetched: [String: Date] = [:]
  private let file: URL

  init(directory: URL) {
    file = directory.appendingPathComponent("comments.json")
    if let d = try? Data(contentsOf: file), let t = try? JSONDecoder().decode([String: CommentThread].self, from: d) { threads = t }
  }

  private func save() { if let d = try? JSONEncoder().encode(threads) { try? d.write(to: file, options: .atomic) } }

  // MARK: read and unread

  func isUnread(_ c: WorkshopComment, _ wid: String, owner: String?) -> Bool {
    guard let t = threads[wid], c.time > t.readBefore, !t.readIDs.contains(c.id) else { return false }
    // Your own comments are never new to you.
    guard let owner else { return true }
    return !c.profile.hasSuffix("/profiles/\(owner)") && !(session.steamID.map { c.profile.hasSuffix("/profiles/\($0)") } ?? false)
  }

  func unread(_ item: ItemState) -> Int {
    guard let wid = item.project.workshopID, let t = threads[wid] else { return 0 }
    return t.comments.filter { isUnread($0, wid, owner: item.steam?.owner) }.count
  }

  func markRead(_ id: String, in wid: String) {
    threads[wid]?.readIDs.insert(id)
    save()
  }

  func markAllRead(_ wid: String) {
    guard let newest = threads[wid]?.comments.map(\.time).max() else { return }
    threads[wid]!.readBefore = max(threads[wid]!.readBefore, newest)
    threads[wid]!.readIDs = []
    save()
  }

  // MARK: loading

  /// Steam's count changed since the comments were last read. An item seen for
  /// the first time starts with everything up to now read.
  func needsLoad(_ wid: String, count: Int) -> Bool {
    if threads[wid] == nil { threads[wid] = CommentThread(); save() }
    return threads[wid]!.statCount != count
  }

  func loadIfOld(_ item: ItemState) async {
    guard let wid = item.project.workshopID, Date().timeIntervalSince(fetched[wid] ?? .distantPast) > 60 else { return }
    _ = try? await load(item)
  }

  /// Reads the newest comments, or the next older page. Returns the ones not seen before that are unread.
  @discardableResult
  func load(_ item: ItemState, older: Bool = false, statCount: Int? = nil) async throws -> [WorkshopComment] {
    guard let wid = item.project.workshopID, let owner = item.steam?.owner, !loading.contains(wid) else { return [] }
    _ = needsLoad(wid, count: 0)
    loading.insert(wid)
    defer { loading.remove(wid) }
    do {
      // Only items that aren't public need the sign-in to be read.
      var cookies: String?
      if item.steam?.visibility != 0, await session.ensure() { cookies = await session.cookieHeader() }
      let start = older ? threads[wid]!.comments.count : 0
      let data = try await SteamWeb.shared.send("/comment/PublishedFile_Public/render/\(owner)/\(wid)/",
                                                query: ["start": String(start), "count": "50", "l": "english"], cookies: cookies)
      guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], o["success"] as? Bool == true,
            let html = o["comments_html"] as? String else { throw SteamWebError("Steam didn't return the comments.") }
      let page = WorkshopComment.parse(html)
      let total = (o["total_count"] as? Int) ?? page.count
      if page.isEmpty, total > start { throw SteamWebError("The comments came back in a form this app can't read. Use Open on Steam.") }

      var t = threads[wid]!
      let known = Set(t.comments.map(\.id)), got = Set(page.map(\.id))
      if older {
        t.comments += page.filter { !known.contains($0.id) }
      } else {
        // Keep older pages that were loaded before; drop anything deleted on Steam.
        let oldest = page.last?.time ?? .distantPast
        t.comments = page + (page.count >= total ? [] : t.comments.filter { $0.time < oldest && !got.contains($0.id) })
        fetched[wid] = Date()
      }
      t.total = total
      if let statCount { t.statCount = statCount }
      threads[wid] = t
      errors[wid] = nil
      save()
      return older ? [] : page.filter { !known.contains($0.id) && isUnread($0, wid, owner: owner) }
    } catch {
      errors[wid] = error.localizedDescription
      throw error
    }
  }

  // MARK: posting

  func loadEmoticons() async {
    guard emoticons.isEmpty, let cookies = await session.cookieHeader(),
          let d = try? await SteamWeb.shared.send("/actions/EmoticonList", cookies: cookies),
          let list = try? JSONSerialization.jsonObject(with: d) as? [String] else { return }
    emoticons = list.map { $0.replacingOccurrences(of: ":", with: "") }
  }

  /// Posts the draft to the item's Workshop page. The draft stays if anything fails.
  func post(_ item: ItemState) async {
    guard let wid = item.project.workshopID, let owner = item.steam?.owner, !posting.contains(wid) else { return }
    let text = (drafts[wid] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return }
    posting.insert(wid)
    errors[wid] = nil
    defer { posting.remove(wid) }
    var sent = false
    do {
      guard await session.ensure(), let cookies = await session.cookieHeader(), let me = session.steamID else {
        throw SteamWebError("Your Steam sign-in has expired. Sign in again, then post.")
      }
      // The comments page says who Steam thinks is signed in, and has the thread's own data to send back.
      let referer = "https://steamcommunity.com/sharedfiles/filedetails/comments/\(wid)"
      let page = String(decoding: try await SteamWeb.shared.send("/sharedfiles/filedetails/comments/\(wid)", cookies: cookies), as: UTF8.self)
      guard WorkshopComment.first(page, "g_steamID = \"(\\d+)\"") == me else {
        throw SteamWebError("Steam doesn't accept the saved sign-in any more. Sign out, sign in again, then post.")
      }
      var form = ["comment": text, "count": "50", "feature2": "-1", "sessionid": session.sessionID]
      if let json = WorkshopComment.first(page, "\"PublishedFile_Public_\(owner)_\(wid)\", (\\{.*?\\}), 'https"),
         let o = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any], let extra = o["extended_data"] as? String {
        form["extended_data"] = extra
      }
      sent = true
      let d = try await SteamWeb.shared.send("/comment/PublishedFile_Public/post/\(owner)/\(wid)/", form: form, cookies: cookies, referer: referer)
      sent = false
      let o = try JSONSerialization.jsonObject(with: d) as? [String: Any]
      guard o?["success"] as? Bool == true else {
        let why = (o?["error"] as? String).map { RichText.unescape($0) } ?? "Steam didn't accept the comment."
        throw SteamWebError(why)
      }
      drafts[wid] = nil
      _ = try? await load(item)
    } catch {
      errors[wid] = (sent ? "No clear answer from Steam, so check the comments before posting again. " : "") + error.localizedDescription
    }
  }
}

// MARK: sign-in

/// The user's Steam web sign-in. The password is typed on Steam's page; this
/// app only uses the cookies Steam sets, in a WebKit store of its own.
@MainActor
final class SteamSession: NSObject, ObservableObject, WKNavigationDelegate {
  @Published private(set) var steamID: String?
  @Published private(set) var name: String?
  let dataStore = WKWebsiteDataStore(forIdentifier: UUID(uuidString: "6E0A6F0B-6A0E-4B0B-9C55-9D3C7B1F2A41")!)
  private(set) var sessionID = ""
  private var renewer: WKWebView?
  private var waiting: CheckedContinuation<Void, Never>?

  override init() {
    super.init()
    Task { _ = await ensure() }
  }

  /// The account and expiry in a steamLoginSecure cookie: "<steamid>||<token>".
  nonisolated static func account(_ cookie: String) -> (id: String, expires: Date)? {
    let parts = (cookie.removingPercentEncoding ?? cookie).components(separatedBy: "||")
    guard parts.count == 2, parts[0].count == 17, parts[0].allSatisfy(\.isNumber) else { return nil }
    let jwt = parts[1].split(separator: ".")
    guard jwt.count == 3 else { return nil }
    var b = jwt[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    while b.count % 4 != 0 { b += "=" }
    guard let d = Data(base64Encoded: b), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
          let exp = o["exp"] as? Double else { return nil }
    return (parts[0], Date(timeIntervalSince1970: exp))
  }

  private func communityCookies() async -> [HTTPCookie] {
    await dataStore.httpCookieStore.allCookies().filter {
      let d = $0.domain.hasPrefix(".") ? String($0.domain.dropFirst()) : $0.domain
      return d == "steamcommunity.com"
    }
  }

  func cookieHeader() async -> String? {
    var list = await communityCookies()
    guard list.contains(where: { $0.name == "steamLoginSecure" }) else { return nil }
    if let s = list.first(where: { $0.name == "sessionid" }) { sessionID = s.value }
    else {
      // Steam only checks that the cookie and the form value are the same.
      if sessionID.isEmpty { sessionID = (0..<12).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined() }
      list.append(HTTPCookie(properties: [.name: "sessionid", .value: sessionID, .domain: "steamcommunity.com", .path: "/"])!)
    }
    return list.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
  }

  private func read() async -> Bool {
    let a = await communityCookies().first { $0.name == "steamLoginSecure" }.flatMap { Self.account($0.value) }
    guard let a, a.expires > Date().addingTimeInterval(60) else { return false }
    if steamID != a.id { steamID = a.id; name = nil }
    if name == nil { Task { await loadName(a.id) } }
    return true
  }

  /// True when signed in. Steam's web sign-in lasts about a day at a time and
  /// renews itself when a page is visited, so an expired one is renewed first.
  func ensure() async -> Bool {
    if await read() { return true }
    let canRenew = await dataStore.httpCookieStore.allCookies().contains { $0.name.hasPrefix("steamRefresh") }
    if canRenew, renewer == nil {
      let config = WKWebViewConfiguration()
      config.websiteDataStore = dataStore
      let web = WKWebView(frame: .zero, configuration: config)
      web.navigationDelegate = self
      renewer = web
      await withCheckedContinuation { c in
        waiting = c
        web.load(URLRequest(url: URL(string: "https://login.steampowered.com/jwt/refresh?redir=https%3A%2F%2Fsteamcommunity.com%2F")!))
        Task { try? await Task.sleep(for: .seconds(20)); self.renewed(web) }
      }
      renewer = nil
      if await read() { return true }
    }
    steamID = nil
    name = nil
    return false
  }

  private func renewed(_ web: WKWebView) {
    guard web === renewer else { return }
    waiting?.resume()
    waiting = nil
  }
  nonisolated func webView(_ web: WKWebView, didFinish n: WKNavigation!) { MainActor.assumeIsolated { renewed(web) } }
  nonisolated func webView(_ web: WKWebView, didFail n: WKNavigation!, withError e: Error) { MainActor.assumeIsolated { renewed(web) } }
  nonisolated func webView(_ web: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) { MainActor.assumeIsolated { renewed(web) } }

  private func loadName(_ id: String) async {
    guard let d = try? await SteamWeb.shared.send("/profiles/\(id)/", query: ["xml": "1"]) else { return }
    let found = WorkshopComment.first(String(decoding: d, as: UTF8.self), "<steamID><!\\[CDATA\\[([\\s\\S]*?)\\]\\]></steamID>")
    if steamID == id { name = found }
  }

  func signOut() async {
    await dataStore.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
    steamID = nil
    name = nil
    sessionID = ""
  }
}

// MARK: comment text

/// Comment HTML as styled runs, for drawing with Text.
enum RichText {
  struct Run: Equatable {
    var text = ""
    var bold = false, italic = false, underline = false, strike = false, spoiler = false, quote = false, code = false
    var heading = 0
    var link: URL?
    var emoticon: String?
  }

  static func unescape(_ s: String) -> String {
    var t = BBCode.replace(s, "&#(x?)([0-9a-f]+);") { m in
      UInt32(m[2], radix: m[1].isEmpty ? 10 : 16).flatMap(Unicode.Scalar.init).map { String(Character($0)) } ?? m[0]
    }
    for (a, b) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&apos;", "'"), ("&nbsp;", " "), ("&amp;", "&")] {
      t = t.replacingOccurrences(of: a, with: b)
    }
    return t
  }

  static func runs(_ html: String) -> [Run] {
    var out: [Run] = []
    var style = Run()
    var stack: [(String, Run)] = []
    func add(_ s: String) {
      guard !s.isEmpty else { return }
      var r = style
      r.text = s
      out.append(r)
    }
    func newline() { if let l = out.last, !l.text.hasSuffix("\n") || l.emoticon != nil { add("\n") } }
    let ns = html as NSString
    let re = try! NSRegularExpression(pattern: "<(/?)([a-zA-Z0-9]+)([^>]*)>")
    var last = 0
    for m in re.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
      add(unescape(ns.substring(with: NSRange(location: last, length: m.range.location - last)).replacingOccurrences(of: "\n", with: "")))
      last = m.range.location + m.range.length
      let closing = m.range(at: 1).length > 0, tag = ns.substring(with: m.range(at: 2)).lowercased(), attrs = ns.substring(with: m.range(at: 3))
      let block = ["div", "blockquote", "pre", "li", "ul", "ol", "tr", "table"].contains(tag)
      if closing {
        if let i = stack.lastIndex(where: { $0.0 == tag }) {
          if block { newline() }
          style = stack[i].1
          stack.removeSubrange(i...)
        }
        continue
      }
      switch tag {
      case "br": add("\n"); continue
      case "hr": newline(); add("────────────\n"); continue
      case "img":
        let alt = unescape(WorkshopComment.first(attrs, "alt=\"([^\"]*)\"") ?? "")
        if attrs.contains("emoticon") {
          var r = style
          r.text = alt
          r.emoticon = alt.replacingOccurrences(of: ":", with: "")
          out.append(r)
        }
        continue
      default: break
      }
      if block { newline() }
      stack.append((tag, style))
      switch tag {
      case "b", "strong": style.bold = true
      case "i", "em": style.italic = true
      case "u": style.underline = true
      case "s", "strike", "del": style.strike = true
      case "pre", "code": style.code = true
      case "blockquote": style.quote = true
      case "li": add("• ")
      case "a":
        if let h = WorkshopComment.first(attrs, "href=\"([^\"]*)\"").map(unescape), let u = URL(string: h), ["http", "https"].contains(u.scheme?.lowercased() ?? "") { style.link = u }
      default: break
      }
      for n in 1...3 where attrs.contains("bb_h\(n)") { style.heading = n }
      if attrs.contains("bb_strike") { style.strike = true }
      if attrs.contains("bb_spoiler") { style.spoiler = true }
      if attrs.contains("bb_code") { style.code = true }
    }
    add(unescape(ns.substring(from: last).replacingOccurrences(of: "\n", with: "")))
    while let l = out.last, l.emoticon == nil, l.text.allSatisfy(\.isWhitespace) { out.removeLast() }
    return out
  }
}
