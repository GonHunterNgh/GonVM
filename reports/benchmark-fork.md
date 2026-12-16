# OSMates Fork — Apple Silicon M5 Benchmark & Verification Report

**Date:** 2026-12-15  
**Branch:** `develop` (forked from `osmates/osmates` v0.6.0, MIT License)  
**Host:** Apple M5 · 24 GiB Unified Memory · macOS 27.2.1 · Xcode 27.2 / Swift 6.4.2  
**Benchmark Script:** `sh scripts/test/benchmark-fork.sh`

---

## 1. Real Measured Micro-Benchmarks (Apple M5, Release Build)

| Benchmark | Baseline / Reference | Fork Result | Delta / Impact |
|---|---:|---:|---|
| **Screenshot Encode** (`2560×1440`, 20 iters) | `23.52 ms` (PNG roundtrip → JPEG) | **`3.19 ms`** (Direct `CGImage` → JPEG) | **`7.37×` faster**, identical `60,354` B output |
| **`FrameDiffBox` Dirty-Rect Scan** (`3416×1972` BGRA, ~26.9 MiB/frame, 32×32 tiles) | Full-frame OCR / full-frame upload | **`1.11 ms`** (`160×96@(800,384)`, `0.228%` of screen) | Sub-2 ms change localization for `screen_wait` + cropped OCR |
| **`OCRFrameCache` Bounded LRU Hit** (10,000 lookups, cap 16) | Vision OCR pass (~80–250 ms) | **`0.020 µs`** (`20 ns`, `10000/10000` hits) | Near-zero latency on repeated `screen_text` for same `FrameID` |
| **Host Filesystem Staged Write + `os.replace` Micro-Benchmark** (`16 MiB` in `32 × 512 KiB` chunks; SHA-256 verified post-timer) | Direct overwrite (risk of partial files / Windows `os error 32`) | **`5.32 ms`** (`3,009.4 MiB/s`) | Atomic rename visibility on host APFS |

Raw output from `scripts/test/benchmark-fork.sh`:
```text
Host: Apple M5 | RAM: 24 GiB | macOS 27.2.1
BENCH_SCREENSHOT_PNG_ROUNDTRIP_MS=23.52
BENCH_SCREENSHOT_DIRECT_JPEG_MS=3.19
BENCH_SCREENSHOT_SPEEDUP=7.37x
BENCH_SCREENSHOT_BYTES=60354 (roundtrip=60354)
BENCH_FRAMEDIFF_3416x1972_MS=1.11
BENCH_FRAMEDIFF_REGION=160x96@(800,384) (0.228% of screen)
BENCH_OCR_CACHE_HIT_US=0.020 (hits=10000/10000)
BENCH_STAGED_ATOMIC_16MIB_MS=5.32 (3009.4 MiB/s, sha256_verified=true)
```

---

## 2. RAM, GPU & Disk Footprint Architecture Improvements

| Area | Upstream Default | Fork Optimization |
|---|---|---|
| **GPU Resource Budget** (`GPULimits.forProfile`) | `1–8 GiB` resource/mapped, `64` contexts | `PerformanceProfile.debugLight` caps **`512 MiB`** resource/mapped & **`16`** contexts |
| **Display Refresh Loop** (`ScanoutView`) | `CADisplayLink` ticks continuously while occluded/minimized | Pauses `CADisplayLink` on window occlusion/miniaturization; lowers `preferredFrameRateRange` when unfocused |
| **Linux Guest Memory Reclaim** (`MemoryBalloonController`) | Static guest RAM allocation | Attaches `VZVirtioTraditionalMemoryBalloonDeviceConfiguration` + reacts to macOS `DispatchSourceMemoryPressure` |
| **Disk Image Compaction** (`DiskCompactionPolicy`) | Manual compaction only | Opt-in auto-compact (`autoCompactOnStop: true`) on clean shutdown once fragmented blocks exceed `50,000` (`defaultFragmentThreshold`) |
| **Agent Session Snapshots** (`MachineConfiguration.autoSnapshotForAgents`) | Always takes APFS snapshot on every agent control session | Opt-out (`autoSnapshotForAgents: false`) for fast-dev VMs while preserving `true` default |

