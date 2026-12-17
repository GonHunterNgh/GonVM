import Foundation

public enum PerformanceProfile: String, Codable, Hashable, Sendable, CaseIterable {
    case standard
    case debugLight

    public var maxFrameRate: Int {
        switch self {
        case .standard: 120
        case .debugLight: 30
        }
    }

    public var preferredFrameRate: Int {
        switch self {
        case .standard: 60
        case .debugLight: 30
        }
    }
}

// App-wide performance profile stored in the app's own defaults so workers and hypervisor components read the same choice.
public struct PerformanceProfilePreference: Sendable {
    public static let defaultSuite = "com.osmates.OSMates"
    public static let key = "PerformanceProfile"

    private let suite: String?

    public init(suite: String? = defaultSuite) {
        self.suite = suite
    }

    private var defaults: UserDefaults? {
        guard let suite, suite != Bundle.main.bundleIdentifier else { return .standard }
        return UserDefaults(suiteName: suite)
    }

    public var profile: PerformanceProfile {
        get {
            defaults?.string(forKey: Self.key).flatMap(PerformanceProfile.init(rawValue:)) ?? .standard
        }
        nonmutating set {
            defaults?.set(newValue.rawValue, forKey: Self.key)
        }
    }
}
