import CDarwinShim
import Darwin
import Foundation
import MachO

/// The test programs for stack sampling that are built in this repository.
public enum TestProgram: String, Sendable, CaseIterable {
    case syntheticWorkload = "SyntheticWorkload"
    case phaseWorkload = "PhaseWorkload"
    case algorithmWorkload = "AlgorithmWorkload"
}

public enum StackSamplingError: Error, Sendable, Hashable {
    /// The program could not be started, with an `errno` value.
    case launchFailed(errno: Int32)
    /// The program started but did not hand over its own task port, so it cannot be sampled.
    case notCooperating
    case targetExited
    /// The program's file or list of loaded libraries could not be read.
    case symbolsUnavailable
    case systemError(mach: Int32)
}

/// The call stack of one thread at one moment.
public struct StackSample: Sendable, Hashable {
    /// Unique for as long as the system runs.
    public var threadID: UInt64
    public var uptimeNanoseconds: UInt64
    /// The instruction being executed, then return addresses, innermost first.
    public var addresses: [UInt64]
    /// The link register. A function without a frame of its own, as many small library routines
    /// are, hides its caller from `addresses`, and this is then the return address into it. In
    /// other functions it can be out of date. 0 if unknown.
    public var linkAddress: UInt64 = 0
    /// How long the thread was stopped to take the sample.
    public var suspendedNanoseconds: UInt64
}

/// A program launched by the profiler, whose call stacks can be read.
///
/// There is no way to make one for a process that is already running. The program has to be built to
/// hand over its own task port, with `ds_hand_over_task` from CDarwinShim, and the port must belong to the process launched here.
/// Not Sendable: one owner takes the samples. The program is killed when the target is released.
public final class StackTarget {
    public static let maximumFrames = 128

