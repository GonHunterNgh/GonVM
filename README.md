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
- **Reveal-on-Finish & View-Only Shield:** Defaults to `TakeoverPolicy.explicit` (`⌘⇧C` to take control) so accidental clicks, scrolls, or stray keystrokes inside the VM window never hijack an active agent run. Includes an optional **Auto-Resume Timer** countdown (`Keep Control` button) and pure edge-to-edge fullscreen by default.
- **Dual-Lane Control:** Splits `ControlLane.background` (`vm_exec`, `vm_push`, `vm_write_file`) from `ControlLane.interactiveUI` (`input_actions`, `element_action`) so headless commands and file sync keep running while interactive UI is paused.

### 2. 1-Click Keychain Auto Sign-In & Windows UX Polish
- **1-Click Keychain Sign-In (`Machine > Sign In from Keychain`):** Enabled automatically once a running Windows, Linux, or macOS guest agent connects. Delegates directly to `osmatesd`'s Keychain sign-in (with `gonvm.vm.password` fallback) with zero hardcoded passwords or secret exposure in the UI process.
- **Quick Windows Light/Dark Mode (`View > Windows Light Mode` / `Windows Dark Mode`):** Applies `AppsUseLightTheme` and `SystemUsesLightTheme` across loaded Windows user registry hives (`HKEY_USERS\S-1-5-21-*`) and refreshes Explorer cleanly via pure ASCII PowerShell.
- **HiDPI Retina (`View > Use Retina (2×)`) & Continuous Live Sharing:** Quick 2× scaling toggle for Windows/Linux guests plus hardened VirtioFS live shared folders (unlocked around blocking I/O with `F_BARRIERFSYNC` and safe FD cleanup).
- **APFS Copy-on-Write Storage Clarity:** `Machine Overview`, `Storage` settings, and `Snapshots` clearly highlight real unique freed space (`Frees <size>`) versus logical file sizes so APFS CoW block overlap with `disk.img` is transparent at a glance.

### 3. 47 MCP Tools & Deep AI Agent Optimization
- **Multi-Step Batched `input_actions`:** Chain clicks, typing, keys, waits, and optional end-of-batch resized JPEG + dirty-rect capture in fewer round-trips.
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

## Measured Apple M5 Benchmarks

Measured on **Apple M5 · 24 GiB Unified Memory · macOS 27.2.1 · Swift 6.4.2 (`release`)** via [`scripts/test/benchmark-fork.sh`](scripts/test/benchmark-fork.sh). Full verification matrix in [`reports/benchmark-fork.md`](reports/benchmark-fork.md).

| Benchmark | Upstream / Baseline | GON VM | Improvement |
|---|---:|---:|---|
| **Screenshot Encode** (`2560×1440`, 20 iters) | `23.52 ms` (PNG roundtrip → JPEG) | **`3.19 ms`** (Direct `CGImage` → JPEG) | **`7.37×` faster** (`60,354` B identical) |
| **`FrameDiffBox` Dirty-Rect Scan** (`3416×1972` BGRA) | Full-frame OCR / upload | **`1.11 ms`** (`160×96@(800,384)`, `0.228%`) | Sub-2 ms change localization |
| **`OCRFrameCache` Bounded LRU Hit** (10,000 lookups) | Vision OCR pass (`80–250 ms`) | **`0.020 µs`** (`20 ns`, `10000/10000` hits) | Instant repeated `screen_text` |
| **Staged Atomic Write (`16 MiB`, SHA-256 verified)** | Direct overwrite (partial-file risk) | **`5.32 ms`** (`3,009.4 MiB/s`) | Atomic rename visibility |
| **Windows Resident Helper Holding UIA Refs** | `~102%` host CPU (`0 ms` spin for 9 min) | **Near-0% idle spin** (event-driven deadline) | Eliminated idle vCPU saturation |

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
   - Trỏ trực tiếp client MCP (Antigravity, Claude Code, Codex, Cursor, OpenCode) tới `/Applications/GON VM.app/Contents/Helpers/osmates mcp serve` (không bọc qua proxy trung gian để giữ quyền duyệt ổn định).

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
