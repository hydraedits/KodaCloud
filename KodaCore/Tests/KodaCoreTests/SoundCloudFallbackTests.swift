import Foundation
import Testing
@testable import KodaCore

struct SoundCloudFallbackTests {
    private actor Calls {
        var searches: [SearchFilter] = []
        var streams: [String] = []
        func searched(_ filter: SearchFilter) { searches.append(filter) }
        func resolved(_ id: String) { streams.append(id) }
    }

    private static func results(_ songs: [Song] = [], videos: [Song] = []) -> SearchResults {
        var result = SearchResults.empty
        result.songs = songs; result.videos = videos
        return result
    }

    private static func stream(_ id: String, duration: Double?) -> ResolvedStream {
        ResolvedStream(videoId: id, url: URL(string: "https://example.test/audio")!, userAgent: "fixture", itag: 0, duration: duration)
    }

    @Test func traumaDiscoversTheOfficialVideoOutsideSongsAndVerifiesItsMissingDuration() async throws {
        let original = Song(id: "sc:1874145069", title: "trauma", artistLine: "2hollis", duration: 131.553)
        let video = Song(id: "Hh8YOs6NnJs", title: "2hollis - trauma (official video)", artistLine: "2hollis", isVideo: true)
        let calls = Calls()
        let result = try await SoundCloudFallback.resolve(original: original, search: { _, filter in
            await calls.searched(filter)
            return Self.results(videos: filter == .all ? [video] : [])
        }, stream: { id in
            await calls.resolved(id)
            return Self.stream(id, duration: 131.587)
        })
        #expect(await calls.searches == [.songs, .all])
        #expect(await calls.streams == [video.id])
        #expect(result.videoId == original.id)
        #expect(result.duration == 131.587)
        #expect(original.title == "trauma")
    }

    @Test func featureCreditsDoNotHideUSayOrFamilyTies() {
        let goldlink = Song(id: "sc:631010703", title: "U Say (feat. Tyler, The Creator & Jay Prince)", artistLine: "GoldLink feat. Tyler, The Creator & Jay Prince", duration: 200.873)
        let uSay = Song(id: "q0X3u-QhTT8", title: "U Say (feat. Tyler, The Creator & Jay Prince)", artistLine: "GoldLink", duration: 202)
        #expect(SoundCloudRules.fallbackMatch(original: goldlink, candidates: [uSay])?.id == uSay.id)
        #expect(SoundCloudRules.fallbackQueries(for: goldlink).first == "GoldLink U Say")
        let keem = Song(id: "sc:1113703852", title: "family ties (with Kendrick Lamar)", artistLine: "Baby Keem, Kendrick Lamar", duration: 252.108)
        let ties = Song(id: "YqAt8-QiBcI", title: "family ties", artistLine: "Baby Keem & Kendrick Lamar", duration: 253)
        #expect(SoundCloudRules.fallbackMatch(original: keem, candidates: [ties])?.id == ties.id)
    }

    @Test func musicVideoBoilerplateDoesNotEraseASongOrArtistNamedMusic() {
        let original = Song(id: "sc:1", title: "Music", artistLine: "Music", duration: 180)
        let video = Song(id: "yt", title: "Music (Official Music Video)", artistLine: "Music", duration: 180)
        #expect(SoundCloudRules.fallbackMatch(original: original, candidates: [video])?.id == video.id)
    }

    @Test func aCreditedArtistPrefixCanIdentifyARecordingUploadedByAnotherChannel() {
        let original = Song(id: "sc:252650251", title: "Perfect Star Perfect Style", artistLine: "Perfume", duration: 256.627)
        let correct = Song(id: "R_bcuApgAh8", title: "Perfume - Perfect Star Perfect Style", artistLine: "Dreamxxxr", duration: 260.063)
        let pitched = Song(id: "wrong", title: "Perfume - Perfect Star Perfect Style (Pitch Change)", artistLine: "Dreamxxxr", duration: 256.627)
        #expect(SoundCloudRules.fallbackMatch(original: original, candidates: [pitched, correct])?.id == correct.id)
    }

