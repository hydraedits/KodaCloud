import AVFoundation
import Foundation
import Testing
@testable import KodaCore

/// Previous over songs that can't be played: on backwards, never forwards to where it came from.
@MainActor
@Suite(.serialized)
struct PlayerGoingBackTests {
    /// A queue of silent songs named "1", "2"…; those in `gone` are unavailable.
    @MainActor private final class Fixture {
        let player = Player(music: YouTubeMusic(defaultsSuite: "koda.going-back-tests"))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".caf")
        var asked: [String] = []
        /// Holds lookups back until it is false.
        var isSlow = false

        init(_ count: Int, from start: Int, gone: Set<Int>, refused: Set<Int> = [], repeats: RepeatMode = .off) throws {
            let format = AVAudioFormat(standardFormatWithSampleRate: 8000, channels: 1)!
            let samples = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8000 * 30)!
            samples.frameLength = samples.frameCapacity
            samples.floatChannelData![0].update(repeating: 0, count: Int(samples.frameLength))
            try AVAudioFile(forWriting: url, settings: format.settings).write(from: samples)
            player.autoplay = false
            player.isMuted = true
            // Only the next song is prepared, so those before the start are not looked up yet.
            player.lowDataMode = { true }
            player.externalStream = { [weak self] song, _ in
                guard let self else { throw CancellationError() }
                let name = String(song.id.dropFirst(3)), number = Int(name)!
                asked.append(name)
                while isSlow { try await Task.sleep(for: .milliseconds(5)) }
                if refused.contains(number) { throw MusicError.botCheck }
                if gone.contains(number) { throw MusicError.unplayable(nil) }
                return ResolvedStream(videoId: song.id, url: url, userAgent: "test", itag: 0, duration: 30)
            }
            player.setRepeat(repeats)
            player.play((1...count).map { Song(id: "sc:\($0)", title: "\($0)", artistLine: "Silent") }, startAt: start - 1)
        }

        func end() {
            player.stop()
            try? FileManager.default.removeItem(at: url)
        }

        var failure: String? { if case .failed(let message) = player.phase { message } else { nil } }

        /// Waits until a song plays or the player stops, and says which one it is on.
        func settled(sourceLocation: SourceLocation = #_sourceLocation) async throws -> String? {
            let deadline = ContinuousClock.now.advanced(by: .seconds(20))
            while player.phase != .ready, failure == nil {
                guard ContinuousClock.now < deadline else {
                    Issue.record("Neither played nor stopped", sourceLocation: sourceLocation)
                    throw CancellationError()
                }
                try await Task.sleep(for: .milliseconds(5))
            }
            return player.current?.title
        }
    }

    @Test(arguments: [true, false])
    func backGoesOnOverASongThatTurnsOutToBeUnavailable(orRestart: Bool) async throws {
        let queue = try Fixture(5, from: 4, gone: [3])
        defer { queue.end() }
        #expect(try await queue.settled() == "4")
        queue.player.previous(orRestart: orRestart)
        #expect(try await queue.settled() == "2")
        #expect(queue.failure == nil)
        #expect(queue.player.wantsToPlay)
        // Forwards again it is passed the other way.
        queue.player.next()
        #expect(try await queue.settled() == "4")
    }

    @Test func aSongPassedOnTheWayIsKnownWhenGoingBack() async throws {
        let queue = try Fixture(4, from: 2, gone: [3])
        defer { queue.end() }
        #expect(try await queue.settled() == "2")
        queue.player.next()
        #expect(try await queue.settled() == "4")
        // The mini-player shows the song a swipe really leads to.
        #expect(queue.player.itemBefore?.song.title == "2")
        let asked = queue.asked.filter { $0 == "3" }.count
        queue.player.previous()
        #expect(queue.player.current?.title == "2")
        #expect(try await queue.settled() == "2")
        #expect(queue.asked.filter { $0 == "3" }.count <= asked + 1) // Asked once more as the next song.
        // Chosen by hand it is tried again.
        queue.player.jump(to: queue.player.queue.items[2].id)
        #expect(queue.player.current?.title == "3")
        #expect(queue.player.phase == .loading)
    }

    @Test func withNothingBeforeItTheSongItCameFromStartsAgain() async throws {
        let queue = try Fixture(4, from: 3, gone: [1, 2])
        defer { queue.end() }
        #expect(try await queue.settled() == "3")
        queue.player.previous()
        #expect(try await queue.settled() == "3")
        #expect(queue.failure == nil)
        #expect(queue.player.wantsToPlay)
        #expect(queue.player.notice == "Nothing before this song is available.")
        // Known by now: the song isn't let go of, and there is nothing to swipe to.
        #expect(queue.player.itemBefore == nil)
        queue.player.previous(orRestart: false)
        #expect(queue.player.current?.title == "3")
        #expect(queue.player.phase == .ready)
        queue.player.next()
        #expect(queue.player.notice == nil)
    }

    @Test func threeUnavailableInARowStopAndBackGoesOnFromThere() async throws {
        let queue = try Fixture(7, from: 6, gone: [2, 3, 4, 5])
        defer { queue.end() }
        #expect(try await queue.settled() == "6")
        queue.player.previous()
        #expect(try await queue.settled() == "3")
        #expect(queue.failure?.contains("Tap Previous") == true)
        #expect(!queue.player.wantsToPlay)
        queue.player.previous()
        #expect(try await queue.settled() == "1")
        #expect(queue.failure == nil)
        #expect(queue.player.wantsToPlay)
    }

    @Test func pressedAgainBeforeTheAnswerItStillGoesBack() async throws {
        let queue = try Fixture(5, from: 5, gone: [2, 3])
        defer { queue.end() }
        #expect(try await queue.settled() == "5")
        queue.isSlow = true
        queue.player.previous()
        queue.player.previous()
        #expect(queue.player.current?.title == "3")
        queue.isSlow = false
        #expect(try await queue.settled() == "1")

        // With nothing there, back to the song that was playing, not one that was only passed.
        let none = try Fixture(4, from: 4, gone: [1, 2])
        defer { none.end() }
        #expect(try await none.settled() == "4")
        none.isSlow = true
        none.player.previous()
        none.player.previous()
        none.isSlow = false
        #expect(try await none.settled() == "4")

        // One that is still loading and may well play isn't given up for it.
        let loading = try Fixture(4, from: 2, gone: [1])
        defer { loading.end() }
        #expect(try await loading.settled() == "2")
        loading.player.previous()
        #expect(try await loading.settled() == "2")
        loading.player.next()
        loading.player.next()
        #expect(loading.player.current?.title == "4")
        #expect(try await loading.settled() == "4")
        loading.player.remove(loading.player.queue.items[1].id)
        loading.isSlow = true
        loading.player.previous()
        loading.player.previous()
        loading.isSlow = false
        #expect(try await loading.settled() == "3")
    }

    @Test(arguments: [RepeatMode.all, .one])
    func repeatingItGoesRoundButNoFurtherThanWhereItBegan(mode: RepeatMode) async throws {
        let queue = try Fixture(4, from: 1, gone: [4], repeats: mode)
        defer { queue.end() }
        #expect(try await queue.settled() == "1")
        queue.player.previous()
        #expect(try await queue.settled() == "3")

        let alone = try Fixture(3, from: 1, gone: [2, 3], repeats: mode)
        defer { alone.end() }
        #expect(try await alone.settled() == "1")
        alone.player.previous()
        #expect(try await alone.settled() == "1")
        #expect(alone.failure == nil)
    }

    @Test func aRefusalOnTheWayBackStopsThere() async throws {
        let queue = try Fixture(4, from: 4, gone: [3], refused: [2])
        defer { queue.end() }
        #expect(try await queue.settled() == "4")
        queue.player.previous()
        #expect(try await queue.settled() == "2")
        #expect(queue.failure?.contains("refusing playback") == true)
    }

    /// The queue's History: what was left, oldest first, and Previous takes a song out of it again.
    @Test func playedSongsFollowNextAndPrevious() async throws {
        let fixture = try Fixture(5, from: 1, gone: [])
        defer { fixture.end() }
        let player = fixture.player
        #expect(player.played.isEmpty)
        player.next()
        player.next()
        player.next()
        #expect(player.played.map(\.song.title) == ["1", "2", "3"])
        player.previous(orRestart: false)
        #expect(player.current?.title == "3")
        #expect(player.played.map(\.song.title) == ["1", "2"])
        player.jump(to: try #require(player.upcoming.last).id)
        #expect(player.played.map(\.song.title) == ["1", "2", "3"])
        player.removePlayed(player.played[1].id)
        #expect(player.played.map(\.song.title) == ["1", "3"])
        player.clearPlayed()
        #expect(player.played.isEmpty)
    }

    /// Going round adds to it, though the same entries play again.
    @Test func playedSongsKeepEveryRound() async throws {
        let fixture = try Fixture(2, from: 1, gone: [], repeats: .all)
        defer { fixture.end() }
        for _ in 0..<4 { fixture.player.next() }
        #expect(fixture.player.played.map(\.song.title) == ["1", "2", "1", "2"])
        #expect(Set(fixture.player.played.map(\.id)).count == 4)
    }
}
