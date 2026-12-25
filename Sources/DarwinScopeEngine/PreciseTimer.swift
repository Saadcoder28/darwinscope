import Darwin

/// Waits that end on time. To save power, macOS delays ordinary waits so that several timers can
/// share one wake-up: by up to 10 ms when the display is off. Stack samples would then come late
/// and fewer than asked for.
///
/// This uses the documented way to ask for an exact timer, and leaves the thread's priority alone.
public final class PreciseTimer {
    private let queue = kqueue()

    public init() {}
    deinit { if queue >= 0 { close(queue) } }

    /// Blocks the thread until the given uptime. Returns at once if that has passed.
    public func wait(until uptimeNanoseconds: UInt64) {
        let now = Clock.uptimeNanoseconds()
        guard uptimeNanoseconds > now else { return }
        let ticks = mach_absolute_time() + MachTimebase.system.ticks(nanoseconds: uptimeNanoseconds - now)
        var timer = kevent64_s()
        timer.ident = 1
        timer.filter = Int16(EVFILT_TIMER)
        timer.flags = UInt16(EV_ADD | EV_ONESHOT)
        timer.fflags = UInt32(NOTE_ABSOLUTE) | UInt32(NOTE_MACHTIME) | UInt32(NOTE_CRITICAL)
        timer.data = Int64(ticks)
        var event = kevent64_s()
        while true {
            let count = kevent64(queue, &timer, 1, &event, 1, 0, nil)
            if count == 1, event.flags & UInt16(EV_ERROR) == 0 { return }
            // A signal ends the wait early. Anything else means that there is no such timer.
            if count < 0, errno == EINTR { continue }
            return Clock.wait(until: uptimeNanoseconds)
        }
    }
}
