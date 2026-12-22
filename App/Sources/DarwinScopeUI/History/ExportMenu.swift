import DarwinScopeAppCore
import SwiftUI
import UniformTypeIdentifiers

/// Saves a report of this session wherever the person chooses.
struct ExportMenu: View {
    let model: MonitorModel
    let origin: DataOrigin

    private enum Kind { case summary, data }

    @State private var includesProcesses = false
    @State private var document: ReportDocument?
    @State private var type = UTType.json
    @State private var isExporting = false
    @State private var failure: String?

    var body: some View {
        Menu("Export", systemImage: "square.and.arrow.up") {
            Button("Summary as Markdown…") { export(.summary) }
            Button("All Readings as JSON…") { export(.data) }
            Divider()
            Toggle("Include Process Names", isOn: $includesProcesses)
        }
        .help("Save a report of this session. Process names are left out unless you include them.")
        .disabled(model.history.system.isEmpty)
        .fileExporter(
            isPresented: $isExporting, document: document, contentType: type,
            defaultFilename: "DarwinScope report"
        ) { result in
            if case .failure(let error) = result { failure = error.localizedDescription }
            document = nil
        }
        .alert("The report was not saved", isPresented: Binding(
            get: { failure != nil }, set: { if !$0 { failure = nil } }
        )) {} message: { Text(failure ?? "") }
    }

    private func export(_ kind: Kind) {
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
}

struct ReportDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.json, .markdownText]

    let data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        guard let contents = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        data = contents
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

extension UTType {
    static let markdownText = UTType(filenameExtension: "md", conformingTo: .plainText) ?? .plainText
}
