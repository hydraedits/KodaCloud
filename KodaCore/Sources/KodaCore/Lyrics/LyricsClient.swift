import Foundation

/// Lyrics from several services at once, keeping the best: word-timed from
/// YouLyPlus or BetterLyrics (Apple Music's timings), else line-timed or plain
/// from LRCLIB.
///
/// The services answer at different speeds and come and go. All of them are
/// asked together; a word-timed answer is taken as soon as every service ranked
/// above it has answered, and otherwise the best answer by the deadline.
public struct LyricsClient: Sendable {
    let session: URLSession
    private static let cache = LyricsCache()
    private static let deadline: Duration = .seconds(9)

    private static let youLyPlusMirrors = [
        "https://lyricsplus.binimum.org/",
        "https://lyricsplus.prjktla.my.id/",
        "https://lyricsplus.prjktla.workers.dev/",
        "https://lyricsplus.atomix.one/",
        "https://lyricsplus-seven.vercel.app/",
    ]

    private static let betterLyricsEndpoints = [
        "https://lyrics-api.boidu.dev/getLyrics",
        "https://lyrics-api.boidu.dev/qq/getLyrics",
        "https://lyrics-api.boidu.dev/kugou/getLyrics",
    ]

    /// What plays in a song's place, when YouTube holds the song back; see `StandIn`.
    private let standIn: (@Sendable (String) async -> StandIn?)?

    public init(session: URLSession = .shared, standIn: (@Sendable (String) async -> StandIn?)? = nil) {
        self.session = session
        self.standIn = standIn
    }

    struct Query: Sendable {
        var title: String
        var artist: String
        var album: String?
        var duration: TimeInterval?
        /// Another version plays, so only timings made for its length fit it.
        var exactLength = false
    }

    /// Lyrics for `song` from the given services, ranked in the order given.
    public func lyrics(for song: Song, sources: [LyricsSource] = LyricsSource.allCases) async -> Lyrics? {
        await document(for: song, sources: sources)?.lyrics
    }

    /// Keep the selected provider's language with its lyrics; heuristics alone can misread refrains.
    public func document(for song: Song, sources: [LyricsSource] = LyricsSource.allCases) async -> LyricsDocument? {
        guard !sources.isEmpty else { return nil }
        let key = song.id + "|" + sources.map(\.rawValue).joined(separator: ",")
        if let cached = await Self.cache[key] { return cached }
        let query = Query(title: song.title, artist: song.artists.first?.name ?? song.artistLine,
                          album: song.album?.title, duration: song.duration)
        guard let standIn else { return await look(query, sources: sources, key: key) }
        // Which recording plays may still be being settled; the usual answer is the song itself.
        async let usual = best(query, sources: sources)
        if let other = await standIn(song.id), let length = other.duration {
            var heard = query
            heard.duration = length
            heard.exactLength = other.kind != .recording
            if heard.exactLength { heard.album = nil }
            let key = key + "|" + other.videoId
            if let cached = await Self.cache[key] { return cached }
            return await look(heard, sources: sources, key: key)
        }
        let found = await usual
        if let found { await Self.cache.store(found, for: key) }
        return found
    }

    private func look(_ query: Query, sources: [LyricsSource], key: String) async -> LyricsDocument? {
        let found = await best(query, sources: sources)
        if let found { await Self.cache.store(found, for: key) }
        return found
    }

    /// Forget lyrics found this session, so the next look asks the services again.
    public func clearCache() async {
        await Self.cache.clear()
    }

    // MARK: Choosing

