import DarwinScopeAppCore
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// Prepares reports of this session. Shared by the toolbar and the File menu.
@MainActor @Observable public final class ReportExporter {
    enum Kind: CaseIterable { case summary, data }

    let model: MonitorModel
    let origin: DataOrigin
    var includesProcesses = false
    var isExporting = false
    var failure: String?
    private(set) var document: ReportDocument?
    private(set) var type = UTType.json

    public init(model: MonitorModel, origin: DataOrigin) {
        self.model = model
        self.origin = origin
    }

    /// Makes the report as of now, then asks where to save it.
    func export(_ kind: Kind) {
        guard !model.history.system.isEmpty else {
            failure = "There are no readings yet."
            return
        }
        let report = model.report(includingProcesses: includesProcesses, isSampleData: origin == .sample)
        do {
            switch kind {
            case .summary:
                document = ReportDocument(data: Data(report.markdown().utf8))
                type = .markdownText
            case .data:
                document = ReportDocument(data: try report.json())
                type = .json
            }
            isExporting = true
        } catch {
            failure = error.localizedDescription
        }
    }

    func finish(_ result: Result<URL, any Error>) {
        if case .failure(let error) = result { failure = error.localizedDescription }
        document = nil
    }
}

private struct ExportItems: View {
    @Bindable var exporter: ReportExporter
    /// Only in the File menu, so that the shortcut is not registered twice.
    var hasShortcut = false

    var body: some View {
        Button("Summary as Markdown…") { exporter.export(.summary) }
            .keyboardShortcut(hasShortcut ? KeyboardShortcut("e", modifiers: [.command, .shift]) : nil)
        Button("All Readings as JSON…") { exporter.export(.data) }
        Divider()
        Toggle("Include Process Names", isOn: $exporter.includesProcesses)
    }
}

struct ExportMenu: View {
    let exporter: ReportExporter

    var body: some View {
        Menu {
            ExportItems(exporter: exporter)
        } label: {
            Label {
                Text("Export")
            } icon: {
                // The toolbar shows only the symbol, whose own name is "Share".
                Image(systemName: "square.and.arrow.up").accessibilityLabel("Export")
            }
        }
            .help("Save a report of this session. Process names are left out unless you include them.")
            .disabled(exporter.model.history.system.isEmpty)
    }
}

/// File > Export. It stays enabled before the first reading, because watching the history here
/// would rebuild the menu bar at every reading.
public struct ExportCommands: Commands {
    private let exporter: ReportExporter

    public init(exporter: ReportExporter) { self.exporter = exporter }

    public var body: some Commands {
        CommandGroup(replacing: .importExport) {
            Menu("Export") { ExportItems(exporter: exporter, hasShortcut: true) }
        }
    }
}

/// The save panel and the message when saving fails. Belongs on the window, not on the menu.
struct ReportSaving: ViewModifier {
    @Bindable var exporter: ReportExporter

    func body(content: Content) -> some View {
        content
            .fileExporter(
                isPresented: $exporter.isExporting, document: exporter.document, contentType: exporter.type,
                defaultFilename: "DarwinScope report", onCompletion: exporter.finish
            )
            .alert("The report was not saved", isPresented: Binding(
                get: { exporter.failure != nil }, set: { if !$0 { exporter.failure = nil } }
            )) {} message: { Text(exporter.failure ?? "") }
    }
}

struct ReportDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.json, .markdownText]

    let data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        guard let contents = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        data = contents
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { fileWrapper() }

    func fileWrapper() -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

extension UTType {
    static let markdownText = UTType(filenameExtension: "md", conformingTo: .plainText) ?? .plainText
}
