import Foundation
import Hypervisor
import Testing

@testable import OSMatesHypervisor

// ADR-0253: a vCPU in the guest is kicked when its timer is due, again soon after the timer fired, and a while after it
// entered, to read the timer the guest set without leaving; never two kicks closer than the follow-up.
@Suite struct TimerWakeTests {
    static let timing = TimerWake.Timing(lead: 200, followUp: 250, recheck: 4000, longestRecheck: 32000, window: 100)

    static func entered(_ timers: TimerWake.Timers, at now: UInt64, after slot: TimerWake.Slot = .init())
        -> TimerWake.Slot
    {
        var slot = slot
        TimerWake.enter(&slot, handle: 7, timers: timers, now: now, timing: timing)
        return slot
    }

    // One pass of the thread over these slots.
    static func due(_ slots: inout [TimerWake.Slot], at now: UInt64) -> (kicks: [hv_vcpu_t], next: UInt64?) {
        var kicks: [hv_vcpu_t] = []
        var next: UInt64?
        for index in slots.indices {
            let (kicked, at) = TimerWake.due(&slots[index], now: now, timing: timing)
            if kicked { kicks.append(slots[index].handle) }
            if let at { next = min(next ?? at, at) }
        }
        return (kicks, next)
    }

    static let fired = TimerWake.Timers(fired: true)

    @Test func aDueTimerIsKickedAtItsDeadline() {
        var slots = [Self.entered(TimerWake.Timers(deadline: 1500), at: 1000)]

        #expect(Self.due(&slots, at: 1300) == ([], 1500))
        #expect(Self.due(&slots, at: 1500) == ([7], nil))
        #expect(Self.due(&slots, at: 1600) == ([], nil))
    }

    @Test func aTimerFarOffIsReadAgainFirst() {
        var slots = [Self.entered(TimerWake.Timers(deadline: 100_000), at: 1000)]

        #expect(Self.due(&slots, at: 1000) == ([], 8000))
        #expect(Self.due(&slots, at: 8000) == ([7], nil))
    }

    // The framework's own wait on so short a deadline is a few microseconds late: no kick, a read once it fired.
    @Test func aNearDeadlineIsLeftToTheFramework() {
        let slot = Self.entered(TimerWake.Timers(deadline: 1150), at: 1000)

        #expect(slot.deadline == nil)
        #expect(slot.check == 1400)
    }

    @Test func aFiredTimerIsReadAgainSoonAndLessOftenWhileItStaysFired() {
        var slot = TimerWake.Slot()
        var checks: [UInt64?] = []
        var now: UInt64 = 1000
        for _ in 0..<6 {
            slot = Self.entered(Self.fired, at: now, after: slot)
            checks.append(slot.check)
            now = slot.check ?? now
        }

        #expect(checks == [1250, 1750, 2750, 4750, 8750, 12750])
        #expect(Self.entered(TimerWake.Timers(deadline: 20000), at: now, after: slot).followUp == 0)
    }

    // An exit for other work before the read it asked for does not double the wait.
    @Test func aVCPUThatExitsOftenKeepsItsFollowUp() {
        let first = Self.entered(Self.fired, at: 1000)
        let second = Self.entered(Self.fired, at: 1100, after: first)

        #expect(second.followUp == 250)
        #expect(second.check == 1350)
    }

    // A quiet vCPU whose timers read the same each time is read half as often each time, down to every 32 ms, on a 4 ms
    // grid.
    @Test func aQuietVCPUIsReadLessOften() {
        var slot = TimerWake.Slot()
        var checks: [UInt64?] = []
        var now: UInt64 = 1000
        for _ in 0..<6 {
            slot = Self.entered(TimerWake.Timers(deadline: 1_000_000), at: now, after: slot)
            checks.append(slot.check)
            now = slot.check ?? now
        }

        #expect(checks == [8000, 20000, 40000, 76000, 112_000, 148_000])
    }

