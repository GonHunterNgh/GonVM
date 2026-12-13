import AppKit
import CoreMedia
import OSMatesApplication
import OSMatesDomain
import OSMatesExpectations
import OSMatesTesting
@preconcurrency import ScreenCaptureKit
import Synchronization
import Testing

@testable import OSMatesVirtualization

// What the stream and the captures feed, as the test scripts them.
final class ScriptedFrames: Sendable {
    enum Outcome: Sendable {
        case hangs
        case fails
        // Hands a frame of these bytes to the counter.
        case draws(UInt8)
        // A start that takes this long of the test's clock, then draws.
        case drawsAfter(Duration, UInt8)
    }

    let clock: ManualClock

    private let state = Mutex<(start: Outcome, capture: Outcome, starts: Int, captures: Int)>((.hangs, .hangs, 0, 0))
    private let thumbnailCount = Mutex(0)
    // The streams made, newest last.
    private let made = Mutex<[Stream]>([])

    var start: Outcome {
        get { state.withLock { $0.start } }
        set { state.withLock { $0.start = newValue } }
    }

    var capture: Outcome {
        get { state.withLock { $0.capture } }
        set { state.withLock { $0.capture = newValue } }
    }

    var starts: Int {
        state.withLock { $0.starts }
    }

    var captures: Int {
        state.withLock { $0.captures }
    }

    var thumbnails: Int {
        thumbnailCount.withLock { $0 }
    }

    var streams: [Stream] {
        made.withLock { $0 }
    }

    init(clock: ManualClock) {
        self.clock = clock
    }

    static func draw(_ byte: UInt8, into frames: FrameCounter, from origin: FrameCounter.Origin, width: Int = 2) {
        let pixels = [UInt8](repeating: byte, count: width * 2 * 4)
        pixels.withUnsafeBytes {
            frames.take($0, geometry: (width: width, height: 2, bytesPerRow: width * 4), from: origin)
        }
    }

    func sources(onScreen: @escaping @MainActor () -> Bool) -> DisplayStream.Sources {
        DisplayStream.Sources(
            startStream: { _, _, frames in
                let outcome = self.state.withLock { state in
                    state.starts += 1
                    return state.start
                }
                switch outcome {
                case .hangs:
                    try await Task.sleep(for: .seconds(3600))
                    throw CancellationError()
                case .fails:
                    throw VirtualizationError.captureFailed("no stream")
                case .draws(let byte):
                    Self.draw(byte, into: frames, from: .stream)
                    return self.made.withLock { made in
                        made.append(Stream())
                        return made[made.count - 1]
                    }
                case .drawsAfter(let delay, let byte):
                    try await self.clock.sleep(for: delay)
                    Self.draw(byte, into: frames, from: .stream)
                    return self.made.withLock { made in
                        made.append(Stream())
                        return made[made.count - 1]
                    }
                }
            },
            capture: { _, _, epoch, frames in
                let outcome = self.state.withLock { state in
                    state.captures += 1
                    return state.capture
                }
                switch outcome {
                case .hangs:
                    try await Task.sleep(for: .seconds(3600))
                case .fails:
                    throw VirtualizationError.captureFailed("no capture")
                case .draws(let byte), .drawsAfter(_, let byte):
                    Self.draw(byte, into: frames, from: .capture(epoch))
                }
            },
            thumbnail: { _, _ in
                self.thumbnailCount.withLock { $0 += 1 }
                switch self.capture {
                case .hangs:
                    try await Task.sleep(for: .seconds(3600))
                    throw CancellationError()
                case .fails:
                    throw VirtualizationError.captureFailed("no capture")
                case .draws, .drawsAfter:
                    return Screenshot(png: Data(), width: 2, height: 2)
                }
            },
            isOnScreen: { _ in onScreen() })
    }

    // A sample as the stream hands it over, with its status and 2 by 2 pixels of `byte`.
    static func sample(_ status: SCFrameStatus, byte: UInt8 = 0) throws -> CMSampleBuffer {
        var pixels: CVPixelBuffer?
        CVPixelBufferCreate(nil, 2, 2, kCVPixelFormatType_32BGRA, nil, &pixels)
        let buffer = try #require(pixels)
        CVPixelBufferLockBaseAddress(buffer, [])
        memset(CVPixelBufferGetBaseAddress(buffer), Int32(byte), CVPixelBufferGetDataSize(buffer))
        CVPixelBufferUnlockBaseAddress(buffer, [])
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: nil, imageBuffer: buffer, formatDescriptionOut: &format)
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(
            allocator: nil, imageBuffer: buffer, formatDescription: try #require(format), sampleTiming: &timing,
            sampleBufferOut: &sample)
        let made = try #require(sample)
        let attachments = try #require(CMSampleBufferGetSampleAttachmentsArray(made, createIfNecessary: true))
        let first = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
        CFDictionarySetValue(
            first, Unmanaged.passUnretained(SCStreamFrameInfo.status.rawValue as CFString).toOpaque(),
            Unmanaged.passUnretained(status.rawValue as NSNumber).toOpaque())
        return made
    }

    // Its updates complete when the test says.
    final class Stream: FrameSource, Sendable {
        private let state = Mutex<(pending: [@Sendable (Bool) -> Void], updates: Int, stops: Int)>(([], 0, 0))

        var updates: Int {
            state.withLock { $0.updates }
        }

        var stops: Int {
            state.withLock { $0.stops }
        }

        func update(_ configuration: SCStreamConfiguration, completion: @escaping @Sendable (Bool) -> Void) {
            state.withLock { state in
                state.updates += 1
                state.pending.append(completion)
            }
        }

        func completeUpdates(inPlace: Bool = true) {
            let pending = state.withLock { state in
                defer { state.pending = [] }
                return state.pending
            }
            for completion in pending {
                completion(inPlace)
            }
        }

        func stop() {
            state.withLock { $0.stops += 1 }
        }
    }
}

