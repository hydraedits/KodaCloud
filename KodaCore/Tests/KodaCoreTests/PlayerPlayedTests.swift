import Foundation
import Testing
@testable import KodaCore

/// The queue's History: every song that was the current one, oldest first.
@MainActor
struct PlayerPlayedTests {
    /// A queue of songs that never finish loading.
    private func player(_ count: Int, repeats: RepeatMode = .off) -> Player {
        let player = Player(music: YouTubeMusic(defaultsSuite: "koda.played-tests"))
        player.autoplay = false
        player.isMuted = true
        player.externalStream = { _, _ in
            try await Task.sleep(for: .seconds(60))
            throw CancellationError()
        }
        player.setRepeat(repeats)
        player.play((1...count).map { Song(id: "sc:\($0)", title: "\($0)", artistLine: "Silent") })
        return player
    }

    @Test func followsNextAndPrevious() throws {
        let player = player(5)
        defer { player.stop() }
        #expect(player.played.isEmpty)
        for _ in 0..<3 { player.next() }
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
    @Test func keepsEveryRound() {
        let player = player(2, repeats: .all)
        defer { player.stop() }
        for _ in 0..<4 { player.next() }
        #expect(player.played.map(\.song.title) == ["1", "2", "1", "2"])
        #expect(Set(player.played.map(\.id)).count == 4)
    }
}
