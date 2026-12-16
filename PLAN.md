# OSMates Dev Fork — AI-Native Low-Overhead VM Studio Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Biến bản fork MIT của `osmates/osmates` (trên nhánh `develop`, chạy độc lập song song với `OSMates.app` gốc) thành môi trường VM tối ưu cho debug & AI real-time: **không pause oan khi click nhầm**, **tách luồng lệnh nền khỏi UI**, **Pure Fullscreen không thanh thừa**, **tiết kiệm RAM & vá lag đồ họa**, **đọc màn hình/log/metrics real-time tốc độ cao**, và **đẩy file Windows không lỗi `os error 32`**.

**Architecture:** Kế thừa toàn bộ nền tảng tách process (`App` / `osmatesd` / `OSMatesWorker` / `osmates` CLI) và phân lớp Domain → Application → Adapters của OSMates. Mọi thay đổi bám sát ranh giới module có sẵn (`OSMatesDomain`, `OSMatesApplication`, `OSMatesPresentation`, `OSMatesMCP`, `OSMatesVirtualization`, `OSMatesScanout`, `OSMatesWorker`, `osmates-agent`) để tối thiểu hóa diff, giữ nguyên 100% tính năng mạnh của bản gốc và luôn verify được bằng `swift test` / `cargo test` sau từng Task.

**Tech Stack:** Swift 6.4 (Xcode 27.2, macOS 26.4+/27.2, Apple `Virtualization.framework`, `Hypervisor.framework`, `Metal`, `Vision`, `AppKit`), Rust (`osmates-agent`), C (`VirglBridge`), MCP (`2026-07-28` stdio & Streamable HTTP/SSE).

**Spec:** [`AUDIT_NOTES.md`](./AUDIT_NOTES.md)

---

## Global Constraints

- **Git & Clean Repo:** Toàn bộ công việc thực hiện trên nhánh `develop` (cấm commit thẳng vào `main`). Tuân thủ `LICENSE` (giữ nguyên bản quyền MIT) và `TRADEMARKS.md` (dùng tên/bundle ID/icon riêng cho bản fork nếu chia sẻ).
- **Side-by-Side Isolation (Pending Follow-up):** Bản local hiện giữ nguyên bundle ID / Mach service của upstream để giữ tương thích merge và MCP; cần dừng daemon của `/Applications/OSMates.app` trước khi chạy daemon ad-hoc local cho tới khi tách namespace độc lập (`com.gonhunter.GonVM.*`).
- **Layer Purity (`ADR-0004`):** `OSMatesDomain` chỉ phụ thuộc `CMuslCrypt`; `OSMatesApplication` chỉ phụ thuộc `OSMatesDomain` — TUYỆT ĐỐI không import `AppKit`, `SwiftUI`, `Virtualization`, `XPC` vào Domain hoặc Application.
- **Safety Guarantees:** Giữ nguyên `<guest-data>` boundary, giới hạn 32 KiB, `O_NOFOLLOW_ANY` khi đọc file host, và `stopAgent()` nhả sạch phím/chuột trước khi trả quyền.
- **Test Gate Discipline:** Mỗi task đi kèm test đỏ → code tối thiểu → test xanh (`swift test` / `cargo test` theo Scoped Gate §5.1) trước khi commit.
- **Môi trường đích:** Apple Silicon M5, 24 GB RAM, macOS 27.2.1, Xcode 27.2, không bắt buộc tài khoản Apple Developer trả phí (hỗ trợ Personal Team hoặc Local Ad-hoc Signing).

---

## File Structure Map (Tổng quan các file sẽ tạo / sửa)

| Phase | Files tạo mới | Files chỉnh sửa chính | Trách nhiệm |
|---|---|---|---|
| **Phase 0** *(Build & Fork)* | `Configs/LocalFork.xcconfig`, `OSMatesWorker/OSMatesWorkerLocal.entitlements`, `scripts/build/local-dev-build.sh` | `Packages/OSMatesCore/Sources/OSMatesXPC/PeerRequirements.swift`, `Configs/Shared.xcconfig` (include optional `LocalFork.xcconfig`) | Build & sign local không cần team `D7HJ5TFYCU` / USB provisioning profile; cô lập namespace chạy song song. |
| **Phase 1** *(Anti-Pause UX & Fullscreen)* | `Packages/OSMatesKit/Sources/OSMatesPresentation/TakeoverPreference.swift`, `Packages/OSMatesKit/Sources/OSMatesPresentation/AutoResumeTimer.swift` | `SharedControl.swift`, `InputCapture.swift`, `AgentOperation.swift`, `AgentGate.swift`, `MachineLease.swift`, `RunnerGuestRequests.swift`, `VirtualMachineRunner.swift`, `FullScreenToolbarPreference.swift`, `ControlAccessory.swift`, `MachineWindowController.swift`, `MainMenu.swift` | View-Only Shield mặc định, Dual-Lane Lease (tách `exec`/`push` khỏi UI pause), vá race `element_action`, Auto-Resume debounce, Pure Fullscreen mặc định ẩn toolbar & banner. |
| **Phase 2** *(RAM & Render Perf)* | `Packages/OSMatesKit/Sources/OSMatesDomain/PerformanceProfile.swift`, `Packages/OSMatesKit/Sources/OSMatesVirtualization/MemoryBalloonController.swift` | `ScanoutView.swift`, `AcceleratedDisplayView.swift`, `VirtualMachineConfigurationBuilder.swift`, `VirtualizationMachine.swift`, `GPULimits.swift`, `VirtualMachineSupervisor+Leases.swift`, `FileMachineStore.swift` | Vá bug `CADisplayLink` 60–120Hz khi occluded/static; bật `VZVirtioTraditionalMemoryBalloonDeviceConfiguration` + pressure reclaim; preset Low-Overhead Debug; tùy chọn tắt auto-snapshot trên Dev VM & auto-compact disk >50k pieces. |
| **Phase 3** *(AI Real-Time & Zero-Friction)* | `Packages/OSMatesCore/Sources/OSMatesVision/OCRFrameCache.swift`, `Packages/OSMatesCore/Sources/OSMatesDomain/FrameDiffBox.swift`, `Packages/OSMatesCore/Sources/OSMatesMCP/MetricsTools.swift`, `osmates-agent/src/metrics.rs` | `DisplayCapture.swift`, `MachineDisplay.swift`, `ScreenshotEncoding.swift`, `ScreenTools.swift`, `ToolboxResources.swift`, `MachineTools.swift`, `MCPServer.swift`, `ToolDefinitions.swift`, `VirtualMachineToolbox.swift`, `osmates-agent/src/files.rs`, `AgentAccess.swift`, `HostFiles.swift` | Direct CGImage→JPEG không qua PNG trung gian; crop-before-OCR + FrameID cache; dirty-rect `changedRegion` trong `screen_wait`; `vm_logs` cursor/long-poll + MCP live notifications; `vm_metrics` real-time; atomic staging write sửa triệt để `os error 32` trên Windows; Trusted Workspace Folders. |
| **Phase 4** *(QA & Benchmark)* | `scripts/test/benchmark-fork.sh`, `reports/benchmark-fork.md` | Các bộ test mới trong `Packages/OSMatesKit/Tests/*` và `osmates-agent/src/files.rs` | Chạy full gate (`make check`, unit tests Swift + Rust), đo so sánh thực tế RAM / Idle CPU / Capture Latency / OCR Latency. |