// A display macOS does not draw is not waited on; a window not on screen is read by captures (ADR-0071). In turn: a
// wake reaches every stream of the process.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) final class DisplayStreamTests {
    static let timing = DisplayStream.Timing(
        startDeadline: .milliseconds(300), captureDeadline: .milliseconds(300), captureInterval: .milliseconds(20),
        screenshotWait: .milliseconds(200), drawnWithin: .milliseconds(200), retryEvery: .milliseconds(400))
    // For a test about where frames come from, not how soon.
    static let patient = DisplayStream.Timing(
        startDeadline: .seconds(10), captureDeadline: .seconds(10), captureInterval: .milliseconds(20),
        screenshotWait: .seconds(10), drawnWithin: .seconds(10), retryEvery: .milliseconds(400))

    // For a recording's video: its own captures, and a stream it keeps past an idle time.
    static let video = DisplayStream.Timing(
        startDeadline: .milliseconds(300), captureDeadline: .seconds(10), captureInterval: .milliseconds(20),
        videoCaptureInterval: .milliseconds(300), screenshotWait: .milliseconds(200), drawnWithin: .seconds(10),
        retryEvery: .milliseconds(400), idleTimeout: .milliseconds(300), idleCheck: .milliseconds(20))

    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 64, height: 64), styleMask: [.titled], backing: .buffered,
        defer: false)
    let view = NSView(frame: NSRect(x: 0, y: 0, width: 64, height: 64))
    let clock = ManualClock()
    let scripted: ScriptedFrames

    init() {
        scripted = ScriptedFrames(clock: clock)
        window.contentView?.addSubview(view)
    }

    // The test's clock stands still once it ends: past the idle time, its streams stop and their loops end.
    deinit {
        clock.advance(by: DisplayStream.Timing().idleTimeout)
    }

    static let epoch = DisplayEpoch(rawValue: 0x10)

    func stream(onScreen: Bool = true, timing: DisplayStream.Timing = DisplayStreamTests.timing) -> DisplayStream {
        var timing = timing
        timing.clock = clock
        timing.deadlineClock = clock
        return DisplayStream(
            view: view, width: 2, height: 2, machine: "dev", sources: scripted.sources { onScreen }, timing: timing,
            readings: { HostDisplays.Readings(displaysAsleep: true, isOnConsole: true, load: 1) }, epoch: Self.epoch)
    }

    // Until the stream's loops, which go round on the Mac's time, looked at the clock `times` more.
    func lookedAgain(_ times: Int = 3, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let looks = clock.looks
        try await eventually(every: .milliseconds(5), sourceLocation: sourceLocation) { clock.looks >= looks + times }
    }

    // Moves the clock by `step` each time the stream looked at it, until `body`, which waits on it, answers.
    func driving<T: Sendable>(
        by step: Duration = .milliseconds(50), sourceLocation: SourceLocation = #_sourceLocation,
        _ body: @escaping @MainActor () async throws -> T
    ) async throws -> T {
        let ended = Locked(false)
        let task = Task { @MainActor in
            defer { ended.withLock { $0 = true } }
            return try await body()
        }
        while !ended.value {
            let looks = clock.looks
            try await eventually(every: .milliseconds(1), sourceLocation: sourceLocation) {
                ended.value || clock.looks > looks
            }
            if !ended.value {
                clock.advance(by: step)
            }
        }
        return try await task.value
    }

    // Moves the clock by `step`, each time once the stream's loops looked at it, until `done`.
    func drive(
        by step: Duration, upTo limit: Duration = .seconds(5), sourceLocation: SourceLocation = #_sourceLocation,
        until done: () async throws -> Bool
    ) async throws {
        let end = clock.now.advanced(by: limit)
        while !(try await done()) {
            try #require(clock.now < end, "Not within \(limit) of the test's clock.", sourceLocation: sourceLocation)
            clock.advance(by: step)
            try await lookedAgain(sourceLocation: sourceLocation)
        }
    }

    @Test func aStartThatNeverReturnsLeavesTheDisplayUndrawnAtOnce() async throws {
        let stream = stream()

        // The first look waits out the start's deadline; the second waits for nothing.
        let answered = Locked(false)
        let first = Task {
            defer { answered.withLock { $0 = true } }
            return await stream.state()
        }
        try await eventually { scripted.starts == 1 }
        #expect(await clock.untilSleepers(2), "the start's and the capture's deadlines")
        clock.advance(by: Self.timing.startDeadline - .milliseconds(1))
        try await lookedAgain()
        #expect(!answered.value)
        clock.advance(by: .milliseconds(1))
        #expect(await first.value.undrawn?.contains("the Mac's displays are asleep") == true)

        #expect(await stream.state().undrawn != nil)
        #expect(scripted.starts == 1)

        // The captures try again behind it once the pause after the failed one passed, and the state still comes at
        // once. Their loop goes round first, so that the failed capture counts from now rather than from a later move.
        try await lookedAgain()
        clock.advance(by: Self.timing.retryEvery - .milliseconds(1))
        try await lookedAgain()
        #expect(scripted.captures == 1)
        clock.advance(by: .milliseconds(1))
        try await eventually { scripted.captures == 2 }
        #expect(await stream.state().undrawn != nil)
    }

    // Starts and captures share one pause after a failure; once a capture finds the window drawn, the stream starts
    // again.
    @Test func aFailedStartIsTriedAgainOnceTheWindowDraws() async throws {
        scripted.start = .fails
        scripted.capture = .fails
        let stream = stream()

        _ = try await driving { await stream.state() }
        _ = await stream.state()
        #expect(scripted.starts == 1)
        scripted.start = .draws(1)
        scripted.capture = .draws(1)
        try await drive(by: Self.timing.retryEvery) { await stream.state().undrawn == nil }
        try await eventually { scripted.starts == 2 }
    }

    @Test func idleSamplesKeepItDrawn() async throws {
        scripted.start = .draws(1)
        scripted.capture = .fails
        let stream = stream()
        #expect(await stream.state().undrawn == nil)

        for _ in 0..<5 {
            clock.advance(by: .milliseconds(100))
            stream.frames.noteDrawn(from: .stream)
        }

        #expect(await stream.state().undrawn == nil)
        #expect(try await stream.latest().image.width == 2)
    }

    @Test func samplesThatStopLeaveItUndrawn() async throws {
        scripted.start = .draws(1)
        scripted.capture = .fails
        let stream = stream()
        #expect(await stream.state().undrawn == nil)

        clock.advance(by: Self.timing.drawnWithin - .milliseconds(1))
        #expect(stream.countedFrame() != nil)
        clock.advance(by: .milliseconds(1))

        #expect(try await driving { await stream.state() }.undrawn != nil)
        await #expect {
            _ = try await driving { try await stream.latest() }
        } throws: { error in
            if case .displayNotDrawn = error as? ServiceError { true } else { false }
        }
    }

    // Long before the last frame stops counting.
    @Test func aBlankSampleMakesItUndrawnAtOnce() async throws {
        scripted.start = .draws(1)
        scripted.capture = .fails
        let stream = stream(timing: Self.streamOnly)
        #expect(await stream.state().undrawn == nil)

        clock.advance(by: .milliseconds(1))
        stream.frames.noteBlank()

        #expect(try await driving(by: .seconds(1)) { await stream.state() }.undrawn != nil)
        #expect(clock.now.offset < Self.streamOnly.drawnWithin)
    }

    @Test func aStillScreenIsNeverStableWhileUndrawn() async throws {
        let stream = stream()

        let wait = try await driving {
            await stream.wait(for: .stable(quiet: .milliseconds(50)), timeout: .milliseconds(300))
        }

        #expect(!wait.isSatisfied)
        #expect(wait.undrawn != nil)
    }

    // Before the pause after a failure ends. Captures that never end fail nothing meanwhile.
    @Test func aWakeTriesAgainAtOnce() async throws {
        scripted.start = .fails
        var timing = Self.timing
        timing.captureDeadline = .seconds(10)
        let stream = stream(timing: timing)
        _ = try await driving { await stream.state() }
        #expect(scripted.starts == 1)

        scripted.start = .draws(1)
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        try await eventually { stream.watch.mayTry(at: stream.frames.now) }
        _ = await stream.state()

        try await eventually { scripted.starts == 2 }
        try await eventually { await stream.state().undrawn == nil }
    }

    // macOS suspends the stream of a window that is not on screen, and still captures it.
    @Test func aWindowNotOnScreenIsReadByCaptures() async throws {
        scripted.capture = .draws(1)
        let stream = stream(onScreen: false, timing: Self.patient)

        let first = await stream.state()
        #expect(first.undrawn == nil)
        scripted.capture = .draws(2)
        let changed = await stream.wait(for: .changed(since: first.shown.frame), timeout: .seconds(10))

        #expect(changed.isSatisfied)
        #expect(scripted.starts == 0)
        #expect(try await stream.latest().frame == changed.shown.frame)
    }

    // A recording's video of a window not on screen takes a capture an interval of its own, which counts only when its
    // pixels changed, and starts no capture loop (ADR-0101 point 13).
    @Test func aVideoCapturesAWindowNotOnScreenAtItsOwnPace() async throws {
        let interval = Self.video.videoCaptureInterval
        scripted.capture = .draws(1)
        let stream = stream(onScreen: false, timing: Self.video)
        let first = try #require(await stream.videoFrame(after: nil))
        #expect(stream.countedFrame() == nil, "no loop of captures")
        clock.advance(by: interval - .milliseconds(1))
        #expect(await stream.videoFrame(after: first.frame) == nil)
        #expect(scripted.captures == 1, "one capture within the interval")
        clock.advance(by: .milliseconds(1))
        #expect(await stream.videoFrame(after: first.frame) == nil, "an unchanged capture")
        #expect(scripted.captures == 2)
        scripted.capture = .draws(2)
        clock.advance(by: interval)
        let next = await stream.videoFrame(after: first.frame)
        #expect(next != nil && next?.frame != first.frame && scripted.captures == 3)
        #expect(scripted.starts == 0)
    }

    @Test func aVideoTakesNoCaptureWhileTheStreamDraws() async throws {
        scripted.start = .draws(1)
        scripted.capture = .draws(2)
        let stream = stream(timing: Self.video)
        _ = await stream.videoFrame(after: nil)
        try await eventually { scripted.starts == 1 && stream.frames.streamDrawnAt != nil }
        let captures = scripted.captures
        for _ in 0..<25 {
            clock.advance(by: .milliseconds(20))
            stream.frames.noteDrawn(from: .stream)
            _ = await stream.videoFrame(after: nil)
        }
        #expect(scripted.captures == captures, "the stream's frames for longer than the video's capture interval")
    }

    // A video's looks keep the stream past the idle time, which stops it once they end.
    @Test func aVideoKeepsTheStream() async throws {
        scripted.start = .draws(1)
        scripted.capture = .draws(1)
        let stream = stream(timing: Self.video)
        _ = await stream.videoFrame(after: nil)
        try await eventually { scripted.starts == 1 }
        for _ in 0..<4 {
            clock.advance(by: .milliseconds(200))
            _ = await stream.videoFrame(after: nil)
            try await lookedAgain(2)
        }
        #expect(scripted.starts == 1, "kept for 800 ms, past an idle time of 300")
        clock.advance(by: .milliseconds(500))
        try await eventually { scripted.streams.first?.stops == 1 }
        _ = await stream.videoFrame(after: nil)
        try await eventually { scripted.starts == 2 }
    }

    // A capture that never returns: a screenshot or a thumbnail fails at its deadline with the reason.
    @Test(arguments: [false, true]) func aPictureEndsAtTheCapturesDeadline(thumbnail: Bool) async throws {
        let stream = stream(onScreen: false)
        let answered = Locked(false)
        let picture = Task {
            defer { answered.withLock { $0 = true } }
            if thumbnail {
                _ = try await stream.thumbnail(maxPixelSize: 64)
            } else {
                _ = try await stream.latest()
            }
        }
        // The thumbnail's capture, or the screenshot's and the loop's.
        let deadlines = thumbnail ? 1 : 2
        #expect(await clock.untilSleepers(deadlines))

        clock.advance(by: Self.timing.captureDeadline - .milliseconds(1))
        #expect(clock.sleepers == deadlines && !answered.value)
        clock.advance(by: .milliseconds(1))

        await #expect {
            try await picture.value
        } throws: { error in
            guard case .displayNotDrawn(let reason) = error as? ServiceError else { return false }
            return reason.contains("the Mac's displays are asleep")
        }
    }

    // The clock a worker's displays count on still ends a capture that never returns.
    @Test func theMacsClockEndsACaptureThatNeverReturns() async throws {
        let stream = DisplayStream(
            view: view, width: 2, height: 2, machine: "dev", sources: scripted.sources { false }, timing: Self.timing,
            readings: { HostDisplays.Readings(displaysAsleep: true, isOnConsole: true, load: 1) }, epoch: Self.epoch)
        let started = ContinuousClock.now

        await #expect {
            _ = try await stream.thumbnail(maxPixelSize: 64)
        } throws: { error in
            if case .displayNotDrawn = error as? ServiceError { true } else { false }
        }
        #expect(ContinuousClock.now - started < .seconds(30), "the capture's deadline, not its hour")
    }

    // A Dock tile's look takes a picture only once this moved; with nothing counting, at every look (ADR-0009).
    @Test func theCountedFrameIsTheStreamsWhileItRuns() async throws {
        scripted.start = .draws(1)
        scripted.capture = .draws(1)
        let stream = stream(timing: Self.video)
        #expect(stream.countedFrame() == nil)

        #expect(await stream.state().undrawn == nil)
        let counted = try #require(stream.countedFrame())
        #expect(counted == stream.frames.latest?.frame)

        clock.advance(by: .milliseconds(500))
        try await eventually { scripted.streams.first?.stops == 1 }
        try await eventually { stream.countedFrame() == nil }
    }

    // A Dock tile's look cancelled at a pause: the next read tries at once, not after the pause that follows a failure.
    @Test func aCancelledThumbnailLeavesTheNextReadToTry() async throws {
        let stream = stream(timing: DisplayStream.Timing(captureDeadline: .seconds(10), retryEvery: .seconds(30)))
        let thumbnail = Task { try await stream.thumbnail(maxPixelSize: 64) }
        try await eventually { scripted.thumbnails == 1 }

        thumbnail.cancel()
        await #expect(throws: CancellationError.self) { try await thumbnail.value }
        scripted.capture = .draws(1)

        #expect(try await stream.thumbnail(maxPixelSize: 64).width == 2)
        #expect(scripted.thumbnails == 2)
    }

    // Complete, started and idle samples say macOS draws the window, a blank one says it does not, and a suspended
    // one says nothing.
    @Test func samplesSayWhetherMacOSDrawsTheWindow() throws {
        let frames = FrameCounter(width: 2, height: 2, epoch: Self.epoch, clock: clock)
        frames.configured(stream: Self.epoch)
        let watch = DrawWatch(
            machine: "dev", readings: { HostDisplays.Readings(displaysAsleep: false, isOnConsole: true) },
            drawnWithin: .seconds(2))

        frames.receive(try ScriptedFrames.sample(.suspended))
        #expect(frames.drawnAt == nil && frames.blankAt == nil)
        frames.receive(try ScriptedFrames.sample(.complete, byte: 1))
        let drawn = try #require(frames.drawnAt)
        #expect(frames.streamDrawnAt == drawn)
        #expect(watch.isDrawn(drawnAt: frames.drawnAt, blankAt: frames.blankAt, at: frames.now))
        frames.receive(try ScriptedFrames.sample(.complete, byte: 2))
        #expect(frames.shown().frame.number == 1)

        clock.advance(by: .milliseconds(5))
        frames.receive(try ScriptedFrames.sample(.idle))
        #expect(try #require(frames.drawnAt) > drawn)
        #expect(frames.shown().frame.number == 1)

        clock.advance(by: .milliseconds(5))
        frames.receive(try ScriptedFrames.sample(.blank))
        #expect(!watch.isDrawn(drawnAt: frames.drawnAt, blankAt: frames.blankAt, at: frames.now))

        clock.advance(by: .milliseconds(5))
        frames.receive(try ScriptedFrames.sample(.started, byte: 3))
        #expect(watch.isDrawn(drawnAt: frames.drawnAt, blankAt: frames.blankAt, at: frames.now))
        #expect(frames.shown().frame.number == 2)
    }
}

