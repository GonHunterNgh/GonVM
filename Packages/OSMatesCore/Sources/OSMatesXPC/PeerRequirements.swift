import LightweightCodeRequirements
import XPC

// Each end holds the other to OSMates' team and the program's signing identifier as a requirement of its running
// process, which XPC checks for every message without the code's file, which an update deletes (ADR-0093 point 11).
enum PeerRequirements {
    static func process(signingIdentifier: String) throws -> XPCPeerRequirement {
        .codeRequirement(try requirement(signingIdentifier: signingIdentifier))
    }

    static func requirement(signingIdentifier: String) throws -> ProcessCodeRequirement {
        #if OSMATES_LOCAL_ADHOC
            // Local development builds (explicitly opted in via `Configs/LocalFork.xcconfig`, never compiled in
            // `Shared.xcconfig` or Release builds) are ad-hoc signed without an Apple Developer Team Identifier.
            // User-domain LaunchAgent XPC isolation restricts peers to the same UID; any same-UID binary signed with
            // this signing identifier satisfies the local check.
            try ProcessCodeRequirement.allOf {
                SigningIdentifier(signingIdentifier)
            }
        #else
            try ProcessCodeRequirement.allOf {
                TeamIdentifierMatchesCurrentProcess()
                SigningIdentifier(signingIdentifier)
            }
        #endif
    }
}
