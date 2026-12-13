import Foundation
import OSMatesDomain

// The guest restart the accounts were checked in, done or failed, the check in flight, and a sign-in it may have missed
// (ADR-0251).
struct RunnerCompatibilityPack {
    var boot: Int?
    var accounts: Set<String> = []
    var running: Task<Void, Never>?
    var again = false
}

// Microsoft's Compatibility Pack for a Windows machine whose GPU offers Direct3D 12, once a boot for each account
// signed in at the screen, after the agent's hand-out: nothing waits for it, and a failure is its event's alone
// (ADR-0251).
extension VirtualMachineRunner {
    // At the agent's hand-out and at each sign-in.
    func startCompatibilityPack() {
        guard installation == nil, assignment?.spec.guestSystem == .windows else { return }
        guard compatibilityPack.running == nil else {
            compatibilityPack.again = true
            return
        }
        compatibilityPack.running = Task { [weak self] in
            await self?.provideCompatibilityPacks()
        }
    }

    private func provideCompatibilityPacks() async {
        defer { compatibilityPack.running = nil }
        repeat {
            compatibilityPack.again = false
            guard let agent = readyAgent() else { return }
            await provideCompatibilityPack(with: agent)
        } while compatibilityPack.again
    }

    private func provideCompatibilityPack(with agent: any GuestAgent) async {
        if compatibilityPack.boot != guestRestarts {
            compatibilityPack.boot = guestRestarts
            compatibilityPack.accounts = []
        }
        guard let machine, await machine.gpuOffersDirect3D12 else { return }
        guard let session = try? await agent.sessionState(), let user = session.user, !session.showsLoginScreen,
            !compatibilityPack.accounts.contains(user)
        else { return }
        compatibilityPack.accounts.insert(user)
        guard assignment?.spec.network != nil else {
            return log(
                "Microsoft's Compatibility Pack is not installed: the machine has no network to reach the Store.")
        }
        let failure: String
        do {
            switch try await checkCompatibilityPack(for: user, with: agent) {
            case .installed(let version):
                return log("Microsoft's Compatibility Pack \(version) is installed for \(user).")
            case .failed(let reason):
                failure = reason
            case .missing:
                guard let reason = try await installCompatibilityPack(for: user, with: agent) else { return }
                failure = reason
            }
        } catch ServiceError.guestNotSignedIn {
            // The account left the screen meanwhile; its next sign-in checks again.
            compatibilityPack.accounts.remove(user)
            return
        } catch ServiceError.guestRequestFailed(let reason) where agent.isConnected {
            failure = "the guest agent did not start it: \(reason)"
        } catch {
            // The agent went meanwhile; its next hand-out checks again.
            compatibilityPack.accounts.remove(user)
            return log(
                "Microsoft's Compatibility Pack was not checked for \(user): "
                    + GuestText.printable(String(describing: error)))
        }
        let reason = GuestText.capped(GuestText.printable(failure))
        log("Microsoft's Compatibility Pack is not installed for \(user): \(reason)")
        await record(.compatibilityPackNotInstalled(reason: reason))
    }

    private func checkCompatibilityPack(for user: String, with agent: any GuestAgent) async throws
        -> WindowsCompatibilityPack.Check
    {
        WindowsCompatibilityPack.judgeCheck(try await run(WindowsCompatibilityPack.check(for: user), with: agent))
    }

    // Nil once the pack is in place; its version, read back after winget, goes in the event.
    private func installCompatibilityPack(for user: String, with agent: any GuestAgent) async throws -> String? {
        let started = guestNow
        log("Installing Microsoft's Compatibility Pack from the Microsoft Store for \(user).")
        let result = try await run(WindowsCompatibilityPack.install(for: user), with: agent)
        if let failure = WindowsCompatibilityPack.installFailure(result) { return failure }
        switch try await checkCompatibilityPack(for: user, with: agent) {
        case .installed(let version):
            log("Microsoft's Compatibility Pack \(version) is installed for \(user) in \(guestTime(since: started)).")
            await record(.compatibilityPackInstalled(version: version))
            return nil
        case .missing:
            return "winget installed it, but Get-AppxPackage lists no \(WindowsCompatibilityPack.packageName)"
        case .failed(let reason):
            return reason
        }
    }

    // Each stream's last bytes: winget ends with its reason after pages of progress.
    private func run(_ request: GuestProcessRequest, with agent: any GuestAgent) async throws -> GuestCommandResult {
        let process = try await agent.startProcess(request, id: GuestProcessID.makeProcess(), again: false)
        let channel = AgentProcessChannel(agent: agent, process: process.process)
        async let output = Self.tail(of: .standardOutput, channel)
        async let errors = Self.tail(of: .standardError, channel)
        let (standardOutput, standardError) = try await (output, errors)
        let state = try await channel.waitForExit()
        await channel.releaseWhenAnswered()
        return GuestCommandResult(
            exitCode: state.exitCode, signal: state.signal, standardOutput: standardOutput,
            standardError: standardError, timedOut: state.timedOut)
    }

    private static func tail(of stream: GuestOutputStream, _ channel: AgentProcessChannel) async throws -> Data {
        var kept = Data()
        try await channel.receiveOutput(stream) { data in
            kept.append(data)
            if kept.count > GuestText.maximumLength * 4 {
                kept = Data(kept.suffix(GuestText.maximumLength * 4))
            }
        }
        return kept
    }
}
