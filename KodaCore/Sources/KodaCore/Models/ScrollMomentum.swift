import Foundation

/// Frame-rate-independent scrolling with UIKit's per-millisecond deceleration rate. With an
/// overshoot allowance it also bounces at the ends as UIScrollView does: the glide carries
/// past the edge, then a critically damped spring brings it back.
public struct ScrollMomentum {
    public private(set) var position: Double
    public private(set) var velocity: Double
    private let decay: Double
    private let maxOvershoot: Double

    /// The edge spring's natural frequency (per second), close to UIScrollView's bounce: a hard
    /// flick peaks about a tenth of a second after hitting the end and settles within half a second.
    public static let bounceFrequency = 10.0

    public init(position: Double, velocity: Double, decelerationRate: Double = 0.998, maxOvershoot: Double = 0) {
        self.position = position.isFinite ? position : 0
        self.velocity = velocity.isFinite ? velocity : 0
        let rate = decelerationRate.isFinite && decelerationRate > 0 && decelerationRate < 1 ? decelerationRate : 0.998
        decay = 1000 * log(rate)
        self.maxOvershoot = maxOvershoot.isFinite ? max(0, maxOvershoot) : 0
    }

    /// Moves on by `seconds`. Without an overshoot allowance it stops dead at either boundary;
    /// with one it bounces there. A position that starts outside the bounds (a released rubber
    /// band) springs back in. Returns false once at rest.
    @discardableResult
    public mutating func advance(by seconds: Double, within bounds: ClosedRange<Double>) -> Bool {
        if position < bounds.lowerBound || position > bounds.upperBound {
            guard seconds.isFinite, seconds > 0 else { return true }
            return spring(by: seconds, toward: position < bounds.lowerBound ? bounds.lowerBound : bounds.upperBound)
        }
        guard seconds.isFinite, seconds > 0 else { return abs(velocity) >= 10 }
        let factor = exp(decay * seconds)
        let next = position + velocity * (factor - 1) / decay
        if next > bounds.lowerBound, next < bounds.upperBound {
            position = next
            velocity *= factor
            if abs(velocity) < 10 { velocity = 0 }
            return velocity != 0
        }
        let edge = next <= bounds.lowerBound ? bounds.lowerBound : bounds.upperBound
        // The glide reaches the edge partway through this step: how far in, and how fast.
        let reached = velocity == 0 ? 1 : 1 + (edge - position) * decay / velocity
        let elapsed = reached > 0 ? min(seconds, log(reached) / decay) : seconds
        position = edge
        velocity *= max(0, reached)
        guard maxOvershoot > 0, abs(velocity) >= 10 else { velocity = 0; return false }
        // A critically damped spring launched at v peaks v / (ωe) past the edge; keep that in bounds.
        let cap = maxOvershoot * Self.bounceFrequency * M_E
        velocity = min(cap, max(-cap, velocity))
        return spring(by: seconds - elapsed, toward: edge)
    }

    private mutating func spring(by seconds: Double, toward edge: Double) -> Bool {
        let omega = Self.bounceFrequency
        let x0 = position - edge
        let v0 = velocity
        let fade = exp(-omega * seconds)
        let x = (x0 + (v0 + omega * x0) * seconds) * fade
        let v = (v0 - omega * (v0 + omega * x0) * seconds) * fade
        // Crossing back over the edge (a strong inward release) ends the bounce at the edge.
        let outward = x0 != 0 ? x0 : v0
        if x * outward < 0 || (abs(x) < 0.5 && abs(v) < 10) {
            position = edge
            velocity = 0
            return false
        }
        position = edge + x
        velocity = v
        return true
    }

    /// UIScrollView's rubber band: how far content moves when dragged `overshoot` points past
    /// its end, in a view `dimension` points tall. About half the drag at first, and never
    /// more than `dimension`.
    public static func rubberBand(_ overshoot: Double, dimension: Double) -> Double {
        guard overshoot.isFinite, dimension.isFinite, dimension > 0 else { return 0 }
        let band = (1 - 1 / (abs(overshoot) * 0.55 / dimension + 1)) * dimension
        return overshoot < 0 ? -band : band
    }
}
