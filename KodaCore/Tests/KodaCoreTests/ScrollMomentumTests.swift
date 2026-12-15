import Testing
@testable import KodaCore

struct ScrollMomentumTests {
    @Test func glidesInEitherDirectionAndSlowsToRest() {
        for velocity in [-1200.0, 1200] {
            var motion = ScrollMomentum(position: 5000, velocity: velocity)
            var previous = motion.position
            for _ in 0..<600 {
                let speed = abs(motion.velocity)
                let moving = motion.advance(by: 1.0 / 120, within: 0...10000)
                #expect(abs(motion.velocity) <= speed)
                #expect(velocity > 0 ? motion.position >= previous : motion.position <= previous)
                previous = motion.position
                if !moving { break }
            }
            #expect(motion.velocity == 0)
            #expect(abs(motion.position - 5000) > 500)
            #expect(abs(motion.position - 5000) < 610)
        }
    }

    @Test func sameGlideAtSixtyAndOneTwentyHertz() {
        var slow = ScrollMomentum(position: 1000, velocity: 2400)
        var fast = slow
        for _ in 0..<60 { slow.advance(by: 1.0 / 60, within: 0...10000) }
        for _ in 0..<120 { fast.advance(by: 1.0 / 120, within: 0...10000) }
        #expect(abs(slow.position - fast.position) < 0.001)
        #expect(abs(slow.velocity - fast.velocity) < 0.001)
    }

    @Test func stopsAtBothBoundariesWithoutOvershooting() {
        for velocity in [-6000.0, 6000] {
            var motion = ScrollMomentum(position: 500, velocity: velocity)
            let moving = motion.advance(by: 1, within: 0...1000)
            #expect(!moving)
            #expect(motion.position == (velocity > 0 ? 1000 : 0))
            #expect(motion.velocity == 0)
        }
    }

    @Test func invalidInputAndPausedFramesDoNotCreateMovement() {
        var motion = ScrollMomentum(position: 500, velocity: .nan, decelerationRate: .infinity)
        let paused = motion.advance(by: 0, within: 0...1000)
        let invalid = motion.advance(by: .nan, within: 0...1000)
        #expect(!paused && !invalid)
        #expect(motion.position == 500)
    }
}
