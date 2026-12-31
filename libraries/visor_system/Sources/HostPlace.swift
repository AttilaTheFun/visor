/// Where a host's name leads, as this computer resolves it.
public enum HostPlace: Equatable, Sendable {
    /// It can't be resolved.
    case unknown
    /// To this computer itself, by any one of its addresses.
    case here
    /// Elsewhere: its addresses, IPv4 and IPv6.
    case elsewhere([String])
}
