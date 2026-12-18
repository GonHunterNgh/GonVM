<p align="center">
  <img src=".github/images/gonvm-icon.svg" width="88" height="88" alt="GON VM icon">
</p>

<h1 align="center">GON VM</h1>

<p align="center">
  <strong>AI-Native, Stealth, Low-Overhead Virtual Machine Studio for Apple Silicon</strong>
</p>

<p align="center">
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-10B981.svg" alt="MIT License"></a>
  <img src="https://img.shields.io/badge/Platform-Apple%20Silicon%20(macOS%2026.4%2B)-0F172A.svg" alt="Apple Silicon macOS">
  <img src="https://img.shields.io/badge/Core-Swift%206.4%20%2B%20Rust-F05138.svg" alt="Swift 6.4 and Rust">
  <img src="https://img.shields.io/badge/MCP-47%20Tools-38BDF8.svg" alt="47 MCP Tools">
</p>

> **Independent Fork Notice:** **GON VM** (`GonVM`) is an independent open-source derivative built from the [OSMates](https://github.com/osmates/osmates) virtualization engine under the [MIT License](LICENSE). It is **not** the official OSMates application and is not affiliated with or endorsed by TablePro.

Run Windows 11 ARM64, Linux, and macOS virtual machines natively on Apple Silicon — tuned for **stealth background AI agent workflows**, **1-click Keychain sign-in**, **minimal idle CPU/RAM/GPU overhead**, and **fast real-time control across 47 MCP tools**.

---

## Key Features (Waves 1–3)

### 1. Stealth Mode, Focus Protection & Explicit Takeover (`⌘⇧C`)
- **True Stealth Background Start:** Agent-started VMs stay hidden as `.accessory` workers (no window pop-up, no Dock bounce, no focus stealing). Unattended windows open behind active apps via `orderBack` at `.normal` window level.
- **Reveal-on-Finish & View-Only Shield:** Defaults to `TakeoverPolicy.explicit` (`⌘⇧C` to take control) so accidental clicks, scrolls, or stray keystrokes inside the VM window never hijack an active agent run, and disables the legacy 30-second recent-input auto-pause under explicit takeover so calling an agent right after using the VM works immediately without asking to "Resume Agent". Includes an optional **Auto-Resume Timer** countdown (`Keep Control` button) and pure edge-to-edge fullscreen by default.
- **Dual-Lane Control:** Splits `ControlLane.background` (`vm_exec`, `vm_push`, `vm_write_file`) from `ControlLane.interactiveUI` (`input_actions`, `element_action`) so headless commands and file sync keep running while interactive UI is paused.

### 2. 1-Click Keychain Auto Sign-In & Windows UX Polish
- **1-Click Keychain Sign-In (`Machine > Sign In from Keychain`):** Enabled automatically once a running Windows or macOS guest agent connects. Delegates directly to `osmatesd`'s Keychain sign-in (with `gonvm.vm.password` fallback) with zero hardcoded passwords or secret exposure in the UI process.
- **Quick Windows Light/Dark Mode (`View > Windows Light Mode` / `Windows Dark Mode`):** Applies `AppsUseLightTheme` and `SystemUsesLightTheme` across loaded Windows user registry hives (`HKEY_USERS\S-1-5-21-*`) and refreshes Explorer cleanly via pure ASCII PowerShell.
- **HiDPI Retina (`View > Use Retina (2×)`) & Continuous Live Sharing:** Quick 2× scaling toggle for Windows/Linux guests plus hardened VirtioFS live shared folders (unlocked around blocking I/O with `F_BARRIERFSYNC` and safe FD cleanup).
- **APFS Copy-on-Write Storage Clarity:** `Machine Overview`, `Storage` settings, and `Snapshots` clearly highlight real unique freed space (`Frees <size>`) versus allocated file sizes so APFS CoW block overlap with `disk.img` is transparent at a glance.

### 3. 47 MCP Tools & Deep AI Agent Optimization
- **Multi-Step Batched `input_actions`:** Chain clicks, typing, `paste`, keys, `wait_ms`, `wait_screen` (`changed`/`stable` with `waitTimeouts` reporting), and optional end-of-batch resized JPEG `screenshot` + `changedRegion` in **one MCP round-trip** (`53,737 / 64,000 B` wire schema budget across 47 tools).
- **Fast Vision & Real-Time Streaming:** Direct `CGImage` → JPEG encoding (`7.37×` faster), `32×32` `FrameDiffBox` dirty-rect detection (`changedRegion` on `screen_wait`), crop-before-OCR + bounded LRU `OCRFrameCache`, long-poll incremental `vm_logs` (`offset` + `wait_seconds`), debounced `osmates://{vm}/screen` subscriptions, and cross-platform live `vm_metrics`.
- **Reliable Atomic File Transfers:** Windows `FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE` plus staged atomic `file/commit` and `TrustedWorkspaceFolders`.

### 4. Apple Silicon CPU, RAM, GPU & Disk Efficiency
- **Idle CPU & Power Relaxation:** `WorkerActivityTier` broadcasts hidden/occluded idle state (`com.osmates.worker.activityTierDidChange`) to downgrade `.latencyCritical`, relax `TimerWake` to `32–250 ms`, and lower vCPUs to `QOS_CLASS_UTILITY` with instant wake on input/audio/agent lease. Fixed the Windows resident UIA helper `0 ms` busy-spin (`~102%` host CPU bug).
- **Dynamic RAM Reclaim (`Settings > General` & `Machine Settings > Hardware`):**
  - **`Dynamic Windows RAM Reclaim (VirtIO Balloon)`** (`EnableWindowsMemoryBalloon`, opt-in default `false` on Windows; always on for Linux) + **`Aggressive Idle RAM Reclaim`** (`AggressiveIdleMemoryReclaim`, default `true`) for two-stage idle ballooning (`75%` at 15s, `50%` at 30s deep idle) with `HostMemoryReclaimer` cache trimming and instant active restore.
  - **`PerformanceProfile.debugLight` (`Light (30 Hz)`):** Caps Virgl/GPU budgets to `512 MiB` / `16` contexts and locks steady `30 Hz` refresh.
  - **`F_NOCACHE` NVMe Block Storage:** Prevents guest disk I/O from double-caching in macOS unified memory while preserving `F_FULLFSYNC` durability.
- **Disk Hygiene (`Storage` & `General` Settings):** **`Auto-compact disk on shut down`** (`AutoCompactOnStop`, default `false`) triggers safe background compaction on clean shut down once fragmented extents exceed `50,000`.

### 5. Safe Windows 11 ARM64 Cleaner & Unattended Setup
- [`scripts/windows/clean-win11-arm.ps1`](scripts/windows/clean-win11-arm.ps1): BOM-free pure ASCII debloater that disables hibernation, telemetry, Widgets, Copilot, Bing Start search, and consumer bloat across all `S-1-5-21-*` hives while keeping **Windows Defender, WebView2, .NET, and Safe Exam Browser (SEB)** intact.
- [`scripts/windows/autounattend-clean-arm64.xml`](scripts/windows/autounattend-clean-arm64.xml): Clean unattended Windows 11 ARM64 installation profile.

---

## GON VM vs. Major macOS Virtualization Platforms (Apple Silicon)

Honest side-by-side comparison across the main macOS Apple Silicon virtualization tools as of **Wave 3**:

| Capability | **GON VM** | **Parallels Desktop** | **VMware Fusion (Pro)** | **UTM (Apple VZ / QEMU)** | **OSMates (Upstream)** |
|---|---|---|---|---|---|
| **Price & License** | **Free, Open-Source (MIT)** | Paid subscription (~USD 100–150/yr; Pro tier for CLI/snapshots) | Free for personal use (closed-source, Broadcom) | Free, Open-Source | Commercial / partial source |
| **AI Control & Stealth Mode** | **Best-in-class** — 47 MCP tools, hidden `.accessory` boot (0 windows / 0 Dock), Keychain auto-login, `⌘⇧C` explicit takeover, 1-call batch macros, 62 ms Windows UIA | No native AI/MCP control (requires brittle AppleScript/VNC hacks) | No native AI/MCP control (`vmrun` CLI only) | No native AI/MCP control | MCP foundation, but lacks stealth default, Keychain login, explicit takeover, and hits a 9-min 100%-vCPU resident helper spin |
| **Windows 11 Idle Host CPU** | **~3.1% (`IDLEW = 0`)** stealth-idle on M5 | ~5–10% (very good) | ~10–25% (heavier background load) | ~8–15% (higher under QEMU) | ~50–202% (permanent `.latencyCritical`, 1 kHz fence poll, resident spin) |
| **Dynamic Guest RAM Reclaim** | **Strong** — VIRTIO 1.3 `VirtioBalloon` two-stage reclaim (`4,095 MiB` reclaimed on 8 GiB Win11 deep idle; default on Linux) | **Best** — proprietary Windows ARM balloon/memory driver | Moderate (holds allocated RAM longer) | Moderate (balloon on Linux VZ; QEMU heavier) | No `VirtioBalloon` on `OSMatesHypervisor` |
| **3D Graphics & Gaming (DirectX)** | Good (Direct3D 9–12 / Vulkan via VirtIO-GPU 3D + DXMT/ANGLE — smooth UI, browsers, dev, SEB) | **Best** — proprietary DirectX 11/12 driver tuned for AAA gaming & heavy CAD | Good (DX11 on Metal, slower updates than Parallels) | Basic (mostly 2D / limited 3D on Windows) | Same graphics stack, higher idle GPU memory overhead |
| **macOS Integration & Live Sharing** | Very good (`Apps-Only`, 2-way clipboard, Drag & Drop, self-healing `VirtioFsSvc` live shares, Pure Fullscreen, 1-click Keychain login, Light/Dark switch) | **Best** — Coherence, Touch ID login, printer/Bluetooth/webcam polish | Good (Unity removed on newer Apple Silicon builds) | Basic (SPICE sharing/clipboard less resilient, no Coherence) | Solid base, but focus-stealing & manual share recovery issues |
| **Snapshots & Disk Efficiency** | **Instant APFS CoW** (`0 GiB` initial delta, daily auto-rotate keeping 5, disk compaction, CoW real-size clarity) | Fast, but snapshots restricted on Standard plan | Full snapshots, though `.vmwarevm` bundles bloat easily | Limited native snapshot workflow on Apple VZ | Same APFS base (GON VM fixes session snapshot `keep` cap) |
| **Physical USB Passthrough** | Limited on local ad-hoc builds (macOS requires Apple Developer `accessory-access.usb` entitlement) | **Best** (USB, SmartCard, Gamepad, Webcam) | **Strong** (USB + complex enterprise virtual networking / VLANs) | Moderate (good on QEMU, limited on VZ) | Available on Developer-ID signed builds |
| **Legacy x86_64 OS Emulation** | ARM64 native only (Windows 11 ARM runs x86/x64 apps via Microsoft Prism) | ARM64 + Prism (experimental x86 emulation is slow) | ARM64 + Prism | **Best** — full QEMU x86_64 emulation for legacy OSes | ARM64 native only |

> **Bottom line:** For **stealth AI agent automation, low-CPU/low-RAM Windows 11 ARM64 workflows (dev, SEB, office, testing), and zero subscription cost**, **GON VM** leads VMware Fusion, UTM, upstream OSMates, and Parallels in AI-native control and idle efficiency. **Parallels Desktop** still leads for **AAA 3D gaming and plug-and-play hardware/Coherence polish**, **VMware Fusion** leads for **enterprise VLAN networking and USB**, and **UTM** leads for **emulating legacy x86 operating systems**. *(For pure headless Linux containers/VMs without Windows GUI, OrbStack/Tart remain lightweight specialists.)*

---

## Measured Apple M5 Benchmarks

Measured on **Apple M5 · 24 GiB Unified Memory · macOS 27.2.1 · Swift 6.4.2 (`release`)** across live stealth `Windows 11 Pro 26H2 ARM64` (4 vCPU / 8 GiB RAM) runs and [`scripts/test/benchmark-fork.sh`](scripts/test/benchmark-fork.sh). Full verification matrix in [`reports/benchmark-fork.md`](reports/benchmark-fork.md).

### Live Stealth `Windows 11` Host Efficiency (Waves 1–3)

| Live Metric (`Windows 11` ARM64, 4 vCPU / 8 GiB) | Baseline (Upstream) | GON VM (Wave 3) | Improvement |
|---|---:|---:|---|
| **`OSMatesWorker` Stealth-Idle Host CPU** | `201.9%` | **`3.1%`** (`2.3–3.9%`, `IDLEW = 0`) | **`~65×` lower idle CPU** |
| **Two-Stage Deep-Idle RAM Reclaim (`VirtioBalloon`)** | `0 MiB` (8.1 GiB pinned) | **`4,095 MiB` (`4.0 GiB`)** reclaimed (`15s`: `2,047 MiB` → `30s`: `4,095 MiB`) | **50% guest RAM returned to macOS when idle** |
| **`virgl_render_server` Idle Footprint** | `487.2 MB` (20 procs) | **`1.15 MB`** (`0.0%` CPU) | Deep-idle GPU pool trim |
| **Graphics Unmapped Footprint (Active → Deep Idle)** | `41 MB` (42 regions) | **`1.05 MB`** (22 regions) | **`-96.8%`** GPU memory when hidden |
| **Windows Resident UIA Helper (+70s after `screen_elements`)** | `~102–179%` host CPU (`111.4s` spin for 9 min) | **`0.0625s`** guest CPU (event-driven deadline) | **`-99.94%`** (eliminated 9-min spin) |
| **Stealth Cold-Boot (`--no-window --wait agent`)** | — | **`27s`** (`+11s` silent Keychain sign-in) | Full-speed boot before idle downgrade |
| **Release Compiler Warnings & Automated Tests** | 6 warnings | **`0` warnings** across 6 Release targets · **2,467 Swift + 826 Rust tests PASS** | Zero-warning green build |

### Core Micro-Benchmarks

| Benchmark | Upstream / Baseline | GON VM | Improvement |
|---|---:|---:|---|
| **Screenshot Encode** (`2560×1440`, 20 iters) | `23.52 ms` (PNG roundtrip → JPEG) | **`3.19 ms`** (Direct `CGImage` → JPEG) | **`7.37×` faster** (`60,354` B identical) |
| **`FrameDiffBox` Dirty-Rect Scan** (`3416×1972` BGRA) | Full-frame OCR / upload | **`1.11 ms`** (`160×96@(800,384)`, `0.228%`) | Sub-2 ms change localization |
| **`OCRFrameCache` Bounded LRU Hit** (10,000 lookups) | Vision OCR pass (`80–250 ms`) | **`0.020 µs`** (`20 ns`, `10000/10000` hits) | Instant repeated `screen_text` |
| **Staged Atomic Write (`16 MiB`, SHA-256 verified)** | Direct overwrite (partial-file risk) | **`5.32 ms`** (`3,009.4 MiB/s`) | Atomic rename visibility |

---

## Local Build, Install & `.dmg` Packaging (Apple Silicon)

GON VM includes local ad-hoc signing (`Configs/LocalFork.xcconfig`, `OSMatesWorker/OSMatesWorkerLocal.entitlements`), incremental SwiftPM app bundling, and native `hdiutil` `.dmg` packaging — no paid Developer ID certificate required.

**Requirements:** Apple Silicon Mac, macOS 26.4+ (macOS 27 recommended), Xcode 27.1+, [rustup](https://rustup.rs), Homebrew.  
*(When Xcode's `MetalToolchain` component is absent, `scripts/build/bootstrap-local-frameworks.sh` packages the prebuilt open-source renderer dylibs from `/Applications/OSMates.app`; if `MetalToolchain` is installed, you can alternatively build native dependencies from source via `make libtpms virgl dxmt`.)*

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

# 5. Optional: headless CLI + 3-platform Rust guest agents, tests, and benchmarks
sh scripts/build/local-dev-build.sh --headless-cli
swift test --package-path Packages/OSMatesKit --filter RepositoryChecks
(cd osmates-agent && cargo test --locked)
sh scripts/test/benchmark-fork.sh
```

---

## Hướng dẫn nhanh (Tiếng Việt)

1. **Build và cài đặt `/Applications/GON VM.app` (local ad-hoc, không cần Apple Developer ID):**
   ```sh
   sh scripts/build/bootstrap-local-frameworks.sh
   make local-install
   ```
   Khi chỉ sửa code UI/worker, chạy `make local-fast` để build tăng dần nhanh hơn.

2. **Đóng gói file cài đặt `.dmg` (dùng sẵn `hdiutil` của macOS, tự xử lý đường dẫn có dấu cách):**
   ```sh
   make local-dmg
   # File xuất ra tại: .build/dmg/GonVM-<version>-arm64.dmg (kèm symlink /Applications)
   ```

3. **Đăng nhập tự động 1-click bằng Keychain & Stealth Mode:**
   - Lưu mật khẩu VM vào macOS Keychain (service `gonvm.vm.password` hoặc qua `osmates vm password`). Khi VM chạy và guest agent đã kết nối, bấm **Machine > Sign In from Keychain** để tự động điền mật khẩu vào màn hình khóa mà không lộ secret trên UI.
   - VM do AI agent khởi chạy mặc định ở **Stealth Mode** (ẩn dưới nền, không giật cửa sổ hay Dock). Nhấn `⌘⇧C` (**Explicit Take Control**) khi muốn chủ động chiếm quyền điều khiển.

4. **Chuyển nhanh Windows Light/Dark Mode & tối ưu RAM/Disk:**
   - Trong cửa sổ Windows đang chạy, chọn **View > Windows Light Mode** hoặc **Windows Dark Mode** (tự cập nhật registry user `S-1-5-21-*` và làm mới Explorer).
   - Bật/tắt **Dynamic Windows RAM Reclaim (VirtIO Balloon)**, **Aggressive Idle RAM Reclaim**, và **Auto-compact disk on shut down** trong **Settings > General** hoặc **Machine Settings > Hardware / Storage**.
   - Với máy ảo Windows 11 ARM64 mới cài, chạy script dọn bloatware an toàn (giữ nguyên Defender, WebView2, .NET và SEB) bằng PowerShell Administrator trong guest:
     ```powershell
     powershell -ExecutionPolicy Bypass -File .\clean-win11-arm.ps1
     ```

5. **Kết nối AI Agent qua 47 MCP tools:**
   - Trỏ trực tiếp client MCP (Antigravity, Claude Code, Codex, Cursor, OpenCode) tới `/Applications/GON VM.app/Contents/Helpers/osmates mcp` (không bọc qua proxy trung gian để giữ quyền duyệt vĩnh viễn `--for always` theo Team ID).
   - Ở chế độ mặc định **Explicit Take Control (`⌘⇧C`)**, click/lướt nhầm trong cửa sổ VM sẽ **không** dừng agent và rule tự-pause 30s sau input đã được tắt — gọi agent lúc nào cũng ăn liền không phải bấm *Resume Agent*.

6. **Tóm tắt so sánh với các ông lớn trên macOS Apple Silicon:**
   - **Hơn Parallels Desktop, VMware Fusion Pro, UTM & OSMates gốc:** dẫn đầu tuyệt đối về **AI Automation & Stealth Mode** (47 MCP tools, chạy ẩn 0 cửa sổ/0 Dock, Keychain login, `⌘⇧C`, UIA 62 ms, batch macro 1 lượt gọi), CPU idle chỉ **`~3.1%`** (`IDLEW = 0`), nhả tới **`4.0 GiB` RAM** khi idle sâu qua `VirtioBalloon`, APFS CoW snapshot tức thời, **miễn phí 100% (MIT)**.
   - **Thua ở các điểm đặc thù:** **Parallels** vẫn mạnh nhất cho game 3D DX12 nặng & Coherence/ngoại vi 1-click; **VMware Fusion / Parallels** có USB passthrough vật lý (bản build ad-hoc local thiếu Apple entitlement `accessory-access.usb`); **UTM** giả lập được OS x86_64 cổ qua QEMU.

---

> **Note on internal identifiers:** Internal Swift package targets (`OSMatesCore`, `OSMatesKit`), CLI command names, shared defaults suite (`com.osmates.OSMates`), and MCP URIs are preserved to maintain clean upstream mergeability (`upstream/main`) and drop-in MCP client compatibility.

## Documentation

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
