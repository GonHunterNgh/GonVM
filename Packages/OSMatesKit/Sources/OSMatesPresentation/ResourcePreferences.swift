import Foundation

// Shared UserDefaults domain so the main app, worker, hypervisor, and daemon observe the same user toggles.
public enum SharedAppDefaults {
    public static let suiteName = "com.osmates.OSMates"

    public static var store: UserDefaults {
        if Bundle.main.bundleIdentifier == suiteName {
            return .standard
        }
        return UserDefaults(suiteName: suiteName) ?? .standard
    }
}

// Opt-in background disk compaction after clean machine shut down (default off).
public struct AutoCompactPreference: Sendable {
    public static let defaultSuite = SharedAppDefaults.suiteName
    public static let key = "AutoCompactOnStop"

    private let suite: String?

    public init(suite: String? = defaultSuite) {
        self.suite = suite
    }

    private var defaults: UserDefaults? {
        guard let suite, suite != Bundle.main.bundleIdentifier else { return .standard }
        return UserDefaults(suiteName: suite)
    }

    public var isOn: Bool {
        get { defaults?.bool(forKey: Self.key) ?? false }
        nonmutating set { defaults?.set(newValue, forKey: Self.key) }
    }
}

// Shared memory reclamation preferences read by HypervisorMachine and HostMemoryReclaimer.
public struct MemoryReclaimPreference: Sendable {
    public static let defaultSuite = SharedAppDefaults.suiteName
    public static let windowsBalloonKey = "EnableWindowsMemoryBalloon"
    public static let aggressiveIdleReclaimKey = "AggressiveIdleMemoryReclaim"

    private let suite: String?

    public init(suite: String? = defaultSuite) {
        self.suite = suite
    }

    private var defaults: UserDefaults? {
        guard let suite, suite != Bundle.main.bundleIdentifier else { return .standard }
        return UserDefaults(suiteName: suite)
    }

    public var windowsBalloonEnabled: Bool {
        get { defaults?.bool(forKey: Self.windowsBalloonKey) ?? false }
        nonmutating set { defaults?.set(newValue, forKey: Self.windowsBalloonKey) }
    }

    public var aggressiveIdleReclaimEnabled: Bool {
        get {
            guard let defaults, defaults.object(forKey: Self.aggressiveIdleReclaimKey) != nil else {
                return true
            }
            return defaults.bool(forKey: Self.aggressiveIdleReclaimKey)
        }
        nonmutating set { defaults?.set(newValue, forKey: Self.aggressiveIdleReclaimKey) }
    }
}
