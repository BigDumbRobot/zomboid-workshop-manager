import AppKit
import ServiceManagement
import SwiftUI
import WebKit

enum ModTab: String, CaseIterable, Identifiable {
  case engagement = "Engagement", details = "Details", media = "Media", gifMaker = "GIF Maker"
  var id: String { rawValue }
  var symbol: String {
    switch self {
    case .engagement: return "chart.xyaxis.line"
    case .details: return "doc.text"
    case .media: return "photo.on.rectangle"
    case .gifMaker: return "film.stack"
    }
  }
}

struct ContentView: View {
  @EnvironmentObject var store: Store
  @State private var confirmPullAll = false
  @State private var pullAllPlans: [String: SyncPlan] = [:]
  /// Height of the project list, measured so the sidebar's scroll view follows rows that grow or shrink.
  @State private var listHeight: CGFloat = 0

  var body: some View {
    NavigationSplitView {
      // Not a List: rows grow when their status lines change, and List keeps
      // the old row heights, which cut off the last project. A stack measures
      // every row each time. The footer sits below it, not over it.
      VStack(spacing: 0) {
        TotalSubscribers(histories: store.items.compactMap { $0.project.workshopID }.map(store.history.snapshots))
        ScrollViewReader { scroller in
          ScrollView {
            VStack(spacing: 2) {
              ForEach(store.items) { item in
                ProjectRow(item: item)
                  .padding(.horizontal, 8).padding(.vertical, 4)
                  .frame(maxWidth: .infinity, alignment: .leading)
                  .background(store.selection == item.id ? Color.accentColor.opacity(0.22) : .clear,
                              in: RoundedRectangle(cornerRadius: 6))
                  .contentShape(Rectangle())
                  .onTapGesture { store.selection = item.id }
                  .id(item.id)
              }
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            // Each row redraws on its own when its status changes, and the
            // scroll view doesn't notice, so it keeps the old height until a
            // restart. Measure the stack here and give the scroll view that
            // height, so any row growing or shrinking resizes it.
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
            .frame(height: listHeight > 0 ? listHeight : nil, alignment: .top)
          }
          .focusable()
          .focusEffectDisabled()
          .onMoveCommand { dir in
            guard dir == .up || dir == .down, !store.items.isEmpty else { return }
            let i = store.items.firstIndex { $0.id == store.selection } ?? -1
            let next = min(max(i + (dir == .down ? 1 : -1), 0), store.items.count - 1)
            store.selection = store.items[next].id
            withAnimation { scroller.scrollTo(store.items[next].id) }
          }
        }
        Divider()
        HStack {
          if store.refreshing { ProgressView().controlSize(.small) }
          Text(store.lastRefresh.map { "Checked Steam \($0.formatted(date: .omitted, time: .shortened))" } ?? "Not checked yet")
            .font(.caption).foregroundStyle(.secondary)
          Spacer()
        }
        .padding(8)
      }
      .navigationSplitViewColumnWidth(min: 240, ideal: 280)
    } detail: {
      if let id = store.selection, let item = store.items.first(where: { $0.id == id }) {
        ProjectDetail(item: item).id(item.id)
      } else {
        Text(store.items.isEmpty ? "No projects found in \(AppSettings.load().workshopDir)" : "Select a project")
          .foregroundStyle(.secondary)
      }
    }
    .toolbar {
      ToolbarItem {
        let differing = store.pullable
        if differing.count > 1 {
          Button { pullAllPlans = store.pullAllPlans(); confirmPullAll = true } label: { Label("Use Steam's Page for All", systemImage: "arrow.down.doc") }
            .help("Write the Steam page into workshop.txt for every project whose page differs. Projects with unsaved edits are skipped.")
            .confirmationDialog("Use the Steam page for \(differing.count) projects?", isPresented: $confirmPullAll) {
              Button("Update \(differing.count) workshop.txt Files") { store.pullAllPages(pullAllPlans) }
            } message: {
              Text(differing.map { store.pullSummary($0) }.joined(separator: "\n\n"))
            }
        }
      }
      ToolbarItem {
        Button { Task { await store.refreshSteam() } } label: { Label("Check Steam", systemImage: "arrow.clockwise") }
          .disabled(store.refreshing)
          .help("Check every project against Steam now")
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in store.recheckSelected() }
    .onChange(of: store.selection) { store.recheckSelected() }
    .onOpenURL { url in
      // zomboid-workshop-manager://item/<workshop id>  or  zomboid-workshop-manager://gif-maker
      if url.host == "item", let wid = url.pathComponents.dropFirst().first { store.select(workshopID: wid) }
      if url.host == "gif-maker" { store.tab = .gifMaker }
    }
    .overlay(alignment: .top) {
      if let e = store.globalError {
        Banner(color: .red, symbol: "exclamationmark.octagon", text: e).padding()
      }
    }
  }
}

struct ProjectRow: View {
  @EnvironmentObject var store: Store
  @EnvironmentObject var comments: CommentCenter
  @ObservedObject var item: ItemState

  var body: some View {
    HStack(spacing: 10) {
      PreviewImage(url: item.project.preview, size: 34)
      VStack(alignment: .leading, spacing: 2) {
        Text(item.project.page.title.isEmpty ? item.project.id : item.project.page.title).lineLimit(1)
        Text(summary).font(.caption).foregroundStyle(item.needsAttention ? .orange : .secondary)
          .fixedSize(horizontal: false, vertical: true)
          .help(summary)
      }
      Spacer()
      let unread = comments.unread(item)
      if unread > 0 { CountBadge(count: unread) }
      if let wid = item.project.workshopID {
        let snaps = store.history.snapshots(wid)
        if snaps.count > 1 { Sparkline(snapshots: snaps) }
        if let subs = snaps.last?.values["subs"] {
          Text(subs.formatted()).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            .help("Subscribers")
        }
      }
      if item.busy != nil { ProgressView().controlSize(.small) }
      else if item.needsAttention { Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange) }
    }
    .padding(.vertical, 2)
  }

  /// Everything that needs attention, never cut off.
  var summary: String {
    if item.project.workshopID == nil { return item.check.errors.isEmpty ? "Not published yet" : "Fails the game's upload checks" }
    var lines = item.check.errors.isEmpty ? [] : ["Fails the game's upload checks"]
    lines += item.syncNotes
    if !item.unsaved.isEmpty { lines.append("Unsaved edits: " + item.unsaved.map(\.rawValue).joined(separator: ", ")) }
    let changed = item.changedFiles.count
    if changed > 0 { lines.append("\(changed) file\(changed == 1 ? "" : "s") not uploaded") }
    if lines.isEmpty { return item.page == .unknown ? "Not checked yet" : "Up to date" }
    return lines.joined(separator: "\n")
  }
}

struct PreviewImage: View {
  var url: URL
  var size: CGFloat
  var body: some View {
    Group {
      if let img = NSImage(contentsOf: url) {
        Image(nsImage: img).resizable().interpolation(.high)
      } else {
        RoundedRectangle(cornerRadius: 4).fill(.quaternary)
          .overlay(Image(systemName: "photo").foregroundStyle(.secondary))
      }
    }
    .frame(width: size, height: size)
    .clipShape(RoundedRectangle(cornerRadius: size > 60 ? 8 : 4))
  }
}

struct Banner: View {
  var color: Color
  var symbol: String
  var text: String
  var dismiss: (() -> Void)?
  var body: some View {
    HStack(alignment: .top, spacing: 8) {
      Image(systemName: symbol).foregroundStyle(color)
      Text(text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 0)
      if let dismiss {
        Button(action: dismiss) { Image(systemName: "xmark") }
          .buttonStyle(.plain).foregroundStyle(.secondary).help("Dismiss").accessibilityLabel("Dismiss")
      }
    }
    .padding(10)
    .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
  }
}

struct ProjectDetail: View {
  @EnvironmentObject var store: Store
  @EnvironmentObject var comments: CommentCenter
  @ObservedObject var item: ItemState
  @AppStorage("showPreview") private var showPreview = true

