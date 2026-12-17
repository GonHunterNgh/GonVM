import Foundation

// Activity tier for a running machine worker: hold `.latencyCritical` while a window is visible and unoccluded or an
// agent is actively driving, and drop `.latencyCritical` when hidden/occluded and idle so macOS can coalesce timers
// and demote background guest wakes to E-cores.
public enum WorkerActivityTier: Hashable, Sendable {
    public static let activityTierDidChangeNotification = Notification.Name("com.osmates.worker.activityTierDidChange")

    case interactive
    case backgroundIdle

    public static func tier(hasVisibleWindow: Bool, agentIsDriving: Bool) -> Self {
        (hasVisibleWindow || agentIsDriving) ? .interactive : .backgroundIdle
    }

    public var isBackgroundIdle: Bool {
        self == .backgroundIdle
    }

    public var options: ProcessInfo.ActivityOptions {
        switch self {
        case .interactive:
            [.userInitiatedAllowingIdleSystemSleep, .latencyCritical]
        case .backgroundIdle:
            [.userInitiatedAllowingIdleSystemSleep]
        }
    }
}
