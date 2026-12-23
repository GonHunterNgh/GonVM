import Darwin
import Foundation
import Metal
import OSMatesTesting
import Synchronization
import Testing

@testable import OSMatesGPU
@testable import OSMatesVirgl

// Thread sync: vrend's sync thread and the render server make a descriptor readable on a fence, which wakes the
// renderer's thread at once instead of at its next poll. A guest's driver resets the GPU as it starts, after which
// vrend's sync thread runs again.
extension VirglRendererTests {
    final class Fences: @unchecked Sendable {
        // Written in the start's closure, which `start` waits for, and read after.
        var own: (descriptor: Bool, readable: Bool, signalled: [UInt32]) = (false, false, [])
        var venus: (descriptor: Bool, readable: Bool, signalled: [UInt64]) = (false, false, [])
        var readableAfterReset = false
    }

    static func readable(_ descriptor: Int32) -> Bool {
        var entry = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
        return Darwin.poll(&entry, 1, 5000) == 1 && entry.revents & Int16(POLLIN) != 0
    }

    @Test(.enabled(if: VenusBundle.server != nil)) func makesFencesReadableOnDescriptors() throws {
        let folder = try #require(ANGLELibraries.folder)
        let server = try #require(VenusBundle.server)
        let fences = Fences()
        let gpu = VirglGPU(width: 1280, height: 800, edid: nil, hostVisible: true)
        try gpu.start {
            let renderer = try VirglRenderer(libraries: folder, renderServer: server)
            renderer.fenceSignaled = { fences.own.signalled.append($0) }
            renderer.contextFenceSignaled = { _, _, fence in fences.venus.signalled.append(fence) }
            if let own = renderer.fenceDescriptor(ofContext: nil) {
                fences.own.descriptor = true
                if renderer.createFence(1) {
                    fences.own.readable = Self.readable(own)
                    renderer.poll()
                }
            }
            if renderer.createContext(9, name: Data("venus".utf8), capset: GPUProtocol.Capset.venus),
                let venus = renderer.fenceDescriptor(ofContext: 9)
            {
                fences.venus.descriptor = true
                if renderer.createContextFence(1, context: 9, ring: 0) {
                    fences.venus.readable = Self.readable(venus)
                    renderer.poll()
                }
                renderer.destroyContext(9)
            }
            renderer.reset()
            if let own = renderer.fenceDescriptor(ofContext: nil), renderer.createFence(2) {
                fences.readableAfterReset = Self.readable(own)
                renderer.poll()
            }
            renderer.fenceSignaled = nil
            renderer.contextFenceSignaled = nil
            return renderer
        }
        defer { gpu.stop() }
        #expect(fences.own.descriptor, "vrend's sync thread")
        #expect(fences.own.readable && fences.own.signalled == [1, 2])
        #expect(fences.readableAfterReset, "vrend's sync thread after a reset")
        #expect(fences.venus.descriptor, "the Venus context's")
        #expect(fences.venus.readable && fences.venus.signalled == [1])
    }
}

// A fence the GPU can't reach: vrend's own context waits on a Metal event that nothing signals until the test is over,
// and vrend's fence thread waits on a fence behind it. The renderer's end, as a stop or a reset of the device, stops
// that thread, which gives the fence up within a second; it waited until Metal gave up on the command buffer, seconds
// later, or for good. ANGLE's own calls at the end still wait for its queue, which the event holds, so the test times
// the thread, not the end.
extension VirglRendererTests {
    final class Stuck: @unchecked Sendable {
        // Written on the renderer's thread before `ended` is signalled, read after; `released` by the watchdog too.
        var waits = false
        var signalled: [UInt32] = []
        var threadEnded: Duration?
        var longest: Duration?
        var failure: (any Error)?
        let released = Mutex(false)
        let ended = DispatchSemaphore(value: 0)

        // On a thread of its own, as EGL binds a context to its thread.
        func run(_ body: @escaping @Sendable (Stuck) throws -> Void) throws {
            let thread = Thread { [self] in
                defer { ended.signal() }
                do {
                    try body(self)
                } catch {
                    failure = error
                }
            }
            thread.start()
            ended.wait()
            if let failure {
                throw failure
            }
        }
    }

