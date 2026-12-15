import Dispatch
import Foundation
import Virtualization
import os

public enum HostMemoryPressure: Hashable, Sendable {
    case normal
    case warning
    case critical
}

public enum MemoryBalloonPolicy {
    public static let minimumGuestMemoryBytes: UInt64 = 1_024 * 1_024 * 1_024

    public static func targetMemorySize(configured: UInt64, pressure: HostMemoryPressure) -> UInt64 {
        let floor = min(configured, minimumGuestMemoryBytes)
        switch pressure {
        case .normal:
            return configured
        case .warning:
            return max(floor, UInt64(Double(configured) * 0.70))
        case .critical:
            return max(floor, configured / 2)
        }
    }
}

@MainActor
public final class MemoryBalloonController {
    public let configuredMemorySize: UInt64
    private let setTargetMemorySize: @MainActor (UInt64) -> Void
    private var source: DispatchSourceMemoryPressure?

    private static let logger = Logger(subsystem: "com.osmates.OSMates", category: "virtualization")

    public convenience init(device: VZVirtioTraditionalMemoryBalloonDevice, configuredMemorySize: UInt64) {
        self.init(configuredMemorySize: configuredMemorySize) { target in
            device.targetVirtualMachineMemorySize = target
        }
    }

    public convenience init?(virtualMachine: VZVirtualMachine, configuredMemorySize: UInt64) {
        guard let device = virtualMachine.memoryBalloonDevices.first as? VZVirtioTraditionalMemoryBalloonDevice else {
            return nil
        }
        self.init(device: device, configuredMemorySize: configuredMemorySize)
    }

    init(configuredMemorySize: UInt64, setTargetMemorySize: @escaping @MainActor (UInt64) -> Void) {
        self.configuredMemorySize = configuredMemorySize
        self.setTargetMemorySize = setTargetMemorySize
    }

    public func start() {
        guard source == nil else { return }
        let pressureSource = DispatchSource.makeMemoryPressureSource(
            eventMask: [.normal, .warning, .critical],
            queue: .main
        )
        pressureSource.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let source = self.source else { return }
                self.apply(pressure: Self.pressure(of: source.data))
            }
        }
        source = pressureSource
        pressureSource.resume()
    }

    public func apply(pressure: HostMemoryPressure) {
        let target = MemoryBalloonPolicy.targetMemorySize(configured: configuredMemorySize, pressure: pressure)
        setTargetMemorySize(target)
        Self.logger.notice(
            "Memory balloon target updated for pressure \(String(describing: pressure), privacy: .public): \(target >> 20) MiB"
        )
    }

    public func stop() {
        source?.cancel()
        source = nil
    }

    isolated deinit {
        source?.cancel()
        source = nil
    }

    static func pressure(of event: DispatchSource.MemoryPressureEvent) -> HostMemoryPressure {
        if event.contains(.critical) { return .critical }
        if event.contains(.warning) { return .warning }
        return .normal
    }
}
