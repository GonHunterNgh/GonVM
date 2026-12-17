import Darwin
import Dispatch
import Foundation
import OSMatesDomain
import Synchronization
import os

// VIRTIO 1.3, 5.5 (Traditional Memory Balloon Device): lets guests with a virtio-balloon driver hand unused 4 KiB
// pages back to macOS. Because Apple Silicon host pages are 16 KiB (4 guest pages), a host page is only advised free
// once all 4 of its 4 KiB sub-pages are inflated; deflating any sub-page cancels reclamation for that host page.
// When no guest driver binds the device (`!isDriverReady`), configuration changes are no-ops and bitmaps stay unallocated.
final class VirtioBalloon: VirtioPCIFunction, StatefulDevice, @unchecked Sendable {
    static let deviceType: UInt16 = 5
    static let queueSize: UInt16 = 128
    static let guestPageShift = 12
    static let guestPageSize = 1 << guestPageShift
    // VIRTIO_BALLOON_F_DEFLATE_ON_OOM (5.5.3): lets the guest reclaim pages immediately under guest memory pressure.
    static let deflateOnOOM: UInt64 = 1 << 2
    // Bound one descriptor chain so a malformed guest cannot drive unbounded work in a single doorbell.
    static let maxPFNsPerChain = 4096

    enum Queue {
        static let inflate = 0
        static let deflate = 1
    }

    typealias Reclaim = @Sendable (_ offset: Int, _ length: Int) -> Bool
    typealias Reuse = @Sendable (_ offset: Int, _ length: Int) -> Void

    private static let logger = Logger(subsystem: "com.osmates.OSMates", category: "hypervisor")

    private let hostPageSize: Int
    private let subPagesPerHostPage: Int
    private let totalGuestPages: Int
    private let totalHostPages: Int
    private let reclaim: Reclaim
    private let reuse: Reuse

    // Device-specific config (5.5.4), always little-endian, guarded by `deviceLock`.
    private var numPages: UInt32 = 0
    private var actualPages: UInt32 = 0
    // Allocated lazily on first inflate so an unbound device consumes zero extra RAM.
    private var inflatedBits: [UInt64] = []
    private var reclaimedHostBits: [UInt64] = []
    private var reclaimedHostCount = 0

    init(
        memory: GuestMemory, hostPageSize: Int = GuestRAM.hostPageSize, powerManaged: Bool = false,
        reclaim: @escaping Reclaim, reuse: @escaping Reuse = { _, _ in },
        interruptLine: @escaping @Sendable (Bool) -> Void, sendMessage: @escaping @Sendable (UInt64, UInt32) -> Void
    ) {
        let alignedHostPage = max(Self.guestPageSize, hostPageSize - (hostPageSize % Self.guestPageSize))
        self.hostPageSize = alignedHostPage
        subPagesPerHostPage = alignedHostPage / Self.guestPageSize
        totalGuestPages = Int(memory.size >> Self.guestPageShift)
        totalHostPages = Int(memory.size) / alignedHostPage
        self.reclaim = reclaim
        self.reuse = reuse
        super.init(
            memory: memory, deviceType: Self.deviceType, classCode: 0x00_FF00, features: Self.deflateOnOOM,
            queueSizes: [Self.queueSize, Self.queueSize], powerManaged: powerManaged,
            interruptLine: interruptLine, sendMessage: sendMessage)
    }

    var targetBalloonPages: UInt32 {
        deviceLock.withLock { numPages }
    }

    var reportedActualPages: UInt32 {
        deviceLock.withLock { actualPages }
    }

    var reclaimedBytes: UInt64 {
        deviceLock.withLock { UInt64(reclaimedHostCount) * UInt64(hostPageSize) }
    }

    // Updates the balloon target from the desired guest memory size in bytes. Inert when the guest has no driver.
    func setTargetMemorySize(_ targetBytes: UInt64) {
        deviceLock.withLock {
            let clamped = min(targetBytes, memory.size)
            let wanted = UInt32(clamping: (memory.size - clamped) >> Self.guestPageShift)
            guard wanted != numPages else { return }
            numPages = wanted
            announceConfigurationChange()
        }
    }

