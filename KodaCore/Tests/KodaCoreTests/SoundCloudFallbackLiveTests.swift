import Foundation
import Testing
@testable import KodaCore

/// Read-only public-provider regression checks for the owner's reported tracks. No audio is played.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["KODACLOUD_LIVE"] == "1"))
struct SoundCloudFallbackLiveTests {
    @Test func correctedFallbacks() async throws {
        let yt = YouTubeMusic(defaultsSuite: "koda.fallbacklive")
        let originals = [
            Song(id: "sc:1874145069", title: "trauma", artistLine: "2hollis", duration: 131.553),
            Song(id: "sc:631010703", title: "U Say (feat. Tyler, The Creator & Jay Prince)", artistLine: "GoldLink feat. Tyler, The Creator & Jay Prince", duration: 200.873),
            Song(id: "sc:1113703852", title: "family ties (with Kendrick Lamar)", artistLine: "Baby Keem, Kendrick Lamar", duration: 252.108),
            Song(id: "sc:252650251", title: "Perfect Star Perfect Style", artistLine: "Perfume", duration: 256.627)
        ]
        for song in originals {
            let result = try await SoundCloudFallback.resolve(original: song, search: { query, filter in
                try await yt.searchForFallback(query, filter: filter)
            }, stream: { id in
                let value = try await yt.stream(for: id)
                print("FALLBACK CANDIDATE: \(song.title) | \(id) | \(value.duration ?? 0)")
                return value
            })
            #expect(result.videoId == song.id)
            print("FALLBACK PASSED: \(song.id) | \(result.duration ?? 0)")
        }
    }

}