  var project: Project { item.project }
  var editing: Bool { !item.unsaved.isEmpty }

  var body: some View {
    VStack(spacing: 0) {
      topBar
      tabBar
      Divider()
      switch store.tab {
      case .engagement: page { engagement }
      case .details: details.disabled(item.busy != nil)
      case .media: page { MediaBox(item: item) }.disabled(item.busy != nil)
      case .gifMaker:
        // The tab decides the size. Otherwise the editor asks for its widest layout and runs off the edge.
        GeometryReader { g in GifMakerView(maker: store.gifMaker, item: item).frame(width: g.size.width, height: g.size.height) }
      }
    }
    // Outside .disabled, so the sheet's buttons keep working.
    .sheet(item: $item.plan) { plan in
      SyncSheet(item: item, plan: plan).environmentObject(store).id(plan.id)
    }
  }

  // MARK: tabs

  var tabBar: some View {
    HStack(spacing: 4) {
      ForEach(ModTab.allCases) { t in
        let on = store.tab == t
        Button { store.tab = t } label: {
          HStack(spacing: 6) {
            Label(t.rawValue, systemImage: t.symbol).fontWeight(on ? .semibold : .regular)
            badge(t)
          }
          .padding(.horizontal, 14).padding(.vertical, 8)
          .overlay(alignment: .bottom) { if on { Rectangle().fill(Color.accentColor).frame(height: 2) } }
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(on ? Color.primary : Color.secondary)
        .accessibilityAddTraits(on ? .isSelected : [])
      }
      Spacer()
    }
    .padding(.horizontal, 12)
    .background(.bar)
  }

  @ViewBuilder func badge(_ t: ModTab) -> some View {
    switch t {
    case .engagement:
      let n = comments.unread(item)
      if n > 0 { CountBadge(count: n) }
    case .details:
      if item.needsAttention || editing { dot("Something here needs attention", .orange) }
    case .media:
      if !item.pendingMedia.isEmpty { dot("Changes not sent to Steam yet", .blue) }
    case .gifMaker: EmptyView()
    }
  }

  func dot(_ help: String, _ color: Color) -> some View {
    Circle().fill(color).frame(width: 7, height: 7).help(help).accessibilityLabel(help)
  }

  func page<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 18) { content() }
        .padding(20)
        .frame(maxWidth: 1400, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  @ViewBuilder var engagement: some View {
    if let wid = project.workshopID {
      StatsBox(snapshots: store.history.snapshots(wid)).id("\(wid)-\(store.historyVersion)")
      CommentsBox(item: item, wid: wid)
    } else {
      Text("Stats and comments show here once this mod is on the Workshop.").foregroundStyle(.secondary)
    }
  }

  var details: some View {
    ScrollViewReader { scroller in
      page {
        if !item.syncNotes.isEmpty {
          HStack {
            Banner(color: .orange, symbol: "arrow.left.arrow.right", text: "Not in sync with Steam\n" + item.syncNotes.joined(separator: "\n"))
            Button("Show Sync Buttons") { withAnimation { scroller.scrollTo("sync", anchor: .center) } }
          }
        }
        pageEditor
        checks
        requiredItems
        files
        if let wid = project.workshopID {
          UploadHistoryBox(records: store.uploads.records(wid)).id("\(wid)-\(store.uploadsVersion)")
        }
      }
    }
  }

  // MARK: top bar (stays in place while the rest scrolls)

  /// Progress and results are here too, so they show wherever you have scrolled to.
  var topBar: some View {
    VStack(alignment: .leading, spacing: 12) {
      header.disabled(item.busy != nil)
      if let b = item.busy { Banner(color: .blue, symbol: "arrow.triangle.2.circlepath", text: b) }
      if let e = item.error { Banner(color: .red, symbol: "exclamationmark.octagon", text: e) { item.error = nil } }
      if let m = item.message { Banner(color: .green, symbol: "checkmark.circle", text: m) { item.message = nil } }
    }
    .padding(.horizontal, 20).padding(.vertical, 14)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(.bar)
    // On its own view, because the sync sheet is on the outer one.
    .sheet(item: $item.upload) { review in
      UploadSheet(item: item, review: review).environmentObject(store).id(review.id)
    }
  }

  var header: some View {
    HStack(alignment: .top, spacing: 16) {
      PreviewImage(url: project.preview, size: 96)
      VStack(alignment: .leading, spacing: 6) {
        Text(project.page.title.isEmpty ? project.id : project.page.title).font(.title2.bold())
        Text("~/Zomboid/Workshop/\(project.id)").font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
        if let wid = project.workshopID {
          Text("Workshop ID \(wid) · \(project.page.visibility.label)").font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
        }
        ViewThatFits(in: .horizontal) {
          HStack { fileButtons; previewButton }
          VStack(alignment: .leading, spacing: 6) {
            HStack { fileButtons }
            previewButton
          }
        }
        .controlSize(.small)
      }
      Spacer(minLength: 0)
      UploadButton(item: item).fixedSize()
    }
  }

  @ViewBuilder var fileButtons: some View {
    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([project.workshopTxt]) }
    if let wid = project.workshopID {
      Button("Open on Steam") {
        NSWorkspace.shared.open(URL(string: "https://steamcommunity.com/sharedfiles/filedetails/?id=\(wid)")!)
      }
    }
    Button("Reload") { store.reloadLocal(item) }
      .help("Read workshop.txt and Contents again. Unsaved edits are kept.")
  }

