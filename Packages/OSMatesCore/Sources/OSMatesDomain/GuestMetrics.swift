import Foundation

// Live resource usage reported by the guest agent (`metrics/read`).
public struct GuestMetrics: Codable, Hashable, Sendable {
    public var cpuPercent: Double?
    public var memoryTotalBytes: UInt64
    public var memoryAvailableBytes: UInt64
    public var diskTotalBytes: UInt64
    public var diskFreeBytes: UInt64
    public var processes: [GuestProcessMetric]

    public init(
        cpuPercent: Double? = nil,
        memoryTotalBytes: UInt64,
        memoryAvailableBytes: UInt64,
        diskTotalBytes: UInt64,
        diskFreeBytes: UInt64,
        processes: [GuestProcessMetric] = []
    ) {
        self.cpuPercent = cpuPercent
        self.memoryTotalBytes = memoryTotalBytes
        self.memoryAvailableBytes = memoryAvailableBytes
        self.diskTotalBytes = diskTotalBytes
        self.diskFreeBytes = diskFreeBytes
        self.processes = processes
    }
}

public struct GuestProcessMetric: Codable, Hashable, Sendable {
    public var pid: UInt32
    public var name: String
    public var memoryBytes: UInt64
    public var cpuPercent: Double?

    public init(pid: UInt32, name: String, memoryBytes: UInt64, cpuPercent: Double? = nil) {
        self.pid = pid
        self.name = name
        self.memoryBytes = memoryBytes
        self.cpuPercent = cpuPercent
    }
}
