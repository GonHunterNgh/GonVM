import Foundation
import OSMatesDomain
import OSMatesScanout
import Synchronization
import Testing

@testable import OSMatesHypervisor

// VIRTIO 1.3, 5.5: memory balloon PCI device, 16 KiB host-page coalesced reclaim/reuse, saved-state round-trip,
// GuestRAM madvise hooks, and host memory-pressure / idle reclaim policy.
@Suite(.timeLimit(.minutes(1))) struct VirtioBalloonTests {
    static let features =
        VirtioPCIFunction.version1 | VirtioPCIFunction.indirectDescriptors | VirtioBalloon.deflateOnOOM

    struct RangeCall: Equatable, Sendable {
        var offset: Int
        var length: Int
    }

    static func pfnBytes(_ pfns: [UInt32]) -> [UInt8] {
        pfns.flatMap { pfn in withUnsafeBytes(of: pfn.littleEndian, Array.init) }
    }

    @Test func describesItselfAndStaysInertWithoutADriver() {
        let driver = VirtioDriver()
        let sender = driver.interruptSender
        let calls = Mutex<[RangeCall]>([])
        let balloon = VirtioBalloon(
            memory: driver.memory, hostPageSize: 16_384,
            reclaim: { offset, length in
                calls.withLock { $0.append(RangeCall(offset: offset, length: length)) }
                return true
            },
            interruptLine: sender.line, sendMessage: sender.message)
        driver.attach(balloon)

        #expect(balloon.readConfiguration(at: 0, width: 4) == 0x1045_1AF4, "virtio-balloon, non-transitional")
        #expect(balloon.readConfiguration(at: 0x08, width: 4) >> 8 == 0x00_FF00)
        #expect(driver.offeredFeatures & VirtioBalloon.deflateOnOOM != 0)
        #expect(driver.common(0x12, width: 2) == 2, "inflate and deflate queues")
        for queue in 0..<2 {
            driver.setCommon(0x16, UInt64(queue), width: 2)
            #expect(driver.common(0x18, width: 2) == UInt64(VirtioBalloon.queueSize))
        }

        // Setting a memory target before any guest driver binds updates config num_pages safely without reclaiming.
        balloon.setTargetMemorySize(driver.memory.size - (4 << 20))
        #expect(balloon.targetBalloonPages == UInt32((4 << 20) >> 12))
        #expect(driver.configuration(0, width: 4) == UInt64((4 << 20) >> 12))
        #expect(balloon.reclaimedBytes == 0)
        #expect(calls.withLock { $0 }.isEmpty)
        #expect(!driver.line, "no interrupt while driver has not finished DRIVER_OK")
    }

    @Test func coalescesFour4KiBSubPagesIntoOne16KiBHostPageAndReusesOnDeflate() {
        let driver = VirtioDriver()
        let sender = driver.interruptSender
        let reclaimed = Mutex<[RangeCall]>([])
        let reused = Mutex<[RangeCall]>([])
        let balloon = VirtioBalloon(
            memory: driver.memory, hostPageSize: 16_384,
            reclaim: { offset, length in
                reclaimed.withLock { $0.append(RangeCall(offset: offset, length: length)) }
                return true
            },
            reuse: { offset, length in
                reused.withLock { $0.append(RangeCall(offset: offset, length: length)) }
            },
            interruptLine: sender.line, sendMessage: sender.message)
        driver.attach(balloon)
        driver.start(features: Self.features, queueSizes: [128, 128])

        // Base PFN of host page 100 (offset 100 * 16 KiB inside guest RAM).
        let basePFN = UInt32((VirtioDriver.base + 100 * 16_384) >> 12)

        // Inflating only 3 of the 4 sub-pages must NOT reclaim the 16 KiB host page yet.
        let threeSubPages = Self.pfnBytes([basePFN, basePFN + 1, basePFN + 2])
        driver.post(on: VirtioBalloon.Queue.inflate, readable: [driver.buffer(threeSubPages)])
        driver.notify(VirtioBalloon.Queue.inflate)
        #expect(driver.used(on: VirtioBalloon.Queue.inflate).count == 1)
        #expect(reclaimed.withLock { $0 }.isEmpty)
        #expect(balloon.reclaimedBytes == 0)

        // Inflating the 4th sub-page PLUS all 4 sub-pages of host page 101 must coalesce into one 32 KiB reclaim call.
        let pfn101 = basePFN + 4
        let rest = [basePFN + 3, pfn101, pfn101 + 1, pfn101 + 2, pfn101 + 3]
        driver.post(on: VirtioBalloon.Queue.inflate, readable: [driver.buffer(Self.pfnBytes(rest))])
        driver.notify(VirtioBalloon.Queue.inflate)
        #expect(driver.used(on: VirtioBalloon.Queue.inflate).count == 1)
        #expect(reclaimed.withLock { $0 } == [RangeCall(offset: 100 * 16_384, length: 32_768)])
        #expect(balloon.reclaimedBytes == 32_768)
        #expect(balloon.reclaimStats.inflatedPages == 8)
        #expect(balloon.reclaimStats.reclaimedHostPages == 2)

        // Re-inflating an already inflated PFN must not double-count inflatedPages.
        driver.post(on: VirtioBalloon.Queue.inflate, readable: [driver.buffer(Self.pfnBytes([basePFN]))])
        driver.notify(VirtioBalloon.Queue.inflate)
        #expect(driver.used(on: VirtioBalloon.Queue.inflate).count == 1)
        #expect(balloon.reclaimStats.inflatedPages == 8)

        // Guest writes `actual` config field (offset 4) and reads it back.
        driver.setCommon(0x2004, 8, width: 4)
        #expect(balloon.reportedActualPages == 8)
        #expect(driver.configuration(4, width: 4) == 8)

        // Deflating a single 4 KiB sub-page of host page 100 marks that 16 KiB host page reused immediately.
        driver.post(on: VirtioBalloon.Queue.deflate, readable: [driver.buffer(Self.pfnBytes([basePFN + 1]))])
        driver.notify(VirtioBalloon.Queue.deflate)
        #expect(driver.used(on: VirtioBalloon.Queue.deflate).count == 1)
        #expect(reused.withLock { $0 } == [RangeCall(offset: 100 * 16_384, length: 16_384)])
        #expect(balloon.reclaimedBytes == 16_384)
        #expect(balloon.reclaimStats.inflatedPages == 7)
        #expect(balloon.reclaimStats.reclaimedHostPages == 1)

        // Resetting the device releases remaining reclaimed host pages via reuse() before clearing bitmaps so XNU
        // MADV_FREE_REUSABLE pages are safely paired with MADV_FREE_REUSE across warm reboots.
        balloon.resetDevice()
        #expect(
            reused.withLock { $0 }
                == [RangeCall(offset: 100 * 16_384, length: 16_384), RangeCall(offset: 101 * 16_384, length: 16_384)])
        #expect(balloon.reclaimedBytes == 0)
        #expect(balloon.reclaimStats.inflatedPages == 0)
        #expect(balloon.reclaimStats.reclaimedHostPages == 0)
    }

    @Test func capturesAndRestoresSavedStateAndRejectsOutOfRangeTargets() throws {
        let driver = VirtioDriver()
        let sender = driver.interruptSender
        let balloon = VirtioBalloon(
            memory: driver.memory, hostPageSize: 16_384, reclaim: { _, _ in true },
            interruptLine: sender.line, sendMessage: sender.message)
        driver.attach(balloon)
        driver.start(features: Self.features, queueSizes: [128, 128])
        balloon.setTargetMemorySize(driver.memory.size - (2 << 20))
        driver.setCommon(0x2004, 512, width: 4)

        balloon.quiesce()
        let saved = balloon.capture()
        balloon.resume()

        let restored = VirtioBalloon(
            memory: driver.memory, hostPageSize: 16_384, reclaim: { _, _ in true },
            interruptLine: sender.line, sendMessage: sender.message)
        try restored.restore(saved)
        #expect(restored.targetBalloonPages == UInt32((2 << 20) >> 12))
        #expect(restored.reportedActualPages == 512)

        guard case .balloon(var bad) = saved else {
            Issue.record("expected balloon saved state")
            return
        }
        bad.numPages = UInt32((driver.memory.size >> 12) + 1)
        #expect(throws: HypervisorError.self) { try restored.restore(.balloon(bad)) }
    }

    @Test func guestRAMReclaimsAndReusesHostPageAlignedRanges() throws {
        let size = UInt64(max(GuestRAM.hostPageSize * 4, 65_536))
        let guestRAM = try GuestRAM(base: MemoryMap.ram, size: size)
        // Touch a page, advise it free, then reuse it.
        guestRAM.memory.write(Data(repeating: 0xAB, count: GuestRAM.hostPageSize), at: MemoryMap.ram)
        #expect(!guestRAM.reclaim(offset: 4096, length: GuestRAM.hostPageSize), "unaligned offset refused")
        #expect(!guestRAM.reclaim(offset: 0, length: Int(size) + GuestRAM.hostPageSize), "past end refused")
        #expect(guestRAM.reclaim(offset: 0, length: GuestRAM.hostPageSize))
        guestRAM.reuse(offset: 0, length: GuestRAM.hostPageSize)
        guestRAM.memory.write(Data(repeating: 0xCD, count: 16), at: MemoryMap.ram)
        #expect(guestRAM.memory.read(MemoryMap.ram, count: 16) == Data(repeating: 0xCD, count: 16))
    }

    @Test func pciSlotsPlaceBalloonAfterEntropyWithoutShiftingExistingDevices() throws {
        let without = try #require(PCISlots(diskCount: 2, socket: true, console: true, entropy: true, balloon: false))
        let with = try #require(PCISlots(diskCount: 2, socket: true, console: true, entropy: true, balloon: true))
        #expect(without.balloon == nil)
        #expect(with.display == without.display)
        #expect(with.network == without.network)
        #expect(with.fileSystem == without.fileSystem)
        #expect(with.socket == without.socket)
        #expect(with.console == without.console)
        #expect(with.entropy == without.entropy)
        #expect(with.balloon == (with.entropy ?? 0) + 1)

        // Linux enables balloon by default; Windows stays opt-in until EnableWindowsMemoryBalloon is true.
        let suite = "com.osmates.tests.balloon.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        let boot = EngineGraphicsTests.boot
        let linuxSpec = VirtualMachineSpec(
            name: "linux", cpuCount: 2, memorySize: 4 << 30, boot: .firmware(boot), disks: [], guestSystem: .linux)
        let windowsSpec = VirtualMachineSpec(
            name: "win", cpuCount: 4, memorySize: 8 << 30, boot: .firmware(boot), disks: [], guestSystem: .windows)
        #expect(
            HypervisorMachine.balloonEnabled(
                for: linuxSpec, linuxDevices: true, diskCount: 1, suiteName: suite, fallback: defaults))
        #expect(
            !HypervisorMachine.balloonEnabled(
                for: windowsSpec, linuxDevices: false, diskCount: 1, suiteName: suite, fallback: defaults))
        defaults.set(true, forKey: HypervisorMachine.windowsBalloonDefaultsKey)
        #expect(
            HypervisorMachine.balloonEnabled(
                for: windowsSpec, linuxDevices: false, diskCount: 1, suiteName: suite, fallback: defaults))
    }

    @Test func memoryPolicyAndHostReclaimerRespondToIdleAndPressure() throws {
        let eightGiB: UInt64 = 8 << 30
        let twoGiB: UInt64 = 2 << 30
        #expect(
            HypervisorMemoryPolicy.targetMemorySize(
                configured: eightGiB, pressure: .normal, isIdle: false, system: .windows) == eightGiB)
        #expect(
            HypervisorMemoryPolicy.targetMemorySize(
                configured: eightGiB, pressure: .normal, isIdle: true, system: .windows) == 6 << 30)
        #expect(
            HypervisorMemoryPolicy.targetMemorySize(
                configured: eightGiB, pressure: .normal, idle: .deepIdle, system: .windows,
                aggressiveIdleReclaim: true) == 4 << 30)
        #expect(
            HypervisorMemoryPolicy.targetMemorySize(
                configured: eightGiB, pressure: .normal, idle: .deepIdle, system: .windows,
                aggressiveIdleReclaim: false) == 6 << 30)
        #expect(
            HypervisorMemoryPolicy.targetMemorySize(
                configured: eightGiB, pressure: .warning, isIdle: false, system: .windows) == eightGiB * 70 / 100)
        #expect(
            HypervisorMemoryPolicy.targetMemorySize(
                configured: eightGiB, pressure: .warning, isIdle: true, system: .windows) == eightGiB * 60 / 100)
        #expect(
            HypervisorMemoryPolicy.targetMemorySize(
                configured: eightGiB, pressure: .warning, idle: .deepIdle, system: .windows,
                aggressiveIdleReclaim: true) == 4 << 30)
        #expect(
            HypervisorMemoryPolicy.targetMemorySize(
                configured: eightGiB, pressure: .warning, idle: .deepIdle, system: .windows,
                aggressiveIdleReclaim: false) == eightGiB * 60 / 100)
        #expect(
            HypervisorMemoryPolicy.targetMemorySize(
                configured: eightGiB, pressure: .critical, isIdle: false, system: .windows) == 4 << 30)
        // Floors keep Windows >= 2 GiB and Linux >= 1 GiB.
        #expect(
            HypervisorMemoryPolicy.targetMemorySize(
                configured: twoGiB, pressure: .normal, idle: .deepIdle, system: .windows,
                aggressiveIdleReclaim: true) == twoGiB)
        #expect(
            HypervisorMemoryPolicy.targetMemorySize(
                configured: twoGiB, pressure: .normal, idle: .deepIdle, system: .linux,
                aggressiveIdleReclaim: true) == 1 << 30)
        #expect(
            HypervisorMemoryPolicy.targetMemorySize(
                configured: twoGiB, pressure: .critical, isIdle: true, system: .windows) == twoGiB)
        #expect(
            HypervisorMemoryPolicy.targetMemorySize(
                configured: twoGiB, pressure: .critical, isIdle: true, system: .linux) == 1 << 30)

        // Shared AggressiveIdleMemoryReclaim preference defaults to true and respects explicit false/true.
        let suite = "com.osmates.tests.reclaim.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        #expect(HypervisorMemoryPolicy.aggressiveIdleReclaimEnabled(suiteName: suite, fallback: defaults))
        defaults.set(false, forKey: HypervisorMemoryPolicy.aggressiveIdleReclaimKey)
        #expect(!HypervisorMemoryPolicy.aggressiveIdleReclaimEnabled(suiteName: suite, fallback: defaults))
        defaults.set(true, forKey: HypervisorMemoryPolicy.aggressiveIdleReclaimKey)
        #expect(HypervisorMemoryPolicy.aggressiveIdleReclaimEnabled(suiteName: suite, fallback: defaults))

        struct TrimCall: Equatable, Sendable {
            var pressure: HypervisorMemoryPressure
            var aggressive: Bool
            var target: UInt64?
        }

        let targets = Mutex<[UInt64]>([])
        let trims = Mutex<[TrimCall]>([])
        let statsRead = DispatchSemaphore(value: 0)
        let deepIdleSettled = DispatchSemaphore(value: 0)
        let reclaimer = HostMemoryReclaimer(
            configuredMemorySize: eightGiB, guestSystem: .windows,
            idleDelay: .milliseconds(30), deepIdleDelay: .milliseconds(80), statsDelay: .milliseconds(20),
            aggressiveIdleReclaim: { true },
            applyTarget: { target in
                targets.withLock { $0.append(target) }
            },
            trimCaches: { pressure, aggressive in
                let latestTarget = targets.withLock { $0.last }
                trims.withLock {
                    $0.append(TrimCall(pressure: pressure, aggressive: aggressive, target: latestTarget))
                }
                if pressure == .normal, aggressive { deepIdleSettled.signal() }
            },
            reclaimStats: {
                statsRead.signal()
                return VirtioBalloon.ReclaimStats(
                    targetPages: UInt32((4 << 30) >> 12), actualPages: UInt32((4 << 30) >> 12),
                    inflatedPages: Int((4 << 30) >> 12), reclaimedHostPages: 200_000,
                    reclaimedBytes: 200_000 * 16_384)
            })
        defer { reclaimer.stop() }

        // Entering idle settles in two stages: 75% + non-aggressive trim, then 50% + aggressive trim on deep idle.
        reclaimer.setIdle(true)
        #expect(deepIdleSettled.wait(timeout: .now() + 2) == .success)
        #expect(statsRead.wait(timeout: .now() + 2) == .success)
        #expect(targets.withLock { $0 } == [6 << 30, 4 << 30])
        #expect(
            trims.withLock { $0 }
                == [
                    TrimCall(pressure: .normal, aggressive: false, target: 6 << 30),
                    TrimCall(pressure: .normal, aggressive: true, target: 4 << 30),
                ])

        // Returning active immediately restores 100% target.
        reclaimer.setIdle(false)
        #expect(targets.withLock { $0.last } == eightGiB)

        // Warning and critical host pressure immediately lower target and trim caches aggressively.
        reclaimer.handlePressure(.warning)
        #expect(targets.withLock { $0.last } == eightGiB * 70 / 100)
        #expect(
            trims.withLock { $0.last }
                == TrimCall(pressure: .warning, aggressive: true, target: eightGiB * 70 / 100))

        reclaimer.handlePressure(.critical)
        #expect(targets.withLock { $0.last } == 4 << 30)
        #expect(trims.withLock { $0.last } == TrimCall(pressure: .critical, aggressive: true, target: 4 << 30))

        reclaimer.handlePressure(.normal)
        #expect(targets.withLock { $0.last } == eightGiB)

        // When aggressive idle reclaim is off, deep idle keeps the gentle 75% target and avoids aggressive GPU trim.
        let gentleTargets = Mutex<[UInt64]>([])
        let gentleTrims = Mutex<[TrimCall]>([])
        let secondTrim = DispatchSemaphore(value: 0)
        let gentleReclaimer = HostMemoryReclaimer(
            configuredMemorySize: eightGiB, guestSystem: .windows,
            idleDelay: .milliseconds(25), deepIdleDelay: .milliseconds(60),
            aggressiveIdleReclaim: { false },
            applyTarget: { target in gentleTargets.withLock { $0.append(target) } },
            trimCaches: { pressure, aggressive in
                let latestTarget = gentleTargets.withLock { $0.last }
                let count = gentleTrims.withLock { list -> Int in
                    list.append(TrimCall(pressure: pressure, aggressive: aggressive, target: latestTarget))
                    return list.count
                }
                if count == 2 { secondTrim.signal() }
            })
        defer { gentleReclaimer.stop() }
        gentleReclaimer.setIdle(true)
        #expect(secondTrim.wait(timeout: .now() + 2) == .success)
        #expect(gentleTargets.withLock { $0 } == [6 << 30])
        #expect(gentleTrims.withLock { $0 }.allSatisfy { !$0.aggressive && $0.target == 6 << 30 })
    }

    // Concurrent activity restore during idle target application must never leave a stale lower target applied,
    // and host pressure changes must invalidate pending idle statistics work for the superseded target.
    @Test func serializesTargetApplicationAndCancelsSupersededStats() {
        let eightGiB: UInt64 = 8 << 30
        let applied = Mutex<[UInt64]>([])
        let enteredIdleApply = DispatchSemaphore(value: 0)
        let releaseIdleApply = DispatchSemaphore(value: 0)
        let blockedOnce = Mutex(false)
        let raceReclaimer = HostMemoryReclaimer(
            configuredMemorySize: eightGiB, guestSystem: .windows,
            idleDelay: .milliseconds(20), deepIdleDelay: .seconds(10),
            applyTarget: { target in
                let shouldBlock = blockedOnce.withLock { blocked -> Bool in
                    guard !blocked, target == 6 << 30 else { return false }
                    blocked = true
                    return true
                }
                if shouldBlock {
                    enteredIdleApply.signal()
                    _ = releaseIdleApply.wait(timeout: .now() + 2)
                }
                applied.withLock { $0.append(target) }
            },
            trimCaches: { _, _ in })
        defer { raceReclaimer.stop() }

        raceReclaimer.setIdle(true)
        #expect(enteredIdleApply.wait(timeout: .now() + 2) == .success)
        let activeDone = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            raceReclaimer.setIdle(false)
            activeDone.signal()
        }
        Thread.sleep(forTimeInterval: 0.02)
        releaseIdleApply.signal()
        #expect(activeDone.wait(timeout: .now() + 2) == .success)
        #expect(applied.withLock { $0.last } == eightGiB)

        // Pressure update before statsDelay cancels pending idle stats work for the superseded target.
        let lightIdleDone = DispatchSemaphore(value: 0)
        let statsCalls = Mutex(0)
        let statsReclaimer = HostMemoryReclaimer(
            configuredMemorySize: eightGiB, guestSystem: .windows,
            idleDelay: .milliseconds(20), deepIdleDelay: .seconds(10), statsDelay: .milliseconds(80),
            applyTarget: { _ in },
            trimCaches: { pressure, _ in
                if pressure == .normal { lightIdleDone.signal() }
            },
            reclaimStats: {
                statsCalls.withLock { $0 += 1 }
                return VirtioBalloon.ReclaimStats(
                    targetPages: 0, actualPages: 0, inflatedPages: 0, reclaimedHostPages: 0, reclaimedBytes: 0)
            })
        defer { statsReclaimer.stop() }
        statsReclaimer.setIdle(true)
        #expect(lightIdleDone.wait(timeout: .now() + 2) == .success)
        statsReclaimer.handlePressure(.warning)
        Thread.sleep(forTimeInterval: 0.14)
        #expect(statsCalls.withLock { $0 } == 0)
    }
}