  var previewButton: some View {
    Button("Choose Preview Image…") { store.pickPreview(item) }
  }

  // MARK: page editor

  var pageEditor: some View {
    GroupBox {
      VStack(alignment: .leading, spacing: 10) {
        LabeledContent("Title") { TextField("Title", text: $item.draft.title) }
        FieldSyncRow(item: item, field: .title)
        LabeledContent("Visibility") {
          Picker("", selection: $item.draft.visibility) {
            ForEach(Visibility.allCases) { Text($0.label).tag($0) }
          }
          .labelsHidden().fixedSize()
        }
        FieldSyncRow(item: item, field: .visibility)
        LabeledContent("Tags") { TagPicker(selected: $item.draft.tags, allowed: store.allowedTags) }
        FieldSyncRow(item: item, field: .tags)
        VStack(alignment: .leading, spacing: 4) {
          HStack {
            Text("Description (Steam BBCode)")
            Spacer()
            Toggle("Steam Preview", isOn: $showPreview).toggleStyle(.switch).controlSize(.small)
          }
          HStack(spacing: 10) {
            TextEditor(text: $item.draft.description)
              .font(.system(.body, design: .monospaced))
              .overlay(RoundedRectangle(cornerRadius: 4).stroke(.quaternary))
            if showPreview {
              SteamPreview(title: item.draft.title, description: item.localIDLines?.appended(to: item.draft.description) ?? item.draft.description)
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(.quaternary))
            }
          }
          .frame(height: 440)
          if project.workshopID != nil { SyncBar(item: item).id("sync") }
          Text("The Workshop ID and Mod ID lines are always added at the bottom when the page is sent, then checked on Steam. Don't type them here.")
            .font(.caption).foregroundStyle(.secondary)
        }
        HStack {
          if countIDBlocks(project.page.description) > 0 {
            Button("Clean Description") { store.cleanDescription(item) }
              .help("Remove the Workshop ID / Mod ID lines that were copied into workshop.txt")
          }
          Spacer()
          Button("Discard Changes") { item.draft = project.page }.disabled(!editing)
          Button("Save to workshop.txt") { store.saveLocalPage(item, item.draft) }
            .keyboardShortcut("s").disabled(!editing)
        }
      }
      .padding(6)
    } label: {
      Label("Page", systemImage: "doc.text")
    }
  }

