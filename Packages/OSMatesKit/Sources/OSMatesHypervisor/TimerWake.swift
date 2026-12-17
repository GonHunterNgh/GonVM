import Darwin
import Foundation
import Hypervisor
import Synchronization
import os

// Hypervisor.framework waits for a vCPU's timer at WFI in the kernel, where a thread that is not real-time wakes up to
// half the wait late. This real-time thread kicks a vCPU out when its timer is due, and the framework finds the timer
// pending as the vCPU enters again (ADR-0253).
final class TimerWake: @unchecked Sendable {
    // A vCPU's EL1 timers, virtual and physical, as it enters the guest.
    struct Timers: Equatable {
        // The earliest one due to fire, in host ticks (mach_absolute_time).
        var deadline: UInt64?
        // One fired that the guest has yet to take and set again.
        var fired = false

        // A timer's CNTx_CTL_EL0 and CNTx_CVAL_EL0, its count the host's less `offset`, which may wrap. One more than
        // `horizon` away is read again before it is due.
        mutating func add(control: UInt64, compare: UInt64, offset: UInt64, now: UInt64, horizon: UInt64) {
            guard LateTimerWatch.deadline(control: control, compare: compare) != nil else { return }
            // The timer's condition compares unsigned, in the guest's count.
            let count = now &- offset
            if control & LateTimerWatch.status != 0 || compare <= count {
                fired = true
            } else if compare - count <= horizon {
                let due = now &+ (compare - count)
                deadline = min(deadline ?? due, due)
            }
        }
    }

    struct Timing: Equatable {
        // A deadline nearer than this is left to the framework, whose leeway on so short a wait is microseconds.
        var lead: UInt64
        // The shortest time between two kicks of one vCPU, and the first read of a timer after it fired, which doubles
        // while the timer stays fired.
        var followUp: UInt64
        // The guest sets its timers without leaving the guest: a vCPU is read again this long after it entered, and
        // twice as long each time its timers read the same, up to `longestRecheck`.
        var recheck: UInt64
        var longestRecheck: UInt64
        // Kicks due this close together go out at once, and the thread wakes no more often than this.
        var window: UInt64

        static let standard = Timing(
            lead: ticks(microseconds: 200), followUp: ticks(microseconds: 250), recheck: ticks(microseconds: 4000),
            longestRecheck: ticks(microseconds: 32000), window: ticks(microseconds: 100))

        // Relaxed profile while the worker is hidden/occluded and agent-idle: slashes ~228/s idle wakeups to ~4–30/s.
        static let idle = Timing(
            lead: ticks(microseconds: 200), followUp: ticks(microseconds: 1000), recheck: ticks(microseconds: 32_000),
            longestRecheck: ticks(microseconds: 250_000), window: ticks(microseconds: 2000))
    }

    // Past this a deadline is left to the next read.
    static let horizon = ticks(microseconds: 1_000_000)

    struct Slot: Equatable {
        var handle: hv_vcpu_t = 0
        var inGuest = false
        var deadline: UInt64?
        var check: UInt64?
        var followUp: UInt64 = 0
        var recheck: UInt64 = 0
        // The deadline the last entry read.
        var seen: UInt64?
        // When the last entry asked to be read again.
        var readAt: UInt64 = 0
        var lastKick: UInt64?

        var target: UInt64? {
            switch (deadline, check) {
            case (let deadline?, let check?): min(deadline, check)
            case (let deadline?, nil): deadline
            case (nil, let check): check
            }
        }

        // The target, but no sooner than `spacing` after the last kick.
        func next(spacing: UInt64) -> UInt64? {
            guard let target else { return nil }
            guard let lastKick else { return target }
            return max(target, lastKick &+ spacing)
        }
    }

    // Each vCPU's slot has a lock of its own, so vCPUs entering and leaving the guest never wait for each other.
    private final class SlotLock: Sendable {
        let slot = Mutex(Slot())
        // The slot's next time, readable without its lock; `max` out of the guest.
        let next = Atomic<UInt64>(.max)
    }

    private struct Control {
        var passes = 0
        var isStarted = false
        var isStopped = false
    }

    typealias Kick = @Sendable (hv_vcpu_t) -> Void

    private let slots: [SlotLock]
    // Held through a pass, so none is under way once `stop` returns.
    private let control = Mutex(Control())
    // When the thread wakes next. A vCPU publishes its next time, then lowers this and signals if it needs the thread
    // sooner; the thread publishes this, then reads the vCPUs' times again: one of the two sees the other's.
    private let waitingUntil = Atomic<UInt64>(.max)
    private let semaphore = DispatchSemaphore(value: 0)
    private let standardTiming: Timing
    private let idleTiming: Timing
    private let isIdle = Atomic(false)
    private let kick: Kick