// The display's epoch is one size; a sample counts only under the configuration made for it (ADR-0108).
extension DisplayStreamTests {
    // Captures and their freshness wait long enough that only the stream's samples count while a test looks.
    static let streamOnly = DisplayStream.Timing(
        startDeadline: .seconds(10), captureDeadline: .seconds(10), captureInterval: .seconds(10),
        screenshotWait: .seconds(10), drawnWithin: .seconds(30), retryEvery: .milliseconds(400))

    func epochStream() -> DisplayStream {
        stream(timing: Self.streamOnly)
    }

    // A stream that started and drew its first frame.
    func started(_ stream: DisplayStream) async throws -> ScriptedFrames.Stream {
        scripted.start = .draws(1)
        _ = await stream.state()
        try await eventually(timeout: .seconds(5)) { !scripted.streams.isEmpty }
        return try #require(scripted.streams.last)
    }

    // Samples are handed over on the counter's queue; a completed update's handler goes there too.
    func settle(_ frames: FrameCounter) {
        frames.queue.sync {}
    }

    @Test func aResizeStartsAnEpoch() {
        let frames = FrameCounter(width: 2, height: 2, epoch: Self.epoch)

        #expect(frames.endResize(width: 3, height: 2))
        #expect(frames.shown().frame == FrameID(epoch: Self.epoch.next(), number: 1))
        #expect(!frames.endResize(width: 3, height: 2))
        #expect(frames.shown().frame == FrameID(epoch: Self.epoch.next(), number: 1))
        #expect(frames.shown().width == 3)
    }

