import Foundation

// Whether pointer clicks, scrolls, gestures and keys on a machine's window pause an agent that drives it.
public enum TakeoverPolicy: String, Codable, Hashable, Sendable, CaseIterable {
    case explicit
    case instant
}

// I/O > Explicit Take Control, in the app's shared defaults: on until the person turns it off, so clicking or scrolling
// a window to look at it never pauses a driving agent by accident.
public struct TakeoverPreference: Sendable {
    public static let defaultSuite = "com.osmates.OSMates"
    public static let key = "AgentTakeoverPolicy"

    // nil or the process's own bundle identifier uses `UserDefaults.standard`.
    private let suite: String?

    public init(suite: String? = defaultSuite) {
        self.suite = suite
    }

    private var defaults: UserDefaults? {
        guard let suite, suite != Bundle.main.bundleIdentifier else { return .standard }
        return UserDefaults(suiteName: suite)
    }

    public var policy: TakeoverPolicy {
        get {
            (defaults?.string(forKey: Self.key)).flatMap(TakeoverPolicy.init(rawValue:))
                ?? .explicit
        }
        nonmutating set { defaults?.set(newValue.rawValue, forKey: Self.key) }
    }
}
