<p align="center">
  <img src=".github/images/gonvm-icon.svg" width="88" height="88" alt="GonVM icon">
</p>

<h1 align="center">GonVM</h1>

<p align="center">
  <strong>AI-Native, Low-Overhead Virtual Machine Debug Studio for Apple Silicon</strong>
</p>

<p align="center">
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-10B981.svg" alt="MIT License"></a>
  <img src="https://img.shields.io/badge/Platform-Apple%20Silicon%20(macOS%2026.4%2B)-0F172A.svg" alt="Apple Silicon macOS">
  <img src="https://img.shields.io/badge/Core-Swift%206.4%20%2B%20Rust-F05138.svg" alt="Swift 6.4 and Rust">
  <img src="https://img.shields.io/badge/Protocol-MCP%20Real--Time-38BDF8.svg" alt="MCP Real-Time">
</p>

> **Independent Fork Notice:** **GonVM** is an independent open-source derivative built from the [OSMates](https://github.com/osmates/osmates) virtualization engine under the [MIT License](LICENSE). It is **not** the official OSMates application and is not affiliated with or endorsed by TablePro.

Run Windows 11 ARM64, Linux, and macOS virtual machines natively on Apple Silicon — tuned specifically for **uninterrupted AI agent debugging**, **minimal host RAM/GPU overhead**, and **sub-2 ms real-time screen & telemetry streaming over MCP**.

---

## Why GonVM? (Enhancements Over Upstream)

### 1. View-Only Shield (`⌘⇧C` Explicit Takeover)
- Defaults to **explicit takeover** (`TakeoverPolicy.explicit`) instead of instant hijack.
- Accidental clicks, trackpad scrolls, or stray keystrokes inside the VM window **never pause an active AI agent run**.
- Press `⌘⇧C` (or click **Take Control**) when you intentionally want to intervene, with an optional **Auto-Resume Timer** countdown on the control banner.

### 2. Dual-Lane Agent Control & Edge-to-Edge Fullscreen
- Splits agent operations into `ControlLane.background` (`vm_exec` non-desktop, `vm_push`, `vm_write_file`) and `ControlLane.interactiveUI` (`input_actions`, `element_action`) so headless commands and file sync keep running even while the interactive UI lane is paused.
- Fixes the pause-gate race condition around `element_action`.
- Pure edge-to-edge fullscreen by default (`FullScreenToolbarPreference` and `FullScreenBannerPreference` default to `false`).

### 3. Apple Silicon RAM, GPU & Disk Optimization
- **`PerformanceProfile.debugLight`:** Caps Virgl/GPU budgets to **`512 MiB`** resource/mapped memory and **`16`** contexts (down from `1–8 GiB` / `64` contexts).
- **Occlusion-Aware Display Pacing:** `ScanoutView` automatically pauses its `CADisplayLink` when the VM window is occluded or miniaturized, and lowers `preferredFrameRateRange` when unfocused.
- **Linux Virtio Memory Ballooning:** Attaches `VZVirtioTraditionalMemoryBalloonDeviceConfiguration` and responds to macOS `DispatchSourceMemoryPressure` events via `MemoryBalloonController`.
- **Disk & Snapshot Hygiene:** Opt-in automatic shutdown compaction (`autoCompactOnStop: true`, `DiskCompactionPolicy` threshold `50,000` fragmented blocks) and `autoSnapshotForAgents: false` opt-out for fast-dev VMs.

### 4. Real-Time MCP Streaming, Dirty-Rect Vision & Live Guest Metrics
- **Long-Poll Incremental Logs:** `vm_logs` supports `offset` + `wait_seconds` (`0...30`) and returns `nextOffset` for low-latency log tailing without blind polling.
- **Debounced Screen Subscriptions:** Subscribe to `osmates://{vm}/screen` (`250 ms` debounce) with `notifications/resources/updated` push notifications.
- **Fast Vision Pipeline:** Direct `CGImage` → JPEG encoding (eliminating PNG roundtrips), `32×32` `FrameDiffBox` dirty-rect detection exposed as `changedRegion` on `screen_wait`, crop-before-OCR with coordinate remapping, and a bounded LRU `OCRFrameCache`.
- **Cross-Platform Live Metrics (`vm_metrics`):** Rust guest agent `metrics/read` RPC streams live CPU %, RAM, root disk usage, and top 10 processes on macOS, Linux, and Windows guests.

### 5. Atomic Staged File Transfers & Trusted Folders
- Windows guest agent opens files with `FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE` to eliminate transient `os error 32` sharing violations under Windows Defender/Search Indexer.
- Single-writer multi-chunk uploads stage to `.<name>.osmates-part` (`O_CREAT | O_EXCL` / `O_NOFOLLOW` on Unix, with `fchmod` on the open descriptor) and swap atomically via `file/commit` (providing atomic rename visibility without claiming fsync crash-durability; concurrent uploads to the same destination path are not serialized; preserves existing Unix permissions and ownership when `mode`/`owner` are omitted and falls back to direct writes on legacy v0.2.0 guests).
- `TrustedWorkspaceFolders` (`OSMATES_TRUSTED_FOLDERS` env var or `TrustedTransferFolders` preference) skips per-folder prompts on machines that already hold `.hostTransfer` permission while rejecting paths that overlap OSMates-protected folders (`library.protectedFolders`, such as SSH keys, Keychains, and app data — not arbitrary non-overlapping OS paths like `/etc`).

---

## Measured Apple M5 Benchmarks

Measured on **Apple M5 · 24 GiB Unified Memory · macOS 27.2.1 · Swift 6.4.2 (`release`)** via [`scripts/test/benchmark-fork.sh`](scripts/test/benchmark-fork.sh). Full verification matrix in [`reports/benchmark-fork.md`](reports/benchmark-fork.md).

| Benchmark | Upstream / Baseline | GonVM | Improvement |
|---|---:|---:|---|
| **Screenshot Encode** (`2560×1440`, 20 iters) | `23.52 ms` (PNG roundtrip → JPEG) | **`3.19 ms`** (Direct `CGImage` → JPEG) | **`7.37×` faster** (identical `60,354` B) |
| **`FrameDiffBox` Dirty-Rect Scan** (`3416×1972` BGRA, ~26.9 MiB/frame) | Full-frame OCR / upload | **`1.11 ms`** (`160×96@(800,384)`, `0.228%` screen) | Sub-2 ms change localization |
| **`OCRFrameCache` Bounded LRU Hit** (10,000 lookups, cap 16) | Full Vision OCR pass | **`0.020 µs`** (`20 ns`, `10000/10000` hits) | Instant repeated `screen_text` |
| **Host Filesystem Staged Write + `os.replace` Micro-Benchmark** (`16 MiB` / `32 × 512 KiB`; SHA-256 verified post-timer) | Direct overwrite (partial-file risk) | **`5.32 ms`** (`3,009.4 MiB/s`) | Atomic rename visibility |

---

## Local Build & Verification (Apple Silicon)

GonVM includes local ad-hoc signing (`Configs/LocalFork.xcconfig`, `OSMatesWorker/OSMatesWorkerLocal.entitlements`) and framework bootstrapping so you can build, test, and benchmark locally without a paid Developer ID certificate.

**Requirements:** Apple Silicon Mac, macOS 26.4+ (macOS 27 recommended), Xcode 27.1+, [rustup](https://rustup.rs), Homebrew.  
*(When Xcode's `MetalToolchain` component is absent, `scripts/build/bootstrap-local-frameworks.sh` requires `/Applications/OSMates.app` installed once on the host Mac so it can package the prebuilt open-source renderer dylibs; if `MetalToolchain` is installed, you can alternatively build native dependencies directly from source via `make libtpms virgl dxmt`.)*

```sh
git clone https://github.com/GonHunterNgh/GonVM.git
cd GonVM

# 1. Install native build dependencies
brew install autoconf automake libtool meson ninja cmake pkgconf llvm spirv-llvm-translator spirv-tools

# 2. Bootstrap local XCFrameworks (libtpms + CVirgl + renderer dylibs)
sh scripts/build/bootstrap-local-frameworks.sh

# 3a. Full GUI app + worker ad-hoc build (run from an interactive macOS Terminal)
sh scripts/build/local-dev-build.sh

# 3b. CLI-only + 3-platform Rust guest agents (for headless terminals without xcodebuild)
sh scripts/build/local-dev-build.sh --headless-cli

# 4. Build 3-platform Rust guest agents standalone (macOS .pkg, Linux musl, Windows ARM64)
bash scripts/build/build-guest-agent.sh .build/agent

# 5. Run unit tests & M5 micro-benchmarks
swift test --package-path Packages/OSMatesKit --filter RepositoryChecks
(cd osmates-agent && cargo test --locked)
sh scripts/test/benchmark-fork.sh
```

> **Note on internal identifiers:** Internal Swift package targets (`OSMatesCore`, `OSMatesKit`), CLI command names, and MCP URIs are intentionally preserved to maintain clean upstream mergeability (`upstream/main`) and drop-in MCP client compatibility.

---

## Documentation

- [`AUDIT_NOTES.md`](AUDIT_NOTES.md) — Deep codebase audit and upstream critique.
- [`PLAN.md`](PLAN.md) — 14-task architecture & optimization plan.
- [`reports/benchmark-fork.md`](reports/benchmark-fork.md) — Real M5 benchmark numbers and full verification matrix.
- [`reports/opencode_tester_log.md`](reports/opencode_tester_log.md) — Independent OpenCode QA verification log.
- [`docs/architecture.md`](docs/architecture.md) — Core hypervisor, XPC, and guest agent architecture.
- [`docs/threat-model.md`](docs/threat-model.md) — Trust boundaries and sandboxing limits.
- Upstream engine notes: [Why OSMates](https://osmates.com/docs/why-osmates) and [Upstream Q&A](https://github.com/osmates/osmates/discussions/categories/q-a) (open GonVM-specific issues in [GonHunterNgh/GonVM](https://github.com/GonHunterNgh/GonVM/issues)).

---

## Credits, Trademarks & License

- **Upstream Engine:** Built upon the open-source [OSMates](https://github.com/osmates/osmates) project (`Copyright (c) 2026 TablePro`), distributed under the [MIT License](LICENSE).
- **GonVM Modifications:** `Copyright (c) 2026 Nguyen Thoai (GonHunterNgh)`, also licensed under the [MIT License](LICENSE).
- **Trademarks:** GonVM is an independent fork and is not the official OSMates app. See [TRADEMARKS.md](TRADEMARKS.md) for TablePro's trademark policy and [ThirdParty/README.md](ThirdParty/README.md#licenses-and-notices) for third-party open-source notices.
- Microsoft and Windows are trademarks of the Microsoft group of companies. Mac, macOS, and Apple Silicon are trademarks of Apple Inc. Linux® is the registered trademark of Linus Torvalds.
