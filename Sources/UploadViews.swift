// The upload button in the top bar, and the sheet that shows what to fix or
// asks which page version to use, confirms an upload and asks for change notes.

import SwiftUI

/// One upload, as checked. If any of this has changed by the time it is
/// confirmed, nothing is sent.
struct UploadReview: Identifiable {
  let id = UUID()
  var isNew: Bool
  /// Anything here blocks the upload.
  var problems: [UploadProblem]
  var warnings: [String]
  var files: [FileDifference]
  /// The page in workshop.txt, and the one on Steam (nil for a new project).
  var page: PageText
  var steamPage: PageText?
  var steamRaw: PageText?
  var states: [PageField: FieldState]
  var idProblem: String?

  /// Fields where workshop.txt and Steam differ, so a version must be chosen.
  var differing: [PageField] { PageField.allCases.filter { (states[$0] ?? .same) != .same } }

  /// workshop.txt's page, with Steam's version of these fields.
  func target(fromSteam: Set<PageField>) -> PageText {
    var out = page
    if let steamPage { for f in differing where fromSteam.contains(f) { out.copy(f, from: steamPage) } }
    return out
  }
}

/// Active only when there are file changes to upload, or the project is new.
struct UploadButton: View {
  @EnvironmentObject var store: Store
  @ObservedObject var item: ItemState

  var body: some View {
    let isNew = item.project.workshopID == nil
    let active = item.hasUpload && item.busy == nil
    VStack(alignment: .trailing, spacing: 6) {
      Button { store.reviewUpload(item) } label: {
        Label(isNew ? "Publish to Steam…" : "Upload to Steam…", systemImage: "icloud.and.arrow.up")
      }
      .buttonStyle(SyncButtonStyle(needed: active))
      .disabled(!active)
      Text(status).font(.caption).foregroundStyle(.secondary)
      if item.content == .steamCopyMissing {
        Button("Download to Compare") { store.download(item) }.controlSize(.small)
          .help("This Mac doesn't have the latest Steam upload. Download it to see which files changed.")
      }
    }
  }

  var status: String {
    if item.project.workshopID == nil { return "Not on Steam yet" }
    switch item.content {
    case .unknown: return "Files not checked yet"
    case .steamCopyMissing: return "Can't compare files yet"
    case .match, .differs:
      let n = item.changedFiles.count
      return n == 0 ? "No file changes" : "\(n) file\(n == 1 ? "" : "s") changed"
    }
  }
}

struct ProblemRow: View {
  var problem: UploadProblem
  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      Label(problem.text, systemImage: "xmark.octagon").foregroundStyle(.red)
      Text("How to fix: \(problem.fix)").font(.callout).foregroundStyle(.secondary).padding(.leading, 24)
    }
    .textSelection(.enabled)
    .fixedSize(horizontal: false, vertical: true)
  }
}

struct FileDifferenceRow: View {
  var file: FileDifference
  var body: some View {
    HStack(alignment: .firstTextBaseline) {
      Text(file.kind.rawValue).font(.caption).foregroundStyle(file.kind == .onlyOnSteam ? .red : .orange).frame(width: 110, alignment: .leading)
      Text(file.path).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
    }
  }
}

struct UploadSheet: View {
  enum Step { case choosePage, confirm, askForNotes, writeNotes }
  enum Version { case local, steam }

  @EnvironmentObject var store: Store
  @ObservedObject var item: ItemState
  var review: UploadReview
  @State private var step: Step
  /// Nothing is chosen for you.
  @State private var choices: [PageField: Version] = [:]
  @FocusState private var notesFocused: Bool
  @State private var previewFixed = false

  /// The preview is over Steam's (or the game's) size limit and can be shrunk here.
  var previewTooBig: Bool {
    let url = item.project.preview
    guard FileManager.default.fileExists(atPath: url.path), let i = MediaFit.info(url) else { return false }
    return item.project.options.steamPreviewRules ? MediaFit.problem(url) != nil : i.bytes > 1_024_000
  }

