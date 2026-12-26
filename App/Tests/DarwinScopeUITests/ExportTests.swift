import DarwinScopeTelemetry
import Foundation
import Testing
import UniformTypeIdentifiers
@testable import DarwinScopeAppCore
@testable import DarwinScopeUI

/// Everything about an export except the save panel, which needs a window and a person.
@MainActor @Suite struct ExportTests {
    private func exporter(readings: Int) -> ReportExporter {
        let source = MockTelemetrySource()
        let model = MonitorModel(source: source)
        var generator = source.makeGenerator(interval: .seconds(1))
        for second in 0..<readings {
            model.receive(generator.next(date: Date(timeIntervalSince1970: 1_800_000_000 + Double(second))))
        }
        return ReportExporter(model: model, origin: .sample)
    }

    /// Writes the document the way the save panel is given it, and reads the file back.
    /// Set DARWINSCOPE_RENDER_DIR to keep the files.
    private func save(_ exporter: ReportExporter, as name: String) throws -> Data {
        let kept = ProcessInfo.processInfo.environment["DARWINSCOPE_RENDER_DIR"].map { URL(filePath: $0) }
        let folder = kept ?? FileManager.default.temporaryDirectory.appending(path: "DarwinScopeExportTests")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #expect(ReportDocument.writableContentTypes.contains(exporter.type))
        let document = try #require(exporter.document)
        let file = folder.appending(path: name).appendingPathExtension(for: exporter.type)
        try document.fileWrapper().write(to: file, options: .atomic, originalContentsURL: nil)
        return try Data(contentsOf: file)
    }

    @Test(arguments: [false, true]) func summaryIsWrittenAsMarkdown(withNames: Bool) throws {
        let exporter = exporter(readings: 60)
        exporter.includesProcesses = withNames
        exporter.export(.summary)
        #expect(exporter.isExporting && exporter.failure == nil)
        #expect(exporter.type.preferredFilenameExtension == "md")
        let text = String(decoding: try save(exporter, as: "summary-names-\(withNames)"), as: UTF8.self)
        #expect(text.hasPrefix("# "))
        #expect(text.contains("swift-frontend") == withNames)
    }

    @Test(arguments: [false, true]) func readingsAreWrittenAsJSON(withNames: Bool) throws {
        let exporter = exporter(readings: 60)
        exporter.includesProcesses = withNames
        exporter.export(.data)
        #expect(exporter.isExporting && exporter.failure == nil)
        #expect(exporter.type.preferredFilenameExtension == "json")
        let data = try save(exporter, as: "readings-names-\(withNames)")
        #expect(try JSONSerialization.jsonObject(with: data) is [String: Any])
        #expect(String(decoding: data, as: UTF8.self).contains("swift-frontend") == withNames)
    }

    @Test func saysSoWhenThereIsNothingToExport() {
        let exporter = exporter(readings: 0)
        exporter.export(.summary)
        #expect(!exporter.isExporting && exporter.document == nil)
        #expect(exporter.failure != nil)
    }

    @Test func saysSoWhenSavingFails() {
        let exporter = exporter(readings: 5)
        exporter.export(.data)
        exporter.finish(.failure(CocoaError(.fileWriteNoPermission)))
        #expect(exporter.failure != nil)
        #expect(exporter.document == nil)
    }
}