    init(
        cpus: Int, timing: Timing = .standard, idleTiming: Timing = .idle, kick: @escaping Kick = TimerWake.exit
    ) {
        slots = (0..<cpus).map { _ in SlotLock() }
        standardTiming = timing
        self.idleTiming = idleTiming
        self.kick = kick
    }

    var isIdleMode: Bool {
        isIdle.load(ordering: .acquiring)
    }

    var activeTiming: Timing {
        isIdle.load(ordering: .acquiring) ? idleTiming : standardTiming
    }

    // Switches between crisp interactive cadence and relaxed background-idle cadence. Restoring active mode
    // immediately clamps any long idle recheck so vCPUs wake back to 4 ms responsiveness right away.
    func setIdle(_ idle: Bool) {
        let previous = isIdle.exchange(idle, ordering: .sequentiallyConsistent)
        guard previous != idle else { return }
        guard !idle else { return }
        let now = mach_absolute_time()
        let timing = standardTiming
        let earliest = now &+ timing.recheck
        var wakes = false
        for lock in slots {
            let shortened = lock.slot.withLock { slot -> Bool in
                guard slot.inGuest else { return false }
                if slot.recheck > timing.recheck {
                    slot.recheck = timing.recheck
                }
                if let check = slot.check, check > earliest {
                    slot.check = earliest
                    slot.readAt = earliest
                }
                let next = slot.next(spacing: timing.followUp)
                lock.next.store(next ?? .max, ordering: .sequentiallyConsistent)
                return next != nil
            }
            if shortened { wakes = true }
        }
        if wakes {
            wake(before: earliest)
        }
    }

    static func exit(_ handle: hv_vcpu_t) {
        var handle = handle
        hv_vcpus_exit(&handle, 1)
    }

    // How many times the thread has looked at the vCPUs.
    var passes: Int {
        control.withLock { $0.passes }
    }

