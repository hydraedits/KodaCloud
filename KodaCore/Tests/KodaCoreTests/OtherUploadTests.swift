import Foundation
import Testing
@testable import KodaCore

/// YouTube as a fixture: "held…" and "gone…" are refused, "video" is a longer music video, "single" is the song.
private final class OtherUploadProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let mode = request.value(forHTTPHeaderField: "X-Fixture") ?? ""
        let path = request.url?.path ?? ""
        if path.hasSuffix("/player") {
            let id = body()["videoId"] as? String ?? ""
            if mode == "later" { return reply(#"{"playabilityStatus":{"status":"UNPLAYABLE","reason":"This content isn’t available, try again later."}}"#) }
            guard !id.hasPrefix("held"), !id.hasPrefix("gone") else {
                return reply(#"{"playabilityStatus":{"status":"UNPLAYABLE","reason":"Members only"},"videoDetails":{"videoId":"\#(id)","lengthSeconds":"250"}}"#)
            }
            let seconds = id == "video" ? 263 : 250
            reply(#"{"playabilityStatus":{"status":"OK"},"videoDetails":{"videoId":"\#(id)","lengthSeconds":"\#(seconds)"},"streamingData":{"adaptiveFormats":[{"itag":140,"mimeType":"audio/mp4","bitrate":128000,"contentLength":"4000000","approxDurationMs":"\#(seconds * 1000)","url":"https://media.googlevideo.com/\#(id)"}]}}"#)
        } else if path.hasSuffix("/search") {
            switch mode {
            case "offline": client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            case "nothing": reply("{}")
            case "429", "403": reply("Sorry", code: Int(mode)!)
            default:
                reply(#"{"contents":[{"musicShelfRenderer":{"contents":[\#(Self.row("video", "OMV")),\#(Self.row("single", "ATV"))]}}]}"#)
            }
        } else if request.url?.host == "media.googlevideo.com" {
            reply("0", code: 206)
        } else {
            reply(#"{"responseContext":{"visitorData":"fixture"}}"#)
        }
    }

    private static func row(_ id: String, _ type: String) -> String {
        func column(_ text: String) -> String { #"{"musicResponsiveListItemFlexColumnRenderer":{"text":{"runs":[{"text":"\#(text)"}]}}}"# }
        return #"{"musicResponsiveListItemRenderer":{"playlistItemData":{"videoId":"\#(id)"},"musicVideoType":"MUSIC_VIDEO_TYPE_\#(type)","flexColumns":[\#(column("夜の歌 - Yoru No Uta")),\#(column("Band"))]}}"#
    }

    private func body() -> [String: Any] {
        guard let stream = request.httpBodyStream else { return [:] }
        stream.open(); defer { stream.close() }
        return (try? JSONSerialization.jsonObject(with: stream)) as? [String: Any] ?? [:]
    }

    private func reply(_ body: String, code: Int = 200) {
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

struct OtherUploadTests {
    private static let album = AlbumRef(id: "MPREb_fixture", title: "Album")

    private static func song(_ id: String, title: String = "夜の歌 - Yoru No Uta", duration: Double? = 250, isVideo: Bool = false) -> Song {
        Song(id: id, title: title, artistLine: "Band", album: album, duration: duration, isVideo: isVideo)
    }

    private static func music(_ mode: String, suite: String) -> YouTubeMusic {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [OtherUploadProtocol.self]
        config.httpAdditionalHeaders = ["X-Fixture": mode]
        return YouTubeMusic(session: URLSession(configuration: config), defaultsSuite: suite)
    }

    /// What the player hands AVFoundation for `song`, or the message it stopped with.
    @MainActor private static func played(_ song: Song, _ mode: String = "found", remembering kept: String? = nil,
                                          elsewhere: (@MainActor (Song, StreamQuality) async throws -> ResolvedStream)? = nil) async throws -> (id: String?, failure: String?) {
        let suite = kept ?? "koda.other-upload-\(UUID())"
        defer { if kept == nil { UserDefaults.standard.removePersistentDomain(forName: suite) } }
        let player = Player(music: music(mode, suite: suite))
        player.isMuted = true
        player.autoplay = false
        player.ageRestrictedStream = elsewhere
        defer { player.stop() }
        var id: String?
        player.streamRewriter = { stream in
            if id == nil { id = stream.videoId }
            return stream
        }
        player.play([song])
        let deadline = Date().addingTimeInterval(90)
        while Date() < deadline, id == nil {
            if case .failed(let message) = player.phase { return (nil, message) }
            try await Task.sleep(for: .milliseconds(10))
        }
        return (id, nil)
    }

    @MainActor @Test func aSongYouTubeWillNotPlayUsesAnotherUploadOfTheRecording() async throws {
        #expect(try await Self.played(Self.song("held")).id == "single")
        // A card has no length; the refusal carries YouTube's own.
        #expect(try await Self.played(Self.song("held", duration: nil)).id == "single")
        #expect(try await Self.played(Self.song("held", duration: 259)).id == "single")
    }

    @MainActor @Test func withoutAMatchTheArtistsOwnUploadIsAskedForAndThenTheRefusalStands() async throws {
        var asked: [TimeInterval?] = []
        let failed = try await Self.played(Self.song("held", duration: nil), "nothing") { song, _ in
            asked.append(song.duration)
            throw SoundCloudError.noMatch
        }
        #expect(asked == [250])
        #expect(failed.failure == "This song isn't available")
        let found = try await Self.played(Self.song("held"), "nothing") { song, _ in
            ResolvedStream(videoId: "artist-upload", url: URL(string: "https://example.test/audio")!, userAgent: "fixture", itag: 0, duration: 250)
        }
        #expect(found.id == "artist-upload")
    }

    /// The searches are the slow part: a second play, or the first after a relaunch, makes none.
    @MainActor @Test func aSecondPlayStartsFromWhatTheFirstFound() async throws {
        let suite = "koda.other-upload-\(UUID())"
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        #expect(try await Self.played(Self.song("held"), remembering: suite).id == "single")
        #expect(try await Self.played(Self.song("held"), "offline", remembering: suite).id == "single")
    }

    @MainActor @Test func aSongFoundNowhereIsNotLookedForAgainTheSameDay() async throws {
        let suite = "koda.other-upload-\(UUID())"
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let gone = Self.song("gone", title: "Elsewhere")
        // No connection, a refusal, empty pages and SoundCloud failing to answer don't say there is nothing.
        for mode in ["offline", "429", "403", "later", "nothing"] { _ = try await Self.played(gone, mode, remembering: suite) }
        _ = try await Self.played(gone, remembering: suite) { _, _ in throw SoundCloudError.network }
        #expect(StandIns(suite: suite).answer(for: "gone") == nil)
        _ = try await Self.played(gone, remembering: suite) { _, _ in throw SoundCloudError.noMatch }
        #expect(StandIns(suite: suite).answer(for: "gone") == .nothing)
        // The queue passes a song it knows to be gone; one chosen by hand is looked for again.
        StandIns(suite: suite).set(.nothing, for: "held")
        #expect(try await Self.queue([gone, Self.song("held")], remembering: suite).failure == "This song isn't available")
        #expect(try await Self.played(Self.song("held"), remembering: suite).id == "single")
    }

    /// Plays `songs` until something is heard or the player stops, and says how far it got.
    @MainActor private static func queue(_ songs: [Song], _ mode: String = "found", repeats: Bool = false, remembering kept: String? = nil) async throws -> (at: String?, failure: String?) {
        let suite = kept ?? "koda.other-upload-\(UUID())"
        defer { if kept == nil { UserDefaults.standard.removePersistentDomain(forName: suite) } }
        let player = Player(music: music(mode, suite: suite))
        player.isMuted = true
        player.autoplay = false
        defer { player.stop() }
        var heard = false
        player.streamRewriter = { heard = true; return $0 }
        player.play(songs)
        if repeats { player.setRepeat(.all) }
        let deadline = Date().addingTimeInterval(90)
        while Date() < deadline, !heard {
            if case .failed(let message) = player.phase { return (player.current?.id, message) }
            try await Task.sleep(for: .milliseconds(10))
        }
        return (player.current?.id, nil)
    }

    /// Build 160 ran through the whole queue in silence: each refusal was read as "not available".
    @MainActor @Test func aRefusalStopsThePlayerInsteadOfSkippingTheAlbum() async throws {
        let album = (1...5).map { Self.song("held\($0)") }
        for mode in ["429", "403", "later"] {
            let stopped = try await Self.queue(album, mode)
            #expect(stopped.at == "held1", "\(mode)")
            #expect(stopped.failure?.contains("refusing playback") == true, "\(mode)")
        }
        #expect(try await Self.queue(album).failure == nil)
    }

    @MainActor @Test func aFewSongsInARowThatAreGoneStopThePlayer() async throws {
        let gone = (1...6).map { Self.song("gone\($0)", title: "Elsewhere") }
        let stopped = try await Self.queue(gone)
        #expect(stopped.at == "gone3")
        #expect(stopped.failure?.contains("Several songs in a row") == true)
        // Repeating used to go round for ever.
        #expect(try await Self.queue(Array(gone.prefix(2)), repeats: true).failure?.contains("Several songs in a row") == true)
        // One or two are passed on the way to a song that plays.
        let passed = try await Self.queue(gone.prefix(2) + [Self.song("held")])
        #expect(passed.at == "held")
        #expect(passed.failure == nil)
    }

    @MainActor @Test func theLengthShownIsThatOfWhatPlays() async throws {
        let suite = "koda.other-upload-\(UUID())"
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let music = Self.music("found", suite: suite)
        music.standIns.set(.found(StandIn(videoId: "video", kind: .musicVideo, duration: 263)), for: "held")
        let player = Player(music: music)
        player.isMuted = true
        defer { player.stop() }
        player.play([Self.song("held")])
        // Before the audio is there, and once it is.
        #expect(player.duration == 263)
        #expect(player.currentStandIn?.note == "Playing the music video version")
        #expect(await player.standIn(for: "held")?.duration == 263)
        #expect(player.duration == 263)
    }

    /// Reading a lost connection as "unavailable" would skip through the whole album.
    @MainActor @Test func losingTheConnectionDuringTheSearchIsNotAVerdictOnTheSong() async throws {
        let failed = try await Self.played(Self.song("held"), "offline") { _, _ in Issue.record("asked elsewhere while offline"); throw SoundCloudError.noMatch }
        #expect(failed.failure?.contains("Check your connection") == true)
    }

    @MainActor @Test func anAlbumTrackListedAsItsMusicVideoPlaysTheSong() async throws {
        #expect(try await Self.played(Self.song("video", isVideo: true)).id == "single")
        // With no song to be found, or no way to look, the video still plays.
        #expect(try await Self.played(Self.song("video", isVideo: true), "nothing").id == "video")
        #expect(try await Self.played(Self.song("video", isVideo: true), "offline").id == "video")
        // The album's own length, or a video chosen as a video, is left alone.
        #expect(try await Self.played(Self.song("video", duration: 262, isVideo: true)).id == "video")
        var chosen = Self.song("video", isVideo: true)
        chosen.album = nil
        #expect(try await Self.played(chosen).id == "video")
    }

    private static func matches(_ original: String, _ candidate: String, by uploader: String = "Band") -> Bool {
        SoundCloudRules.fallbackTextMatches(original: song("one", title: original), candidate: Song(id: "two", title: candidate, artistLine: uploader))
    }

    @Test func aTitleInTwoScriptsMatchesEitherOne() {
        let both = "夜の歌 - Yoru No Uta"
        #expect(Self.matches(both, "Yoru no Uta"))
        #expect(Self.matches(both, "夜の歌"))
        #expect(Self.matches("Yoru No Uta", both))
        #expect(Self.matches(both, "Band - Yoru No Uta (PV)", by: "Somebody"))
        #expect(Self.matches(both, "[MV] Band「夜の歌」", by: "Somebody"))
        #expect(Self.matches("Yoru", "Band-Yoru [HD]", by: "Somebody"))
        #expect(SoundCloudRules.fallbackQueries(for: Self.song("one")) == ["Band 夜の歌 - Yoru No Uta", "Band Yoru No Uta"])
    }

    @Test func anUploadLabelledWithTheAlbumMatchesItsTrackAlone() {
        #expect(Self.matches("Night", "Band - ALBUM - Night", by: "Somebody"))
        #expect(!Self.matches("Night", "Band - Another - Night", by: "Somebody"))
        #expect(!Self.matches("Night", "Band - Album - Morning", by: "Somebody"))
        #expect(!Self.matches("Night", "Band - Album - Night (Live)", by: "Somebody"))
        #expect(!Self.matches("Night", "Band - Album", by: "Somebody"))
    }

    @Test func aTitleInTwoScriptsStillKeepsVersionsAndOtherSongsApart() {
        let both = "夜の歌 - Yoru No Uta"
        for wrong in ["夜の歌 - Live", "夜の歌 - English Version", "Yoru No Uta (Remix)", "Band「夜の歌」 from LIVE Blu-ray", "Yoru No Machi", "朝の歌"] {
            #expect(!Self.matches(both, wrong), "\(wrong)")
        }
        #expect(!Self.matches(both, "Yoru No Uta", by: "Somebody"))
        #expect(!Self.matches("夜の歌", "夜の歌 - English Version"))
        #expect(!Self.matches("夜の歌 - English Version", "夜の歌"))
        #expect(!Self.matches("Hello - Part Two", "Hello"))
        // The marker is on one half only, and still counts for both.
        #expect(!Self.matches("夜の歌 (Night Mix) - Yoru No Uta", "Yoru No Uta"))
    }
}

/// The order other uploads are tried in, and what never stands in for a song.
struct OtherUploadOrderTests {
    private static let album = AlbumRef(id: "MPREb_fixture", title: "Night Explorer")

    private static func song(_ id: String, _ title: String, by: String = "Band", _ duration: Double? = nil, video: Bool = true) -> Song {
        Song(id: id, title: title, artistLine: by, duration: duration, isVideo: video)
    }

    private static func original(_ title: String, _ duration: Double? = 240) -> Song {
        Song(id: "held", title: title, artistLine: "Band", album: album, duration: duration)
    }

    private actor Asked {
        var streams: [String] = [], searches: [String] = []
        func stream(_ id: String) { streams.append(id) }
        func search(_ query: String) { searches.append(query) }
    }

    /// `official` ids are the videos YouTube Music marks so; `lengths` overrides what a stream turns
    /// out to run; `titles` is what its uploader called it; `refused` ids don't play; `byRelease`
    /// videos come up only when the album's `year` is asked for too.
    private static func find(_ original: Song, songs: [Song] = [], videos: [Song] = [], official: Set<String> = [], lengths: [String: Double] = [:],
                             titles: [String: String] = [:], refused: Set<String> = [], songsOnly: Bool = false, asked: Asked = Asked(),
                             year: Int? = nil, byRelease: [Song] = []) async throws -> StandIn? {
        do {
            return try await OtherUpload.find(original: original, songsOnly: songsOnly, year: {
                await asked.search("year")
                return year
            }, search: { query, scope in
                await asked.search("\(scope) \(query)")
                var page = SearchResults.empty
                if scope == .songs { page.songs = songs }
                if scope == .videos { page.videos = videos + (query.contains("2006") ? byRelease : []); page.officialVideos = official }
                return page
            }, stream: { id in
                await asked.stream(id)
                if refused.contains(id) { throw MusicError.unplayable("Members only") }
                let listed = (songs + videos + byRelease).first { $0.id == id }
                return ResolvedStream(videoId: id, url: URL(string: "https://example.test/audio")!, userAgent: "fixture", itag: 140,
                                      duration: lengths[id] ?? listed?.duration, title: titles[id] ?? listed?.title)
            }).standIn
        } catch SoundCloudError.noMatch { return nil }
    }

    @Test func anotherReleaseComesFirstThenAnotherUploadThenTheMusicVideo() async throws {
        let single = Self.song("single", "Night", 241, video: false)
        let fan = Self.song("fan", "Band - Night", by: "Somebody", 243), closer = Self.song("closer", "Band / Night Explorer / Night (Audio)", by: "Someone", 240)
        let video = Self.song("video", "[Official Music Video] Band「Night」", 271)
        let all = [video, fan, closer]
        #expect(try await Self.find(Self.original("Night"), songs: [single], videos: all, official: ["video"]) == StandIn(videoId: "single", kind: .recording, duration: 241))
        #expect(try await Self.find(Self.original("Night"), songs: [single], videos: all, official: ["video"], refused: ["single"])?.videoId == "closer")
        #expect(try await Self.find(Self.original("Night"), videos: all, official: ["video"], refused: ["closer"])?.videoId == "fan")
        let last = try await Self.find(Self.original("Night"), videos: all, official: ["video"], refused: ["closer", "fan"])
        #expect(last == StandIn(videoId: "video", kind: .musicVideo, duration: 271))
        #expect(last?.note == "Playing the music video version")
        // The video of the album's own length is the recording, and the artist's goes before a fan's.
        let whole = Self.song("whole", "Band　Night", 244)
        #expect(try await Self.find(Self.original("Night"), videos: [closer, whole], official: ["whole"]) == StandIn(videoId: "whole", kind: .recording, duration: 244))
        #expect(try await Self.find(Self.original("Night"), songs: [single], videos: all, refused: ["single"], songsOnly: true) == nil)
    }

    @Test func onlyTheArtistsOfficialVideoMayRunLongerOrShorter() async throws {
        let title = "[Official Music Video] Band「Night」"
        #expect(try await Self.find(Self.original("Night"), videos: [Self.song("fan", "Band - Night", by: "Somebody", 271)]) == nil)
        #expect(try await Self.find(Self.original("Night"), videos: [Self.song("cover", "Band「Night」", by: "Others", 271)], official: ["cover"]) == nil)
        #expect(try await Self.find(Self.original("Night"), songs: [Self.song("tribute", "Night - Band", by: "Music Box Players", 240, video: false)]) == nil)
        #expect(try await Self.find(Self.original("Night"), videos: [Self.song("short", title, 131)], official: ["short"]) == nil)
        #expect(try await Self.find(Self.original("Night"), videos: [Self.song("medley", title, 700)], official: ["medley"]) == nil)
        // The length search leaves out is checked on the stream.
        #expect(try await Self.find(Self.original("Night"), videos: [Self.song("unknown", title)], official: ["unknown"], lengths: ["unknown": 100]) == nil)
        for wrong in ["[Official Music Video] Band「Night」（short ver.）", "Band「Night」 from LIVE Blu-ray/DVD", "Band「Night」Dance Practice Video", "Band「Night」MVメイキング",
                      "#16 Band【Night】\"ダンスレッスン\" LIVE MC【練習用】", "Band \"Night\" Teaser", "Band「Night」(Remix)", "Band「Night」Instrumental", "Band「Night Two」", "Band LIVE 2021 [Night]"] {
            #expect(try await Self.find(Self.original("Night"), videos: [Self.song("wrong", wrong, 260)], official: ["wrong"]) == nil, "\(wrong)")
        }
        // Search can show the song's name for a video whose own title says otherwise.
        #expect(try await Self.find(Self.original("Night"), videos: [Self.song("v", "Night", 260)], official: ["v"], titles: ["v": "Band - Night (Live)"]) == nil)
    }

    @Test func anAlbumsOwnMixIsFoundUnderItsNamesAndElseTheSingleOrVideoPlays() async throws {
        let mix = Self.original("Night (Night Explorer-mix)", 233)
        let single = Self.song("single", "Night", 258, video: false), video = Self.song("video", "[Official Music Video] Band 「Night」", 278)
        for name in ["Band - NIGHT EXPLORER - Night (Album-mix)", "Band - Night (Album Mix)", "Band / Night Explorer / Night (Audio)", "Band - Night (Night Explorer-mix)"] {
            #expect(try await Self.find(mix, songs: [single], videos: [Self.song("mix", name, by: "Somebody", 236)])?.videoId == "mix", "\(name)")
        }
        let other = try await Self.find(mix, songs: [single], videos: [video], official: ["video"])
        #expect(other == StandIn(videoId: "single", kind: .otherMix, duration: 258))
        #expect(other?.note == "Playing the single version")
        #expect(try await Self.find(mix, songs: [single], videos: [video], official: ["video"], refused: ["single"])?.kind == .musicVideo)
        for wrong in ["Night (Remix)", "Night (Extended Mix)", "Night (Somebody mix)", "Night (Live)"] {
            #expect(try await Self.find(mix, songs: [Self.song("wrong", wrong, 236, video: false)]) == nil, "\(wrong)")
        }
        // The album version itself is not replaced by somebody's mix, or by a song of another length.
        #expect(try await Self.find(Self.original("Night"), songs: [Self.song("mix", "Night (Album-mix)", 240, video: false), Self.song("radio", "Night", 200, video: false)]) == nil)
    }

    @Test func uploadsAreReadUnderTheNamesPeopleGiveThem() async throws {
        for name in ["Band / Night Explorer / Night (Audio)", "Band - Night HD (Night Explorer Album)", "Band : night", "Night - Band", "Night / Band", "Band／Night"] {
            #expect(try await Self.find(Self.original("Night"), videos: [Self.song("v", name, by: "Somebody", 240)])?.videoId == "v", "\(name)")
        }
        let both = Self.original("宝石の夜 - Housekino Yoru")
        for name in ["Band 「宝石の夜」(Houseki no Yoru)", "Band - Houseki no Yoru", "Band - Housekino Yoru (宝石の夜)", "宝石の夜 / Band"] {
            #expect(try await Self.find(both, videos: [Self.song("v", name, by: "Somebody", 240)])?.videoId == "v", "\(name)")
        }
        for name in ["Band 「宝石の夜」(Orchestra)", "Band - 宝石の夜 (Night)", "宝石の夜 / Band 弾き語り", "【カラオケ】宝石の夜/Band", "Band - 宝石の夜 ピアノ"] {
            #expect(try await Self.find(both, videos: [Self.song("v", name, by: "Somebody", 240)]) == nil, "\(name)")
        }
    }

    /// Taken from Perfume's uploads, whose audio was compared: the closest length was the wrong
    /// recording twice, and a fan's "MV" was a concert.
    @Test func anUploadFiledUnderTheAlbumIsTrustedMostAndAFansMusicVideoLeast() async throws {
        let filed = Self.song("filed", "Band - NIGHT EXPLORER - Night", by: "A", 246), plain = Self.song("plain", "Band - Night", by: "B", 242)
        let closest = Self.song("closest", "Band - Night", by: "C", 240), noted = Self.song("noted", "(한글자막/日本語字幕/English) Band - Night", by: "D", 240)
        let spaced = Self.song("spaced", "Band Night", by: "E", 240), clip = Self.song("clip", "[MV] Band「Night」", by: "F", 240)
        let all = [clip, spaced, noted, plain, closest, filed]
        var refused: Set<String> = []
        for next in ["filed", "plain", "closest", "spaced", "noted", "clip"] {
            let found = try await Self.find(Self.original("Night"), videos: all, refused: refused)
            #expect(found?.videoId == next)
            #expect(found?.kind == (next == "clip" ? .musicVideo : .recording))
            refused.insert(next)
        }
        // One that misses seconds waits for the rest, but is better than nothing.
        let short = Self.song("short", "Band - Night", by: "G", 235.5)
        #expect(try await Self.find(Self.original("Night"), videos: [short, spaced])?.videoId == "spaced")
        #expect(try await Self.find(Self.original("Night"), videos: [short])?.videoId == "short")
        // The other cuts have to run as long as the song, give or take a few seconds of end card.
        for length in [230.0, 250] { #expect(try await Self.find(Self.original("Night"), videos: [Self.song("v", "[MV] Band「Night」", by: "F", length)]) == nil) }
        #expect(try await Self.find(Self.original("Night", 80), videos: [Self.song("v", "Band - Night", by: "A", 86)])?.videoId == "v")
        #expect(try await Self.find(Self.original("Night", 80), videos: [Self.song("v", "Band - Night", by: "A", 74)]) == nil)
        for wrong in ["(1080p Live, Subtitled) Band - Night", "Band Night 弾いてみた", "Band Night 2", "Bandit Night"] {
            #expect(try await Self.find(Self.original("Night"), videos: [Self.song("v", wrong, by: "A", 240)]) == nil, "\(wrong)")
        }
    }

    /// "Sweet Donuts スウィートドーナッツ 2003 (Complete Best)", by a fan channel named after the artist.
    @Test func aTitleInBothScriptsWithItsReleaseIsTheSong() async throws {
        let original = Self.original("夜の歌 - Yoru No Uta")
        let filed = Self.song("filed", "Yoru No Uta 夜の歌 2003 (Night Explorer)", by: "BAND Latino", 240)
        let single = Self.song("single", "Yoru No Uta 夜の歌 2003 (Music Single)", by: "BAND Latino", 240)
        let plain = Self.song("plain", "Band - Yoru No Uta", by: "A", 240)
        #expect(try await Self.find(original, videos: [plain, single, filed])?.videoId == "filed")
        #expect(try await Self.find(original, videos: [single])?.videoId == "single")
        for (wrong, by) in [("Yoru No Uta 夜の歌 2003 (Live Concert)", "BAND Latino"), ("Yoru No Uta 夜の歌 (DVD-Audio) 2007", "BAND Latino"), ("Yoru No Uta 夜の歌 2003 (Instrumental)", "BAND Latino"),
                            ("Yoru No Uta 夜の歌 2003 (Another Album)", "BAND Latino"), ("Yoru No Uta 2003 (Music Single)", "BAND Latino"), ("Yoru No Uta 夜の歌 2003 (Music Single)", "Somebody"),
                            ("Yoru No Uta 朝の歌 2003 (Music Single)", "BAND Latino")] {
            #expect(try await Self.find(original, videos: [Self.song("v", wrong, by: by, 240)]) == nil, "\(wrong) by \(by)")
        }
    }

    @Test func aLongerArtistNameIsAnotherArtist() async throws {
        for by in ["Band Genius", "Little Band"] { #expect(try await Self.find(Self.original("Night"), songs: [Self.song("v", "Night", by: by, 240, video: false)]) == nil, "\(by)") }
        for by in ["Band & Friend", "Band", "Band Official"] { #expect(try await Self.find(Self.original("Night"), songs: [Self.song("v", "Night", by: by, 240, video: false)])?.videoId == "v", "\(by)") }
    }

    @Test func theSearchAsksInEachScriptAndEnds() async throws {
        let asked = Asked()
        let refused = (0..<12).map { Self.song("v\($0)", "夜の歌", 240) }
        #expect(try await Self.find(Self.original("夜の歌 (Album-mix) - Yoru No Uta (Album-mix)"), videos: refused, refused: Set(refused.map(\.id)), asked: asked) == nil)
        #expect(await asked.searches == ["songs Band Yoru No Uta", "songs Band 夜の歌", "videos Band Yoru No Uta (Album-mix)", "videos Band Yoru No Uta", "videos Band 夜の歌", "all Band Yoru No Uta", "year"])
        #expect(await asked.streams.count <= 10)
    }

    /// Perfume's "Perfume" on "Perfume -Complete Best-": the plain searches bring fragrance reviews
    /// and concerts, and a concert's track 12 that is the wrong recording under the right name.
    @Test func aSongNamedAfterItsArtistIsFoundByItsRelease() async throws {
        let original = Song(id: "held", title: "Perfume", artistLine: "Perfume", album: AlbumRef(id: "MPREb_fixture", title: "Perfume -Complete Best-"), duration: 316)
        let concerts = [Self.song("longer", "Perfume - Perfume", by: "kscj1126", 425), Self.song("live", "Perfume - Perfume (1080p Live, Subtitled, 2014)", by: "prfm-uk", 316),
                        Self.song("track", "12  Perfume パフューム", by: "PERFUME Latino", 321), Self.song("other", "Perfume", by: "sombr", 316),
                        Self.song("cover", "Somebody - Perfume", by: "Somebody", 316), Self.song("review", "TOP 5 Fragrances! #perfume", by: "Reviews", 316)]
        let filed = [Self.song("concert", "Perfume ｢Perfume｣ 2006 (Live Concert)", by: "PERFUME Latino", 316), Self.song("karaoke", "Perfume ｢Perfume｣ 2006 (Instrumental)", by: "PERFUME Latino", 316),
                     Self.song("single", "Perfume ｢Perfume｣ 2006 (Music Single)", by: "PERFUME Latino", 315), Self.song("album", "Perfume ｢Perfume｣ 2006 (Complete Album)", by: "PERFUME Latino", 316)]
        let asked = Asked()
        #expect(try await Self.find(original, videos: concerts, asked: asked, year: 2006, byRelease: filed)?.videoId == "album")
        #expect(await asked.searches == ["songs Perfume Perfume", "videos Perfume Perfume", "all Perfume Perfume", "year", "videos Perfume Perfume 2006 Complete Best"])
        #expect(try await Self.find(original, videos: concerts, year: 2006, byRelease: Array(filed.prefix(2))) == nil)
        #expect(try await Self.find(original, videos: concerts, year: nil, byRelease: filed) == nil)
        // The same goes for a song that has only one name to give twice.
        #expect(try await Self.find(Self.original("Night2"), videos: [Self.song("v", "Night2 ｢Night2｣ 2006 (Complete Album)", by: "BAND Latino", 240)])?.videoId == "v")
        for (wrong, by) in [("Night2 ｢Night2｣ 2006 (Complete Album)", "Somebody"), ("Night2 ｢Day｣ 2006 (Complete Album)", "BAND Latino"), ("Night2 2006 (Complete Album)", "BAND Latino")] {
            #expect(try await Self.find(Self.original("Night2"), videos: [Self.song("v", wrong, by: by, 240)]) == nil, "\(wrong) by \(by)")
        }
    }

    /// Two more requests are for a song that would otherwise be skipped or play in another version.
    @Test func theReleaseIsAskedForOnlyWhenNothingElseIsFound() async throws {
        let asked = Asked()
        let fan = Self.song("fan", "Band - Night", by: "Somebody", 240), video = Self.song("video", "[Official Music Video] Band「Night」", 271)
        #expect(try await Self.find(Self.original("Night"), videos: [fan], asked: asked, year: 2006)?.videoId == "fan")
        #expect(await !asked.searches.contains("year"))
        #expect(try await Self.find(Self.original("Night"), videos: [video], official: ["video"], year: 2006, byRelease: [fan]) == StandIn(videoId: "fan", kind: .recording, duration: 240))
        #expect(try await Self.find(Self.original("Night"), songs: [Self.song("day", "Day", 240, video: false)], songsOnly: true, asked: asked, year: 2006, byRelease: [fan]) == nil)
        #expect(await !asked.searches.contains("year"))
        // A lost connection on the way is no answer.
        await #expect(throws: MusicError.network) {
            _ = try await OtherUpload.find(original: Self.original("Night"), year: { throw MusicError.network }, search: { _, _ in .empty }, stream: { _ in throw MusicError.unplayable(nil) })
        }
    }
}

/// Lyrics services as a fixture: word timings for whatever is asked, and lines timed for the length asked.
private final class StandInLyricsProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!, length = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "duration" }?.value
        let timed = request.value(forHTTPHeaderField: "X-Timed")
        var body = "{}"
        if url.host?.contains("boidu") == true { body = #"{"lrc":"[00:10.00]first\n[00:20.00]second"}"# }
        if url.path == "/api/get", length == timed { body = #"{"syncedLyrics":"[00:31.00]first\n[00:41.00]second"}"# }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

struct StandInLyricsTests {
    private static func lyrics(_ standIn: StandIn?, timedFor length: String = "none") async -> Lyrics? {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StandInLyricsProtocol.self]
        config.httpAdditionalHeaders = ["X-Timed": length]
        let client = LyricsClient(session: URLSession(configuration: config)) { _ in standIn }
        return await client.lyrics(for: Song(id: "held-\(UUID())", title: "Night", artistLine: "Band", duration: 240), sources: [.betterLyrics, .lrclib])
    }

    private static func firstLine(_ lyrics: Lyrics?) -> Double? { if case .synced(let lines) = lyrics { lines.first?.time } else { nil } }

    @Test func timingsFollowWhatPlays() async {
        #expect(Self.firstLine(await Self.lyrics(nil)) == 10)
        #expect(Self.firstLine(await Self.lyrics(StandIn(videoId: "a", kind: .recording, duration: 241))) == 10)
        // The music video has its own opening: the album's timings would run ahead of it.
        let video = StandIn(videoId: "b", kind: .musicVideo, duration: 271)
        #expect(await Self.lyrics(video) == .plain("first\nsecond"))
        #expect(Self.firstLine(await Self.lyrics(video, timedFor: "271")) == 31)
    }
}

struct StandInsTests {
    private static func suite() -> String { "koda.stand-ins-\(UUID())" }

    @Test func whatWasFoundIsKeptBetweenLaunchesAndRunsOut() {
        let suite = Self.suite()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let now = Date(), found = StandIn(videoId: "other", kind: .musicVideo, duration: 271)
        let first = StandIns(suite: suite)
        first.set(.found(found), for: "song", now: now)
        first.set(.nothing, for: "gone", now: now)
        first.set(.artistUpload(250), for: "elsewhere", now: now)
        let next = StandIns(suite: suite)
        #expect(next.standIn(for: "song") == found)
        #expect(next.answer(for: "gone") == .nothing)
        #expect(next.answer(for: "elsewhere") == .artistUpload(250))
        #expect(next.answer(for: "gone", now: now + StandIns.nothingLasts + 1) == nil)
        #expect(next.answer(for: "song", now: now + StandIns.nothingLasts + 1) == .found(found))
        #expect(next.answer(for: "song", now: now + StandIns.foundLasts + 1) == nil)
        next.set(nil, for: "song")
        #expect(StandIns(suite: suite).answer(for: "song") == nil)
    }

    /// Build 162 remembered that Perfume's "Perfume" is nowhere, which a better search found.
    @Test func aMissByAnOlderSearchIsLookedForAgain() throws {
        let suite = Self.suite(), defaults = try #require(UserDefaults(suiteName: suite))
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let found = StandIn(videoId: "other", kind: .recording, duration: 271)
        let kept = StandIns(suite: suite)
        kept.set(.found(found), for: "song")
        kept.set(.nothing, for: "gone")
        var saved = try #require(try JSONSerialization.jsonObject(with: defaults.data(forKey: "koda.standIns")!) as? [String: [String: Any]])
        for id in saved.keys { saved[id]?["search"] = nil }
        defaults.set(try JSONSerialization.data(withJSONObject: saved), forKey: "koda.standIns")
        let next = StandIns(suite: suite)
        #expect(next.answer(for: "song") == .found(found))
        #expect(next.answer(for: "gone") == nil)
    }

    @Test func onlySoManyAreKept() {
        let suite = Self.suite()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let kept = StandIns(suite: suite), start = Date() - 1000
        for n in 0...StandIns.limit { kept.set(.nothing, for: "\(n)", now: start + Double(n)) }
        #expect(kept.answer(for: "0") == nil)
        #expect(kept.answer(for: "1") == .nothing)
        #expect(kept.answer(for: "\(StandIns.limit)") == .nothing)
    }
}

/// Read-only, against today's public catalogue: resolves, plays nothing. KODA_ALBUM picks one album
/// by its name here; the pauses keep a whole run from looking like a scraper.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["KODACLOUD_LIVE"] == "1"))
struct OtherUploadLiveTests {
    private static let albums = [
        "COSMIC EXPLORER": "MPREb_5YFMmrMcS6b", "Future Pop": "MPREb_g77JXej2Dk0", "PLASMA": "MPREb_WWkXWttutUz",
        "Triangle": "MPREb_fQHsKBzfdf6", "JPN": "MPREb_vHr6TIYTsi0", "GAME": "MPREb_boioh32Kc47", "Complete Best": "MPREb_z6bwQGq5G8v",
    ]

    @Test func songsHeldBackFromAlbumsAreFoundElsewhere() async throws {
        let music = YouTubeMusic(defaultsSuite: "koda.otheruploadlive")
        let chosen = ProcessInfo.processInfo.environment["KODA_ALBUM"] ?? "COSMIC EXPLORER"
        let page = try await music.album(try #require(Self.albums[chosen]))
        var held = 0, found = 0
        for song in page.songs {
            try await Task.sleep(for: .seconds(1))
            do { _ = try await music.stream(for: song.id); continue } catch MusicError.unplayable { held += 1 }
            do {
                let other = try await music.otherUpload(of: song, quality: .high)
                found += 1
                print("OTHER UPLOAD: \(song.title) \(song.duration ?? 0) | \(other.standIn.videoId) \(other.standIn.kind) \(other.standIn.duration ?? 0) | \(other.stream.title ?? "")")
            } catch SoundCloudError.noMatch {
                print("OTHER UPLOAD: \(song.title) \(song.duration ?? 0) | none")
            }
        }
        print("OTHER UPLOAD: \(chosen): \(found) of \(held) held back")
        #expect(found * 2 >= held)
    }
}
