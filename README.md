<p align="center">
  <img src=".github/images/gonvm-icon.svg" width="88" height="88" alt="GON VM icon">
</p>

<h1 align="center">GON VM</h1>

<p align="center">
  <strong>AI-Native, Stealth, Low-Overhead Virtual Machine Studio for Apple Silicon</strong>
</p>

<p align="center">
  <strong>English</strong> · <a href="README.vi.md">Tiếng Việt</a>
</p>

<p align="center">
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-10B981.svg" alt="MIT License"></a>
  <img src="https://img.shields.io/badge/Platform-Apple%20Silicon%20(macOS%2026.4%2B)-0F172A.svg" alt="Apple Silicon macOS">
  <img src="https://img.shields.io/badge/Core-Swift%206.4%20%2B%20Rust-F05138.svg" alt="Swift 6.4 and Rust">
  <img src="https://img.shields.io/badge/MCP-47%20Tools-38BDF8.svg" alt="47 MCP Tools">
  <img src="https://img.shields.io/badge/Build-0%20Warnings%20%C2%B7%203%2C293%20Tests-16A34A.svg" alt="0 Warnings and 3293 Tests">
</p>

> **Independent Fork Notice:** **GON VM** (`GonVM`) is an independent open-source derivative built from the [OSMates](https://github.com/osmates/osmates) virtualization engine under the [MIT License](LICENSE). It is **not** the official OSMates application and is not affiliated with or endorsed by TablePro.

Run **Windows 11 ARM64**, **Linux**, and **macOS** virtual machines natively on Apple Silicon — engineered so your Mac stays cool, your AI agents can drive Windows completely invisibly in the background, and you never pay a yearly subscription.

---

## Why GON VM? (At a Glance)

| **~3% Idle CPU** | **Returns 4 GB RAM** | **100% Stealth Mode** | **Free · MIT License** |
|---|---|---|---|
| **65× lighter** than baseline when Windows 11 idles in the background (`202% → 3.1%`) — cool Mac, quiet fans, longer battery. | An 8 GB Windows 11 VM automatically releases **4 GB RAM** back to macOS after 30s idle, and restores it instantly when you open it. | AI boots Windows, signs in via macOS Keychain, and completes tasks invisibly — **0 windows, 0 Dock bounce, 0 focus stealing**. | No yearly subscription, no Pro paywall for snapshots or CLI, and local ad-hoc builds require no paid Apple Developer ID. |

---

## Real-World Impact (Measured on Apple M5)

Tested on **Apple M5 · 24 GB Unified Memory · macOS 27.2.1** running **Windows 11 Pro 26H2 ARM64** (4 vCPU / 8 GB RAM):

| What You Actually Notice | Before (Baseline) | With GON VM | Impact |
|---|---:|---:|---|
| **CPU load while Windows sits in background** | `~202%` (warm Mac, heavy battery drain) | **`3.1%`** (idle wakeups: `0/s`) | **65× lighter** — leave Windows running all day |
| **Host RAM returned when VM is idle (8 GB VM)** | `0 GB` (8.1 GB pinned forever) | **`4.0 GB` returned** (`2 GB` @ 15s → `4 GB` @ 30s) | **50% less RAM held** while hidden/idle |
| **Background 3D GPU memory while hidden** | `487 MB` across 20 render processes | **`~1.2 MB`** (`0%` CPU) | **>99% less idle GPU overhead** |
| **Hidden CPU spike after AI reads Windows UI** | `102–179%` CPU pegged for 9 minutes | **`~0%`** (`0.06s` total) | **Eliminated** 9-minute freeze/heat bug |
| **Silent cold boot + automatic login** | Manual boot & password entry | **`27s` boot + `11s` Keychain login** | Zero clicks, zero plaintext passwords |
| **AI screenshot & UI inspection speed** | `23.5 ms` encode + multi-call loops | **`3.2 ms` encode** (`7.4×` faster) · **`62 ms` UI tree** | Snappy real-time AI control |

<details>
<summary><strong>Engineering Details &amp; Micro-Benchmarks (3,293 automated tests · 0 compiler warnings)</strong></summary>

Measured via [`scripts/test/benchmark-fork.sh`](scripts/test/benchmark-fork.sh) (`Swift 6.4.2 release`). Full matrix in [`reports/benchmark-fork.md`](reports/benchmark-fork.md).

- **Live Windows 11 deep-idle telemetry:** `Idle memory reclaim settled (deepIdle, target 4096 MiB): inflatedPages=1048576, reclaimedHostPages=262092, reclaimedMiB=4095`; unmapped graphics footprint dropped `41 MB → 1.05 MB` (`-96.8%`); `virgl_render_server` `1,184 KB`; `osmatesd` `18 MB`.
- **Screenshot Encode (`2560×1440`, 20 iters):** `23.52 ms` (PNG roundtrip → JPEG) → **`3.19 ms`** (Direct `CGImage` → JPEG), **`7.37×` faster** (`60,354 B` identical).
- **`FrameDiffBox` Dirty-Rect Scan (`3416×1972` BGRA):** **`1.11 ms`** (`160×96@(800,384)`, `0.228%` changed area).
- **`OCRFrameCache` Bounded LRU Hit (10,000 lookups):** **`0.020 µs`** (`20 ns`, `10000/10000` hits) vs `80–250 ms` Vision OCR.
- **Staged Atomic File Write (`16 MiB`, SHA-256 verified):** **`5.32 ms`** (`3,009.4 MiB/s`) with `FILE_SHARE_READ | WRITE | DELETE` and handle caching.
- **Verification Gate:** **0 compiler warnings** across all 6 Release targets; **2,467 / 2,467** Swift tests (235 suites), **826 / 826** Rust guest-agent tests, **216 / 216** schema checks, and `53,737 / 64,000 B` MCP wire budget across 47 tools.

</details>

---

## GON VM vs. Major macOS Virtualization Platforms

An honest side-by-side comparison on **Apple Silicon**:

| Capability | **GON VM** | **Parallels Desktop** | **VMware Fusion (Pro)** | **UTM (Apple VZ / QEMU)** | **OSMates (Upstream)** |
|---|---|---|---|---|---|
| **Price & License** | **Free, Open-Source (MIT)** | Subscription (~USD 100–150/yr; Pro tier for CLI/snapshots) | Free for personal use (closed-source, Broadcom) | Free, Open-Source | Commercial / partial source |
| **AI Control & Stealth Mode** | **Best-in-class** — 47 MCP tools, hidden `.accessory` boot, Keychain auto-login, `⌘⇧C` explicit takeover, 1-call batch macros, 62 ms Windows UIA | No native AI/MCP control (brittle AppleScript/VNC hacks) | No native AI/MCP control (`vmrun` CLI only) | No native AI/MCP control | MCP base, but no stealth default, no Keychain login, no explicit takeover, and 9-min 100% CPU resident bug |
| **Windows 11 Idle Host CPU** | **~3.1% (`IDLEW = 0`)** | ~5–10% (very good) | ~10–25% (heavier background load) | ~8–15% (higher under QEMU) | ~50–202% (fixed `.latencyCritical`, 1 kHz fence poll) |
| **Dynamic Guest RAM Reclaim** | **Strong** — VIRTIO 1.3 `VirtioBalloon` two-stage reclaim (**4 GB** returned on 8 GB Win11 idle; default on Linux) | **Best** — proprietary Windows ARM memory driver | Moderate (holds RAM longer) | Moderate (Linux VZ balloon; QEMU heavier) | No `VirtioBalloon` on `OSMatesHypervisor` |
| **3D Graphics & AAA Gaming** | Good (Direct3D 9–12 / Vulkan via VirtIO-GPU 3D + DXMT/ANGLE — smooth UI, browsers, dev, SEB) | **Best** — proprietary DirectX 11/12 driver for AAA gaming & heavy CAD | Good (DX11 on Metal, slower release cadence) | Basic (mostly 2D / limited 3D on Windows) | Same GPU stack, higher idle memory footprint |
| **macOS UX & Live Sharing** | Very good (`Apps-Only`, 2-way clipboard, Drag & Drop, self-healing `VirtioFsSvc` shares, Pure Fullscreen, 1-click Keychain login, Light/Dark switch) | **Best** — Coherence, Touch ID login, printer/Bluetooth/webcam polish | Good (Unity removed on newer Apple Silicon builds) | Basic (SPICE clipboard/shares less resilient, no Coherence) | Solid base, but focus-stealing & manual share recovery |
| **Snapshots & Disk Efficiency** | **Instant APFS CoW** (`0 GB` initial delta, daily auto-rotate keeping 5, disk compaction, clear real-size display) | Fast, but snapshots restricted on Standard tier | Full snapshots, though `.vmwarevm` bundles grow quickly | Limited native snapshots on Apple VZ | Same APFS base (GON VM fixes session snapshot `keep` cap) |
| **Physical USB Passthrough** | Limited on local ad-hoc builds (macOS locks `accessory-access.usb` to paid Apple Developer IDs) | **Best** (USB, SmartCard, Gamepad, Webcam) | **Strong** (USB + enterprise virtual VLANs) | Moderate (good on QEMU, limited on VZ) | Available on Developer-ID signed builds |
| **Legacy x86_64 OS Emulation** | ARM64 native only (Windows 11 ARM runs x86/x64 apps via Microsoft Prism) | ARM64 + Prism (experimental x86 emulation is slow) | ARM64 + Prism | **Best** — full QEMU x86_64 emulation for older OSes | ARM64 native only |

> **Where GON VM wins:** Stealth AI automation, whisper-quiet low-CPU / low-RAM Windows 11 ARM64 daily work (dev, SEB, testing, office), instant APFS snapshots, and 100% MIT ownership at $0/year.  
> **Where commercial giants still win:** **Parallels Desktop** leads for heavy **AAA 3D gaming** and plug-and-play **Coherence/peripherals**; **VMware Fusion** leads for **USB passthrough & complex enterprise VLANs**; **UTM** leads for **emulating legacy x86 OSes**. *(For headless Linux containers without Windows GUI, OrbStack/Tart remain specialized tools.)*

---

## Key Features (Waves 1–3)

### 1. Stealth Mode, Zero Focus Steal & Explicit Takeover (`⌘⇧C`)
- **Invisible Background Execution:** Agent-started VMs boot as `.accessory` workers (no window pop-up, no Dock icon, no focus stealing), stay at full boot speed until the guest agent connects, and reveal cleanly via `control_release(show_window: true)` only when you want to see the result.
- **No Accidental Interruptions & No 30s Auto-Pause Trap:** Defaults to `TakeoverPolicy.explicit` (`⌘⇧C` to take control) so clicking, scrolling, or typing near the VM never pauses a running agent — and disables the legacy 30-second recent-input auto-pause under explicit mode so calling an agent right after using Windows works immediately without asking to *"Resume Agent"*.
- **Dual-Lane Control & Optional Auto-Resume:** `ControlLane.background` (`vm_exec`, `vm_push`, `vm_write_file`, `screen_capture`) keeps running even while interactive UI is paused; optional **Auto-Resume Agent** (`30s`/`60s`/`120s`) in `Settings > Agents` hands control back automatically.

### 2. 1-Click Keychain Sign-In, Windows UX & Self-Healing Sharing
- **1-Click Keychain Sign-In (`Machine > Sign In from Keychain`):** Automatically enabled for running Windows & macOS guests with an active guest agent; reads `gonvm.vm.password` via `osmatesd` with zero passwords in code or UI.
- **Instant Light/Dark Mode (`View > Windows Light Mode` / `Windows Dark Mode`):** Updates `AppsUseLightTheme` & `SystemUsesLightTheme` across signed-in Windows user hives (`HKEY_USERS\S-1-5-21-*`) and refreshes Explorer cleanly.
- **Self-Healing Continuous Sharing:** 2-way clipboard (with Windows `CF_DIB` fallback & exponential reconnect), Drag & Drop, and unlocked `FUSEServer` (`F_BARRIERFSYNC`) + automatic `VirtioFsSvc` recovery after sleep/resume (`Z:\MacShare`).
- **APFS CoW Storage Clarity & Auto-Compact:** `Storage` and `Snapshots` clearly separate real freed space (`Frees <size>`) from allocated CoW totals, with an opt-in **Auto-compact disk on shut down** toggle (`AutoCompactOnStop`).

### 3. 47 MCP Tools & Deep AI Agent Optimization
- **1-Call Batch Macros (`input_actions`):** Chain clicks, typing, `paste`, keys, `wait_ms`, `wait_screen` (`changed`/`stable` with `waitTimeouts` reporting), and optional end-of-batch resized JPEG `screenshot` + `changedRegion` in one round-trip (`53,737 / 64,000 B` wire schema).
- **Fast Vision & Streaming:** Direct `CGImage` → JPEG encoding (`7.4×` faster), zero-decode pass-through, `32×32` `FrameDiffBox` dirty-rect diffing, `OCRFrameCache`, long-poll `vm_logs`, `osmates://{vm}/screen` subscriptions, and live `vm_metrics`.
- **Upgraded Rust Guest Agent:** Batched Windows UIA `TreeScope_Children` (`62 ms` warm), 64 KiB `BufReader` RPC, staged atomic `file/commit` returning SHA-256 `digest` directly, and open handle caching to cut Defender scan overhead.

### 4. Dynamic CPU, RAM, GPU & Clean Windows 11 Tooling
- **Adaptive Idle CPU & Power:** Drops `.latencyCritical`, relaxes `TimerWake` (`4 ms → 32–250 ms`), and lowers vCPUs to `QOS_CLASS_UTILITY` when hidden and idle, restoring full speed instantly on input, audio, or agent lease.
- **Two-Stage Dynamic RAM & GPU Trim:** `VirtioBalloon` + `HostMemoryReclaimer` reclaim `25%` at 15s and `50%` at 30s deep idle (with `DEFLATE_ON_OOM` + instant active restore), trim GPU pool mappings, cut NVMe bounce buffers (`~96 MiB`/VM), and enable `F_NOCACHE` disk I/O.
- **Safe Windows 11 ARM64 Debloater:** [`scripts/windows/clean-win11-arm.ps1`](scripts/windows/clean-win11-arm.ps1) (pure ASCII, BOM-free) removes bloat & hibernation across all user hives while preserving **Windows Defender, WebView2, .NET, and Safe Exam Browser (SEB)**; plus [`scripts/windows/autounattend-clean-arm64.xml`](scripts/windows/autounattend-clean-arm64.xml).

---

## Local Build, Install & `.dmg` Packaging (Apple Silicon)

GON VM builds cleanly with local ad-hoc signing (`Configs/LocalFork.xcconfig`, `OSMatesWorker/OSMatesWorkerLocal.entitlements`), incremental SwiftPM bundling, and native `hdiutil` `.dmg` packaging — no paid Apple Developer certificate required.

**Requirements:** Apple Silicon Mac, macOS 26.4+ (macOS 27 recommended), Xcode 27.1+, [rustup](https://rustup.rs), Homebrew.  
*(When Xcode's `MetalToolchain` is absent, `scripts/build/bootstrap-local-frameworks.sh` stages prebuilt open-source renderer dylibs; if `MetalToolchain` is installed, you can build them from source via `make libtpms virgl dxmt`.)*

```sh
git clone https://github.com/GonHunterNgh/GonVM.git
cd GonVM

# 1. Install native build dependencies
brew install autoconf automake libtool meson ninja cmake pkgconf llvm spirv-llvm-translator spirv-tools

# 2. Bootstrap local XCFrameworks (libtpms + CVirgl + renderer dylibs)
sh scripts/build/bootstrap-local-frameworks.sh

# 3. Build & install /Applications/GON VM.app (Release SwiftPM bundle + ad-hoc signing + LaunchAgent)
make local-install

# 3b. Fast worker-only rebuild & install (when only Swift/worker code changed)
make local-fast

# 4. Package a distributable .dmg (.build/dmg/GonVM-<version>-arm64.dmg) using native hdiutil
make local-dmg
# Or build + package in one step:
sh scripts/build/make-dmg.sh --build

# 5. Connect AI agents directly (avoid proxy wrappers so permanent Team-ID grants stick)
# MCP command: /Applications/GON VM.app/Contents/Helpers/osmates mcp
```

---

> **Note on internal identifiers:** Internal Swift package targets (`OSMatesCore`, `OSMatesKit`), CLI command names, shared defaults suite (`com.osmates.OSMates`), and MCP URIs are preserved to maintain clean upstream mergeability (`upstream/main`) and drop-in MCP client compatibility.

## Documentation

- [`README.vi.md`](README.vi.md) — Tài liệu & so sánh đầy đủ bằng Tiếng Việt.
- [`AUDIT_NOTES.md`](AUDIT_NOTES.md) — Deep codebase audit and upstream critique.
- [`PLAN.md`](PLAN.md) — Architecture & optimization roadmap.
- [`reports/benchmark-fork.md`](reports/benchmark-fork.md) — Measured Apple M5 benchmarks and verification matrix.
- [`docs/architecture.md`](docs/architecture.md) — Core hypervisor, XPC, and guest agent architecture.
- [`docs/threat-model.md`](docs/threat-model.md) — Trust boundaries and sandboxing limits.
- Upstream engine notes: [Why OSMates](https://osmates.com/docs/why-osmates) and [Upstream Q&A](https://github.com/osmates/osmates/discussions/categories/q-a) (open GON VM issues in [GonHunterNgh/GonVM](https://github.com/GonHunterNgh/GonVM/issues)).

---

## Credits, Trademarks & License

- **Upstream Engine:** Built upon the open-source [OSMates](https://github.com/osmates/osmates) project (`Copyright (c) 2026 TablePro`), distributed under the [MIT License](LICENSE).
- **GON VM Modifications:** `Copyright (c) 2026 Nguyen Thoai (GonHunterNgh)`, also licensed under the [MIT License](LICENSE).
- **Trademarks:** GON VM is an independent fork and is not the official OSMates app. See [TRADEMARKS.md](TRADEMARKS.md) for TablePro's trademark policy and [ThirdParty/README.md](ThirdParty/README.md#licenses-and-notices) for third-party open-source notices.
- Microsoft and Windows are trademarks of the Microsoft group of companies. Mac, macOS, and Apple Silicon are trademarks of Apple Inc. Linux® is the registered trademark of Linus Torvalds.