    // MARK: - Device-specific configuration (5.5.4)

    override func readDeviceSpecific(at offset: UInt64, width: Int) -> UInt64 {
        Self.read(AML.bytes(numPages) + AML.bytes(actualPages), at: offset, width: width)
    }

    override func writeDeviceSpecific(_ value: UInt64, at offset: UInt64, width: Int) {
        guard offset >= 4, offset < 8 else { return }
        var bytes = AML.bytes(actualPages)
        let start = Int(offset - 4)
        for index in 0..<width where start + index < 4 {
            bytes[start + index] = UInt8(truncatingIfNeeded: value >> (8 * index))
        }
        actualPages =
            UInt32(bytes[0]) | UInt32(bytes[1]) << 8 | UInt32(bytes[2]) << 16 | UInt32(bytes[3]) << 24
    }

    // MARK: - Queues (5.5.6)

    override func process(queue index: Int) {
        switch index {
        case Queue.inflate: drain(queue: Queue.inflate, inflating: true)
        case Queue.deflate: drain(queue: Queue.deflate, inflating: false)
        default: break
        }
    }

    override func driverReady() {
        drain(queue: Queue.inflate, inflating: true)
        drain(queue: Queue.deflate, inflating: false)
    }

    override func resetDeviceSpecific() {
        numPages = 0
        actualPages = 0
        inflatedBits = []
        reclaimedHostBits = []
        reclaimedHostCount = 0
    }

    // With `deviceLock` held.
    private func drain(queue index: Int, inflating: Bool) {
        guard isDriverReady, !isQuiesced else { return }
        let chains: [Virtqueue.Chain]
        do {
            chains = try queues[index].takeAvailable(from: memory)
        } catch {
            needsReset()
            return
        }
        guard !chains.isEmpty else { return }
        var completed: [(chain: Virtqueue.Chain, written: Int)] = []
        completed.reserveCapacity(chains.count)
        for chain in chains {
            if inflating {
                handleInflate(chain)
            } else {
                handleDeflate(chain)
            }
            completed.append((chain: chain, written: 0))
        }
        complete(completed, on: index)
    }

    private func ensureBitmaps() {
        if inflatedBits.isEmpty, totalGuestPages > 0 {
            inflatedBits = [UInt64](repeating: 0, count: (totalGuestPages + 63) / 64)
        }
        if reclaimedHostBits.isEmpty, totalHostPages > 0 {
            reclaimedHostBits = [UInt64](repeating: 0, count: (totalHostPages + 63) / 64)
        }
    }

    private func handleInflate(_ chain: Virtqueue.Chain) {
        ensureBitmaps()
        guard !inflatedBits.isEmpty else { return }
        var candidateHostPages: [Int] = []
        forEachPFN(in: chain) { pfn in
            guard let guestPage = guestPageIndex(for: pfn) else { return }
            setBit(guestPage, in: &inflatedBits)
            let hostPage = guestPage / subPagesPerHostPage
            guard hostPage < totalHostPages, !testBit(hostPage, in: reclaimedHostBits),
                isHostPageFullyInflated(hostPage)
            else { return }
            setBit(hostPage, in: &reclaimedHostBits)
            candidateHostPages.append(hostPage)
        }
        for run in Self.coalescedRuns(of: candidateHostPages) {
            let offset = run.lowerBound * hostPageSize
            let length = run.count * hostPageSize
            if reclaim(offset, length) {
                reclaimedHostCount += run.count
            } else {
                for hostPage in run {
                    clearBit(hostPage, in: &reclaimedHostBits)
                }
            }
        }
    }