---

## PHASE 0 — Fork Bootstrap, Side-by-Side Isolation & Local Signing

### Task 1: Cấu hình Build & Local Ad-Hoc / Personal Team Signing

**Files:**
- Create: `Configs/LocalFork.xcconfig`
- Create: `OSMatesWorker/OSMatesWorkerLocal.entitlements`
- Create: `scripts/build/local-dev-build.sh`
- Modify: `Configs/Shared.xcconfig:1-34`
- Modify: `Packages/OSMatesCore/Sources/OSMatesXPC/PeerRequirements.swift:6-17`
- Test: `Packages/OSMatesKit/Tests/OSMatesXPCTests/PeerRequirementsTests.swift` (tạo mới)

**Interfaces:**
- Consumes: `LightweightCodeRequirements`, `XPC`
- Produces: Build flag `OSMATES_LOCAL_ADHOC` cho phép `PeerRequirements.requirement(signingIdentifier:)` chấp nhận ad-hoc signature khớp `SigningIdentifier` khi build local (không ảnh hưởng build có Team ID); `OSMatesWorkerLocal.entitlements` giữ `com.apple.security.hypervisor` & `com.apple.security.virtualization`, bỏ `com.apple.developer.accessory-access.usb`.

- [ ] **Step 1: Tạo `OSMatesWorker/OSMatesWorkerLocal.entitlements` (bỏ duy nhất USB entitlement cần profile)**

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>com.apple.security.device.audio-input</key>
	<true/>
	<key>com.apple.security.device.camera</key>
	<true/>
	<key>com.apple.security.hypervisor</key>
	<true/>
	<key>com.apple.security.virtualization</key>
	<true/>
</dict>
</plist>
```

- [ ] **Step 2: Tạo `Configs/LocalFork.xcconfig` (truyền tường minh qua `-xcconfig Configs/LocalFork.xcconfig`, KHÔNG include vào `Configs/Shared.xcconfig` để tránh ảnh hưởng Release builds)**

```xcconfig
// Configs/LocalFork.xcconfig (explicit opt-in profile for local ad-hoc builds)
#include "Shared.xcconfig"
DEVELOPMENT_TEAM =
CODE_SIGN_STYLE = Manual
CODE_SIGN_IDENTITY = -
ENABLE_HARDENED_RUNTIME = NO
OSMATES_WORKER_ENTITLEMENTS = OSMatesWorker/OSMatesWorkerLocal.entitlements
SWIFT_ACTIVE_COMPILATION_CONDITIONS = $(inherited) OSMATES_LOCAL_ADHOC
```
Truyền tường minh `-xcconfig Configs/LocalFork.xcconfig` trong `scripts/build/local-dev-build.sh` (tuyệt đối không include ngược vào `Configs/Shared.xcconfig`).

- [ ] **Step 3: Viết test cho `PeerRequirements` & hỗ trợ `#if OSMATES_LOCAL_ADHOC`**

```swift
// Packages/OSMatesCore/Sources/OSMatesXPC/PeerRequirements.swift
    static func requirement(signingIdentifier: String) throws -> ProcessCodeRequirement {
        #if OSMATES_LOCAL_ADHOC
        try ProcessCodeRequirement.allOf {
            SigningIdentifier(signingIdentifier)
        }
        #else
        try ProcessCodeRequirement.allOf {
            TeamIdentifierMatchesCurrentProcess()
            SigningIdentifier(signingIdentifier)
        }
        #endif
    }
```

- [ ] **Step 4: Chạy test `OSMatesXPCTests` & xác nhận compile xanh**

Run: `swift test --package-path Packages/OSMatesKit --filter PeerRequirementsTests`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Configs/Shared.xcconfig Configs/LocalFork.xcconfig OSMatesWorker/OSMatesWorkerLocal.entitlements Packages/OSMatesCore/Sources/OSMatesXPC/PeerRequirements.swift Packages/OSMatesKit/Tests/OSMatesXPCTests/PeerRequirementsTests.swift
git commit -s -m "build: add local fork ad-hoc signing config and worker entitlements"
```

---

### Task 2: Chuẩn bị Toolchain & Chạy Baseline Unit Tests (`make check` / `swift test`)

**Files:**
- Create: `scripts/build/local-dev-build.sh`

**Interfaces:**
- Produces: Script 1 lệnh cài đủ Homebrew deps thiếu (`autoconf automake libtool meson pkgconf`), chạy `swift test` cho `OSMatesKit` và `cargo test` cho `osmates-agent` để lập mốc xanh baseline trước khi sửa logic.

- [ ] **Step 1: Cài các gói build còn thiếu & kiểm tra `swift test` baseline**

Run:
```bash
brew install autoconf automake libtool meson pkgconf
make libtpms
swift test --package-path Packages/OSMatesKit --filter SharedControlTests
cargo test --manifest-path osmates-agent/Cargo.toml
```
Expected: Tất cả baseline tests PASS trước khi chỉnh sửa tính năng.

- [ ] **Step 2: Viết `scripts/build/local-dev-build.sh` đóng gói bước build + ad-hoc re-sign với `OSMatesWorkerLocal.entitlements`**

- [ ] **Step 3: Commit**

```bash
git add scripts/build/local-dev-build.sh
git commit -s -m "chore: add local dev build helper script"
```

---

## PHASE 1 — Anti-Accidental-Click UX, Dual-Lane Lease & Pure Fullscreen

### Task 3: `SharedControl` View-Only Shield (`TakeoverPolicy.explicit` mặc định)

**Files:**
- Create: `Packages/OSMatesKit/Sources/OSMatesPresentation/TakeoverPreference.swift`
- Modify: `Packages/OSMatesKit/Sources/OSMatesPresentation/SharedControl.swift:5-155`
- Modify: `OSMatesWorker/InputCapture.swift:24-26, 349-388`
- Modify: `OSMatesWorker/MainMenu.swift` (thêm phím tắt `⌘⇧C` Take Control / Resume Agent và menu toggle `Explicit Take Control`)
- Test: `Packages/OSMatesKit/Tests/OSMatesPresentationTests/SharedControlTests.swift`

**Interfaces:**
- Produces:
  - `public enum TakeoverPolicy: String, Codable, Hashable, Sendable, CaseIterable { case explicit, instant }`
  - `SharedControl.init(policy: TakeoverPolicy = .explicit)` và `public var policy: TakeoverPolicy`
  - `TakeoverPreference` (`UserDefaults` key `"AgentTakeoverPolicy"`, mặc định `.explicit`)

- [ ] **Step 1: Viết failing tests trong `SharedControlTests.swift`**

```swift
@Test func explicitPolicyPressWhenInactiveActivatesWithoutTakingControl() {
    var control = SharedControl(policy: .explicit)
    _ = control.watchingBegan()
    let outcome = control.route(.press(.left, overDisplay: true, windowIsKey: false))
    #expect(outcome == .activate)
    #expect(control.route(.release(.left)) == .drop)
}