    @Test func versionsWrongArtistsExtraTitlesAndPreviewsRemainRejected() {
        let original = Song(id: "sc:1", title: "trauma", artistLine: "2hollis", duration: 131.553)
        for suffix in ["live", "remix", "cover", "instrumental", "slowed & reverb", "extended intro", "pitch change", "clean", "edit", "part two"] {
            let wrong = Song(id: suffix, title: "trauma (\(suffix))", artistLine: "2hollis", duration: 131.553)
            #expect(SoundCloudRules.fallbackMatch(original: original, candidates: [wrong]) == nil)
        }
        for wrong in [Song(id: "artist", title: "trauma", artistLine: "Another Artist", duration: 131.553),
                      Song(id: "preview", title: "trauma", artistLine: "2hollis", duration: 30),
                      Song(id: "unknown", title: "trauma", artistLine: "2hollis"),
                      Song(id: "invalid", title: "trauma", artistLine: "2hollis", duration: .infinity)] {
            #expect(SoundCloudRules.fallbackMatch(original: original, candidates: [wrong]) == nil)
        }
    }

    @Test func resolvedDurationRejectsLongVideoIntrosAndTriesTheNextCandidate() async throws {
        let original = Song(id: "sc:631010703", title: "U Say", artistLine: "GoldLink", duration: 200.873)
        let video = Song(id: "olLlcGnziNw", title: "U Say (Official Video)", artistLine: "GoldLink")
        let audio = Song(id: "q0X3u-QhTT8", title: "U Say", artistLine: "GoldLink")
        let calls = Calls()
        let result = try await SoundCloudFallback.resolve(original: original, search: { _, _ in
            Self.results([video, video, audio])
        }, stream: { id in
            await calls.resolved(id)
            return Self.stream(id, duration: id == video.id ? 225.001 : 201.239)
        })
        #expect(await calls.streams == [video.id, audio.id])
        #expect(result.videoId == original.id)
        #expect(result.duration == 201.239)
    }

    @Test func anUnavailableCandidateDoesNotHideAnotherConfidentMatch() async throws {
        let original = Song(id: "sc:1", title: "Song", artistLine: "Artist", duration: 180)
        let first = Song(id: "blocked", title: "Song", artistLine: "Artist", duration: 180)
        let second = Song(id: "playable", title: "Song", artistLine: "Artist", duration: 180)
        let result = try await SoundCloudFallback.resolve(original: original, search: { _, _ in Self.results([first, second]) }, stream: { id in
            if id == first.id { throw MusicError.unplayable("Unavailable") }
            return Self.stream(id, duration: 180)
        })
        #expect(result.videoId == original.id)
    }

    @Test func cancellationAndProviderRefusalsAreNotRetriedAsOtherSongs() async {
        let original = Song(id: "sc:1", title: "Song", artistLine: "Artist", duration: 180)
        let candidate = Song(id: "yt", title: "Song", artistLine: "Artist", duration: 180)
        await #expect(throws: CancellationError.self) {
            try await SoundCloudFallback.resolve(original: original, search: { _, _ in throw CancellationError() }, stream: { _ in Issue.record("cancelled search resolved a stream"); throw CancellationError() })
        }
        let calls = Calls()
        await #expect(throws: MusicError.botCheck) {
            try await SoundCloudFallback.resolve(original: original, search: { _, _ in Self.results([candidate]) }, stream: { id in
                await calls.resolved(id); throw MusicError.botCheck
            })
        }
        #expect(await calls.streams == [candidate.id])
    }

    @Test func unknownAndWrongDurationsNeverStartPlaybackAndProbingIsBounded() async {
        let original = Song(id: "sc:1", title: "Song", artistLine: "Artist", duration: 180)
        let candidates = (0..<10).map { Song(id: "yt\($0)", title: "Song", artistLine: "Artist") }
        let calls = Calls()
        await #expect(throws: SoundCloudError.noMatch) {
            try await SoundCloudFallback.resolve(original: original, search: { _, _ in Self.results(candidates) }, stream: { id in
                await calls.resolved(id); return Self.stream(id, duration: nil)
            })
        }
        #expect(await calls.streams.count == 6)
    }
}
