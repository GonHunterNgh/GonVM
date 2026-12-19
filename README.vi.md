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

Chạy **Windows 11 ARM64**, **Linux**, và **macOS** trực tiếp trên chip Apple Silicon — tối ưu để máy Mac mát khi chạy nền, cho phép AI điều khiển Windows hoàn toàn ẩn mà không cướp chuột hay cửa sổ, và miễn phí 100% theo giấy phép MIT.

---

## Điểm nổi bật

| **~3.1% CPU khi chạy nền** | **Tự trả lại tới 4 GB RAM** | **Chạy ẩn 100% cho AI** | **Miễn phí · MIT** |
|---|---|---|---|
| Khi Windows 11 chạy nền ẩn, máy ảo chỉ dùng **`~3.1%` CPU host** với `0` idle wakeup/giây — máy Mac mát và đỡ hao pin. | Máy ảo Windows 11 cấu hình 8 GB tự trả tối đa **4 GB RAM** về cho macOS sau 30 giây rảnh (khi bật VirtIO Balloon) và cấp lại ngay khi mở cửa sổ. | AI tự khởi động, tự đăng nhập Windows qua macOS Keychain và thao tác ngầm — **0 cửa sổ, 0 icon Dock, 0 cướp focus**. | Không thuê bao hằng năm, đầy đủ snapshot/CLI/MCP, tự build cài đặt tại máy không cần tài khoản Apple Developer trả phí. |

---

## Quá trình thực thi & Số liệu đo thực tế

Ghi nhận trực tiếp theo đúng vòng đời một phiên sử dụng **Windows 11 Pro 26H2 ARM64** (4 vCPU / 8 GB RAM, bật tăng tốc 3D Metal) trên **Apple M5 · 24 GB Unified Memory**:

| Giai đoạn sử dụng | Cách GON VM vận hành thực tế | Số liệu đo được |
|---|---|---|
| **1. Khởi động ẩn (Stealth Cold Boot)** | Khởi chạy ở chế độ `.accessory` (không bật cửa sổ, không nhảy Dock, không cướp focus), giữ toàn bộ hiệu năng CPU tới khi guest agent kết nối xong. | **`27 giây`** từ lúc tắt hoàn toàn tới khi agent sẵn sàng |
| **2. Đăng nhập tự động (Keychain)** | Tự nhập mật khẩu vào màn hình khóa từ macOS Keychain (`gonvm.vm.password`), không lưu mật khẩu trần trong prompt hay file cấu hình. | **`11 giây`** vào thẳng màn hình Desktop |
| **3. Đang thao tác & AI điều khiển** | Nén ảnh trực tiếp `CGImage` → JPEG, đọc cây giao diện Windows UIA theo lô (`TreeScope_Children`), gộp chuỗi click/gõ/chờ/chụp trong 1 lượt gọi MCP. Click hoặc cuộn chuột nhầm vào cửa sổ VM không làm dừng agent (`⌘⇧C` Explicit Take Control). | **`3.2 ms`** nén ảnh · **`62 ms`** đọc UI Windows · **`~0%`** spin sau khi đọc UI |
| **4. Chạy nền nhẹ (Sau 15 giây rảnh)** | Khi cửa sổ ẩn và không có agent hay âm thanh hoạt động: tự bỏ `.latencyCritical`, giãn `TimerWake` (`32–250 ms`), hạ QoS vCPU và kích hoạt thu hồi RAM nấc 1 (`75%`). | Trả **`2.0 GB` RAM** về macOS · CPU hạ về **`~3.1%`** (`IDLEW = 0`) |
| **5. Ẩn sâu (Sau 30 giây rảnh)** | Kích hoạt thu hồi RAM nấc 2 (`50%` khi bật `VirtIO Balloon` + driver `virtio-win` trong Windows) và giải phóng bộ đệm GPU không dùng. Khi bạn mở lại cửa sổ hoặc gọi agent, CPU và RAM khôi phục 100% ngay lập tức. | Trả **`4.0 GB` RAM** (`4,095 MiB`) · GPU render server còn **`~1.2 MB`** (giảm `96.8%` bộ nhớ đồ họa unmapped) |
| **6. Tắt máy & Snapshot APFS CoW** | Tắt sạch qua ACPI; snapshot APFS Copy-on-Write tức thời (`0 GB` chênh lệch ban đầu), tự xoay vòng mỗi ngày giữ 5 bản gần nhất, tùy chọn tự compact đĩa khi phân mảnh. | **`12–14 giây`** tắt máy sạch |