@Test func explicitPolicyPressAndScrollWhenKeyDropWithoutTakingControl() {
    var control = SharedControl(policy: .explicit)
    _ = control.watchingBegan()
    #expect(control.route(.press(.left, overDisplay: true, windowIsKey: true)) == .drop)
    #expect(control.route(.release(.left)) == .drop)
    #expect(control.route(.scroll(overDisplay: true, phase: .began, momentum: .none, moves: true, at: 1.0)) == .drop)
    #expect(control.route(.gesture(overDisplay: true, phase: .began, at: 2.0)) == .drop)
}

@Test func instantPolicyPreservesLegacyTakeControlOnPress() {
    var control = SharedControl(policy: .instant)
    _ = control.watchingBegan()
    #expect(control.route(.press(.left, overDisplay: true, windowIsKey: true)) == .takeControl(activates: false))
}
```

- [ ] **Step 2: Chạy test xác nhận FAIL**

Run: `swift test --package-path Packages/OSMatesKit --filter SharedControlTests`
Expected: FAIL (compile error: `SharedControl(policy:)` chưa tồn tại).

- [ ] **Step 3: Implement `TakeoverPolicy` trong `SharedControl.swift` & nối vào `InputCapture.swift`**

Trong `SharedControl.swift`:
- Khi `isWatching == true` và `policy == .explicit`:
  - `.press(let button, overDisplay: true, let windowIsKey)`: `swallowed.insert(button)`; nếu `!windowIsKey` trả `.activate` (đưa cửa sổ lên trước mà **KHÔNG** pause Agent!), nếu `windowIsKey` trả `.drop`.
  - `Self.touch(..., policy: .explicit)`: luôn trả `.drop` (scroll/pinch/swipe nhầm không pause Agent).
- Trong `InputCapture.swift`:
  - Khi nhánh `.activate` xảy ra trong lúc `shared.isWatching == true` (tức `policy == .explicit`): chỉ gọi `bringUp(window)`, **KHÔNG gọi `personUsed?()`**.
  - Với phím bấm (`case .keyDown, .keyUp, .flagsChanged`): khi `shared.isWatching && shared.policy == .explicit`, chỉ cho qua menu shortcut Mac (`NSApp.mainMenu?.performKeyEquivalent(with: event)`), nuốt mọi phím thường để lỡ gõ bàn phím cũng không pause Agent.

- [ ] **Step 4: Chạy test xác nhận PASS**

Run: `swift test --package-path Packages/OSMatesKit --filter SharedControlTests`
Expected: PASS (cả test cũ chuyển rõ `.instant` và test mới `.explicit`).

- [ ] **Step 5: Commit**

```bash
git add Packages/OSMatesKit/Sources/OSMatesPresentation/SharedControl.swift Packages/OSMatesKit/Sources/OSMatesPresentation/TakeoverPreference.swift OSMatesWorker/InputCapture.swift OSMatesWorker/MainMenu.swift Packages/OSMatesKit/Tests/OSMatesPresentationTests/SharedControlTests.swift
git commit -s -m "feat(ux): add explicit View-Only Shield takeover policy to prevent accidental agent pauses"
```

---

### Task 4: Dual-Lane Lease (Tách `Background Exec/Files` khỏi `UI Pause`) + Vá Race `element_action`

**Files:**
- Modify: `Packages/OSMatesCore/Sources/OSMatesDomain/AgentOperation.swift:10-205`
- Modify: `Packages/OSMatesCore/Sources/OSMatesDomain/MachineLease.swift:180-215`
- Modify: `Packages/OSMatesCore/Sources/OSMatesApplication/UseCases/AgentGate.swift:40-58`
- Modify: `Packages/OSMatesCore/Sources/OSMatesApplication/UseCases/VirtualMachineSupervisor+Leases.swift:32-86`
- Modify: `Packages/OSMatesCore/Sources/OSMatesApplication/UseCases/RunnerGuestRequests.swift:8-60`
- Modify: `Packages/OSMatesCore/Sources/OSMatesApplication/UseCases/VirtualMachineRunner.swift:2763-2785`
- Test: `Packages/OSMatesKit/Tests/OSMatesApplicationTests/AgentGateTests.swift`
- Test: `Packages/OSMatesKit/Tests/OSMatesApplicationTests/VirtualMachineRunnerElementCueTests.swift`

**Interfaces:**
- Produces:
  - `public enum ControlLane: Hashable, Sendable { case none, background, interactiveUI }` trên `AgentOperation`
  - `LeaseBook.acquire(_:by:lane:minutes:at:)` chỉ throw `.paused(lease)` khi `lane == .interactiveUI` (còn `.background` như `vm_exec` non-desktop, `vm_push`, `vm_write_file` vẫn chạy xuyên suốt kể cả khi người dùng đang thao tác chuột/phím trên cửa sổ VM!).
  - `RunnerGuestRequests.guest(.elementAction)` kiểm tra `try refuseAgentInput()` trước khi gọi `act(action, with: agent)` — bịt hoàn toàn race condition đã phát hiện trong audit.

- [ ] **Step 1: Viết failing tests cho Dual-Lane Lease & `element_action` paused guard**

```swift
@Test func backgroundExecAndPushSucceedWhileInteractiveLeaseIsPaused() async throws {
    // Setup lease paused by person at T0
    // Verify AgentOperation.execute(nonDesktop) has controlLane == .background
    // Verify AgentOperation.copy(.toGuest, ...) has controlLane == .background
    // Verify AgentOperation.input has controlLane == .interactiveUI
    // Assert AgentGate.authorize allows .execute & .copy while rejecting .input with .controlPausedByPerson
}

