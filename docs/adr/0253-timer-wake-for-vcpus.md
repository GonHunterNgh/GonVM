---
status: accepted
date: 2026-12-14
---

# ADR-0253: A real-time thread wakes the engine's vCPUs on time for their timers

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
  interrupt comes, 16.67 ms waits, in several sessions at load 4 to 14:

  | The vCPU's thread | Late, median | p90 | Max |
  |---|---|---|---|
  | Default, user-initiated or user-interactive QoS | 2.2 to 5 ms | 3.7 to 7.5 | 3.9 to 8.3 |
  | User-initiated at latency QoS tier 0 | 1.0 to 2.0 | 1.0 to 2.0 | 1.2 to 2.0 |
  | `THREAD_TIME_CONSTRAINT_POLICY` | 0.011 | | 0.056 |
  | User-initiated, kicked at the deadline by a real-time thread | 0.019 to 0.032 | 0.033 to 0.048 | 0.036 to 0.078 |
  | User-initiated, kicked by a strict dispatch timer on a user-interactive queue | 0.063 | 0.079 | 0.44 |

  At 4 ms waits a user-initiated thread was a median 0.8 to 1.3 ms late, and 0.46 at tier 0. The framework's wait
  takes leeway of up to about half its length, whatever the host's load; tier 0 on a user-initiated thread halves it.
- The render server signalled the guest's fences a median 1.5 ms after DWM's present on its ring, p99 7.8, and the
  flip DWM queued showed done at the next vsync in the vsyncs that lost a frame too. Nothing on the host delayed the
  flip or the fence by a fixed amount.

## Decision

1. **A timer wake thread.** Each engine machine without EL2 has one thread at `THREAD_TIME_CONSTRAINT_POLICY`, with no
   period, 100 µs of computation and a 200 µs constraint; the kernel raises a computation under half the constraint
   to half. It only kicks vCPUs.
2. **At the deadline.** Before `hv_vcpu_run` a vCPU gives the thread its EL1 timers by the host's clock: CVAL plus the
   framework's offset, for each timer enabled, unmasked and not yet fired. At the earliest the thread kicks it out with
   `hv_vcpus_exit`, and the framework finds the timer pending as the vCPU enters again. A deadline under 200 µs away is
   left to the framework, whose leeway on so short a wait is microseconds. While exits come thick, a vCPU reads its
   timers at most every 200 µs, and always after a kick or a timer's exit and when it powers on or resets.
3. **Read again.** A guest sets its timers without leaving the guest, so the thread kicks a vCPU to read them again:
   - 250 µs after it entered with a timer fired and not yet taken, doubling while it stays so, up to 4 ms;
   - otherwise 4 ms after it entered, and twice as long each time its timers read the same, up to 32 ms. A changed
     deadline or a fired timer brings it back to 4 ms, so a sleep loop or a 60 Hz vsync keeps the 4 ms reads, and only
     a quiet vCPU stretches them;
   - these reads fall on a 4 ms grid of the host's clock, so the vCPUs' reads come due together.
4. **Bounded.** One vCPU is kicked at most once in 250 µs, and the thread wakes at most once in 100 µs, however often
   the vCPUs enter. One wake kicks every vCPU due within 100 µs. Each vCPU's slot has a lock of its own, so vCPUs
   entering and leaving never wait for each other, and a kick goes out under the slot's lock, so none reaches a vCPU
   that has left the guest. A vCPU publishes its next time before it compares it with the thread's, and the thread
   publishes its own before it reads the vCPUs' again, so neither misses the other and vCPUs entering together wake it
   once. A deadline more than a second away waits for the next read. A paused, saved or stopping machine has no vCPU
   in the guest to kick; the machine stops the thread with its vCPUs.
5. **EL2 as it was.** A machine with EL2 has no timer wake: the late timer watch of
   [ADR-0205](0205-nested-virtualization-at-el2.md) takes its timer, as the framework's GIC delivers none there.
   Virtualization.framework's machines are not the engine's and are unchanged.

## Consequences

- Windows with 3D at sync interval 1, medians of five on a quiet guest: D3D12 from 46.2 to 49.8 before to 53.7 to
  54.6 after (`lag`, two frames in flight, 54.0), GL from 46.4 to 50.4 to 53.5 to 53.7. D3D11 and D3D9 stay at 60.0
  to 60.3. Unsynced, D3D12 made 4,857 fps and GL 3,129 as built. A guest busy with Windows' component servicing gained
  less: 49.8 to 51.9 for D3D12.
- Every boot of the build reached its guest agent: 8 of a Windows clone with 3D, the first in 45 s with its driver
  installation and the rest in 6.9 to 7.6 s, and 7 of an 8-vCPU Debian clone in 5.3 to 6.0 s.
