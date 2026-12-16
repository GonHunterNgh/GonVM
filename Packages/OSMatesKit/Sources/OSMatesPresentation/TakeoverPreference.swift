import Foundation

// Whether pointer clicks, scrolls, gestures and keys on a machine's window pause an agent that drives it.
public enum TakeoverPolicy: String, Codable, Hashable, Sendable, CaseIterable {
    case explicit
    case instant
}

// I/O > Explicit Take Control, in the worker's defaults: on until the person turns it off, so clicking or scrolling a
// window to look at it never pauses a driving agent by accident.
public struct TakeoverPreference: Sendable {
    public static let key = "AgentTakeoverPolicy"

    // nil is the process's own defaults, as `UserDefaults.standard`.
    private let suite: String?

    public init(suite: String? = nil) {
        self.suite = suite
    }

    public var policy: TakeoverPolicy {
        get {
            (UserDefaults(suiteName: suite)?.string(forKey: Self.key)).flatMap(TakeoverPolicy.init(rawValue:))
                ?? .explicit
        }
        nonmutating set { UserDefaults(suiteName: suite)?.set(newValue.rawValue, forKey: Self.key) }
    }
}
