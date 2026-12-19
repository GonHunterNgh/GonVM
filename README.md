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

Run **Windows 11 ARM64**, **Linux**, and **macOS** virtual machines natively on Apple Silicon — designed for quiet background efficiency, invisible AI-agent automation over MCP, and full local control with no yearly subscription.

---

## At a Glance

| **~3.1% Idle CPU** | **Up to 4 GB RAM Reclaimed** | **100% Stealth Execution** | **Free · MIT License** |
|---|---|---|---|
| Windows 11 idles in the background at **`~3.1%` host CPU** with `0` idle wakeups/s — keeping your Mac cool and battery intact. | An 8 GB Windows 11 VM automatically returns up to **4 GB RAM** to macOS after 30s idle (with VirtIO Balloon enabled) and restores it instantly on wake. | AI agents boot, sign in via macOS Keychain, and operate Windows invisibly — **0 windows, 0 Dock bounce, 0 focus stealing**. | Full snapshot, CLI, and MCP toolset at $0/year, with ad-hoc local builds requiring no paid Apple Developer certificate. |

---

## Live Execution Lifecycle & Measured Performance

Real measurements captured on **Apple M5 · 24 GB Unified Memory** running **Windows 11 Pro 26H2 ARM64** (4 vCPU / 8 GB RAM, Metal 3D enabled):

| Session Stage | What Happens Under the Hood | Measured Result |
|---|---|---|
| **1. Stealth Cold Boot** | Starts as a hidden `.accessory` worker at full P-core speed until the guest agent connects (no window, no Dock icon, no focus steal). | **`27s`** cold boot to guest-agent ready |
| **2. Automatic Keychain Sign-In** | Signs into Windows directly using macOS Keychain (`gonvm.vm.password`) with zero plaintext passwords in prompts or config. | **`11s`** verified desktop sign-in |
| **3. Active Control & AI Vision** | Direct `CGImage` → JPEG screenshots, batched Windows UIA (`TreeScope_Children`), and 1-call multi-step `input_actions` macros (`wait_ms`, `wait_screen`, `paste`, `screenshot`). Accidental clicks/scrolls in the VM window never pause an agent (`⌘⇧C` Explicit Take Control). | **`3.2 ms`** screenshot encode · **`62 ms`** warm UI tree · **`~0%`** post-inspection idle spin |
| **4. Adaptive Background Idle (15s)** | When hidden with no active lease or audio, drops `.latencyCritical`, relaxes timer wakeups (`32–250 ms`), lowers vCPU QoS, and begins Stage 1 memory reclamation (`75%` target). | **`2.0 GB` RAM** returned to macOS · CPU drops to **`~3.1%`** (`IDLEW = 0`) |
| **5. Deep Idle (30s)** | Stage 2 reclamation (`50%` target when `VirtIO Balloon` + `virtio-win` driver are enabled) plus aggressive GPU pool unmapping. Active window focus or agent calls immediately restore 100% CPU & RAM. | **`4.0 GB` RAM** returned (`4,095 MiB`) · GPU render server **`~1.2 MB`** (`-96.8%` graphics unmapped) |
| **6. Clean Shutdown & Snapshots** | Clean ACPI shutdown; instant APFS Copy-on-Write snapshots (`0 GB` initial disk delta), automatic daily rotation keeping 5 snapshots, and optional auto-compaction on shut down. | **`12–14s`** clean ACPI shutdown |

*Note: Figures reflect real measurements on a local Apple M5 test machine running Windows 11 Pro 26H2 ARM64; actual timings vary by hardware, macOS/Windows build, and active guest workload.*

<details>
<summary><strong>Engineering Telemetry &amp; Micro-Benchmarks (3,293 automated tests · 0 compiler warnings)</strong></summary>

Measured with [`scripts/test/benchmark-fork.sh`](scripts/test/benchmark-fork.sh) (`Swift 6.4.2 release`). Detailed report in [`reports/benchmark-fork.md`](reports/benchmark-fork.md).