*Lưu ý: Số liệu đo trên máy test Apple M5 chạy Windows 11 Pro 26H2 ARM64; kết quả thực tế có thể thay đổi tùy cấu hình phần cứng, phiên bản macOS/Windows và ứng dụng đang mở trong máy ảo.*

<details>
<summary><strong>Thông số kỹ thuật &amp; Micro-Benchmarks (3,293 bài test · 0 compiler warning)</strong></summary>

Đo bằng [`scripts/test/benchmark-fork.sh`](scripts/test/benchmark-fork.sh) (`Swift 6.4.2 release`). Báo cáo chi tiết nằm tại [`reports/benchmark-fork.md`](reports/benchmark-fork.md).

- **Log thu hồi RAM & GPU ở trạng thái ẩn sâu:** `Idle memory reclaim settled (deepIdle, target 4096 MiB): inflatedPages=1048576, reclaimedHostPages=262092, reclaimedMiB=4095`; bộ nhớ graphics unmapped `41 MB → 1.05 MB` (`-96.8%`); `virgl_render_server` `1,184 KB`; daemon `18 MB`; tiến trình UIA resident sau `+70s` rảnh chỉ tiêu tốn `0.0625s` CPU.
- **Nén ảnh màn hình trực tiếp (`2560×1440`, 20 lượt):** **`3.19 ms`** (`60,354 B` JPEG, so với `23.52 ms` khi qua trung gian PNG).
- **Quét vùng thay đổi (`FrameDiffBox`, `3416×1972` BGRA):** **`1.11 ms`** (`160×96@(800,384)`, `0.228%` diện tích khung hình).
- **Cache OCR (`OCRFrameCache`, 10,000 lượt truy vấn):** **`0.020 µs`** (`20 ns`) so với `80–250 ms` mỗi lần chạy Vision OCR.
- **Ghi file nguyên tử (`16 MiB`, kiểm tra SHA-256):** **`5.32 ms`** (`3,009.4 MiB/s`), mở file chia sẻ `FILE_SHARE_READ | WRITE | DELETE` kết hợp cache file handle.
- **Kiểm thử tự động:** **0 compiler warning** trên cả 6 target Release; **2,467 / 2,467** Swift tests (235 suites), **826 / 826** Rust guest-agent tests, **216 / 216** schema checks, và payload 47 MCP tools gọn trong `53,737 / 64,000 B`.

</details>

---

## So sánh với các phần mềm máy ảo lớn trên macOS

Đối chiếu thực tế trên **Apple Silicon**:

| Tiêu chí | **GON VM** | **OSMates (bản gốc v0.6.0)** | **Parallels Desktop** | **VMware Fusion (Pro)** | **UTM (Apple VZ / QEMU)** |
|---|---|---|---|---|---|
| **Chi phí & Giấy phép** | **Miễn phí, mã nguồn mở (MIT)** | Miễn phí, mã nguồn mở (MIT) | Thuê bao ~USD 100–150/năm (bản Standard khóa CLI/snapshot) | Miễn phí cá nhân (đóng nguồn) | Miễn phí, mã nguồn mở |
| **AI điều khiển & Chạy ẩn (Stealth)** | **Tích hợp sẵn** — 47 MCP tools, boot ẩn (`27s`), login Keychain (`11s`), `⌘⇧C` không tự-pause 30s, batch macro 1 lượt, UIA `62 ms`, JPEG `3.19 ms` | 47 MCP tools, mở cửa sổ/Dock bình thường, chạm nhầm làm dừng agent, PNG→JPEG `23.52 ms`, chưa có batch macro | Không có native (phải dùng AppleScript/VNC) | Không có native (chỉ có CLI `vmrun` cơ bản) | Không có native |
| **CPU chạy nền Windows 11** | **~3.1%** (`IDLEW = 0` khi ẩn) | Cao hơn khi chạy nền (chưa giãn `TimerWake`/hạ QoS vCPU; helper UIA cũ có lúc kẹt `100%+` 1 vCPU) | ~5–10% (rất tốt) | ~10–25% (nặng nền hơn) | ~8–15% (cao hơn khi chạy QEMU) |
| **Thu hồi RAM động** | VIRTIO 1.3 `VirtioBalloon` 2 nấc (trả tới **4 GB** trên VM Windows 8 GB khi cài `virtio-win`; mặc định trên Linux) + dọn GPU (`-96.8%`) | Cấp phát RAM tĩnh (chưa có `VirtioBalloon` / dọn GPU khi rảnh sâu) | **Mạnh nhất** — driver bộ nhớ Windows ARM độc quyền | Trung bình (giữ RAM cấp phát khá lâu) | Trung bình (Linux VZ có balloon; QEMU nặng hơn) |
| **Đồ họa 3D & Game nặng** | Khá–Tốt (Direct3D 9–12 / Vulkan qua VirtIO-GPU 3D + DXMT/ANGLE — mượt cho UI, trình duyệt, lập trình, văn phòng) | Khá–Tốt (Direct3D 9–12 / Vulkan qua VirtIO-GPU 3D + DXMT/ANGLE) | **Mạnh nhất** — driver DirectX 11/12 độc quyền cho game 3D & CAD nặng | Khá (DX11 trên Metal) | Cơ bản (chủ yếu 2D / 3D hạn chế trên Windows) |
| **Tích hợp macOS & Sharing** | `Apps-Only`, clipboard 2 chiều (`CF_DIB` + tự reconnect), kéo thả, `Z:\MacShare` tự hồi phục `VirtioFsSvc`, Pure Fullscreen, login Keychain 1-click, đổi nhanh Light/Dark | `Apps-Only`, clipboard, kéo thả, `virtio-fs` (chưa tự hồi phục sau sleep), chưa có menu Keychain login hay Light/Dark | **Mạnh nhất** — Coherence, Touch ID, máy in, Bluetooth, webcam | Tốt (đã bỏ Unity trên bản Apple Silicon mới) | Cơ bản (SPICE clipboard/share kém ổn định, không có Coherence) |
| **Snapshot & Đĩa** | **APFS CoW tức thời** (`0 GB` chênh lệch lúc chụp, xoay vòng 5 bản/ngày, tùy chọn tự compact khi tắt, hiện rõ `Frees <size>`) | APFS CoW (compact thủ công, chưa tự xoay vòng mỗi ngày/hiển thị dung lượng giải phóng thật) | Nhanh nhưng bị giới hạn ở bản Standard | Đầy đủ snapshot (file `.vmwarevm` dễ phình lớn) | Hạn chế snapshot native trên Apple VZ |
| **Cắm USB vật lý (Passthrough)** | Hạn chế ở bản tự build ad-hoc (macOS giới hạn quyền `accessory-access.usb` cho chứng chỉ Apple Developer trả phí) | Chỉ có ở bản chính thức đã ký Apple Developer (`accessory-access.usb`) | **Mạnh nhất** (USB, SmartCard, tay cầm, webcam) | **Mạnh** (USB + mạng ảo VLAN doanh nghiệp) | Trung bình (ổn trên QEMU, hạn chế trên VZ) |
| **Giả lập OS x86_64 cũ** | Thuần ARM64 (Windows 11 ARM chạy app x86/x64 qua Microsoft Prism) | Thuần ARM64 (Windows 11 ARM + Prism) | ARM64 + Prism (giả lập x86 thử nghiệm rất chậm) | ARM64 + Prism | **Mạnh nhất** — giả lập QEMU x86_64 đầy đủ cho OS cổ |

