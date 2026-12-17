import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesTesting
import Testing

@Suite(.timeLimit(.minutes(1))) struct GuestFileTransferTests {
    private static func runningSupervisor() async throws -> (
        supervisor: VirtualMachineSupervisor, control: FakeMachineControl, id: VirtualMachineID
    ) {
        let world = AgentWorld()
        let machine = try await world.machine()
        try await world.run(machine)
        return (world.supervisor, world.control, machine.id)
    }

    @Test func uploadsViaStagedWritesAndCommitsAtomically() async throws {
        let setup = try await Self.runningSupervisor()
        let contents = Data((0..<(GuestFile.maximumChunk * 2 + 10)).map { UInt8($0 % 251) })

        var pieces = [contents.prefix(128), contents.dropFirst(128)].makeIterator()
        let written = try await setup.supervisor.writeFile("/remote/app.bin", mode: 0o640, in: setup.id) {
            pieces.next().map { Data($0) }
        }

        #expect(written == UInt64(contents.count))
        #expect(setup.control.guest[file: "/remote/app.bin"] == contents)
        #expect(setup.control.guest.stagedFile("/remote/app.bin") == nil)
        #expect(setup.control.guest.answered.filter { $0 == "file/commit" }.count == 1)
    }

    @Test func writeFileWithDigestReturnsCommitDigestWithoutExtraDigestRPC() async throws {
        let setup = try await Self.runningSupervisor()
        let contents = Data("hello-commit-digest".utf8)
        var pieces = [contents].makeIterator()

        let result = try await setup.supervisor.writeFileWithDigest("/remote/digested.txt", mode: 0o644, in: setup.id) {
            pieces.next()
        }

        let digest = try #require(result.digest)
        #expect(result.bytes == UInt64(contents.count))
        #expect(digest.size == UInt64(contents.count))
        #expect(digest.sha256.count == 64)
        #expect(setup.control.guest.answered.filter { $0 == "file/commit" }.count == 1)
        #expect(!setup.control.guest.answered.contains("file/digest"))
    }

    @Test func fallsBackToLegacyDirectWriteWhenAgentRejectsStagedField() async throws {
        let setup = try await Self.runningSupervisor()
        setup.control.guest.setRejectsStagedWrites(true)
        let contents = Data((0..<(GuestFile.maximumChunk * 2 + 5)).map { UInt8($0 % 241) })

        var pieces = [contents.prefix(64), contents.dropFirst(64)].makeIterator()
        let written = try await setup.supervisor.writeFile("/remote/legacy-write.bin", mode: 0o600, in: setup.id) {
            pieces.next().map { Data($0) }
        }

        #expect(written == UInt64(contents.count))
        #expect(setup.control.guest[file: "/remote/legacy-write.bin"] == contents)
        #expect(setup.control.guest.stagedFile("/remote/legacy-write.bin") == nil)
        #expect(!setup.control.guest.answered.contains("file/commit"))
    }

    @Test func fallsBackToLegacyDirectWriteWhenAgentRejectsFileCommit() async throws {
        let setup = try await Self.runningSupervisor()
        setup.control.guest.setRejectsFileCommit(true)
        let contents = Data("hello-legacy-commit".utf8)

        var pieces = [contents].makeIterator()
        let written = try await setup.supervisor.writeFile("/remote/legacy-commit.txt", mode: 0o644, in: setup.id) {
            pieces.next()
        }

        #expect(written == UInt64(contents.count))
        #expect(setup.control.guest[file: "/remote/legacy-commit.txt"] == contents)
        #expect(setup.control.guest.stagedFile("/remote/legacy-commit.txt") == contents)
    }

    @Test func propagatesNonLegacyWriteFailureWithoutFallback() async throws {
        let setup = try await Self.runningSupervisor()
        setup.control.guest.restartAgent()

        await #expect(throws: ServiceError.self) {
            try await setup.supervisor.writeFile("/remote/denied.txt", in: setup.id) { Data("nope".utf8) }
        }
        #expect(setup.control.guest.answered.isEmpty)
    }
}
