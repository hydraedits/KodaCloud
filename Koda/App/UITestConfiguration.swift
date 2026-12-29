import Foundation

/// Opt-in only in Debug simulators; UI regression tests run in their own simulator with guest data.
enum UITestConfiguration {
    static var pausedPlayer: Bool {
        enabled && ProcessInfo.processInfo.environment["KODA_UI_PLAYER"] == "1"
    }

    /// Twenty more songs after the paused one, and twelve played before it.
    static var queue: Bool {
        pausedPlayer && ProcessInfo.processInfo.environment["KODA_UI_QUEUE"] == "1"
    }

    /// How many of those twelve the queue's History still has. All of them if not said.
    static var played: Int? {
        queue ? ProcessInfo.processInfo.environment["KODA_UI_PLAYED"].flatMap(Int.init) : nil
    }

    static var enabled: Bool {
        #if DEBUG && targetEnvironment(simulator)
        ProcessInfo.processInfo.environment["KODA_UI_SMOKE"] == "1"
        #else
        false
        #endif
    }
}