- **Deep-idle RAM & GPU telemetry:** `Idle memory reclaim settled (deepIdle, target 4096 MiB): inflatedPages=1048576, reclaimedHostPages=262092, reclaimedMiB=4095`; unmapped graphics memory `41 MB → 1.05 MB` (`-96.8%`); `virgl_render_server` `1,184 KB`; daemon `18 MB`; resident UIA helper `+70s` idle CPU `0.0625s`.
- **Direct Screenshot Encode (`2560×1440`, 20 iters):** **`3.19 ms`** (`60,354 B` JPEG, vs `23.52 ms` PNG roundtrip).
- **Dirty-Rect Localization (`FrameDiffBox`, `3416×1972` BGRA):** **`1.11 ms`** (`160×96@(800,384)`, `0.228%` changed area).
- **OCR Frame Cache (`OCRFrameCache`, 10,000 hits):** **`0.020 µs`** (`20 ns`) vs `80–250 ms` Vision OCR pass.
- **Staged Atomic File Write (`16 MiB`, SHA-256 verified):** **`5.32 ms`** (`3,009.4 MiB/s`) with `FILE_SHARE_READ | WRITE | DELETE` and per-transfer handle cache.
- **Automated Verification:** **0 compiler warnings** across all 6 Release targets; **2,467 / 2,467** Swift tests (235 suites), **826 / 826** Rust guest-agent tests, **216 / 216** schema checks, and `53,737 / 64,000 B` wire schema across 47 MCP tools.

</details>

---

## Comparison with Major macOS Virtualization Apps

An honest side-by-side comparison on **Apple Silicon**:

