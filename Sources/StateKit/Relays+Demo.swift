#if DEBUG
extension Relays {
    /// Sets the state of each tenant's connection, by the tenant's ID, without connecting. A debug
    /// build of the iOS app calls this in demo mode, with invented tenants.
    ///
    /// - Parameter sendsNotifications: The tenants whose relay sends notifications, by ID.
    public func fill(states: [String: RelayState], sendsNotifications: Set<String> = []) {
        self.states = states
        self.sendsNotifications = sendsNotifications
    }
}
#endif
