@testable import ExperimentSupport
import Foundation
import Testing

extension LiveTargetTests {
    /// With a script in place of xctrace, so that the tests record nothing and bring up no prompt.
    @Suite struct NativeToolTests {
        /// Exports 2701 samples of 3000: $3 is the trace and $5 the file to write.
        private static let exporter = """
        if [ "$1 $2 $4" = "export --input --output" ]; then
          [ -d "$3" ] || exit 8
          echo '<row><frame name="algorithm_sort"/></row>' > "$5"
          i=0; while [ $i -lt 2700 ]; do echo '<row></row>'; i=$((i + 1)); done >> "$5"; exit
        fi

        """
        /// Checks its arguments and uses some CPU, which has to be counted.
        private static let recorder = exporter + """
        [ "$1 $2 $3 $4" = "record --template Time Profiler --attach" ] && kill -0 "$5" || exit 9
        /usr/bin/notifyutil -p darwinscope.recording > /dev/null
        i=0; while [ $i -lt 100000 ]; do i=$((i + 1)); done
        sleep 3; mkdir "${11}"; exit 3
        """

        /// Runs 1 s of warm-up, 1 s measured and 1 s more.
        private func perform(_ script: String) throws -> (record: RunRecord, savedTrace: Bool, log: WorkloadLog) {
            let directory = FileManager.default.temporaryDirectory.appending(path: "NativeToolTests-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let run = PlannedRun(id: "test", block: 1, seed: 9201, condition: Condition(.s4, .timeProfiler)), files = RunFiles(directory, "test")
            try Experiment.perform(
                run, nil, warmUp: 1, seconds: 1, tail: 1, quietReadings: [], programs: products, files: files,
                xctrace: ["/bin/sh", "-c", script, "xctrace"]
            )
            let record = try files.readRecord()
            #expect(record.run == run)
            return (record, FileManager.default.fileExists(atPath: files.trace.path(percentEncoded: false)),
                    WorkloadLog(try String(contentsOf: files.log, encoding: .utf8)))
        }

        @Test func aRunIsRecordedToItsEnd() throws {
            let (record, savedTrace, log) = try perform(Self.recorder)
            let tool = try #require(record.tool), started = try #require(tool.recordingStartedAt)
            let end = record.measuredFrom + 1_000_000_000
            #expect(started <= record.measuredFrom)
            #expect(tool.coversMeasuredPart)
            #expect(tool.exitedAt > end)
            #expect(tool.samples == 2701 && tool.expectedSamples == 3000 && savedTrace)
            // An error at the end does not make the recording unusable.
            #expect(tool.exitStatus == 3 && !record.isUnusable)
            #expect(tool.cpuNanoseconds > 10_000_000)
            #expect(try #require(tool.cpu.last).cpuNanoseconds <= tool.cpuNanoseconds + 1_000_000)
            #expect(record.profilerShare == nil && record.replayMatches == nil)
            // The log reaches past the end of the measured part.
            #expect(try #require(log.phases.last?.totals.last ?? log.phases.dropLast().last?.totals.last).uptimeNanoseconds > end)
        }

        @Test func aLateRecordingHasToBeRepeated() throws {
            let record = try perform(Self.exporter + "sleep 1.5; /usr/bin/notifyutil -p darwinscope.recording > /dev/null; sleep 2; mkdir \"${11}\"").record
            #expect(record.tool?.coversMeasuredPart == false)
            #expect(record.isUnusable)
        }

        @Test func aRecordingThatStopsEarlyHasToBeRepeated() throws {
            let record = try perform(Self.exporter + "/usr/bin/notifyutil -p darwinscope.recording > /dev/null; sleep 0.5; mkdir \"${11}\"").record
            #expect(record.tool?.recordingStartedAt != nil)
            #expect(record.isUnusable)
        }

        @Test func aRefusedRecordingIsAnError() {
            #expect(throws: NativeToolError.endedBeforeRecording(status: 7)) { try perform("exit 7") }
        }

        @Test func aRecordingWithGapsHasToBeRepeated() throws {
            let record = try perform(Self.recorder.replacingOccurrences(of: "2700", with: "2000")).record
            #expect(record.tool?.coversMeasuredPart == true && record.tool?.samples == 2001)
            #expect(record.isUnusable)
        }

        /// CPU Profiler did this: it said that recording had started, but saved an empty trace.
        @Test func anEmptyRecordingIsAnError() {
            let start = "/usr/bin/notifyutil -p darwinscope.recording > /dev/null; mkdir \"${11}\"; "
            #expect(throws: NativeToolError.noSamples) {
                try perform("[ $1 = export ] && { echo '<schema/>' > \"$5\"; exit; }; " + start)
            }
            #expect(throws: NativeToolError.exportFailed(status: 4)) { try perform("[ $1 = export ] && exit 4; " + start) }
        }
    }
}
