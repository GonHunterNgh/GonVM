import Foundation

// Optional auto-resume delay (in seconds) after the person stops interacting with a paused machine window.
// 0 disables auto-resume (default under explicit takeover).
public struct AutoResumePreference: Sendable {
    public static let defaultSuite = "com.osmates.OSMates"
    public static let key = "AgentAutoResumeSeconds"
    public static let choices = [0, 30, 60, 120]

    private let suite: String?

    public init(suite: String? = defaultSuite) {
        self.suite = suite
    }

    private var defaults: UserDefaults? {
        guard let suite, suite != Bundle.main.bundleIdentifier else { return .standard }
        return UserDefaults(suiteName: suite)
    }

    public var seconds: Int {
        get {
            guard let raw = defaults?.object(forKey: Self.key) as? Int, raw > 0 else {
                return 0
            }
            return raw
        }
        nonmutating set {
            defaults?.set(max(0, newValue), forKey: Self.key)
        }
    }
}

// Pure clock-injected scheduler that tracks idle time since the person's last input and signals when to auto-resume.
public struct AutoResumeTimer: Hashable, Sendable {
    public var delaySeconds: Int
    public private(set) var isPinnedForPerson = false
    private var lastActivity: TimeInterval?

    public init(delaySeconds: Int) {
        self.delaySeconds = max(0, delaySeconds)
    }

    public var isEnabled: Bool { delaySeconds > 0 }

    public mutating func paused(at now: TimeInterval) {
        isPinnedForPerson = false
        lastActivity = now
    }

    public mutating func activity(at now: TimeInterval) {
        guard lastActivity != nil, !isPinnedForPerson else { return }
        lastActivity = now
    }

    public mutating func pinForPerson() {
        isPinnedForPerson = true
    }

    public mutating func reset() {
        isPinnedForPerson = false
        lastActivity = nil
    }

    public func remainingSeconds(at now: TimeInterval) -> Int? {
        guard isEnabled, !isPinnedForPerson, let lastActivity else { return nil }
        let elapsed = max(0, now - lastActivity)
        let remaining = Double(delaySeconds) - elapsed
        return max(0, Int(remaining.rounded(.up)))
    }

    public func shouldResume(at now: TimeInterval) -> Bool {
        guard isEnabled, !isPinnedForPerson, let lastActivity else { return false }
        return now - lastActivity >= Double(delaySeconds)
    }
}