---

## 3. UX & AI-Native Real-Time Control Improvements

- **View-Only Shield (Explicit Takeover Default):** App defaults `TakeoverPolicy` to `.explicit` (`⌘⇧C`), preventing accidental mouse clicks, trackpad scrolls, or keystrokes from pausing active agent sessions.
- **Dual-Lane Control (`ControlLane`):** Background operations (`vm_exec` non-desktop, `vm_push`, `vm_write_file`) continue running uninterrupted even when the interactive UI lane is paused; `element_action` pause-gate race fixed.
- **Auto-Resume Timer & Edge-to-Edge Fullscreen:** Configurable `AutoResumeTimer` countdown on the control accessory banner; `FullScreenToolbarPreference` & `FullScreenBannerPreference` default `false` for pure fullscreen VM display.
- **Real-Time MCP Streaming & Metrics:**
  - `vm_logs` supports incremental `offset` + long-poll `wait_seconds` (`0...30`) returning `nextOffset`.
  - Debounced (`250 ms`) `osmates://{vm}/screen` resource subscription with `notifications/resources/updated` emission.
  - `screen_wait` emits `changedRegion` (`FrameDiffBox`) for targeted follow-up OCR/capture.
  - `vm_metrics` MCP tool + Rust `metrics/read` RPC exposes live CPU/RAM/disk/load metrics across macOS, Linux, and Windows guests.
- **Reliable Transfers & Trusted Folders:** Windows `FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE` + atomic staged `file/commit` (with automatic fallback for legacy v0.2.0 guests) + `TrustedWorkspaceFolders` (`OSMATES_TRUSTED_FOLDERS` / `UserDefaults`) rejecting protected OS directories.

---

## 4. Verification Matrix

| Gate | Command / Scope | Result |
|---|---|---|
| **Rust Guest Agent (macOS)** | `cargo fmt --check`, `cargo test --locked`, `cargo clippy --locked --all-targets -- -D warnings` | **PASS** (`158` lib + `660` bin = `818` tests, 0 warnings) |
| **Rust Guest Agent (Linux musl)** | `cargo clippy --locked --release --target aarch64-unknown-linux-musl -- -D warnings` | **PASS** (0 warnings) |
| **Rust Guest Agent (Windows ARM64)** | `cargo clippy --locked --release --all-targets --target aarch64-pc-windows-gnullvm -- -D warnings` | **PASS** (0 warnings) |
| **3-Platform Guest Agent Artifacts** | `bash scripts/build/build-guest-agent.sh .build/agent` | **PASS** (`linux-arm64`, `windows-arm64.exe`, `OSMates Agent.pkg`) |
| **Swift Unit & API Tests** | Stage 1–4 scoped suites + `OSMatesAPITests` (`55/55`) + `ToolSchemaTests` | **PASS** |
| **Timing Suites (Idle CPU)** | `JobQueueCreationTests`, `RemoteDeviceSessionsTests`, `UpdateTransitionTests`, `PortForwardingTests` | **PASS** (`92/92` in `0.773s`) |
| **Repository & Layer Checks** | `RepositoryChecks` (21 suites incl. `SharedModuleImportsTests`) | **PASS** (`116/116` in `5.231s`) |
| **CLI / MCP Reference & Schemas** | `docs-reference.sh`, `check-schemas.sh` | **PASS** (`Checked 216 schemas: 0 problems.`) |
| **Formatting, UI & Shell Lints** | `swift-format lint --strict`, `check-interface.sh`, `shell-syntax.sh` | **PASS** (0 errors) |
| **Local Ad-Hoc Entitlements** | `codesign` on `OSMatesWorkerLocal.entitlements` | **PASS** (`hypervisor` + `virtualization` verified, USB restricted entitlement omitted) |

> **Pre-existing host note:** `OSMatesGPUTests/RenderServerTests` fails on this host with `Failed to open D3DKMT adapter` / empty `OSLogStore` against the installed `libdxmt-native.dylib`; the other `20/21` `OSMatesGPUTests` suites (`193` tests) pass.
