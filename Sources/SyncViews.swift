// The sync buttons under the description, the per-field rows, and the sheet
// that reviews, runs and confirms a sync.

import SwiftUI

/// Filled orange when there is something to sync, plain otherwise. Drawn here
/// because the system's prominent buttons turn grey in inactive windows.
struct SyncButtonStyle: ButtonStyle {
  var needed: Bool
  @Environment(\.isEnabled) private var enabled

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .fontWeight(needed ? .bold : .regular)
      .multilineTextAlignment(.center)
      .fixedSize(horizontal: false, vertical: true)
      .padding(.horizontal, 12).padding(.vertical, 7)
      .foregroundStyle(needed ? Color.black : enabled ? Color.primary : Color.secondary)
      .background(needed ? Color.orange : Color.gray.opacity(0.2), in: RoundedRectangle(cornerRadius: 7))
      .opacity(configuration.isPressed ? 0.7 : 1)
      .contentShape(Rectangle())
  }
}

/// Left: workshop.txt → Steam. Right, under the preview: Steam → workshop.txt and the ID lines.
struct SyncBar: View {
  @EnvironmentObject var store: Store
  @ObservedObject var item: ItemState

  var body: some View {
    let push = item.fields { $0.wantsPush }, pull = item.fields { $0.wantsPull }
    let differs = !item.fields { $0 != .same }.isEmpty
    let checked = item.steamPage != nil
    VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: .top, spacing: 10) {
        column("workshop.txt → Steam") {
          Button { store.reviewSync(item, .toSteam) } label: {
            Label(push.isEmpty ? "Send to Steam…" : "Send to Steam: \(names(push))…", systemImage: "arrow.up.circle").frame(maxWidth: .infinity)
          }
          .buttonStyle(SyncButtonStyle(needed: !push.isEmpty))
          .disabled(!differs)
          note(!checked ? "Steam hasn't been checked yet." : push.isEmpty ? "Nothing new to send." : details(push, toSteam: true))
        }
        column("Steam → workshop.txt") {
          Button { store.reviewSync(item, .toLocal) } label: {
            Label(pull.isEmpty ? "Update workshop.txt from Steam…" : "Update workshop.txt: \(names(pull))…", systemImage: "arrow.down.circle").frame(maxWidth: .infinity)
          }
          .buttonStyle(SyncButtonStyle(needed: !pull.isEmpty))
          .disabled(!differs)
          note(!checked ? "Steam hasn't been checked yet." : pull.isEmpty ? "Nothing new on Steam." : details(pull, toSteam: false))
          if let problem = item.idProblem {
            Button { store.reviewSync(item, .fixIDs) } label: {
              Label("Fix ID Lines on Steam…", systemImage: "number").frame(maxWidth: .infinity)
            }
            .buttonStyle(SyncButtonStyle(needed: true))
            note(problem)
          }
        }
      }
      if let busy = item.busy {
        HStack { ProgressView().controlSize(.small); Text(busy) }
      } else if let error = item.error {
        Banner(color: .red, symbol: "exclamationmark.octagon", text: error)
      } else if let last = item.lastSync, !(last.hasPrefix("Checked") && !item.syncNotes.isEmpty) {
        Banner(color: last.hasPrefix("Failed") ? .red : .green,
               symbol: last.hasPrefix("Failed") ? "exclamationmark.octagon" : "checkmark.circle", text: last)
      }
    }
  }

  func names(_ f: [PageField]) -> String { f.map(\.rawValue).joined(separator: ", ") }

  func details(_ f: [PageField], toSteam: Bool) -> String {
    guard let sp = item.steamPage else { return "" }
    let states = item.states
    return f.map { x in
      let change = toSteam ? sp.changeSummary(x, to: item.draft) : item.draft.changeSummary(x, to: sp)
      return "\(x.rawValue) (\((states[x] ?? .same).inlineLabel)): \(change)"
    }.joined(separator: "\n")
  }

  func column<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(title).font(.caption.bold()).foregroundStyle(.secondary)
      content()
    }
    .frame(maxWidth: .infinity, alignment: .topLeading)
  }

  func note(_ text: String) -> some View {
    Text(text).font(.caption).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
  }
}

/// Shown under the title, visibility or tags when that field is out of sync.
struct FieldSyncRow: View {
  @EnvironmentObject var store: Store
  @ObservedObject var item: ItemState
  var field: PageField

  var body: some View {
    if let state = item.states[field], state != .same, let sp = item.steamPage {
      VStack(alignment: .leading, spacing: 6) {
        Label("\(field.rawValue): \(state.inlineLabel). "
          + (state == .steam ? "Updating workshop.txt: \(item.draft.changeSummary(field, to: sp))"
             : "Sending to Steam: \(sp.changeSummary(field, to: item.draft))"),
          systemImage: "arrow.left.arrow.right")
          .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        HStack {
          Button("Send \(field.rawValue) to Steam…") { store.reviewSync(item, .toSteam, only: field) }
            .buttonStyle(SyncButtonStyle(needed: state.wantsPush))
          Button("Use Steam's \(field.rawValue)…") { store.reviewSync(item, .toLocal, only: field) }
            .buttonStyle(SyncButtonStyle(needed: state.wantsPull))
        }
      }
    }
  }
}

