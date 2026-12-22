import Foundation

public struct ResolvedStream: Sendable, Equatable {
    public var videoId: String
    public var url: URL
    /// The User-Agent of the client that resolved the URL; googlevideo binds a URL to its client.
    public var userAgent: String
    public var itag: Int
    public var contentLength: Int64?
    public var duration: TimeInterval?
    /// How far the track sits above YouTube's -14 LUFS target, when the format says.
    public var loudnessDb: Double?
    /// When googlevideo stops honouring the URL (its `expire` parameter).
    public var expiresAt: Date?
    /// The lighter format Data Saver picked: never kept as the song's file, which should be the best one.
    public var isDataSaver = false
    /// HLS is handed directly to AVFoundation, never to the progressive file cache.
    public var isHLS = false
    /// Served to the signed-in account alone, so never kept as a file other profiles could play.
    public var requiresAccount = false
    /// Per-playback, in-memory playlist. Never stored in the resolver cache.
    var indexedPlaylist: String? = nil

    func isFresh(at now: Date = Date()) -> Bool {
        guard let expiresAt else { return true }
        return expiresAt.timeIntervalSince(now) > 10 * 60
    }
}

/// How much audio to stream: YouTube's 128 kbps AAC, or its 48 kbps HE-AAC for metered networks.
public enum StreamQuality: String, CaseIterable, Sendable {
    case high, dataSaver
}