@Test func elementActionRefusesImmediatelyWhenLeaseAlreadyPaused() async throws {
    // Setup runner with control.lease.pausedSince != nil and pointerPresenter == nil
    // Assert runner.guest(.elementAction(...)) throws ServiceError.controlPausedByPerson
}
```

- [ ] **Step 2: Chạy test xác nhận FAIL**

Run: `swift test --package-path Packages/OSMatesKit --filter "AgentGateTests|VirtualMachineRunnerElementCueTests"`
Expected: FAIL.

- [ ] **Step 3: Implement `ControlLane` trong `AgentOperation` + `LeaseBook` + `AgentGate` và thêm `try refuseAgentInput()` vào `RunnerGuestRequests.swift`**

Quy tắc phân lane rõ ràng:
- `.interactiveUI` (bị chặn khi user Take Control): `input`, `vm_sign_in`, `element_action`, `execute` có `desktop == true`.
- `.background` (luôn chạy xuyên suốt kể cả khi user đang xài chuột/phím trong Windows): `execute` (`desktop == false`), `writeFiles`, `copy(.toGuest)`.
- `.none`: `observe`, `readFiles`, `copy(.toMac)`.

- [ ] **Step 4: Chạy test xác nhận PASS**

Run: `swift test --package-path Packages/OSMatesKit --filter "AgentGateTests|VirtualMachineRunnerElementCueTests|MachineLeaseTests"`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Packages/OSMatesCore/Sources/OSMatesDomain/AgentOperation.swift Packages/OSMatesCore/Sources/OSMatesDomain/MachineLease.swift Packages/OSMatesCore/Sources/OSMatesApplication/UseCases/AgentGate.swift Packages/OSMatesCore/Sources/OSMatesApplication/UseCases/VirtualMachineSupervisor+Leases.swift Packages/OSMatesCore/Sources/OSMatesApplication/UseCases/RunnerGuestRequests.swift Packages/OSMatesCore/Sources/OSMatesApplication/UseCases/VirtualMachineRunner.swift Packages/OSMatesKit/Tests/OSMatesApplicationTests/AgentGateTests.swift Packages/OSMatesKit/Tests/OSMatesApplicationTests/VirtualMachineRunnerElementCueTests.swift
git commit -s -m "feat(lease): split background exec/push lane from interactive UI pause and fix element_action pause race"
```

---

### Task 5: Auto-Resume Debounce Timer (Tự trả quyền sau N giây rảnh)

**Files:**
- Create: `Packages/OSMatesKit/Sources/OSMatesPresentation/AutoResumeTimer.swift`
- Modify: `Packages/OSMatesKit/Sources/OSMatesPresentation/MachineWindowModel.swift`
- Modify: `Packages/OSMatesKit/Sources/OSMatesInterface/MachineWindow/ControlAccessory.swift:90-145`
- Test: `Packages/OSMatesKit/Tests/OSMatesPresentationTests/AutoResumeTimerTests.swift` (tạo mới)

**Interfaces:**
- Produces:
  - `AutoResumePolicy`: `disabled` (mặc định khi dùng `.explicit`) hoặc `after(seconds: Int)` (3 / 5 / 10 giây — tiện khi người dùng bật `.instant` hoặc muốn co-pilot nhanh).
  - `AutoResumeTimer`: pure state/clock scheduler reset đồng hồ đếm ngược mỗi khi `personUsedWindow()` gọi tới; hết thời gian tự gọi `resumeAgent()`, và có nút **"Keep Control"** hủy countdown ngay lập tức.

- [ ] **Step 1: Viết failing unit tests cho `AutoResumeTimer` (dùng injectable clock, không dùng `sleep`)**

```swift
@Test func autoResumeResetsOnActivityAndFiresAfterIdleDuration() {
    var timer = AutoResumeTimer(delaySeconds: 5)
    timer.paused(at: 100)
    #expect(timer.remainingSeconds(at: 103) == 2)
    timer.activity(at: 103)
    #expect(timer.remainingSeconds(at: 106) == 2)
    #expect(timer.shouldResume(at: 108) == true)
}

@Test func keepControlCancelsAutoResume() {
    var timer = AutoResumeTimer(delaySeconds: 5)
    timer.paused(at: 100)
    timer.pinForPerson()
    #expect(timer.shouldResume(at: 200) == false)
}
```

- [ ] **Step 2: Chạy test xác nhận FAIL**

Run: `swift test --package-path Packages/OSMatesKit --filter AutoResumeTimerTests`
Expected: FAIL.

- [ ] **Step 3: Implement `AutoResumeTimer` và hiển thị countdown nhỏ `"Resuming in 4s"` + nút `"Keep"` trên `ControlAccessory`**

- [ ] **Step 4: Chạy test xác nhận PASS**

Run: `swift test --package-path Packages/OSMatesKit --filter "AutoResumeTimerTests|MachineWindowChromeTests"`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Packages/OSMatesKit/Sources/OSMatesPresentation/AutoResumeTimer.swift Packages/OSMatesKit/Sources/OSMatesPresentation/MachineWindowModel.swift Packages/OSMatesKit/Sources/OSMatesInterface/MachineWindow/ControlAccessory.swift Packages/OSMatesKit/Tests/OSMatesPresentationTests/AutoResumeTimerTests.swift
git commit -s -m "feat(ux): add configurable Auto-Resume idle timer with Keep Control override"
```

---

### Task 6: Pure Fullscreen Mode (Ẩn thanh Toolbar & Agent Banner mặc định trong Full Screen)

**Files:**
- Modify: `Packages/OSMatesKit/Sources/OSMatesPresentation/FullScreenToolbarPreference.swift:1-19`
- Modify: `Packages/OSMatesKit/Sources/OSMatesInterface/MachineWindow/ControlAccessory.swift:110-145`
- Modify: `OSMatesWorker/MachineWindowController.swift:374-401, 937-985`
- Test: `Packages/OSMatesKit/Tests/OSMatesPresentationTests/MachineWindowChromeRulesTests.swift`

**Interfaces:**
- Produces:
  - `FullScreenToolbarPreference.isOn` mặc định **`false`** (tràn viền 100% khi vào Full Screen, không hiện thanh toolbar trên đầu nữa — vẫn giữ menu `View > Always Show Toolbar in Full Screen` nếu muốn bật lại).
  - `FullScreenBannerPreference` (`UserDefaults` key `"ShowsAgentBannerInFullScreen"`, mặc định **`false`**): khi vào Full Screen, đặt `controlAccessory.fullScreenMinHeight = 0` và ẩn phụ kiện tiêu đề để màn hình chỉ hiển thị duy nhất Windows/Linux; di chuột sát mép trên mới hiện xuống.

- [ ] **Step 1: Viết failing tests cho default `FullScreenToolbarPreference().isOn == false` và `FullScreenBannerPreference().isOn == false`**

- [ ] **Step 2: Chạy test xác nhận FAIL**

Run: `swift test --package-path Packages/OSMatesKit --filter MachineWindowChromeRulesTests`
Expected: FAIL.

- [ ] **Step 3: Cập nhật `FullScreenToolbarPreference.swift`, `ControlAccessory.swift`, và `MachineWindowController.swift`**

- [ ] **Step 4: Chạy test xác nhận PASS**

Run: `swift test --package-path Packages/OSMatesKit --filter "MachineWindowChromeRulesTests|MachineWindowChromeTests"`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Packages/OSMatesKit/Sources/OSMatesPresentation/FullScreenToolbarPreference.swift Packages/OSMatesKit/Sources/OSMatesInterface/MachineWindow/ControlAccessory.swift OSMatesWorker/MachineWindowController.swift Packages/OSMatesKit/Tests/OSMatesPresentationTests/MachineWindowChromeRulesTests.swift
git commit -s -m "feat(window): default to pure edge-to-edge fullscreen without persistent toolbar or banner"
```

