import AppKit
import CryptoKit
import Foundation
import UserNotifications

enum PageSync: Equatable {
  case notPublished
  case unknown            // Steam not checked yet
  case inSync
  case localEdited        // workshop.txt changed since the last sync
  case steamEdited        // the Steam page changed since the last sync
  case bothEdited
  case differs            // no sync history; can't tell who changed what

  var needsAttention: Bool { ![.inSync, .unknown, .notPublished].contains(self) }
}

enum ContentSync: Equatable {
  case unknown
  case match
  case differs([FileDifference])
  case steamCopyMissing   // Steam has no local copy of the latest upload yet
}

final class ItemState: ObservableObject, Identifiable {
  let project: Project
  var id: String { project.id }
  @Published var check = CheckResult()
  @Published var steam: SteamItem?
  @Published var page: PageSync = .unknown
  @Published var content: ContentSync = .unknown
  /// Set when the preview image isn't the one on Steam.
  @Published var previewChange: FileDifference?
  /// The change note for the next upload. Kept until an upload succeeds.
  @Published var changeNote = ""
  /// The upload being checked and confirmed, shown in a sheet.
  @Published var upload: UploadReview?
  @Published var busy: String?
  @Published var message: String?
  @Published var error: String?
  /// The page as shown in the editor, with any unsaved edits. Kept here so
  /// edits survive switching mods, refreshes and other actions.
  @Published var draft: PageText
  /// The saved page `draft` was last matched to.
  private var draftBase: PageText
  /// The page as of the last sync.
  @Published var base: PageText?
  /// The sync being reviewed or run, shown in a sheet.
  @Published var plan: SyncPlan?
  @Published var stage: SyncStage = .review
  /// The last sync's result, shown under the sync buttons.
  @Published var lastSync: String?
  /// Extra images and videos waiting to be added to or removed from Steam.
  @Published var pendingMedia = PendingMedia()

  init(project: Project) {
    self.project = project
    draft = project.page
    draftBase = project.page
  }

  /// Files that differ from the latest upload: Contents and the preview image.
  /// workshop.txt doesn't count, because page sync handles it. Empty until
  /// Contents can be compared.
  var changedFiles: [FileDifference] {
    let preview = previewChange.map { [$0] } ?? []
    switch content {
    case .match: return preview
    case .differs(let d): return d + preview
    case .unknown, .steamCopyMissing: return []
    }
  }

  /// A project that isn't on Steam yet can always be published.
  var hasUpload: Bool { project.workshopID == nil || !changedFiles.isEmpty }

  /// Everything that must be fixed before an upload.
  var uploadProblems: [UploadProblem] {
    var out = check.errors
    if !unsaved.isEmpty {
      out.append(UploadProblem(
        text: "These page edits aren't saved: \(unsaved.map(\.rawValue).joined(separator: ", ")).",
        fix: "In the Details tab, click Save to workshop.txt to keep them or Discard Changes to drop them."))
    }
    // When the descriptions differ, the one that gets chosen is checked instead.
    if steamPage.map({ project.page.same(.description, as: $0) }) ?? true, let p = lengthProblem(project.page) { out.append(p) }
    return out
  }

  private func lengthProblem(_ page: PageText) -> UploadProblem? {
    // Before publishing, use an id as long as a real one.
    let lines = IDLines(workshopID: project.workshopID ?? "0000000000", modIDs: check.modIDs, mapFolders: check.mapFolders)
    let over = lines.appended(to: page.description).utf8.count - IDLines.maxBytes
    guard over > 0 else { return nil }
    return UploadProblem(
      text: "The description is \(over) bytes too long with the ID lines, so Steam could cut them off.",
      fix: "Shorten the description in the Details tab, then click Save to workshop.txt.")
  }

  /// What stops this page, made from the chosen versions, from being uploaded.
  func problems(sending page: PageText) -> [UploadProblem] {
    var out = lengthProblem(page).map { [$0] } ?? []
    if page.title.trimmingCharacters(in: .whitespaces).isEmpty {
      out.append(UploadProblem(text: "The title is empty.", fix: "Choose the version that has a title."))
    }
    return out
  }

  var unsaved: [PageField] { PageField.allCases.filter { !draft.identical($0, to: project.page) } }

  /// Takes changes made to workshop.txt, but only in fields without unsaved edits.
  func rebaseDraft() {
    guard draftBase != project.page else { return }
    var d = draft
    for f in PageField.allCases where draft.identical(f, to: draftBase) { d.copy(f, from: project.page) }
    draftBase = project.page
    if d != draft { draft = d }
  }

  /// After saving these fields, the editor shows exactly what was saved.
  func acceptSaved(_ fields: [PageField]) {
    var d = draft
    for f in fields { d.copy(f, from: project.page) }
    draft = d
    rebaseDraft()
  }

  /// How each field in the editor (unsaved edits included) compares with Steam.
  /// Empty until Steam has been checked.
  var states: [PageField: FieldState] {
    guard project.workshopID != nil, let sp = steamPage else { return [:] }
    return fieldStates(local: draft, steam: sp, base: base)
  }

  func fields(_ matching: (FieldState) -> Bool) -> [PageField] {
    let s = states
    return PageField.allCases.filter { f in s[f].map(matching) ?? false }
  }

  /// Everything out of sync, one line each.
  var syncNotes: [String] {
    func names(_ state: FieldState) -> String? {
      let f = fields { $0 == state }
      return f.isEmpty ? nil : "\(state.label): \(f.map(\.rawValue).joined(separator: ", "))"
    }
    return [FieldState.both, .unknown, .steam, .here].compactMap(names) + (idProblem.map { ["Steam ID lines: \($0)"] } ?? [])
  }

  /// The Steam page exactly as Steam returned it.
  var steamRaw: PageText? {
    guard let s = steam, s.result == 1 else { return nil }
    return PageText(title: s.title, description: s.description, tags: s.tags, visibility: Visibility(rawValue: s.visibility) ?? .public)
  }