    @Test func letsGoOfAFenceThatNeverSignals() throws {
        let folder = try #require(ANGLELibraries.folder)
        let stuck = Stuck()
        try stuck.run { try Self.endStuck(folder: folder, $0) }
        #expect(stuck.waits, "fence 2 waits on the event")
        #expect(!stuck.released.withLock { $0 }, "the watchdog let the GPU go")
        // The fence thread waits a second at a time.
        let ended = try #require(stuck.threadEnded, "vrend's fence thread ended")
        #expect(ended < .seconds(2), "vrend's fence thread ended \(ended) into the renderer's end")
        #expect(stuck.signalled == [1], "fence 2 went with the renderer")
    }

    static func endStuck(folder: URL, _ stuck: Stuck) throws {
        var renderer: VirglRenderer? = try VirglRenderer(libraries: folder)
        guard let event = renderer.flatMap({ stall($0, folder: folder, stuck) }) else { return }
        let watchdog = DispatchWorkItem {
            stuck.released.withLock { $0 = true }
            event.signaledValue = 1
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 8, execute: watchdog)
        let clock = ContinuousClock()
        let start = clock.now
        let watcher = DispatchWorkItem {
            while clock.now - start < .seconds(8) {
                if threads(named: "vrend-sync") == 0 {
                    stuck.threadEnded = clock.now - start
                    return
                }
                Thread.sleep(forTimeInterval: 0.02)
            }
        }
        DispatchQueue.global().async(execute: watcher)
        renderer = nil
        watcher.wait()
        watchdog.cancel()
        event.signaledValue = 1
    }

    @Test func letsGLCallsThroughWhileTheFenceThreadWaits() throws {
        let folder = try #require(ANGLELibraries.folder)
        let stuck = Stuck()
        try stuck.run { try Self.callBesideStuck(folder: folder, $0) }
        #expect(stuck.waits, "fence 2 waits on the event")
        #expect(!stuck.released.withLock { $0 }, "the watchdog let the GPU go")
        // A wait in glClientWaitSync holds ANGLE's share group lock, which every GL call takes.
        let longest = try #require(stuck.longest, "the GL calls ran")
        #expect(longest < .milliseconds(100), "a GL call took \(longest) while the fence thread waited")
    }

    // Ten GL calls on the renderer's thread, 0.1 s apart, while vrend's fence thread waits on fence 2.
    static func callBesideStuck(folder: URL, _ stuck: Stuck) throws {
        var renderer: VirglRenderer? = try VirglRenderer(libraries: folder)
        guard let query = ANGLEQuery(folder: folder), let event = renderer.flatMap({ stall($0, folder: folder, stuck) })
        else { return }
        let watchdog = DispatchWorkItem {
            stuck.released.withLock { $0 = true }
            event.signaledValue = 1
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 4, execute: watchdog)
        let clock = ContinuousClock()
        var longest = Duration.zero
        for _ in 0..<10 {
            let start = clock.now
            _ = query.maxTextureSize
            longest = max(longest, clock.now - start)
            Thread.sleep(forTimeInterval: 0.1)
        }
        stuck.longest = longest
        watchdog.cancel()
        event.signaledValue = 1
        renderer = nil
    }

    // A desktop's last frame at a log-out: its fence, then the end of another context, whose own fence waits behind it
    // every other time.
    @Test func answersEveryFenceAsContextsComeAndGo() throws {
        let folder = try #require(ANGLELibraries.folder)
        let gpu = VirglGPU(width: 1280, height: 800, edid: nil)
        try gpu.start { try VirglRenderer(libraries: folder) }
        defer { gpu.stop() }
        gpu.driverReady(features: .offered)
        let ram = TestRAM()
        typealias S = VirglStream
        let frame =
            S.command(1, 8, [1, 8, 1, 0, 0]) + S.command(5, 0, [1, 0, 1])
            + S.command(7, 0, [1 << 2] + S.floats(1, 0, 0, 1) + [0, 0, 0]) + S.command(3, 8, [1])
        for request in [
            R.contextCreate(1), R.create3D(8, bind: 1 << 1 | 1 << 3 | 1 << 18, width: 1280, height: 800),
            R.request(R.header(0x0202, context: 1) + R.words(8, 0)),
        ] {
            #expect(R.type(of: try send(gpu, request, ram: ram)) == 0x1100)
        }
        for round: UInt64 in 0..<300 {
            #expect(R.type(of: try send(gpu, R.contextCreate(2, contextInit: 2), ram: ram)) == 0x1100)
            let answered = DispatchSemaphore(value: 0)
            var requests = [R.submit(1, frame, fence: round * 3 + 1)]
            if round % 2 == 1 {
                requests += [
                    R.submit(1, frame, fence: round * 3 + 2), R.submit(2, [], fence: round * 3 + 3, ring: 0),
                ]
            }
            for request in requests {
                gpu.execute(request, on: .control) { _ in answered.signal() }
            }
            #expect(R.type(of: try send(gpu, R.request(R.header(0x0201, context: 2)), ram: ram)) == 0x1100)
            for _ in requests {
                try #require(answered.wait(timeout: .now() + 2) == .success, "round \(round)")
            }
        }
        #expect(gpu.counters.rendererErrors == 0 && gpu.counters.lostContexts == 0)
    }

