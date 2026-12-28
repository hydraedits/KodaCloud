import Foundation
import Testing
@testable import KodaCore

/// Restored queues can be scrubbed before any audio is loaded.
@MainActor
struct PlayerSeekingTests {
    private struct Saved: Codable {
        var queue: PlayQueue
        var position: TimeInterval
    }

    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        var queue = PlayQueue()
        queue.replace(with: [Song(id: "seek-fixture", title: "Fixture", artistLine: "Artist", duration: 120)])
        try JSONEncoder().encode(Saved(queue: queue, position: 37)).write(to: url.appending(path: "queue.json"))
        return url
    }

    @Test func movingAnUnloadedRestoredSongPersistsWithoutStartingPlayback() throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let player = Player(music: YouTubeMusic(defaultsSuite: "koda.seektests"), storageDirectory: directory)
        let occurrence = player.queue.current?.id
        #expect(player.canSeek)
        #expect(player.phase == .idle)
        player.seek(to: 89.5)
        player.persistQueueNow()
        let restored = Player(music: YouTubeMusic(defaultsSuite: "koda.seektests"), storageDirectory: directory)
        #expect(player.phase == .idle)
        #expect(player.loadedItemCount == 0)
        #expect(!player.wantsToPlay)
        #expect(restored.position() == 89.5)
        #expect(restored.queue.current?.id == occurrence)
        #expect(restored.phase == .idle)
        #expect(!restored.wantsToPlay)
    }

    @Test func unloadedSeekingKeepsPositionsWithinTheSameSong() throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let player = Player(music: YouTubeMusic(defaultsSuite: "koda.seektests"), storageDirectory: directory)
        let occurrence = player.queue.current?.id
        player.seek(to: 1_000)
        #expect(player.position() == 119.5)
        player.seek(to: -10)
        #expect(player.position() == 0)
        #expect(player.queue.current?.id == occurrence)
        #expect(player.loadedItemCount == 0)
        #expect(!player.wantsToPlay)
    }

    @Test(arguments: [true, false]) func holdingASkipButtonRunsThroughTheSongUntilItIsLetGo(forward: Bool) async throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let player = Player(music: YouTubeMusic(defaultsSuite: "koda.seektests"), storageDirectory: directory)
        player.beginScan(forward: forward)
        #expect(player.isScanning)
        try await Task.sleep(for: .milliseconds(400))
        let reached = player.position()
        #expect(forward ? reached > 38 : reached < 36)
        player.endScan()
        #expect(!player.isScanning)
        let left = player.position()
        #expect(forward ? left >= reached : left <= reached)
        try await Task.sleep(for: .milliseconds(200))
        #expect(player.position() == left)
        #expect(!player.wantsToPlay)
    }

    @Test func runningBackStopsAtTheStart() async throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let player = Player(music: YouTubeMusic(defaultsSuite: "koda.seektests"), storageDirectory: directory)
        player.seek(to: 1)
        player.beginScan(forward: false)
        try await Task.sleep(for: .milliseconds(500))
        #expect(player.position() == 0)
        player.endScan()
        #expect(player.position() == 0)
    }
}