    private func best(_ query: Query, sources: [LyricsSource]) async -> LyricsDocument? {
        let providers = sources.map { source -> @Sendable () async -> LyricsDocument? in
            switch source {
            // These two don't say what length their timings are for.
            case .youLyPlus: { let found = await youLyPlus(query); return query.exactLength ? found?.untimed : found }
            case .betterLyrics: { let found = await betterLyrics(query); return query.exactLength ? found?.untimed : found }
            case .lrclib: { await lrclib(query) }
            }
        }
        return await withTaskGroup(of: (Int, LyricsDocument?)?.self) { group in
            for (rank, provider) in providers.enumerated() {
                group.addTask { (rank, await provider()) }
            }
            group.addTask {
                try? await Task.sleep(for: Self.deadline)
                return nil
            }
            var answers: [Int: LyricsDocument] = [:]
            var pending = Set(providers.indices)
            while let next = await group.next() {
                // nil is the deadline.
                guard let answer = next else { break }
                let (rank, lyrics) = answer
                pending.remove(rank)
                if let lyrics { answers[rank] = lyrics }
                // Word timing from the best-ranked service still in the running wins outright.
                if let top = answers.filter({ $0.value.lyrics.quality == 2 }).min(by: { $0.key < $1.key }),
                   !pending.contains(where: { $0 < top.key }) {
                    group.cancelAll()
                    return top.value
                }
                if pending.isEmpty { break }
            }
            group.cancelAll()
            return answers.max { a, b in a.value.lyrics.quality != b.value.lyrics.quality ? a.value.lyrics.quality < b.value.lyrics.quality : a.key > b.key }?.value
        }
    }

    // MARK: YouLyPlus

    private func youLyPlus(_ query: Query) async -> LyricsDocument? {
        guard !query.artist.isEmpty else { return nil }
        var parameters = ["title": query.title, "artist": query.artist]
        if let album = query.album, !album.isEmpty { parameters["album"] = album }
        if let duration = query.duration, duration > 0 { parameters["duration"] = String(Int(duration.rounded())) }
        if let found = await race(Self.youLyPlusMirrors.map { $0 + "v2/lyrics/get" }, parameters, decode: { data in
            guard let json = try? JSON(data: data), let lines = Lyrics.parseYouLyPlus(json) else { return nil }
            return LyricsDocument(lyrics: Lyrics.synced(lines).normalized, source: .youLyPlus, languageHint: json["metadata"]["language"].nonEmpty)
        }) {
            return found
        }
        return await race(Self.youLyPlusMirrors.map { $0 + "v1/ttml/get" }, parameters, decode: { data in
            Self.decodeWrapped(data).map { LyricsDocument(lyrics: $0, source: .youLyPlus) }
        })
    }

    /// The first mirror to answer with lyrics; the others are cancelled.
    private func race(_ urls: [String], _ parameters: [String: String], decode: @escaping @Sendable (Data) -> LyricsDocument?) async -> LyricsDocument? {
        await withTaskGroup(of: LyricsDocument?.self) { group in
            for url in urls {
                group.addTask {
                    guard let data = await fetch(url, parameters) else { return nil }
                    return decode(data)
                }
            }
            for await result in group {
                if let result {
                    group.cancelAll()
                    return result
                }
            }
            return nil
        }
    }

    // MARK: BetterLyrics

    private func betterLyrics(_ query: Query) async -> LyricsDocument? {
        guard !query.artist.isEmpty else { return nil }
        var parameters = ["s": query.title, "a": query.artist]
        if let album = query.album, !album.isEmpty { parameters["al"] = album }
        if let duration = query.duration, duration > 0 { parameters["d"] = String(Int(duration.rounded())) }
        for endpoint in Self.betterLyricsEndpoints {
            if Task.isCancelled { return nil }
            if let data = await fetch(endpoint, parameters), let found = Self.decodeWrapped(data) { return LyricsDocument(lyrics: found, source: .betterLyrics) }
        }
        return nil
    }

    /// TTML or LRC as the body, or inside a JSON object under a key such as `ttml` or `lyrics`.
    static func decodeWrapped(_ data: Data) -> Lyrics? {
        guard let body = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        if body.hasPrefix("<") { return Lyrics.parseAny(body) }
        guard let json = try? JSON(data: data) else { return nil }
        for key in ["ttml", "lyrics", "lrc", "content", "text"] {
            if let text = json[key].nonEmpty, let lyrics = Lyrics.parseAny(text) { return lyrics }
        }
        return nil
    }