    // EGL refuses the sync, in libepoxy's entry for its function: vrend finishes the fence's work and signals it.
    @Test func signalsAFenceItHasNoSyncFor() throws {
        let folder = try #require(ANGLELibraries.folder)
        let ownImage = UnsafeMutableRawPointer(bitPattern: -3)  // RTLD_SELF, a cast Swift does not import
        let symbol = try #require(dlsym(ownImage, "epoxy_eglCreateSyncKHR"))
        let stuck = Stuck()
        let address = UInt(bitPattern: symbol)
        try stuck.run { stuck in
            let renderer = try VirglRenderer(libraries: folder)
            renderer.fenceSignaled = { stuck.signalled.append($0) }
            guard let own = renderer.fenceDescriptor(ofContext: nil),
                let entry = UnsafeMutablePointer<UnsafeMutableRawPointer?>(bitPattern: address)
            else { return }
            let refuses: @convention(c) (UnsafeMutableRawPointer?, UInt32, UnsafePointer<Int32>?) -> UnsafeRawPointer? =
                { _, _, _ in nil }
            let creates = entry.pointee
            entry.pointee = unsafeBitCast(refuses, to: UnsafeMutableRawPointer.self)
            stuck.waits = renderer.createFence(1)
            entry.pointee = creates
            _ = Self.readable(own)
            renderer.poll()
        }
        #expect(stuck.waits && stuck.signalled == [1])
    }

    // A context's process that stopped holds its fence; once it ended, that fence and any later one are answered.
    @Test(.enabled(if: VenusBundle.server != nil)) func answersTheFencesOfAContextWhoseProcessEnded() throws {
        let folder = try #require(ANGLELibraries.folder)
        let server = try #require(VenusBundle.server)
        let made = Made()
        let gpu = VirglGPU(width: 1280, height: 800, edid: nil, hostVisible: true)
        try gpu.start {
            let renderer = try VirglRenderer(libraries: folder, renderServer: server)
            made.process = renderer.renderServerProcess
            return renderer
        }
        defer { gpu.stop() }
        gpu.driverReady(features: .offered)
        gpu.attach(sharedMemory: FakeGPUSharedMemory(size: 1 << 20))
        let ram = TestRAM()
        #expect(R.type(of: try send(gpu, R.contextCreate(1, contextInit: 4), ram: ram)) == 0x1100)
        let context = try #require(made.process?.contextProcesses.first)
        var stopped: StoppedProcess? = try StoppedProcess(context)
        let answered = DispatchSemaphore(value: 0)
        gpu.execute(R.submit(1, [], fence: 1, ring: 0), on: .control) { _ in answered.signal() }
        #expect(answered.wait(timeout: .now() + 0.5) == .timedOut, "the process holds it")
        withExtendedLifetime(stopped) {}
        stopped = nil
        #expect(answered.wait(timeout: .now() + 5) == .success, "its end")
        let later = try send(gpu, R.submit(1, [], fence: 2, ring: 0), ram: ram)
        #expect(R.fence(of: later) == 2)
    }

    // The event fence 2 waits behind, or nil where the renderer could not get there.
    static func stall(_ renderer: VirglRenderer, folder: URL, _ stuck: Stuck) -> (any MTLSharedEvent)? {
        renderer.fenceSignaled = { stuck.signalled.append($0) }
        guard let egl = ANGLESync(folder: folder), let event = renderer.metalDevice?.makeSharedEvent(),
            let own = renderer.fenceDescriptor(ofContext: nil), renderer.createFence(1), readable(own)
        else { return nil }
        renderer.poll()
        guard let sync = egl.waitOnCurrentContext(for: event, value: 1) else { return nil }
        defer { egl.destroy(sync) }
        guard renderer.createFence(2) else {
            event.signaledValue = 1
            return nil
        }
        // Long enough for vrend's fence thread to take fence 2 and wait on it.
        Thread.sleep(forTimeInterval: 0.3)
        renderer.poll()
        stuck.waits = stuck.signalled == [1] && threads(named: "vrend-sync") == 1
        return event
    }