struct SyncSheet: View {
  @EnvironmentObject var store: Store
  @ObservedObject var item: ItemState
  var plan: SyncPlan
  @State private var selected: Set<PageField>

  init(item: ItemState, plan: SyncPlan) {
    self.item = item
    self.plan = plan
    _selected = State(initialValue: plan.preselected)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text(title).font(.title2.bold())
      Text(item.project.page.title).foregroundStyle(.secondary)
      switch item.stage {
      case .review:
        ScrollView { SyncReview(plan: plan, selected: $selected).frame(maxWidth: .infinity, alignment: .leading) }
          .frame(minHeight: 220, maxHeight: 460)
        HStack {
          Spacer()
          Button("Cancel") { item.plan = nil }.keyboardShortcut(.cancelAction)
          Button(confirmLabel) { store.confirmSync(item, plan, selected) }
            .buttonStyle(SyncButtonStyle(needed: canConfirm))
            .disabled(!canConfirm || item.busy != nil)
        }
      case .working:
        HStack { ProgressView().controlSize(.small); Text(item.busy ?? "Working") }
      case .done(let text):
        Banner(color: .green, symbol: "checkmark.circle.fill", text: text)
        HStack { Spacer(); Button("Done") { item.plan = nil }.keyboardShortcut(.defaultAction) }
      case .failed(let text):
        Banner(color: .red, symbol: "exclamationmark.octagon.fill", text: text)
        HStack {
          Spacer()
          Button("Close") { item.plan = nil }.keyboardShortcut(.cancelAction)
          Button("Review Again") { store.reviewSync(item, plan.direction) }.disabled(item.busy != nil)
        }
      }
    }
    .padding(20)
    .frame(width: 680)
    .interactiveDismissDisabled(item.stage == .working)
  }

  var canConfirm: Bool { plan.direction == .fixIDs ? plan.idProblem != nil : !selected.isEmpty }

  var title: String {
    switch plan.direction {
    case .toSteam: return "Send to Steam"
    case .toLocal: return "Update workshop.txt from Steam"
    case .fixIDs: return "Fix ID lines on Steam"
    }
  }

  var confirmLabel: String {
    let n = "\(selected.count) Change\(selected.count == 1 ? "" : "s")"
    switch plan.direction {
    case .toSteam: return "Send \(n) to Steam"
    case .toLocal: return plan.idProblem == nil ? "Save \(n) to workshop.txt" : "Save \(n) and Fix Steam ID Lines"
    case .fixIDs: return "Fix ID Lines"
    }
  }
}

/// Lines only in the new text (green) and only in the old text (red).
struct DiffLines: View {
  var lines: [DiffLine]
  var body: some View {
    ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
      Text((line.added ? "+ " : "− ") + (line.text.isEmpty ? "(blank line)" : line.text))
        .font(.system(.caption, design: .monospaced))
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 6).padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background((line.added ? Color.green : Color.red).opacity(0.15))
    }
  }
}

/// Exactly what will change, with a tick box per field.
struct SyncReview: View {
  var plan: SyncPlan
  @Binding var selected: Set<PageField>

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      if plan.direction != .fixIDs {
        Text(plan.changes.isEmpty ? "The page itself is in sync." : "Only ticked items change. Mod files are not uploaded.").font(.callout)
      }
      ForEach(plan.changes) { change in
        VStack(alignment: .leading, spacing: 6) {
          Toggle(isOn: Binding(
            get: { selected.contains(change.field) },
            set: { on in if on { selected.insert(change.field) } else { selected.remove(change.field) } })) {
            Text("\(change.field.rawValue) (\(change.state.inlineLabel))").bold()
          }
          .toggleStyle(.checkbox)
          Text(change.summary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
          if let w = change.warning {
            Label(w, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
          }
          DiffLines(lines: change.lines)
        }
        Divider()
      }
      if let problem = plan.idProblem {
        Text("ID lines on Steam").bold()
        Text(problem + " The bottom of the Steam description will be:").fixedSize(horizontal: false, vertical: true)
        Text(plan.idLines).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
          .padding(6).frame(maxWidth: .infinity, alignment: .leading).background(Color.green.opacity(0.15))
        Text(plan.direction == .fixIDs ? "Nothing else on the page changes, and mod files are not uploaded."
             : "This is fixed on Steam along with the changes above.").font(.caption).foregroundStyle(.secondary)
      }
    }
  }
}