  // MARK: required items

  @ViewBuilder var requiredItems: some View {
    let req = store.required(item)
    if !req.isEmpty {
      GroupBox {
        VStack(alignment: .leading, spacing: 6) {
          ForEach(req, id: \.modID) { r in
            if let w = r.workshopID {
              Label("\(r.modID) (\(w))" + (r.onSteam ? "" : ": not set on Steam yet"), systemImage: r.onSteam ? "checkmark.circle" : "exclamationmark.triangle")
                .foregroundStyle(r.onSteam ? .green : .orange)
            } else {
              Label("\(r.modID): not one of your projects here, so add it on its Steam page by hand", systemImage: "questionmark.circle")
                .foregroundStyle(.secondary)
            }
          }
          if project.workshopID != nil, req.contains(where: { !$0.onSteam && $0.workshopID != nil }) {
            Button("Add Missing Required Items on Steam") { store.addRequiredItems(item) }.disabled(item.busy != nil || item.steam == nil)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(6)
      } label: {
        Label("Required Items (from mod.info require=)", systemImage: "link")
      }
    }
  }

  // MARK: checks

  var checks: some View {
    GroupBox {
      VStack(alignment: .leading, spacing: 6) {
        if item.check.errors.isEmpty {
          Label("Passes the game's upload checks", systemImage: "checkmark.seal").foregroundStyle(.green)
        }
        ForEach(item.check.errors, id: \.self) { ProblemRow(problem: $0) }
        ForEach(item.check.warnings, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
        if !item.check.modIDs.isEmpty {
          Text("Mod IDs: " + item.check.modIDs.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(6)
    } label: {
      Label("Checks", systemImage: "checklist")
    }
  }

  // MARK: files

  var files: some View {
    GroupBox {
      VStack(alignment: .leading, spacing: 6) {
        switch item.content {
        case .unknown:
          Text(project.workshopID == nil ? "Not on Steam yet. Everything in Contents will be uploaded." : "Not checked yet.")
            .foregroundStyle(.secondary)
        case .match:
          Label("Contents matches the latest Steam upload", systemImage: "checkmark.circle").foregroundStyle(.green)
        case .steamCopyMissing:
          HStack {
            Text("This Mac doesn't have the latest Steam upload, so files can't be compared yet.").foregroundStyle(.secondary)
            Button("Download to Compare") { store.download(item) }
          }
        case .differs(let diffs):
          Text("\(diffs.count) file\(diffs.count == 1 ? " differs" : "s differ") from the latest Steam upload. Players who load your local copy get kicked for a checksum mismatch until you upload.")
          ForEach(diffs.prefix(300)) { FileDifferenceRow(file: $0) }
          if diffs.count > 300 { Text("…and \(diffs.count - 300) more").font(.caption) }
        }
        if let p = item.previewChange {
          Label("The preview image (\(p.path)) isn't on Steam yet. It goes with the next upload.", systemImage: "photo").foregroundStyle(.orange)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(6)
    } label: {
      Label("Files", systemImage: "folder")
    }
  }
}

struct TagPicker: View {
  @Binding var selected: [String]
  var allowed: [String]

  var body: some View {
    let extra = selected.filter { t in !allowed.contains { $0.lowercased() == t.lowercased() } }
    let all = allowed + extra
    LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), alignment: .leading)], alignment: .leading, spacing: 4) {
      ForEach(all, id: \.self) { tag in
        Toggle(tag, isOn: Binding(
          get: { selected.contains { $0.lowercased() == tag.lowercased() } },
          set: { on in
            if on { selected.append(tag) } else { selected.removeAll { $0.lowercased() == tag.lowercased() } }
          }))
        .toggleStyle(.checkbox)
        .foregroundStyle(extra.contains(tag) ? .orange : .primary)
      }
    }
  }
}

struct SettingsView: View {
  @EnvironmentObject var store: Store
  @State private var settings = AppSettings.load()
  @State private var openAtLogin = SMAppService.mainApp.status == .enabled

  var body: some View {
    Form {
      LabeledContent("Project Zomboid app") {
        HStack {
          Text(settings.gameApp).lineLimit(1).truncationMode(.middle).frame(maxWidth: 320, alignment: .leading)
          Button("Choose…") { pick(\.gameApp, folder: false) }
        }
      }
      LabeledContent("Workshop projects folder") {
        HStack {
          Text(settings.workshopDir).lineLimit(1).truncationMode(.middle).frame(maxWidth: 320, alignment: .leading)
          Button("Choose…") { pick(\.workshopDir, folder: true) }
        }
      }
      Toggle("Open at login (keeps checking Steam for page edits)", isOn: $openAtLogin)
        .onChange(of: openAtLogin) { _, on in
          do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
          catch { openAtLogin = !on }
        }
    }
    .padding(20)
    .frame(width: 620)
  }

  func pick(_ key: WritableKeyPath<AppSettings, String>, folder: Bool) {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = folder
    panel.canChooseFiles = !folder
    panel.treatsFilePackagesAsDirectories = false
    if !folder { panel.allowedContentTypes = [.application] }
    if panel.runModal() == .OK, let url = panel.url {
      settings[keyPath: key] = url.path
      settings.save()
      store.loadProjects()
    }
  }
}

struct MenuBarContent: View {
  @EnvironmentObject var store: Store
  @EnvironmentObject var comments: CommentCenter
  @Environment(\.openWindow) var openWindow

  var body: some View {
    let commented = store.items.filter { comments.unread($0) > 0 }
    ForEach(commented) { item in
      let n = comments.unread(item)
      Button("💬 \(item.project.page.title): \(n) new comment\(n == 1 ? "" : "s")") { store.tab = .engagement; show(item.id) }
    }
    if !commented.isEmpty { Divider() }
    let attention = store.items.filter { $0.needsAttention }
    if attention.isEmpty {
      Text("All Workshop projects in sync")
    } else {
      ForEach(attention) { item in
        Button("⚠︎ \(item.project.page.title)") { show(item.id) }
      }
    }
    Divider()
    Button("Check Steam Now") { Task { await store.refreshSteam() } }
    Button("Open Zomboid Workshop Manager") { show(nil) }
    Divider()
    Button("Quit") { NSApp.terminate(nil) }
  }

  func show(_ id: String?) {
    if let id { store.selection = id }
    openWindow(id: "main")
    NSApp.activate(ignoringOtherApps: true)
  }
}

/// Live preview of the description, rendered like the Workshop page.
struct SteamPreview: NSViewRepresentable {
  var title: String
  var description: String

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeNSView(context: Context) -> WKWebView {
    let web = WKWebView()
    web.navigationDelegate = context.coordinator
    web.setValue(false, forKey: "drawsBackground")
    web.loadHTMLString(BBCode.page, baseURL: URL(string: "https://steamcommunity.com/"))
    return web
  }

  func updateNSView(_ web: WKWebView, context: Context) {
    context.coordinator.show(web, title: title, html: BBCode.html(description))
  }

  final class Coordinator: NSObject, WKNavigationDelegate {
    var loaded = false
    var pending: (WKWebView, String, String)?

    func show(_ web: WKWebView, title: String, html: String) {
      guard loaded else { pending = (web, title, html); return }
      // Swap the content in place so the scroll position stays put while typing.
      let t = (try? String(data: JSONEncoder().encode(title), encoding: .utf8)) ?? "\"\""
      let h = (try? String(data: JSONEncoder().encode(html), encoding: .utf8)) ?? "\"\""
      web.evaluateJavaScript("document.getElementById('title').textContent=\(t);document.getElementById('c').innerHTML=\(h);")
    }

    func webView(_ web: WKWebView, didFinish navigation: WKNavigation!) {
      loaded = true
      if let (w, t, h) = pending { pending = nil; show(w, title: t, html: h) }
    }

    // Clicked links open in the browser, not in the preview.
    func webView(_ web: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
      if action.navigationType == .linkActivated, let url = action.request.url {
        if url.scheme == "http" || url.scheme == "https" { NSWorkspace.shared.open(url) }
        decisionHandler(.cancel)
      } else {
        decisionHandler(.allow)
      }
    }
  }
}
