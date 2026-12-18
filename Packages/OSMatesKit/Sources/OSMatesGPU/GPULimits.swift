import Foundation
import OSMatesDomain

// What one guest may have the renderer hold in the Mac's memory, checked before the renderer allocates it.
public struct GPULimits: Equatable, Sendable {
    // Live resources: Mesa makes one for each buffer and texture a program keeps.
    public var resources: Int
    public var resourceBytes: Int
    // Live contexts, one for each guest process that draws with OpenGL, Vulkan or Direct3D.
    public var contexts: Int
    // Live Venus and Direct3D contexts among them: each is a process of the render server's, with its own device.
    public var serverContexts: Int
    // Backing entries of all resources together; each holds a mapping of guest memory.
    public var backingEntries: Int
    // Fits an ATTACH_BACKING of `GPUProtocol.largestBacking` entries; Mesa's command buffers stay under 300 KiB.
    public var requestBytes: Int
    // Host memory the guest sees in the host-visible region at once; a blob's also counts in `resourceBytes`.
    public var mappedBytes: Int

    public init(
        resources: Int, resourceBytes: Int, contexts: Int, backingEntries: Int, requestBytes: Int,
        mappedBytes: Int = 1 << 30, serverContexts: Int = 8
    ) {
        self.resources = resources
        self.resourceBytes = resourceBytes
        self.contexts = contexts
        self.serverContexts = serverContexts
        self.backingEntries = backingEntries
        self.requestBytes = requestBytes
        self.mappedBytes = mappedBytes
    }

    // A 2880 by 1800 desktop with a browser holds a few hundred MiB of resources. Half the host-visible region may be
    // mapped, which leaves the guest's allocator room between its blobs.
    public static let standard = GPULimits(
        resources: 1 << 15, resourceBytes: 2 << 30, contexts: 64, backingEntries: 1 << 20,
        requestBytes: 32 + 16 * GPUProtocol.largestBacking, mappedBytes: Int(hostVisibleSize / 2), serverContexts: 32)

    // Every Windows process that draws has a Direct3D context, the shell's alone about 20 and a browser's several more,
    // so the render server runs twice Linux's. A Windows 3D driver makes a VIRGL context beside each, and one for each
    // GDI device's copies to the screen, so its contexts are twice the render server's and as many again.
    public static let windows: GPULimits = {
        var limits = standard
        limits.serverContexts = 2 * standard.serverContexts
        limits.contexts = 4 * limits.serverContexts
        return limits
    }()

    public static func forProfile(_ profile: PerformanceProfile, windows: Bool = false) -> GPULimits {
        var limits = windows ? Self.windows : Self.standard
        switch profile {
        case .standard:
            return limits
        case .debugLight:
            limits.resourceBytes = 512 << 20
            limits.mappedBytes = 512 << 20
            // Windows 11's idle desktop alone holds 21–27 Direct3D render-server contexts, so keep half of .windows
            // (32) rather than starving Windows apps at 16.
            limits.serverContexts = windows ? 32 : 16
            return limits
        }
    }

    // The host-visible region's size in the guest's address space; only what is mapped takes the Mac's memory.
    public static let hostVisibleSize: UInt64 = 4 << 30

    // GL_MAX_TEXTURE_SIZE of ANGLE on Metal.
    static let largestSide: UInt32 = 1 << 14
    // A side and the pixels of a scanout's copy of a blob, which hold the largest displays in 64 MiB: Linux's 4088 by
    // 4095, and Windows' 5K and other sizes of 16777216 pixels at most, up to 8184 a side (ADR-0206).
    static let largestCopiedSide: UInt32 = 1 << 13
    static let largestCopiedPixels: UInt64 = 1 << 24
    static let largestDepth: UInt32 = 2048
    static let largestSamples: UInt32 = 16
    static let largestLevel: UInt32 = 14
    // R64G64B64A64's texel, the largest of virgl's formats.
    static let largestTexel = 32
    static let largestCapset = 1 << 16
}

// What the device did, for the log and the tests.
public struct GPUCounters: Equatable, Sendable {
    public var requests = 0
    // Requests answered with an error.
    public var refused = 0
    public var rendererErrors = 0
    public var lostContexts = 0
    public var fencesCreated = 0
    public var fencesCompleted = 0
    public var pendingFences = 0
    public var resources = 0
    public var resourceBytes = 0 {
        didSet { peakResourceBytes = max(peakResourceBytes, resourceBytes) }
    }
    public var contexts = 0 {
        didSet { peakContexts = max(peakContexts, contexts) }
    }
    public var serverContexts = 0 {
        didSet { peakServerContexts = max(peakServerContexts, serverContexts) }
    }
    public var backingEntries = 0
    public var mappedBytes = 0 {
        didSet { peakMappedBytes = max(peakMappedBytes, mappedBytes) }
    }
    // Maps that found the blob's memory still where the guest had unmapped it.
    public var mapsKept = 0
    // The most at once since the device was made, across its resets.
    public private(set) var peakContexts = 0
    public private(set) var peakServerContexts = 0
    public private(set) var peakMappedBytes = 0
    public private(set) var peakResourceBytes = 0
    public var flushes = 0
    public var resets = 0
    // Bounded refusal counts keyed by `(UInt64(command) << 32) | UInt64(response)` for stop-time diagnostics.
    public static let maxRefusalBuckets = 64
    public var refusalCounts: [UInt64: Int] = [:]
    public var overflowRefusals = 0

    public init() {}

    public mutating func recordRefusal(command: UInt32, response: UInt32) {
        refused += 1
        let key = (UInt64(command) << 32) | UInt64(response)
        if let count = refusalCounts[key] {
            refusalCounts[key] = count + 1
        } else if refusalCounts.count < Self.maxRefusalBuckets {
            refusalCounts[key] = 1
        } else {
            overflowRefusals += 1
        }
    }

    public var refusalSummary: String? {
        guard !refusalCounts.isEmpty || overflowRefusals > 0 else { return nil }
        var parts =
            refusalCounts
            .sorted { lhs, rhs in lhs.value == rhs.value ? lhs.key < rhs.key : lhs.value > rhs.value }
            .prefix(8)
            .map { key, count in
                let command = UInt32(truncatingIfNeeded: key >> 32)
                let response = UInt32(truncatingIfNeeded: key)
                return String(format: "0x%04x->0x%04x:%d", command, response, count)
            }
        if overflowRefusals > 0 {
            parts.append("other:\(overflowRefusals)")
        }
        return parts.joined(separator: ", ")
    }
}