/// Turns a video id into a playable AAC URL.
///
/// One visionOS `/player` call under Koda's visitorData. Two refusals look
/// alike from here and need the same answer, one replacement of the token:
/// `/player` saying LOGIN_REQUIRED, and googlevideo serving the opening of the
/// file then 403 past it, which a single last-byte request catches before the
/// player is handed a URL that would stall a minute in. A replacement that is
/// refused too means the verdict is on the network, so it is not repeated.
actor StreamResolver {
    private let api: InnerTube
    private var session: URLSession { api.session }
    private let identity: VisitorIdentity
    private let script: PlayerScript
    /// Both formats come from one `/player` answer, so both are kept and either is served.
    private struct Choices {
        var best: ResolvedStream
        var light: ResolvedStream

        func pick(_ quality: StreamQuality) -> ResolvedStream { quality == .high ? best : light }
    }

    private var cache: [String: Choices] = [:]
    private var inFlight: [String: Task<Choices, Error>] = [:]
    private var videoCache: [String: VideoStream] = [:]
    private var downloadCache: [String: VideoDownloadOptions] = [:]

    init(api: InnerTube, identity: VisitorIdentity) {
        self.api = api
        self.identity = identity
        script = PlayerScript(session: api.session)
    }

    func resolve(_ videoId: String, quality: StreamQuality = .high) async throws -> ResolvedStream {
        if let cached = cache[videoId], cached.best.isFresh() { return cached.pick(quality) }
        if let running = inFlight[videoId] { return try await running.value.pick(quality) }
        let task = Task { try await self.fetch(videoId) }
        inFlight[videoId] = task
        defer { inFlight[videoId] = nil }
        let choices: Choices
        do { choices = try await task.value }
        catch MusicError.ageRestricted(let length) { return try await accountStream(videoId, quality: quality, length: length) }
        cache[videoId] = choices
        if cache.count > 200 { cache = cache.filter { $0.value.best.isFresh() } }
        return choices.pick(quality)
    }

    // MARK: Age-restricted

    /// An age-restricted song as the signed-in account gets it on YouTube Music. Asked for each
    /// time rather than cached, so another profile is never handed it. Anything short of a
    /// working link leaves the song age-restricted, for the player to find elsewhere.
    private func accountStream(_ videoId: String, quality: StreamQuality, length: TimeInterval?) async throws -> ResolvedStream {
        do {
            let scope = await api.accounts.cacheScope
            let root = try await accountAnswer(videoId)
            guard let format = Self.audioFormat(root, quality: quality, scrambled: true) else { throw MusicError.unplayable(nil) }
            var stream = Self.stream(format, url: try await script.link(for: format), root: root, videoId: videoId, quality: quality, userAgent: Clients.browserUserAgent)
            stream.requiresAccount = true
            guard await api.accounts.cacheScope == scope, await servesLastByte(stream) != false else { throw MusicError.unplayable(nil) }
            return stream
        } catch {
            try Task.checkCancellation()
            throw MusicError.ageRestricted(length)
        }
    }

    /// Its picture and sound in one 360p file: the account's sharper pictures come apart from their
    /// sound, which AVPlayer can't join.
    private func accountVideo(_ videoId: String, length: TimeInterval?) async throws -> VideoStream {
        do {
            let scope = await api.accounts.cacheScope
            let root = try await accountAnswer(videoId)
            guard let format = root["streamingData"]["formats"].array.first(where: { ($0["mimeType"].string ?? "").hasPrefix("video/mp4") }) else { throw MusicError.unplayable(nil) }
            var video = VideoStream(videoId: videoId, url: try await script.link(for: format), isLive: false,
                                    expiresAt: root["streamingData"]["expiresInSeconds"].double.map { Date().addingTimeInterval($0) })
            video.storyboard = root["storyboards"]["playerStoryboardSpecRenderer"]["spec"].string.flatMap(VideoStoryboard.init(spec:))
            guard await api.accounts.cacheScope == scope else { throw MusicError.unplayable(nil) }
            return video
        } catch {
            try Task.checkCancellation()
            throw MusicError.ageRestricted(length)
        }
    }

    private func accountAnswer(_ videoId: String) async throws -> JSON {
        guard await api.accounts.ticket()?.cookies.sapisid != nil else { throw MusicError.signedOut }
        let root = try await api.accountPlayer(videoId, timestamp: try await script.timestamp())
        guard root["playabilityStatus"]["status"].string == "OK", root["videoDetails"]["videoId"].string == videoId else { throw MusicError.unplayable(nil) }
        return root
    }

    // MARK: Video

    /// A video's HLS manifest, from the same `/player` call: under the same bot check, so the same
    /// one replacement of a refused token. Cached until shortly before googlevideo stops honouring it.
    func resolveVideo(_ videoId: String) async throws -> VideoStream {
        if let cached = videoCache[videoId], cached.isFresh() { return cached }
        guard let token = await identity.current() else { throw MusicError.network }
        var stream: VideoStream?
        do { stream = try await videoAttempt(videoId, token: token) }
        catch MusicError.ageRestricted(let length) { return try await accountVideo(videoId, length: length) }
        if stream == nil {
            guard let fresh = await identity.replace(token), fresh != token else { throw MusicError.botCheck }
            stream = try await videoAttempt(videoId, token: fresh)
        }
        guard var stream else { throw MusicError.botCheck }
        // The manifest is a few KB; reading it names the qualities on offer.
        if let (data, response) = try? await session.data(from: stream.url), (response as? HTTPURLResponse)?.statusCode == 200 {
            stream.qualities = VideoStream.qualities(inMaster: String(decoding: data, as: UTF8.self))
        }
        videoCache[videoId] = stream
        if videoCache.count > 100 { videoCache = videoCache.filter { $0.value.isFresh() } }
        return stream
    }

    /// Nil for the bot check's two signatures: LOGIN_REQUIRED, and OK with nothing to stream.
    private func videoAttempt(_ videoId: String, token: String) async throws -> VideoStream? {
        let root = try await player(videoId, token: token)
        if Self.ageGate(root["playabilityStatus"]) { throw MusicError.ageRestricted(root["videoDetails"]["lengthSeconds"].double) }
        let status = root["playabilityStatus"]["status"].string ?? ""
        if status == "LOGIN_REQUIRED" { return nil }
        if !status.isEmpty, status != "OK" {
            throw MusicError.unplayable(root["playabilityStatus"]["reason"].nonEmpty)
        }
        guard let url = root["streamingData"]["hlsManifestUrl"].string.flatMap(URL.init(string:)) else { return nil }
        let expires = root["streamingData"]["expiresInSeconds"].double.map { Date().addingTimeInterval($0) }
        var stream = VideoStream(videoId: videoId, url: url, isLive: root["videoDetails"]["isLive"].bool ?? false, expiresAt: expires)
        stream.storyboard = root["storyboards"]["playerStoryboardSpecRenderer"]["spec"].string.flatMap(VideoStoryboard.init(spec:))
        return stream
    }

    // MARK: Video downloads

    /// A video's MP4 pictures and AAC soundtracks for a download, from the same `/player` call
    /// under the same bot check. Kept while the URLs have half an hour left, so the download
    /// sheet's answer serves the download it starts.
    func videoDownload(_ videoId: String) async throws -> VideoDownloadOptions {
        if let cached = downloadCache[videoId], cached.isFresh() { return cached }
        guard let token = await identity.current() else { throw MusicError.network }
        var options = try await downloadAttempt(videoId, token: token)
        if options == nil {
            guard let fresh = await identity.replace(token), fresh != token else { throw MusicError.botCheck }
            options = try await downloadAttempt(videoId, token: fresh)
        }
        guard let options else { throw MusicError.botCheck }
        downloadCache[videoId] = options
        if downloadCache.count > 50 { downloadCache = downloadCache.filter { $0.value.isFresh() } }
        return options
    }

    /// Nil for the bot check's two signatures, as for the stream.
    private func downloadAttempt(_ videoId: String, token: String) async throws -> VideoDownloadOptions? {
        let root = try await player(videoId, token: token)
        if Self.ageGate(root["playabilityStatus"]) { throw MusicError.ageRestricted(root["videoDetails"]["lengthSeconds"].double) }
        let status = root["playabilityStatus"]["status"].string ?? ""
        if status == "LOGIN_REQUIRED" { return nil }
        if !status.isEmpty, status != "OK" {
            throw MusicError.unplayable(root["playabilityStatus"]["reason"].nonEmpty)
        }
        guard root["streamingData"].exists else { return nil }
        if root["videoDetails"]["isLive"].bool == true { throw MusicError.unplayable("A live stream can't be downloaded.") }
        let options = VideoDownloadOptions(player: root, videoId: videoId)
        guard !options.qualities.isEmpty, !options.audioTracks.isEmpty else {
            throw MusicError.unplayable("YouTube offers no download of this video.")
        }
        return options
    }

    func invalidate(_ videoId: String, refusedIdentity: Bool) async {
        cache[videoId] = nil
        downloadCache[videoId] = nil
        if refusedIdentity, let token = await identity.cached {
            _ = await identity.replace(token)
        }
    }

    private func fetch(_ videoId: String) async throws -> Choices {
        guard let token = await identity.current() else { throw MusicError.network }
        switch try await attempt(videoId, token: token) {
        case .stream(let stream):
            return stream
        case .refused:
            guard let fresh = await identity.replace(token), fresh != token else { throw MusicError.botCheck }
            switch try await attempt(videoId, token: fresh) {
            case .stream(let stream): return stream
            case .refused: throw MusicError.botCheck
            }
        }
    }

    private enum Attempt {
        case stream(Choices)
        case refused
    }

    private func attempt(_ videoId: String, token: String) async throws -> Attempt {
        let root = try await player(videoId, token: token)
        if Self.ageGate(root["playabilityStatus"]) { throw MusicError.ageRestricted(root["videoDetails"]["lengthSeconds"].double) }
        let status = root["playabilityStatus"]["status"].string ?? ""
        if status == "LOGIN_REQUIRED" { return .refused }
        if !status.isEmpty, status != "OK" {
            throw MusicError.unplayable(root["playabilityStatus"]["reason"].nonEmpty)
        }
        // OK without streamingData is the bot check's other signature.
        guard root["streamingData"].exists else { return .refused }
        guard let stream = Self.pickAudio(root, videoId: videoId) else {
            throw MusicError.unplayable("No playable audio")
        }
        let choices = Choices(best: stream, light: Self.pickAudio(root, videoId: videoId, quality: .dataSaver) ?? stream)
        if await identity.isVetted(token) { return .stream(choices) }
        switch await servesLastByte(stream) {
        case .some(false): return .refused
        case .some(true): await identity.markVetted(token)
        case .none: break
        }
        return .stream(choices)
    }

    /// Checked before LOGIN_REQUIRED is read as the bot check, which shares that status.
    static func ageGate(_ status: JSON) -> Bool {
        let code = status["status"].string
        guard code != "OK" else { return false }
        if code == "AGE_CHECK_REQUIRED" || code == "AGE_VERIFICATION_REQUIRED" ||
            (status["desktopLegacyAgeGateReason"].int ?? 0) > 0 || status["ageGateRenderer"].isObject { return true }
        let reason = (status["reason"].string ?? "").lowercased()
        return ["confirm your age", "verify your age", "age-restricted", "age restricted"].contains(where: reason.contains)
    }

    private func player(_ videoId: String, token: String) async throws -> JSON {
        var client: [String: Any] = [
            "clientName": Clients.VisionOS.name, "clientVersion": Clients.VisionOS.version,
            "hl": "en", "gl": "US", "utcOffsetMinutes": 0, "visitorData": token,
        ]
        for (k, v) in Clients.VisionOS.fields { client[k] = v }
        let body: [String: Any] = [
            "videoId": videoId,
            "context": ["client": client],
            "contentPlaybackNonce": Self.nonce(16),
            "t": Self.nonce(12),
            "contentCheckOk": true,
            "racyCheckOk": true,
        ]
        var request = URLRequest(url: URL(string: "https://youtubei.googleapis.com/youtubei/v1/player?key=\(Clients.apiKey)&prettyPrint=false")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 10
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(Clients.VisionOS.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("2", forHTTPHeaderField: "X-Goog-Api-Format-Version")
        request.setValue(Clients.VisionOS.id, forHTTPHeaderField: "X-YouTube-Client-Name")
        request.setValue(Clients.VisionOS.version, forHTTPHeaderField: "X-YouTube-Client-Version")
        request.setValue("https://www.youtube.com", forHTTPHeaderField: "Origin")
        request.setValue(token, forHTTPHeaderField: "X-Goog-Visitor-Id")
        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            throw MusicError.network
        }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200, let json = try? JSON(data: data) else { throw MusicError.badResponse(code) }
        return json
    }

    /// The last byte is refused under a walled token and served under a good
    /// one. Nil when the answer would prove nothing: no length, or a clip short
    /// enough to fit inside the window googlevideo serves either way.
    private func servesLastByte(_ stream: ResolvedStream) async -> Bool? {
        guard let length = stream.contentLength, length > 0, (stream.duration ?? 0) >= 120 else { return nil }
        var request = URLRequest(url: stream.url)
        request.timeoutInterval = 6
        request.setValue(stream.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("bytes=\(length - 1)-\(length - 1)", forHTTPHeaderField: "Range")
        guard let (_, response) = try? await session.data(for: request) else { return nil }
        switch (response as? HTTPURLResponse)?.statusCode {
        case 206: return true
        case 403: return false
        default: return nil
        }
    }

    static func pickAudio(_ root: JSON, videoId: String, quality: StreamQuality = .high) -> ResolvedStream? {
        guard let best = audioFormat(root, quality: quality), let url = best["url"].string.flatMap(URL.init(string:)) else { return nil }
        return stream(best, url: url, root: root, videoId: videoId, quality: quality, userAgent: Clients.VisionOS.userAgent)
    }

    /// The best AAC/M4A audio-only format of the original soundtrack, or with Data Saver the
    /// lightest. AVPlayer cannot play the Opus/WebM formats, so they are never candidates.
    private static func audioFormat(_ root: JSON, quality: StreamQuality, scrambled: Bool = false) -> JSON? {
        let formats = root["streamingData"]["adaptiveFormats"].array.filter {
            let mime = $0["mimeType"].string ?? ""
            return mime.hasPrefix("audio/mp4") && ($0["url"].nonEmpty != nil || scrambled && $0["signatureCipher"].nonEmpty != nil)
        }
        // A dubbed video carries several audio tracks; keep the default one.
        let originals = formats.filter { $0["audioTrack"]["audioIsDefault"].bool == true }
        let candidates = originals.isEmpty ? formats.filter { !$0["audioTrack"].exists } : originals
        let pool = candidates.isEmpty ? formats : candidates
        let byBitrate: (JSON, JSON) -> Bool = { ($0["bitrate"].int ?? 0) < ($1["bitrate"].int ?? 0) }
        return quality == .high ? pool.max(by: byBitrate) : pool.min(by: byBitrate)
    }

    private static func stream(_ best: JSON, url: URL, root: JSON, videoId: String, quality: StreamQuality, userAgent: String) -> ResolvedStream {
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let expire = query.first { $0.name == "expire" }?.value.flatMap(Double.init).map(Date.init(timeIntervalSince1970:))
        let durationMs = best["approxDurationMs"].double
        return ResolvedStream(
            videoId: videoId,
            url: url,
            userAgent: userAgent,
            itag: best["itag"].int ?? 0,
            contentLength: best["contentLength"].string.flatMap { Int64($0) },
            duration: durationMs.map { $0 / 1000 } ?? root["videoDetails"]["lengthSeconds"].double,
            loudnessDb: best["loudnessDb"].double,
            expiresAt: expire,
            isDataSaver: quality == .dataSaver)
    }

    private static func nonce(_ length: Int) -> String {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        return String((0..<length).map { _ in alphabet.randomElement()! })
    }
}