    // A Linux desktop that applied a mode inside the device's size shows another picture: a frame before the agent's
    // answer is of the epoch before, and the device's own end does not end the guest step (ADR-0136).
    @Test func aGuestModeInsideTheSameSizeStartsAnEpoch() throws {
        let frames = FrameCounter(width: 2, height: 2, epoch: Self.epoch, clock: clock)
        frames.configured(stream: Self.epoch)
        ScriptedFrames.draw(1, into: frames, from: .stream)
        frames.beginGuestStep(within: .seconds(10))
        frames.beginResize()
        frames.endResize(width: 2, height: 2)
        #expect(frames.shown().isResizing, "between two sizes until the agent answers")

        #expect(frames.endGuestStep(answered: true))

        #expect(frames.shown().frame == FrameID(epoch: Self.epoch.next(), number: 1) && !frames.shown().isResizing)
        #expect(frames.shown().width == 2 && frames.latest == nil)
        ScriptedFrames.draw(2, into: frames, from: .stream)
        #expect(frames.latest == nil, "a sample before the stream's update for the new epoch")
        frames.configured(stream: Self.epoch.next())
        ScriptedFrames.draw(3, into: frames, from: .stream)
        let latest = try #require(frames.latest)
        #expect(latest.frame.epoch == Self.epoch.next())
    }

