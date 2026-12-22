// Checks the kernel behaviours that the engine's design depends on. IDs match section 8 of
// docs/api-feasibility.md. Run on an otherwise idle Mac, in release mode:
//   swift run -c release FeasibilityChecks
import Darwin

func uptime() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }

func integer(_ name: String) -> Int? {
    var value: Int64 = 0
    var size = MemoryLayout<Int64>.size
    guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
    return size == 4 ? Int(Int32(truncatingIfNeeded: value)) : Int(value)
}

func string(_ name: String) -> String {
    var size = 0
    guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return "?" }
    var bytes = [UInt8](repeating: 0, count: size)
    guard sysctlbyname(name, &bytes, &size, nil, 0) == 0 else { return "?" }
    return String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
}

let timebase: mach_timebase_info_data_t = {
    var info = mach_timebase_info_data_t()
    mach_timebase_info(&info)
    return info
}()

func nanoseconds(ticks: UInt64) -> UInt64 { ticks * UInt64(timebase.numer) / UInt64(timebase.denom) }

func rusage(_ pid: pid_t) -> rusage_info_v6? {
    var info = rusage_info_v6()
    let status = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
            proc_pid_rusage(pid, RUSAGE_INFO_V6, $0)
        }
    }
    return status == 0 ? info : nil
}

func taskInfo(_ pid: pid_t) -> proc_taskinfo? {
    var info = proc_taskinfo()
    let size = Int32(MemoryLayout<proc_taskinfo>.size)
    return proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, size) == size ? info : nil
}

/// Tick counts for every core, in processor order.
func coreTicks() -> [UInt32] {
    var count: natural_t = 0
    var info: processor_info_array_t?
    var infoCount: mach_msg_type_number_t = 0
    guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &count, &info, &infoCount) == KERN_SUCCESS,
          let info else { return [] }
    defer {
        vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: info)),
                      vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride))
    }
    return (0..<Int(infoCount)).map { UInt32(bitPattern: info[$0]) }
}

func vmStatistics() -> vm_statistics64? {
    var info = vm_statistics64()
    var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
    let status = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
        }
    }
    return status == KERN_SUCCESS ? info : nil
}

func allProcesses() -> [kinfo_proc] {
    var mib = [CTL_KERN, KERN_PROC, KERN_PROC_ALL]
    var size = 0
    guard sysctl(&mib, 3, nil, &size, nil, 0) == 0 else { return [] }
    var list = [kinfo_proc](repeating: kinfo_proc(), count: size / MemoryLayout<kinfo_proc>.stride + 64)
    size = list.count * MemoryLayout<kinfo_proc>.stride
    guard sysctl(&mib, 3, &list, &size, nil, 0) == 0 else { return [] }
    return Array(list.prefix(size / MemoryLayout<kinfo_proc>.stride))
}

func percentile(_ sorted: [UInt64], _ p: Double) -> UInt64 {
    sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, Int(Double(sorted.count) * p))]
}

func time(_ label: String, calls: Int, _ body: () -> Void) {
    var samples = [UInt64]()
    samples.reserveCapacity(calls)
    for _ in 0..<calls {
        let start = uptime()
        body()
        samples.append(uptime() - start)
    }
    samples.sort()
    print("  \(label): median \(percentile(samples, 0.5)) ns, p99 \(percentile(samples, 0.99)) ns, n=\(calls)")
}

/// A pthread that spins in user space until `stop` is set.
final class Spinner: @unchecked Sendable {
    let stop = UnsafeMutablePointer<Int32>.allocate(capacity: 1)
    var thread: pthread_t?

    init() {
        stop.initialize(to: 0)
        pthread_create(&thread, nil, { argument in
            let stop = argument.assumingMemoryBound(to: Int32.self)
            while OSAtomicAdd32(0, stop) == 0 {}
            return nil
        }, stop)
    }

    func finish() {
        OSAtomicAdd32(1, stop)
        if let thread { pthread_join(thread, nil) }
        stop.deallocate()
    }
}

print("host: \(string("machdep.cpu.brand_string")), \(string("hw.model")), macOS \(string("kern.osproductversion")) (\(string("kern.osversion")))")
print("timebase: \(timebase.numer)/\(timebase.denom), uid \(getuid())")

print("V1 distinct host_statistics64 answers in 50 calls over 1 s, memory changing")
do {
    var distinct = Set<[UInt64]>()
    var sysctlDistinct = Set<Int>()
    for _ in 0..<50 {
        let bytes = 8 << 20
        let block = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: 16384)
        memset(block, 1, bytes)
        if let s = vmStatistics() { distinct.insert([UInt64(s.free_count), s.faults, s.zero_fill_count]) }
        if let free = integer("vm.page_free_count") { sysctlDistinct.insert(free) }
        block.deallocate()
        usleep(20_000)
    }
    print("  host_statistics64: \(distinct.count); vm.page_free_count: \(sysctlDistinct.count)")
}

