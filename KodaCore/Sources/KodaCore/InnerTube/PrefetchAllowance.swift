import Foundation

/// How much may be fetched before anyone has asked for it, on the connection and battery there are
/// now. What is on screen is always fetched; this is only for what might be next.
public struct PrefetchAllowance: Equatable, Sendable {
    /// Covers of one page, beyond those already showing.
    public var covers: Int
    /// Whether pages nobody has opened yet (the first categories) may be fetched.
    public var pages: Bool

    /// Low Data Mode asks apps to fetch nothing ahead. Mobile data and Low Power Mode leave room
    /// for about a screenful, so scrolling still finds covers there.
    public init(isConstrained: Bool, isExpensive: Bool, isLowPower: Bool) {
        if isConstrained {
            (covers, pages) = (0, false)
        } else if isExpensive || isLowPower {
            (covers, pages) = (12, false)
        } else {
            (covers, pages) = (60, true)
        }
    }

    public static var current: PrefetchAllowance {
        let path = NetworkPath.shared
        // At launch the connection isn't known yet, and could be mobile data.
        return PrefetchAllowance(isConstrained: path.isConstrained, isExpensive: path.isExpensive || !path.isKnown,
                                 isLowPower: ProcessInfo.processInfo.isLowPowerModeEnabled)
    }
}
