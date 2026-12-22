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

        @Test func findsTheCallerThatAFunctionWithoutAFrameHides() throws {
            let program = try workloadSymbols()
            // As if loaded where it was linked for.
            let symbolizer = Symbolizer(program: program, name: "SyntheticWorkload", loadAddress: program.text.lowerBound, images: [])
            func address(_ name: String) throws -> UInt64 {
                try #require(program.functions.first { $0.name == name }).address + 8
            }
            func names(_ addresses: [UInt64], link: UInt64) -> [String?] {
                let sample = StackSample(
                    threadID: 1, uptimeNanoseconds: 0, addresses: addresses, linkAddress: link, suspendedNanoseconds: 0
                )
                #expect(symbolizer.frames(of: sample).map(\.function) == expected)
                return [symbolizer.innermostProgramFunction(of: sample, among: ["work_a", "caller"])]
            }
            let main = try address("main"), caller = try address("caller"), work = try address("work_a")
            // Outside the program, as in a system library.
            let library: UInt64 = 8

            // A library function called by work_a, which is missing from the frames.
            var expected: [String?] = [nil, "work_a", "caller", "main"]
            #expect(names([library, caller, main], link: work) == ["work_a"])
            // Before its first call, a function's link register repeats what is on the stack.
            expected = ["work_a", "caller", "main"]
            #expect(names([work, caller, main], link: caller) == ["work_a"])
            // After one, it points into the function itself.
            #expect(names([work, caller, main], link: work + 4) == ["work_a"])
            // Unknown.
            #expect(names([work, caller, main], link: 0) == ["work_a"])
            expected = [nil, "caller", "main"]
            #expect(names([library, caller, main], link: 0) == ["caller"])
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
