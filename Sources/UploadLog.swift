// A local log of every upload. Steam's API can't read past change notes,
// so this is the only record the app has of what was sent and when.

import SwiftUI

struct UploadRecord: Codable, Identifiable, Hashable {
  var id = UUID()
  var date: Date
  var note: String
  /// "Changed: path" style lines from the file comparison, or a count on a first upload.
  var files: [String]
  /// Page fields that changed on Steam with this upload.
  var page: [String]
}

final class UploadLog {
  private let file: URL
  private(set) var all: [String: [UploadRecord]]

  init(directory: URL) {
    file = directory.appendingPathComponent("uploads.json")
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    all = (try? Data(contentsOf: file)).flatMap { try? decoder.decode([String: [UploadRecord]].self, from: $0) } ?? [:]
  }

  /// Newest first.
  func records(_ workshopID: String) -> [UploadRecord] { (all[workshopID] ?? []).sorted { $0.date > $1.date } }

  func add(_ record: UploadRecord, for workshopID: String) {
    all[workshopID, default: []].append(record)
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    if let d = try? encoder.encode(all) { try? d.write(to: file, options: .atomic) }
  }
}

struct UploadHistoryBox: View {
  @ObservedObject var item: ItemState
  var records: [UploadRecord]
  @State private var showAll = false

  var body: some View {
    GroupBox {
      VStack(alignment: .leading, spacing: 10) {
        if records.isEmpty {
          Text("No uploads from this app yet. Each upload is added here with its change note and the files that changed.")
            .foregroundStyle(.secondary)
        }
        ForEach(showAll ? records : Array(records.prefix(5))) { r in
          VStack(alignment: .leading, spacing: 3) {
            HStack {
              Text(r.date.formatted(date: .abbreviated, time: .shortened)).font(.callout.bold())
              Spacer()
              if !r.note.isEmpty {
                Button("Reuse Note") { item.changeNote = r.note }.controlSize(.small)
                  .help("Copy this change note into Change Notes for the next upload")
              }
            }
            Text(r.note.isEmpty ? "No change note" : r.note).font(.callout).foregroundStyle(r.note.isEmpty ? .secondary : .primary)
              .textSelection(.enabled)
            if !r.page.isEmpty { Text("Page: " + r.page.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary) }
            if !r.files.isEmpty {
              DisclosureGroup("\(r.files.count) file\(r.files.count == 1 ? "" : "s")") {
                ForEach(r.files, id: \.self) { Text($0).font(.system(.caption, design: .monospaced)).frame(maxWidth: .infinity, alignment: .leading) }
              }
              .font(.caption)
            }
          }
          Divider()
        }
        if records.count > 5 {
          Button(showAll ? "Show Fewer" : "Show All \(records.count)") { showAll.toggle() }.controlSize(.small)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(6)
    } label: {
      Label("Upload History", systemImage: "clock.arrow.circlepath")
    }
  }
}
