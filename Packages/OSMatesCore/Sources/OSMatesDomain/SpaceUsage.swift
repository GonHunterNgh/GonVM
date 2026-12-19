import Foundation

// Allocated as du counts it, st_blocks times 512; logical as the sum of st_size, which du -A rounds up per entry
// (ADR-0124).
public struct SpaceUsage: Codable, Hashable, Sendable {
    public var logical: UInt64
    public var allocated: UInt64

    public init(logical: UInt64 = 0, allocated: UInt64 = 0) {
        self.logical = logical
        self.allocated = allocated
    }

    public static func + (lhs: SpaceUsage, rhs: SpaceUsage) -> SpaceUsage {
        SpaceUsage(logical: lhs.logical + rhs.logical, allocated: lhs.allocated + rhs.allocated)
    }

    public static func += (lhs: inout SpaceUsage, rhs: SpaceUsage) {
        lhs = lhs + rhs
    }
}

public struct SnapshotSpace: Codable, Hashable, Sendable {
    public var id: UUID
    public var usage: SpaceUsage
    // What deleting it frees: its files' blocks no clone shares (ADR-0079); nil when the volume does not say.
    public var exclusive: UInt64?

    public init(id: UUID, usage: SpaceUsage, exclusive: UInt64? = nil) {
        self.id = id
        self.usage = usage
        self.exclusive = exclusive
    }
}

// A library machine's bundle, which holds its snapshots: their part counts in the bundle's figure too.
public struct MachineSpace: Codable, Hashable, Sendable {
    public var bundle: SpaceUsage
    public var snapshots: [SnapshotSpace]

    public init(bundle: SpaceUsage, snapshots: [SnapshotSpace] = []) {
        self.bundle = bundle
        self.snapshots = snapshots
    }

    public var snapshotsTotal: SpaceUsage {
        snapshots.reduce(SpaceUsage()) { $0 + $1.usage }
    }

    // The machine's own files, the bundle without its snapshots' folders.
    public var outsideSnapshots: UInt64 {
        bundle.allocated > snapshotsTotal.allocated ? bundle.allocated - snapshotsTotal.allocated : 0
    }

    // What the snapshots add on the Mac beyond the blocks they share with the disk; nil when one's is unknown.
    public var snapshotsExclusive: UInt64? {
        snapshots.reduce(UInt64(0) as UInt64?) { total, snapshot in
            guard let total, let exclusive = snapshot.exclusive else { return nil }
            return total + exclusive
        }
    }

    public func snapshot(_ id: UUID) -> SpaceUsage? {
        snapshots.first { $0.id == id }?.usage
    }
}
