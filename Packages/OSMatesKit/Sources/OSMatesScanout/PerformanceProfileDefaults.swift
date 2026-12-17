import Foundation
import OSMatesDomain

// Reads the user's shared PerformanceProfile preference across the main app and worker processes.
public enum PerformanceProfileDefaults {
    public static let key = "PerformanceProfile"
    public static let suiteName = "com.osmates.OSMates"

    public static func current(
        suiteName: String = Self.suiteName, fallback: UserDefaults = .standard
    ) -> PerformanceProfile {
        if Bundle.main.bundleIdentifier != suiteName,
            let raw = UserDefaults(suiteName: suiteName)?.string(forKey: key),
            let profile = PerformanceProfile(rawValue: raw)
        {
            return profile
        }
        return current(in: fallback)
    }

    public static func current(in defaults: UserDefaults) -> PerformanceProfile {
        guard let raw = defaults.string(forKey: key),
            let profile = PerformanceProfile(rawValue: raw)
        else { return .standard }
        return profile
    }
}
