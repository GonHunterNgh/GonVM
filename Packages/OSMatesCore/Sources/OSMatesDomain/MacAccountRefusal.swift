// Virtualization's refusal of the account a macOS guest makes on its first boot: the part it refused and its rule, in
// this Mac's words (ADR-0080).
public struct MacAccountRefusal: Hashable, Sendable {
    public enum Part: Hashable, Sendable {
        case user, password
    }

    public var part: Part
    public var rule: String

    public init(_ part: Part, rule: String) {
        self.part = part
        self.rule = rule
    }
}