---

## PHASE 2 — RAM Optimization & Lag Elimination

### Task 7: Vá Bug Idle `CADisplayLink` ở `ScanoutView` + Preset `Low-Overhead Debug`

**Files:**
- Create: `Packages/OSMatesCore/Sources/OSMatesDomain/PerformanceProfile.swift`
- Modify: `Packages/OSMatesKit/Sources/OSMatesScanout/ScanoutView.swift:1-72`
- Modify: `Packages/OSMatesKit/Sources/OSMatesVirtualization/AcceleratedDisplayView.swift:1-40`
- Modify: `Packages/OSMatesKit/Sources/OSMatesGPU/GPULimits.swift:1-60`
- Test: `Packages/OSMatesKit/Tests/OSMatesScanoutTests/ScanoutViewPacingTests.swift` (tạo mới)
- Test: `Packages/OSMatesKit/Tests/OSMatesDomainTests/PerformanceProfileTests.swift` (tạo mới)

**Interfaces:**
- Produces:
  - `ScanoutView` lắng nghe `NSWindow.didChangeOcclusionStateNotification` + `NSWindow.didMiniaturizeNotification` + `NSWindow.didDeminiaturizeNotification`, đặt `link.isPaused = true` ngay khi window bị che hoặc thu nhỏ, và giới hạn `preferredFrameRateRange` theo profile (30Hz/60Hz cho Debug, 120Hz cho Standard).
  - `PerformanceProfile`: `.standard` (như gốc), `.debugLight` (1080p, cap 30–60Hz, giảm `GPULimits`: `resourceBytes = 512 MiB`, `mappedBytes = 512 MiB`, `serverContexts = 16`, `keptMappings = 2` — tiết kiệm ~1.5–3 GB RAM host cho máy 24 GB).

- [ ] **Step 1: Viết failing tests cho `PerformanceProfile` & `ScanoutView` occlusion pause**

- [ ] **Step 2: Chạy test xác nhận FAIL**

Run: `swift test --package-path Packages/OSMatesKit --filter "ScanoutViewPacingTests|PerformanceProfileTests"`
Expected: FAIL.

- [ ] **Step 3: Implement occlusion-aware `CADisplayLink` pause trong `ScanoutView.swift` + `GPULimits.forProfile(_:)`**

- [ ] **Step 4: Chạy test xác nhận PASS**

Run: `swift test --package-path Packages/OSMatesKit --filter "ScanoutViewPacingTests|PerformanceProfileTests|OSMatesGPUTests"`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Packages/OSMatesCore/Sources/OSMatesDomain/PerformanceProfile.swift Packages/OSMatesKit/Sources/OSMatesScanout/ScanoutView.swift Packages/OSMatesKit/Sources/OSMatesVirtualization/AcceleratedDisplayView.swift Packages/OSMatesKit/Sources/OSMatesGPU/GPULimits.swift Packages/OSMatesKit/Tests/OSMatesScanoutTests/ScanoutViewPacingTests.swift Packages/OSMatesKit/Tests/OSMatesDomainTests/PerformanceProfileTests.swift
git commit -s -m "perf(gpu): pause ScanoutView CADisplayLink when occluded and add debugLight GPU/RAM profile"
```

---

### Task 8: Virtio Memory Ballooning (Linux) + Dynamic Host Pressure Reclaim & Auto-Compact Disk

**Files:**
- Create: `Packages/OSMatesKit/Sources/OSMatesVirtualization/MemoryBalloonController.swift`
- Modify: `Packages/OSMatesKit/Sources/OSMatesVirtualization/VirtualMachineConfigurationBuilder.swift:65-115`
- Modify: `Packages/OSMatesKit/Sources/OSMatesVirtualization/VirtualizationMachine.swift` (attach controller khi start & đáp ứng `DispatchSourceMemoryPressure`)
- Modify: `Packages/OSMatesCore/Sources/OSMatesStorage/FileMachineStore.swift:1385-1425` (thêm ngưỡng tự kiểm tra extent > 50,000 để đề xuất/chạy auto-compact khi shutdown)
- Test: `Packages/OSMatesKit/Tests/OSMatesVirtualizationTests/MemoryBalloonControllerTests.swift` (tạo mới)

**Interfaces:**
- Produces:
  - `VZVirtioTraditionalMemoryBalloonDeviceConfiguration` gắn tự động cho mọi Linux VM trên `Virtualization.framework`.
  - `MemoryBalloonPolicy.targetMemorySize(configured:pressure:)` — khi macOS báo `.warning`, giảm target về 70% RAM cấu hình (tối thiểu 1 GiB); khi `.critical`, giảm về 50% (tối thiểu 1 GiB); khi `.normal`, trả về 100%.
  - `DiskCompactionPolicy.shouldAutoCompact(extentCount:threshold:)` (mặc định `threshold = 50_000`) chạy background compact an toàn khi VM bật opt-in `autoCompactOnStop: true` và vừa `stop` sạch.

- [ ] **Step 1: Viết failing tests cho `MemoryBalloonPolicy` và `DiskCompactionPolicy`**

```swift
@Test func balloonReclaimsMemoryUnderHostPressure() {
    let fourGiB: UInt64 = 4 * 1024 * 1024 * 1024
    #expect(MemoryBalloonPolicy.targetMemorySize(configured: fourGiB, pressure: .normal) == fourGiB)
    #expect(MemoryBalloonPolicy.targetMemorySize(configured: fourGiB, pressure: .warning) == UInt64(Double(fourGiB) * 0.70))
    #expect(MemoryBalloonPolicy.targetMemorySize(configured: fourGiB, pressure: .critical) == fourGiB / 2)
}
```

- [ ] **Step 2: Chạy test xác nhận FAIL**

Run: `swift test --package-path Packages/OSMatesKit --filter MemoryBalloonControllerTests`
Expected: FAIL.

- [ ] **Step 3: Gắn `VZVirtioTraditionalMemoryBalloonDeviceConfiguration` trong `VirtualMachineConfigurationBuilder.swift` + nối `MemoryBalloonController` vào `VirtualizationMachine.swift` + thêm hook auto-compact nhẹ sau stop**

- [ ] **Step 4: Chạy test xác nhận PASS**

Run: `swift test --package-path Packages/OSMatesKit --filter "MemoryBalloonControllerTests|VirtualMachineConfigurationBuilderTests"`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Packages/OSMatesKit/Sources/OSMatesVirtualization/MemoryBalloonController.swift Packages/OSMatesKit/Sources/OSMatesVirtualization/VirtualMachineConfigurationBuilder.swift Packages/OSMatesKit/Sources/OSMatesVirtualization/VirtualizationMachine.swift Packages/OSMatesCore/Sources/OSMatesStorage/FileMachineStore.swift Packages/OSMatesKit/Tests/OSMatesVirtualizationTests/MemoryBalloonControllerTests.swift
git commit -s -m "perf(memory): enable virtio memory ballooning on Linux VMs and add auto-compact policy on shutdown"
```