    // This process's threads of that name, read through their Mach ports, which stay valid as a thread ends.
    static func threads(named name: String) -> Int {
        var list: thread_act_array_t?
        var count: mach_msg_type_number_t = 0
        guard task_threads(mach_task_self_, &list, &count) == KERN_SUCCESS, let list else { return 0 }
        defer {
            for index in 0..<Int(count) {
                mach_port_deallocate(mach_task_self_, list[index])
            }
            let size = vm_size_t(Int(count) * MemoryLayout<thread_act_t>.stride)
            vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: list)), size)
        }
        var named = 0
        for index in 0..<Int(count) {
            var info = thread_extended_info()
            var size = mach_msg_type_number_t(
                MemoryLayout<thread_extended_info>.size / MemoryLayout<natural_t>.size)
            let read = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) {
                    thread_info(list[index], thread_flavor_t(THREAD_EXTENDED_INFO), $0, &size)
                }
            }
            let threadName = withUnsafeBytes(of: info.pth_name) {
                String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
            }
            if read == KERN_SUCCESS, threadName == name {
                named += 1
            }
        }
        return named
    }
}

// ANGLE's EGL, from the libEGL the renderer opened: a wait on a Metal shared event in the current context's GPU work
// (EGL_ANGLE_metal_shared_event_sync).
struct ANGLESync {
    typealias Display = UnsafeMutableRawPointer
    typealias Sync = UnsafeMutableRawPointer
    private let currentDisplay: @convention(c) () -> Display?
    private let createSync: @convention(c) (Display?, UInt32, UnsafePointer<Int>?) -> Sync?
    private let waitSync: @convention(c) (Display?, Sync?, Int32) -> UInt32
    private let destroySync: @convention(c) (Display?, Sync?) -> UInt32

    private enum Token {
        static let metalSharedEvent: UInt32 = 0x34D8
        static let eventObject = 0x34D9
        static let signalValueLow = 0x34DA
        static let signalValueHigh = 0x34DB
        // As a condition: the event reaches the value from elsewhere, where without it the sync signals the event.
        static let condition = 0x30F8
        static let signalledElsewhere = 0x34DC
        static let none = 0x3038
    }

    init?(folder: URL) {
        guard let library = dlopen(folder.appending(path: "libEGL.dylib").path, RTLD_NOW | RTLD_LOCAL),
            let current = dlsym(library, "eglGetCurrentDisplay"), let create = dlsym(library, "eglCreateSync"),
            let wait = dlsym(library, "eglWaitSync"), let destroy = dlsym(library, "eglDestroySync")
        else { return nil }
        currentDisplay = unsafeBitCast(current, to: (@convention(c) () -> Display?).self)
        createSync = unsafeBitCast(create, to: (@convention(c) (Display?, UInt32, UnsafePointer<Int>?) -> Sync?).self)
        waitSync = unsafeBitCast(wait, to: (@convention(c) (Display?, Sync?, Int32) -> UInt32).self)
        destroySync = unsafeBitCast(destroy, to: (@convention(c) (Display?, Sync?) -> UInt32).self)
    }

    func waitOnCurrentContext(for event: any MTLSharedEvent, value: UInt64) -> Sync? {
        let object = Int(bitPattern: Unmanaged.passUnretained(event as AnyObject).toOpaque())
        let attributes = [
            Token.eventObject, object, Token.signalValueLow, Int(value & 0xFFFF_FFFF), Token.signalValueHigh,
            Int(value >> 32), Token.condition, Token.signalledElsewhere, Token.none,
        ]
        guard let sync = createSync(currentDisplay(), Token.metalSharedEvent, attributes) else { return nil }
        guard waitSync(currentDisplay(), sync, 0) == 1 else {
            destroy(sync)
            return nil
        }
        return sync
    }

    func destroy(_ sync: Sync?) {
        if let sync {
            _ = destroySync(currentDisplay(), sync)
        }
    }
}