  init(item: ItemState, review: UploadReview) {
    self.item = item
    self.review = review
    _step = State(initialValue: review.differing.isEmpty ? .confirm : .choosePage)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      if !review.problems.isEmpty { blocked } else {
        switch step {
        case .choosePage: choosePage
        case .confirm: confirm
        case .askForNotes: askForNotes
        case .writeNotes: writeNotes
        }
      }
    }
    .padding(20)
    .frame(width: 620)
  }

  var verb: String { review.isNew ? "Publish" : "Upload" }
  var hasNotes: Bool { !item.changeNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

  var fromSteam: Set<PageField> { Set(choices.filter { $0.value == .steam }.keys) }
  var target: PageText { review.target(fromSteam: fromSteam) }

  func send() { store.confirmUpload(item, review, fromSteam: fromSteam) }

  var cancel: some View {
    Button("Cancel") { item.upload = nil }.keyboardShortcut(.cancelAction)
  }

  // MARK: checks failed

  @ViewBuilder var blocked: some View {
    let n = review.problems.count
    Text("Can't \(verb.lowercased()) yet").font(.title2.bold())
    Text("Fix \(n == 1 ? "this problem" : "these \(n) problems") first. Nothing was uploaded.")
    ScrollView {
      VStack(alignment: .leading, spacing: 12) {
        ForEach(review.problems, id: \.self) { ProblemRow(problem: $0) }
        if previewTooBig {
          Divider()
          Text("Fix the preview image").font(.headline)
          FitMediaRow(url: item.project.preview) { fixed in
            store.choosePreview(item, from: fixed, steamRules: !Store.meetsGameRules(fixed))
            previewFixed = true
          }
          if previewFixed {
            Label("A smaller copy is now the preview. Click Check Again.", systemImage: "checkmark.circle").foregroundStyle(.green)
          }
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .frame(minHeight: 120, maxHeight: 360)
    HStack {
      Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.project.workshopTxt]) }
      Spacer()
      Button("Close") { item.upload = nil }.keyboardShortcut(.cancelAction)
      Button("Check Again") { store.reviewUpload(item) }.disabled(item.busy != nil)
    }
  }

  // MARK: choose the page version

  @ViewBuilder var choosePage: some View {
    let fields = review.differing
    let allChosen = fields.allSatisfy { choices[$0] != nil }
    let problems = allChosen ? item.problems(sending: target) : []
    Text("workshop.txt and Steam don't match").font(.title2.bold())
    Text("This upload also sends the page. Choose which version to use. If you choose Steam's, workshop.txt is updated to match and the old file is backed up. Nothing changes until you confirm the upload.")
      .fixedSize(horizontal: false, vertical: true)
    if fields.count > 1 {
      HStack {
        Button("Use workshop.txt for All") { choose(.local) }
        Button("Use Steam for All") { choose(.steam) }
      }
    }
    ScrollView {
      VStack(alignment: .leading, spacing: 12) {
        ForEach(fields) { f in
          if f != fields.first { Divider() }
          fieldChoice(f)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .frame(minHeight: 160, maxHeight: 380)
    ForEach(problems, id: \.self) { ProblemRow(problem: $0) }
    HStack {
      Spacer()
      cancel
      Button("Continue") { step = .confirm }
        .buttonStyle(SyncButtonStyle(needed: allChosen && problems.isEmpty))
        .disabled(!allChosen || !problems.isEmpty)
    }
  }

  func choose(_ version: Version) { for f in review.differing { choices[f] = version } }

  @ViewBuilder func fieldChoice(_ f: PageField) -> some View {
    if let steam = review.steamPage {
      VStack(alignment: .leading, spacing: 6) {
        Text("\(f.rawValue) (\((review.states[f] ?? .unknown).inlineLabel))").bold()
        Picker("\(f.rawValue) version", selection: Binding(get: { choices[f] }, set: { choices[f] = $0 })) {
          Text(f == .description ? "workshop.txt" : "workshop.txt: \(value(f, review.page))").tag(Version?.some(.local))
          Text(f == .description ? "Steam" : "Steam: \(value(f, steam))").tag(Version?.some(.steam))
        }
        .pickerStyle(.radioGroup)
        .labelsHidden()
        if f == .description {
          Text("+ only in workshop.txt, − only on Steam").font(.caption).foregroundStyle(.secondary)
          DiffLines(lines: lineDiff(steam.normalized().description, review.page.normalized().description))
        }
      }
    }
  }

  func value(_ f: PageField, _ page: PageText) -> String {
    let text: String
    switch f {
    case .title: text = page.title
    case .visibility: text = page.visibility.label
    case .tags: text = page.tags.joined(separator: ", ")
    case .description: text = page.description
    }
    return text.isEmpty ? "(empty)" : text
  }

  /// What the chosen versions change on Steam and in workshop.txt.
  var pageChanges: [String] {
    guard let steam = review.steamPage else { return [] }
    var out = review.differing.map { f in
      fromSteam.contains(f)
        ? "\(f.rawValue): keeps Steam's version. workshop.txt changes: \(review.page.changeSummary(f, to: steam))"
        : "\(f.rawValue): uses workshop.txt. Steam changes: \(steam.changeSummary(f, to: review.page))"
    }
    if let p = review.idProblem { out.append("ID lines will be fixed on Steam: \(p)") }
    return out
  }

  // MARK: confirm

  @ViewBuilder var confirm: some View {
    Text("\(verb) “\(target.title)” to the Steam Workshop?").font(.title2.bold())
    Label("All upload checks passed", systemImage: "checkmark.seal").foregroundStyle(.green)
    Text(review.isNew
      ? "This creates a new Workshop item (\(review.page.visibility.label.lowercased())) with these files and the page from workshop.txt."
      : "Subscribers get this update. workshop.txt is sent too\(review.differing.isEmpty ? "." : ", using the versions you chose.")")
      .fixedSize(horizontal: false, vertical: true)
    fileList
    HStack(alignment: .top) {
      VStack(alignment: .leading, spacing: 2) {
        Text("Change notes:").bold()
        Text(hasNotes ? item.changeNote : review.isNew ? "None yet. Without any, the note is “First upload”." : "None yet.")
          .lineLimit(4).help(item.changeNote).foregroundStyle(hasNotes ? .primary : .secondary)
      }
      Spacer()
      Button(hasNotes ? "Edit Change Notes…" : "Add Change Notes…") { step = .writeNotes }
    }
    if !review.isNew || !review.warnings.isEmpty {
      ScrollView {
        VStack(alignment: .leading, spacing: 6) {
          if !review.isNew {
            Text(pageChanges.isEmpty ? "workshop.txt already matches Steam." : "Page:").bold()
            ForEach(pageChanges, id: \.self) { Text("• \($0)") }
          }
          ForEach(review.warnings, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .frame(maxHeight: 120)
    }
    HStack {
      if !review.differing.isEmpty { Button("Back") { step = .choosePage } }
      Spacer()
      cancel
      Button(verb) {
        // A first publish has no earlier version to describe; its note is "First upload".
        if review.isNew || hasNotes { send() } else { step = .askForNotes }
      }
      .buttonStyle(SyncButtonStyle(needed: item.busy == nil))
      .disabled(item.busy != nil)
    }
  }

  var fileList: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("\(review.files.count) file\(review.files.count == 1 ? "" : "s"):").bold()
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 4) {
          ForEach(review.files) { FileDifferenceRow(file: $0) }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .frame(height: min(200, CGFloat(review.files.count) * 22 + 24))
      .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
    }
  }

  // MARK: change notes

  @ViewBuilder var askForNotes: some View {
    let n = review.files.count
    Text("No change notes").font(.title2.bold())
    Text("You have not added any change notes for this upload. \(n) file\(n == 1 ? " has" : "s have") been updated since your last upload. Would you like to provide users with context for these changes?")
      .fixedSize(horizontal: false, vertical: true)
    fileList
    HStack {
      cancel
      Spacer()
      Button("No, Upload Now") { send() }.disabled(item.busy != nil)
      Button("Yes, Add Change Notes") { step = .writeNotes }.keyboardShortcut(.defaultAction)
    }
  }

  /// The last ten different notes sent for this mod, newest first.
  var earlierNotes: [String] {
    var seen: Set<String> = []
    let all = item.project.workshopID.map { store.uploads.records($0).map(\.note) } ?? []
    return Array(all.filter { !$0.isEmpty && seen.insert($0).inserted }.prefix(10))
  }

  @ViewBuilder var writeNotes: some View {
    Text("Change notes").font(.title2.bold())
    Text("Tell players what changed. They see this on the item's Change Notes tab.")
    TextEditor(text: $item.changeNote)
      .focused($notesFocused)
      .frame(height: 140)
      .overlay(RoundedRectangle(cornerRadius: 4).stroke(.quaternary))
      .onAppear { notesFocused = true }
    if !earlierNotes.isEmpty {
      Menu("Reuse an Earlier Note") {
        ForEach(earlierNotes, id: \.self) { n in
          Button(n.replacingOccurrences(of: "\n", with: " ").prefix(70) + (n.count > 70 ? "…" : "")) { item.changeNote = n }
        }
      }
      .fixedSize()
    }
    fileList
    HStack {
      cancel
      Spacer()
      Button("Back") { step = .confirm }
      Button(verb) { send() }
        .buttonStyle(SyncButtonStyle(needed: hasNotes && item.busy == nil))
        .disabled(!hasNotes || item.busy != nil)
    }
  }
}