    @Test func aGuestStepWithoutAnAnswerKeepsTheEpoch() {
        let frames = FrameCounter(width: 2, height: 2, epoch: Self.epoch, clock: clock)
        frames.beginGuestStep(within: .seconds(10))
        clock.advance(by: .seconds(9))
        #expect(frames.shown().isResizing)
        clock.advance(by: .seconds(1))
        #expect(!frames.shown().isResizing, "no answer holds longer than the host's bound")

        #expect(!frames.endGuestStep(answered: false))
        #expect(frames.shown().frame == FrameID(epoch: Self.epoch, number: 0) && !frames.shown().isResizing)
    }

    // A Mac display's new density at the same pixels ends the reconfiguration and keeps the frames.
    @Test func aDensityOnlyChangeKeepsTheEpoch() {
        let frames = FrameCounter(width: 2, height: 2, epoch: Self.epoch)
        frames.configured(stream: Self.epoch)
        ScriptedFrames.draw(1, into: frames, from: .stream)
        frames.beginResize()

        #expect(!frames.endResize(width: 2, height: 2))
        #expect(frames.shown().frame == FrameID(epoch: Self.epoch, number: 0) && !frames.shown().isResizing)
        #expect(frames.latest != nil)
    }

    @Test func aSampleBeforeTheNewConfigurationIsDropped() throws {
        let frames = FrameCounter(width: 2, height: 2, epoch: Self.epoch)
        frames.configured(stream: Self.epoch)
        ScriptedFrames.draw(1, into: frames, from: .stream)
        let drawn = try #require(frames.drawnAt)
        frames.endResize(width: 3, height: 2)

        ScriptedFrames.draw(2, into: frames, from: .stream)
        ScriptedFrames.draw(3, into: frames, from: .stream, width: 3)

        #expect(frames.latest == nil && frames.shown().frame.number == 1 && frames.drawnAt == drawn)
        frames.configured(stream: Self.epoch.next())
        ScriptedFrames.draw(4, into: frames, from: .stream, width: 3)
        let latest = try #require(frames.latest)
        #expect(latest.image.width == 3 && latest.frame == FrameID(epoch: Self.epoch.next(), number: 1))
        #expect(try #require(frames.drawnAt) > drawn)
    }

