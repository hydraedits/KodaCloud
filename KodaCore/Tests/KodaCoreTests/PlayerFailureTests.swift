import Foundation
import MediaPlayer
import Testing
@testable import KodaCore

@MainActor
struct PlayerFailureTests {
    private func waitForFailure(_ player: Player) async throws {
        let deadline = Date().addingTimeInterval(3)
        while true {
            if case .failed = player.phase { return }
            guard Date() < deadline else { Issue.record("Failed resolver did not leave loading"); throw CancellationError() }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test func aFailedUnloadedSongRetainsRemoteNextAndCanAdvanceWithoutRetryingIt() async throws {
        let player = Player(music: YouTubeMusic(defaultsSuite: "koda.failuretests"))
        player.isMuted = true
        player.autoplay = false
        player.externalStream = { _, _ in throw SoundCloudError.noMatch }
        defer { player.stop() }
        let songs = [Song(id: "sc:1", title: "Unavailable", artistLine: "Fixture"), Song(id: "sc:2", title: "Next", artistLine: "Fixture")]
        player.play(songs)
        try await waitForFailure(player)
        #expect(player.loadedItemCount == 0)
        #expect(player.phase == .failed(SoundCloudError.noMatch.errorDescription!))
        // Re-publish this player's controls synchronously: other test players share the
        // process-wide command center, just as another media app can change system state.
        let remote = MPRemoteCommandCenter.shared()
        remote.nextTrackCommand.isEnabled = false
        player.pause(from: "failure regression test")
        #expect(remote.nextTrackCommand.isEnabled)
        #expect(!remote.changePlaybackPositionCommand.isEnabled)
        player.next()
        #expect(player.current?.id == songs[1].id)
        #expect(player.wantsToPlay)
        #expect(player.phase == .loading)
        try await waitForFailure(player)
        player.pause(from: "last failed song")
        #expect(!remote.nextTrackCommand.isEnabled)
        player.setRepeat(.all)
        #expect(remote.nextTrackCommand.isEnabled)
        player.next()
        #expect(player.current?.id == songs[0].id)
        player.stop()
        #expect(!remote.nextTrackCommand.isEnabled)
        #expect(!remote.previousTrackCommand.isEnabled)
    }
}
