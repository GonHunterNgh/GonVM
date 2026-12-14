---
status: accepted
date: 2026-12-14
---

# ADR-0252: The engine's EDID gives each guest display driver its 120 Hz: Linux in DisplayID 1.3 past a detailed timing, and the Windows 3D driver the Mac screen's rate alone

- Amends [ADR-0189](0189-120-hz-on-the-engine.md) point 1, [ADR-0206](0206-retina-and-hdr-displays-for-windows.md)
  points 3 and 5, [ADR-0030](0030-virtio-gpu.md) point 3, [ADR-0044](0044-display-follows-the-window.md) point 4 and
  [ADR-0193](0193-accelerated-gpu-on-the-engine.md) point 4.

## Context

The engine's EDID prefers the display's size at 60 Hz and adds the size at 120 Hz in a CTA-861 extension where CVT
reduced blanking's clock fits a detailed timing, up to about 2560 x 1600 (ADR-0189). Windows with 3D, the default,
runs on the accelerated GPU with the signed viogpu3d package (ADR-0193). A guest round on 2026-12-13 found its
Windows listing 11 modes, all at 60 Hz, and DWM composing at 60.0 Hz, with 2560 x 1600 at 119.96 Hz in the
extension. 2880 x 1800, the default Windows display at scale 2, has no 120 Hz timing at all: it needs 695.25 MHz.

What the standards give:

- E-EDID 1.4: a detailed timing holds the pixel clock in two bytes of 10 kHz, at most 655.35 MHz. Byte 126 counts the
  extension blocks, each with its own checksum.
- VESA DisplayID in an E-EDID extension: tag `70h`, then a section of the version, its payload's bytes (121 at most),
  the product type in 1.3 (`03h` for a standalone display) or the primary use case in 2.0 (`02h` for a generic
  display), the extension count, the data blocks of a tag, a revision and a length each, and a checksum over the
  section; zeros pad the block to its own checksum. DisplayID 2.0's Type VII timing block, tag `22h`, has 20 bytes a
  timing: the pixel clock less one in three bytes of 1 kHz, an options byte with the aspect ratio and, in revision 0,
  bit 7 for the preferred timing, then each side's active pixels, blanking, front porch with the sync's polarity and
  sync width, each less one. DisplayID 1.3's Type I block, tag `03h`, is the same layout in 10 kHz.
- VESA CVT 1.2's reduced blanking v2: 80 pixels of horizontal blanking (front porch 8, sync 32), an 8-line vertical
  sync and a back porch of 6, 460 µs of vertical blanking at least, and the clock rounded down to 1 kHz. At 120 Hz:
  2560 x 1600 536.659 MHz, 2880 x 1800 677.011 MHz, 3024 x 1964 774.385 MHz, 5120 x 2880 1902.576 MHz, the largest
  Windows display about 2.17 GHz. `edid-decode`'s CVT calculator (v4l-utils) gives the same. Rounded down to a
  timing's steps, the clock leaves the rate less than 0.002 Hz short of 60 or 120 at every size of the engine, at 1 kHz
  and at 10 kHz.
- Microsoft's "Display" page of the Windows hardware component guidelines: Windows ignores DisplayID 1.x, and graphics
  drivers may use its timings. Windows 10 ignores a DisplayID 2.0 extension. Windows 11 takes a qualifying one in place
  of the EDID for all but the PnP ID: a product identification block first, a Type VII block first among the mode
  blocks, with the native mode, and a display parameters block. It ignores one that does not qualify.

What the drivers do:

- viogpu3d v0.6, from the source of its release tag and the shipped kernel driver's code, which agree:
  - It reads the EDID once, when it builds its mode list as it starts. A display event reads `GET_DISPLAY_INFO` only
    and adds the new size as a mode.
  - It takes one refresh rate: from the base block's first detailed timing with a clock, or, only where the base block
    has none, from the first timing of the first DisplayID extension in the blocks byte 126 counts, Type VII in a
    section of version `20h` or later and Type I before. The rate is the clock over the total pixels, kept from 10 to
    1000 Hz, whole hertz within 0.05 Hz and millihertz otherwise. Every source mode, target mode and monitor mode has
    that rate, and so does its vsync timer.
  - Before Windows gets the EDID it puts its own 1024 x 768 at 60 Hz first in the base block, keeps the base block's
    other display descriptors, counts only the extensions before the first DisplayID one, clears the image size and
    recomputes the checksum.
  - Its CTA-861 reading takes block 1 whenever its tag is 2 or more and its byte 1 is 3 or more, as its test of the
    extension count tests an array, and reads every byte from 4 to `d - 2` as a VIC.