    // ScreenCaptureKit does not say that no sample of the configuration before comes after an update's handler.
    @Test func aStreamSampleOfTheSizeBeforeIsDroppedAfterTheUpdate() throws {
        let frames = FrameCounter(width: 2, height: 2, epoch: Self.epoch)
        ScriptedFrames.draw(1, into: frames, from: .stream)
        let drawn = try #require(frames.drawnAt)
        frames.endResize(width: 3, height: 2)
        frames.configured(stream: Self.epoch.next())

        ScriptedFrames.draw(2, into: frames, from: .stream)
        #expect(frames.latest == nil && frames.drawnAt == drawn)
        ScriptedFrames.draw(3, into: frames, from: .stream, width: 3)
        let latest = try #require(frames.latest)
        #expect(latest.image.width == 3 && latest.frame == FrameID(epoch: Self.epoch.next(), number: 1))
    }

    // A stream stopped after a failed update may still hand over samples of a size older than the last one.
    @Test func aStreamCountsOnceItStarted() async throws {
        let stream = epochStream()
        let source = try await started(stream)
        stream.reconfigurationEnded(width: 3, height: 2)
        stream.reconfigurationEnded(width: 4, height: 2)
        source.completeUpdates(inPlace: false)
        try await eventually(timeout: .seconds(5)) { source.stops == 1 }

        scripted.start = .drawsAfter(.milliseconds(100), 2)
        _ = await stream.state()
        #expect(await clock.untilSleeper(dueAt: ManualClock.Instant(offset: .milliseconds(100))), "the start under way")
        ScriptedFrames.draw(3, into: stream.frames, from: .stream)
        #expect(stream.frames.latest == nil, "a sample of the stopped stream")
        clock.advance(by: .milliseconds(100))

        try await eventually(timeout: .seconds(5)) {
            settle(stream.frames)
            ScriptedFrames.draw(4, into: stream.frames, from: .stream, width: 4)
            return stream.frames.latest?.image.width == 4
        }
        #expect(scripted.streams.count == 2)
    }

