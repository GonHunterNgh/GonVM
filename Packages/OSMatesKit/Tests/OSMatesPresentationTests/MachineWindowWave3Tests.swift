import Foundation
import OSMatesDomain
import OSMatesExpectations
import OSMatesPresentation
import OSMatesTesting
import Testing

@testable import OSMatesApplication

@MainActor
@Suite(.timeLimit(.minutes(1))) struct MachineWindowWave3Tests {
    @Test func windowsThemeScriptIsPureASCIIWithoutBOMAndTargetsSignedInUserHives() {
        for (theme, expectedValue) in [
            (MachineWindowModel.WindowsTheme.light, "$v = 1"),
            (MachineWindowModel.WindowsTheme.dark, "$v = 0"),
        ] {
            let script = MachineWindowModel.windowsThemeScript(for: theme)
            #expect(!script.hasPrefix("\u{FEFF}"), "no UTF-8 BOM")
            let allASCII = script.unicodeScalars.allSatisfy(\.isASCII)
            #expect(allASCII, "PowerShell 5.1 requires pure ASCII")
            #expect(script.contains(expectedValue))
            #expect(script.contains("Registry::HKEY_USERS"))
            #expect(script.contains("S-1-5-21-"))
            #expect(script.contains("*_Classes"))
            #expect(script.contains("AppsUseLightTheme"))
            #expect(script.contains("SystemUsesLightTheme"))
            #expect(script.contains("Stop-Process -Name explorer"))
        }
    }

    @Test func resourcePreferencesMatchSharedSuiteDefaultsAndPersist() {
        let suite = "com.osmates.tests.w3.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }

        #expect(SharedAppDefaults.suiteName == "com.osmates.OSMates")
        #expect(AutoCompactPreference.key == "AutoCompactOnStop")
        #expect(MemoryReclaimPreference.windowsBalloonKey == "EnableWindowsMemoryBalloon")
        #expect(MemoryReclaimPreference.aggressiveIdleReclaimKey == "AggressiveIdleMemoryReclaim")

        let compact = AutoCompactPreference(suite: suite)
        let reclaim = MemoryReclaimPreference(suite: suite)

        #expect(compact.isOn == false)
        #expect(reclaim.windowsBalloonEnabled == false)
        #expect(reclaim.aggressiveIdleReclaimEnabled == true)

        compact.isOn = true
        reclaim.windowsBalloonEnabled = true
        reclaim.aggressiveIdleReclaimEnabled = false

        #expect(compact.isOn == true)
        #expect(reclaim.windowsBalloonEnabled == true)
        #expect(reclaim.aggressiveIdleReclaimEnabled == false)
    }

    @Test func keychainSignInAndWindowsThemeGateOnGuestAgentAndSystem() async throws {
        let launcher = FakeWorkerLauncher()
        let control = FakeMachineControl(display: DisplaySpec(width: 1280, height: 800))
        let engine = FakeEngine()
        let supervisor = VirtualMachineSupervisor(
            networks: FakeNetworkProvider(), launcher: launcher, library: .fake(), hostNetwork: FakeHostNetwork(),
            processes: FakeProcessMonitor(), processIdentifier: 1, version: "1",
            timing: VirtualMachineSupervisor.Timing(workerExit: .milliseconds(500)))

        var request = MachineRequest(
            name: "win11", image: "debian-13", cpuCount: 2, memorySize: 4 << 30, diskSize: 32 << 30)
        request.display = DisplaySpec(width: 1280, height: 800)
        let configuration = try await supervisor.createMachine(request)
        _ = try await supervisor.startMachine(named: "win11")
        _ = try await supervisor.checkIn(configuration.id, worker: 7, control: control)
        try await supervisor.report(.running, detail: nil, for: configuration.id)

        let spec = VirtualMachineSpec(
            id: configuration.id, name: "win11", cpuCount: 2, memorySize: 4 << 30,
            boot: .uefi(UEFIBoot(variableStore: URL(filePath: "/dev/nvram.bin"))),
            display: DisplaySpec(width: 1280, height: 800), guestSystem: .windows)
        let runner = VirtualMachineRunner(
            id: spec.id, worker: 7, coordinator: FakeWorkerCoordinator(assignment: MachineAssignment(spec: spec)),
            engine: engine, hostNetwork: FakeHostNetwork(), guestAgents: .success(FakeGuestAgent.packages))
        let service = ForwardingService(supervisor)
        let model = MachineWindowModel(
            spec: spec, runner: runner, service: service, worker: 7,
            timing: MachineWindowModel.Timing(
                eventWait: .milliseconds(100), startWait: .seconds(5), shutdownWait: .seconds(5),
                retry: .milliseconds(20)))

        // Before running or connecting the guest agent, both actions are disabled.
        #expect(!model.canSignInFromKeychain)
        #expect(!model.canChangeWindowsTheme)

        Task { await model.follow() }
        let run = Task { await runner.run(MachineAssignment(spec: spec)) }
        try await observing { model.report.state == .running }
        let machine = try #require(engine.machines.first)
        try await eventually(timeout: .seconds(3)) {
            await model.refreshGuestAgent()
            return model.hasGuestAgent
        }

        #expect(model.canSignInFromKeychain)
        #expect(model.canChangeWindowsTheme)

        // Keychain sign-in forwards directly to osmatesd's signIn without handling passwords in the UI model.
        _ = try? await model.signInFromKeychain()
        #expect(service.calls("signIn") == 1)

        // Windows theme toggle executes PowerShell via guest exec and records the chosen theme.
        try await model.setWindowsTheme(.dark)
        #expect(model.windowsTheme == .dark)
        #expect(service.calls("guest") >= 1)

        machine.finish(with: .stopped)
        await run.value
        try await supervisor.report(.stopped, detail: nil, for: spec.id)
        try await observing { model.report.state == .stopped }
        #expect(!model.canSignInFromKeychain)
        #expect(!model.canChangeWindowsTheme)
    }

    @Test func linuxGuestDoesNotEnableKeychainSignInEvenWhenAgentConnects() async throws {
        let engine = FakeEngine()
        let supervisor = VirtualMachineSupervisor(
            networks: FakeNetworkProvider(), launcher: FakeWorkerLauncher(), library: .fake(),
            hostNetwork: FakeHostNetwork(), processes: FakeProcessMonitor(), processIdentifier: 1, version: "1",
            timing: VirtualMachineSupervisor.Timing(workerExit: .milliseconds(500)))
        let spec = VirtualMachineSpec(
            name: "debian", cpuCount: 2, memorySize: 2 << 30,
            boot: .uefi(UEFIBoot(variableStore: URL(filePath: "/dev/nvram.bin"))),
            display: DisplaySpec(width: 1280, height: 800), guestSystem: .linux)
        let runner = VirtualMachineRunner(
            id: spec.id, worker: 7, coordinator: FakeWorkerCoordinator(assignment: MachineAssignment(spec: spec)),
            engine: engine, hostNetwork: FakeHostNetwork(), guestAgents: .success(FakeGuestAgent.packages))
        let model = MachineWindowModel(spec: spec, runner: runner, service: supervisor, worker: 7)

        Task { await model.follow() }
        let run = Task { await runner.run(MachineAssignment(spec: spec)) }
        try await observing { model.report.state == .running }
        let machine = try #require(engine.machines.first)
        try await eventually(timeout: .seconds(3)) {
            await model.refreshGuestAgent()
            return model.hasGuestAgent
        }

        #expect(model.hasGuestAgent)
        #expect(!model.canSignInFromKeychain)
        #expect(!model.canChangeWindowsTheme)

        machine.finish(with: .stopped)
        await run.value
    }
}
