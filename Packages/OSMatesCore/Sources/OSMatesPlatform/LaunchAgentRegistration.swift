import Foundation
import OSMatesApplication
import ServiceManagement

#if OSMATES_LOCAL_ADHOC
    import Darwin
    import OSMatesProcess
#endif

// One of the app's LaunchAgents: osmatesd's or the login job's. Only the app uses it: SMAppService looks the property
// list up in the caller's bundle. For osmatesd's the app records the build that registered it, which an update
// registers again (ADR-0093 point 9); the login job's records none (ADR-0123 point 7).
public struct LaunchAgentRegistration: LaunchAgentControl {
    public static let daemonBuildKey = "RegisteredDaemonBuild"
    // Where SMAppService.agent(plistName:) looks for the property list in the app's bundle.
    static let agentsFolder = "Contents/Library/LaunchAgents"

    private let plistName: String
    private let bundleURL: URL
    private let buildKey: String?
    // Nil is the app's standard defaults.
    private let defaultsSuite: String?

    public init(plistName: String, buildKey: String?) {
        self.init(plistName: plistName, bundleURL: Bundle.main.bundleURL, buildKey: buildKey)
    }

    init(plistName: String, bundleURL: URL, buildKey: String? = nil, defaultsSuite: String? = nil) {
        self.plistName = plistName
        self.bundleURL = bundleURL
        self.buildKey = buildKey
        self.defaultsSuite = defaultsSuite
    }

    private var defaults: UserDefaults {
        defaultsSuite.flatMap(UserDefaults.init(suiteName:)) ?? .standard
    }

    private var service: SMAppService {
        SMAppService.agent(plistName: plistName)
    }

    #if OSMATES_LOCAL_ADHOC
        private var userAgentsDirectory: URL {
            FileManager.default.homeDirectoryForCurrentUser.appending(
                path: "Library/LaunchAgents", directoryHint: .isDirectory)
        }

        private var userAgentURL: URL {
            userAgentsDirectory.appending(path: plistName)
        }

        private var jobLabel: String {
            (plistName as NSString).deletingPathExtension
        }

        private static func runLaunchctl(_ arguments: [String]) -> (status: Int32, stderr: String) {
            let process = Process()
            process.executableURL = URL(filePath: "/bin/launchctl")
            process.arguments = arguments
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            let errorPipe = Pipe()
            process.standardError = errorPipe
            do {
                try process.run()
            } catch {
                return (-1, error.localizedDescription)
            }
            let errorData = errorPipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let message = String(decoding: errorData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return (process.terminationStatus, message)
        }
    #endif

    public var status: LaunchAgentStatus {
        #if OSMATES_LOCAL_ADHOC
            guard let data = try? Data(contentsOf: userAgentURL),
                let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
            else {
                return .notRegistered
            }
            let program = (plist["Program"] as? String) ?? (plist["ProgramArguments"] as? [String])?.first ?? ""
            let bundlePrefix = bundleURL.resolvingSymlinksInPath().path(percentEncoded: false)
            let normalizedPrefix = bundlePrefix.hasSuffix("/") ? bundlePrefix : bundlePrefix + "/"
            guard program.hasPrefix(normalizedPrefix) else {
                return .notRegistered
            }
            return Self.runLaunchctl(["print", "gui/\(getuid())/\(jobLabel)"]).status == 0 ? .enabled : .notRegistered
        #else
            Self.status(of: service.status)
        #endif
    }

    // notFound is both an agent never registered, as on a clean account, and a property list the bundle lacks, which
    // `register()` tells apart (ADR-0106).
    static func status(of status: SMAppService.Status) -> LaunchAgentStatus {
        switch status {
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        default: .notRegistered
        }
    }

    // A mounted disk image or a translocated app: osmatesd would run from a place that goes away (ADR-0083).
    public var isOnReadOnlyVolume: Bool {
        Self.isOnReadOnlyVolume(bundleURL)
    }

    static func isOnReadOnlyVolume(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly) ?? false
    }

    static func hasPropertyList(_ name: String, in bundle: URL) -> Bool {
        FileManager.default.fileExists(
            atPath: bundle.appending(path: "\(agentsFolder)/\(name)").path(percentEncoded: false))
    }

