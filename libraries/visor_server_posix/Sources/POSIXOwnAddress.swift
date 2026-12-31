import CVisorPOSIX
import Foundation

/// Whether an IPv4 address is this computer's own, its bridges to its
/// containers and VMs among them.
public enum POSIXOwnAddress {
    public static func isOwn(_ address: String) -> Bool { visor_is_own_address(address) != 0 }
}
