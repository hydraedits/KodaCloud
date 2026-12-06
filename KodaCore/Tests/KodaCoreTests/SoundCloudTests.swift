import Foundation
import Testing
@testable import KodaCore

@Suite struct SoundCloudRulesTests {
    @Test func profileAndMediaHostsAreBounded() throws {
        #expect(try SoundCloudRules.profileURL("https://soundcloud.com/example/likes").absoluteString == "https://soundcloud.com/example")
        for input in ["http://soundcloud.com/example", "https://evil.test/example", "https://soundcloud.com@evil.test/example", "https://soundcloud.com/you/likes"] {
            #expect(throws: SoundCloudError.self) { try SoundCloudRules.profileURL(input) }
        }
        #expect(SoundCloudRules.mediaURL("https://playback.media-streaming.soundcloud.cloud/stream.m3u8") != nil)
        #expect(SoundCloudRules.mediaURL("https://cf-media.sndcdn.com/stream.mp3") != nil)
        #expect(SoundCloudRules.mediaURL("https://preview.sndcdn.com/preview/audio") == nil)
        #expect(SoundCloudRules.mediaURL("https://sndcdn.com.evil.test/audio") == nil)
    }

    @Test func theBestFullAudioWinsInsteadOfTheFirstProgressiveStream() throws {
        func rendition(_ preset: String, _ protocolName: String, _ mime: String, _ milliseconds: Int = 120000) -> JSON {
            JSON(["preset": preset, "format": ["protocol": protocolName, "mime_type": mime], "duration": milliseconds])
        }
        let aac = try #require(SoundCloudRules.renditionScore(rendition("aac_256k", "hls", "audio/mp4"), durationMS: 120000))
        let mp3 = try #require(SoundCloudRules.renditionScore(rendition("mp3_128k", "progressive", "audio/mpeg"), durationMS: 120000))
        #expect(aac > mp3)
        #expect(SoundCloudRules.renditionScore(rendition("aac_256k", "hls", "audio/mp4", 30000), durationMS: 120000) == nil)
        #expect(SoundCloudRules.renditionScore(rendition("aac_256k", "ctr-hls", "audio/mp4"), durationMS: 120000) == nil)
        #expect(SoundCloudRules.renditionScore(rendition("opus_160k", "hls", "audio/ogg"), durationMS: 120000) == nil)
    }

    @Test func originalArtworkAndSoundCloudIdentitySurvivePersistence() throws {
        let parsed = try #require(SoundCloudRules.song(JSON(["id": 123, "title": "Still Life", "user": ["username": "Kane Parsons"],
            "artwork_url": "https://i1.sndcdn.com/art-large.jpg", "permalink_url": "https://soundcloud.com/kane/still-life", "duration": 278000])))
        #expect(parsed.id == "sc:123")
        #expect(parsed.artwork?.url.absoluteString == "https://i1.sndcdn.com/art-original.jpg")
        #expect(SoundCloudRules.artworkURLs(parsed.artwork!.url).last?.absoluteString.contains("t500x500") == true)
        let restored = try JSONDecoder().decode(Song.self, from: JSONEncoder().encode(parsed))
        #expect(restored == parsed)
        #expect(restored.shareURL?.host == "soundcloud.com")
        let old = Data(#"{"id":"youtube-id","title":"Song","artistLine":"Artist","artists":[],"isVideo":false}"#.utf8)
        #expect(try JSONDecoder().decode(Song.self, from: old).soundCloud == nil)
    }

    @Test func fallbackRejectsWrongVersionsAndShortPreviews() {
        let original = Song(id: "sc:123", title: "Still Life", artistLine: "Kane Parsons", duration: 278)
        let exact = Song(id: "youtube", title: "Still Life (Official Audio)", artistLine: "Kane Parsons", duration: 278)
        let live = Song(id: "live", title: "Still Life Live", artistLine: "Kane Parsons", duration: 278)
        let preview = Song(id: "preview", title: "Still Life", artistLine: "Kane Parsons", duration: 30)
        #expect(SoundCloudRules.fallbackMatch(original: original, candidates: [live, preview, exact])?.id == exact.id)
        #expect(SoundCloudRules.fallbackMatch(original: original, candidates: [live, preview]) == nil)
        var prefixed = original
        prefixed.title = "Kane Parsons – Still Life"
        #expect(SoundCloudRules.fallbackMatch(original: prefixed, candidates: [exact])?.id == exact.id)
    }
}

@MainActor @Suite struct SoundCloudSyncTests {
    @Test func largeSoundCloudAndYouTubeLibrariesDoNotEraseEachOther() {
        let library = Library(directory: nil)
        let youtube = Song(id: "youtube", title: "YT", artistLine: "Artist")
        let uploads = (1...1443).map { Song(id: "sc:\($0)", title: "Upload \($0)", artistLine: "Artist") }
        var yt = AccountMirror(), sc = AccountMirror()
        library.reconcile(with: AccountLibrary(liked: [youtube]), mirror: &yt)
        library.reconcile(with: AccountLibrary(liked: uploads), mirror: &sc)
        library.reconcile(with: AccountLibrary(liked: [youtube]), mirror: &yt)
        #expect(library.liked.count == 1444)
        library.setLiked(uploads[0], false)
        sc.queue(.liked(uploads[0], false))
        library.reconcile(with: AccountLibrary(liked: uploads), mirror: &sc)
        #expect(!library.isLiked(uploads[0]))
        #expect(library.isLiked(youtube))
        #expect(library.liked.count == 1443)
    }
}
