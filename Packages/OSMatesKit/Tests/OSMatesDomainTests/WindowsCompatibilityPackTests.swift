import Foundation
import Testing

@testable import OSMatesDomain

// ADR-0251: what the worker asks of the account at the screen, and how it reads the answers.
@Suite struct WindowsCompatibilityPackTests {
    static func result(_ code: UInt32, output: String = "", errors: String = "", timedOut: Bool = false)
        -> GuestCommandResult
    {
        GuestCommandResult(
            exitCode: Int32(bitPattern: code), standardOutput: Data(output.utf8), standardError: Data(errors.utf8),
            timedOut: timedOut)
    }

    // Both run on the account's desktop, as that account: the Store's packages are each account's own.
    @Test func runsAsTheAccountAtTheScreen() throws {
        let check = WindowsCompatibilityPack.check(for: "me")
        #expect(check.runsOnDesktop && check.user == "me" && check.timeout == .seconds(60))
        #expect(check.arguments.first == WindowsGuestTool.powerShell.path)
        let encoded = try #require(check.arguments.last.flatMap { Data(base64Encoded: $0) })
        let text = String(
            decoding: stride(from: 0, to: encoded.count, by: 2).map {
                UInt16(encoded[$0]) | UInt16(encoded[$0 + 1]) << 8
            }, as: UTF16.self)
        #expect(text.contains("Get-AppxPackage -Name 'Microsoft.D3DMappingLayers'"), "\(text)")

        let install = WindowsCompatibilityPack.install(for: "me")
        #expect(install.runsOnDesktop && install.user == "me" && install.timeout == .seconds(15 * 60))
        #expect(install.arguments.prefix(4) == [WindowsGuestTool.cmd.path, "/c", "winget", "install"])
        #expect(install.arguments.contains("9NQPSL29BFFF") && install.arguments.contains("msstore"))
        #expect(install.environment.isEmpty, "the account's own")
    }

    @Test func readsTheVersionGetAppxPackageLists() {
        #expect(
            WindowsCompatibilityPack.judgeCheck(Self.result(0, output: "1.2404.1.0"))
                == .installed(version: "1.2404.1.0"))
        #expect(WindowsCompatibilityPack.judgeCheck(Self.result(0, output: " \r\n")) == .missing)
        #expect(
            WindowsCompatibilityPack.judgeCheck(Self.result(0, output: "1.2404.1.0; del *"))
                == .failed("Get-AppxPackage answered with no version"))
        #expect(
            WindowsCompatibilityPack.judgeCheck(Self.result(0, output: "1.2.3.4.5"))
                == .failed("Get-AppxPackage answered with no version"))
        #expect(
            WindowsCompatibilityPack.judgeCheck(Self.result(1, errors: "The service cannot be started.\r\n"))
                == .failed("Get-AppxPackage exited with 1: The service cannot be started."))
        #expect(
            WindowsCompatibilityPack.judgeCheck(Self.result(0, timedOut: true))
                == .failed("Get-AppxPackage ran past 1 minute"))
    }

    // Installed, found installed, or nothing to upgrade: winget's codes for a package in place.
    @Test func takesWingetsCodesForAPackInPlace() {
        for code: UInt32 in [0, 0x8A15_0061, 0x8A15_002B] {
            #expect(WindowsCompatibilityPack.installFailure(Self.result(code)) == nil, "\(code)")
        }
    }

    // Any other end keeps the command, the code as winget's HRESULT, and its last words after its progress.
    @Test func keepsWingetsWordsForAnyOtherEnd() {
        let command = "winget install --id 9NQPSL29BFFF --source msstore"
        #expect(
            WindowsCompatibilityPack.installFailure(
                Self.result(
                    0x8A15_0008,
                    output: "  -  \r  ████▒▒▒▒  1.00 MB / 4.00 MB\r\nDownloading installer failed\r\n  \r\n"))
                == "\(command) exited with 0x8A150008: Downloading installer failed")
        #expect(WindowsCompatibilityPack.installFailure(Self.result(1)) == "\(command) exited with 1")
        #expect(
            WindowsCompatibilityPack.installFailure(Self.result(0, timedOut: true))
                == "\(command) ran past 15 minutes")
        #expect(
            WindowsCompatibilityPack.installFailure(GuestCommandResult(exitCode: nil))
                == "\(command) exited with nothing")
    }
}