    @Test func aCaptureOfAnEndedEpochIsDropped() throws {
        let frames = FrameCounter(width: 2, height: 2, epoch: Self.epoch)
        frames.endResize(width: 3, height: 2)

        ScriptedFrames.draw(1, into: frames, from: .capture(Self.epoch))
        #expect(frames.latest == nil && frames.drawnAt == nil)

        ScriptedFrames.draw(2, into: frames, from: .capture(Self.epoch.next()), width: 3)
        #expect(try #require(frames.latest).frame.epoch == Self.epoch.next())
    }

    // A screenshot right after a resize, while the stream runs, waits for the first sample of the new size instead of
    // failing or showing the old one.
    @Test func aScreenshotRightAfterAResizeWaitsForTheNewSize() async throws {
        let stream = epochStream()
        let source = try await started(stream)
        stream.reconfigurationEnded(width: 3, height: 2)
        #expect(source.updates == 1)

        let screenshot = Task { try await stream.latest() }
        try await lookedAgain()
        ScriptedFrames.draw(5, into: stream.frames, from: .stream)
        #expect(stream.frames.latest == nil, "a sample of the configuration before")
        source.completeUpdates()
        settle(stream.frames)
        ScriptedFrames.draw(6, into: stream.frames, from: .stream, width: 3)

        let shot = try await screenshot.value
        #expect(shot.image.width == 3 && shot.frame == FrameID(epoch: Self.epoch.next(), number: 1))
        #expect(scripted.captures == 0)
    }

    // The stream's samples only, and a screenshot's wait of 200 ms.
    static let shortWait = DisplayStream.Timing(
        startDeadline: .seconds(10), captureDeadline: .seconds(10), captureInterval: .seconds(10),
        screenshotWait: .milliseconds(200), drawnWithin: .seconds(30), retryEvery: .milliseconds(400))

    @Test func aChangeWithNoEndWithinTheWaitGivesTheEpochItHasNotLeft() async throws {
        let stream = stream(timing: Self.shortWait)
        _ = try await started(stream)
        stream.reconfigurationBegan()

        let answered = Locked(false)
        let screenshot = Task {
            defer { answered.withLock { $0 = true } }
            return try await stream.latest()
        }
        try await lookedAgain()
        clock.advance(by: Self.shortWait.screenshotWait - .milliseconds(1))
        try await lookedAgain()
        #expect(!answered.value, "between two sizes")
        clock.advance(by: .milliseconds(1))
        let shot = try await screenshot.value

        #expect(shot.frame.epoch == Self.epoch && shot.image.width == 2)
    }

    @Test func noFrameOfTheNewSizeWithinTheWaitFails() async throws {
        let stream = stream(timing: Self.shortWait)
        _ = try await started(stream)
        stream.reconfigurationEnded(width: 3, height: 2)

        await #expect {
            _ = try await driving { try await stream.latest() }
        } throws: { error in
            guard case .displayNotDrawn(let reason) = error as? ServiceError else { return false }
            return reason.hasPrefix("No frame of dev's display at its size came within")
        }
    }

    // Once the stream has not drawn for a capture's interval, a capture made for the new size serves.
    @Test func aCaptureServesWhileTheUpdateHasNotCompleted() async throws {
        let stream = stream(timing: Self.patient)
        _ = try await started(stream)
        stream.reconfigurationEnded(width: 3, height: 2)
        scripted.capture = .draws(7)

        let shot = try await driving { try await stream.latest() }

        #expect(shot.frame == FrameID(epoch: Self.epoch.next(), number: 1))
        #expect(scripted.captures >= 1)
        #expect(clock.now.offset >= Self.patient.captureInterval)
    }

    @Test func aStreamStartedAcrossAResizeIsReconfigured() async throws {
        let stream = epochStream()
        scripted.start = .drawsAfter(.milliseconds(200), 1)
        let look = Task { await stream.state() }
        defer { look.cancel() }
        #expect(await clock.untilSleeper(dueAt: ManualClock.Instant(offset: .milliseconds(200))), "the start under way")
        stream.reconfigurationEnded(width: 3, height: 2)
        clock.advance(by: .milliseconds(200))

        try await eventually(timeout: .seconds(5)) { scripted.streams.first?.updates == 1 }
        #expect(stream.frames.latest == nil, "its first sample was of the size before")
    }

    @Test func aFailedUpdateStopsTheStream() async throws {
        let stream = epochStream()
        let source = try await started(stream)
        stream.reconfigurationEnded(width: 3, height: 2)

        source.completeUpdates(inPlace: false)

        try await eventually(timeout: .seconds(5)) { source.stops == 1 }
        _ = await stream.state()
        try await eventually(timeout: .seconds(5)) { scripted.streams.count == 2 }
    }

    @Test func aReconfigurationRefusesFramesUntilItEnds() async throws {
        let stream = epochStream()
        _ = try await started(stream)

        stream.reconfigurationBegan()
        #expect(await stream.state().shown.isResizing)
        stream.reconfigurationEnded(width: 2, height: 2)
        var shown = await stream.state().shown
        #expect(!shown.isResizing && shown.frame.epoch == Self.epoch)

        stream.reconfigurationBegan()
        stream.reconfigurationEnded(width: 3, height: 2)
        shown = await stream.state().shown
        #expect(!shown.isResizing && shown.frame.epoch == Self.epoch.next() && shown.width == 3)
    }

    @Test func aReconfigurationWithNoEndEndsAfterFiveSeconds() {
        let frames = FrameCounter(width: 2, height: 2, epoch: Self.epoch, clock: clock)
        frames.beginResize()

        clock.advance(by: .milliseconds(4999))
        #expect(frames.shown().isResizing)
        clock.advance(by: .milliseconds(1))
        #expect(!frames.shown().isResizing)
        #expect(frames.shown().frame.epoch == Self.epoch)
    }
}