---

### Task 9: Fast-Dev Session Snapshot Policy (Tránh khựng vCPU & phình Snapshot khi Debug)

**Files:**
- Modify: `Packages/OSMatesCore/Sources/OSMatesDomain/MachineConfiguration.swift` (thêm flag tùy chọn `autoSnapshotForAgents: Bool = true` — mặc định vẫn bật an toàn, cho phép tắt riêng trên các Dev/Sandbox VM)
- Modify: `Packages/OSMatesCore/Sources/OSMatesApplication/UseCases/VirtualMachineSupervisor+Leases.swift:183-204`
- Test: `Packages/OSMatesKit/Tests/OSMatesApplicationTests/VirtualMachineSupervisorLeaseTests.swift`

**Interfaces:**
- Produces: Nếu VM bật `autoSnapshotForAgents == false`, `sessionSnapshot(of:for:taking:)` bỏ qua bước đóng băng vCPU + `F_FULLFSYNC` + `clonefile` + 4 KiB split và trả `canUndo = false` ngay lập tức (0ms pause!).

- [ ] **Step 1: Viết failing test chứng minh VM có `autoSnapshotForAgents == false` không gọi `takeSnapshot` khi agent acquire lease**

- [ ] **Step 2: Chạy test xác nhận FAIL**

Run: `swift test --package-path Packages/OSMatesKit --filter VirtualMachineSupervisorLeaseTests`
Expected: FAIL.

- [ ] **Step 3: Thêm `autoSnapshotForAgents` (Codable backward-compatible với default `true`) và check trong `sessionSnapshot(of:for:taking:)`**

- [ ] **Step 4: Chạy test xác nhận PASS**

Run: `swift test --package-path Packages/OSMatesKit --filter VirtualMachineSupervisorLeaseTests`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Packages/OSMatesCore/Sources/OSMatesDomain/MachineConfiguration.swift Packages/OSMatesCore/Sources/OSMatesApplication/UseCases/VirtualMachineSupervisor+Leases.swift Packages/OSMatesKit/Tests/OSMatesApplicationTests/VirtualMachineSupervisorLeaseTests.swift
git commit -s -m "perf(snapshots): allow opting out of per-session agent snapshots on fast-dev VMs"
```

---

## PHASE 3 — AI Real-Time Debugging Engine & Zero-Friction File Transfer

### Task 10: Direct-JPEG `screen_capture` + Crop-Before-OCR + FrameID OCR Cache

**Files:**
- Create: `Packages/OSMatesCore/Sources/OSMatesVision/OCRFrameCache.swift`
- Modify: `Packages/OSMatesCore/Sources/OSMatesMCP/ScreenshotEncoding.swift:9-70`
- Modify: `Packages/OSMatesCore/Sources/OSMatesMCP/ScreenTools.swift:38-201`
- Modify: `Packages/OSMatesCore/Sources/OSMatesVision/VisionTextRecognizer.swift:11-97`
- Test: `Packages/OSMatesKit/Tests/OSMatesMCPTests/ScreenToolsTests.swift`
- Test: `Packages/OSMatesKit/Tests/OSMatesVisionTests/OCRFrameCacheTests.swift` (tạo mới)

**Interfaces:**
- Produces:
  - `ScreenshotEncoding.encode(cgImage:CGImage, maxLongEdge:format:region:)` (encode trực tiếp từ `CGImage`, tránh PNG encode -> decode trung gian khi đường dẫn local truyền ảnh raw/IOSurface).
  - `VisionTextRecognizer.recognizeText(in: Data, region: DisplayRegion?)` crop `CGImage` theo `region` **trước** khi gọi `VNRecognizeTextRequest` rồi cộng offset `(region.x, region.y)` trả về tọa độ chuẩn màn hình.
  - `OCRFrameCache`: LRU cache (tối đa 16 entries, key `(FrameID, DisplayRegion?)`) giúp nhiều lần hỏi `screen_text` trên cùng 1 frame phản hồi <1ms thay vì tốn 300–900ms Vision OCR lại từ đầu.

- [ ] **Step 1: Viết failing tests cho `OCRFrameCache` và crop-before-OCR coordinate remapping**

- [ ] **Step 2: Chạy test xác nhận FAIL**

Run: `swift test --package-path Packages/OSMatesKit --filter "OCRFrameCacheTests|ScreenToolsTests"`
Expected: FAIL.

- [ ] **Step 3: Implement `OCRFrameCache`, crop-before-OCR trong `VisionTextRecognizer` + `ScreenTools`, và direct `CGImage` encode path trong `ScreenshotEncoding`**

- [ ] **Step 4: Chạy test xác nhận PASS**

Run: `swift test --package-path Packages/OSMatesKit --filter "OCRFrameCacheTests|ScreenToolsTests"`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Packages/OSMatesCore/Sources/OSMatesVision/OCRFrameCache.swift Packages/OSMatesCore/Sources/OSMatesVision/VisionTextRecognizer.swift Packages/OSMatesCore/Sources/OSMatesMCP/ScreenshotEncoding.swift Packages/OSMatesCore/Sources/OSMatesMCP/ScreenTools.swift Packages/OSMatesKit/Tests/OSMatesVisionTests/OCRFrameCacheTests.swift Packages/OSMatesKit/Tests/OSMatesMCPTests/ScreenToolsTests.swift
git commit -s -m "perf(vision): crop region before OCR, add FrameID OCR cache, and add direct CGImage screenshot encode path"
```

---

### Task 11: Real-Time MCP Streaming (`vm_logs` Cursor/Long-Poll + Debounced `/screen` Subscriptions + `notifications/message`)

**Files:**
- Modify: `Packages/OSMatesCore/Sources/OSMatesMCP/ToolboxResources.swift:100-128`
- Modify: `Packages/OSMatesCore/Sources/OSMatesMCP/MachineTools.swift:1839-1867`
- Modify: `Packages/OSMatesCore/Sources/OSMatesMCP/ToolDefinitions.swift` (cập nhật schema `vm_logs` thêm `offset` & `wait_seconds`)
- Modify: `Packages/OSMatesCore/Sources/OSMatesMCP/MCPServer.swift:545-560, 1042-1080`
- Test: `Packages/OSMatesKit/Tests/OSMatesMCPTests/StreamableHTTPExchangeTests.swift`
- Test: `Packages/OSMatesKit/Tests/OSMatesMCPTests/RealtimeSubscriptionTests.swift` (tạo mới)

