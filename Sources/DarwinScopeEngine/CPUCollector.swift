import Darwin
import DarwinScopeTelemetry

/// Cumulative time one core has spent in each state, in kernel ticks. The counters are 32 bits
/// wide and wrap, after about 497 days at 100 ticks a second.
struct CoreTicks: Equatable {
    var user: UInt32
    var system: UInt32
    var nice: UInt32
    var idle: UInt32

    /// Ticks elapsed since `earlier`, correct across a wrap.
    func since(_ earlier: CoreTicks) -> CoreTicks {
        CoreTicks(
            user: user &- earlier.user,
            system: system &- earlier.system,
            nice: nice &- earlier.nice,
            idle: idle &- earlier.idle
        )
    }
}

struct CPUCollector {
    private let clusterLevels: [Int: Int]
    private var previous: [CoreTicks]?

    init(clusters: [CoreCluster]) {
        clusterLevels = CoreMap.read(clusters: clusters)
    }

    /// Load since the previous call; nil on the first.
    mutating func collect() throws -> CPUSample? {
        let current = try Self.readTicks()
        defer { previous = current }
        guard let previous else { return nil }
        return Self.sample(from: previous, to: current, clusterLevels: clusterLevels)
    }

    static func sample(from previous: [CoreTicks], to current: [CoreTicks], clusterLevels: [Int: Int]) -> CPUSample? {
        guard previous.count == current.count else { return nil }
        let deltas = zip(current, previous).map { $0.since($1) }
        guard let total = load(deltas) else { return nil }
        let cores = deltas.enumerated().map { index, delta in
            // No ticks at all means the kernel recorded no activity on that core.
            CoreLoad(
                index: index,
                clusterLevel: clusterLevels[index],
                load: load([delta]) ?? CPULoad(user: 0, system: 0, nice: 0, idle: 1)
            )
        }
        return CPUSample(total: total, cores: cores)
    }

    private static func load(_ deltas: [CoreTicks]) -> CPULoad? {
        func sum(_ state: KeyPath<CoreTicks, UInt32>) -> Double {
            deltas.reduce(0) { $0 + Double($1[keyPath: state]) }
        }
        let user = sum(\.user), system = sum(\.system), nice = sum(\.nice), idle = sum(\.idle)
        let total = user + system + nice + idle
        guard total > 0 else { return nil }
        return CPULoad(user: user / total, system: system / total, nice: nice / total, idle: idle / total)
    }

    static func readTicks() throws -> [CoreTicks] {
        var coreCount: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        let status = host_processor_info(hostPort, PROCESSOR_CPU_LOAD_INFO, &coreCount, &info, &infoCount)
        guard status == KERN_SUCCESS, let info else {
            throw SystemCallError(call: "host_processor_info", code: .mach(status))
        }
        // The kernel allocated the array in this process, so it has to be freed here.
        defer {
            vm_deallocate(
                mach_task_self_,
                vm_address_t(UInt(bitPattern: info)),
                vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride)
            )
        }
        return (0..<Int(coreCount)).map { core in
            func ticks(_ state: Int32) -> UInt32 {
                UInt32(bitPattern: info[core * Int(CPU_STATE_MAX) + Int(state)])
            }
            return CoreTicks(
                user: ticks(CPU_STATE_USER),
                system: ticks(CPU_STATE_SYSTEM),
                nice: ticks(CPU_STATE_NICE),
                idle: ticks(CPU_STATE_IDLE)
            )
        }
    }
}
