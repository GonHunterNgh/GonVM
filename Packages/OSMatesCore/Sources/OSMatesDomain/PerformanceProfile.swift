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