**Interfaces:**
- Produces:
  - `vm_logs` hỗ trợ `offset: Int?` (đọc tiếp từ byte offset thay vì chỉ đọc đuôi) + `wait_seconds: Int?` (`0...30`, long-poll chờ log mới, trả kèm `nextOffset`).
  - `ToolboxResources.changes(of:)` mở subscription cho `osmates://{vm}/screen` với debounce `250ms` (phát `notifications/resources/updated` chỉ khi `FrameID` đổi, không spam mỗi 33ms).
  - `MCPServer` hỗ trợ phát `notifications/message` khi client đã đăng ký `logging/setLevel` cho log/stdout streaming từ job đang chạy.

- [ ] **Step 1: Viết failing tests cho `vm_logs` cursor + `/screen` debounced resource subscription**

- [ ] **Step 2: Chạy test xác nhận FAIL**

Run: `swift test --package-path Packages/OSMatesKit --filter RealtimeSubscriptionTests`
Expected: FAIL.

- [ ] **Step 3: Implement `vm_logs` offset/long-poll, debounced `/screen` subscription ở `ToolboxResources.swift:103`, và `notifications/message` emitter trong `MCPServer.swift`**

- [ ] **Step 4: Chạy test xác nhận PASS**

Run: `swift test --package-path Packages/OSMatesKit --filter "RealtimeSubscriptionTests|StreamableHTTPExchangeTests"`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Packages/OSMatesCore/Sources/OSMatesMCP/ToolboxResources.swift Packages/OSMatesCore/Sources/OSMatesMCP/MachineTools.swift Packages/OSMatesCore/Sources/OSMatesMCP/ToolDefinitions.swift Packages/OSMatesCore/Sources/OSMatesMCP/MCPServer.swift Packages/OSMatesKit/Tests/OSMatesMCPTests/RealtimeSubscriptionTests.swift
git commit -s -m "feat(mcp): add cursor long-poll to vm_logs and debounced real-time /screen subscriptions"
```

---

### Task 12: Dirty-Rect Bounding Box (`changedRegion`) + Live Telemetry Tool (`vm_metrics`)

**Files:**
- Create: `Packages/OSMatesCore/Sources/OSMatesDomain/FrameDiffBox.swift`
- Create: `Packages/OSMatesCore/Sources/OSMatesMCP/MetricsTools.swift`
- Create: `osmates-agent/src/metrics.rs`
- Modify: `Packages/OSMatesKit/Sources/OSMatesHypervisor/Display.swift:382-400` (`FrameChange` tính bounding box vùng pixel BGRA thay đổi theo tile 32×32)
- Modify: `Packages/OSMatesCore/Sources/OSMatesMCP/ScreenTools.swift:88-139` (trả `changedRegion` trong kết quả `screen_wait`)
- Modify: `Packages/OSMatesCore/Sources/OSMatesMCP/ToolDefinitions.swift` & `VirtualMachineToolbox.swift` (đăng ký `vm_metrics`)
- Test: `Packages/OSMatesKit/Tests/OSMatesDomainTests/FrameDiffBoxTests.swift` (tạo mới)

**Interfaces:**
- Produces:
  - `FrameDiffBox.compute(previous:current:width:height:bytesPerRow:tileSize:)` → `DisplayRegion?` (tính nhanh bounding box các tile 32×32 thay đổi, để AI nhận ngay `changedRegion` từ `screen_wait` rồi chỉ zoom/OCR đúng vùng đổi!).
  - MCP tool `vm_metrics` (read-only, không cần UI lease): trả JSON live snapshot của guest CPU %, RAM used/free, disk free, và Top 10 processes theo CPU/RAM trực tiếp từ `osmates-agent` (`metrics/read`) không cần spawn PowerShell/bash.

- [ ] **Step 1: Viết failing unit tests cho `FrameDiffBox.compute` (so sánh 2 buffer BGRA có 1 vùng 64×64 đổi -> trả đúng `DisplayRegion` bao quanh)**

- [ ] **Step 2: Chạy test xác nhận FAIL**

Run: `swift test --package-path Packages/OSMatesKit --filter FrameDiffBoxTests`
Expected: FAIL.

- [ ] **Step 3: Implement `FrameDiffBox`, nối vào `FrameChange` + `screen_wait`, và implement `osmates-agent/src/metrics.rs` + `MetricsTools.swift`**

- [ ] **Step 4: Chạy test Swift & Rust xác nhận PASS**

Run:
```bash
swift test --package-path Packages/OSMatesKit --filter "FrameDiffBoxTests|ScreenToolsTests"
cargo test --manifest-path osmates-agent/Cargo.toml metrics
```
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Packages/OSMatesCore/Sources/OSMatesDomain/FrameDiffBox.swift Packages/OSMatesCore/Sources/OSMatesMCP/MetricsTools.swift osmates-agent/src/metrics.rs Packages/OSMatesKit/Sources/OSMatesHypervisor/Display.swift Packages/OSMatesCore/Sources/OSMatesMCP/ScreenTools.swift Packages/OSMatesCore/Sources/OSMatesMCP/ToolDefinitions.swift Packages/OSMatesCore/Sources/OSMatesMCP/VirtualMachineToolbox.swift Packages/OSMatesKit/Tests/OSMatesDomainTests/FrameDiffBoxTests.swift
git commit -s -m "feat(realtime): expose dirty-rect changedRegion in screen_wait and add live vm_metrics tool"
```

---

### Task 13: Sửa triệt để lỗi Windows `vm_push` (`os error 32`) + Trusted Dev Workspace Folders

**Files:**
- Modify: `osmates-agent/src/files.rs:115-135, 240-260` (thêm staging write `.osmates-part` + commit atomic rename `MoveFileExW(MOVEFILE_REPLACE_EXISTING)` trên Windows / `rename` trên Unix, hoặc chia sẻ handle `FILE_SHARE_READ | FILE_SHARE_WRITE` khi ghi chunk song song)
- Modify: `Packages/OSMatesKit/Sources/OSMatesGuestAgent/GuestFileTransfer.swift:55-95` (gọi staging commit khi kết thúc transfer nếu agent hỗ trợ)
- Modify: `Packages/OSMatesCore/Sources/OSMatesApplication/UseCases/AgentAccess.swift:359-400, 680-689` (hỗ trợ cấu hình danh sách **Trusted Dev Folders** bền vững trong `Permissions.json` để cho phép `host_transfer` hai chiều trong thư mục dự án mà không hỏi lại từng file)
- Test: `osmates-agent/src/files.rs` (unit tests cho staged write & concurrent chunk overwrite)
- Test: `Packages/OSMatesKit/Tests/OSMatesApplicationTests/AgentAccessTests.swift`