  var steamPage: PageText? {
    // A page Steam could not read is not an empty page.
    guard let s = steam, s.result == 1 else { return nil }
    return PageText(
      title: s.title, description: IDLines.body(of: s.description, workshopID: s.id), tags: s.tags,
      visibility: Visibility(rawValue: s.visibility) ?? .public)
  }

  /// The ID lines for the local files, as an upload sends them.
  var localIDLines: IDLines? {
    project.workshopID.map { IDLines(workshopID: $0, modIDs: check.modIDs, mapFolders: check.mapFolders) }
  }

  /// The ID lines for the files players have now. They come from Steam's copy
  /// when it is current, so a mod.info change that is not uploaded yet is never
  /// put on the page early.
  var publishedIDLines: IDLines? {
    guard let wid = project.workshopID else { return nil }
    if let s = steam, let folder = s.installedFolder, (s.installedTime ?? 0) >= s.timeUpdated {
      let lines = Project.idLines(workshopID: wid, root: URL(fileURLWithPath: folder))
      if !lines.modIDs.isEmpty { return lines }
    }
    return localIDLines
  }

  /// What is wrong with the ID lines on the Steam page. Kept apart from the
  /// page comparison, which ignores those lines.
  @Published var idProblem: String?

  func updateIDProblem() {
    guard let s = steam, s.result == 1, let lines = publishedIDLines else { idProblem = nil; return }
    idProblem = lines.problem(in: s.description)
  }

  var needsAttention: Bool {
    if !syncNotes.isEmpty || page.needsAttention || !check.errors.isEmpty { return true }
    return !changedFiles.isEmpty
  }
}

@MainActor
final class Store: ObservableObject {
  @Published var items: [ItemState] = []
  /// The open tab. It stays the same when another mod is selected.
  @Published var tab: ModTab = UserDefaults.standard.string(forKey: "modTab").flatMap(ModTab.init) ?? .engagement {
    didSet { UserDefaults.standard.set(tab.rawValue, forKey: "modTab") }
  }
  /// One scene for the whole app, so it's still there after switching tabs or mods.
  lazy var gifMaker = GifMaker()
  lazy var comments = CommentCenter(directory: supportDir)
  @Published var selection: String?
  @Published var lastRefresh: Date?
  @Published var refreshing = false
  @Published var globalError: String?
  var allowedTags: [String] = []
  lazy var history = StatsHistory(directory: supportDir)
  lazy var uploads = UploadLog(directory: supportDir)
  @Published var uploadsVersion = 0
  @Published var historyVersion = 0
  private var timer: Timer?
  private let steamQueue = DispatchQueue(label: "steam-helper")

  private var supportDir: URL {
    let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("Zomboid Workshop Manager")
    try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u
  }

  init() {
    loadProjects()
    UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    Task { await refreshSteam() }
    timer = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { [weak self] _ in
      Task { @MainActor in await self?.refreshSteam() }
    }
  }

  // MARK: sync history (the page text as of the last sync, per Workshop id)

  private var baselinesFile: URL { supportDir.appendingPathComponent("page-baselines.json") }
  private var notifiedFile: URL { supportDir.appendingPathComponent("notified.json") }

  private func loadJSON<T: Decodable>(_ url: URL, as: T.Type) -> T? {
    guard let d = try? Data(contentsOf: url) else { return nil }
    return try? JSONDecoder().decode(T.self, from: d)
  }

  private func saveJSON<T: Encodable>(_ value: T, _ url: URL) {
    if let d = try? JSONEncoder().encode(value) { try? d.write(to: url, options: .atomic) }
  }

  func baseline(_ id: String) -> PageText? { loadJSON(baselinesFile, as: [String: PageText].self)?[id] }

  func setBaseline(_ id: String, _ page: PageText) {
    var all = loadJSON(baselinesFile, as: [String: PageText].self) ?? [:]
    all[id] = page.normalized()
    saveJSON(all, baselinesFile)
  }

  // MARK: loading

