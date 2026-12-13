import Foundation
import OSMatesDomain
import OSMatesExpectations
import OSMatesTesting
import Synchronization
import Testing

@testable import OSMatesApplication

// ADR-0251: a Windows machine whose GPU offers Direct3D 12 gets Microsoft's Compatibility Pack from the Store, as the
// account at the screen, once a boot for each account, after the agent serves.
@Suite(.timeLimit(.minutes(1))) struct RunnerCompatibilityPackTests {
    let engine = FakeEngine()
    let logged = Locked<[String]>([])

    static let version = "1.2404.1.0"

    // The guest's answers: Get-AppxPackage lists what `installed` holds, and winget installs it with `wingetExit`.
    final class Guest: Sendable {
        let installed = Mutex<String?>(nil)
        let wingetExit = Mutex<Int32>(0)
        let wingetOutput = Mutex("")

        var responder: FakeGuestAgent.Responder {
            { [self] command in
                if command.arguments.contains("winget") {
                    let code = wingetExit.withLock { $0 }
                    if code == 0 { installed.withLock { $0 = RunnerCompatibilityPackTests.version } }
                    return GuestCommandResult(exitCode: code, standardOutput: Data(wingetOutput.withLock { $0 }.utf8))
                }
                if command.arguments.first == WindowsGuestTool.powerShell.path {
                    return GuestCommandResult(exitCode: 0, standardOutput: Data((installed.withLock { $0 } ?? "").utf8))
                }
                return GuestCommandResult(exitCode: 0)
            }
        }
    }

    func running(
        direct3D12: Bool = true, guest: Guest = Guest(), network: Bool = true,
        prepare: @escaping @Sendable (FakeGuestAgent) -> Void = { _ in }
    ) async throws -> (machine: FakeMachine, coordinator: FakeWorkerCoordinator, run: Task<Void, Never>) {
        engine.virtioGPU = .accelerated
        engine.gpuOffersDirect3D12 = direct3D12
        engine.prepareGuest = { agent in
            agent.identity = FakeGuestAgent.identity(system: .windows)
            agent.responder = guest.responder
            // The accelerated GPU with the 3D driver in place, so the boot's driver pass installs nothing.
            agent.devices = [
                GuestDeviceDriver(
                    instance: RunnerWindowsGraphicsDriverTests.accelerated, present: true, inf: "oem4.inf",
                    version: RunnerWindowsGraphicsDriverTests.version)
            ]
            prepare(agent)
        }
        var spec = RunnerWindowsGraphicsDriverTests.spec()
        if !network {
            spec.network = nil
        }
        let assignment = MachineAssignment(spec: spec)
        let coordinator = FakeWorkerCoordinator(assignment: assignment)
        let timing = VirtualMachineRunner.Timing(
            guestAgentWait: .seconds(5), heartbeatInterval: .milliseconds(20), heartbeatTimeout: .milliseconds(200),
            agentLostAfter: .seconds(10), unresponsiveAfter: .seconds(20), pasteWait: .milliseconds(100),
            driverRemovalRetryEvery: .milliseconds(10), gpuDrawsAfterLogin: .seconds(30))
        let logged = logged
        let runner = VirtualMachineRunner(
            id: spec.id, worker: 77, coordinator: coordinator, engine: engine, hostNetwork: FakeHostNetwork(),
            retryDelays: [.milliseconds(1)], timing: timing, guestAgents: .success(FakeGuestAgent.packages),
            log: { line in logged.withLock { $0.append(line) } }, windowsDriverFiles: FakeWindowsDriverFiles(),
            driverSet: FakeWindowsDriverFiles.set, graphicsDriver: FakeWindowsDriverFiles.graphicsDriver)
        let run = Task { await runner.run(assignment) }
        try await eventually { coordinator.reportedStates == [.running] }
        return (try #require(engine.machines.last), coordinator, run)
    }

    func stop(_ machine: FakeMachine, _ run: Task<Void, Never>) async throws {
        machine.finish(with: .stopped)
        try await value(of: run)
    }

    static func packCommands(_ machine: FakeMachine) -> [GuestCommand] {
        machine.guest.commands.filter { command in
            command.arguments.contains("winget") || command.arguments.first == WindowsGuestTool.powerShell.path
        }
    }

    static func packEvents(_ coordinator: FakeWorkerCoordinator) -> [VirtualMachineEvent.Kind] {
        coordinator.events.filter { kind in
            switch kind {
            case .compatibilityPackInstalled, .compatibilityPackNotInstalled: true
            default: false
            }
        }
    }

    // Get-AppxPackage finds none, winget installs it from the msstore source, and Get-AppxPackage reads its version
    // back, each as the account at the screen; the agent served before any of it.
    @Test func installsThePackForTheAccountAtTheScreen() async throws {
        let (machine, coordinator, run) = try await running()
        try await eventually { Self.packEvents(coordinator) == [.compatibilityPackInstalled(version: Self.version)] }

        let commands = Self.packCommands(machine)
        #expect(commands.count == 3, "\(commands.map(\.arguments))")
        #expect(commands.allSatisfy { $0.runsOnDesktop && $0.user == "me" })
        #expect(commands[0].arguments.first == WindowsGuestTool.powerShell.path)
        #expect(
            commands[1].arguments
                == [
                    WindowsGuestTool.cmd.path, "/c", "winget", "install", "--id", "9NQPSL29BFFF", "--source", "msstore",
                    "--exact", "--silent", "--accept-package-agreements", "--accept-source-agreements",
                    "--disable-interactivity",
                ])
        #expect(commands[1].timeout == .seconds(15 * 60))
        let connected = coordinator.events.firstIndex { if case .agentConnected = $0 { true } else { false } }
        let installed = coordinator.events.firstIndex {
            if case .compatibilityPackInstalled = $0 { true } else { false }
        }
        #expect(connected != nil && installed != nil && connected! < installed!)
        #expect(logged.value.contains { $0.contains("Compatibility Pack \(Self.version) is installed for me in") })
        try await stop(machine, run)
    }

    // An account that has the pack gets nothing new, and no event.
    @Test func leavesAnInstalledPackAlone() async throws {
        let guest = Guest()
        guest.installed.withLock { $0 = Self.version }
        let (machine, coordinator, run) = try await running(guest: guest)
        try await eventually { logged.value.contains { $0.contains("\(Self.version) is installed for me.") } }
        #expect(Self.packCommands(machine).count == 1)
        #expect(Self.packEvents(coordinator).isEmpty)
        try await stop(machine, run)
    }

    // A GPU without Direct3D 12 has no adapter for the pack's OpenGL, and a machine without a network no Store.
    @Test(arguments: [(false, true), (true, false)]) func needsDirect3D12AndANetwork(direct3D12: Bool, network: Bool)
        async throws
    {
        let (machine, coordinator, run) = try await running(direct3D12: direct3D12, network: network)
        try await eventually { coordinator.events.contains { if case .agentConnected = $0 { true } else { false } } }
        try await Task.sleep(for: .milliseconds(200))
        #expect(Self.packCommands(machine).isEmpty)
        #expect(Self.packEvents(coordinator).isEmpty)
        #expect(network || logged.value.contains { $0.contains("no network to reach the Store") })
        try await stop(machine, run)
    }

    // winget's failure keeps its code and its last words, after its progress; the machine runs on.
    @Test func aFailureIsTheEventsAlone() async throws {
        let guest = Guest()
        guest.wingetExit.withLock { $0 = Int32(bitPattern: 0x8A15_001B) }
        guest.wingetOutput.withLock {
            $0 = "   -    \r   \\    \r  ██████  1.00 MB / 4.00 MB\rThe Microsoft Store client is blocked by policy\r\n"
        }
        let (machine, coordinator, run) = try await running(guest: guest)
        try await eventually { !Self.packEvents(coordinator).isEmpty }
        #expect(
            Self.packEvents(coordinator) == [
                .compatibilityPackNotInstalled(
                    reason: "winget install --id 9NQPSL29BFFF --source msstore exited with 0x8A15001B: The Microsoft "
                        + "Store client is blocked by policy")
            ])
        #expect(coordinator.reportedStates == [.running])
        try await stop(machine, run)
    }

    // An agent that will not start Windows PowerShell gives its words; the start still went through.
    @Test func anAgentThatRefusesGivesItsReason() async throws {
        let (machine, coordinator, run) = try await running(prepare: { agent in
            agent.refuseToStart(WindowsGuestTool.powerShell.path, because: "the program is blocked")
        })
        try await eventually { !Self.packEvents(coordinator).isEmpty }
        #expect(
            Self.packEvents(coordinator) == [
                .compatibilityPackNotInstalled(reason: "the guest agent did not start it: the program is blocked")
            ])
        #expect(!machine.guest.journal.contains { $0.contains("winget") })
        #expect(coordinator.reportedStates == [.running])
        try await stop(machine, run)
    }

    // Nobody at the screen at the hand-out: the account that signs in later gets it.
    @Test func waitsForSomeoneToSignIn() async throws {
        let (machine, coordinator, run) = try await running(prepare: { agent in
            agent.session = GuestSessionState(isGraphical: true, user: nil, showsLoginScreen: true)
        })
        try await eventually { coordinator.events.contains { if case .agentConnected = $0 { true } else { false } } }
        try await Task.sleep(for: .milliseconds(200))
        #expect(Self.packCommands(machine).isEmpty)

        machine.guest.session = GuestSessionState(isGraphical: true, user: "me")
        try await eventually { Self.packEvents(coordinator) == [.compatibilityPackInstalled(version: Self.version)] }
        try await stop(machine, run)
    }

    // Once a boot for an account, whatever its outcome; Windows' next start checks again.
    @Test func checksOnceABootForEachAccount() async throws {
        let guest = Guest()
        guest.wingetExit.withLock { $0 = Int32(bitPattern: 0x8A15_0008) }
        let (machine, coordinator, run) = try await running(guest: guest)
        try await eventually { Self.packEvents(coordinator).count == 1 }

        machine.guest.session = GuestSessionState(isGraphical: true, user: nil, showsLoginScreen: true)
        try await Task.sleep(for: .milliseconds(100))
        machine.guest.session = GuestSessionState(isGraphical: true, user: "me")
        try await Task.sleep(for: .milliseconds(200))
        #expect(Self.packEvents(coordinator).count == 1, "the same boot")

        machine.guest.restartAgent()
        machine.emit(.restarted(lastScreen: nil))
        try await eventually { Self.packEvents(coordinator).count == 2 }
        try await stop(machine, run)
    }
}