print("V2/V3 rusage V6 access by owner")
do {
    var own = (ok: 0, denied: 0), other = (ok: 0, denied: 0)
    for process in allProcesses() {
        let ok = rusage(process.kp_proc.p_pid) != nil
        if process.kp_eproc.e_ucred.cr_uid == getuid() {
            if ok { own.ok += 1 } else { own.denied += 1 }
        } else {
            if ok { other.ok += 1 } else { other.denied += 1 }
        }
    }
    print("  own: \(own.ok) ok, \(own.denied) failed; others: \(other.ok) ok, \(other.denied) failed")
}

print("V4/V11 spin 2 s on this thread")
do {
    let before = rusage(getpid())!, clockBefore = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
    let end = uptime() + 2_000_000_000
    while uptime() < end {}
    let after = rusage(getpid())!, clock = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) - clockBefore
    let ticks = after.ri_user_time + after.ri_system_time - before.ri_user_time - before.ri_system_time
    let error = (Double(nanoseconds(ticks: ticks)) / Double(clock) - 1) * 100
    print("  rusage \(nanoseconds(ticks: ticks)) ns, process clock \(clock) ns, difference \(error)%")
    print("  energy \(after.ri_energy_nj - before.ri_energy_nj) nJ, instructions \(after.ri_instructions - before.ri_instructions), cycles \(after.ri_cycles - before.ri_cycles)")
}

print("V5 call cost")
do {
    let me = getpid()
    for threads in [0, 10, 100, 500] {
        // Idle threads, so that the cost measured is the kernel walking them.
        var handles = [pthread_t?](repeating: nil, count: threads)
        for index in handles.indices { pthread_create(&handles[index], nil, { _ in pause(); return nil }, nil) }
        usleep(50_000)
        time("rusage V6, +\(threads) threads", calls: 10_000) { _ = rusage(me) }
        time("task info, +\(threads) threads", calls: 10_000) { _ = taskInfo(me) }
        for handle in handles { if let handle { pthread_cancel(handle); pthread_join(handle, nil) } }
    }
    time("host_processor_info", calls: 10_000) { _ = coreTicks() }
    time("KERN_PROC_ALL (\(allProcesses().count) processes)", calls: 1_000) { _ = allProcesses() }
}

print("V6 counter steps for a user-space spinner polled every 1 ms for 3 s")
do {
    let spinner = Spinner()
    usleep(100_000)
    var steps = [UInt64](), lags = [UInt64]()
    var last = rusage(getpid())!, lastChange = uptime()
    let end = uptime() + 3_000_000_000
    while uptime() < end {
        usleep(1_000)
        let current = rusage(getpid())!, now = uptime()
        let step = nanoseconds(ticks: current.ri_user_time - last.ri_user_time)
        if step > 500_000 { steps.append(step); lags.append(now - lastChange); lastChange = now }
        last = current
    }
    spinner.finish()
    steps.sort(); lags.sort()
    print("  user-time step: median \(percentile(steps, 0.5)) ns, p99 \(percentile(steps, 0.99)) ns, max \(steps.last ?? 0) ns, n=\(steps.count)")
    print("  time between steps: median \(percentile(lags, 0.5)) ns, p99 \(percentile(lags, 0.99)) ns")
}

print("V7 host_processor_info, 50 calls over 1 s with one core spinning")
do {
    let spinner = Spinner()
    var distinct = Set<[UInt32]>()
    let first = coreTicks(), start = uptime()
    for _ in 0..<50 { distinct.insert(coreTicks()); usleep(20_000) }
    let last = coreTicks(), elapsed = uptime() - start
    spinner.finish()
    let ticks = zip(first, last).reduce(0) { $0 + Int($1.1 &- $1.0) }
    print("  distinct answers: \(distinct.count); ticks per core per second: \(Double(ticks) / Double(first.count / 4) / (Double(elapsed) / 1e9))")
}

print("V9 NOTE_EXIT registration")
do {
    let queue = kqueue()
    for (label, pid) in [("own parent", getppid()), ("launchd", 1)] {
        var event = kevent(ident: UInt(pid), filter: Int16(EVFILT_PROC), flags: UInt16(EV_ADD), fflags: NOTE_EXIT, data: 0, udata: nil)
        let status = kevent(queue, &event, 1, nil, 0, nil)
        print("  \(label): \(status == 0 ? "registered" : "errno \(errno)")")
    }
    close(queue)
}

print("V12 performance levels")
for level in 0..<(integer("hw.nperflevels") ?? 0) {
    print("  level \(level): \(string("hw.perflevel\(level).name")), \(integer("hw.perflevel\(level).logicalcpu") ?? 0) cores")
}