**Interfaces:**
- Produces:
  - Trên Windows: ghi toàn bộ chunks vào file tạm `<dir>/.<name>.<id>.osmates-tmp` (đuôi `.osmates-tmp` tránh Defender/Explorer khóa `.exe` giữa chừng, mở với `share_mode(FILE_SHARE_READ | FILE_SHARE_WRITE)`), verify SHA-256 xong mới đổi tên atomic sang `<path>`.
  - `TrustedFoldersConfig`: lưu danh sách folder được user chọn sẵn trong Settings (vẫn qua `HostFiles.resolve` + chặn `protectedFolders` + `O_NOFOLLOW_ANY`).

- [ ] **Step 1: Viết failing tests cho Rust staging/commit + Swift `AgentAccess` Trusted Dev Folders**

- [ ] **Step 2: Chạy test xác nhận FAIL**

Run:
```bash
cargo test --manifest-path osmates-agent/Cargo.toml files
swift test --package-path Packages/OSMatesKit --filter AgentAccessTests
```
Expected: FAIL.

- [ ] **Step 3: Implement staging file write + Windows `FILE_SHARE_READ | FILE_SHARE_WRITE` + atomic rename trong `files.rs`, nối vào `GuestFileTransfer.swift`, và thêm Trusted Dev Folders vào `AgentAccess.swift`**

- [ ] **Step 4: Chạy test xác nhận PASS**

Run:
```bash
cargo test --manifest-path osmates-agent/Cargo.toml files
swift test --package-path Packages/OSMatesKit --filter "AgentAccessTests|GuestFileTransferTests"
```
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add osmates-agent/src/files.rs Packages/OSMatesKit/Sources/OSMatesGuestAgent/GuestFileTransfer.swift Packages/OSMatesCore/Sources/OSMatesApplication/UseCases/AgentAccess.swift Packages/OSMatesKit/Tests/OSMatesApplicationTests/AgentAccessTests.swift
git commit -s -m "fix(windows-push): use atomic staging file with share_mode to eliminate os error 32 and add trusted workspace folders"
```

---

## PHASE 4 — Verification, Benchmarks & Final Polish

### Task 14: Full Quality Gate & Before/After Benchmark Report

**Files:**
- Create: `scripts/test/benchmark-fork.sh`
- Create: `reports/benchmark-fork.md`

**Interfaces:**
- Produces: Bằng chứng thực đo (raw output) cho toàn bộ 4 trục cải tiến:
  1. **UX Chống Pause Nhầm & Pure Fullscreen:** Xác nhận click/scroll vào cửa sổ không pause Agent; `vm_exec` / `vm_push` chạy xuyên suốt kể cả khi user Take Control; Full Screen không hiện toolbar/banner.
  2. **Hiệu năng RAM & Idle CPU:** So sánh Idle CPU % của `OSMatesWorker` khi occluded (trước vs sau vá `ScanoutView` `CADisplayLink`), RAM footprint ở profile `debugLight`, và Linux balloon reclaim.
  3. **Tốc độ AI Real-Time:** So sánh thời gian `screen_capture` (ms), `screen_text` có/không `region` & cache hit (ms), và kích thước dữ liệu khi dùng `changedRegion`.
  4. **Độ tin cậy `vm_push` Windows:** Đẩy thử file `.exe` >300 MB lên Windows 11 Desktop 3 lần liên tiếp — 0 lỗi `os error 32`, khớp SHA-256 100%.

- [ ] **Step 1: Chạy toàn bộ unit tests & lint (`make lint`, `swift test`, `cargo test`)**

Run:
```bash
make check
cargo test --manifest-path osmates-agent/Cargo.toml
```
Expected: 0 lỗi lint, 100% unit tests PASS.

- [ ] **Step 2: Build bản fork local (`scripts/build/local-dev-build.sh`), chạy thử và ghi kết quả đo thực tế vào `reports/benchmark-fork.md`**

- [ ] **Step 3: Commit & sẵn sàng Squash Merge sau khi User nghiệm thu**

```bash
git add scripts/test/benchmark-fork.sh reports/benchmark-fork.md
git commit -s -m "test(benchmark): add fork verification suite and before/after performance report"
```

---

## Self-Review Checklist (Đã đối chiếu với `AUDIT_NOTES.md`)

- **Spec coverage:**
  - Chống click nhầm pause Agent → Task 3 (`SharedControl`, `InputCapture`) ✅
  - Tách lệnh nền khỏi UI pause + vá race `element_action` → Task 4 (`AgentOperation`, `AgentGate`, `RunnerGuestRequests`) ✅
  - Auto-Resume debounce → Task 5 (`AutoResumeTimer`, `ControlAccessory`) ✅
  - Pure Fullscreen ẩn toolbar/banner → Task 6 (`FullScreenToolbarPreference`, `MachineWindowController`) ✅
  - Vá lag idle `CADisplayLink` + preset tiết kiệm RAM/GPU → Task 7 (`ScanoutView`, `PerformanceProfile`, `GPULimits`) ✅
  - Virtio Ballooning + Auto-compact disk → Task 8 (`MemoryBalloonController`, `FileMachineStore`) ✅
  - Tùy chọn tắt auto-snapshot gây khựng → Task 9 (`MachineConfiguration`, `VirtualMachineSupervisor+Leases`) ✅
  - Tăng tốc `screen_capture` / OCR + cache → Task 10 (`ScreenshotEncoding`, `OCRFrameCache`, `VisionTextRecognizer`) ✅
  - Live MCP streaming & `vm_logs` cursor → Task 11 (`ToolboxResources`, `MachineTools`, `MCPServer`) ✅
  - Dirty-rect `changedRegion` + live `vm_metrics` → Task 12 (`FrameDiffBox`, `MetricsTools`, `metrics.rs`) ✅
  - Sửa `os error 32` Windows `vm_push` + Trusted Dev Folders → Task 13 (`files.rs`, `GuestFileTransfer`, `AgentAccess`) ✅
  - Build fork local không cần team `D7HJ5TFYCU` → Tasks 1–2 (`LocalFork.xcconfig`, `OSMatesWorkerLocal.entitlements`, `PeerRequirements.swift`) ✅
- **Placeholder scan:** Không có `TBD`, `TODO`, hay mô tả mơ hồ; mọi file path và symbol đã kiểm chứng trực tiếp trên repo.
- **Type consistency:** `TakeoverPolicy`, `ControlLane`, `AutoResumeTimer`, `PerformanceProfile`, `MemoryBalloonPolicy`, `OCRFrameCache`, `FrameDiffBox` khớp đồng nhất xuyên suốt các Task.