    // launchd may still remove the job an unregister ended, which the caller retries (ADR-0093 point 9).
    public func register() throws {
        if isOnReadOnlyVolume {
            throw LaunchAgentError.readOnlyVolume
        }
        // SMAppService fails a missing property list in its own error domain, not with kSMErrorJobPlistNotFound.
        guard Self.hasPropertyList(plistName, in: bundleURL) else {
            throw LaunchAgentError.missingFromApp
        }
        #if OSMATES_LOCAL_ADHOC
            // Clear any conflicting SMAppService BTM entry so launchd does not enforce an upstream Team ID LWCR.
            let smStatus = service.status
            if smStatus == .enabled || smStatus == .requiresApproval {
                final class SemaphoreBox: @unchecked Sendable {
                    let semaphore = DispatchSemaphore(value: 0)
                }
                let box = SemaphoreBox()
                service.unregister { _ in box.semaphore.signal() }
                _ = box.semaphore.wait(timeout: .now() + 3)
            }

            let sourceURL = bundleURL.appending(path: "\(Self.agentsFolder)/\(plistName)")
            let data: Data
            do {
                data = try Data(contentsOf: sourceURL)
            } catch {
                throw LaunchAgentError.failed(error.localizedDescription)
            }
            guard
                var plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                let bundleProgram = plist["BundleProgram"] as? String, !bundleProgram.isEmpty
            else {
                throw LaunchAgentError.missingFromApp
            }

            let program = bundleURL.appending(path: bundleProgram).resolvingSymlinksInPath().path(percentEncoded: false)
            plist.removeValue(forKey: "BundleProgram")
            plist.removeValue(forKey: "AssociatedBundleIdentifiers")
            if var arguments = plist["ProgramArguments"] as? [String], !arguments.isEmpty {
                arguments[0] = program
                plist["ProgramArguments"] = arguments
            } else {
                plist["Program"] = program
            }

            do {
                try FileManager.default.createDirectory(at: userAgentsDirectory, withIntermediateDirectories: true)
                let serialized = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
                try serialized.write(to: userAgentURL, options: .atomic)
            } catch {
                throw LaunchAgentError.failed(error.localizedDescription)
            }

            let domain = "gui/\(getuid())"
            let target = "\(domain)/\(jobLabel)"
            _ = Self.runLaunchctl(["bootout", target])

            var lastError = ""
            var bootstrapped = false
            for attempt in 1...5 {
                let result = Self.runLaunchctl(["bootstrap", domain, userAgentURL.path(percentEncoded: false)])
                if result.status == 0 {
                    bootstrapped = true
                    break
                }
                lastError = result.stderr
                if attempt < 5 {
                    usleep(200_000)
                    _ = Self.runLaunchctl(["bootout", target])
                }
            }
            if !bootstrapped {
                throw LaunchAgentError.failed(lastError.isEmpty ? "launchctl bootstrap failed" : lastError)
            }
        #else
            var failure: NSError?
            do {
                try service.register()
            } catch {
                failure = error as NSError
            }
            if let error = Self.error(registering: failure, then: status) {
                throw error
            }
        #endif
    }

    // A registration macOS made can still wait for the person, as one they turned off in Login Items does.
    static func error(registering failure: NSError?, then status: LaunchAgentStatus) -> LaunchAgentError? {
        if let failure, failure.domain == SMAppServiceErrorDomain, failure.code == kSMErrorAlreadyRegistered {
            return .alreadyRegistered
        }
        if status == .requiresApproval {
            return .requiresApproval
        }
        guard let failure else { return nil }
        if failure.domain == SMAppServiceErrorDomain, failure.code == kSMErrorLaunchDeniedByUser {
            return .requiresApproval
        }
        if failure.domain == SMAppServiceErrorDomain, failure.code == kSMErrorJobPlistNotFound {
            return .missingFromApp
        }
        return .failed(failure.localizedDescription)
    }

    public var registeredBuild: String? {
        buildKey.flatMap(defaults.string(forKey:))
    }

    public func recordRegistration(by build: String) {
        if let buildKey {
            defaults.set(build, forKey: buildKey)
        }
    }

    public func unregister() async throws {
        #if OSMATES_LOCAL_ADHOC
            try? await service.unregister()
            _ = try? await ChildProcess.run(
                URL(filePath: "/bin/launchctl"), ["bootout", "gui/\(getuid())/\(jobLabel)"], within: .seconds(5))
            try? FileManager.default.removeItem(at: userAgentURL)
        #else
            try await service.unregister()
        #endif
    }

    public func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