> **Gợi ý chọn thực tế:**
> - **GON VM** phù hợp khi bạn cần **AI tự thao tác ẩn trên Windows 11**, máy ảo **nhẹ CPU/RAM** cho học tập, văn phòng, lập trình, kiểm thử và **miễn phí hoàn toàn**.
> - **Parallels Desktop** vẫn vượt trội nếu bạn chơi **game 3D nặng (DX12)** hoặc cần **Coherence & thiết bị ngoại vi** 1-click.
> - **VMware Fusion** mạnh về **USB passthrough và mạng ảo VLAN phức tạp**; **UTM** phù hợp khi cần cài **hệ điều hành x86 cũ**. *(Nếu chỉ chạy Linux/Docker không cần giao diện Windows, OrbStack hoặc Tart là lựa chọn chuyên biệt gọn nhẹ.)*

---

## Tính năng cốt lõi

- **Chạy ẩn & Điều khiển an toàn (`⌘⇧C`):** VM do AI mở chạy ngầm dưới dạng `.accessory`, không cướp focus. Chế độ mặc định `TakeoverPolicy.explicit` chặn click/cuộn nhầm làm dừng agent và tắt hẳn cơ chế tự-pause 30 giây sau khi người dùng vừa thao tác — gọi agent là chạy ngay không cần bấm *Resume Agent*. Điều khiển 2 làn giữ lệnh nền (`vm_exec`, `vm_push`, `screen_capture`) thông suốt ngay cả khi bạn đang giữ chuột/phím, kèm tùy chọn **Auto-Resume Agent** (`30s`/`60s`/`120s`).
- **Đăng nhập Keychain 1-click & Tiện ích Windows:** `Machine > Sign In from Keychain` đăng nhập trực tiếp Windows/macOS mà không lộ mật khẩu; `View > Windows Light Mode / Dark Mode` đổi giao diện sáng/tối ngay lập tức; `View > Use Retina (2×)` bật/tắt độ phân giải HiDPI.
- **Sharing liên tục tự phục hồi:** Clipboard 2 chiều (hỗ trợ `CF_DIB` trên Windows, tự reconnect), kéo thả file, và thư mục chia sẻ `virtio-fs` (`Z:\MacShare`) mở khóa I/O trên `FUSEServer` (`F_BARRIERFSYNC`) kèm tự khởi động lại `VirtioFsSvc` sau khi Mac ngủ dậy.
- **47 MCP Tools & Rust Guest Agent tốc độ cao:** Gộp chuỗi thao tác trong 1 lượt gọi `input_actions` (`wait_ms`, `wait_screen`, `paste`, `screenshot`, `changedRegion`, `waitTimeouts`), `BufReader` 64 KiB, đọc UIA Windows theo lô (`TreeScope_Children`), ghi file nguyên tử trả luôn SHA-256 ở `file/commit`, và cache file handle.
- **Quản lý tài nguyên thích ứng:** `VirtioBalloon` + `HostMemoryReclaimer` 2 nấc (`Settings > General` & `Machine Settings > Hardware`), chọn `PerformanceProfile` (`Standard` / `Light 30 Hz`), `F_NOCACHE` cho NVMe, hiển thị minh bạch dung lượng giải phóng thật APFS CoW (`Frees <size>`), tùy chọn **Auto-compact disk on shut down**, và script dọn Windows 11 ARM64 thuần ASCII ([`scripts/windows/clean-win11-arm.ps1`](scripts/windows/clean-win11-arm.ps1)) giữ nguyên Windows Defender, WebView2 và .NET.

---

## Yêu cầu hệ thống & Cài đặt (Apple Silicon)