- viogpudo 0.1.302 hands Windows 256 bytes and reads block 1 as CTA-861 the same way (ADR-0189, ADR-0206). Its upstream
  change is ADR-0189 point 5; OSMates changes no viogpudo byte here.
- Linux (master on 2026-12-13): `drm_displayid.c` walks every extension of tag `70h` and checks its section's checksum;
  `drm_edid.c` adds each Type I and Type VII timing to the connector's modes, after the base block's and CTA-861's, and
  marks a Type VII one preferred only where its block's revision is below 2. Of two preferred modes of a size, the
  faster sorts first. A mode's rate is its clock over the total pixels to the closest hertz. `virtio_gpu` reads every
  block of the reply and, with an EDID, lists the EDID's modes alone. Linux reads Type I timings since 4.7 and Type VII
  since 5.18, so Ubuntu 22.04's 5.15 kernel and RHEL 9.0's read Type I alone; RHEL 9.1 and later backport Type VII.
- libdisplay-info 0.1.1, the version Ubuntu 24.04 LTS ships, which GNOME 46's mutter and wlroots 0.17 read the EDID
  with, parses DisplayID 1.x only: a section of version 2 fails the whole EDID, and the desktop shows an unknown display
  without HDR or BT.2020. From 0.2.0 it skips such a section.
- QEMU's EDID, the layout viogpu3d was written against, has the CTA-861 extension in block 1 always and, past 4096
  pixels or 655.35 MHz, a DisplayID 1.3 extension with the size as a Type I timing in block 2 and no detailed timing in
  the base block.

Each of the engine's GPUs builds its own EDID: the 2D GPU's for viogpudo and Linux, the accelerated GPU's for
viogpu3d, Linux, and viogpudo until the 3D package is installed (ADR-0193). Virtualization.framework's accelerated GPU
offers no 120 Hz. No one EDID gives every driver its 120 Hz: viogpudo needs block 1 to be CTA-861 and the bytes within
256, viogpu3d reads a DisplayID timing only without a detailed timing, and Linux puts a preferred 120 Hz timing first.
A device knows which Windows driver it has once the driver sets DRIVER_OK: viogpu3d takes `VIRTIO_GPU_F_VIRGL`, and
viogpudo does not.

## Decision

1. **Rates.** `EDID` takes `rates`: `.preferred`, the preferred timing alone, which Virtualization.framework keeps;
   `.offeringHighRefresh(displayID:)`, the size at 120 Hz too; and `.single(rate)`, one rate for every mode.
2. **DisplayID extensions.** One section with no extension sections and one timing block of revision 0: the display's
   whole size at CVT reduced blanking v2, its clock rounded down to the block's steps, +hsync -vsync, with its aspect
   ratio's code where the size has one exactly. `.offeringHighRefresh` gives DisplayID 1.3, version `13h`, product type
   `03h`, with a Type I timing, not preferred. `.single` gives DisplayID 2.0, version `20h`, primary use case `02h`,
   with a Type VII timing, preferred, and refuses a rate no Type VII clock holds, which no size of the engine reaches.
   Neither has a product identification or display parameters block, so Windows 11 takes neither for a qualifying
   DisplayID.
3. **Linux.** Both of the engine's GPUs give Linux `.offeringHighRefresh(displayID: true)`. Where the 120 Hz detailed
   timing fits, the bytes stay. Where it does not, the EDID adds the DisplayID 1.3 extension at 120 Hz, which every
   libdisplay-info and Linux from 4.7 read; not preferred, so the desktop starts at 60 Hz: block 1 without HDR, block 2
   after the CTA-861 extension with it. Other systems keep the CTA-861 extension alone.
4. **Windows on the 2D GPU.** `.offeringHighRefresh(displayID: false)`: the bytes stay. So does the accelerated GPU's
   EDID for a Windows driver without VIRGL, viogpudo at the first start with 3D, after a failed install of the package
   or with no agent, and before any driver starts.
5. **Windows on the accelerated GPU with VIRGL.** `.single(rate)`, which the device serves for each scanout when the
   driver sets DRIVER_OK, before its first request, and from a restore whose saved driver had VIRGL; a driver without
   it gets point 4's bytes again. The base block has no detailed timing: the name, the serial or a dummy, then two
   dummies; its other bytes stay, byte 126 counts two extensions. Block 1 is the CTA-861 extension as before, with
   HDR's blocks and the 120 Hz detailed timing where they were, or, where there was none, one with `d` at 4 and the
   same native count. Block 2 is the DisplayID 2.0 extension at the rate. viogpu3d then reads 60 or 120 Hz at every
   size, and after its rewrite Windows gets the bytes it got before, except that a size without HDR whose 120 Hz clock
   passes a detailed timing, 2880 x 1800 among them, now has the empty CTA-861 extension.