    private func handleDeflate(_ chain: Virtqueue.Chain) {
        guard !inflatedBits.isEmpty else { return }
        var reusedHostPages: [Int] = []
        forEachPFN(in: chain) { pfn in
            guard let guestPage = guestPageIndex(for: pfn) else { return }
            clearBit(guestPage, in: &inflatedBits)
            let hostPage = guestPage / subPagesPerHostPage
            guard hostPage < totalHostPages, testBit(hostPage, in: reclaimedHostBits) else { return }
            clearBit(hostPage, in: &reclaimedHostBits)
            reclaimedHostCount = max(0, reclaimedHostCount - 1)
            reusedHostPages.append(hostPage)
        }
        for run in Self.coalescedRuns(of: reusedHostPages) {
            reuse(run.lowerBound * hostPageSize, run.count * hostPageSize)
        }
    }

    private func forEachPFN(in chain: Virtqueue.Chain, _ body: (UInt32) -> Void) {
        var remaining = Self.maxPFNsPerChain
        var carry: UInt32 = 0
        var carryBytes = 0
        for buffer in chain.readable where remaining > 0 {
            guard let host = memory.host(buffer.address, count: buffer.length) else { continue }
            let bytes = UnsafeRawBufferPointer(start: host, count: buffer.length)
            var offset = 0
            if carryBytes > 0 {
                while carryBytes < 4, offset < bytes.count {
                    carry |= UInt32(bytes[offset]) << (8 * carryBytes)
                    carryBytes += 1
                    offset += 1
                }
                if carryBytes == 4 {
                    body(carry)
                    carry = 0
                    carryBytes = 0
                    remaining -= 1
                }
            }
            while remaining > 0, offset + 4 <= bytes.count {
                let pfn = UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
                body(pfn)
                offset += 4
                remaining -= 1
            }
            while offset < bytes.count, remaining > 0 {
                carry |= UInt32(bytes[offset]) << (8 * carryBytes)
                carryBytes += 1
                offset += 1
            }
        }
    }

    private func guestPageIndex(for pfn: UInt32) -> Int? {
        let address = UInt64(pfn) << Self.guestPageShift
        guard address >= memory.base else { return nil }
        let offset = address - memory.base
        guard offset + UInt64(Self.guestPageSize) <= memory.size else { return nil }
        let index = Int(offset >> Self.guestPageShift)
        return index < totalGuestPages ? index : nil
    }

    private func isHostPageFullyInflated(_ hostPage: Int) -> Bool {
        let start = hostPage * subPagesPerHostPage
        for offset in 0..<subPagesPerHostPage where !testBit(start + offset, in: inflatedBits) {
            return false
        }
        return true
    }

    private func testBit(_ bit: Int, in words: [UInt64]) -> Bool {
        words[bit >> 6] & (1 << (bit & 63)) != 0
    }

    private func setBit(_ bit: Int, in words: inout [UInt64]) {
        words[bit >> 6] |= 1 << (bit & 63)
    }

    private func clearBit(_ bit: Int, in words: inout [UInt64]) {
        words[bit >> 6] &= ~(1 << (bit & 63))
    }

    static func coalescedRuns(of pages: [Int]) -> [Range<Int>] {
        guard !pages.isEmpty else { return [] }
        let sorted = pages.count > 1 ? pages.sorted() : pages
        var runs: [Range<Int>] = []
        var start = sorted[0]
        var end = start + 1
        for page in sorted.dropFirst() {
            if page == end {
                end += 1
            } else if page > end {
                runs.append(start..<end)
                start = page
                end = page + 1
            }
        }
        runs.append(start..<end)
        return runs
    }

    // MARK: - Saved state (ADR-0064)

    struct SavedState: Codable, Equatable, Sendable {
        var transport: TransportState
        var numPages: UInt32
        var actualPages: UInt32
    }

    func quiesce() {
        quiesceTransport()
    }

    func resume() {
        resumeTransport()
        deviceLock.withLock {
            drain(queue: Queue.inflate, inflating: true)
            drain(queue: Queue.deflate, inflating: false)
        }
    }