    // A new deadline, or a timer that fired, brings the reads back to every 4 ms.
    @Test func aChangeOrAFireReadsAgainSoon() {
        var slot = TimerWake.Slot()
        var now: UInt64 = 1000
        for _ in 0..<4 {
            slot = Self.entered(TimerWake.Timers(deadline: 1_000_000), at: now, after: slot)
            now = slot.check ?? now
        }
        #expect(slot.recheck == 32000)

        let changed = Self.entered(TimerWake.Timers(deadline: 900_000), at: now, after: slot)
        let fired = Self.entered(Self.fired, at: now, after: slot)
        let firedThenQuiet = Self.entered(TimerWake.Timers(deadline: 1_000_000), at: now + 250, after: fired)

        #expect(changed.recheck == 4000)
        #expect(changed.check == 84000)
        #expect(fired.recheck == 4000)
        #expect(firedThenQuiet.check == 84000)
    }

    // An entry for other work before the read it asked for keeps the interval.
    @Test func anEarlyEntryKeepsTheRecheck() {
        let first = Self.entered(TimerWake.Timers(deadline: 1_000_000), at: 1000)
        let second = Self.entered(TimerWake.Timers(deadline: 1_000_000), at: 2000, after: first)

        #expect(second.recheck == 4000)
        #expect(second.check == 8000)
    }

    @Test func aFiredTimerKeepsTheOtherOnesDeadline() {
        let slot = Self.entered(TimerWake.Timers(deadline: 3000, fired: true), at: 1000)

        #expect(slot.deadline == 3000)
        #expect(slot.check == 1250)
    }

    @Test func anOffTimerIsOnlyReadAgain() {
        let slot = Self.entered(TimerWake.Timers(), at: 1000)

        #expect(slot.deadline == nil)
        #expect(slot.check == 8000)
    }

    @Test func theEarlierOfTheTwoTimersIsDue() {
        var timers = TimerWake.Timers()
        timers.add(control: 1, compare: 900, offset: 100, now: 500, horizon: 10_000)
        timers.add(control: 1, compare: 700, offset: 100, now: 500, horizon: 10_000)

        #expect(timers == TimerWake.Timers(deadline: 800))
    }

    // The offset wraps when the guest's count runs ahead of the host's (GuestCounter).
    @Test func aWrappedOffsetStillGivesTheHostTime() {
        var timers = TimerWake.Timers()
        let offset = UInt64(0) &- 5000
        timers.add(control: 1, compare: 5900, offset: offset, now: 500, horizon: 10_000)

        #expect(timers == TimerWake.Timers(deadline: 900))
    }

    // A compare value past the horizon, such as all ones, is neither due nor fired.
    @Test func aFarCompareValueIsLeftToTheNextRead() {
        var timers = TimerWake.Timers()
        timers.add(control: 1, compare: .max, offset: 100, now: 500, horizon: 10_000)

        #expect(timers == TimerWake.Timers())
    }

    // CNTx_CTL_EL0: ENABLE, IMASK, ISTATUS.
    @Test func aTimerOffMaskedOrFiredHasNoDeadline() {
        let cases: [(UInt64, UInt64, Bool)] = [(0, 900, false), (3, 900, false), (5, 900, true), (1, 300, true)]
        for (control, compare, fired) in cases {
            var timers = TimerWake.Timers()
            timers.add(control: control, compare: compare, offset: 100, now: 500, horizon: 10_000)

            #expect(timers == TimerWake.Timers(fired: fired))
        }
    }

    @Test func aVCPUOutOfTheGuestIsLeftAlone() {
        var slot = Self.entered(TimerWake.Timers(deadline: 1500), at: 1000)
        slot.inGuest = false
        var slots = [slot, Self.entered(TimerWake.Timers(deadline: 3000), at: 1000)]

        #expect(Self.due(&slots, at: 2000) == ([], 3000))
    }

    // One kick takes every vCPU due within the window.
    @Test func vCPUsDueTogetherAreKickedAtOnce() {
        var slots = [
            Self.entered(TimerWake.Timers(deadline: 1500), at: 1000),
            Self.entered(TimerWake.Timers(deadline: 1580), at: 1000),
            Self.entered(TimerWake.Timers(deadline: 1700), at: 1000),
        ]
        slots[1].handle = 8
        slots[2].handle = 9

        #expect(Self.due(&slots, at: 1500) == ([7, 8], 1700))
    }

    // A guest that sets its timer anew on every entry still gets one kick per follow-up at most.
    @Test func aVCPUIsNeverKickedTwiceWithinAFollowUp() {
        var slots = [Self.entered(TimerWake.Timers(deadline: 1300), at: 1000)]
        #expect(Self.due(&slots, at: 1300) == ([7], nil))

        slots[0] = Self.entered(TimerWake.Timers(deadline: 1520), at: 1310, after: slots[0])

        #expect(Self.due(&slots, at: 1460) == ([], 1550))
        #expect(Self.due(&slots, at: 1550) == ([7], nil))
    }

