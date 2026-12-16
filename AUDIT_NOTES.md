# OSMates Codebase Audit — Khen / Chê & Đề xuất nâng cấp bản Fork

> **Repo gốc:** `osmates/osmates` (MIT License, v0.6.0, nhánh `develop` tại `/Users/nguyenthoai/Dự án/OSMATE`)
> **Môi trường đích:** Apple Silicon (M5, 24 GB RAM), macOS 27.2.1, Xcode 27.2 / Swift 6.4.2
> **Mục tiêu bản fork:** Biến OSMates thành môi trường **AI-Native VM Sandbox & Debug** — không pause oan khi click nhầm, nhẹ RAM/GPU hơn, fullscreen sạch sẽ, và AI đọc/debug real-time nhanh hơn.

---

## 1. Những tính năng & kỹ thuật ĐÁNG KHEN (Giữ nguyên & kế thừa 100%)

| Hạng mục | Bằng chứng trong mã nguồn | Lý do đáng giữ |
|---|---|---|
| **Kiến trúc tách process sạch & bền** | `OSMates`, `osmatesd`, `OSMatesWorker`, `osmates` CLI, `osmates-remoted` (`docs/architecture.md:23-40`) | Tắt UI app không chết VM; worker 1 VM crash không kéo sập daemon hay VM khác; phân lớp Domain/Application/Adapters cực chuẩn. |
| **Song song 2 engine Native Apple Silicon** | `OSMatesVirtualization` (Apple VZ) + `OSMatesHypervisor` (Swift trên `Hypervisor.framework`) | Không dính độ cồng kềnh của QEMU; hỗ trợ đủ macOS, Linux, Windows 11 ARM, FreeBSD qua chung 1 port `VirtualMachineEngine`. |
| **Kỹ thuật APFS & lưu trữ đỉnh cao** | `DiskImageFile.swift:189-256`, `LibraryTrash.swift:6-75`, `BlockStorage.swift:203-350`, `MemoryImage.swift:20-121` | Xử lý bẫy APFS rất sâu: `F_PUNCHHOLE` sau write để tránh zero-fill <16 MiB, xóa rác nền `IOPOL_THROTTLE`, group-commit `F_FULLFSYNC`, save/restore RAM bỏ qua zero-pages bằng `mincore(2)` + `F_NOCACHE`. |
| **Đồ họa & Timer ổn định ở mức hệ thống** | `TimerWake.swift:10-299`, `RenderServer.swift:26-49`, `ScanoutPresenter.swift:90-114` | `TimerWake` dùng real-time thread bù lỗi WFI trễ của Apple Hypervisor; tách Venus/DXMT ra `virgl_render_server` cô lập lỗi GPU; zero-readback `MTLSharedEvent` cho scanout. |
| **An toàn cho AI Agent bài bản** | `GuestMarkup`, `AgentPointerOverlay.swift:12-219`, `HostFiles.swift:45-63, 202-234`, `RunnerControl.swift:60-91` | Đánh dấu `<guest-data>` chống prompt injection + budget 32 KiB; con trỏ AI nằm trên child window `ignoresMouseEvents` không dính vào screenshot; `stopAgent()` nhả sạch phím/chuột đang giữ trước khi trả quyền; kiểm tra symlink `O_NOFOLLOW_ANY`. |
| **Hệ sinh thái MCP & Accessibility phong phú** | `ToolDefinitions.swift:91-937` (46 tools), `ElementTools.swift:75-113`, `capture_wire.rs:1-28`, `MCPServer.swift:849-1080` | `screen_elements` đã có **incremental diff (`since: readId`)** và `mode: interactive/skeleton`; đã sẵn nền MCP `2026-07-28`, SSE, `subscriptions/listen`, `capture_wire.rs` dirty-rect 32×32 (trên Linux/macOS). |

---

## 2. Những điểm ĐÁNG CHÊ (Bottlenecks & Trải nghiệm tệ cần sửa ngay)

### Chê #1 — Ấn nhầm 1 phát là Pause Agent + Khóa chùm cả lệnh nền *(Ức chế nhất)*
- **Vị trí:** `Packages/OSMatesKit/Sources/OSMatesPresentation/SharedControl.swift:91-154`, `Packages/OSMatesCore/Sources/OSMatesDomain/AgentOperation.swift:119-201`, `Packages/OSMatesCore/Sources/OSMatesDomain/MachineLease.swift:31, 57-59`.
- **Vấn đề:**
  1. Bất kỳ cú click (`.press`) hay lướt cuộn (`.scroll` / `.gesture`) nào trên vùng display khi Agent đang lái đều lập tức trả `.takeControl`, ép pause toàn bộ phiên Agent — người dùng chỉ muốn bấm vào cửa sổ để xem hoặc lỡ chạm chuột là gãy luồng debug.
  2. `writeFiles`, `execute` (`vm_exec`), và `copy(.toGuest)` (`vm_push`) đều đặt `needsControl: true`, dùng chung 1 khóa lease với `input_actions`. Hễ lỡ pause UI là lệnh terminal nền & đẩy file cũng bị chặn đứng.
  3. Không có chế độ **Auto-Resume** sau khi người dùng thao tác xong; lease paused treo vĩnh viễn (`!isPaused && now >= expiresAt`) tới khi phải bấm tay **Resume Agent**.
  4. **Bug rò rỉ race condition trên `element_action`:** `RunnerGuestRequests.swift:8-17` không kiểm tra `refuseAgentInput()`, còn `VirtualMachineRunner.swift:2763-2785` chỉ `guard ... else { return }` êm khi `isPaused == true` rồi vẫn thực thi `act(action, with: agent)` xuống guest.