    func capture() -> DeviceState {
        deviceLock.withLock {
            .balloon(SavedState(transport: capturedTransport(), numPages: numPages, actualPages: actualPages))
        }
    }

    func restore(_ saved: DeviceState) throws {
        let name = "the virtio memory balloon"
        guard case .balloon(let saved) = saved else { throw DeviceState.mismatch(name, saved) }
        let maxPages = UInt32(clamping: memory.size >> Self.guestPageShift)
        guard saved.numPages <= maxPages, saved.actualPages <= maxPages else {
            throw DeviceState.invalid(name, "has a balloon target past the machine's memory")
        }
        try deviceLock.withLock {
            try restoreTransport(saved.transport, device: name)
            numPages = saved.numPages
            actualPages = saved.actualPages
            inflatedBits = []
            reclaimedHostBits = []
            reclaimedHostCount = 0
        }
    }
}

// MARK: - Host Memory Pressure & Idle Reclaim Policy

enum HypervisorMemoryPressure: Hashable, Sendable {
    case normal
    case warning
    case critical

    init(event: DispatchSource.MemoryPressureEvent) {
        if event.contains(.critical) {
            self = .critical
        } else if event.contains(.warning) {
            self = .warning
        } else {
            self = .normal
        }
    }
}

enum HypervisorMemoryPolicy {
    static let defaultMinimumGuestMemoryBytes: UInt64 = 1 << 30
    static let windowsMinimumGuestMemoryBytes: UInt64 = 2 << 30

    static func minimumGuestMemoryBytes(for system: GuestOperatingSystem?) -> UInt64 {
        system == .windows ? windowsMinimumGuestMemoryBytes : defaultMinimumGuestMemoryBytes
    }

    // Keeps 100% RAM available when active under normal pressure; gently reclaims when hidden/idle or under host
    // memory pressure so the VM only holds what it needs while never starving the guest OS.
    static func targetMemorySize(
        configured: UInt64, pressure: HypervisorMemoryPressure, isIdle: Bool, system: GuestOperatingSystem?
    ) -> UInt64 {
        let floor = min(configured, minimumGuestMemoryBytes(for: system))
        switch (pressure, isIdle) {
        case (.normal, false):
            return configured
        case (.normal, true):
            return max(floor, configured * 3 / 4)
        case (.warning, false):
            return max(floor, configured * 70 / 100)
        case (.warning, true):
            return max(floor, configured * 60 / 100)
        case (.critical, _):
            return max(floor, configured / 2)
        }
    }
}

// Watches macOS memory pressure and worker idle transitions, updating the balloon target (when present) and trimming
// host-side caches (GPU staging/stream buffers, virtio-fs scratch buffers) even when the guest has no balloon driver.
final class HostMemoryReclaimer: @unchecked Sendable {
    private static let logger = Logger(subsystem: "com.osmates.OSMates", category: "hypervisor")

    private struct State {
        var pressure: HypervisorMemoryPressure = .normal
        var isIdle = false
        var isIdleSettled = false
        var isStopped = false
        var lastTarget: UInt64
        var idleWork: DispatchWorkItem?
        var source: (any DispatchSourceMemoryPressure)?
    }

    let configuredMemorySize: UInt64
    let guestSystem: GuestOperatingSystem?
    private let idleDelay: DispatchTimeInterval
    private let queue: DispatchQueue
    private let state: Mutex<State>
    private let applyTarget: @Sendable (UInt64) -> Void
    private let trimCaches: @Sendable (HypervisorMemoryPressure) -> Void

    init(
        configuredMemorySize: UInt64, guestSystem: GuestOperatingSystem?,
        idleDelay: DispatchTimeInterval = .seconds(15),
        queue: DispatchQueue = DispatchQueue(label: "com.osmates.hypervisor.memory-reclaim", qos: .utility),
        applyTarget: @escaping @Sendable (UInt64) -> Void,
        trimCaches: @escaping @Sendable (HypervisorMemoryPressure) -> Void
    ) {
        self.configuredMemorySize = configuredMemorySize
        self.guestSystem = guestSystem
        self.idleDelay = idleDelay
        self.queue = queue
        self.applyTarget = applyTarget
        self.trimCaches = trimCaches
        state = Mutex(State(lastTarget: configuredMemorySize))
    }

