import Foundation

// Recent input defers the handoff and names the app in front; an idle Mac does not.
let recent = ActiveUser.deferral(frontmost: "com.microsoft.VSCode", ownAppFrontmost: false, secondsSinceInput: 4.6)
assert(recent?.contains("used 4 seconds ago with com.microsoft.VSCode in front") == true, "\(recent ?? "nil")")
assert(recent?.contains("No picker control was pressed") == true)
assert(ActiveUser.deferral(frontmost: "x", ownAppFrontmost: false, secondsSinceInput: 29.9) != nil, "Just under the limit still defers")
assert(ActiveUser.deferral(frontmost: "x", ownAppFrontmost: false, secondsSinceInput: ActiveUser.recentInputSeconds) == nil, "The limit itself is idle")
assert(ActiveUser.deferral(frontmost: "x", ownAppFrontmost: false, secondsSinceInput: 600) == nil)
// This process's own window never defers, even right after a click in it. Another build
// shares the bundle identifier but is another process, so it still counts as another app.
let own = "com.nohandsstack.skybox.audio-probe"
assert(ActiveUser.deferral(frontmost: own, ownAppFrontmost: true, secondsSinceInput: 0) == nil)
assert(ActiveUser.deferral(frontmost: own, ownAppFrontmost: false, secondsSinceInput: 0) != nil)
// The live reading is a nonnegative number of seconds.
assert(ActiveUser.secondsSinceInput() >= 0)
print("Active-user deferral passed")
