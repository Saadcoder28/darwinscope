import Darwin
import Foundation
import Testing
@testable import DarwinScopeEngine

extension LiveTargetTests {
    @Suite struct SymbolizerTests {
        @Test func namesTheWholeCallChain() throws {
            let target = try StackTarget(launching: .syntheticWorkload, arguments: ["100"], in: products)
            let symbolizer = try target.symbolizer()
            usleep(20_000)
            var matches = 0
            var outermost: StackFrame?
            for _ in 0..<50 {
                let frames = symbolizer.frames(of: try #require(try target.capture().first))
                let own = frames.filter { $0.image == "SyntheticWorkload" }.compactMap(\.function)
                // work_a also calls a function that reads the clock.
                if own.suffix(3) == ["work_a", "caller", "main"] { matches += 1 }
                outermost = frames.last
                usleep(1_000)
            }
            #expect(matches >= 45)
            // dyld starts the program, and this process has loaded it too.
            #expect(outermost?.image == "dyld")
            #expect(outermost?.function == "start")
        }

        @Test func leavesUnknownAddressesUnnamed() throws {
            let target = try StackTarget(launching: .syntheticWorkload, in: products)
            let sample = StackSample(threadID: 1, uptimeNanoseconds: 0, addresses: [8, 0], suspendedNanoseconds: 0)
            let frames = try target.symbolizer().frames(of: sample)
            #expect(frames.map(\.address) == [8, 0])
            #expect(frames.allSatisfy { $0.function == nil && $0.image == nil })
        }

        @Test func findsTheFunctionThatContainsAnAddress() throws {
            let symbols = try workloadSymbols()
            let index = try #require(symbols.functions.firstIndex { $0.name == "work_a" })
            let start = symbols.functions[index].address
            #expect(symbols.function(at: start) == "work_a")
            #expect(symbols.function(at: start + 4) == "work_a")
            #expect(symbols.function(at: start - 1) != "work_a")
            #expect(symbols.function(at: 0) == nil)
            // work_a has a section of its own, and what follows it is not work_a.
            #expect(symbols.function(at: symbols.functions[index].sectionEnd) != "work_a")
            #expect(symbols.function(at: symbols.text.upperBound - 1) == nil)
        }

        @Test func rejectsDamagedFiles() throws {
            #expect(MachOSymbols(Data()) == nil)
            #expect(MachOSymbols(Data(repeating: 0xff, count: 4096)) == nil)
            let data = try Data(contentsOf: products.appending(path: "SyntheticWorkload"))
            // Cut anywhere, it must be refused or read in part, and never crash.
            for length in stride(from: 0, to: data.count, by: 997) { _ = MachOSymbols(data.prefix(length)) }
            #expect(MachOSymbols(data.prefix(200)) == nil)
        }

        @Test func reportsATargetThatExited() throws {
            let target = try StackTarget(launching: .syntheticWorkload, in: products)
            kill(target.pid, SIGKILL)
            usleep(100_000)
            #expect(throws: StackSamplingError.targetExited) { try target.symbolizer() }
        }

        private func workloadSymbols() throws -> MachOSymbols {
            try #require(MachOSymbols(try Data(contentsOf: products.appending(path: "SyntheticWorkload"))))
        }
    }
}