    // Every vCPU of a large machine: each kicked once at its deadline, in one pass.
    @Test func aMachineOfManyVCPUs() {
        var slots = (0..<256).map { index in
            var slot = Self.entered(TimerWake.Timers(deadline: 2000 + UInt64(index % 4) * 1000), at: 1000)
            slot.handle = hv_vcpu_t(index)
            return slot
        }

        let first = Self.due(&slots, at: 2000)

        #expect(first.kicks == (0..<256).filter { $0 % 4 == 0 }.map { hv_vcpu_t($0) })
        #expect(first.next == 3000)
    }

    final class Kicks: @unchecked Sendable {
        let lock = NSLock()
        var times: [UInt64] = []
    }

    // The thread kicks at the deadline, not before the window; how close after it is the guest rounds' to measure.
    @Test(.timeLimit(.minutes(1))) func theThreadKicksOnceTheDeadlineIsReached() {
        let kicks = Kicks()
        let kicked = DispatchSemaphore(value: 0)
        var timing = TimerWake.Timing.standard
        timing.recheck = TimerWake.ticks(microseconds: 1_000_000)
        timing.longestRecheck = timing.recheck
        let wake = TimerWake(cpus: 1, timing: timing) { _ in
            kicks.lock.withLock { kicks.times.append(mach_absolute_time()) }
            kicked.signal()
        }
        wake.start()
        defer { wake.stop() }
        let now = mach_absolute_time()
        let deadline = now + TimerWake.ticks(microseconds: 10000)

        wake.enter(0, handle: 3, timers: TimerWake.Timers(deadline: deadline), now: now)

        #expect(kicked.wait(timeout: .now() + 5) == .success)
        wake.leave(0)
        let first = kicks.lock.withLock { kicks.times.first }
        #expect(first.map { $0 + timing.window >= deadline } == true)
    }

    // A stopped thread kicks nothing more.
    @Test(.timeLimit(.minutes(1))) func aStoppedThreadKicksNoMore() {
        let kicks = Kicks()
        let kicked = DispatchSemaphore(value: 0)
        let wake = TimerWake(cpus: 1) { _ in
            kicks.lock.withLock { kicks.times.append(mach_absolute_time()) }
            kicked.signal()
        }
        wake.start()
        let soon = { TimerWake.Timers(deadline: mach_absolute_time() + TimerWake.ticks(microseconds: 1000)) }
        wake.enter(0, handle: 3, timers: soon(), now: mach_absolute_time())
        #expect(kicked.wait(timeout: .now() + 5) == .success)

        wake.stop()
        wake.enter(0, handle: 3, timers: soon(), now: mach_absolute_time())

        #expect(kicked.wait(timeout: .now() + 0.1) == .timedOut)
        #expect(kicks.lock.withLock { kicks.times.count } == 1)
    }

    // A vCPU back in the guest with the timers it read last is kicked for them as before.
    @Test(.timeLimit(.minutes(1))) func aVCPUBackWithItsLastTimersIsKickedForThem() {
        let kicked = DispatchSemaphore(value: 0)
        var timing = TimerWake.Timing.standard
        timing.recheck = TimerWake.ticks(microseconds: 1_000_000)
        timing.longestRecheck = timing.recheck
        let wake = TimerWake(cpus: 1, timing: timing) { _ in kicked.signal() }
        wake.start()
        defer { wake.stop() }
        let now = mach_absolute_time()
        let deadline = now + TimerWake.ticks(microseconds: 20000)

        wake.enter(0, handle: 3, timers: TimerWake.Timers(deadline: deadline), now: now)
        wake.leave(0)
        Thread.sleep(forTimeInterval: 0.002)
        wake.reenter(0)

        #expect(kicked.wait(timeout: .now() + 5) == .success)
        #expect(mach_absolute_time() + timing.window >= deadline)
    }

