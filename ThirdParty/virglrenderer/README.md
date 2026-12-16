# virglrenderer

The renderer of accelerated guests: it runs the VirGL command streams a guest's Mesa sends over virtio-gpu on OpenGL
ES, which ANGLE provides on Metal, through an EGL display the app owns, and, in its render server, Venus' Vulkan
commands on KosmicKrisp and a Windows 3D driver's Direct3D 11 commands on DXMT. OSMates builds it from its fork,
<https://github.com/osmates/virglrenderer> ([ADR-0183](../../docs/adr/0183-third-party-changes-in-forks.md)).
`scripts/build/build-virgl.sh` downloads GitHub's archive of the commit `component.json` names, checks its SHA-256 and
builds it with Meson, with venus-protocol and [directx-native](../directx-native/README.md)'s headers as its
subprojects: the library with libepoxy into `CVirgl.xcframework`, the vrend renderer on EGL and the render server's
proxy, and the render server, `RenderServer/virgl_render_server`, which the worker's bundle carries in
`Contents/Helpers` and starts itself. The DRM native-context renderers, video, tests and tracing are off. The library's
prefix is `/var/empty`, so the render server path it would fork and exec when the worker handed it none names nothing.
Each Direct3D context's process opens [DXMT](../dxmt/README.md), `libdxmt-native.dylib`, by name from the server's
rpath; every build embeds it in the worker's `Contents/Frameworks`, and a bundle without it offers no Direct3D
([ADR-0193](../../docs/adr/0193-accelerated-gpu-on-the-engine.md), amendment of 2026-11-14).

