import Darwin
import Dispatch
import Foundation
import OSMatesDomain
import OSMatesScanout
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

    struct ReclaimStats: Equatable, Sendable {
        var targetPages: UInt32
        var actualPages: UInt32
        var inflatedPages: Int
        var reclaimedHostPages: Int
        var reclaimedBytes: UInt64

        var reclaimedMiB: UInt64 { reclaimedBytes >> 20 }
    }

    // Device-specific config (5.5.4), always little-endian, guarded by `deviceLock`.
    private var numPages: UInt32 = 0
    private var actualPages: UInt32 = 0
    // Allocated lazily on first inflate so an unbound device consumes zero extra RAM.
    private var inflatedBits: [UInt64] = []
    private var reclaimedHostBits: [UInt64] = []
    private var inflatedPageCount = 0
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

    var reclaimStats: ReclaimStats {
        deviceLock.withLock {
            ReclaimStats(
                targetPages: numPages, actualPages: actualPages, inflatedPages: inflatedPageCount,
                reclaimedHostPages: reclaimedHostCount,
                reclaimedBytes: UInt64(reclaimedHostCount) * UInt64(hostPageSize))
        }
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
        reuseAllReclaimedHostPages()
        numPages = 0
        actualPages = 0
        inflatedBits = []
        reclaimedHostBits = []
        inflatedPageCount = 0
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
            if !testBit(guestPage, in: inflatedBits) {
                setBit(guestPage, in: &inflatedBits)
                inflatedPageCount += 1
            }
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
            if testBit(guestPage, in: inflatedBits) {
                clearBit(guestPage, in: &inflatedBits)
                inflatedPageCount = max(0, inflatedPageCount - 1)
            }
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

    // Pairs MADV_FREE_REUSABLE with MADV_FREE_REUSE before a warm reset or driver reload lets the guest write
    // previously inflated host pages again.
    private func reuseAllReclaimedHostPages() {
        guard reclaimedHostCount > 0, !reclaimedHostBits.isEmpty else { return }
        var runStart: Int?
        for wordIndex in reclaimedHostBits.indices {
            let word = reclaimedHostBits[wordIndex]
            let base = wordIndex << 6
            if word == 0 {
                if let start = runStart {
                    reuse(start * hostPageSize, (base - start) * hostPageSize)
                    runStart = nil
                }
                continue
            }
            if word == UInt64.max, base + 64 <= totalHostPages {
                if runStart == nil { runStart = base }
                continue
            }
            let limit = min(64, totalHostPages - base)
            for bit in 0..<limit {
                if (word & (1 << bit)) != 0 {
                    if runStart == nil { runStart = base + bit }
                } else if let start = runStart {
                    reuse(start * hostPageSize, (base + bit - start) * hostPageSize)
                    runStart = nil
                }
            }
        }
        if let start = runStart {
            reuse(start * hostPageSize, (totalHostPages - start) * hostPageSize)
        }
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
            inflatedPageCount = 0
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

enum HypervisorIdleStage: String, Hashable, Sendable {
    case active
    case idle
    case deepIdle
}

enum HypervisorMemoryPolicy {
    static let defaultMinimumGuestMemoryBytes: UInt64 = 1 << 30
    static let windowsMinimumGuestMemoryBytes: UInt64 = 2 << 30
    static let aggressiveIdleReclaimKey = "AggressiveIdleMemoryReclaim"

    static func minimumGuestMemoryBytes(for system: GuestOperatingSystem?) -> UInt64 {
        system == .windows ? windowsMinimumGuestMemoryBytes : defaultMinimumGuestMemoryBytes
    }

    // Shared app/worker preference controlling deep idle reclamation (50% after 30s idle); defaults to true.
    static func aggressiveIdleReclaimEnabled(
        suiteName: String = PerformanceProfileDefaults.suiteName, fallback: UserDefaults = .standard
    ) -> Bool {
        if Bundle.main.bundleIdentifier != suiteName,
            let defaults = UserDefaults(suiteName: suiteName),
            defaults.object(forKey: aggressiveIdleReclaimKey) != nil
        {
            return defaults.bool(forKey: aggressiveIdleReclaimKey)
        }
        if fallback.object(forKey: aggressiveIdleReclaimKey) != nil {
            return fallback.bool(forKey: aggressiveIdleReclaimKey)
        }
        return true
    }

    // Keeps 100% RAM available when active under normal pressure; gently reclaims to 75% after 15s idle and deepens
    // to 50% after 30s deep idle (when aggressive idle reclaim is enabled) so scattered 4 KiB guest pages coalesce
    // into full 16 KiB Apple Silicon host pages while never starving the guest OS.
    static func targetMemorySize(
        configured: UInt64, pressure: HypervisorMemoryPressure, idle: HypervisorIdleStage,
        system: GuestOperatingSystem?, aggressiveIdleReclaim: Bool = true
    ) -> UInt64 {
        let floor = min(configured, minimumGuestMemoryBytes(for: system))
        switch (pressure, idle) {
        case (.normal, .active):
            return configured
        case (.normal, .idle):
            return max(floor, configured * 3 / 4)
        case (.normal, .deepIdle):
            return aggressiveIdleReclaim ? max(floor, configured / 2) : max(floor, configured * 3 / 4)
        case (.warning, .active):
            return max(floor, configured * 70 / 100)
        case (.warning, .idle):
            return max(floor, configured * 60 / 100)
        case (.warning, .deepIdle):
            return aggressiveIdleReclaim ? max(floor, configured / 2) : max(floor, configured * 60 / 100)
        case (.critical, _):
            return max(floor, configured / 2)
        }
    }

    static func targetMemorySize(
        configured: UInt64, pressure: HypervisorMemoryPressure, isIdle: Bool, system: GuestOperatingSystem?
    ) -> UInt64 {
        targetMemorySize(
            configured: configured, pressure: pressure, idle: isIdle ? .idle : .active, system: system)
    }
}

// Watches macOS memory pressure and worker idle transitions, updating the balloon target (two-stage idle: 15s -> 75%,
// 30s deep idle -> 50% when aggressive reclaim is enabled) and trimming host-side caches (GPU staging/kept buffers,
// virtio-fs scratch buffers) even when the guest has no balloon driver.
final class HostMemoryReclaimer: @unchecked Sendable {
    private static let logger = Logger(subsystem: "com.osmates.OSMates", category: "hypervisor")
    private static let maxStatsChecks = 3

    private struct State {
        var pressure: HypervisorMemoryPressure = .normal
        var isIdle = false
        var idleStage: HypervisorIdleStage = .active
        var idleEnteredAt: DispatchTime?
        var isStopped = false
        var lastTarget: UInt64
        var targetGeneration: UInt64 = 0
        var appliedGeneration: UInt64 = 0
        var idleWork: DispatchWorkItem?
        var statsWork: DispatchWorkItem?
        var source: (any DispatchSourceMemoryPressure)?
    }

    let configuredMemorySize: UInt64
    let guestSystem: GuestOperatingSystem?
    private let idleDelay: DispatchTimeInterval
    private let deepIdleDelay: DispatchTimeInterval
    private let statsDelay: DispatchTimeInterval
    private let queue: DispatchQueue
    private let state: Mutex<State>
    // Serializes `applyTarget` calls against `targetGeneration` so concurrent idle/active/pressure transitions can
    // never overwrite a newer target with a stale one. Lock order is always `applyLock` -> `state`.
    private let applyLock = Mutex(())
    private let aggressiveIdleReclaim: @Sendable () -> Bool
    private let applyTarget: @Sendable (UInt64) -> Void
    private let trimCaches: @Sendable (_ pressure: HypervisorMemoryPressure, _ aggressive: Bool) -> Void
    private let reclaimStats: (@Sendable () -> VirtioBalloon.ReclaimStats?)?

    init(
        configuredMemorySize: UInt64, guestSystem: GuestOperatingSystem?,
        idleDelay: DispatchTimeInterval = .seconds(15),
        deepIdleDelay: DispatchTimeInterval = .seconds(30),
        statsDelay: DispatchTimeInterval = .seconds(5),
        queue: DispatchQueue = DispatchQueue(label: "com.osmates.hypervisor.memory-reclaim", qos: .utility),
        aggressiveIdleReclaim: @escaping @Sendable () -> Bool = {
            HypervisorMemoryPolicy.aggressiveIdleReclaimEnabled()
        },
        applyTarget: @escaping @Sendable (UInt64) -> Void,
        trimCaches: @escaping @Sendable (_ pressure: HypervisorMemoryPressure, _ aggressive: Bool) -> Void,
        reclaimStats: (@Sendable () -> VirtioBalloon.ReclaimStats?)? = nil
    ) {
        self.configuredMemorySize = configuredMemorySize
        self.guestSystem = guestSystem
        self.idleDelay = idleDelay
        self.deepIdleDelay = deepIdleDelay
        self.statsDelay = statsDelay
        self.queue = queue
        self.aggressiveIdleReclaim = aggressiveIdleReclaim
        self.applyTarget = applyTarget
        self.trimCaches = trimCaches
        self.reclaimStats = reclaimStats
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
        let (source, idleWork, statsWork) = state.withLock {
            state -> ((any DispatchSourceMemoryPressure)?, DispatchWorkItem?, DispatchWorkItem?) in
            state.isStopped = true
            defer {
                state.source = nil
                state.idleWork = nil
                state.statsWork = nil
            }
            return (state.source, state.idleWork, state.statsWork)
        }
        idleWork?.cancel()
        statsWork?.cancel()
        source?.cancel()
    }

    func handlePressure(_ pressure: HypervisorMemoryPressure) {
        let aggressiveEnabled = aggressiveIdleReclaim()
        let action = state.withLock {
            state -> (target: UInt64?, trims: Bool, cancelledStats: DispatchWorkItem?) in
            guard !state.isStopped else { return (nil, false, nil) }
            state.pressure = pressure
            let target = HypervisorMemoryPolicy.targetMemorySize(
                configured: configuredMemorySize, pressure: pressure, idle: state.idleStage,
                system: guestSystem, aggressiveIdleReclaim: aggressiveEnabled)
            let changed = target != state.lastTarget
            let cancelledStats: DispatchWorkItem?
            if changed {
                state.lastTarget = target
                state.targetGeneration &+= 1
                cancelledStats = state.statsWork
                state.statsWork = nil
            } else {
                cancelledStats = nil
            }
            return (changed ? target : nil, pressure != .normal, cancelledStats)
        }
        action.cancelledStats?.cancel()
        if let target = action.target {
            Self.logger.notice(
                "Memory target updated for host pressure \(String(describing: pressure), privacy: .public): \(target >> 20) MiB"
            )
            applyLatestTarget()
        }
        if action.trims {
            trimCaches(pressure, true)
        }
    }

    func setIdle(_ idle: Bool) {
        if !idle {
            let (cancelledIdle, cancelledStats, changed) = state.withLock {
                state -> (DispatchWorkItem?, DispatchWorkItem?, Bool) in
                guard !state.isStopped else { return (nil, nil, false) }
                let idleWork = state.idleWork
                let statsWork = state.statsWork
                state.idleWork = nil
                state.statsWork = nil
                state.isIdle = false
                state.idleStage = .active
                state.idleEnteredAt = nil
                let target = HypervisorMemoryPolicy.targetMemorySize(
                    configured: configuredMemorySize, pressure: state.pressure, idle: .active, system: guestSystem)
                let changed = target != state.lastTarget
                if changed {
                    state.lastTarget = target
                    state.targetGeneration &+= 1
                }
                return (idleWork, statsWork, changed)
            }
            cancelledIdle?.cancel()
            cancelledStats?.cancel()
            if changed {
                applyLatestTarget()
            }
            return
        }
        let scheduled = state.withLock { state -> (work: DispatchWorkItem, deadline: DispatchTime)? in
            guard !state.isStopped, !state.isIdle else { return nil }
            let now = DispatchTime.now()
            state.isIdle = true
            state.idleEnteredAt = now
            let work = DispatchWorkItem { [weak self] in self?.applyIdleStage(.idle) }
            state.idleWork?.cancel()
            state.idleWork = work
            return (work, now + idleDelay)
        }
        if let scheduled {
            queue.asyncAfter(deadline: scheduled.deadline, execute: scheduled.work)
        }
    }

    private func applyIdleStage(_ stage: HypervisorIdleStage) {
        let aggressiveEnabled = aggressiveIdleReclaim()
        let action = state.withLock {
            state -> (
                changed: Bool, pressure: HypervisorMemoryPressure, aggressiveTrim: Bool,
                nextStage: (work: DispatchWorkItem, deadline: DispatchTime)?,
                cancelledStats: DispatchWorkItem?, statsWork: DispatchWorkItem?
            )? in
            guard !state.isStopped, state.isIdle else { return nil }
            state.idleWork = nil
            state.idleStage = stage
            let target = HypervisorMemoryPolicy.targetMemorySize(
                configured: configuredMemorySize, pressure: state.pressure, idle: stage, system: guestSystem,
                aggressiveIdleReclaim: aggressiveEnabled)
            let changed = target != state.lastTarget
            if changed {
                state.lastTarget = target
                state.targetGeneration &+= 1
            }
            let generation = state.targetGeneration
            let aggressiveTrim = state.pressure != .normal || (stage == .deepIdle && aggressiveEnabled)

            var nextStage: (DispatchWorkItem, DispatchTime)?
            if stage == .idle {
                let work = DispatchWorkItem { [weak self] in self?.applyIdleStage(.deepIdle) }
                state.idleWork = work
                nextStage = (work, (state.idleEnteredAt ?? .now()) + deepIdleDelay)
            }

            let cancelledStats = changed ? state.statsWork : nil
            var statsWork: DispatchWorkItem?
            if changed, reclaimStats != nil {
                let work = DispatchWorkItem { [weak self] in
                    self?.logSettledStats(
                        stage: stage, target: target, targetGeneration: generation, previousInflated: nil, attempt: 1)
                }
                state.statsWork = work
                statsWork = work
            }
            return (changed, state.pressure, aggressiveTrim, nextStage, cancelledStats, statsWork)
        }
        guard let action else { return }
        action.cancelledStats?.cancel()
        if action.changed {
            applyLatestTarget()
        }
        trimCaches(action.pressure, action.aggressiveTrim)
        if let next = action.nextStage {
            queue.asyncAfter(deadline: next.deadline, execute: next.work)
        }
        if let statsWork = action.statsWork {
            queue.asyncAfter(deadline: .now() + statsDelay, execute: statsWork)
        }
    }

    private func applyLatestTarget() {
        applyLock.withLock { _ in
            while true {
                let pending = state.withLock { state -> (target: UInt64, generation: UInt64)? in
                    guard !state.isStopped, state.appliedGeneration != state.targetGeneration else { return nil }
                    return (state.lastTarget, state.targetGeneration)
                }
                guard let pending else { return }
                applyTarget(pending.target)
                state.withLock { state in
                    state.appliedGeneration = pending.generation
                }
            }
        }
    }

    private func logSettledStats(
        stage: HypervisorIdleStage, target: UInt64, targetGeneration: UInt64, previousInflated: Int?, attempt: Int
    ) {
        let active = state.withLock { state -> Bool in
            guard !state.isStopped, state.isIdle, state.idleStage == stage,
                state.targetGeneration == targetGeneration
            else { return false }
            state.statsWork = nil
            return true
        }
        guard active, let stats = reclaimStats?() else { return }
        let stillInflating =
            attempt < Self.maxStatsChecks
            && stats.targetPages > 0
            && stats.inflatedPages > 0
            && stats.inflatedPages < Int(stats.targetPages)
            && previousInflated != stats.inflatedPages
        if stillInflating {
            let next = state.withLock { state -> DispatchWorkItem? in
                guard !state.isStopped, state.isIdle, state.idleStage == stage,
                    state.targetGeneration == targetGeneration
                else { return nil }
                let work = DispatchWorkItem { [weak self] in
                    self?.logSettledStats(
                        stage: stage, target: target, targetGeneration: targetGeneration,
                        previousInflated: stats.inflatedPages, attempt: attempt + 1)
                }
                state.statsWork = work
                return work
            }
            if let next {
                queue.asyncAfter(deadline: .now() + statsDelay, execute: next)
                return
            }
        }
        Self.logger.notice(
            "Idle memory reclaim settled (\(stage.rawValue, privacy: .public), target \(target >> 20) MiB): inflatedPages=\(stats.inflatedPages), reclaimedHostPages=\(stats.reclaimedHostPages), reclaimedMiB=\(stats.reclaimedMiB)"
        )
    }
}