@MainActor
@Suite struct DrawWatchTests {
    @Test func aCaptureGoesAgainOnlyAfterItsPauseOrAWake() {
        let watch = DrawWatch(
            machine: "dev", readings: { HostDisplays.Readings(displaysAsleep: false, isOnConsole: true, load: 2.5) },
            drawnWithin: .seconds(2), retryEvery: .seconds(5))
        let start = ContinuousClock.now

        #expect(watch.mayTry(at: start))
        watch.failed(at: start)
        #expect(!watch.mayTry(at: start + .seconds(4)))
        #expect(watch.mayTry(at: start + .seconds(5)))
        watch.wake()
        #expect(watch.mayTry(at: start + .seconds(1)))

        #expect(!watch.isDrawn(drawnAt: nil, blankAt: nil, at: start + .seconds(9)))
        #expect(watch.reason(at: start + .seconds(9)).hasPrefix("macOS drew no frame of dev's window for 9 seconds"))
        #expect(watch.isDrawn(drawnAt: start + .seconds(9), blankAt: nil, at: start + .seconds(10)))
        #expect(!watch.isDrawn(drawnAt: start + .seconds(9), blankAt: start + .seconds(10), at: start + .seconds(10)))
    }
}

@Suite struct HostDisplaysTests {
    @Test func namesWhatMacOSTells() {
        let asleep = HostDisplays.whyUndrawn(
            "dev", for: .seconds(12), readings: HostDisplays.Readings(displaysAsleep: true, isOnConsole: true, load: 3))
        #expect(asleep.hasPrefix("macOS drew no frame of dev's window for 12 seconds: the Mac's displays are asleep."))
        #expect(asleep.hasSuffix("the guest, its agent and exec keep working."))

        let away = HostDisplays.whyUndrawn(
            "dev", for: .seconds(3), readings: HostDisplays.Readings(displaysAsleep: false, isOnConsole: false))
        #expect(away.contains(": another user's session is on the Mac's screen."))

        let neither = HostDisplays.whyUndrawn(
            "dev", for: .seconds(3),
            readings: HostDisplays.Readings(displaysAsleep: false, isOnConsole: true, load: 41.26))
        #expect(
            neither.contains(
                ": the Mac's screen may be locked, which macOS does not tell apps, or the Mac may be too busy to draw "
                    + "(load 41.3)."))
    }
}

@Suite struct VirtualizationDiskWritesTests {
    @Test func aChangeOfAnImagesSizeOrTimeCountsAndNothingElse() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "osmates-disk-writes-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let disk = folder.appending(path: "disk.img")
        let other = folder.appending(path: "nvram.bin")
        try Data(count: 16).write(to: disk)
        try Data(count: 16).write(to: other)
        var changes = DiskImageChanges(files: [disk])
        let start = ContinuousClock.now

        #expect(changes.read(at: start) == 0)
        try Data(count: 32).write(to: other)
        #expect(changes.read(at: start + .seconds(1)) == 0)

        let handle = try FileHandle(forWritingTo: disk)
        try handle.seek(toOffset: 4)
        try handle.write(contentsOf: Data([1]))
        try handle.close()
        try FileManager.default.setAttributes(
            [.modificationDate: Date.now.addingTimeInterval(5)], ofItemAtPath: disk.path)
        #expect(changes.read(at: start + .milliseconds(1500)) == 0, "at most one look a second")
        #expect(changes.read(at: start + .seconds(2)) == 1)
        #expect(changes.read(at: start + .seconds(3)) == 1)

        try Data(count: 64).write(to: disk)
        #expect(changes.read(at: start + .seconds(4)) == 2)
    }
}
