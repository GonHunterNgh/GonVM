<p align="center">
  <img src=".github/images/gonvm-icon.svg" width="88" height="88" alt="GON VM icon">
</p>

<h1 align="center">GON VM</h1>

<p align="center">
  <strong>Máy ảo nhẹ, chạy ẩn cho AI Agent &amp; công việc hằng ngày trên Apple Silicon</strong>
</p>

<p align="center">
  <a href="README.md">English</a> · <strong>Tiếng Việt</strong>
</p>

<p align="center">
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-10B981.svg" alt="MIT License"></a>
  <img src="https://img.shields.io/badge/Platform-Apple%20Silicon%20(macOS%2026.4%2B)-0F172A.svg" alt="Apple Silicon macOS">
  <img src="https://img.shields.io/badge/Core-Swift%206.4%20%2B%20Rust-F05138.svg" alt="Swift 6.4 and Rust">
  <img src="https://img.shields.io/badge/MCP-47%20Tools-38BDF8.svg" alt="47 MCP Tools">
  <img src="https://img.shields.io/badge/Build-0%20Warnings%20%C2%B7%203%2C293%20Tests-16A34A.svg" alt="0 Warnings and 3293 Tests">
</p>

> **Ghi chú dự án:** **GON VM** (`GonVM`) là bản fork mã nguồn mở độc lập phát triển từ nhân ảo hóa [OSMates](https://github.com/osmates/osmates) theo giấy phép [MIT](LICENSE). Đây **không** phải ứng dụng OSMates chính thức và không liên kết với TablePro.

Chạy **Windows 11 ARM64**, **Linux**, và **macOS** trực tiếp trên chip Apple Silicon — tối ưu để máy Mac mát khi chạy nền, cho phép AI điều khiển Windows hoàn toàn ẩn mà không cướp chuột hay cửa sổ, và miễn phí 100% không thuê bao hằng năm.

---

## Điểm khác biệt nhìn thấy ngay

| **~3% CPU khi chạy nền** | **Tự trả lại 4 GB RAM** | **Chạy ẩn 100% cho AI** | **Miễn phí · MIT** |
|---|---|---|---|
| Giảm **65 lần** tải CPU khi Windows 11 để nền (`~202% → 3.1%`), máy Mac mát và đỡ hao pin. | Máy ảo 8 GB tự nhả tới **4 GB RAM** về lại cho macOS sau 30 giây rảnh, mở lên là trả lại RAM ngay. | AI tự bật máy, tự đăng nhập Windows bằng Keychain và thao tác ngầm — **0 cửa sổ, 0 icon Dock, 0 cướp focus**. | Không thu phí hằng năm, mở đủ snapshot/CLI, tự build cài đặt trên máy không cần Apple Developer ID. |

---

## Hiệu quả thực tế (Đo trực tiếp trên Apple M5)

Đo trên **Apple M5 · 24 GB Unified Memory · macOS 27.2.1** với **Windows 11 Pro 26H2 ARM64** (4 vCPU / 8 GB RAM):

| Điều bạn cảm nhận trực tiếp | Trước tối ưu (Bản gốc) | Trên GON VM | Kết quả thực tế |
|---|---:|---:|---|
| **Tải CPU khi Windows 11 chạy nền** | `~202%` (máy nóng, hao pin nhanh) | **`3.1%`** (`0` idle wakeup/giây) | **Nhẹ gấp 65×** — mở VM cả ngày vẫn êm |
| **RAM trả lại cho macOS khi VM rảnh (VM 8 GB)** | `0 GB` (ôm cứng 8.1 GB RAM) | **Trả lại `4.0 GB`** (`2 GB` sau 15s → `4 GB` sau 30s) | **Giảm 50% RAM giữ cứng** lúc không dùng |
| **Bộ nhớ đồ họa 3D khi cửa sổ đang ẩn** | `487 MB` (20 tiến trình GPU nền) | **`~1.2 MB`** (`0%` CPU) | **Giảm >99% VRAM/RAM đồ họa nền** |
| **Lỗi ẩn đốt CPU sau khi AI đọc nút Windows** | `102–179%` CPU suốt 9 phút liên tục | **`~0%`** (chỉ tốn `0.06s` CPU) | **Chấm dứt hẳn** tình trạng máy đột nhiên nóng |
| **Khởi động ẩn & tự đăng nhập Windows** | Mở tay & gõ mật khẩu mỗi lần | **`27 giây` boot + `11 giây` tự login Keychain** | Không cần chạm tay, không lưu mật khẩu trần |
| **Tốc độ AI nhìn màn hình & đọc giao diện** | Nén ảnh `23.5 ms` + gọi rời từng bước | **Nén ảnh `3.2 ms`** (**nhanh gấp 7.4×**) · đọc UI **`62 ms`** | AI thao tác mượt, giảm hẳn độ trễ |

<details>
<summary><strong>Chi tiết kỹ thuật &amp; Micro-Benchmarks (3,293 bài test · 0 compiler warning)</strong></summary>

Đo bằng [`scripts/test/benchmark-fork.sh`](scripts/test/benchmark-fork.sh) (`Swift 6.4.2 release`). Bảng đầy đủ nằm tại [`reports/benchmark-fork.md`](reports/benchmark-fork.md).

- **Log thu hồi RAM thực tế trên Windows 11:** `Idle memory reclaim settled (deepIdle, target 4096 MiB): inflatedPages=1048576, reclaimedHostPages=262092, reclaimedMiB=4095`; bộ nhớ graphics unmapped giảm `41 MB → 1.05 MB` (`-96.8%`); `virgl_render_server` còn `1,184 KB`; `osmatesd` `18 MB`.
- **Nén ảnh chụp màn hình (`2560×1440`, 20 lần):** `23.52 ms` (nén PNG → giải mã → JPEG) → **`3.19 ms`** (trực tiếp `CGImage` → JPEG), **nhanh gấp `7.37×`** (`60,354 B`).
- **Quét vùng màn hình đổi (`FrameDiffBox`, `3416×1972` BGRA):** **`1.11 ms`** (`160×96@(800,384)`, chỉ `0.228%` khung hình).
- **Cache OCR (`OCRFrameCache`, 10,000 lượt đọc):** **`0.020 µs`** (`20 ns`) thay vì chạy lại Vision OCR (`80–250 ms`).
- **Ghi file nguyên tử (`16 MiB`, kiểm tra SHA-256):** **`5.32 ms`** (`3,009.4 MiB/s`), chống lỗi khóa file Defender (`FILE_SHARE_READ | WRITE | DELETE`).
- **Kiểm thử tự động:** **0 compiler warning** trên cả 6 target Release; **2,467 / 2,467** Swift tests (235 suites), **826 / 826** Rust guest-agent tests, **216 / 216** schema checks, payload 47 MCP tools gọn trong `53,737 / 64,000 B`.

</details>

---

## So sánh GON VM với các phần mềm máy ảo lớn trên macOS

Bảng đối chiếu thẳng thắn giữa **GON VM** và các lựa chọn phổ biến nhất trên **Apple Silicon**:

| Tiêu chí | **GON VM** | **Parallels Desktop** | **VMware Fusion (Pro)** | **UTM (Apple VZ / QEMU)** | **OSMates (Bản gốc)** |
|---|---|---|---|---|---|
| **Chi phí & Giấy phép** | **Miễn phí, mã nguồn mở (MIT)** | Thuê bao ~USD 100–150/năm (bản Standard khóa CLI/snapshot) | Miễn phí cá nhân (đóng nguồn, Broadcom) | Miễn phí, mã nguồn mở | Thương mại / đóng một phần |
| **AI điều khiển & Chạy ẩn (Stealth)** | **Dẫn đầu** — 47 MCP tools, boot ẩn 0 cửa sổ/0 Dock, login Keychain, `⌘⇧C` không gián đoạn, batch macro 1 lượt gọi, UIA 62 ms | Không có native (phải dùng AppleScript/VNC khá dễ lỗi) | Không có native (chỉ có CLI `vmrun` cơ bản) | Không có native | Có nền MCP nhưng thiếu Stealth mặc định, Keychain login, Explicit Takeover và dính lỗi đốt CPU 9 phút |
| **CPU chạy nền Windows 11** | **~3.1% (`0` idle wakeup)** | ~5–10% (rất tốt) | ~10–25% (nặng nền hơn) | ~8–15% (QEMU cao hơn nhiều) | ~50–202% (giữ `.latencyCritical` cố định, poll 1 kHz) |
| **Tự nhả RAM Windows khi rảnh** | **Mạnh** — VIRTIO 1.3 `VirtioBalloon` 2 nấc (trả lại **4 GB** trên VM 8 GB; mặc định bật trên Linux) | **Tốt nhất** — driver quản lý bộ nhớ Windows ARM độc quyền | Trung bình (giữ RAM khá lâu) | Trung bình (Linux VZ có balloon; QEMU tốn RAM) | Chưa có `VirtioBalloon` trên `OSMatesHypervisor` |
| **Đồ họa 3D & Game nặng (DirectX)** | Khá–Tốt (Direct3D 9–12 / Vulkan qua DXMT/ANGLE Metal — mượt cho UI, trình duyệt, dev, SEB) | **Tốt nhất** — driver DirectX 11/12 độc quyền cho game 3D & CAD nặng | Khá (DX11 trên Metal, cập nhật chậm hơn Parallels) | Cơ bản (chủ yếu 2D / 3D hạn chế trên Windows) | Chung nền đồ họa nhưng tốn RAM nền hơn |
| **Trải nghiệm macOS & Sharing** | Rất tốt (`Apps-Only`, clipboard 2 chiều, kéo thả, `Z:\MacShare` tự hồi phục `VirtioFsSvc`, Pure Fullscreen, login Keychain 1-click, đổi Light/Dark) | **Tốt nhất** — Coherence cực mượt, Touch ID, máy in, Bluetooth, webcam | Tốt (nhưng đã bỏ Unity trên bản Apple Silicon mới) | Cơ bản (SPICE clipboard/share dễ rớt, không có Coherence) | Nền tảng tốt nhưng hay cướp focus và thiếu tự hồi phục share |
| **Snapshot & Dung lượng đĩa** | **APFS CoW tức thời** (`0 GB` chênh lệch ban đầu, tự xoay vòng mỗi ngày giữ 5 bản, compact đĩa, hiển thị rõ dung lượng thật) | Nhanh nhưng giới hạn ở bản Standard | Đầy đủ snapshot nhưng file `.vmwarevm` dễ phình to | Hạn chế snapshot native trên Apple VZ | Chung nền APFS (GON VM sửa lỗi giữ thừa snapshot) |
| **Cắm USB vật lý (Passthrough)** | Hạn chế ở bản tự build ad-hoc (macOS khóa quyền `accessory-access.usb` cho chứng chỉ Apple Developer trả phí) | **Tốt nhất** (USB, SmartCard, tay cầm, webcam) | **Mạnh** (USB + mạng ảo VLAN doanh nghiệp phức tạp) | Trung bình (ổn trên QEMU, hạn chế trên VZ) | Có trên bản ký Developer ID |
| **Chạy OS x86_64 cũ** | Thuần ARM64 (Windows 11 ARM chạy app x86/x64 qua Microsoft Prism) | ARM64 + Prism (giả lập x86 thử nghiệm rất chậm) | ARM64 + Prism | **Tốt nhất** — giả lập QEMU x86_64 đầy đủ cho OS cổ | Thuần ARM64 |

> **Tóm tắt lựa chọn thực tế:**
> - **Chọn GON VM** khi bạn cần **AI tự chạy ẩn trên Windows 11**, máy ảo **nhẹ CPU/RAM** cho học tập, thi cử (SEB), văn phòng, lập trình và **không muốn trả phí thuê bao**.
> - **Chọn Parallels Desktop** khi bạn cần **chơi game 3D nặng (DX12)** hoặc dùng **Coherence + ngoại vi/Touch ID** kiểu doanh nghiệp.
> - **Chọn VMware Fusion** khi cần **cắm USB vật lý** hoặc mô phỏng mạng ảo nhiều VLAN; **chọn UTM** khi cần cài hệ điều hành **x86 cũ**. *(Nếu chỉ chạy Linux/Docker không cần Windows GUI, OrbStack hoặc Tart vẫn là lựa chọn chuyên biệt rất nhẹ.)*

---

## Tính năng chính

### 1. Stealth Mode, Chống cướp Focus & Explicit Takeover (`⌘⇧C`)
- **Chạy ẩn mặc định cho AI:** VM do agent bật chạy ở chế độ `.accessory` (không hiện cửa sổ, không nhảy Dock, không cướp focus ứng dụng đang mở), giữ hiệu năng boot tối đa cho tới khi guest agent kết nối, và chỉ bật cửa sổ cho bạn xem khi gọi `control_release(show_window: true)`.
- **Chạm nhầm không làm dừng agent & không bị bẫy tự-pause 30s:** Mặc định bật `TakeoverPolicy.explicit` (`⌘⇧C` mới giành quyền điều khiển) nên click/cuộn chuột nhầm chỉ hiện thông báo mờ chứ không ngắt phiên agent. Rule cũ tự-pause 30 giây sau input người dùng cũng đã được tắt ở chế độ explicit — bạn vừa dùng Windows xong gọi agent là chạy ngay, không bị hỏi *Resume Agent*.
- **Điều khiển 2 làn (Dual-Lane) & Tự động trả quyền:** Các lệnh nền (`vm_exec`, `vm_push`, `vm_write_file`, `screen_capture`) vẫn chạy ngay cả khi bạn đang giữ chuột/phím; có thêm tùy chọn **Auto-Resume Agent** (`30s`/`60s`/`120s`) trong `Settings > Agents`.

### 2. Đăng nhập Keychain 1-click, Tiện ích Windows & Sharing tự phục hồi
- **1-Click Keychain Sign-In (`Machine > Sign In from Keychain`):** Tự bật khi Windows hoặc macOS guest đã kết nối agent, lấy mật khẩu trực tiếp từ macOS Keychain (`gonvm.vm.password`) mà không lưu mật khẩu trong code hay giao diện.
- **Đổi nhanh Light / Dark Mode cho Windows (`View > Windows Light Mode / Dark Mode`):** Cập nhật đồng bộ `AppsUseLightTheme` và `SystemUsesLightTheme` cho tài khoản người dùng đang đăng nhập (`HKEY_USERS\S-1-5-21-*`) và làm mới Explorer ngay.
- **Sharing liên tục ổn định:** Clipboard 2 chiều (hỗ trợ `CF_DIB` trên Windows, tự reconnect), Drag & Drop, và thư mục chia sẻ `virtio-fs` (`Z:\MacShare`) mở khóa I/O trên `FUSEServer` (`F_BARRIERFSYNC`) kèm tự khởi động lại dịch vụ `VirtioFsSvc` sau khi Mac ngủ dậy.
- **Hiển thị rõ dung lượng APFS CoW & Auto-Compact:** Tách rõ phần dung lượng thực tế có thể giải phóng (`Frees <size>`) với dung lượng cấp phát chia sẻ CoW, kèm tùy chọn **Auto-compact disk on shut down** (`AutoCompactOnStop`).

### 3. 47 MCP Tools & Tối ưu sâu cho AI Agent
- **Gộp chuỗi thao tác trong 1 lượt gọi (`input_actions`):** Kết hợp click, gõ phím, `paste`, `wait_ms`, `wait_screen` (`changed`/`stable`, có báo `waitTimeouts`), và trả kèm ảnh JPEG `screenshot` + tọa độ vùng đổi `changedRegion` ngay trong 1 lần gọi MCP.
- **Tối ưu thị giác & truyền file:** Nén trực tiếp `CGImage` → JPEG (`7.4×`), phát hiện vùng đổi `32×32`, cache OCR, đọc cây UIA theo lô (`TreeScope_Children`, `62 ms`), `BufReader` 64 KiB, ghi file nguyên tử trả luôn mã SHA-256 ở bước `file/commit`, và cache file handle giúp giảm Defender quét lặp.

### 4. Tiết kiệm CPU/RAM/GPU & Dọn dẹp Windows 11 sạch
- **Hạ tải CPU tự động khi ẩn:** Tự bỏ `.latencyCritical`, giãn `TimerWake` (`4 ms → 32–250 ms`) và hạ QoS vCPU khi ẩn rảnh; tự khôi phục toàn tốc ngay khi mở cửa sổ, có âm thanh, hoặc có agent chạy.
- **Thu hồi RAM 2 nấc & Dọn VRAM nền:** `VirtioBalloon` + `HostMemoryReclaimer` thu hồi `25%` RAM sau 15 giây và `50%` sau 30 giây ẩn sâu (tự trả lại ngay khi mở app nhờ `DEFLATE_ON_OOM`), giải phóng vùng đệm GPU, giảm ~96 MiB bộ đệm NVMe và bật `F_NOCACHE` tránh nhân đôi cache đĩa trong RAM macOS.
- **Script dọn Windows 11 ARM64 an toàn:** [`scripts/windows/clean-win11-arm.ps1`](scripts/windows/clean-win11-arm.ps1) (thuần ASCII, không BOM) gỡ bloatware, telemetry, hibernation nhưng **giữ nguyên Windows Defender, WebView2, .NET và Safe Exam Browser (SEB)**; kèm file cài đặt tự động [`scripts/windows/autounattend-clean-arm64.xml`](scripts/windows/autounattend-clean-arm64.xml).

---

## Cài đặt, Build & Đóng gói `.dmg` (Apple Silicon)

**Yêu cầu:** Máy Mac Apple Silicon, macOS 26.4+ (khuyên dùng macOS 27), Xcode 27.1+, [rustup](https://rustup.rs), Homebrew. Không cần tài khoản Apple Developer trả phí.

```sh
git clone https://github.com/GonHunterNgh/GonVM.git
cd GonVM

# 1. Cài công cụ build native
brew install autoconf automake libtool meson ninja cmake pkgconf llvm spirv-llvm-translator spirv-tools

# 2. Chuẩn bị XCFrameworks nội bộ (libtpms + CVirgl + renderer dylibs)
sh scripts/build/bootstrap-local-frameworks.sh

# 3. Build và cài đặt /Applications/GON VM.app (ký ad-hoc + đăng ký LaunchAgent)
make local-install

# 3b. Build tăng dần cực nhanh khi chỉ sửa code Swift/worker
make local-fast

# 4. Đóng gói file cài đặt .dmg (.build/dmg/GonVM-<version>-arm64.dmg)
make local-dmg
# Hoặc build + đóng gói 1 lệnh:
sh scripts/build/make-dmg.sh --build
```

### Cấu hình nhanh sau khi cài
1. **Kết nối AI Agent (Antigravity, Claude Code, Codex, Cursor, OpenCode):** Trỏ trực tiếp MCP command tới `/Applications/GON VM.app/Contents/Helpers/osmates mcp` (không bọc qua proxy trung gian để giữ chữ ký Team ID và quyền duyệt vĩnh viễn `--for always`).
2. **Bật đăng nhập tự động Keychain:** Lưu mật khẩu VM vào macOS Keychain với service `gonvm.vm.password` và account trùng tên VM (ví dụ `Windows 11`).
3. **Bật thu hồi RAM động cho Windows:** Mở **Settings > General** (hoặc **Machine Settings > Hardware**), bật **Dynamic Windows RAM Reclaim (VirtIO Balloon)** và **Aggressive Idle RAM Reclaim** (sau khi đã cài driver `virtio-win` Balloon trong Windows).
4. **Dọn Windows 11 mới cài:** Mở PowerShell với quyền Administrator trong Windows 11 và chạy:
   ```powershell
   powershell -ExecutionPolicy Bypass -File .\clean-win11-arm.ps1
   ```

---

## Tài liệu tham khảo & Giấy phép

- [`README.md`](README.md) — English documentation.
- [`AUDIT_NOTES.md`](AUDIT_NOTES.md) · [`PLAN.md`](PLAN.md) · [`reports/benchmark-fork.md`](reports/benchmark-fork.md)
- [`docs/architecture.md`](docs/architecture.md) · [`docs/threat-model.md`](docs/threat-model.md)
- **Giấy phép:** [MIT License](LICENSE) — Nhân gốc từ [OSMates](https://github.com/osmates/osmates) (`Copyright (c) 2026 TablePro`); các nâng cấp GON VM thuộc bản quyền `Copyright (c) 2026 Nguyen Thoai (GonHunterNgh)`. Xem thêm [TRADEMARKS.md](TRADEMARKS.md) và [ThirdParty/README.md](ThirdParty/README.md#licenses-and-notices).
