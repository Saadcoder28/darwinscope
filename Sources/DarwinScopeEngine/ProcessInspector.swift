import Darwin
import DarwinScopeTelemetry

/// Reads one process's threads. The kernel searches the thread list for every thread, so the
/// cost grows with the square of the thread count: use it for a selected process only.
enum ProcessInspector {
    static func inspect(_ process: ProcessIdentity) throws(ProcessInspectionError) -> ProcessDetail {
        try requireRunning(process)
        var task = proc_taskinfo()
        try read(process.pid, PROC_PIDTASKINFO, 0, &task)

        var handles = [UInt64](repeating: 0, count: Int(task.pti_threadnum) + 32)
        let size = proc_pidinfo(
            process.pid, PROC_PIDLISTTHREADS, 0, &handles, Int32(handles.count * MemoryLayout<UInt64>.stride)
        )
        guard size > 0 else { throw error(errno) }

        var threads: [ThreadSample] = []
        for handle in handles.prefix(Int(size) / MemoryLayout<UInt64>.stride) {
            var info = proc_threadinfo()
            do {
                try read(process.pid, PROC_PIDTHREADINFO, handle, &info)
            } catch .notRunning {
                continue // This thread ended after it was listed.
            }
            threads.append(ThreadSample(handle: handle, info: info))
        }
        // The PID may have been reused while its threads were being read.
        try requireRunning(process)
        return ProcessDetail(identity: process, virtualBytes: task.pti_virtual_size, threads: threads)
    }

    private static func requireRunning(_ process: ProcessIdentity) throws(ProcessInspectionError) {
        let entry: ProcessTable.Entry?
        do {
            entry = try ProcessTable.entry(pid: process.pid)
        } catch let failure as SystemCallError {
            if case .errno(let code) = failure.code { throw error(code) }
            throw .systemError(errno: 0)
        } catch {
            throw .systemError(errno: 0)
        }
        guard entry?.identity == process else { throw .notRunning }
    }

    private static func read<Info: BitwiseCopyable>(
        _ pid: Int32, _ flavor: Int32, _ argument: UInt64, _ info: inout Info
    ) throws(ProcessInspectionError) {
        let size = Int32(MemoryLayout<Info>.size)
        guard proc_pidinfo(pid, flavor, argument, &info, size) == size else { throw error(errno) }
    }

    private static func error(_ code: Int32) -> ProcessInspectionError {
        switch code {
        case ESRCH: .notRunning
        case EPERM: .permissionDenied
        default: .systemError(errno: code)
        }
    }
}

extension ThreadSample {
    init(handle: UInt64, info: proc_threadinfo) {
        let name = withUnsafeBytes(of: info.pth_name) { bytes in
            String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
        let state: State = switch info.pth_run_state {
        case TH_STATE_RUNNING: .running
        case TH_STATE_STOPPED: .stopped
        case TH_STATE_WAITING: .waiting
        case TH_STATE_UNINTERRUPTIBLE: .uninterruptible
        case TH_STATE_HALTED: .halted
        default: .unknown
        }
        self.init(
            id: handle,
            name: name.isEmpty ? nil : name,
            state: state,
            // Unlike the per-process figures, these are already nanoseconds.
            userTimeNanoseconds: info.pth_user_time,
            systemTimeNanoseconds: info.pth_system_time,
            priority: Int(info.pth_curpri)
        )
    }
}
