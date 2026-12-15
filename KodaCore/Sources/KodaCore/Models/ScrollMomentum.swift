import Foundation

/// Frame-rate-independent scrolling with UIKit's per-millisecond deceleration rate.
public struct ScrollMomentum {
    public private(set) var position: Double
    public private(set) var velocity: Double
    private let decay: Double

    public init(position: Double, velocity: Double, decelerationRate: Double = 0.998) {
        self.position = position.isFinite ? position : 0
        self.velocity = velocity.isFinite ? velocity : 0
        let rate = decelerationRate.isFinite && decelerationRate > 0 && decelerationRate < 1 ? decelerationRate : 0.998
        decay = 1000 * log(rate)
    }

    /// Stops at either content boundary, or once the remaining movement is imperceptible.
    @discardableResult
    public mutating func advance(by seconds: Double, within bounds: ClosedRange<Double>) -> Bool {
        guard seconds.isFinite, seconds > 0 else { return abs(velocity) >= 10 }
        let factor = exp(decay * seconds)
        let next = position + velocity * (factor - 1) / decay
        position = min(bounds.upperBound, max(bounds.lowerBound, next))
        velocity *= factor
        if next <= bounds.lowerBound || next >= bounds.upperBound || abs(velocity) < 10 { velocity = 0 }
        return velocity != 0
    }
}