    deinit {
        stop()
    }

    func start() {
        let source = state.withLock { state -> (any DispatchSourceMemoryPressure)? in
            guard !state.isStopped, state.source == nil else { return nil }
            let source = DispatchSource.makeMemoryPressureSource(
                eventMask: [.normal, .warning, .critical], queue: queue)
            source.setEventHandler { [weak self, weak source] in
                guard let self, let source else { return }
                self.handlePressure(HypervisorMemoryPressure(event: source.data))
            }
            state.source = source
            return source
        }
        source?.resume()
    }

    func stop() {
        let (source, idleWork) = state.withLock { state -> ((any DispatchSourceMemoryPressure)?, DispatchWorkItem?) in
            state.isStopped = true
            defer {
                state.source = nil
                state.idleWork = nil
            }
            return (state.source, state.idleWork)
        }
        idleWork?.cancel()
        source?.cancel()
    }

    func handlePressure(_ pressure: HypervisorMemoryPressure) {
        let action = state.withLock { state -> (target: UInt64?, trims: Bool) in
            guard !state.isStopped else { return (nil, false) }
            state.pressure = pressure
            let target = HypervisorMemoryPolicy.targetMemorySize(
                configured: configuredMemorySize, pressure: pressure, isIdle: state.isIdleSettled,
                system: guestSystem)
            let changed = target != state.lastTarget
            if changed { state.lastTarget = target }
            return (changed ? target : nil, pressure != .normal)
        }
        if let target = action.target {
            Self.logger.notice(
                "Memory target updated for host pressure \(String(describing: pressure), privacy: .public): \(target >> 20) MiB"
            )
            applyTarget(target)
        }
        if action.trims {
            trimCaches(pressure)
        }
    }

    func setIdle(_ idle: Bool) {
        if !idle {
            let (cancelled, target) = state.withLock { state -> (DispatchWorkItem?, UInt64?) in
                guard !state.isStopped else { return (nil, nil) }
                let work = state.idleWork
                state.idleWork = nil
                state.isIdle = false
                state.isIdleSettled = false
                let target = HypervisorMemoryPolicy.targetMemorySize(
                    configured: configuredMemorySize, pressure: state.pressure, isIdle: false, system: guestSystem)
                let changed = target != state.lastTarget
                if changed { state.lastTarget = target }
                return (work, changed ? target : nil)
            }
            cancelled?.cancel()
            if let target {
                applyTarget(target)
            }
            return
        }
        let scheduled = state.withLock { state -> DispatchWorkItem? in
            guard !state.isStopped, !state.isIdle else { return nil }
            state.isIdle = true
            let work = DispatchWorkItem { [weak self] in self?.applyIdleSettled() }
            state.idleWork?.cancel()
            state.idleWork = work
            return work
        }
        if let scheduled {
            queue.asyncAfter(deadline: .now() + idleDelay, execute: scheduled)
        }
    }

    private func applyIdleSettled() {
        let action = state.withLock { state -> (target: UInt64?, pressure: HypervisorMemoryPressure)? in
            guard !state.isStopped, state.isIdle else { return nil }
            state.idleWork = nil
            state.isIdleSettled = true
            let target = HypervisorMemoryPolicy.targetMemorySize(
                configured: configuredMemorySize, pressure: state.pressure, isIdle: true, system: guestSystem)
            let changed = target != state.lastTarget
            if changed { state.lastTarget = target }
            return (changed ? target : nil, state.pressure)
        }
        guard let action else { return }
        if let target = action.target {
            applyTarget(target)
        }
        trimCaches(action.pressure)
    }
}
