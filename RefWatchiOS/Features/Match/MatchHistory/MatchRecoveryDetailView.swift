import Combine
import Foundation
import SwiftUI
import UniformTypeIdentifiers

struct MatchRecoveryDetailView: View {
  let summary: MatchRecoverySummary
  let source: MatchRecoveryReading
  let session: MatchRecoverySession

  @Environment(\.dismiss) private var dismiss
  @State private var document: MatchRecoveryDocument?
  @State private var isExporting = false
  @State private var exportError: String?

  var body: some View {
    Group {
      if source.recoverySession == session { recoveryDetails }
    }
    .navigationTitle("Saved Match")
    .fileExporter(
      isPresented: $isExporting,
      document: document,
      contentTypes: [.json],
      defaultFilename: "RefWatch-Saved-Match"
    ) { result in
      document = nil
      if case let .failure(error) = result, source.recoverySession == session {
        exportError = error.localizedDescription
      }
    } onCancellation: {
      document = nil
    }
    .alert("Export Unavailable", isPresented: Binding(
      get: { exportError != nil },
      set: { if !$0 { exportError = nil } })
    ) {
      Button("OK", role: .cancel) {}
    } message: {
      Text(exportError ?? "")
    }
    .onReceive(source.recoverySessionPublisher) { activeSession in
      guard activeSession != session else { return }
      isExporting = false
      document = nil
      exportError = nil
      dismiss()
    }
  }

  private var recoveryDetails: some View {
    List {
      Section {
        if summary.homeTeam.isEmpty && summary.awayTeam.isEmpty {
          Text("Saved match")
            .font(.headline)
        } else {
          Text("\(summary.homeTeam) vs \(summary.awayTeam)")
            .font(.headline)
          LabeledContent("Score", value: "\(summary.homeScore) – \(summary.awayScore)")
        }
        LabeledContent("Date", value: summary.completedAt.formatted(date: .abbreviated, time: .shortened))
        if let count = summary.eventCount {
          LabeledContent("Events", value: count.formatted())
        }
      }

      Section {
        Text(summary.reason.title)
          .font(.headline)
        if summary.eventCount != nil {
          Text("Sync for this copy is paused. The result stays on this iPhone.")
          Text("The file includes match details and any player information recorded. The Files location you choose may sync outside RefWatch.")
            .font(.footnote)
            .foregroundStyle(.secondary)
          Button(action: prepareExport) {
            Label("Export Saved Copy", systemImage: "square.and.arrow.up")
          }
        } else {
          Text("RefWatch couldn’t open this copy. It remains stored on this iPhone.")
        }
      }
    }
  }

  private func prepareExport() {
    do {
      document = try MatchRecoveryDocument(data: source.recoveryExport(id: summary.id, session: session))
      isExporting = true
    } catch {
      exportError = error.localizedDescription
    }
  }
}

private nonisolated struct MatchRecoveryDocument: FileDocument {
  static var readableContentTypes: [UTType] { [.json] }
  let data: Data

  init(data: Data) { self.data = data }

  init(configuration: ReadConfiguration) throws {
    guard let data = configuration.file.regularFileContents else {
      throw CocoaError(.fileReadCorruptFile)
    }
    self.data = data
  }

  func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
    FileWrapper(regularFileWithContents: self.data)
  }
}