    // vCPUs entering together before the thread looks cost it one wake, not one each.
    @Test(.timeLimit(.minutes(1))) func vCPUsEnteringTogetherWakeTheThreadOnce() {
        let kicked = DispatchSemaphore(value: 0)
        var timing = TimerWake.Timing.standard
        timing.recheck = TimerWake.ticks(microseconds: 1_000_000)
        timing.longestRecheck = timing.recheck
        let wake = TimerWake(cpus: 8, timing: timing) { _ in kicked.signal() }
        wake.start()
        defer { wake.stop() }
        while wake.passes == 0 { Thread.sleep(forTimeInterval: 0.001) }
        let now = mach_absolute_time()
        let deadline = now + TimerWake.ticks(microseconds: 50000)

        DispatchQueue.concurrentPerform(iterations: 8) { index in
            wake.enter(index, handle: hv_vcpu_t(index), timers: TimerWake.Timers(deadline: deadline), now: now)
        }
        #expect(kicked.wait(timeout: .now() + 5) == .success)
        Thread.sleep(forTimeInterval: 0.02)

        // The first pass, one for the entries, one at the deadline, and at most one for an entry during a pass.
        #expect(wake.passes <= 4)
    }

    // Idle timing relaxes recheck to 32 ms..250 ms; returning to active immediately clamps in-guest slots back to 4 ms.
    @Test(.timeLimit(.minutes(1))) func idleModeRelaxesRecheckAndWakesImmediatelyWhenActive() {
        #expect(TimerWake.Timing.idle.recheck == TimerWake.ticks(microseconds: 32_000))
        #expect(TimerWake.Timing.idle.longestRecheck == TimerWake.ticks(microseconds: 250_000))
        #expect(TimerWake.Timing.idle.window == TimerWake.ticks(microseconds: 2_000))

        let kicked = DispatchSemaphore(value: 0)
        let wake = TimerWake(cpus: 1) { _ in kicked.signal() }
        wake.start()
        defer { wake.stop() }

        wake.setIdle(true)
        #expect(wake.isIdleMode)
        #expect(wake.activeTiming.recheck == TimerWake.Timing.idle.recheck)

        // Enter with a far-off timer while idle so its initial recheck lands well past 32 ms.
        let now = mach_absolute_time()
        wake.enter(0, handle: 5, timers: TimerWake.Timers(deadline: now + TimerWake.ticks(microseconds: 5_000_000)), now: now)
        // Leaving idle must clamp the slot back to standard recheck (~4 ms) and wake promptly rather than waiting 32+ ms.
        let wokeAt = ContinuousClock.now
        wake.setIdle(false)
        #expect(!wake.isIdleMode)
        #expect(wake.activeTiming.recheck == TimerWake.Timing.standard.recheck)
        #expect(kicked.wait(timeout: .now() + 2) == .success)
        #expect(ContinuousClock.now - wokeAt < .milliseconds(500))
        wake.leave(0)
    }
}

// The timer wake reads the vCPU's timers by the host's clock: the guest's count is the host's less the framework's offset.
@Suite struct VirtualCPUTimersForWakeTests {
    @Test func aTimerAheadOfTheGuestsCountIsDueThatFarAheadOfTheHost() {
        let timers = VirtualCPU.timers(
            virtual: (control: 1, compare: 8000), physical: (control: 0, compare: 0), offset: 3000, now: 10_000)

        #expect(timers == TimerWake.Timers(deadline: 11_000))
    }

    @Test func thePhysicalTimerCountsTheSameWay() {
        let timers = VirtualCPU.timers(
            virtual: (control: 0, compare: 0), physical: (control: 1, compare: 7500), offset: 3000, now: 10_000)

        #expect(timers == TimerWake.Timers(deadline: 10_500))
    }

    // A virtual timer the engine raised is fired until the guest takes it, whatever its registers say.
    @Test func aRaisedVirtualTimerIsFired() {
        let timers = VirtualCPU.timers(
            virtual: nil, physical: (control: 1, compare: 9000), offset: 3000, now: 10_000)

        #expect(timers == TimerWake.Timers(deadline: 12_000, fired: true))
    }

    @Test func secondsFromTicksUsesCachedTimebaseConsistently() {
        let oneSecond = TimerWake.ticks(microseconds: 1_000_000)
        let elapsed = VirtualCPU.seconds(ticks: oneSecond)
        #expect(abs(elapsed - 1.0) < 0.001)
        #expect(VirtualCPU.seconds(ticks: 0) == 0)
    }
}
