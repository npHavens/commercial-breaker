import CoreGraphics

/// Automatic routes leave focus alone while someone is using the Mac. Bringing Safari
/// forward from another app mid-typing sent keystrokes nowhere useful and, when focus
/// moved back, stopped automatic mode (November 27). A route that would need Safari
/// brought forward from another app within `recentInputSeconds` of keyboard, mouse or
/// scroll input is not attempted: a break or return is skipped and retried later, and TV
/// recovery after a failure reports it instead. An idle Mac still gets Safari brought
/// forward. Commercial Breaker's own window never defers: Safari activation from it is
/// cooperative and is the path that works, and Start and Stop are clicks in it (November
/// 29: a break 14 seconds after Start was skipped for it). Input on other devices, such as
/// a phone, does not count.
enum ActiveUser {
    static let recentInputSeconds: Double = 30

    /// Seconds since the last keyboard, mouse or scroll event in this login session.
    /// Reading the idle time needs no Input Monitoring permission.
    static func secondsSinceInput() -> Double {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }

    /// For a route that would bring Safari forward from the app in front, named by its
    /// bundle identifier `frontmost`: the reason to leave focus alone, or nil when that app
    /// is this Commercial Breaker process or the Mac has been idle long enough.
    static func deferral(frontmost: String, ownAppFrontmost: Bool, secondsSinceInput: Double) -> String? {
        guard !ownAppFrontmost, secondsSinceInput < recentInputSeconds else { return nil }
        return "The Mac was used \(Int(secondsSinceInput)) seconds ago with \(frontmost) in front, "
            + "so focus was left alone. No picker control was pressed."
    }
}
