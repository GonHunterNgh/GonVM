---
status: accepted
date: 2026-12-14
---

# ADR-0251: OSMates doesn't install Microsoft's Compatibility Pack, whose Vulkan driver crashes in a Windows machine

- Builds on [ADR-0193](0193-accelerated-gpu-on-the-engine.md)'s Windows amendment, its Direct3D 12 part, and
  [ADR-0114](0114-windows-driver-updates-and-display-recovery.md) point 12.

## Context

- With 3D on, a Windows machine runs Vulkan through Venus and Direct3D 9 to 12 through capability set 7 on DXMT, and
  DirectDraw, Direct3D 7 and 8 through Windows' D3D9On12, all on the Mac's GPU (ADR-0193). The signed driver package
  has no OpenGL driver, so an OpenGL program gets GDI's OpenGL 1.1 on the processors, which most programs that need
  OpenGL refuse (ADR-0114 point 12).
- Microsoft's OpenCL, OpenGL, and Vulkan Compatibility Pack, Store ID `9NQPSL29BFFF`, package
  `Microsoft.D3DMappingLayers`, carries Mesa's layers on Direct3D 12: GLOn12 for OpenGL, CLOn12 for OpenCL and Dozen
  for Vulkan. A package from the Store registers for one account. In a guest with Direct3D 12 on the GPU, GLOn12 gave
  OpenGL 4.2 on the virtio adapter, 9 to 76 times the frame rates of WARP, Windows' software rasterizer.
- With the pack, the Vulkan loader lists Dozen on the virtio GPU first, Dozen on Microsoft Basic Render Driver second
  and Venus last. The loader orders drivers by adapter through `vk_icdEnumerateAdapterPhysicalDevices`, and puts a
  layered driver such as Dozen (`VK_MSFT_layered_driver`) after the native one only among the devices it orders. The
  signed package's Venus answers that call with no device for any adapter, so the loader can't order it and leaves it
  last.
- Dozen's draws fail on that package. Dozen calls `SetViewInstanceMask` at each graphics pipeline it binds; the
  package's Direct3D 12 user-mode driver reports `ViewInstancingTier` 0 and drops the call, the command list's `Close`
  fails with `0x80004005`, and `vkEndCommandBuffer` fails after any draw. Clears and copies work. A Vulkan program that
  takes the first device, as vkcube does, then crashes in `vulkan_dzn.dll`; one that picks Venus runs.
- Both causes are in the signed package, which OSMates carries unchanged (ADR-0193). The loader's
  `VK_LOADER_DRIVERS_DISABLE` hides each driver whose manifest's file name matches a glob; the loader's documentation
  lists it among its debug environment variables.

## Decision

1. **No install.** OSMates neither installs nor checks the pack, and records nothing about it. Windows' OpenGL is
   GDI's 1.1 unless the person installs the pack from the Microsoft Store.
2. **No filter.** OSMates sets no loader variable in the guest. Hiding Dozen with `VK_LOADER_DRIVERS_DISABLE` would
   cover the package's bug with a debug variable, for every program of every account, whatever the person
   installed it for.
3. **Known issue.** The guide's known issues say that a Windows machine's OpenGL is GDI's 1.1, that installing the pack
   gives OpenGL on the GPU through GLOn12, and that a Vulkan program that takes the first device can then crash.
4. **What reopens it.** A signed package whose Venus answers `vk_icdEnumerateAdapterPhysicalDevices` for its adapter
   lets the loader put Venus ahead of Dozen, and one whose Direct3D 12 driver reports `ViewInstancingTier` 1 and passes
   `SetViewInstanceMask` on, with DXMT doing view instancing, lets Dozen draw. Once either ships in the package
   OSMates carries and a guest run confirms that Vulkan programs keep Venus or draw on Dozen, installing the pack for
   each account at its sign-in, as winget's `msstore` source allows, is decided again.

## Consequences

- OpenGL programs get GDI's 1.1 on the processors until the person installs the pack, and Vulkan programs get Venus
  as the first device.
- A person who installs the pack gets OpenGL on the GPU and the Vulkan crash with it, as the known issue says; removing
  the pack in Windows' Settings ends both.
- The Windows suite still installs the pack for its OpenGL probe and removes it again (ADR-0114 point 12).
- OSMates has no code, event or setting for the pack, and nothing to remove when the package is fixed.

## Alternatives

- **Install it for each account at its sign-in**, through winget's `msstore` source as the account. Every Vulkan
  program that takes the first device would crash in every machine that reaches the Store.
- **Install it and hide Dozen** with `VK_LOADER_DRIVERS_DISABLE`. Decision 2.
- **GLOn12 alone**, built from Mesa by OSMates and placed beside a program or registered as an OpenGL driver. Beside a
  program it serves only the programs OSMates knows of, and Windows takes an OpenGL driver from the display driver's
  registration, which the signed package sets and OSMates changes none of.
- **A changed driver package.** Windows checks each of its files against Microsoft's catalog signature, so OSMates
  can't change it and waits for a release that has the fix.