| Capability | **GON VM** | **OSMates (upstream v0.6.0)** | **Parallels Desktop** | **VMware Fusion (Pro)** | **UTM (Apple VZ / QEMU)** |
|---|---|---|---|---|---|
| **Price & License** | **Free, Open-Source (MIT)** | Free, Open-Source (MIT) | Subscription (~USD 100–150/yr; Pro tier for CLI/snapshots) | Free for personal use (closed-source) | Free, Open-Source |
| **Native AI Automation & Stealth Mode** | **Built-in** — 47 MCP tools, hidden `.accessory` boot (`27s`), Keychain login (`11s`), `⌘⇧C` explicit takeover (no 30s auto-pause), 1-call batch macros, `62 ms` UIA, `3.19 ms` JPEG | 47 MCP tools, opens visible window/Dock, accidental input pauses agent, `23.52 ms` PNG→JPEG roundtrip, no batch macros | No native AI/MCP control (requires AppleScript/VNC workarounds) | No native AI/MCP control (`vmrun` CLI only) | No native AI/MCP control |
| **Windows 11 Idle Host CPU** | **~3.1%** (`IDLEW = 0` in stealth idle) | Higher baseline (no idle `TimerWake` / vCPU QoS drop; prior UIA helper could spin 1 vCPU at `100%+`) | ~5–10% (very good) | ~10–25% (heavier background load) | ~8–15% (higher under QEMU) |
| **Dynamic Guest RAM Reclaim** | VIRTIO 1.3 `VirtioBalloon` two-stage reclaim (up to **4 GB** returned on 8 GB Win11 idle with `virtio-win` driver; on by default for Linux) + aggressive GPU trim (`-96.8%`) | Static guest RAM allocation (no `VirtioBalloon` / idle GPU trim) | **Strongest** — proprietary Windows ARM memory driver | Moderate (holds allocated RAM longer) | Moderate (Linux VZ balloon; QEMU heavier) |
| **3D Graphics & AAA Gaming** | Good (Direct3D 9–12 / Vulkan via VirtIO-GPU 3D + DXMT/ANGLE — smooth UI, browsers, dev, office) | Good (Direct3D 9–12 / Vulkan via VirtIO-GPU 3D + DXMT/ANGLE) | **Strongest** — proprietary DirectX 11/12 driver tuned for AAA games & heavy CAD | Good (DX11 on Metal) | Basic (mostly 2D / limited 3D on Windows) |
| **macOS Integration & Live Sharing** | `Apps-Only` windows, 2-way clipboard (`CF_DIB` + retry), Drag & Drop, self-healing `VirtioFsSvc` (`Z:\`), Pure Fullscreen, 1-click Keychain login, Light/Dark switch | `Apps-Only`, clipboard, Drag & Drop, `virtio-fs` shares (manual recovery on sleep), no Keychain login or Light/Dark menu | **Strongest** — Coherence, Touch ID login, printer/Bluetooth/webcam polish | Good (Unity removed on newer Apple Silicon builds) | Basic (SPICE sharing/clipboard less resilient, no Coherence) |
| **Snapshots & Disk Efficiency** | Instant **APFS CoW** (`0 GB` initial delta, daily auto-rotate keeping 5, opt-in auto-compact on stop, clear `Frees <size>` display) | APFS CoW snapshots (manual compaction only, no daily auto-rotate/size clarity) | Fast, but restricted on Standard tier | Full snapshots (`.vmwarevm` bundles can grow large) | Limited native snapshot support on Apple VZ |
| **Physical USB Passthrough** | Limited on local ad-hoc builds (macOS reserves `accessory-access.usb` for paid Apple Developer IDs) | Official signed builds only (`accessory-access.usb`) | **Strongest** (USB, SmartCard, Gamepad, Webcam) | **Strong** (USB + complex enterprise virtual VLANs) | Moderate (good on QEMU, limited on VZ) |
| **Legacy x86_64 OS Emulation** | ARM64 native (Windows 11 ARM runs x86/x64 apps via Microsoft Prism) | ARM64 native (Windows 11 ARM + Prism) | ARM64 + Prism (experimental x86 emulation is slow) | ARM64 + Prism | **Strongest** — full QEMU x86_64 emulation for older OSes |

> **Practical takeaway:** **GON VM** is built for **stealth AI workflows, quiet low-CPU / low-RAM Windows 11 ARM64 daily work (development, office, testing), fast APFS snapshots, and zero subscription lock-in**. Choose **Parallels Desktop** for **heavy AAA 3D gaming or turnkey Coherence/peripherals**, **VMware Fusion** for **USB passthrough & enterprise virtual VLANs**, and **UTM** when you need to **emulate legacy x86 operating systems**. *(For headless Linux containers without Windows GUI, OrbStack/Tart remain specialized tools.)*

---

## Core Capabilities

- **Stealth & Safe Co-Driving (`⌘⇧C`):** Agent-started VMs stay hidden as `.accessory` workers with zero focus stealing. `TakeoverPolicy.explicit` prevents accidental clicks/scrolls from pausing an active agent and disables the 30-second recent-input auto-pause trap so you can hand work back to an agent immediately. Dual-lane control keeps background commands (`vm_exec`, `vm_push`, `screen_capture`) running even while interactive UI is paused, with optional **Auto-Resume Agent** (`30s`/`60s`/`120s`).
- **1-Click Keychain Sign-In & Windows UX:** `Machine > Sign In from Keychain` signs into running Windows or macOS guests without exposing passwords; `View > Windows Light Mode / Dark Mode` switches Windows themes cleanly across `HKEY_USERS\S-1-5-21-*`; `View > Use Retina (2×)` toggles HiDPI scaling.
- **Continuous Self-Healing Sharing:** 2-way clipboard (including Windows `CF_DIB` fallback & exponential reconnect), Drag & Drop, and unlocked `FUSEServer` (`F_BARRIERFSYNC`) with automatic `VirtioFsSvc` recovery across sleep/resume.
- **47 MCP Tools & Fast Rust Guest Agent:** Multi-step `input_actions` batch macros (`wait_ms`, `wait_screen`, `paste`, `screenshot`, `changedRegion`, `waitTimeouts`), 64 KiB `BufReader` RPC, batched Windows UIA (`TreeScope_Children`), atomic `file/commit` returning SHA-256 directly, and open handle caching.
- **Adaptive Resource Management:** Two-stage `VirtioBalloon` + `HostMemoryReclaimer` (`Settings > General` & `Machine Settings > Hardware`), `PerformanceProfile` (`Standard` / `Light 30 Hz`), `F_NOCACHE` NVMe I/O, APFS CoW real-size clarity (`Frees <size>`), opt-in **Auto-compact disk on shut down**, and a pure-ASCII Windows 11 ARM64 cleaner ([`scripts/windows/clean-win11-arm.ps1`](scripts/windows/clean-win11-arm.ps1)) that removes consumer bloat while preserving Windows Defender, WebView2, and .NET.

---

## Requirements & Install (Apple Silicon)

- **Normal users (when downloading a `.dmg` from Releases):** You do **not** need Xcode, Rust, or Homebrew — only an Apple Silicon Mac on **macOS 26.4+**. *(Ad-hoc local `.dmg` builds are not notarized by Apple; if Gatekeeper warns on first launch, run `xattr -dr com.apple.quarantine "/Applications/GON VM.app"` or allow it in System Settings → Privacy & Security.)*
- **Building from source (`make local-install`):** Requires **Xcode 27.1+**, [rustup](https://rustup.rs), and Homebrew. Builds locally with ad-hoc signing (`Configs/LocalFork.xcconfig`) — no paid Apple Developer certificate required.

> **Why macOS 26.4+?** GON VM relies on Apple APIs and entitlements introduced in macOS 26.x: native third-party `arm64e` Enhanced Security entitlements (`26.4`), Metal `MTLDevice.supportsPlacementSparse` for Windows 3D tiled resources (`26.4`), and SwiftUI `visibilityPriority` (`26.1`). Four newer APIs (`AccessoryAccess` USB passthrough, Linux 3D/video decode on Apple VZ, Linux Secure Boot on VZ, and unattended macOS setup) require **macOS 27** and are gated behind `@available` checks so macOS 26.4+ still runs cleanly ([`docs/adr/0221-current-and-previous-macos.md`](docs/adr/0221-current-and-previous-macos.md)).

```sh
git clone https://github.com/GonHunterNgh/GonVM.git
cd GonVM

# 1. Install native build dependencies
brew install autoconf automake libtool meson ninja cmake pkgconf llvm spirv-llvm-translator spirv-tools

# 2. Bootstrap local XCFrameworks
sh scripts/build/bootstrap-local-frameworks.sh

# 3. Build & install /Applications/GON VM.app (Release bundle + ad-hoc signing + LaunchAgent + ~/.local/bin/gonvm)
make local-install

# 3b. Fast incremental rebuild & install (Swift/worker edits only)
make local-fast

# 4. Package a distributable .dmg (.build/dmg/GonVM-<version>-arm64.dmg) via native hdiutil
make local-dmg
# Or build + package in one command:
sh scripts/build/make-dmg.sh --build
```

### Connecting AI Agents (MCP)
Point your MCP client (Antigravity, Claude Code, Codex, Cursor, OpenCode) directly to the bundled CLI (avoid wrapping behind an ad-hoc proxy so permanent Team-ID grants stick):
```sh
/Applications/GON VM.app/Contents/Helpers/osmates mcp
```
*(Or via the installed symlink `~/.local/bin/gonvm mcp`.)*

---

## Documentation & License

- [`README.vi.md`](README.vi.md) — Tài liệu đầy đủ bằng Tiếng Việt.
- [`docs/architecture.md`](docs/architecture.md) · [`docs/threat-model.md`](docs/threat-model.md) · [`reports/benchmark-fork.md`](reports/benchmark-fork.md)
- **License:** Distributed under the [MIT License](LICENSE). Includes third-party open-source notices in [`ThirdParty/README.md`](ThirdParty/README.md#licenses-and-notices).
- Microsoft and Windows are trademarks of the Microsoft group of companies. Mac, macOS, and Apple Silicon are trademarks of Apple Inc. Linux® is the registered trademark of Linus Torvalds.