  func loadProjects() {
    let settings = AppSettings.load()
    allowedTags = ((try? String(contentsOfFile: settings.tagsFile, encoding: .utf8)) ?? "")
      .components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    let root = URL(fileURLWithPath: settings.workshopDir)
    let folders = ((try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [])
      .filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent("workshop.txt").path) }
      .sorted { $0.lastPathComponent.lowercased() < $1.lastPathComponent.lowercased() }
    let old = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
    items = folders.map { folder in
      let state = old[folder.lastPathComponent] ?? ItemState(project: Project(folder: folder))
      state.project.reload()
      state.check = state.project.check(allowedTags: allowedTags)
      return state
    }
    for item in items { updatePageSync(item) }
    if selection == nil { selection = items.first?.id }
  }

  func reloadLocal(_ item: ItemState) {
    item.project.reload()
    item.check = item.project.check(allowedTags: allowedTags)
    updatePageSync(item)
    updateContentSync(item)
  }

  func updatePageSync(_ item: ItemState) {
    item.rebaseDraft()
    item.updateIDProblem()
    guard let wid = item.project.workshopID else { item.page = .notPublished; return }
    guard let steamPage = item.steamPage else { item.page = .unknown; return }
    let local = item.project.page
    // Fields that match become the new starting point for spotting later edits.
    let old = baseline(wid)
    var base = old
    if base == nil, local.same(as: steamPage) { base = local.normalized() }
    for f in PageField.allCases where local.same(f, as: steamPage) { base?.copy(f, from: local.normalized()) }
    if let base, base != old { setBaseline(wid, base) }
    item.base = base
    let states = Set(fieldStates(local: local, steam: steamPage, base: base).values).subtracting([.same])
    if states.isEmpty { item.page = .inSync }
    else if states.contains(.unknown) { item.page = .differs }
    else if states == [.steam] { item.page = .steamEdited }
    else if states == [.here] { item.page = .localEdited }
    else { item.page = .bothEdited }
  }

  /// Files edited outside the app: compare again when it comes to the front or a project is opened.
  func recheckSelected() {
    guard let item = items.first(where: { $0.id == selection }), item.busy == nil, item.upload == nil, item.plan == nil else { return }
    reloadLocal(item)
  }

  func updateContentSync(_ item: ItemState) {
    item.previewChange = item.steam.flatMap { $0.result == 1 ? comparePreview(local: item.project.preview, steamURL: $0.previewURL) : nil }
    // Every upload sends a preview, so no preview and no files means nothing was
    // ever uploaded (the first upload failed). Nothing to download or compare.
    if let s = item.steam, s.result == 1, s.previewURL.isEmpty, s.installedFolder == nil {
      item.content = .differs(allFiles(item))
      return
    }
    guard let s = item.steam, let folder = s.installedFolder,
          FileManager.default.fileExists(atPath: folder),
          (s.installedTime ?? 0) >= s.timeUpdated else {
      item.content = item.steam == nil ? .unknown : .steamCopyMissing
      return
    }
    let diffs = compareFolders(local: item.project.uploadFiles().included, steam: URL(fileURLWithPath: folder))
    item.content = diffs.isEmpty ? .match : .differs(diffs)
  }

  private func allFiles(_ item: ItemState) -> [FileDifference] {
    item.project.uploadFiles().included.keys.sorted().map { FileDifference(kind: .notOnSteam, path: $0) }
  }

  // MARK: Steam helper

  struct HelperFailure: Error, CustomStringConvertible { var description: String }

  /// Runs this app's own executable with `--steam <args>` and returns the result.
  nonisolated func helper(_ args: [String], input: Data? = nil, progress: @escaping @Sendable (String) -> Void = { _ in }) async throws -> Any {
    try await withCheckedThrowingContinuation { cont in
      steamQueue.async {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: Bundle.main.executablePath!)
        p.arguments = ["--steam"] + args
        let out = Pipe(), inPipe = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = inPipe
        do { try p.run() } catch { cont.resume(throwing: error); return }
        if let input { inPipe.fileHandleForWriting.write(input) }
        try? inPipe.fileHandleForWriting.close()
        var result: Any?
        var failure: String?
        var buffer = Data()
        let handle = out.fileHandleForReading
        func consume(_ line: Data) {
          guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return }
          if let pr = obj["progress"] as? String { progress(pr) }
          if let r = obj["result"] { result = r }
          if let e = obj["error"] as? String { failure = e }
        }
        while true {
          let chunk = handle.availableData
          if chunk.isEmpty { break }
          buffer.append(chunk)
          while let nl = buffer.firstIndex(of: 0x0A) {
            consume(buffer.subdata(in: buffer.startIndex..<nl))
            buffer.removeSubrange(buffer.startIndex...nl)
          }
        }
        if !buffer.isEmpty { consume(buffer) }
        p.waitUntilExit()
        if let failure { cont.resume(throwing: HelperFailure(description: failure)) }
        else if let result { cont.resume(returning: result) }
        else { cont.resume(throwing: HelperFailure(description: "The Steam helper exited without an answer.")) }
      }
    }
  }

  func refreshSteam() async {
    loadProjects()
    let ids = items.compactMap { $0.project.workshopID }
    guard !ids.isEmpty else { lastRefresh = Date(); return }
    refreshing = true
    defer { refreshing = false }
    do {
      let raw = try await helper(["query"] + ids)
      let data = try JSONSerialization.data(withJSONObject: raw)
      let steamItems = try JSONDecoder().decode([SteamItem].self, from: data)
      let byID = Dictionary(steamItems.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
      for item in items {
        guard let wid = item.project.workshopID else { continue }
        item.steam = byID[wid]
        if let s = byID[wid], s.result != 1 {
          item.error = "Steam could not read item \(wid) (EResult \(s.result)\(eresultHint(s.result)))."
        }
        updatePageSync(item)
        updateContentSync(item)
      }
      history.record(Dictionary(steamItems.compactMap { i in i.result == 1 ? i.stats.map { (i.id, $0) } : nil }, uniquingKeysWith: { a, _ in a }))
      historyVersion += 1
      globalError = nil
      lastRefresh = Date()
      notifySteamEdits()
      notifyIDProblems()
      await syncComments()
    } catch {
      globalError = "\(error)"
    }
  }

  /// One notification per Steam page edit that workshop.txt does not have yet.
  private func notifySteamEdits() {
    var notified = loadJSON(notifiedFile, as: [String: String].self) ?? [:]
    for item in items where item.page == .steamEdited || item.page == .bothEdited {
      guard let wid = item.project.workshopID, let sp = item.steamPage else { continue }
      let encoded = (try? JSONEncoder().encode(sp.normalized())) ?? Data()
      let key = SHA256.hash(data: encoded).map { String(format: "%02x", $0) }.joined()
      if notified[wid] == key { continue }
      notified[wid] = key
      let content = UNMutableNotificationContent()
      content.title = "Workshop page edited on Steam"
      content.body = "\(sp.title): the Steam page no longer matches workshop.txt. Open Zomboid Workshop Manager to sync it."
      content.userInfo = ["workshopID": wid]
      UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "page-\(wid)", content: content, trigger: nil))
    }
    saveJSON(notified, notifiedFile)
  }

  /// One notification per problem with a page's ID lines; a problem that comes
  /// back after being fixed notifies again.
  private func notifyIDProblems() {
    var notified = loadJSON(notifiedFile, as: [String: String].self) ?? [:]
    for item in items {
      guard let wid = item.project.workshopID, item.steam?.result == 1 else { continue }
      let key = "ids-\(wid)"
      guard let problem = item.idProblem else { notified[key] = nil; continue }
      if notified[key] == problem || item.busy != nil { continue }
      notified[key] = problem
      let content = UNMutableNotificationContent()
      content.title = "Workshop ID lines need fixing"
      content.body = "\(item.project.page.title): \(problem) Open Zomboid Workshop Manager to fix them."
      content.userInfo = ["workshopID": wid]
      UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: key, content: content, trigger: nil))
    }
    saveJSON(notified, notifiedFile)
  }

  /// Reads the comments of every item whose comment count changed, and sends
  /// one notification per item with new ones. Your own comments don't count.
  private func syncComments() async {
    for item in items {
      guard let wid = item.project.workshopID, item.steam?.result == 1, let count = item.steam?.stats?["comments"],
            comments.needsLoad(wid, count: Int(count)) else { continue }
      // A failed read is tried again at the next check.
      guard let new = try? await comments.load(item, statCount: Int(count)), let latest = new.first else { continue }
      let content = UNMutableNotificationContent()
      content.title = new.count == 1 ? "New comment from \(latest.author)" : "\(new.count) new comments"
      content.subtitle = item.project.page.title
      content.body = RichText.runs(latest.html).map { $0.spoiler ? "(spoiler)" : $0.text }.joined()
      content.userInfo = ["workshopID": wid, "tab": ModTab.engagement.rawValue]
      _ = try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "comments-\(wid)", content: content, trigger: nil))
    }
  }

  func pickPreview(_ item: ItemState) {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.png, .jpeg, .gif]
    panel.message = "Best: a square PNG, 256×256 or 512×512, at most 1000 KB. Other PNG, JPG or GIF images under 1 MB use Steam's rules."
    if panel.runModal() == .OK, let url = panel.url {
      choosePreview(item, from: url, steamRules: !Store.meetsGameRules(url))
    }
  }

  func select(workshopID: String) {
    if let item = items.first(where: { $0.project.workshopID == workshopID }) { selection = item.id }
  }

  // MARK: actions

  private func run(_ item: ItemState, _ label: String, _ work: @escaping () async throws -> String?) {
    guard item.busy == nil else { return }
    item.busy = label
    item.error = nil
    item.message = nil
    Task {
      do {
        let msg = try await work()
        item.message = msg
      } catch {
        item.error = "\(error)"
      }
      item.busy = nil
      reloadLocal(item)
    }
  }

  private func progressSetter(_ item: ItemState) -> @Sendable (String) -> Void {
    { text in Task { @MainActor in item.busy = text } }
  }

  // MARK: ID lines

  /// `body` with the ID lines at the bottom, or an error if that can't be sent safely.
  private func withIDLines(_ text: String, _ lines: IDLines?, _ item: ItemState, repair: Bool = false) throws -> String {
    guard let lines else { throw HelperFailure(description: "This project has no Workshop ID yet.") }
    // A project whose mod.info can't be read would lose its Mod ID lines.
    if lines.modIDs.isEmpty, !item.check.errors.isEmpty {
      throw HelperFailure(description: "No Mod ID was found, so the page was not changed. Fix the errors under Checks first.")
    }
    let out = repair ? lines.repaired(text) : lines.appended(to: text)
    if out.utf8.count > IDLines.maxBytes {
      throw HelperFailure(description: "The description is \(out.utf8.count - IDLines.maxBytes) bytes too long with the ID lines. Steam could cut them off, so nothing was sent. Shorten it first.")
    }
    return out
  }

  /// Reads one item from Steam now.
  private func fetchSteam(_ item: ItemState) async throws {
    guard let wid = item.project.workshopID else { return }
    let data = try JSONSerialization.data(withJSONObject: try await helper(["query", wid]))
    guard let s = try JSONDecoder().decode([SteamItem].self, from: data).first(where: { $0.id == wid }), s.result == 1 else {
      throw HelperFailure(description: "Steam could not read item \(wid).")
    }
    item.steam = s
    updatePageSync(item)
  }

  /// Reads the page back after a change. Returns what is still wrong. Steam can
  /// return the old page for a few seconds, so it looks up to three times.
  private func verifySteam(_ item: ItemState, _ fields: [PageField], sent: PageText) async -> String? {
    item.busy = "Confirming the change on Steam"
    var problem = ""
    for attempt in 1...3 {
      if attempt > 1 { try? await Task.sleep(nanoseconds: 3_000_000_000) }
      do { try await fetchSteam(item) } catch {
        problem = "Steam could not be read: \(error)"
        continue
      }
      let wrong = fields.filter { f in !(item.steamPage?.same(f, as: sent) ?? false) }.map(\.rawValue)
      problem = wrong.isEmpty ? "" : "Steam does not show the new \(wrong.joined(separator: ", ").lowercased()) yet."
      if let p = item.idProblem { problem += (problem.isEmpty ? "" : " ") + p }
      if problem.isEmpty { return nil }
    }
    return problem
  }

  // MARK: page sync (review, confirm, verify)

  private func makePlan(_ item: ItemState, _ direction: SyncDirection, only: PageField?) -> SyncPlan? {
    guard let sp = item.steamPage, let raw = item.steamRaw else { return nil }
    return SyncPlan.make(
      direction, only: only, saved: item.project.page, draft: item.draft, steam: sp, steamRaw: raw,
      base: item.base, idProblem: item.idProblem, idLines: item.publishedIDLines?.text ?? "")
  }

  /// Reads Steam and workshop.txt again, then opens the review sheet. Changes nothing.
  func reviewSync(_ item: ItemState, _ direction: SyncDirection, only: PageField? = nil) {
    run(item, "Getting the latest page from Steam") {
      self.reloadLocal(item)
      do { try await self.fetchSteam(item) } catch {
        item.plan = nil  // so the error isn't hidden behind the sheet
        throw error
      }
      guard var plan = self.makePlan(item, direction, only: only) else {
        item.plan = nil
        throw HelperFailure(description: "Steam's page could not be read. Nothing was changed.")
      }
      if plan.changes.isEmpty { plan.direction = .fixIDs }
      if plan.changes.isEmpty && plan.idProblem == nil {
        item.plan = nil
        item.lastSync = "Checked at \(Self.time()): everything is already in sync."
      } else {
        item.stage = .review
        item.plan = plan
      }
      return nil
    }
  }

  func confirmSync(_ item: ItemState, _ plan: SyncPlan, _ fields: Set<PageField>) {
    guard item.busy == nil else { return }
    item.stage = .working
    run(item, "Checking that nothing changed since the review") {
      do {
        let result = try await self.perform(item, plan, PageField.allCases.filter(fields.contains))
        item.lastSync = result
        item.stage = .done(result)
      } catch {
        item.lastSync = "Failed or not confirmed at \(Self.time()): \(error)"
        item.stage = .failed("\(error)")
      }
      return nil
    }
  }

  private static func time() -> String { Date().formatted(date: .omitted, time: .shortened) }

  /// Runs a reviewed plan for the chosen fields. Returns what was done and
  /// confirmed; throws with what did and didn't happen otherwise.
  func perform(_ item: ItemState, _ plan: SyncPlan, _ fields: [PageField]) async throws -> String {
    guard let wid = item.project.workshopID else { throw HelperFailure(description: "This project has no Workshop ID yet.") }
    item.project.reload()
    item.check = item.project.check(allowedTags: allowedTags)
    // Compare before rebasing, so a file edit can't slip into the editor unnoticed.
    let localUnchanged = item.project.page == plan.saved && item.draft == plan.draft
    try await fetchSteam(item)
    guard localUnchanged, item.steamRaw == plan.steamRaw, item.idProblem == plan.idProblem,
          item.publishedIDLines?.text ?? "" == plan.idLines, let steamPage = item.steamPage else {
      throw HelperFailure(description: "Something changed after you opened this review, so nothing was changed. Review it again.")
    }
    let done = plan.changes.filter { fields.contains($0.field) }.map { "\($0.field.rawValue): \($0.summary)" }
    var update = Steam.Update(id: wid, changeNote: "")
    var target = item.project.page
    for f in fields { target.copy(f, from: plan.direction == .toLocal ? steamPage : plan.draft) }

    // Build and check everything for Steam before saving anything here.
    if plan.direction == .toSteam {
      if fields.contains(.title) {
        guard !target.title.trimmingCharacters(in: .whitespaces).isEmpty else { throw HelperFailure(description: "The title is empty. Nothing was changed.") }
        update.title = target.title
      }
      if fields.contains(.visibility) { update.visibility = target.visibility.rawValue }
      if fields.contains(.tags) { update.tags = target.tags }
      if fields.contains(.description) { update.description = try withIDLines(target.description, item.publishedIDLines, item) }
    }
    var idError: String?
    if update.description == nil, plan.idProblem != nil {
      do { update.description = try withIDLines(plan.steamRaw.description, item.publishedIDLines, item, repair: true) } catch {
        // A pull can still go ahead; anything else must not leave the lines wrong.
        guard plan.direction == .toLocal else { throw error }
        idError = "\(error)"
      }
    }

    // workshop.txt first, so Steam never has text that exists nowhere else.
    var savedNote = ""
    if plan.direction != .fixIDs, target != item.project.page {
      item.busy = "Saving workshop.txt"
      try item.project.write(page: target)
      let wrong = fields.filter { !item.project.page.same($0, as: target) }.map(\.rawValue)
      item.acceptSaved(fields)
      guard wrong.isEmpty else {
        throw HelperFailure(description: "workshop.txt was saved, but these don't match when read back: \(wrong.joined(separator: ", ")). Steam was not changed. The old file is backed up.")
      }
      savedNote = "workshop.txt was saved. "
    } else if plan.direction == .toLocal {
      item.acceptSaved(fields)
    }
    updatePageSync(item)
    if let idError { throw HelperFailure(description: savedNote + "The ID lines on Steam were not fixed: \(idError)") }

    var legal: String?
    if update.title != nil || update.description != nil || update.tags != nil || update.visibility != nil {
      item.busy = "Sending the change to Steam"
      do {
        legal = legalNote(try await helper(["submit"], input: try JSONEncoder().encode(update), progress: progressSetter(item)))
      } catch {
        throw HelperFailure(description: savedNote + "Steam did not confirm the update: \(error)")
      }
      if let p = await verifySteam(item, plan.direction == .toSteam ? fields : [], sent: item.project.page) {
        throw HelperFailure(description: savedNote + "Steam accepted the update, but it could not be confirmed. \(p) Check Steam again in a minute.")
      }
    }
    var lines = [plan.direction == .toLocal
      ? "workshop.txt updated from Steam and confirmed at \(Self.time())."
      : "Steam updated and confirmed at \(Self.time())."]
    lines += done.map { "• " + $0 }
    if plan.idProblem != nil { lines.append("• Steam ID lines: fixed") }
    if let legal { lines.append(legal) }
    return lines.joined(separator: "\n")
  }

  /// Projects "Use Steam's Page for All" can update without losing unsaved edits.
  var pullable: [ItemState] {
    items.filter { [.steamEdited, .bothEdited, .differs].contains($0.page) && $0.unsaved.isEmpty && $0.busy == nil }
  }

  /// What "Use Steam's Page for All" would change in one project.
  func pullSummary(_ item: ItemState) -> String {
    let changes = makePlan(item, .toLocal, only: nil)?.changes ?? []
    return (["\(item.project.page.title):"] + changes.map { "• \($0.field.rawValue): \($0.summary)" + ($0.warning.map { " (\($0))" } ?? "") }
      + (item.idProblem == nil ? [] : ["• Steam ID lines will be fixed"])).joined(separator: "\n")
  }

  /// The plans for "Use Steam's Page for All", made when its confirmation opens.
  func pullAllPlans() -> [String: SyncPlan] {
    Dictionary(uniqueKeysWithValues: pullable.compactMap { i in makePlan(i, .toLocal, only: nil).map { (i.id, $0) } })
  }

  func pullAllPages(_ plans: [String: SyncPlan]) {
    for item in items {
      guard let plan = plans[item.id] else { continue }
      run(item, "Updating workshop.txt from Steam") {
        let result = try await self.perform(item, plan, plan.changes.map(\.field))
        item.lastSync = result
        return result
      }
    }
  }

  // MARK: upload (check, confirm, send)

  /// Reads the files, workshop.txt and Steam again.
  private func makeUploadReview(_ item: ItemState) async throws -> UploadReview {
    reloadLocal(item)
    let isNew = item.project.workshopID == nil
    if !isNew {
      try await fetchSteam(item)
      updateContentSync(item)
      if item.content == .steamCopyMissing {
        throw HelperFailure(description: "Steam has an upload this Mac doesn't have, so files can't be compared. Nothing was uploaded. Click Download to Compare, then try again.")
      }
    }
    let page = item.project.page
    let newPreview = isNew && FileManager.default.fileExists(atPath: item.project.preview.path)
      ? [FileDifference(kind: .notOnSteam, path: item.project.preview.lastPathComponent)] : []
    return UploadReview(
      isNew: isNew, problems: item.uploadProblems, warnings: item.check.warnings + required(item).filter { !$0.onSteam && $0.workshopID != nil }.map { "mod.info requires \($0.modID), but it isn't a required item on Steam yet: use Add Missing Required Items." },
      files: isNew ? allFiles(item) + newPreview : item.changedFiles,
      page: page, steamPage: item.steamPage, steamRaw: item.steamRaw,
      states: item.steamPage.map { fieldStates(local: page, steam: $0, base: item.base) } ?? [:], idProblem: item.idProblem)
  }

  /// Runs every check, then opens the sheet with what to fix or what will be
  /// uploaded. Sends nothing.
  func reviewUpload(_ item: ItemState) {
    run(item, "Running the upload checks") {
      do {
        let review = try await self.makeUploadReview(item)
        if review.files.isEmpty && review.problems.isEmpty {
          item.upload = nil
          return "There are no file changes to upload."
        }
        item.upload = review
      } catch {
        item.upload = nil  // so the error isn't hidden behind the sheet
        throw error
      }
      return nil
    }
  }

  /// Uploads or publishes what was confirmed, after running every check again.
  /// `fromSteam`: the fields where Steam's version was chosen. They are saved to
  /// workshop.txt first, so the upload and workshop.txt always match.
  func confirmUpload(_ item: ItemState, _ review: UploadReview, fromSteam: Set<PageField> = []) {
    guard item.busy == nil else { return }
    item.upload = nil
    let note = item.changeNote.trimmingCharacters(in: .whitespacesAndNewlines)
    run(item, "Checking that nothing changed since you confirmed") {
      let now = try await self.makeUploadReview(item)
      guard now.problems.isEmpty, now.isNew == review.isNew, now.files == review.files,
            now.page == review.page, now.steamRaw == review.steamRaw else {
        throw HelperFailure(description: "Something changed after you confirmed, so nothing was uploaded. Click the upload button to check and confirm again.")
      }
      if review.isNew { return try await self.publish(item, note: note) }
      let target = review.target(fromSteam: fromSteam)
      if let p = item.problems(sending: target).first {
        throw HelperFailure(description: "\(p.text) Nothing was changed or uploaded. \(p.fix)")
      }
      let fields = review.differing.filter(fromSteam.contains)
      guard !fields.isEmpty else { return try await self.submitAll(item, note: note) }
      try self.saveChosen(item, target, fields)
      let saved = "workshop.txt updated from Steam: \(fields.map(\.rawValue).joined(separator: ", "))."
      do {
        return [try await self.submitAll(item, note: note), saved].compactMap { $0 }.joined(separator: "\n")
      } catch {
        throw HelperFailure(description: "\(saved) The old file is backed up. The upload was not confirmed: \(error)")
      }
    }
  }

  /// Saves the chosen Steam versions to workshop.txt and reads them back.
  private func saveChosen(_ item: ItemState, _ target: PageText, _ fields: [PageField]) throws {
    item.busy = "Saving workshop.txt"
    try item.project.write(page: target)
    item.acceptSaved(fields)
    item.check = item.project.check(allowedTags: allowedTags)
    updatePageSync(item)
    let wrong = PageField.allCases.filter { !item.project.page.same($0, as: target) }.map(\.rawValue)
    guard wrong.isEmpty else {
      throw HelperFailure(description: "workshop.txt was saved, but these don't match when read back: \(wrong.joined(separator: ", ")). Nothing was uploaded. The old file is backed up.")
    }
  }

  /// Creates a new Workshop item, writes its id into workshop.txt, then uploads.
  private func publish(_ item: ItemState, note: String) async throws -> String? {
    item.busy = "Creating the Workshop item"
    let raw = try await self.helper(["create"])
    guard let dict = raw as? [String: Any], let newID = dict["id"] as? String else {
      throw HelperFailure(description: "Steam did not return the new item's id.")
    }
    try item.project.write(page: item.project.page, id: newID)
    item.check = item.project.check(allowedTags: self.allowedTags)
    let done = try await self.submitAll(item, note: note.isEmpty ? "First upload" : note)
    if dict["needsLegalAgreement"] as? Bool == true { return self.legalText }
    return "Published as Workshop item \(newID). " + (done ?? "")
  }

  private func submitAll(_ item: ItemState, note: String) async throws -> String? {
    guard let wid = item.project.workshopID else { return nil }
    let p = item.project.page
    let description = try withIDLines(p.description, item.localIDLines, item)
    let changes = item.steamPage.map { sp in PageField.allCases.filter { !p.same($0, as: sp) }.map { "• \($0.rawValue): \(sp.changeSummary($0, to: p))" } } ?? []
    // Upload a copy of Contents without the excluded files.
    item.busy = "Preparing files"
    let staging = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("Zomboid Workshop Manager/staging/\(wid)/Contents")
    let files = item.project.uploadFiles()
    // For the upload history: what differs now, or everything on a first upload.
    var changedFiles: [String]
    if case .differs(let diffs) = item.content { changedFiles = diffs.map { "\($0.kind.rawValue): \($0.path)" } }
    else if item.steam == nil { changedFiles = ["First upload"] } else { changedFiles = [] }
    if let pc = item.previewChange { changedFiles.append("Preview image: \(pc.path)") }
    let changedFields = item.steamPage.map { sp in PageField.allCases.filter { !p.same($0, as: sp) }.map(\.rawValue) } ?? []
    try files.stage(at: staging)
    defer { try? FileManager.default.removeItem(at: staging.deletingLastPathComponent()) }
    let update = Steam.Update(
      id: wid, title: p.title, description: description,
      visibility: (p.title == "Mod Template" ? Visibility.private : p.visibility).rawValue, tags: p.tags,
      contentFolder: staging.path, previewFile: item.project.preview.path, changeNote: note)
    let raw = try await helper(["submit"], input: try JSONEncoder().encode(update), progress: progressSetter(item))
    item.changeNote = ""
    uploads.add(UploadRecord(date: Date(), note: note, files: changedFiles, page: changedFields), for: wid)
    uploadsVersion += 1
    // Lets Zomboid Server Monitor (or anything else listening) react right away.
    DistributedNotificationCenter.default().postNotificationName(
      .init("io.github.lilpzmods.zomboid-workshop.uploaded"), object: wid, userInfo: nil, deliverImmediately: true)
    item.busy = "Downloading the new upload to compare"
    _ = try? await helper(["download", wid], progress: progressSetter(item))
    await refreshSteam()
    var sent = p
    if p.title == "Mod Template" { sent.visibility = .private }
    if let problem = await verifySteam(item, PageField.allCases, sent: sent) {
      item.error = "The upload finished, but the page could not be confirmed. \(problem)"
      return legalNote(raw)
    }
    let result = (["Uploaded. The page and ID lines were confirmed on Steam at \(Self.time())."] + changes).joined(separator: "\n")
    item.lastSync = result
    return [result, legalNote(raw)].compactMap { $0 }.joined(separator: "\n")
  }

  /// Downloads the latest upload into Steam's Workshop folder so files can be compared.
  /// What an item's mod.info requires, matched to local projects' Workshop ids.
  struct Required { var modID: String; var workshopID: String?; var onSteam: Bool }

  func required(_ item: ItemState) -> [Required] {
    let have = Set(item.steam?.children ?? [])
    return item.check.requiredElsewhere.map { mod in
      let owner = items.first { $0.check.modIDs.contains(mod) }?.project.workshopID
      return Required(modID: mod, workshopID: owner, onSteam: owner.map { have.contains($0) } ?? false)
    }
  }

  /// Adds every required item that has a Workshop id and is missing on Steam.
  func addRequiredItems(_ item: ItemState) {
    guard let wid = item.project.workshopID else { return }
    let missing = required(item).filter { !$0.onSteam }.compactMap(\.workshopID)
    guard !missing.isEmpty else { return }
    run(item, "Adding required items on Steam") {
      for child in missing { _ = try await self.helper(["addDependency", wid, child]) }
      await self.refreshSteam()
      return "Added \(missing.count) required item\(missing.count == 1 ? "" : "s") on Steam."
    }
  }

  func download(_ item: ItemState) {
    guard let wid = item.project.workshopID else { return }
    run(item, "Downloading from Steam") {
      _ = try await self.helper(["download", wid], progress: self.progressSetter(item))
      await self.refreshSteam()
      return nil
    }
  }

  /// Saves to workshop.txt only. `accept`: fields the editor takes back from the saved file.
  func saveLocalPage(_ item: ItemState, _ page: PageText, accept: [PageField] = PageField.allCases) {
    run(item, "Saving workshop.txt") {
      try item.project.write(page: page)
      item.acceptSaved(accept)
      guard item.project.workshopID != nil else { return "Saved workshop.txt." }
      // Saving does not touch Steam, but compare now so anything out of sync shows up.
      do { try await self.fetchSteam(item) } catch {
        return "Saved workshop.txt. Steam could not be checked: \(error)"
      }
      let notes = item.syncNotes
      return notes.isEmpty ? "Saved workshop.txt. It matches Steam." : "Saved workshop.txt. Not in sync with Steam:\n" + notes.joined(separator: "\n")
    }
  }

  func cleanDescription(_ item: ItemState) {
    var p = item.project.page
    p.description = stripIDBlocks(p.description)
    saveLocalPage(item, p, accept: [])
  }

  /// Whether an image meets the game's preview rules (square 256/512 PNG, at most 1,024,000 bytes).
  nonisolated static func meetsGameRules(_ url: URL) -> Bool {
    let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? .max
    guard url.pathExtension.lowercased() == "png", size <= 1_024_000, let rep = NSImageRep(contentsOf: url) else { return false }
    return rep.pixelsWide == rep.pixelsHigh && (rep.pixelsWide == 256 || rep.pixelsWide == 512)
  }

  /// Copies a new preview into the project. `steamRules` keeps its format and size.
  func choosePreview(_ item: ItemState, from url: URL, steamRules: Bool) {
    run(item, "Copying preview image") {
      let fm = FileManager.default
      let project = item.project
      let name = steamRules ? "preview.\(url.pathExtension.lowercased())" : "preview.png"
      let target = project.folder.appendingPathComponent(name)
      // Keep the old image as preview.previous.<ext>.
      if fm.fileExists(atPath: project.preview.path) {
        let backup = project.folder.appendingPathComponent("preview.previous.\(project.preview.pathExtension)")
        try? fm.removeItem(at: backup)
        try fm.copyItem(at: project.preview, to: backup)
      }
      if url.standardizedFileURL != target.standardizedFileURL {
        try? fm.removeItem(at: target)
        try fm.copyItem(at: url, to: target)
      }
      project.options.preview = name
      project.options.steamPreviewRules = steamRules
      try project.saveOptions()
      return "Preview image set to \(name)\(steamRules ? " (Steam's rules)" : ""). The old one is kept as preview.previous.*. It goes to Steam with the next upload."
    }
  }

  /// Writes poster.png next to every mod.info in Contents/mods and adds poster=poster.png where missing. Returns how many.
  func writePosters(_ item: ItemState, _ png: Data) throws -> Int {
    let fm = FileManager.default
    let mods = item.project.folder.appendingPathComponent("Contents/mods")
    var n = 0
    for mod in (try? fm.contentsOfDirectory(at: mods, includingPropertiesForKeys: nil)) ?? [] {
      for sub in (try? fm.contentsOfDirectory(at: mod, includingPropertiesForKeys: nil)) ?? [] {
        let info = sub.appendingPathComponent("mod.info")
        guard var text = try? String(contentsOf: info, encoding: .utf8) else { continue }
        try png.write(to: sub.appendingPathComponent("poster.png"), options: .atomic)
        var lines = text.components(separatedBy: "\n")
        if let i = lines.firstIndex(where: { $0.hasPrefix("poster=") }) { lines[i] = "poster=poster.png" }
        else { if lines.last == "" { lines.removeLast() }; lines.append("poster=poster.png"); lines.append("") }
        let out = lines.joined(separator: "\n")
        if out != text { text = out; try text.write(to: info, atomically: true, encoding: .utf8) }
        n += 1
      }
    }
    return n
  }

  /// Back to the game's rules, using preview.png.
  func useGamePreviewRules(_ item: ItemState) {
    run(item, "Switching preview rules") {
      item.project.options = Project.Options()
      try item.project.saveOptions()
      return "The preview follows the game's rules again (preview.png)."
    }
  }

  // MARK: extra images and videos

  /// Sends the queued image and video changes, if Steam still has the list
  /// they were reviewed against, then reads the page back to confirm them.
  func sendMedia(_ item: ItemState, reviewed: [SteamMedia], pending: PendingMedia) {
    guard let wid = item.project.workshopID, !pending.isEmpty else { return }
    run(item, "Checking the images and videos on Steam") {
      for url in pending.images where NSImageRep(contentsOf: url) == nil {
        throw HelperFailure(description: "\(url.lastPathComponent) can't be read as an image any more. Nothing was sent.")
      }
      for url in pending.images {
        if let p = MediaFit.problem(url) { throw HelperFailure(description: "\(p) Nothing was sent. Click Send to Steam… to make it fit.") }
      }
      try await self.fetchSteam(item)
      guard let before = item.steam?.media, before == reviewed else {
        throw HelperFailure(description: "The images and videos on Steam changed after you reviewed them, so nothing was sent. Check the list and send again.")
      }
      // Steam only adds at the end, so a new order means taking entries off
      // and adding them back. Images come back from Steam's copy.
      let (off, readd) = pending.plan(from: before)
      let temp = FileManager.default.temporaryDirectory.appendingPathComponent("zwm-media-\(UUID().uuidString)")
      defer { try? FileManager.default.removeItem(at: temp) }
      var adds: [MediaAdd] = []
      var expectedKeys: [String] = before.filter { !off.contains($0) }.map(\.value)
      for m in readd {
        if m.isVideo { adds.append(MediaAdd(video: m.value)); expectedKeys.append(m.value); continue }
        item.busy = "Downloading \(m.label) from Steam to put it back in order"
        guard let url = URL(string: m.value) else { throw HelperFailure(description: "\(m.label) has no download link. Nothing was sent.") }
        let (data, response) = try await URLSession.shared.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200, NSImage(data: data) != nil else {
          throw HelperFailure(description: "\(m.label) could not be downloaded from Steam, so nothing was sent.")
        }
        let name = m.fileName.isEmpty ? "image-\(m.index + 1).png" : m.fileName
        let dir = temp.appendingPathComponent(String(adds.count))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent(name)
        try data.write(to: file)
        adds.append(MediaAdd(image: file.path))
        expectedKeys.append(name)
      }
      adds += pending.images.map { MediaAdd(image: $0.path) } + pending.videos.map { MediaAdd(video: $0) }
      expectedKeys += pending.images.map(\.lastPathComponent) + pending.videos

      var update = Steam.Update(id: wid, changeNote: "")
      if !off.isEmpty { update.removeMedia = off.map(\.index) }
      if !adds.isEmpty { update.addMedia = adds }
      item.busy = "Sending images and videos to Steam"
      let legal = self.legalNote(try await self.helper(["submit"], input: try JSONEncoder().encode(update), progress: self.progressSetter(item)))
      // Steam has it now; sending the same queue again would add duplicates.
      item.pendingMedia = PendingMedia()

      let expected = expectedKeys.count
      var problem = ""
      item.busy = "Confirming the images and videos on Steam"
      for attempt in 1...3 {
        if attempt > 1 { try? await Task.sleep(nanoseconds: 3_000_000_000) }
        do { try await self.fetchSteam(item) } catch { problem = "Steam could not be read: \(error)"; continue }
        let now = item.steam?.media ?? []
        // Re-uploaded images get new links, so those are matched by file name.
        let keysNow = now.map { m in expectedKeys.contains(m.value) || m.isVideo ? m.value : m.fileName }
        if now.count != expected {
          problem = "Steam lists \(now.count), expected \(expected)."
        } else if keysNow != expectedKeys {
          problem = "The order on Steam isn't the one that was sent: " + keysNow.joined(separator: ", ") + "."
        } else { problem = "" }
        if problem.isEmpty { break }
      }
      if !problem.isEmpty {
        throw HelperFailure(description: "Steam accepted the change, but it could not be confirmed. \(problem) Check Steam again in a minute.")
      }
      var lines = ["Images and videos updated on Steam and confirmed at \(Self.time())."]
      if !pending.images.isEmpty { lines.append("• Added \(pending.images.count) image\(pending.images.count == 1 ? "" : "s")") }
      if !pending.videos.isEmpty { lines.append("• Added \(pending.videos.count) video\(pending.videos.count == 1 ? "" : "s")") }
      if !pending.remove.isEmpty { lines.append("• Removed \(pending.remove.count)") }
      if pending.order != nil { lines.append("• Changed the order") }
      if let legal { lines.append(legal) }
      return lines.joined(separator: "\n")
    }
  }

  private let legalText = "Steam says you still need to accept the Workshop legal agreement before the item becomes visible. Open the item on Steam to accept it."

  private func legalNote(_ raw: Any) -> String? {
    (raw as? [String: Any])?["needsLegalAgreement"] as? Bool == true ? legalText : nil
  }
}
