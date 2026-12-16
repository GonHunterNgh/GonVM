import Foundation
import OSMatesDomain
import OSMatesStorage
import Testing
import Virtualization

@testable import OSMatesVirtualization

@MainActor
@Suite(.timeLimit(.minutes(1))) struct MemoryBalloonControllerTests {
    @Test func balloonReclaimsMemoryUnderHostPressure() {
        let fourGiB: UInt64 = 4 * 1_024 * 1_024 * 1_024
        #expect(MemoryBalloonPolicy.minimumGuestMemoryBytes == 1_024 * 1_024 * 1_024)
        #expect(MemoryBalloonPolicy.targetMemorySize(configured: fourGiB, pressure: .normal) == fourGiB)
        #expect(
            MemoryBalloonPolicy.targetMemorySize(configured: fourGiB, pressure: .warning)
                == UInt64(Double(fourGiB) * 0.70))
        #expect(MemoryBalloonPolicy.targetMemorySize(configured: fourGiB, pressure: .critical) == fourGiB / 2)

        let oneAndHalfGiB: UInt64 = 1_536 * 1_024 * 1_024
        #expect(
            MemoryBalloonPolicy.targetMemorySize(configured: oneAndHalfGiB, pressure: .warning)
                == UInt64(Double(oneAndHalfGiB) * 0.70))
        #expect(
            MemoryBalloonPolicy.targetMemorySize(configured: oneAndHalfGiB, pressure: .critical)
                == MemoryBalloonPolicy.minimumGuestMemoryBytes)

        let smallMemory: UInt64 = 512 * 1_024 * 1_024
        #expect(MemoryBalloonPolicy.targetMemorySize(configured: smallMemory, pressure: .normal) == smallMemory)
        #expect(MemoryBalloonPolicy.targetMemorySize(configured: smallMemory, pressure: .warning) == smallMemory)
        #expect(MemoryBalloonPolicy.targetMemorySize(configured: smallMemory, pressure: .critical) == smallMemory)
    }

    @Test func controllerAppliesPressureAndStopsCleanly() {
        let fourGiB: UInt64 = 4 * 1_024 * 1_024 * 1_024
        var recorded: [UInt64] = []
        let controller = MemoryBalloonController(configuredMemorySize: fourGiB) { target in
            recorded.append(target)
        }
        controller.start()
        controller.apply(pressure: .warning)
        controller.apply(pressure: .critical)
        controller.apply(pressure: .normal)
        controller.stop()

        #expect(
            recorded == [
                MemoryBalloonPolicy.targetMemorySize(configured: fourGiB, pressure: .warning),
                MemoryBalloonPolicy.targetMemorySize(configured: fourGiB, pressure: .critical),
                fourGiB,
            ])
    }

    @Test func linuxConfigurationAttachesMemoryBalloonAndMacOSDoesNot() throws {
        let folder = FileManager.default.temporaryDirectory.appending(
            path: "balloon-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let linuxKernelSpec = VirtualMachineSpec(
            name: "debian", cpuCount: 2, memorySize: 2 << 30,
            boot: .linuxKernel(LinuxKernelBoot(kernel: URL(filePath: "/vm/vmlinuz"), commandLine: "console=hvc0")),
            guestSystem: .linux)
        let linuxConfig = try VirtualMachineConfigurationBuilder().assemble(
            for: linuxKernelSpec, networkAttachment: nil)
        #expect(linuxConfig.memoryBalloonDevices.count == 1)
        #expect(linuxConfig.memoryBalloonDevices.first is VZVirtioTraditionalMemoryBalloonDeviceConfiguration)

        let linuxUEFISpec = VirtualMachineSpec(
            name: "ubuntu", cpuCount: 2, memorySize: 2 << 30,
            boot: .uefi(UEFIBoot(variableStore: folder.appending(path: "vars.bin"))),
            guestSystem: .linux)
        let uefiConfig = try VirtualMachineConfigurationBuilder().assemble(
            for: linuxUEFISpec, networkAttachment: nil)
        #expect(uefiConfig.memoryBalloonDevices.count == 1)
        #expect(uefiConfig.memoryBalloonDevices.first is VZVirtioTraditionalMemoryBalloonDeviceConfiguration)

        let macSpec = VirtualMachineSpec(
            name: "mac", cpuCount: 4, memorySize: 8 << 30,
            boot: .macOS(
                MacOSBoot(hardwareModel: URL(filePath: "/vm/model"), auxiliaryStorage: URL(filePath: "/vm/aux"))),
            display: DisplaySpec(width: 1920, height: 1200), guestSystem: .macOS)
        #expect(VirtualMachineConfigurationBuilder().memoryBalloonDevices(for: macSpec).isEmpty)

        let windowsSpec = VirtualMachineSpec(
            name: "win", cpuCount: 4, memorySize: 8 << 30,
            boot: .uefi(UEFIBoot(variableStore: folder.appending(path: "win-vars.bin"))),
            guestSystem: .windows)
        #expect(VirtualMachineConfigurationBuilder().memoryBalloonDevices(for: windowsSpec).isEmpty)
    }

    @Test func diskCompactionPolicyUsesDefaultAndCustomThresholds() {
        #expect(DiskCompactionPolicy.defaultFragmentThreshold == 50_000)
        #expect(!DiskCompactionPolicy.shouldAutoCompact(extentCount: 0))
        #expect(!DiskCompactionPolicy.shouldAutoCompact(extentCount: 49_999))
        #expect(DiskCompactionPolicy.shouldAutoCompact(extentCount: 50_000))
        #expect(DiskCompactionPolicy.shouldAutoCompact(extentCount: 120_000))
        #expect(!DiskCompactionPolicy.shouldAutoCompact(extentCount: 9_999, threshold: 10_000))
        #expect(DiskCompactionPolicy.shouldAutoCompact(extentCount: 10_000, threshold: 10_000))
    }
}
