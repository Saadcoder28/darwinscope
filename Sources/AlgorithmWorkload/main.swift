// Workload S4 of docs/research/experiment-methodology.md: real algorithms in changing proportions.
//
//   AlgorithmWorkload <seed>
//
// @_silgen_name gives each algorithm a plain symbol, so that samples can be matched to the log.
import Darwin
import WorkloadSupport

/// Fixed input, the same in every run.
struct Input {
    let numbers: [Int]
    let bytes: [UInt8]
    let matrix: [Double]
    let words: [String]
    static let side = 32

    init() {
        var state: UInt64 = 1
        func next() -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int(state >> 33)
        }
        numbers = (0..<2_000).map { _ in next() }
        // Few different values, so that there is something to compress.
        bytes = (0..<4_096).map { _ in UInt8(97 + next() % 4) }
        matrix = (0..<(Input.side * Input.side)).map { _ in Double(next() % 100) }
        words = (0..<500).map { _ in "word\(next() % 50)" }
    }
}

let input = Input()
/// Results end up here, so that the compiler cannot remove the work.
nonisolated(unsafe) var sink = 0

@_silgen_name("algorithm_sort") @inline(never)
func sortNumbers(_ units: Int) {
    for _ in 0..<units { sink &+= input.numbers.sorted()[0] }
}

/// LZ77 with a small window: replaces repeats by a distance and a length.
@_silgen_name("algorithm_compress") @inline(never)
func compressBytes(_ units: Int) {
    let bytes = input.bytes
    for _ in 0..<units {
        var output: [UInt8] = []
        var position = 0
        while position < bytes.count {
            var best = (length: 0, distance: 0)
            for start in max(0, position - 32)..<position {
                var length = 0
                while length < 255, position + length < bytes.count, bytes[start + length] == bytes[position + length] {
                    length += 1
                }
                if length > best.length { best = (length, position - start) }
            }
            if best.length > 2 {
                output += [0, UInt8(best.distance), UInt8(best.length)]
                position += best.length
            } else {
                output.append(bytes[position])
                position += 1
            }
        }
        sink &+= output.count
    }
}

/// FNV-1a, 64 bits.
@_silgen_name("algorithm_hash") @inline(never)
func hashBytes(_ units: Int) {
    for _ in 0..<units {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in input.bytes { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
        sink &+= Int(truncatingIfNeeded: hash)
    }
}

@_silgen_name("algorithm_multiply") @inline(never)
func multiplyMatrices(_ units: Int) {
    let side = Input.side, matrix = input.matrix
    for _ in 0..<units {
        var product = [Double](repeating: 0, count: side * side)
        for row in 0..<side {
            for column in 0..<side {
                var sum = 0.0
                for index in 0..<side { sum += matrix[row * side + index] * matrix[index * side + column] }
                product[row * side + column] = sum
            }
        }
        sink &+= Int(product[0])
    }
}

@_silgen_name("algorithm_count") @inline(never)
func countWords(_ units: Int) {
    for _ in 0..<units {
        var counts: [String: Int] = [:]
        for word in input.words { counts[word, default: 0] += 1 }
        sink &+= counts.count
    }
}

guard CommandLine.arguments.count == 2, let seed = UInt64(CommandLine.arguments[1]) else { exit(64) }
let algorithms: [(StaticString, @convention(c) (Int) -> Void)] = [
    ("algorithm_sort", { sortNumbers($0) }), ("algorithm_compress", { compressBytes($0) }),
    ("algorithm_hash", { hashBytes($0) }), ("algorithm_multiply", { multiplyMatrices($0) }),
    ("algorithm_count", { countWords($0) }),
]
let functions = algorithms.map { name, work in
    wl_function(name: UnsafeRawPointer(name.utf8Start).assumingMemoryBound(to: CChar.self), work: work, group: 0)
}
exit(wl_run(functions, Int32(functions.count), seed, false))
