---
status: accepted
date: 2026-12-13
---

# ADR-0251: A Windows machine whose GPU offers Direct3D 12 gets Microsoft's Compatibility Pack from the Store for each account at its screen

- Builds on [ADR-0193](0193-accelerated-gpu-on-the-engine.md)'s Windows amendment, its Direct3D 12 part, and
  [ADR-0114](0114-windows-driver-updates-and-display-recovery.md) point 12.

## Context

- The Windows 3D driver package of ADR-0193 has Vulkan, through Venus, and Direct3D 9 to 12, through capability set 7,
  but no OpenGL. An OpenGL program on Windows then gets GDI's OpenGL 1.1 on the processors, which most programs that
  need OpenGL refuse (ADR-0114 point 12).
- Microsoft's OpenCL, OpenGL, and Vulkan Compatibility Pack, Store ID `9NQPSL29BFFF`, package
  `Microsoft.D3DMappingLayers`, maps OpenGL and OpenCL onto Direct3D 12 for a system with no native driver of them, and
  Vulkan too. Windows' loaders find it through the package, for x64 and Arm64 programs alike; on two base clones it
  gave OpenGL 4.6 in place of GDI's 1.1 (ADR-0114). Without Direct3D 12 on the GPU it runs on WARP, Windows' software
  rasterizer, on the processors.
- A package from the Store registers for one account. Microsoft documents winget as unsupported in the system
  context, and its `msstore` source installs for the account that runs it. The guest agent runs as LocalSystem, and
  starts a program as the account signed in at the screen, with that account's environment, on request
  ([ADR-0041](0041-programs-on-the-users-desktop.md)). winget is an app execution alias in that account's profile, on
  its `PATH`.
- The Windows suite already installs the pack this way, `cmd.exe /c winget install --id 9NQPSL29BFFF --source
  msstore` on the account's desktop, and removes it again (ADR-0114 point 12).
- The Store needs the network, and an install downloads the package from it. A machine's start waits for its agent,
  and ADR-0193's graphics driver pass already holds the agent's hand-out for what the GPU needs at once.

## Decision

1. **When.** At the agent's hand-out and at each sign-in, a Windows run whose GPU offers Direct3D 12, which the
   engine reports from the set it filled (`RunningMachine.gpuOffersDirect3D12`), checks the pack for the account at
   the screen, once a boot for each account, whatever the outcome. A restart of the guest checks again. A run on the
   2D GPU, on an accelerated GPU without Direct3D 12, in an installation, or without a network checks nothing; the
   last says so in the worker's log. With nobody signed in, the check waits for the next sign-in.
2. **Off the start.** The check runs beside the run, after the agent serves: the start, `vm start` and every request
   that waits for the agent go on without it, and nothing it finds stops or fails the machine.
3. **Check.** Windows PowerShell by its full path lists the account's `Microsoft.D3DMappingLayers` with
   `Get-AppxPackage`, as that account on its desktop; a version means the pack is there and nothing else runs. The
   answer is taken only as an MSIX version, four numbers at most.
4. **Install.** Without it, `cmd.exe /c winget install --id 9NQPSL29BFFF --source msstore --exact --silent
   --accept-package-agreements --accept-source-agreements --disable-interactivity` runs as that account on its
   desktop, within 15 minutes. Exit 0, `0x8A150061` (installed already) and `0x8A15002B` (no applicable upgrade) count
   as done, and the check reads the version back. Any other end is a failure, kept as
   [ADR-0244](0244-system-tool-failures-keep-their-words.md) has it: the command, the code as winget's HRESULT, and
   winget's last line with words, past its progress, from the last 4 KiB of each stream.
5. **Reports.** The worker's log names each check, install and failure with the account. An install records
   `compatibilityPackInstalled` with the version Windows lists, which the audit trail keeps as a change OSMates made in
   the guest; a failure records `compatibilityPackNotInstalled` with its reason, and says Windows' next start tries
   again. Both appear in `vm events` and MCP's `vm_events`, their version and reason marked as the guest's words. A
   pack that was there records nothing. An account that leaves the screen during the check is checked again at its
   next sign-in, and one whose check the agent's loss cuts short at the agent's next hand-out.
6. **Where it is said.** `vm create --3d`, `vm set --3d` and the Display pane's footer say Windows gets OpenGL through
   the pack, which OSMates installs from the Microsoft Store.

## Consequences

- OpenGL and OpenCL programs of every account that signs in run on the Mac's GPU through Direct3D 12, from the first
  boot whose network reaches the Store; until the install ends, a program started meanwhile gets GDI's 1.1.
- Each account gets the Store's current pack, and the Store updates it as it updates any app. OSMates neither pins
  nor carries it, and an account that removes it gets it back at the next boot.
- The pack's Vulkan sits beside Venus. Which device a Vulkan program takes, when both are listed, is for a guest run
  to confirm; Venus' is the GPU's own driver.
- A guest with the Store blocked by policy or winget missing gets a failure event each boot and keeps GDI's OpenGL.
  One started without the network keeps it too, with no event: the worker's log says the check was skipped.
- Each boot costs the check, a PowerShell start as the account, once the account signs in.
- Unit tests drive the check, the install and their answers against the fake agent; the Store, winget and the pack's
  OpenGL are checked only in a guest.

## Alternatives

- **The pack in the app**, installed with the driver package. Microsoft ships it through the Store; OSMates would
  carry a Microsoft package and follow its updates itself.
- **Mesa's OpenGL on Direct3D 12**, built by OSMates and dropped beside a program or registered as an OpenGL driver.
  It is the mapping layer the pack carries, without the Store's updates. Beside a program it serves only the programs
  OSMates knows of, and Windows takes an OpenGL driver from the display driver's own registration, which the signed
  package of ADR-0193 sets and OSMates changes none of.
- **Install for every account at once**, as LocalSystem with `Add-AppxProvisionedPackage`. It needs the package file,
  which OSMates would then fetch, carry and update itself, and winget does not run in that context.
- **Install it on every Windows machine.** Without Direct3D 12 on the GPU the pack runs on WARP, which moves OpenGL
  from one processor path to another, and costs every machine on the 2D GPU a Store install.
- **Tell the person to install it.** The known issue stays for everyone who does not read it.
