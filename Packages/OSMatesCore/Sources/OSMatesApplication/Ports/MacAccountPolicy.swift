import OSMatesDomain

// What this Mac's Virtualization says of the account a macOS guest is to make, asked before any download: the Mac's
// password policy decides, and an administrator or a configuration profile can raise it past macOS's own minimum
// (ADR-0080).
public protocol MacAccountPolicy: Sendable {
    // nil when Virtualization takes the account, or when this Mac has no guest provisioning.
    func refusal(user: String, password: String) -> MacAccountRefusal?
}
