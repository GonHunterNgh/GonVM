import Foundation

// Activity tier for a running machine worker: hold `.latencyCritical` while a window is visible and unoccluded, an
// agent is actively driving, or the guest is booting or stopping, and drop `.latencyCritical` once booted when
// hidden/occluded and idle so macOS can coalesce timers and demote background guest wakes to E-cores.
public enum WorkerActivityTier: Hashable, Sendable {
    public static let activityTierDidChangeNotification = Notification.Name("com.osmates.worker.activityTierDidChange")
    // Fallback cap for guests without a guest agent (e.g. FreeBSD or early OS install) so stealth boot never stays
    // permanently interactive if hidden and idle.
    public static let bootGraceDuration: Duration = .seconds(60)

    case interactive
    case backgroundIdle

    public static func tier(
        hasVisibleWindow: Bool, agentIsDriving: Bool, isBooting: Bool = false, isStopping: Bool = false
    ) -> Self {
        (hasVisibleWindow || agentIsDriving || isBooting || isStopping) ? .interactive : .backgroundIdle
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
