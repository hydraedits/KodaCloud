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

    @Test func bouncesPastEitherEndThenSettlesOnIt() {
        for velocity in [-6000.0, 6000] {
            let edge = velocity > 0 ? 1000.0 : 0
            var motion = ScrollMomentum(position: 500, velocity: velocity, maxOvershoot: 80)
            var furthest = 0.0
            var frames = 0
            while motion.advance(by: 1.0 / 120, within: 0...1000), frames < 600 {
                furthest = max(furthest, (motion.position - edge) * (velocity > 0 ? 1 : -1))
                frames += 1
            }
            #expect(furthest > 40)                  // a visible bounce
            #expect(furthest <= 80.001)             // never past the allowance
            #expect(frames < 120)                   // back at rest within a second
            #expect(motion.position == edge)
            #expect(motion.velocity == 0)
        }
    }

    @Test func gentleArrivalBouncesLess() {
        func peak(_ velocity: Double) -> Double {
            var motion = ScrollMomentum(position: 900, velocity: velocity, maxOvershoot: 80)
            var furthest = 0.0
            for _ in 0..<240 {
                let moving = motion.advance(by: 1.0 / 120, within: 0...1000)
                furthest = max(furthest, motion.position - 1000)
                if !moving { break }
            }
            return furthest
        }
        #expect(peak(400) < peak(1200))
        #expect(peak(1200) < peak(4000))
    }

    @Test func sameBounceAtSixtyAndOneTwentyHertz() {
        var slow = ScrollMomentum(position: 800, velocity: 3000, maxOvershoot: 120)
        var fast = slow
        for _ in 0..<15 { slow.advance(by: 1.0 / 60, within: 0...1000) }
        for _ in 0..<30 { fast.advance(by: 1.0 / 120, within: 0...1000) }
        #expect(abs(slow.position - fast.position) < 0.01)
        #expect(slow.position > 1000)
    }

    @Test func releasedRubberBandSpringsBack() {
        for (start, edge) in [(-60.0, 0.0), (1060, 1000)] {
            var motion = ScrollMomentum(position: start, velocity: 0)
            var frames = 0
            while motion.advance(by: 1.0 / 120, within: 0...1000), frames < 600 {
                #expect(start < edge ? motion.position <= edge : motion.position >= edge)
                frames += 1
            }
            #expect(motion.position == edge)
            #expect(frames < 120)
        }
    }

    @Test func rubberBandGivesWayLessTheFurtherItStretches() {
        let small = ScrollMomentum.rubberBand(10, dimension: 800)
        #expect(small > 5 && small < 5.5)
        #expect(ScrollMomentum.rubberBand(-10, dimension: 800) == -small)
        #expect(ScrollMomentum.rubberBand(400, dimension: 800) < 200)
        #expect(ScrollMomentum.rubberBand(1_000_000, dimension: 800) < 800)
        #expect(ScrollMomentum.rubberBand(.nan, dimension: 800) == 0)
    }

    @Test func invalidInputAndPausedFramesDoNotCreateMovement() {
        var motion = ScrollMomentum(position: 500, velocity: .nan, decelerationRate: .infinity)
        let paused = motion.advance(by: 0, within: 0...1000)
        let invalid = motion.advance(by: .nan, within: 0...1000)
        #expect(!paused && !invalid)
        #expect(motion.position == 500)
    }
}