### Chê #2 — Full Screen vẫn hiện thanh toolbar / banner phía trên
- **Vị trí:** `Packages/OSMatesKit/Sources/OSMatesPresentation/FullScreenToolbarPreference.swift:15-18`, `Packages/OSMatesKit/Sources/OSMatesInterface/MachineWindow/ControlAccessory.swift:138`, `OSMatesWorker/MachineWindowController.swift:937-942`.
- **Vấn đề:**
  - `AlwaysShowsToolbarInFullScreen` mặc định là **`true`**, nên vào Full Screen vẫn bị chiếm một dải thanh điều khiển phía trên thay vì full màn hình Windows/Linux tràn viền.
  - `ControlAccessory` đặt `fullScreenMinHeight = height` cố định nên banner Agent luôn đè trên cùng cả trong Full Screen, chưa có chế độ "Pure Fullscreen / Compact Pill" cho người chỉ muốn nhìn màn hình guest.

### Chê #3 — RAM chỉ tăng không giảm (Không có Ballooning) & Budget GPU quá rộng cho máy 16–24 GB
- **Vị trí:** `Packages/OSMatesKit/Sources/OSMatesVirtualization/VirtualMachineConfigurationBuilder.swift:71`, `Packages/OSMatesKit/Sources/OSMatesHypervisor/GuestRAM.swift:8-28`, `EngineGraphics.swift:127-129`, `GPULimits.swift:34-49`.
- **Vấn đề:**
  - Hoàn toàn **chưa có Memory Ballooning** (`VZVirtioTraditionalMemoryBalloonDeviceConfiguration` chưa được gắn dù Apple Virtualization.framework hỗ trợ sẵn cho Linux!).
  - Mọi RAM page guest từng chạm (kể cả file cache nhàn rỗi) bị giữ resident/compressed trên Mac tới lúc tắt hẳn VM.
  - Windows 3D ép Stage-2 IPA 4 KiB (tăng 4× bảng trang) + `GPULimits` cho phép tới 2 GiB resource + 2 GiB mapped + 64 tiến trình con `virgl_render_server` + 4 vùng SHM giữ lại (`keptMappings = 4`).

### Chê #4 — Lag đồ họa & Bug `CADisplayLink` đốt CPU/MainActor khi cửa sổ đứng yên
- **Vị trí:** `Packages/OSMatesKit/Sources/OSMatesScanout/ScanoutView.swift:14, 56-59`, `AcceleratedDisplayView.swift:14`, `VirglBridge.c:594-642`, `RendererThread.swift:5-91`.
- **Vấn đề:**
  - **Bug thật:** `AcceleratedDisplayView` tạo `ScanoutView(source:)` với `refreshesItself: true`, gắn `CADisplayLink` chạy **liên tục 60–120Hz không bao giờ pause** kể cả khi cửa sổ bị che (occluded) hay màn hình đứng yên!
  - `osm_virgl_present` tạo/hủy `EGLImageKHR` + `GLuint` texture + `EGLSync` + `glBlitFramebuffer` qua ANGLE trên **mỗi frame**, và toàn bộ 3D + `glReadPixels` (chụp màn hình/stream) chen chúc trên **1 thread duy nhất** (`RendererThread`).
  - Thiếu preset **Low-Overhead Debug Mode** (tự hạ 1080p / cap 30–60Hz / tắt 3D khi chỉ cần chạy code & debug).

### Chê #5 — Pipeline cho AI đọc Real-Time còn chậm & thiếu push streaming
- **Vị trí:** `Packages/OSMatesCore/Sources/OSMatesMCP/ScreenshotEncoding.swift:24-62`, `ScreenTools.swift:141-201`, `ToolboxResources.swift:100-128`, `MachineTools.swift:1839-1867`, `VirtualMachineMachine.swift:911-921`, `HypervisorMachine.swift:1146-1158`.
- **Vấn đề:**
  1. **Double transcoding lãng phí:** Engine encode full framebuffer ra **PNG**, rồi `ScreenshotEncoding` lại **decode PNG -> CGImage -> resize CPU -> encode JPEG** cho mỗi lần AI gọi `screen_capture`.
  2. **OCR chậm & mù cache:** `screen_text` chạy Vision OCR **toàn màn hình full-size trước** rồi mới cắt lọc `region` sau, và không cache kết quả theo `frameId`.
  3. **Thiếu push real-time:** `ToolboxResources.swift:103` cố tình chặn subscribe `osmates://{vm}/screen`; `vm_logs` không có `offset`/`cursor` + `wait_seconds`; `MCPServer` chưa phát `notifications/message` khi `job_output` / `vm_logs` có dòng mới.
  4. **Không trả Dirty-Rect cho AI:** Host đã so sánh framebuffer ở `FrameChange` và Linux/macOS có grid 32×32 ở `capture_wire.rs`, nhưng AI không biết vùng tọa độ nào vừa thay đổi nên phải chụp & đọc lại cả màn hình.

