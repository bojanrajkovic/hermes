#if DEBUG
extension Relays {
    /// Sets the state of each tenant's connection, by the tenant's ID, without connecting. A debug
    /// build of the iOS app calls this in demo mode, with invented tenants.
    public func fill(states: [String: RelayState]) { self.states = states }
}
#endif
