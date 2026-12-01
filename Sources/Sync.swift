// Page sync, field by field: what differs, who changed it, and exactly what a
// sync would change. No Steam calls here; Store.swift runs the plans.

import Foundation

enum PageField: String, CaseIterable, Identifiable {
  case title = "Title", visibility = "Visibility", tags = "Tags", description = "Description"
  var id: String { rawValue }
}

extension PageText {
  func same(_ f: PageField, as other: PageText) -> Bool {
    let a = normalized(), b = other.normalized()
    switch f {
    case .title: return a.title == b.title
    case .visibility: return a.visibility == b.visibility
    case .tags: return a.tags == b.tags
    case .description: return a.description == b.description
    }
  }

  /// Exact comparison, for spotting unsaved edits.
  func identical(_ f: PageField, to other: PageText) -> Bool {
    switch f {
    case .title: return title == other.title
    case .visibility: return visibility == other.visibility
    case .tags: return tags == other.tags
    case .description: return description == other.description
    }
  }

  mutating func copy(_ f: PageField, from other: PageText) {
    switch f {
    case .title: title = other.title
    case .visibility: visibility = other.visibility
    case .tags: tags = other.tags
    case .description: description = other.description
    }
  }

  /// One line saying what changes in `f` when this page becomes `new`.
  func changeSummary(_ f: PageField, to new: PageText) -> String {
    switch f {
    case .title: return "“\(title)” → “\(new.title)”"
    case .visibility: return "\(visibility.label) → \(new.visibility.label)"
    case .tags:
      func key(_ t: String) -> String { t.trimmingCharacters(in: .whitespaces).lowercased() }
      let old = Set(tags.map(key)), now = Set(new.tags.map(key))
      let added = new.tags.filter { !old.contains(key($0)) }, removed = tags.filter { !now.contains(key($0)) }
      var parts: [String] = []
      if !added.isEmpty { parts.append("adds " + added.joined(separator: ", ")) }
      if !removed.isEmpty { parts.append("removes " + removed.joined(separator: ", ")) }
      return parts.joined(separator: "; ")
    case .description:
      let d = lineDiff(normalized().description, new.normalized().description)
      let added = d.filter(\.added).count, removed = d.count - added
      return "\(added) line\(added == 1 ? "" : "s") added, \(removed) removed"
    }
  }
}

struct DiffLine: Equatable {
  var added: Bool
  var text: String
}

/// Only the lines that change, in order.
func lineDiff(_ old: String, _ new: String) -> [DiffLine] {
  func lines(_ s: String) -> [String] { s.isEmpty ? [] : s.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") }
  let a = lines(old), b = lines(new)
  var removed = Set<Int>(), inserted = Set<Int>()
  for change in b.difference(from: a) {
    switch change {
    case .remove(let i, _, _): removed.insert(i)
    case .insert(let i, _, _): inserted.insert(i)
    }
  }
  var out: [DiffLine] = [], i = 0, j = 0
  while i < a.count || j < b.count {
    if removed.contains(i) { out.append(DiffLine(added: false, text: a[i])); i += 1 }
    else if inserted.contains(j) { out.append(DiffLine(added: true, text: b[j])); j += 1 }
    else { i += 1; j += 1 }
  }
  return out
}

enum FieldState {
  case same, here, steam, both
  case unknown  // differs, but there is no earlier sync to compare with

  /// Colours the button that sends to Steam.
  var wantsPush: Bool { [.here, .both, .unknown].contains(self) }
  /// Colours the button that updates workshop.txt.
  var wantsPull: Bool { [.steam, .both, .unknown].contains(self) }

  var label: String {
    switch self {
    case .same: return "In sync"
    case .here: return "Changed here"
    case .steam: return "Changed on Steam"
    case .both: return "Changed here and on Steam"
    case .unknown: return "Different on Steam"
    }
  }
  /// For use mid-sentence ("Steam" keeps its capital).
  var inlineLabel: String { label.prefix(1).lowercased() + label.dropFirst() }
}

func fieldStates(local: PageText, steam: PageText, base: PageText?) -> [PageField: FieldState] {
  var out: [PageField: FieldState] = [:]
  for f in PageField.allCases {
    if local.same(f, as: steam) { out[f] = .same; continue }
    guard let base else { out[f] = .unknown; continue }
    let here = !local.same(f, as: base), there = !steam.same(f, as: base)
    out[f] = here && there ? .both : there ? .steam : .here
  }
  return out
}

enum SyncDirection {
  case toSteam, toLocal, fixIDs
}

/// What one sync would change, with the state it was made from. If any of that
/// state has changed by the time it is confirmed, nothing is sent or saved.
struct SyncPlan: Identifiable {
  struct Change: Identifiable {
    var field: PageField
    var state: FieldState
    var summary: String
    var lines: [DiffLine]  // description only
    var warning: String?
    var id: PageField { field }
  }

  let id = UUID()
  var direction: SyncDirection
  var changes: [Change]
  var preselected: Set<PageField>
  /// Set when the ID lines on Steam are wrong. Every sync fixes them.
  var idProblem: String?
  var idLines: String
  // The state the plan was made from.
  var saved: PageText
  var draft: PageText
  var steamRaw: PageText

  /// `only`: the field whose own button was clicked; nil for the main buttons.
  static func make(
    _ direction: SyncDirection, only: PageField?, saved: PageText, draft: PageText, steam: PageText, steamRaw: PageText,
    base: PageText?, idProblem: String?, idLines: String
  ) -> SyncPlan {
    let states = fieldStates(local: draft, steam: steam, base: base)
    var changes: [Change] = []
    var selected: Set<PageField> = []
    if direction != .fixIDs {
      for f in PageField.allCases {
        guard let state = states[f], state != .same else { continue }
        let toSteam = direction == .toSteam
        let old = toSteam ? steam : draft, new = toSteam ? draft : steam
        let unsaved = !draft.identical(f, to: saved)
        var warning: String?
        if toSteam {
          if state == .steam || state == .both { warning = "This replaces the edit made on Steam." }
          else if unsaved { warning = "Your unsaved edit is saved to workshop.txt first." }
        } else if unsaved {
          warning = "This replaces your unsaved edit."
        } else if state == .here || state == .both {
          warning = "This replaces the change in workshop.txt. The old file is backed up."
        }
        changes.append(Change(
          field: f, state: state, summary: old.changeSummary(f, to: new),
          lines: f == .description ? lineDiff(old.normalized().description, new.normalized().description) : [],
          warning: warning))
        // Conflicts are never ticked unless that field's own button was used.
        if let only { if f == only { selected.insert(f) } }
        else if state == (toSteam ? .here : .steam) { selected.insert(f) }
      }
    }
    return SyncPlan(
      direction: direction, changes: changes, preselected: selected, idProblem: idProblem, idLines: idLines,
      saved: saved, draft: draft, steamRaw: steamRaw)
  }
}

enum SyncStage: Equatable {
  case review
  case working
  case done(String)
  case failed(String)
}
