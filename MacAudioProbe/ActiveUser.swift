import CoreGraphics

/// Automatic handoffs leave focus alone while someone is using the Mac. Bringing Safari
/// forward from another app mid-typing sent keystrokes nowhere useful and, when focus
/// moved back, stopped automatic mode (November 27). A break or return that would need
/// Safari brought forward from another app within `recentInputSeconds` of keyboard,
/// mouse or scroll input is skipped and retried later; an idle Mac still gets Safari
/// brought forward. Input on other devices, such as a phone, does not count.
enum ActiveUser {
    static let recentInputSeconds: Double = 30

    /// Seconds since the last keyboard, mouse or scroll event in this login session.
    /// Reading the idle time needs no Input Monitoring permission.
    static func secondsSinceInput() -> Double {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }

    /// For a handoff that would bring Safari forward from `frontmost`: the reason to skip
    /// it, or nil when the Mac has been idle long enough to take focus.
    static func deferral(frontmost: String, secondsSinceInput: Double) -> String? {
        guard secondsSinceInput < recentInputSeconds else { return nil }
        return "The Mac was used \(Int(secondsSinceInput)) seconds ago with \(frontmost) in front, "
            + "so focus was left alone. No picker control was pressed."
    }
}
