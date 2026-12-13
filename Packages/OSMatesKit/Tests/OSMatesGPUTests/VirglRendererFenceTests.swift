import Darwin
import Foundation
import OSMatesTesting
import OSMatesVirgl
import Synchronization
import Testing

@testable import OSMatesGPU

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
}
