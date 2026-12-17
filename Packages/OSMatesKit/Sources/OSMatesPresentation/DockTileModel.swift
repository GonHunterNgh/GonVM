import Foundation
import OSMatesApplication
import OSMatesDomain
import Observation

@MainActor
@Observable
public final class DockTileModel {
    public struct Source: Sendable {
        public var countedFrame: @Sendable () async -> FrameID?
        // Nil while the machine holds its guest, which it may not have reported yet.
        public var picture: @Sendable (_ maxPixelSize: Int) async throws -> Screenshot?

        public init(
            countedFrame: @escaping @Sendable () async -> FrameID?,
            picture: @escaping @Sendable (_ maxPixelSize: Int) async throws -> Screenshot?
        ) {
            self.countedFrame = countedFrame
            self.picture = picture
        }

        // A thumbnail's path, which starts no display stream (ADR-0047 point 7).
        public init(runner: VirtualMachineRunner) {
            self.init(
                countedFrame: { await runner.countedFrame() },
                picture: { try await runner.tileScreenshot(maxPixelSize: $0) })
        }
    }

    public struct Timing: Sendable {
        public var interval: Duration
        public var idleInterval: Duration
        public var clock: any Clock<Duration>

        public init(
            interval: Duration = .seconds(3), idleInterval: Duration? = nil,
            clock: any Clock<Duration> = ContinuousClock()
        ) {
            self.interval = interval
            self.idleInterval = idleInterval ?? interval
            self.clock = clock
        }

        // Active changes check every 3 s; unchanged frames or pixels back off to 5 s.
        public static let standard = Timing(interval: .seconds(3), idleInterval: .seconds(5))
    }

    // The Dock's largest tile, 128 points, on a Retina screen.
    public static let pixelSize = 256

    public private(set) var screen: Screenshot?

    @ObservationIgnored private var shownFrame: FrameID?
    @ObservationIgnored private var refreshing: Task<Void, Never>?
    @ObservationIgnored private let source: Source
    @ObservationIgnored private let timing: Timing

    public init(source: Source, timing: Timing = .standard) {
        self.source = source
        self.timing = timing
    }

    private enum Look {
        case screen, lastScreen, appIcon
    }

    public func follow(_ reports: AsyncStream<MachineReport>) async {
        for await report in reports {
            show(report)
        }
        show(nil)
    }

    // Nil once the machine has stopped.
    public func show(_ report: MachineReport?) {
        show(report.map(Self.look(at:)) ?? .appIcon)
    }

    // A snapshot holds the guest as a pause does, and a suspend saves it before the machine ends.
    private static func look(at report: MachineReport) -> Look {
        guard report.display != nil else { return .appIcon }
        switch report.state {
        case .running where !report.isTakingSnapshot && !report.isSuspending: return .screen
        case .running, .paused, .stopping: return .lastScreen
        case .starting, .stopped, .failed, .suspended, .offline: return .appIcon
        }
    }

    private func show(_ look: Look) {
        if look == .screen {
            if refreshing == nil {
                refreshing = Task { [weak self] in await self?.refresh() }
            }
            return
        }
        refreshing?.cancel()
        refreshing = nil
        if look == .appIcon {
            screen = nil
            shownFrame = nil
        }
    }

    private func refresh() async {
        while !Task.isCancelled {
            let changed = await update()
            try? await timing.clock.sleep(for: changed ? timing.interval : timing.idleInterval)
        }
    }

    // The frame is read before the picture, so a change between the two is taken at the next look.
    // Returns whether the tile's screen changed; unchanged frames or pixels calm the next look to `idleInterval`.
    private func update() async -> Bool {
        let frame = await source.countedFrame()
        guard !Task.isCancelled, frame == nil || frame != shownFrame,
            let taken = try? await source.picture(Self.pixelSize), !Task.isCancelled
        else { return false }
        shownFrame = frame
        guard taken.png != screen?.png else { return false }
        screen = taken
        return true
    }
}
