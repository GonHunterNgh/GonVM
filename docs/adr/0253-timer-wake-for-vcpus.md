---
status: accepted
date: 2026-12-14
---

# ADR-0253: A real-time thread wakes the engine's vCPUs on time for their timers

- Amends [ADR-0070](0070-engine-threads-use-user-initiated-qos.md) point 1.

## Context

Windows with 3D at sync interval 1 ran D3D12 and OpenGL (GLOn12) at 46 to 49 fps on a 60 Hz display, where D3D11 ran
at 60.3 and D3D9 through D3D9On12 at 59.8, with the Mac at load 4 to 10.

What the guest showed, from DxgKrnl ETW traces and PresentMon:

- viogpu3d raises its vsync from a guest timer, a high-resolution `EX_TIMER` it arms each period. It has no host
  vblank. DWM wakes at that vsync, releases the buffer an app presents into, picks the app's next frame and queues its
  flip for the next vsync.
- A D3D12 or GLOn12 flip-model swap chain of two buffers puts a GPU wait on that release ahead of each frame, so the
  frame reaches DWM a few tenths of a millisecond after DWM's wake, at the same vsync. D3D11's flip model blocks in
  `Present` instead and presents early in the period. D3D9On12 in a window presents in the blt model ("Composed: Copy
  with GPU GDI"). Neither waits on a release at the same vsync. Three buffers or a waitable swap chain reached 60.4 and
  60.1 fps.
- Whether DWM released the app's buffer at a vsync depended on how long after the last vsync it came. Of the vsyncs
  that followed one with a release, in four traces: after 16.8 to 16.9 ms, 73 released and 8 did not; after 16.9 to
  17.0 ms, 17 and 37; after 17.0 to 17.2 ms, 31 and 65. A vsync about 0.25 ms late loses the D3D12 frame of that
  period.
- The guest's timers fired late: a high-resolution timer a median 0.55 to 2.1 ms on an idle guest, p90 1.9 to 5.1.

What the host showed:

- The engine's interrupt controller is Hypervisor.framework's GIC. A vCPU at WFI waits inside `hv_vcpu_run` in the
  kernel until its timer fires or an interrupt comes.
- Measured on an M4 Pro on macOS 27 with a guest that arms CNTV_CVAL_EL0, waits at WFI and reads CNTVCT_EL0 once its
  interrupt comes, 16.67 ms waits:

  | The vCPU's thread | Late, median | p90 | Max |
  |---|---|---|---|
  | Default, user-initiated or user-interactive QoS | about 5 ms | 7.5 | 8.3 |
  | Latency QoS tier 0 | 2.0 | 2.0 | 2.0 |
  | `THREAD_TIME_CONSTRAINT_POLICY` | 0.011 | | 0.056 |
  | User-initiated, kicked with `hv_vcpus_exit` at the deadline from a real-time thread | 0.019 | | 0.036 |
  | User-initiated, kicked from a `DISPATCH_TIMER_STRICT` timer on a user-interactive queue | 0.063 | 0.079 | 0.44 |

  At 4 ms waits the first row was a median 1.3 ms late and at 1 ms 0.34: the framework's wait takes leeway of up to
  about half its length, whatever the host's load.
- The render server signalled the guest's fences a median 1.5 ms after DWM's present on its ring, p99 7.8, and the
  flip DWM queued showed done at the next vsync in the vsyncs that lost a frame too. Nothing on the host delayed the
  flip or the fence by a fixed amount.

## Decision

1. **A timer wake thread.** Each engine machine without EL2 has one thread at `THREAD_TIME_CONSTRAINT_POLICY`, with no
   period, 50 µs of computation and a 1 ms constraint. It only kicks vCPUs.
2. **At the deadline.** Before each `hv_vcpu_run` a vCPU gives the thread its EL1 timers by the host's clock: CVAL plus
   the framework's offset, for each timer enabled, unmasked and not yet fired. At the earliest the thread kicks it out
   with `hv_vcpus_exit`, and the framework finds the timer pending as the vCPU enters again. A deadline under 200 µs
   away is left to the framework, whose leeway on so short a wait is microseconds.
3. **Read again.** A guest sets its timers without leaving the guest. The thread kicks a vCPU 4 ms after it entered,
   to read its timers again, and 250 µs after it entered with a timer fired and not yet taken, doubling while it stays
   so, up to 4 ms.
4. **Bounded.** One vCPU is kicked at most once in 250 µs. One wake of the thread kicks every vCPU due within 100 µs,
   in one `hv_vcpus_exit`, and the thread wakes at most once in 100 µs, however often the vCPUs enter. A deadline more
   than a second away waits for the next read. A vCPU out of
   the guest is never kicked, so a paused, saved or stopping machine has none to kick; the machine stops the thread
   with its vCPUs.
5. **Tier 0 behind it.** The vCPU threads run at latency QoS tier 0, which keeps a timer set and due between two reads
   within an eighth of its wait.
6. **EL2 as it was.** A machine with EL2 has no timer wake: the late timer watch of
   [ADR-0205](0205-nested-virtualization-at-el2.md) takes its timer, as the framework's GIC delivers none there.
   Virtualization.framework's machines are not the engine's and are unchanged.

## Consequences

- Windows with 3D at sync interval 1, medians of five on a quiet guest: D3D12 from 46.2 to 49.8 before to 54.4 and
  54.6 after, GL from 46.4 to 50.4 to 53.7. D3D11 and D3D9 stay at 60.1 to 60.3 and 58.5 to 59.8; unsynced runs show
  no loss. A guest busy with Windows' component servicing gained less: 49.8 to 51.9 for D3D12.
- An idle Windows guest's high-resolution timers end 0.3 to 0.5 ms late, against 0.55 to 2.1 before. A Linux guest's
  sleeps on a 16.67 ms schedule end 0.2 ms late at the median, against 2.7, and 0.13 to 0.19 ms on 1 and 4 ms ones,
  against 0.36 and 1.4.
- Cost: an idle 4-vCPU guest takes about 1100 kicks a second, nearly all rechecks, at about 30 µs of the Mac's CPU
  each: the worker's CPU at idle went from 6 to 9% of a core to 12 to 13%. Two vCPUs spinning in the guest ran as fast
  as before. A larger machine pays the rechecks per vCPU.
- The vCPU threads stay at user-initiated QoS: a busy guest shares the Mac as ADR-0070 describes. Only the kicking
  thread runs real-time, for microseconds a wake.
- ADR-0070 rejected `thread_policy_set` for the vCPUs' share of the processors. Here it sets the one thing QoS has no
  setting for: when a wait ends.
- What is left of the lost frames is in Windows and the guest driver. Windows ends a high-resolution timer up to
  0.5 ms after its due time even when armed from the precise clock, and viogpu3d computes its next vsync's relative
  due time from `KeQueryInterruptTime`, which lags the precise interrupt time and adds about 0.1 ms. Its vsync
  intervals still spread by a few tenths of a millisecond, enough for DWM to skip a release now and then.

## Alternatives

- vCPU threads at `THREAD_TIME_CONSTRAINT_POLICY`: on time, but a guest that spins on real-time threads takes the
  Mac's cores from its interface.
- vCPU threads at user-interactive QoS, or latency tier 0 alone: 5 ms and 2 ms late, enough to lose the frame.
- Trapping WFI and waiting in the engine: the engine's own wait takes the same leeway unless it runs real-time, and
  every idle vCPU pays an exit per WFI.
- A strict dispatch timer as the kicker: no real-time thread, but a median 63 µs late and 0.44 ms at p99, past the
  0.25 ms that costs a frame.
- No rechecks, only kicks at known deadlines and after a timer fired: Windows' vsync kept its gain, but Linux's sleeps
  ended 0.65 to 0.86 ms late at the median. Rechecks every 16 ms saved 1.5 to 2% of a
  core and doubled the 4 ms sleeps' p90.
- Three buffers or waitable swap chains in apps: OSMates does not choose an app's swap chain.
- Independent flip or DirectFlip in the guest driver, so a present skips DWM's release: the signed driver offers
  neither.
