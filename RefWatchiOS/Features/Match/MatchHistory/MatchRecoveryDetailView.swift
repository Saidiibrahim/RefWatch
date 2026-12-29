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
      if self.source.recoverySession == self.session {
        self.recoveryDetails
      }
    }
    .navigationTitle("Saved Match")
    .fileExporter(
      isPresented: self.$isExporting,
      document: self.document,
      contentTypes: [.json],
      defaultFilename: "RefWatch-Saved-Match")
    { result in
      self.document = nil
      if case let .failure(error) = result, source.recoverySession == session {
        self.exportError = error.localizedDescription
      }
    } onCancellation: {
      self.document = nil
    }
    .alert(
        "Export Unavailable",
        isPresented: Binding(
          get: { self.exportError != nil },
          set: {
            if !$0 {
              self.exportError = nil
            }
          })) {
        Button("OK", role: .cancel) {}
      } message: {
        Text(self.exportError ?? "")
      }
      .onReceive(self.source.recoverySessionPublisher) { activeSession in
        guard activeSession != self.session else { return }
        self.isExporting = false
        self.document = nil
        self.exportError = nil
        self.dismiss()
      }
  }

  private var recoveryDetails: some View {
    List {
      Section {
        if self.summary.homeTeam.isEmpty, self.summary.awayTeam.isEmpty {
          Text("Saved match")
            .font(.headline)
        } else {
          Text("\(self.summary.homeTeam) vs \(self.summary.awayTeam)")
            .font(.headline)
          LabeledContent("Score", value: "\(self.summary.homeScore) – \(self.summary.awayScore)")
        }
        LabeledContent("Date", value: self.summary.completedAt.formatted(date: .abbreviated, time: .shortened))
        if let count = summary.eventCount {
          LabeledContent("Events", value: count.formatted())
        }
      }

      Section {
        Text(self.summary.reason.title)
          .font(.headline)
        if self.summary.eventCount != nil {
          Text("Sync for this copy is paused. The result stays on this iPhone.")
          Text(
            """
            The file includes match details and any player information recorded. \
            The Files location you choose may sync outside RefWatch.
            """)
            .font(.footnote)
            .foregroundStyle(.secondary)
          Button(action: self.prepareExport) {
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
      self.document = try MatchRecoveryDocument(data: self.source.recoveryExport(
        id: self.summary.id,
        session: self.session))
      self.isExporting = true
    } catch {
      self.exportError = error.localizedDescription
    }
  }
}

private nonisolated struct MatchRecoveryDocument: FileDocument {
  static var readableContentTypes: [UTType] {
    [.json]
  }

  let data: Data

  init(data: Data) {
    self.data = data
  }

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