    // MARK: LRCLIB

    private func lrclib(_ query: Query) async -> LyricsDocument? {
        var exact = ["artist_name": query.artist, "track_name": query.title]
        if let album = query.album { exact["album_name"] = album }
        if let duration = query.duration { exact["duration"] = String(Int(duration.rounded())) }
        if let data = await fetch("https://lrclib.net/api/get", exact), let json = try? JSON(data: data), json.isObject,
           let found = Self.lrclibLyrics(from: json) {
            return LyricsDocument(lyrics: found, source: .lrclib)
        }
        guard let data = await fetch("https://lrclib.net/api/search", ["artist_name": query.artist, "track_name": query.title]),
              let json = try? JSON(data: data) else { return nil }
        // A different cut of the song (live, extended) is timed for a different recording.
        let candidates = json.array.filter { item in
            guard let duration = query.duration, let other = item["duration"].double else { return true }
            return abs(other - duration) <= (query.exactLength ? 2 : 10)
        }
        let best = candidates.first { $0["syncedLyrics"].nonEmpty != nil } ?? candidates.first
        return best.flatMap(Self.lrclibLyrics(from:)).map { LyricsDocument(lyrics: $0, source: .lrclib) }
    }

    static func lrclibLyrics(from item: JSON) -> Lyrics? {
        if let synced = item["syncedLyrics"].nonEmpty {
            let lines = Lyrics.parseLRC(synced)
            if !lines.isEmpty { return .synced(lines).normalized }
        }
        if let plain = item["plainLyrics"].nonEmpty { return .plain(plain) }
        return nil
    }

    // MARK: Network

    private func fetch(_ url: String, _ parameters: [String: String]) async -> Data? {
        guard var components = URLComponents(string: url) else { return nil }
        components.queryItems = parameters.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        request.setValue("Koda iOS (https://github.com/Ivorisnoob/Koda-iOS)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json, application/xml, text/plain, */*", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await session.data(for: request),
              let status = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status), !data.isEmpty else { return nil }
        return data
    }
}

/// Metadata belongs to the winning provider response, including after a cache hit.
public struct LyricsDocument: Sendable, Equatable {
    public let lyrics: Lyrics
    public let source: LyricsSource
    public let languageHint: String?

    public init(lyrics: Lyrics, source: LyricsSource, languageHint: String? = nil) {
        self.lyrics = lyrics
        self.source = source
        self.languageHint = languageHint
    }

    /// The words alone.
    var untimed: LyricsDocument {
        guard case .synced(let lines) = lyrics else { return self }
        return LyricsDocument(lyrics: .plain(lines.map(\.text).joined(separator: "\n")), source: source, languageHint: languageHint)
    }
}

/// Lyrics already found this session, so reopening the panel or replaying a song is instant.
private actor LyricsCache {
    private var entries: [String: LyricsDocument] = [:]
    private var order: [String] = []

    subscript(id: String) -> LyricsDocument? { entries[id] }

    func clear() {
        entries = [:]
        order = []
    }

    func store(_ lyrics: LyricsDocument, for id: String) {
        if entries[id] == nil { order.append(id) }
        entries[id] = lyrics
        if order.count > 60 { entries[order.removeFirst()] = nil }
    }
}

/// A service lyrics can come from.
public enum LyricsSource: String, CaseIterable, Codable, Sendable, Identifiable {
    case youLyPlus, betterLyrics, lrclib

    public var id: Self { self }

    public var title: String {
        switch self {
        case .youLyPlus: "YouLyPlus"
        case .betterLyrics: "BetterLyrics"
        case .lrclib: "LRCLIB"
        }
    }

    /// What the listener gets from it.
    public var detail: String {
        switch self {
        case .youLyPlus: "Word-by-word, with duets and backing vocals"
        case .betterLyrics: "Word-by-word, from several catalogues"
        case .lrclib: "Line-by-line and plain lyrics, community-made"
        }
    }
}