- Upstream: <https://gitlab.freedesktop.org/virgl/virglrenderer>, `main` at `7b0f9d6ad3a8` (2026-12-01), after
  1.3.0, for the bounds checks on guest commands, transfers and shaders that landed since, and Venus on macOS: the
  build (merge request !1600), each context's process started with `posix_spawn` (!1601), shared memory for
  host-visible memory (!1602), a driver behind the Khronos loader (!1621), the guest's device-local memory type
  (!1692), ring priorities (!1705), shared memory imported as host memory (!1685, osy's), and memory shared between
  contexts as shm imported as host memory (!1696, Venus' maintainer's, which replaced the four vkr commits OSMates
  carried for it until 2026-12-06). It builds on macOS as it is.
- Fork: `main` mirrors upstream's `main`. `osmates` is upstream's `main` at `7b0f9d6ad3a8` plus OSMates' commits, one
  or a series for each merge request, in this order, each signed. The seven vrend commits sent upstream, `122b36e1`,
  `29366e70`, `7d50b565` and `ba116d05` each carry their test in virglrenderer's `tests/`. `7ee7299f`, the three vkr
  commits, the shared image series, `77429ed0`, `be766c1c`, `5e14bf3e`, `b66d2e90` and `9744cadf` have none there;
  OSMates' tests cover them, as their entries say. `29a5c333` and `07caed3a`, after `9744cadf`, close the shared
  image series. The Direct3D series is not for upstream:
  - `70c107cb` vrend/blitter: build GLSL ES 3.00 shaders on ES 3.0 hosts,
    [!1713](https://gitlab.freedesktop.org/virgl/virglrenderer/-/merge_requests/1713). The blitter's shaders asked
    for GLSL ES 3.10, which an OpenGL ES 3.0 host such as ANGLE on Metal does not compile, so blits that need a shader
    failed.
  - `328efc7a` vrend: type integer vertex attributes on OpenGL ES hosts,
    [!1716](https://gitlab.freedesktop.org/virgl/virglrenderer/-/merge_requests/1716). An OpenGL ES 3.0 host declared
    every vertex shader input a float, so a draw with an integer attribute failed on ANGLE and ended the guest's
    context. The integer masks are now set when the vertex elements are made, and an OpenGL ES host types its vertex
    shader inputs from them; integer fragment outputs stay as upstream declares them.
  - `2fe08b41` vrend: read zero-stride integer vertex attributes in their format,
    [!1717](https://gitlab.freedesktop.org/virgl/virglrenderer/-/merge_requests/1717). A constant integer attribute,
    of zero stride, is read in its own format and width at its element's offset and set on its integer input.
  - `6cabf383` vrend: refuse multisample textures with more samples than the format has,
    [!1714](https://gitlab.freedesktop.org/virgl/virglrenderer/-/merge_requests/1714). A host's GL refuses such a
    texture, which vrend did not notice, so the resource had no storage. Where `glGetInternalformativ` is available,
    such a resource is now refused.
  - `456d0197` vrend: use GL_ANGLE_texture_multisample on ES 3.0 hosts,
    [!1718](https://gitlab.freedesktop.org/virgl/virglrenderer/-/merge_requests/1718). An OpenGL ES 3.0 host has
    multisample textures only through `GL_ANGLE_texture_multisample`, whose entry points libepoxy does not know, so
    the guest got `GL_MAX_SAMPLES` 1. vrend now loads them from EGL for its multisample textures, format and sample
    count checks and sample mask, refuses multisample 2D arrays there, and enables the extension in shaders that read
    multisample textures. It changes lines of !1713 and !1714.
  - `f33836db` vrend: limit what contexts can make vrend hold,
    [!1715](https://gitlab.freedesktop.org/virgl/virglrenderer/-/merge_requests/1715).
    `virgl_renderer_set_limits` sets limits on the GL contexts, objects and shader text a context's streams make vrend
    hold, for each context and for all together, and on the text and tokens one shader declares; a command past one
    fails its context. `OSMatesVirgl/VirglRenderer.swift` sets them when the renderer starts.
  - `1a95afb8` vrend: take the closest wrap mode an OpenGL ES host has,
    [!1719](https://gitlab.freedesktop.org/virgl/virglrenderer/-/merge_requests/1719). An OpenGL ES host without
    texture border clamp, such as ANGLE on Metal, refused a sampler state with `CLAMP_TO_BORDER`, which ended the
    guest's context, Xorg's and Chromium's as they started. There it now samples as `CLAMP_TO_EDGE`, and the mirror
    clamp modes as `GL_EXT_texture_mirror_clamp_to_edge` or mirrored repeat, as GLES warnings.
  - `7ee7299f` vrend: render to texture only where ANGLE completes the framebuffer, on top of `456d0197` and not sent
    upstream on its own. ANGLE completes a multisample framebuffer only when every attachment renders to texture with
    one sample count, or none does, and a guest's depth and stencil never do, so Chromium's contexts ended on
    `GL_FRAMEBUFFER_INCOMPLETE_MULTISAMPLE`. Where multisample textures come from `GL_ANGLE_texture_multisample`,
    vrend no longer reports implicit MSAA, and an incomplete framebuffer logs each attachment's format and samples.
    `VirglRendererTests.offersMultisampling` checks that the capability set reports no implicit MSAA.
  - `c1e66ab2`, `01c0f349`, `a467bc27` vkr: what !1696 leaves out for a Windows guest's Direct3D processes, which open
    each other's surfaces as Venus blobs; not yet sent.
    - `c1e66ab2` vkr: allocate export memory as shm without a handle type. On macOS memory is shared between
      contexts only as shm, and the guest's Venus replaces the handle types an application asks for with the
      renderer's, none there, so a Direct3D 12 swapchain buffer's dedicated export memory came with handle types 0,
      took no shm path, and its blob was refused as not exportable. `VkExportMemoryAllocateInfo` now marks an export
      there whatever handle types it carries.
    - `01c0f349` vkr: map a blob of shm memory as the driver's memory type. Exported from the spoofed device-local
      type 0, such memory took that type's flags, so a mappable blob of it was refused. The renderer keeps the
      driver's flags of each type before the spoof; shm memory maps and caches as its own type does, and dma-buf and
      opaque memory keep the guest's flags.
    - `a467bc27` vkr: log why an import of a shm resource fails: the resource and both sizes, where !1696's import
      returned `VK_ERROR_INVALID_EXTERNAL_HANDLE` without a word. The Windows 3D runs read these lines.

    `tests/` has no test of Venus, and upstream's CI runs dEQP-VK over Venus on lavapipe, which exports dma-bufs and
    never takes these paths; each commit's message says so. OSMates tests them on the Mac:
    - `VirglRendererTests.importsVenusMemoryAnotherContextShares`
      (`Packages/OSMatesKit/Tests/OSMatesGPUTests/VirglRendererVenusMemoryTests.swift`) drives two Venus contexts
      through the render server and KosmicKrisp, with no guest: the properties and import of one context's shm
      resource in the other, the refusal past its size, a GPU write through the imported memory after the detach that
      the resource's own map reads, the free, a Direct3D 12 swapchain buffer as Venus' win32 driver sends it (a linear
      800 x 600 image, its dedicated export memory with no handle type, the bind, a shareable blob, another context's
      import and image on it), export allocations of the device-local type made blobs, imported and mapped as cached,
      and a blob larger than its memory refused. The first half is !1696's own path. Against a render server of
      upstream with the vrend commits alone, the swapchain buffer's blob is refused and the context stops answering;
      the cached map needs `01c0f349`, as the code shows, but that run never reached it.
    - `IntegrationTests.LinuxOnTheEngine.runsVulkanThroughVenusOnADesktop` runs a Linux guest's Vulkan desktop on
      them, whose mappable allocations' blobs share their memory's shm.
  - `b93c6a42`, `60125c19`, `93ea8f9d`, `c226ce71`: the Direct3D renderer behind capability set 7, for the
    Microsoft-signed Windows 3D driver package's user-mode driver, which every Windows machine with 3D runs.
    - `b93c6a42` adds the renderer and its generated protocol, unchanged with their copyright lines from the fork of
      virglrenderer of their authors at `dd0652b1`, wire format 2, the version the package's user-mode driver checks
      exactly. It builds behind an option, with directx-native's headers as a subproject.
    - `60125c19` answers the capability set with DXMT's capabilities on an arm64 Mac, without loading DXMT into the
      process that fills it, the worker. The render server's contexts there run its arm64 slice, whose backend is
      DXMT whatever the environment names. `29366e70` gives the set its Direct3D 12 answer.
    - `93ea8f9d` has the render server run a capability set 7 context in a process of the Direct3D renderer, as it runs
      a Venus one in Venus', and gives such a context a second socket for the fences of its rings 32 to 63, which a
      thread of the context's process takes as they come: each waits for the guest's arm of a Windows event, which
      the context's commands carry, so on the ordered socket it would queue behind the commands that wait for it. A
      Venus context's process starts and runs as before. Its two tests, from the same fork with the capability set's
      check rewritten for an arm64 Mac, run on the Mac: 14 cases, from the capability set and contexts to the
      renderer's queue of objects made on another thread.
    - `c226ce71` names the build option `direct3d`.

    OSMates tests the series on the Mac: `VirglRendererTests.runsDirect3DContextsInTheRenderServer`
    (`Packages/OSMatesKit/Tests/OSMatesGPUTests/VirglRendererDirect3DTests.swift`) has the real render server fill
    the capability set, wire format 2 with DXMT's capabilities, make and end a context, and retire fences of its
    ordered rings and of an event ring through the GPU's polling, with no DXMT.
  - Shared images, seven commits, most behind `VIRGL_RENDERER_SHM_IMAGES`, a flag of the fork's that the worker sets
    only for a Debug build's Windows clone with its developer's own 3D driver (ADR-0193 point 11); not for upstream as
    they are, as the flag is OSMates' own. A Windows 3D kernel driver presents with `RESOURCE_COPY_REGION` between shm
    blobs and vrend resources in a context of its own, after `PIPE_RESOURCE_SET_TYPE` gives a blob a format and a
    layout: Venus blobs, and the Direct3D renderer's shared textures, which the signed package's windowed Direct3D 9
    and blt-model DXGI presents copy from. A developer's Direct3D driver that renders through Venus makes its
    primaries and shared surfaces as vrend textures, asks their layout with `GET_PIPE_RESOURCE_LAYOUT`, and imports
    them into Venus by resource with that linear layout. A Linux host serves all of it with GBM buffers and dma-buf;
    on macOS the blobs are shm.
    - `f3aaa35b` vrend: type shm blobs as linear textures for copies and blits. vrend typed only dma-buf, so on macOS
      the command failed and the context with it. A shm blob gets a texture whose one linear plane lies inside the
      blob: one plane, a linear modifier or none, a format that is neither compressed nor depth, a stride of at least
      a row, and the plane's end inside the blob, else the command fails as before. Before a copy or a blit reads
      such a texture, the box it reads comes from the memory, and after one writes it the box goes back, each through
      a buffer of vrend's own.
    - `fb1ea5e3` vrend: keep shareable textures in shm as linear Metal textures on macOS. A 2D texture with the
      shared bind, of one level, layer and sample and a format a linear Metal texture takes, lies in shm of its own,
      rows 256 bytes apart, and its GL texture is an EGL image of a Metal texture over that memory, so every vrend
      path and the display use the memory itself. It exports as shm, and `GET_PIPE_RESOURCE_LAYOUT`, which a build
      without GBM refused, answers its one linear plane, and no plane for any other texture.
    - `28d9bc3c` proxy: import pipe resources that vrend exports as shm, with the size of the file.
    - `3e55d33a` vkr: offer external memory and the linear modifier over shm resources. The guest gets
      `VK_EXT_external_memory_dma_buf`, which its Venus driver needs before it offers external memory to its
      applications, and the driver's `VK_EXT_image_drm_format_modifier`; vkr turns the dma-buf handle type into a
      host allocation in queries and in image, buffer and memory creation, and enables neither dma-buf nor fd
      external memory on the driver's device. Without the flag the guest gets neither extension, as before.
    - `b2c72c72` vrend: type shm blobs only with shm images. `f3aaa35b`'s texture follows the blob around copies and
      blits, not when a shader samples it, and a Linux guest's OpenGL driver types the Venus memory it imports with
      the same command, so without the flag a shm blob is refused as before `f3aaa35b`.
    - `29a5c333` vrend: type a shm blob Metal can view in place as a view of its memory, with or without shm images,
      and `07caed3a`, which marks such a view with a flag of its own. A blob whose plane's offset and stride are
      multiples of Metal's linear alignment for the format becomes an EGL image of a linear Metal texture over a
      mapping of the blob's own memory, which the Metal buffer owns and unmaps, so copies, blits, sampling and draws
      all reach the memory and nothing is copied. The view keeps no descriptor; export and `GET_PIPE_RESOURCE_LAYOUT`
      leave it out, so the layout query answers no plane for it, as the plane is the blob's. It is not behind the
      flag: without it, the signed package's kernel driver lost its copy context at the first present of each
      windowed Direct3D 9 or blt-model DXGI swap chain, whose windows stayed black. `f3aaa35b`'s copy is left for a
      plane Metal cannot view, with the flag alone.

    OSMates tests them on the Mac, on the real renderer and render server:
    `VirglRendererTests.copiesBetweenVenusMemoryAndTexturesAsAKernelDriverPresents`
    (`Packages/OSMatesKit/Tests/OSMatesGPUTests/VirglRendererVenusCopyTests.swift`) runs with and without the flag. A
    Venus context exports a 64 x 32 surface with rows 512 bytes apart from 4 KiB on, and a VIRGL context types it,
    copies it into a 3D resource, reads it back and shows the resource on the display, which has the surface's
    pixels, then copies the resource and a 16 x 8 rectangle of it into the blob, each behind a fence as a present
    waits, with every byte outside the plane kept. A draw samples the typed blob after the processor rewrites it,
    twice, and finds each fill. It refuses a plane past the blob, a short stride and a tiled modifier. Rows 260 bytes
    apart, which no Metal texture takes, are typed with the flag alone, and then copied into a 3D resource and back
    with every byte around the plane kept; with the flag, the layout query answers no plane for the typed blob. On
    `9744cadf` the run without the flag fails at the typing and the display stays empty; on `29a5c333` the layout
    query answers a plane. `VirglRendererTests.sharesAPrimaryWithVenusInSharedMemory`
    (`Packages/OSMatesKit/Tests/OSMatesGPUTests/VirglRendererSharedImageTests.swift`) finds both extensions in the
    guest's list, has a VIRGL context make a 60 x 32 primary and read its layout, a Venus context with both extensions
    enabled import it as dma-buf memory and bind an image of the linear modifier at that layout, Venus' GPU write
    each row, and vrend's readback and the display find those rows. Without the flag,
    `keepsVenusAsItWasAndViewsItsMemoryWithoutSharedImages` finds neither extension in the list and the typing of
    Venus memory taken, and `refusesTheLayoutQueryWithoutSharedImages` the layout query refused.
  - `122b36e1` vrend: report timer queries only where the host counts time, not yet sent.
    `GL_EXT_disjoint_timer_query` lets an OpenGL ES host count a timer query in 0 bits, and ANGLE on Metal counts
    timestamps in none, so a guest's timestamp query never became available. vrend offered timer queries all the same,
    and Mesa's virgl driver waits for a query's result until the host writes it: KWin, which reads one after each frame
    it presents, stopped at its first frame and Plasma's screen stayed black. vrend now asks the host for both
    counters' bits and offers no timer queries where either has none. Its test in `tests/` makes a timestamp query on a
    host that offers timer queries and waits for the result; upstream's tests start no renderer on macOS, so
    `VirglRendererTests.answersTheTimerQueriesItOffers`
    (`Packages/OSMatesKit/Tests/OSMatesGPUTests/VirglRendererTests.swift`) does the same through the worker's renderer
    on the Mac.
  - `29366e70` neptune: offer Direct3D 12 only with VIRGL_RENDERER_D3D12, from the backend's exports, for the
    Direct3D series and not for upstream. `VIRGL_RENDERER_D3D12`, a flag of the fork's, which the worker sets whenever
    the render server runs Direct3D contexts (ADR-0193's Windows amendment), has a Direct3D context's process bind the
    backend's Direct3D 12 entry points, `D3D12CreateDevice`, the root signature serializers, `D3D11On12CreateDevice`
    and the heap import, and the capability set report D3D12, and DXIL with DXMT, where the library
    `virgl_renderer_set_d3d12_library` names exports `D3D12CreateDevice`. On macOS that is read from the library's
    export trie, so the worker does not load DXMT to fill the set. Without the flag the set has neither bit,
    whatever the library, `NPT_CAPSET_D3D12` or `NPT_CAPSET_CAPS` say, and the context's process binds none of them,
    so an embedder that runs only upstream's Direct3D 11 keeps it. Its test, `tests/test_neptune_d3d12.c`, runs on the
    Mac against stand-in libraries with and without `D3D12CreateDevice`, a universal one among them: the set with and
    without the flag and with the overrides, the library slot, and the export lookup. On the real renderer and render
    server, `VirglRendererTests.offersDirect3D12WhereTheBackendHasIt` reads the set a Windows guest's device offers
    for a library with and without `D3D12CreateDevice`, and `offersDXMTsDirect3D12` the set for `make dxmt`'s library,
    0xF7 (`Packages/OSMatesKit/Tests/OSMatesGPUTests/VirglRendererDirect3DTests.swift`).
  - `77429ed0` neptune: give a destroyed blob's memory, zeroed, to the context's next blob of its size, for the
    Direct3D series and not for upstream. The Windows 3D driver maps each new staging texture through a new pool blob
    and frees the last, twice in each of Notepad's paints, so every map copied into fresh memory, which the render
    server faulted in as it copied and the guest again through stage 2. A blob the context made, mappable and neither
    shareable nor cross-device, whose fd no D3D library took (a D3D11 buffer's bind or a D3D12 heap import), leaves
    its memory zeroed in the context's cache of two when it goes, also when its last pin goes after the destroy; the
    next blob of that size takes the latest, and the oldest goes when a third comes. The worker keeps the guest's
    mapping of the old blob where it was, and a map of the new one at that offset takes it as it is (ADR-0193 point
    7). `tests/` starts no render server on macOS, so
    `VirglRendererTests.givesADestroyedBlobsMemoryZeroedToTheNextOfItsSize`
    (`Packages/OSMatesKit/Tests/OSMatesGPUTests/VirglRendererDirect3DTests.swift`) has a Direct3D context make, map,
    fill and free a 1 MiB blob, then make and map another at the same offset: the device keeps the mapping, the memory
    is the same and reads zero, and a shareable blob after it gets memory of its own.
  - `be766c1c` vrend: restart the sync thread after a reset under thread sync, not yet sent. The worker starts the
    renderer with `VIRGL_RENDERER_THREAD_SYNC`, and a reset stopped vrend's sync thread for good where only
    `VIRGL_RENDERER_ASYNC_FENCE_CB` brought it back. A guest's driver resets the GPU as it starts, so vrend's fences
    went back to the worker's millisecond polling, which a Windows guest's presents wait on: its kernel driver copies
    each frame in a vrend context. vrend now starts the thread again whenever thread sync is on.
    `VirglRendererTests.makesFencesReadableOnDescriptors`
    (`Packages/OSMatesKit/Tests/OSMatesGPUTests/VirglRendererFenceTests.swift`) has a vrend fence make vrend's
    descriptor readable before and after a reset, and a Venus context's fence its own.
  - `7d50b565`, `70d46e8c` neptune: run a multi-ring context's rings at USER_INITIATED, not UTILITY, for the Direct3D
    series and not for upstream. Every Direct3D 12 context has two rings, its own and the one the guest's driver makes
    for gate waits, so all its ring threads ran UTILITY. On a loaded Mac a UTILITY thread's 1 ms sleep woke up to 9 ms
    late, against 0.6 ms at USER_INITIATED, and the gates and fences of a frame waited on those sleeps. The rings of a
    context with more than one now run USER_INITIATED, level with the vCPU threads; a lone ring stays
    USER_INTERACTIVE. `70d46e8c` corrects the timings in the note. The test, `tests/test_neptune_ring_qos.c`, checks
    both classes and that a thread gets each.
  - `5e14bf3e` vrend: stop waiting on a fence once the sync thread is told to stop, not yet sent. The sync thread
    waited on its fence a second at a time until it signalled, and a reset and the renderer's end join the thread, so
    a fence the GPU never reached held them up: on the Mac until Metal gave up on the command buffer, 4.7 s in the
    test below, and for good where nothing gives up. The wait now ends at the next second once the thread is told to
    stop, and the fence goes back on the list the reset or the end frees. `tests/` starts no renderer on macOS, so
    `VirglRendererTests.letsGoOfAFenceThatNeverSignals`
    (`Packages/OSMatesKit/Tests/OSMatesGPUTests/VirglRendererFenceTests.swift`) has vrend's own context wait on a Metal
    event that nothing signals, makes a fence behind the wait and ends the renderer: the sync thread is gone within 2
    s, where it took 4.7 s before, and that fence never signals.
  - `ba116d05` neptune: read the capset overrides only in a build with `-Dcapset-overrides=true`, for the Direct3D
    series and not for upstream. `NPT_CAPSET_D3D12` and `NPT_CAPSET_CAPS` state the capability set's answers where
    the process filling it can't see the render server's backend, and with `VIRGL_RENDERER_D3D12` set they could add
    Direct3D 12 and DXIL for a library without `D3D12CreateDevice`. A build without the option, as `make virgl`'s is,
    reads neither and logs that it ignored one that is set. `tests/test_neptune_d3d12.c` and
    `tests/test_neptune_init.c` check both builds.
  - `b66d2e90`, `9744cadf` vrend: let the sync thread wait on EGL_KHR_fence_sync fences where EGL has no native
    fences, not yet sent. ANGLE holds its share group's lock across a whole `glClientWaitSync`, and every GL call takes
    that lock, so while the sync thread waited on a fence a second at a time, each GL call of the renderer's thread
    waited for the GPU's last work: decoding stopped overlapping the GPU's work, and a fence that never signalled held
    the renderer's calls for good. Where EGL offers `EGL_KHR_fence_sync` and not `EGL_ANDROID_native_fence_sync`, a
    renderer started with thread sync now makes its fences with `eglCreateSyncKHR`, and the sync thread waits in
    `eglClientWaitSyncKHR` without the flush bit, which ANGLE runs under no context lock; without thread sync, fences
    stay GL's. `9744cadf` picks them from thread sync, not from a running sync thread, so a thread that fails to start
    at init and starts after a reset still waits on EGL fences; until then the renderer's thread polls them with no
    timeout, which takes no lock either. `VirglRendererTests.letsGLCallsThroughWhileTheFenceThreadWaits` (the same
    file) times `glGetIntegerv` on the renderer's thread while the sync thread waits on a fence behind a Metal event
    nothing signals: each call is under 100 ms, where one took 4.3 s before, until the test's watchdog let the GPU go.
    No test covers `9744cadf`: nothing makes the sync thread fail to start without a hook in the library. On a Debian
    13 guest, glmark2-es2-drm scored 2400 and 2565 before and 5084 to 5867 after.
- Merge requests not carried: !1688 (fences through a pipe where there is no eventfd) is superseded by upstream's
  eventfd emulation (!1727), pipes that a renderer started with `VIRGL_RENDERER_THREAD_SYNC` uses. The worker starts it
  so: vrend's sync thread and the render server make a pipe readable on a fence, and the renderer's thread polls when
  one does (ADR-0193's amendment of 2026-12-14).
- License: `COPYING`, the commit's own, unchanged: MIT, for virglrenderer and the Mesa code in it. The Direct3D
  renderer is MIT too, as its files' SPDX lines say, with its authors' copyright line, which `component.json` adds;
  its protocol headers, generated, are Apache-2.0, and `LICENSE-apache-2.0` is that license's text, the same as the
  fork's own copy. Two files the library builds carry other terms in their header comments, which upstream ships in no
  separate file: `LICENSE-virgl-iov` is lines 7 to 38 of `src/virgl_iov.c`, BSD-3-Clause, and `LICENSE-xxhash` lines
  1 to 33 of `src/mesa/util/xxhash.h`, BSD-2-Clause, both unchanged.

## Updating

To take a newer upstream, in a clone of the fork with upstream as the remote `upstream`:

```sh
git fetch --all
git push origin upstream/main:main
old=$(git rev-parse origin/osmates)
git tag "pinned/$old" "$old"
git push origin "pinned/$old"
git switch -C osmates origin/osmates
git rebase upstream/main
git push --force-with-lease origin osmates
```

- `git rebase` drops a commit whose change upstream already has. Drop one whose merge request landed in another form
  with `git rebase --skip`, and remove its line above.
- The tag keeps the commit that releases built reachable, so GitHub still serves its archive.
- Run virglrenderer's tests on the Mac where they run, then, in OSMates, set `version` to the new head,
  `source.url` to `https://github.com/osmates/virglrenderer/archive/<head>.tar.gz`, `source.sha256` to the
  archive's digest (`curl -fsSL <url> | shasum -a 256`) and `fork.upstream.commit` to upstream's commit. Compare the
  four license files with the source and their digests, update the lists above, and run `make virgl` and the GPU
  tests.

A new change is a signed commit, or a series of them, on top of `osmates` with its test in `tests/`, and the same
commits on a branch of their own for its merge request. A change to `src/venus`, which `tests/` does not cover, is
tested by an OSMates host test that drives the render server, as the vkr series is (ADR-0183, amendment of
2026-11-14).
