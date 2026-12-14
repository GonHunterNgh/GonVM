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
        // The guest sets its timers without leaving the guest: a vCPU is read again this long after it entered.
        var recheck: UInt64
        // Kicks due this close together go out at once, and the thread wakes no more often than this.
        var window: UInt64

        static let standard = Timing(
            lead: ticks(microseconds: 200), followUp: ticks(microseconds: 250), recheck: ticks(microseconds: 4000),
            window: ticks(microseconds: 100))
    }

    // Past this a deadline is left to the next read.
    static let horizon = ticks(microseconds: 1_000_000)

    struct Slot: Equatable {
        var handle: hv_vcpu_t = 0
        var inGuest = false
        var deadline: UInt64?
        var check: UInt64?
        var followUp: UInt64 = 0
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

    private struct State {
        var slots: [Slot]
        var waitingUntil = UInt64.max
        var isStarted = false
        var isStopped = false
    }

    typealias Kick = @Sendable ([hv_vcpu_t]) -> Void

    private let state: Mutex<State>
    private let semaphore = DispatchSemaphore(value: 0)
    private let timing: Timing
    private let kick: Kick

    init(cpus: Int, timing: Timing = .standard, kick: @escaping Kick = TimerWake.exit) {
        state = Mutex(State(slots: Array(repeating: Slot(), count: cpus)))
        self.timing = timing
        self.kick = kick
    }

    static func exit(_ handles: [hv_vcpu_t]) {
        var handles = handles
        hv_vcpus_exit(&handles, UInt32(handles.count))
    }

    // Once; a later call does nothing.
    func start() {
        let first = state.withLock { state in
            defer { state.isStarted = true }
            return !state.isStarted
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
        state.withLock { $0.isStopped = true }
        semaphore.signal()
    }

    // On the vCPU's thread, right before hv_vcpu_run.
    func enter(_ index: Int, handle: hv_vcpu_t, timers: Timers, now: UInt64) {
        let wakesEarlier = state.withLock { state in
            Self.enter(&state.slots[index], handle: handle, timers: timers, now: now, timing: timing)
            return state.slots[index].next(spacing: timing.followUp).map { $0 < state.waitingUntil } ?? false
        }
        if wakesEarlier { semaphore.signal() }
    }

    // On the vCPU's thread, once hv_vcpu_run returns.
    func leave(_ index: Int) {
        state.withLock { $0.slots[index].inGuest = false }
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
            slot.check = now &+ slot.followUp
        } else {
            slot.followUp = 0
            slot.check = now &+ timing.recheck
        }
        if let deadline = timers.deadline {
            if deadline >= now &+ timing.lead {
                slot.deadline = deadline
            } else {
                slot.check = min(slot.check ?? .max, deadline &+ timing.followUp)
            }
        }
        slot.readAt = slot.check ?? .max
    }

    // The vCPUs to kick now, each once until it enters again and never twice within `followUp`, and when the next one
    // is due.
    static func due(_ slots: inout [Slot], now: UInt64, timing: Timing) -> (kicks: [hv_vcpu_t], next: UInt64?) {
        var kicks: [hv_vcpu_t] = []
        var next: UInt64?
        for index in slots.indices where slots[index].inGuest {
            guard let target = slots[index].target, let at = slots[index].next(spacing: timing.followUp) else {
                continue
            }
            let spaced = slots[index].lastKick.map { now >= $0 &+ timing.followUp } ?? true
            if target <= now &+ timing.window, spaced {
                kicks.append(slots[index].handle)
                slots[index].deadline = nil
                slots[index].check = nil
                slots[index].lastKick = now
            } else {
                next = min(next ?? at, at)
            }
        }
        return (kicks, next)
    }

    private func serve() {
        var lastWake: UInt64 = 0
        while true {
            // However often the vCPUs enter, the thread wakes at most once a window.
            let earliest = lastWake &+ timing.window
            if mach_absolute_time() < earliest { mach_wait_until(earliest) }
            lastWake = mach_absolute_time()
            let next: UInt64? = state.withLock { state in
                guard !state.isStopped else { return nil }
                let (kicks, next) = Self.due(&state.slots, now: mach_absolute_time(), timing: timing)
                // Under the lock, so no kick reaches a vCPU whose thread has gone.
                if !kicks.isEmpty { kick(kicks) }
                state.waitingUntil = next ?? .max
                return next ?? .max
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

    // No period, a short computation: it only kicks. Its timed waits then have no leeway.
    private static func becomeRealTime() {
        let result = setThreadPolicy(
            THREAD_TIME_CONSTRAINT_POLICY,
            thread_time_constraint_policy_data_t(
                period: 0, computation: UInt32(ticks(microseconds: 50)),
                constraint: UInt32(ticks(microseconds: 1000)), preemptible: 1))
        if result != KERN_SUCCESS {
            logger.error("The timer wake thread runs without real-time scheduling (\(result)), so vCPUs wake late")
        }
    }

    // On the calling thread. The policy's count is its size in integer_t, as the C headers' _COUNT macros give it.
    static func setThreadPolicy<Policy>(_ flavor: Int32, _ policy: Policy) -> kern_return_t {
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
