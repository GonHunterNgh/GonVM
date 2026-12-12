import Foundation
import OSMatesApplication
import OSMatesDomain
import Virtualization

public struct SystemMacAccountPolicy: MacAccountPolicy {
    public init() {}

    // The set-up boot makes the account with the user as its full name too (ADR-0080).
    public func refusal(user: String, password: String) -> MacAccountRefusal? {
        #if arch(arm64)
            guard #available(macOS 27.0, *) else { return nil }
            let account = VZMacGuestProvisioningOptions()
            account.fullName = user
            account.username = user
            account.password = password
            do {
                try account.validate()
                return nil
            } catch let error as VZError {
                let rule = (error as NSError).localizedFailureReason ?? error.localizedDescription
                switch error.code {
                case .guestProvisioningInvalidPassword: return MacAccountRefusal(.password, rule: rule)
                case .guestProvisioningInvalidUsername, .guestProvisioningInvalidFullName:
                    return MacAccountRefusal(.user, rule: rule)
                default: return nil
                }
            } catch {
                return nil
            }
        #else
            return nil
        #endif
    }
}
