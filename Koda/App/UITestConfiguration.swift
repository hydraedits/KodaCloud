import Foundation

/// Opt-in only in Debug simulators; UI regression tests run in their own simulator with guest data.
enum UITestConfiguration {
    static var enabled: Bool {
        #if DEBUG && targetEnvironment(simulator)
        ProcessInfo.processInfo.environment["KODA_UI_SMOKE"] == "1"
        #else
        false
        #endif
    }
}