    // Once; a later call does nothing.
    func start() {
        let first = control.withLock { control in
            defer { control.isStarted = true }
            return !control.isStarted
        }
        guard first else { return }
        let thread = Thread { [self] in
            Self.becomeRealTime()
            serve()
        }
        thread.name = "Timer wake"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    // The thread ends within `window`; no kick follows this.
    func stop() {
        control.withLock { $0.isStopped = true }
        semaphore.signal()
    }

    // Exits come thick while a guest works a device: a vCPU then reads its timers again no sooner than this after it
    // last did, unless a kick took it out.
    static let reread = ticks(microseconds: 200)

    // On the vCPU's thread, right before hv_vcpu_run.
    func enter(_ index: Int, handle: hv_vcpu_t, timers: Timers, now: UInt64) {
        let timing = activeTiming
        let lock = slots[index]
        let next = lock.slot.withLock { slot in
            Self.enter(&slot, handle: handle, timers: timers, now: now, timing: timing)
            let next = slot.next(spacing: timing.followUp)
            lock.next.store(next ?? .max, ordering: .sequentiallyConsistent)
            return next
        }
        wake(before: next)
    }

    // As `enter`, with the timers the vCPU read last.
    func reenter(_ index: Int) {
        let timing = activeTiming
        let lock = slots[index]
        let next = lock.slot.withLock { slot in
            slot.inGuest = true
            let next = slot.next(spacing: timing.followUp)
            lock.next.store(next ?? .max, ordering: .sequentiallyConsistent)
            return next
        }
        wake(before: next)
    }

    private func wake(before next: UInt64?) {
        guard let next else { return }
        // One wake for however many vCPUs enter before the thread looks.
        var current = waitingUntil.load(ordering: .sequentiallyConsistent)
        while next < current {
            let (exchanged, original) = waitingUntil.compareExchange(
                expected: current, desired: next, ordering: .sequentiallyConsistent)
            if exchanged {
                semaphore.signal()
                return
            }
            current = original
        }
    }

    // On the vCPU's thread, once hv_vcpu_run returns.
    func leave(_ index: Int) {
        let lock = slots[index]
        lock.slot.withLock { slot in
            slot.inGuest = false
            lock.next.store(.max, ordering: .sequentiallyConsistent)
        }
    }

    static func enter(_ slot: inout Slot, handle: hv_vcpu_t, timers: Timers, now: UInt64, timing: Timing) {
        slot.handle = handle
        slot.inGuest = true
        slot.deadline = nil
        if timers.fired {
            // Doubled once per read the thread asked for, not per entry: a vCPU that exits often keeps its pace.
            if slot.followUp == 0 {
                slot.followUp = timing.followUp
            } else if now >= slot.readAt {
                slot.followUp = min(slot.followUp * 2, timing.recheck)
            }
            slot.recheck = timing.recheck
            slot.check = now &+ slot.followUp
        } else {
            // A vCPU whose timers read the same is read less often; any change or fire brings it back to `recheck`.
            slot.followUp = 0
            if slot.recheck == 0 || timers.deadline != slot.seen {
                slot.recheck = timing.recheck
            } else if now >= slot.readAt {
                slot.recheck = min(slot.recheck * 2, timing.longestRecheck)
            }
            // On a grid of `recheck`, so the vCPUs' reads fall due together and take one wake of the thread.
            slot.check = (now &+ slot.recheck) / timing.recheck &* timing.recheck &+ timing.recheck
        }
        slot.seen = timers.deadline
        if let deadline = timers.deadline {
            if deadline >= now &+ timing.lead {
                slot.deadline = deadline
            } else {
                slot.check = min(slot.check ?? .max, deadline &+ timing.followUp)
            }
        }
        slot.readAt = slot.check ?? .max
    }

    // Whether to kick the vCPU now, once until it enters again and never twice within `followUp`, and if not, when.
    static func due(_ slot: inout Slot, now: UInt64, timing: Timing) -> (kick: Bool, next: UInt64?) {
        guard slot.inGuest, let target = slot.target, let at = slot.next(spacing: timing.followUp) else {
            return (false, nil)
        }
        let spaced = slot.lastKick.map { now >= $0 &+ timing.followUp } ?? true
        guard target <= now &+ timing.window, spaced else { return (false, at) }
        slot.deadline = nil
        slot.check = nil
        slot.lastKick = now
        return (true, nil)
    }

    private func serve() {
        var lastWake: UInt64 = 0
        while true {
            let timing = activeTiming
            // However often the vCPUs enter, the thread wakes at most once a window.
            let earliest = lastWake &+ timing.window
            if mach_absolute_time() < earliest { mach_wait_until(earliest) }
            lastWake = mach_absolute_time()
            let next: UInt64? = control.withLock { control in
                guard !control.isStopped else { return nil }
                control.passes += 1
                let passTiming = activeTiming
                let now = mach_absolute_time()
                var next = UInt64.max
                for lock in slots {
                    let at = lock.slot.withLock { slot in
                        let (kicked, at) = Self.due(&slot, now: now, timing: passTiming)
                        // Under the slot's lock, so no kick reaches a vCPU that has left the guest.
                        if kicked { kick(slot.handle) }
                        lock.next.store(at ?? .max, ordering: .sequentiallyConsistent)
                        return at
                    }
                    if let at { next = min(next, at) }
                }
                waitingUntil.store(next, ordering: .sequentiallyConsistent)
                // A vCPU that entered after its slot was read, and saw the old time, is seen here.
                let published = next
                for lock in slots {
                    next = min(next, lock.next.load(ordering: .sequentiallyConsistent))
                }
                if next < published { waitingUntil.store(next, ordering: .sequentiallyConsistent) }
                return next
            }
            guard let next else { return }
            if next == .max {
                semaphore.wait()
            } else {
                let now = mach_absolute_time()
                guard next > now else { continue }
                _ = semaphore.wait(timeout: .now() + .nanoseconds(Int(clamping: Self.nanoseconds(ticks: next - now))))
            }
        }
    }

    // No period, and a pass takes microseconds: 100 µs of computation within 200 µs, as the kernel raises a computation
    // under half the constraint to half. Its timed waits then have no leeway.
    private static func becomeRealTime() {
        let result = setThreadPolicy(
            THREAD_TIME_CONSTRAINT_POLICY,
            thread_time_constraint_policy_data_t(
                period: 0, computation: UInt32(ticks(microseconds: 100)),
                constraint: UInt32(ticks(microseconds: 200)), preemptible: 1))
        if result != KERN_SUCCESS {
            logger.error("The timer wake thread runs without real-time scheduling (\(result)), so vCPUs wake late")
        }
    }

    // On the calling thread. The policy's count is its size in integer_t, as the C headers' _COUNT macros give it.
    private static func setThreadPolicy<Policy>(_ flavor: Int32, _ policy: Policy) -> kern_return_t {
        var policy = policy
        let count = mach_msg_type_number_t(MemoryLayout<Policy>.size / MemoryLayout<integer_t>.size)
        return withUnsafeMutablePointer(to: &policy) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                thread_policy_set(pthread_mach_thread_np(pthread_self()), thread_policy_flavor_t(flavor), $0, count)
            }
        }
    }

    private static let logger = Logger(subsystem: "com.osmates.OSMates", category: "hypervisor")

    private static let timebase: mach_timebase_info_data_t = {
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        return timebase
    }()

    static func ticks(microseconds: UInt64) -> UInt64 {
        microseconds * 1000 * UInt64(timebase.denom) / UInt64(timebase.numer)
    }

    static func nanoseconds(ticks: UInt64) -> UInt64 {
        ticks.multipliedReportingOverflow(by: UInt64(timebase.numer)).overflow
            ? .max : ticks * UInt64(timebase.numer) / UInt64(timebase.denom)
    }
}
