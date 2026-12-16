import Foundation

// View > Always Show Toolbar in Full Screen, in the worker's defaults: off by default in the fork for pure edge-to-edge
// full screen without persistent chrome; the person can turn it back on from View (ADR-0048).
public struct FullScreenToolbarPreference: Sendable {
    public static let key = "AlwaysShowsToolbarInFullScreen"

    // nil is the process's own defaults, as `UserDefaults.standard`.
    private let suite: String?

    public init(suite: String? = nil) {
        self.suite = suite
    }

    public var isOn: Bool {
        get { UserDefaults(suiteName: suite)?.object(forKey: Self.key) as? Bool ?? false }
        nonmutating set { UserDefaults(suiteName: suite)?.set(newValue, forKey: Self.key) }
    }
}

// Whether the agent control banner stays pinned in full screen; defaults to false for pure full screen.
public struct FullScreenBannerPreference: Sendable {
    public static let key = "ShowsAgentBannerInFullScreen"

    private let suite: String?

    public init(suite: String? = nil) {
        self.suite = suite
    }

    public var isOn: Bool {
        get { UserDefaults(suiteName: suite)?.object(forKey: Self.key) as? Bool ?? false }
        nonmutating set { UserDefaults(suiteName: suite)?.set(newValue, forKey: Self.key) }
    }
}