### Chê #6 — Bug `vm_push` Windows `os error 32` & Trải nghiệm xin quyền copy rườm rà
- **Vị trí:** `osmates-agent/src/files.rs:121-132`, `GuestFileTransfer.swift:76-85`, `AgentAccess.swift:359-400, 680-689`, `ApprovalModel.swift:148`.
- **Vấn đề:**
  - `GuestFile.transferDepth = 4` gửi 4 chunk 512 KiB song song, và `files.rs` trên Windows mở trực tiếp file đích (`OpenOptions::new().write(true).open(&params.path)`) cho từng chunk. Khi đẩy `.exe`/`.dll` (như SEB), Defender/Explorer vừa chạm vào file là ăn ngay `ERROR_SHARING_VIOLATION (os error 32)`!
  - Popup copy luôn mặc định `"This Copy Only"` — chưa có mục cài đặt **Trusted Dev Workspace Folder** cố định để agent đẩy/kéo file trong dự án mượt mà không bật popup từng lần.

### Chê #7 — Auto-Snapshot đầu phiên gây khựng VM & Disk phân mảnh chỉ compact thủ công
- **Vị trí:** `VirtualMachineSupervisor+Leases.swift:32-86, 183-204`, `HypervisorMachine.swift:1434-1487`, `DiskImageFile.swift:189-256`.
- **Vấn đề:**
  - Mỗi phiên Agent mới bắt buộc đóng băng toàn bộ vCPU + `F_FULLFSYNC` + `clonefile` + 4 KiB APFS split (dù chỉ để chạy vài lệnh nhỏ).
  - Disk Windows dễ phân mảnh >140,000 mảnh nhưng `compact` chỉ có lệnh thủ công, không tự nhắc hoặc auto-compact khi VM tắt.

### Chê #8 — Không build/chạy được từ source ngoài team OSMates
- **Vị trí:** `Configs/Shared.xcconfig:4`, `OSMatesWorker/OSMatesWorker.entitlements:5-6`, `Packages/OSMatesCore/Sources/OSMatesXPC/PeerRequirements.swift:11-16`.
- **Vấn đề:** Hardcode `DEVELOPMENT_TEAM = D7HJ5TFYCU`, bundle ID `com.osmates.*`, bắt buộc `com.apple.developer.accessory-access.usb` (cần provisioning profile riêng của team gốc), và `TeamIdentifierMatchesCurrentProcess()` trong XPC làm bản ad-hoc tự build không kết nối được daemon.

---

## 3. Các thứ CỰC ĐÁNG LÀM THÊM cho bản Fork (High-Impact Roadmap)

1. **Fork Profile & Chạy song song an toàn:** Đổi namespace bundle ID / LaunchAgent / Mach service (ví dụ `com.dev.osmatefork.*` — đổi tên app & icon theo `TRADEMARKS.md`), tách hẳn khỏi `/Applications/OSMates.app` chính chủ để test an toàn.
2. **View-Only Shield + Dual-Lane Lease + Auto-Resume:** Giải quyết dứt điểm cơn ác mộng click nhầm pause Agent, cho phép người dùng vừa xài cửa sổ Windows vừa để AI chạy `vm_exec` / `vm_push` / đọc log song song.
3. **Pure Fullscreen Mode:** Mặc định ẩn toolbar trong Full Screen + tùy chọn thu gọn Agent Banner thành badge nhỏ ở góc (hoặc ẩn hẳn), trả lại 100% không gian màn hình Windows/Linux.
4. **RAM & Render Optimizer:** Bật `VZVirtioTraditionalMemoryBalloonDeviceConfiguration` cho Linux, vá bug `CADisplayLink` ở `ScanoutView`, thêm preset **Low-Overhead Debug** (1080p, 30/60Hz, GPULimits tiết kiệm RAM), tùy chọn tắt Auto-Snapshot cho Dev VM, và Auto-Compact khi phân mảnh vượt ngưỡng.
5. **AI Real-Time Debug Engine:** Chụp JPEG trực tiếp không qua PNG trung gian, crop trước khi OCR + cache theo `FrameID`, trả `changedRegion` (dirty-rect bounding box) trong `screen_wait`, thêm `offset`/`wait_seconds` cho `vm_logs`, live push qua MCP (`notifications/message` + debounced `/screen` subscription), và tool `vm_metrics` đọc CPU/RAM/top processes real-time.
6. **Zero-Friction File Transfer:** Vá `osmates-agent/src/files.rs` dùng staging file `.tmp` + atomic rename trên Windows (hết vĩnh viễn `os error 32`), cộng thêm cấu hình **Trusted Workspace Folders** lưu bền vững.
