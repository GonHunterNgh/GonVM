import Foundation

// Microsoft's OpenCL, OpenGL, and Vulkan Compatibility Pack, OpenGL and OpenCL on Direct3D 12, which a Windows machine
// whose GPU offers Direct3D 12 gets from the Microsoft Store as the account signed in at the screen. The Store's
// packages register for one account, and winget installs them only outside LocalSystem (ADR-0251).
public enum WindowsCompatibilityPack {
    public static let storeID = "9NQPSL29BFFF"
    public static let packageName = "Microsoft.D3DMappingLayers"
    public static let checkTimeout = Duration.seconds(60)
    public static let installTimeout = Duration.seconds(15 * 60)

    // winget's codes for a package it found installed already, as an install that upgrades nothing ends.
    static let alreadyInstalled = Int32(bitPattern: 0x8A15_0061)
    static let noApplicableUpgrade = Int32(bitPattern: 0x8A15_002B)

    static let checkScript =
        "$ErrorActionPreference = 'Stop'; "
        + "$p = @(Get-AppxPackage -Name '\(packageName)' | Sort-Object { [version]$_.Version } -Descending); "
        + "if ($p.Count -gt 0) { [Console]::Out.Write([string]$p[0].Version) }"

    static let installArguments = [
        "winget", "install", "--id", storeID, "--source", "msstore", "--exact", "--silent",
        "--accept-package-agreements", "--accept-source-agreements", "--disable-interactivity",
    ]

    // The package's version for `user`, as Get-AppxPackage lists it on the user's desktop; nothing when it has none.
    public static func check(for user: String) -> GuestProcessRequest {
        GuestProcessRequest(
            GuestCommand.powerShell(checkScript, program: WindowsGuestTool.powerShell.path), user: user,
            timeout: checkTimeout, runsOnDesktop: true)
    }

    // winget through cmd.exe, which finds it as the user's PATH does: it is an app execution alias in the user's
    // profile.
    public static func install(for user: String) -> GuestProcessRequest {
        GuestProcessRequest(
            [WindowsGuestTool.cmd.path, "/c"] + installArguments, user: user, timeout: installTimeout,
            runsOnDesktop: true)
    }

    public enum Check: Equatable, Sendable {
        case installed(version: String)
        case missing
        case failed(String)
    }

    public static func judgeCheck(_ result: GuestCommandResult) -> Check {
        if result.timedOut { return .failed("Get-AppxPackage ran past \(checkTimeout.spoken)") }
        guard result.exitCode == 0 else {
            return .failed(
                "Get-AppxPackage exited with \(exit(of: result))\(words(of: result).map { ": \($0)" } ?? "")")
        }
        let version = String(decoding: result.standardOutput, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if version.isEmpty { return .missing }
        guard isVersion(version) else { return .failed("Get-AppxPackage answered with no version") }
        return .installed(version: version)
    }

    // Nil once winget installed the package or found it installed, else why not with winget's own words.
    public static func installFailure(_ result: GuestCommandResult) -> String? {
        let command = "winget install --id \(storeID) --source msstore"
        if result.timedOut { return "\(command) ran past \(installTimeout.spoken)" }
        if let code = result.exitCode, [0, alreadyInstalled, noApplicableUpgrade].contains(code) { return nil }
        return "\(command) exited with \(exit(of: result))\(words(of: result).map { ": \($0)" } ?? "")"
    }

    // winget's codes are HRESULTs.
    static func exit(of result: GuestCommandResult) -> String {
        guard let code = result.exitCode else { return "nothing" }
        return code < 0 ? String(format: "0x%08X", UInt32(bitPattern: code)) : String(code)
    }

    // The last line with a letter in it, of standard error or else standard output: winget draws its progress on one
    // line with carriage returns and ends with what went wrong.
    static func words(of result: GuestCommandResult) -> String? {
        for text in [
            PowerShellStandardError.text(of: result.standardError),
            String(decoding: result.standardOutput, as: UTF8.self),
        ] {
            let line = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
                .last { $0.contains(where: \.isLetter) }
            if let line { return GuestText.printable(line) }
        }
        return nil
    }

    // An MSIX version: four numbers of 16 bits at most.
    static func isVersion(_ text: String) -> Bool {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        return (1...4).contains(parts.count)
            && parts.allSatisfy { part in
                (1...5).contains(part.utf8.count) && part.utf8.allSatisfy { (0x30...0x39).contains($0) }
                    && UInt16(part) != nil
            }
    }
}