- **Người dùng bình thường (tải file `.dmg` từ mục Releases):** **Không cần Xcode, Rust hay Homebrew** — chỉ cần máy Mac Apple Silicon chạy **macOS 26.4+**. *(Vì bản tự đóng gói ký ad-hoc không trả phí notarize của Apple, nếu lần đầu mở bị macOS cảnh báo thì chạy `xattr -dr com.apple.quarantine "/Applications/GON VM.app"` hoặc bấm cho phép trong Cài đặt hệ thống → Quyền riêng tư & Bảo mật.)*
- **Chỉ khi tự build từ mã nguồn (`make local-install`):** Mới cần **Xcode 27.1+**, [rustup](https://rustup.rs) và Homebrew. Build tại máy với chữ ký ad-hoc (`Configs/LocalFork.xcconfig`), không cần chứng chỉ Apple Developer trả phí.

> **Vì sao yêu cầu macOS 26.4+?** App dùng trực tiếp các API & entitlement bảo mật mới của Apple từ dòng macOS 26: chạy helper `arm64e` với Enhanced Security (`26.4`), Metal `MTLDevice.supportsPlacementSparse` cho đồ họa 3D Windows (`26.4`), và SwiftUI `visibilityPriority` (`26.1`). Bốn tính năng mới hơn (USB passthrough, 3D/decode video Linux trên Apple VZ, Secure Boot Linux trên VZ, và cài macOS tự động) yêu cầu **macOS 27** và đã được bọc `@available` để máy `26.4+` vẫn mở app bình thường ([`docs/adr/0221-current-and-previous-macos.md`](docs/adr/0221-current-and-previous-macos.md)).

```sh
git clone https://github.com/GonHunterNgh/GonVM.git
cd GonVM

# 1. Cài công cụ build native
brew install autoconf automake libtool meson ninja cmake pkgconf llvm spirv-llvm-translator spirv-tools

# 2. Chuẩn bị XCFrameworks nội bộ
sh scripts/build/bootstrap-local-frameworks.sh

# 3. Build và cài đặt /Applications/GON VM.app (ký ad-hoc + LaunchAgent + ~/.local/bin/gonvm)
make local-install

# 3b. Build tăng dần nhanh khi chỉ sửa code Swift/worker
make local-fast

# 4. Đóng gói file cài đặt .dmg (.build/dmg/GonVM-<version>-arm64.dmg) bằng hdiutil
make local-dmg
# Hoặc build + đóng gói trong 1 lệnh:
sh scripts/build/make-dmg.sh --build
```

### Cấu hình nhanh sau khi cài
1. **Kết nối AI Agent (Antigravity, Claude Code, Codex, Cursor, OpenCode):** Trỏ trực tiếp lệnh MCP tới `/Applications/GON VM.app/Contents/Helpers/osmates mcp` (hoặc `~/.local/bin/gonvm mcp`) — không bọc qua proxy trung gian để giữ chữ ký Team ID và quyền duyệt vĩnh viễn `--for always`.
2. **Đăng nhập tự động bằng Keychain:** Lưu mật khẩu VM vào macOS Keychain với service `gonvm.vm.password` và account trùng tên VM (ví dụ `Windows 11`).
3. **Thu hồi RAM động trên Windows:** Cài driver `virtio-win` Balloon trong Windows 11, sau đó bật **Dynamic Windows RAM Reclaim (VirtIO Balloon)** và **Aggressive Idle RAM Reclaim** trong **Settings > General** (hoặc **Machine Settings > Hardware**).
4. **Dọn Windows 11 mới cài:** Chạy PowerShell Administrator trong Windows 11:
   ```powershell
   powershell -ExecutionPolicy Bypass -File .\clean-win11-arm.ps1
   ```

---

## Tài liệu & Giấy phép

- [`README.md`](README.md) — English documentation.
- [`docs/architecture.md`](docs/architecture.md) · [`docs/threat-model.md`](docs/threat-model.md) · [`reports/benchmark-fork.md`](reports/benchmark-fork.md)
- **Giấy phép:** Phát hành theo [MIT License](LICENSE). Thông báo bản quyền các thành phần mã nguồn mở đi kèm xem tại [`ThirdParty/README.md`](ThirdParty/README.md#licenses-and-notices).
- Microsoft và Windows là nhãn hiệu của Microsoft. Mac, macOS và Apple Silicon là nhãn hiệu của Apple Inc. Linux® là nhãn hiệu của Linus Torvalds.