// ANGLE's glGetIntegerv, from the libGLESv2 the renderer opened: a GL call that takes the share group's lock and reaches
// no GPU work.
struct ANGLEQuery {
    private let getInteger: @convention(c) (UInt32, UnsafeMutablePointer<Int32>) -> Void

    init?(folder: URL) {
        guard let library = dlopen(folder.appending(path: "libGLESv2.dylib").path, RTLD_NOW | RTLD_LOCAL),
            let get = dlsym(library, "glGetIntegerv")
        else { return nil }
        getInteger = unsafeBitCast(get, to: (@convention(c) (UInt32, UnsafeMutablePointer<Int32>) -> Void).self)
    }

    var maxTextureSize: Int32 {
        var value: Int32 = 0
        getInteger(0x0D33, &value)
        return value
    }
}

// A watched descriptor wakes the thread to poll long before its interval.
@Suite(.timeLimit(.minutes(1))) struct RendererThreadTests {
    final class Polls: @unchecked Sendable {
        let count = Mutex(0)
        let polled = DispatchSemaphore(value: 0)
    }

    @Test func wakesToPollWhenAWatchedDescriptorTurnsReadable() throws {
        var ends: [Int32] = [0, 0]
        try #require(pipe(&ends) == 0)
        defer {
            close(ends[0])
            close(ends[1])
        }
        _ = fcntl(ends[0], F_SETFL, fcntl(ends[0], F_GETFL) | O_NONBLOCK)
        let polls = Polls()
        let thread = RendererThread(name: "test.renderer", pollInterval: 60)
        thread.isWaiting = { true }
        thread.poll = {
            polls.count.withLock { $0 += 1 }
            polls.polled.signal()
        }
        thread.start()
        defer { thread.finish() }
        thread.async {}
        #expect(polls.polled.wait(timeout: .now() + 5) == .success, "the job's own poll")
        let watch = thread.watch(ends[0])
        var byte: UInt8 = 1
        #expect(write(ends[1], &byte, 1) == 1)
        #expect(polls.polled.wait(timeout: .now() + 5) == .success, "a poll for the descriptor")
        #expect(read(ends[0], &byte, 1) == -1 && errno == EAGAIN, "the watch read it empty")
        watch.cancel()
        let before = polls.count.withLock { $0 }
        #expect(write(ends[1], &byte, 1) == 1)
        #expect(polls.polled.wait(timeout: .now() + 0.2) == .timedOut, "no poll after the watch ends")
        #expect(polls.count.withLock { $0 } == before)
    }

    @Test func blocksWithoutTimedPollingWhenAllFencesAreWatched() throws {
        var ends: [Int32] = [0, 0]
        try #require(pipe(&ends) == 0)
        defer {
            close(ends[0])
            close(ends[1])
        }
        _ = fcntl(ends[0], F_SETFL, fcntl(ends[0], F_GETFL) | O_NONBLOCK)
        let polls = Polls()
        let thread = RendererThread(name: "test.renderer.watched", pollInterval: 0.001)
        thread.isWaiting = { false }
        thread.poll = {
            polls.count.withLock { $0 += 1 }
            polls.polled.signal()
        }
        thread.start()
        defer { thread.finish() }
        let watch = thread.watch(ends[0])
        defer { watch.cancel() }
        Thread.sleep(forTimeInterval: 0.04)
        #expect(polls.count.withLock { $0 } == 0, "no 1 kHz polling while watched fences wait")
        var byte: UInt8 = 1
        #expect(write(ends[1], &byte, 1) == 1)
        #expect(polls.polled.wait(timeout: .now() + 5) == .success, "descriptor wake still polls")
        #expect(polls.count.withLock { $0 } == 1)
    }

    @Test func backsOffPollingIntervalForUnwatchedFences() {
        let polls = Polls()
        let thread = RendererThread(name: "test.renderer.backoff", pollInterval: 0.002, maxPollInterval: 0.032)
        thread.isWaiting = { true }
        thread.poll = {
            polls.count.withLock { $0 += 1 }
            polls.polled.signal()
        }
        thread.start()
        defer { thread.finish() }
        thread.async {}
        #expect(polls.polled.wait(timeout: .now() + 5) == .success)
        Thread.sleep(forTimeInterval: 0.12)
        let count = polls.count.withLock { $0 }
        #expect(count > 1 && count < 20, "exponential backoff avoided 500 Hz polling (got \(count))")
    }
}