6. **The rate.** 120 Hz where one of the Mac's screens gives `NSScreen.maximumFramesPerSecond` of 120 or more, and
   60 Hz otherwise. The worker gives the engine `fastestScreenRate`, which the machine reads at each start and restore
   of a Windows machine with 3D, before its GPU is built; without it the Mac counts as 60 Hz. The worker's log says
   the rate and the screen's. A Debug worker gives the machines its `TestHighRefreshScreens` default names a 120 Hz
   screen, for guest tests on a Mac without one.

## Consequences

- On a Mac with ProMotion, Windows with 3D lists every mode at 120 Hz and DWM composes at 120, at every size up to
  8184 pixels a side. Windows offers no 60 Hz beside it: viogpu3d has one rate. On a Mac whose screens are 60 Hz every
  mode stays at 60 Hz.
- The rate follows the Mac's screens only at the next start: a screen plugged in or removed while the machine runs
  changes nothing, and a ProMotion Mac's machine composes at 120 while its window is on a 60 Hz screen, which draws 60
  of them a second (ADR-0189 point 4).
- Windows keeps a monitor's settings by its EDID, so a Windows machine with 3D at a size that gets the empty CTA-861
  extension finds a new monitor once; the agent writes the scale again.
- Linux on the engine lists 120 Hz at every size up to 4088 x 4095, from Linux 4.7 and with every libdisplay-info, and
  starts at the preferred rate, 60 Hz, or 30 past about 4000 x 2500.
- A Windows display with 3D whose base block preferred 30 Hz, such as 4088 x 2555, now runs at 60 Hz or 120.
- Windows on the 2D GPU, and viogpudo on the accelerated GPU, keep 120 Hz up to about 2560 x 1600 in the EDID, and
  no rate in the modes (ADR-0189).
- `edid-decode --check` reads every block, and flags what the points above choose: no display parameters block, no
  preferred DisplayID timing for Linux, and for viogpu3d a base block without its preferred timing and a CTA-861
  native count with no detailed timing to count. libdisplay-info 0.1.1 parses every Linux EDID, and reports non-zero
  padding for any DisplayID section its blocks fill, from a size it keeps from the last block.
- Seen on 2026-12-14 with Windows 11 on ARM and Debian 13 (Linux 6.12): Windows with 3D and a 120 Hz screen counted
  listed 11 modes at 120 Hz, DWM at 120 a second and 600 Direct3D 11 presents in 5.0 s, through resizes to
  2560 x 1600 and 3024 x 1964; without one, 11 modes at 60 Hz; on the 2D GPU the same EDID and modes as before. With
  points 2 and 5 as they stand, a fresh clone's 3D driver started at 120 Hz after viogpudo had run the GPU without
  VIRGL, and Linux listed 2880 x 1800 and 3024 x 1964 at 60 Hz preferred and at 120 Hz from the Type I timing, on both
  GPUs; Xfce switched to 120 and back.
- Not seen: the host window's rate on a ProMotion screen, as the test Mac's screens are 60 Hz.

## Alternatives

- One layout for every driver: QEMU's, with no detailed timing in the base block, would leave Linux with the
  DisplayID timing only; a DisplayID extension in block 1 would be read as CTA-861 by both Windows drivers; one past
  block 2 would pass the 256 bytes viogpudo hands Windows.
- 120 Hz for viogpu3d always: a Mac without ProMotion would compose twice the frames it shows, as ADR-0189 rejected.
- The rate of the window's screen: viogpu3d reads the EDID once, a headless machine has no window, and a window moved
  to another screen would need a restart to follow.
- A machine setting for the rate: a choice for something the Mac's screens already decide.
- A 120 Hz detailed timing after the 60 Hz one in the base block for viogpu3d: it reads only the first.
- DisplayID 2.0 for Linux too: libdisplay-info 0.1.1 fails the whole EDID on it, and Linux before 5.18 reads no
  Type VII timing.
- DisplayID 1.3 for viogpu3d too, as QEMU gives it: it reads Type I as well, but 2.0 is the version VESA maintains and
  Windows 11 documents, and only Linux's older parsers need 1.3.
- `.single` for any Windows driver on the accelerated GPU: viogpudo would get a base block without a detailed timing
  and an EDID past the 256 bytes it hands Windows.
- A qualifying DisplayID 2.0 section: viogpu3d drops it before Windows sees it, and Windows 11 would otherwise take it
  for the whole monitor, with the HDR and size blocks it then needs.
- The 120 Hz DisplayID timing preferred for Linux too: Linux would start the desktop at 120 Hz.