    public let pid: Int32
    /// What the program prints.
    public let output: FileHandle
    private let executable: URL
    private let task: mach_port_t
    private let frames = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: StackTarget.maximumFrames)

    /// - Parameter directory: where the test programs were built.
    public convenience init(
        launching program: TestProgram, arguments: [String] = [], in directory: URL, timeout: Duration = .seconds(5)
    ) throws(StackSamplingError) {
        try self.init(launching: directory.appending(path: program.rawValue), arguments: arguments, timeout: timeout)
    }

    /// Starts the program with an empty environment, and ends it if it hands nothing over in time.
    public init(launching executable: URL, arguments: [String] = [], timeout: Duration = .seconds(5)) throws(StackSamplingError) {
        self.executable = executable
        let path = executable.path(percentEncoded: false)
        var descriptors: [Int32] = [-1, -1]
        guard pipe(&descriptors) == 0 else { throw .launchFailed(errno: errno) }
        // Closed on release, and not passed on to other programs that this process starts.
        for descriptor in descriptors { _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC) }
        output = FileHandle(fileDescriptor: descriptors[0], closeOnDealloc: true)

        var argv = ([path] + arguments).map { strdup($0) } + [nil]
        defer { for argument in argv { free(argument) } }
        var pid: pid_t = 0
        var task = mach_port_t(MACH_PORT_NULL)
        let milliseconds = UInt32(clamping: Int64(timeout / .milliseconds(1)))
        let error = ds_launch(path, &argv, descriptors[1], milliseconds, &pid, &task)
        close(descriptors[1])
        self.pid = pid
        self.task = task
        switch error {
        case 0: break
        case ETIMEDOUT, EPERM: throw .notCooperating
        default: throw .launchFailed(errno: error)
        }
    }

    deinit {
        frames.deallocate()
        // Zero after a failed launch, when there is nothing left to stop.
        guard task != MACH_PORT_NULL else { return }
        mach_port_deallocate(mach_task_self_, task)
        kill(pid, SIGKILL)
        while waitpid(pid, nil, 0) < 0, errno == EINTR {}
    }

    /// Samples every thread, one after the other. Threads that end meanwhile are left out.
    public func capture() throws(StackSamplingError) -> [StackSample] {
        var threads: thread_act_array_t?
        var count: mach_msg_type_number_t = 0
        let status = task_threads(task, &threads, &count)
        guard status == KERN_SUCCESS, let threads else { throw error(status) }
        defer {
            for index in 0..<Int(count) { mach_port_deallocate(mach_task_self_, threads[index]) }
            vm_deallocate(
                mach_task_self_, vm_address_t(UInt(bitPattern: threads)),
                vm_size_t(Int(count) * MemoryLayout<thread_act_t>.stride)
            )
        }
        var samples: [StackSample] = []
        samples.reserveCapacity(Int(count))
        for index in 0..<Int(count) {
            guard let id = Self.identifier(of: threads[index]) else { continue }
            var length: UInt32 = 0
            var link: UInt64 = 0, suspended: UInt64 = 0
            let uptime = Clock.uptimeNanoseconds()
            guard ds_capture_stack(
                task, threads[index], frames.baseAddress, UInt32(frames.count), &length, &link, &suspended
            ) == KERN_SUCCESS else { continue }
            samples.append(StackSample(
                threadID: id, uptimeNanoseconds: uptime, addresses: Array(frames.prefix(Int(length))),
                linkAddress: link, suspendedNanoseconds: suspended
            ))
        }
        return samples
    }

    /// Prepares to name the functions in this target's stacks.
    public func symbolizer() throws(StackSamplingError) -> Symbolizer {
        guard let data = try? Data(contentsOf: executable, options: .mappedIfSafe),
              let symbols = MachOSymbols(data) else { throw .symbolsUnavailable }
        var info = task_dyld_info()
        var count = mach_msg_type_number_t(MemoryLayout<task_dyld_info>.size / MemoryLayout<natural_t>.size)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(task, task_flavor_t(TASK_DYLD_INFO), $0, &count)
            }
        }
        guard status == KERN_SUCCESS else { throw error(status) }
        guard let all = read(dyld_all_image_infos.self, at: info.all_image_info_addr), let list = all.infoArray
        else { throw .symbolsUnavailable }
        // The list leaves out dyld, which calls main and so is in every main thread's stack.
        var images: Set<UInt64> = []
        if let dyld = all.dyldImageLoadAddress { images.insert(UInt64(UInt(bitPattern: dyld))) }
        var program: UInt64?
        for index in 0..<UInt64(all.infoArrayCount) {
            let entry = UInt64(UInt(bitPattern: list)) + index * UInt64(MemoryLayout<dyld_image_info>.stride)
            guard let image = read(dyld_image_info.self, at: entry), let header = image.imageLoadAddress else { continue }
            let address = UInt64(UInt(bitPattern: header))
            images.insert(address)
            if program == nil, read(mach_header_64.self, at: address)?.filetype == UInt32(MH_EXECUTE) { program = address }
        }
        guard let program else { throw .symbolsUnavailable }
        return Symbolizer(program: symbols, name: executable.lastPathComponent, loadAddress: program, images: images)
    }

    private func read<T: BitwiseCopyable>(_ type: T.Type, at address: UInt64) -> T? {
        withUnsafeTemporaryAllocation(of: T.self, capacity: 1) { buffer in
            var size: mach_vm_size_t = 0
            let status = mach_vm_read_overwrite(
                task, address, mach_vm_size_t(MemoryLayout<T>.size),
                mach_vm_address_t(UInt(bitPattern: buffer.baseAddress)), &size
            )
            return status == KERN_SUCCESS && size == MemoryLayout<T>.size ? buffer[0] : nil
        }
    }

    /// CPU time since the target started. The kernel updates it late, by up to about 11 ms.
    public func cpuNanoseconds() throws(StackSamplingError) -> UInt64 { try counters().cpuNanoseconds }

    /// Totals since the target started, over all its threads.
    func counters() throws(StackSamplingError) -> (instructions: UInt64, cycles: UInt64, cpuNanoseconds: UInt64) {
        switch ProcessTable.usage(pid: pid) {
        case .success(let usage): return (usage.info.ri_instructions, usage.info.ri_cycles, usage.counters.cpuTimeNanoseconds)
        case .failure: throw error(KERN_FAILURE)
        }
    }

    private static func identifier(of thread: thread_act_t) -> UInt64? {
        var info = thread_identifier_info()
        var count = mach_msg_type_number_t(MemoryLayout<thread_identifier_info>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                thread_info(thread, thread_flavor_t(THREAD_IDENTIFIER_INFO), $0, &count)
            }
        }
        return status == KERN_SUCCESS ? info.thread_id : nil
    }

    /// The kernel answers with various codes once a task is gone, so ask about the process itself.
    /// Its task goes first, so on a busy Mac the exit can take a moment to show.
    private func error(_ status: kern_return_t) -> StackSamplingError {
        let deadline = Clock.uptimeNanoseconds() + 1_000_000_000
        repeat {
            var info = siginfo_t()
            // WNOWAIT leaves the process to be collected on release.
            if waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT) == 0, info.si_pid == pid { return .targetExited }
            usleep(1_000)
        } while Clock.uptimeNanoseconds() < deadline
        return .systemError(mach: status)
    }
}