- An idle Windows guest's high-resolution timers end 0.3 to 0.5 ms late, against 0.55 to 2.1 before. A Linux guest's
  sleeps end a median 0.10 to 0.19 ms late on 1, 4 and 16.67 ms schedules, against 0.27 to 0.40, 0.11 to 1.4 and 1.4
  to 3.8. A 16.67 ms loop started on a vCPU idle for 2 s is on time from its first period: 0.12 to 0.23 ms late in
  each of its first eight, against 0.4 to 5.8.
- Cost on an idle Debian guest at the console, the worker process, by `ps` and `top`:

  | | CPU, % of a core | Idle wakeups a second | Energy impact |
  |---|---|---|---|
  | 4 vCPUs, no timer wake | 5.7 to 9.1 | 0 to 27 | 6.4 to 9.8 |
  | 4 vCPUs, reading every 4 ms | 15.0 | 223 | 24.5 |
  | 4 vCPUs, as built | 8.7 to 9.5 | 6 to 43 | 8.1 to 9.8 |
  | 8 vCPUs, no timer wake | 6.2 to 8.5 | 0 to 31 | 5.0 to 10.2 |
  | 8 vCPUs, reading every 4 ms | 21.4 | 255 | 33.7 |
  | 8 vCPUs, as built | 7.8 to 8.0 | 0 to 1 | 7.7 to 8.3 |

  Energy impact is macOS's measure of what a process costs the battery, as Activity Monitor shows it; idle wakeups are
  what keep a laptop's cores from their deepest idle states. As built, an idle guest costs about one to three points
  of a core more than without the thread, and no more wakeups. Reading every 4 ms, it cost 6 to 13 points, 200 more
  wakeups a second and 2.5 to 3.5 times the energy impact. An idle 4-vCPU guest takes about 100 kicks a second at its
  own deadlines and 260 others, against 1100 reading every 4 ms; it leaves the guest about 20 times a second without
  the thread.
- Exits for other work cost nothing measurable: eight readers of 4 KiB random direct reads on the NVMe disk, each read
  an exit or two, made 97,000 to 98,000 reads a second with the thread and 91,000 to 99,000 without, and four made
  77,000 either way. A clone's first boot reads about 10% less with or without it. Two spinning vCPUs ran as fast.
- The vCPU threads stay at user-initiated QoS, as [ADR-0070](0070-engine-threads-use-user-initiated-qos.md) has them:
  a busy guest shares the Mac as it describes. Only the kicking thread runs real-time, for microseconds a wake.
- ADR-0070 rejected `thread_policy_set` for the vCPUs' share of the processors. Here it sets the one thing QoS has no
  setting for: when a wait ends.
- What is left of the lost frames is in Windows and the guest driver. Windows ends a high-resolution timer up to
  0.5 ms after its due time even when armed from the precise clock, and viogpu3d computes its next vsync's relative
  due time from `KeQueryInterruptTime`, which lags the precise interrupt time and adds about 0.1 ms. Its vsync
  intervals still spread by a few tenths of a millisecond, enough for DWM to skip a release now and then.

## Alternatives

- vCPU threads at `THREAD_TIME_CONSTRAINT_POLICY`: on time, but a guest that spins on real-time threads takes the
  Mac's cores from its interface.
- vCPU threads at user-interactive QoS, or latency tier 0 alone: 2 to 5 ms and 1 to 2 ms late, enough to lose the frame.
- Latency tier 0 on the vCPU threads behind the thread, for timers it does not see: with the thread on, Linux's sleeps
  and a loop after idle were as late with tier 0 as without, and eight vCPUs reading the disk made 2 to 6% fewer reads
  with it.
- Reading the timers at every entry: the same accuracy, and eight vCPUs reading the disk made 86,000 to 87,000 reads a
  second against 96,000 to 97,000 without the thread.
- One lock for all the vCPUs' slots: every vCPU took it twice an exit.
- Trapping WFI and waiting in the engine: the engine's own wait takes the same leeway unless it runs real-time, and
  every idle vCPU pays an exit per WFI.
- A strict dispatch timer as the kicker: no real-time thread, but a median 63 µs late and 0.44 ms at p99, past the
  0.25 ms that costs a frame.
- No rechecks, only kicks at known deadlines and after a timer fired: Windows' vsync kept its gain, but Linux's sleeps
  ended 0.65 to 0.86 ms late at the median, as a task arms a timer on a vCPU without leaving the guest.
- Reads every 4 ms, or every 16 ms, without the backoff: the same accuracy as the backoff at 4 ms, and 1.5 to 2 times
  its idle CPU and twice its wakeups; every 16 ms doubled the 4 ms sleeps' p90.
- Skipping the reads of a vCPU whose timer is far or off: a vCPU woken by another's interrupt arms its timer without
  an exit, the case the reads are for.
- Three buffers or waitable swap chains in apps: OSMates does not choose an app's swap chain.
- Independent flip or DirectFlip in the guest driver, so a present skips DWM's release: the signed driver offers
  neither.
