import Foundation

public enum MusicError: Error, Sendable, Equatable {
    /// No connection, a timeout, or a body that could not be read.
    case network
    /// YouTube answered, but not with what was asked for.
    case badResponse(Int)
    /// A verdict on the video itself: removed, private, region-blocked.
    case unplayable(String?)
    /// YouTube wants the viewer's age. Not the bot check: a fresh identity gets the same answer.
    /// Carries the video's length when YouTube gave it, to match the recording elsewhere.
    case ageRestricted(TimeInterval?)
    /// YouTube authorized this recording but supplied no usable audio for this device.
    case accountAudioUnavailable(TimeInterval?)
    /// The bot check refused even a fresh identity; another one will not help right now.
    case botCheck
    /// An account call with no session, or one YouTube answered as signed out.
    case signedOut
    /// HTTP 429: YouTube wants this device to slow down. Only work nobody asked for
    /// should stand down; a listener's own request still goes when they make it.
    case rateLimited
}

/// InnerTube calls: WEB_REMIX on music.youtube.com, and WEB on www.youtube.com for video.
struct InnerTube: Sendable {
    let session: URLSession
    let identity: VisitorIdentity
    let accounts: AccountSessions

    /// Whether a call carries the active account: public pages are signed when there is
    /// one (Home is then the account's), account pages and writes need one.
    enum Signing {
        case anonymous, ifSignedIn, required
    }

    /// The web client a call speaks as, and the site it goes to.
    struct Site: Sendable {
        let origin: String
        let clientName: String
        let clientId: String
        let version: String

        static let music = Site(origin: SAPISIDHash.musicOrigin, clientName: "WEB_REMIX", clientId: "67", version: Clients.webRemixVersion)
        static let web = Site(origin: "https://www.youtube.com", clientName: "WEB", clientId: "1", version: Clients.webVersion)
    }

    /// `quiet` is for work nobody is waiting on: it gives way to everything else, and isn't sent
    /// at all in Low Data Mode.
    func music(_ endpoint: String, _ payload: [String: Any], signing: Signing = .ifSignedIn, quiet: Bool = false) async throws -> JSON {
        try await call(.music, endpoint, payload, signing: signing, quiet: quiet)
    }

    /// A WEB call on www.youtube.com: video feeds, search, watch pages and channels. Signed in, it
    /// carries the account (and is signed for www.youtube.com), so Home is the account's own.
    func web(_ endpoint: String, _ payload: [String: Any], signing: Signing = .ifSignedIn) async throws -> JSON {
        try await call(.web, endpoint, payload, signing: signing)
    }

    /// The active account's own answer for an age-restricted song, with the site's "I understand and
    /// wish to proceed". Whether the account is old enough stays YouTube's decision.
    func accountPlayer(_ videoId: String, timestamp: Int) async throws -> JSON {
        var payload = HistoryPing.playerPayload(videoId: videoId, cpn: HistoryPing.cpn(), signatureTimestamp: timestamp)
        payload["contentCheckOk"] = true
        payload["racyCheckOk"] = true
        return try await call(.music, "player", payload, signing: .required)
    }

    private func call(_ site: Site, _ endpoint: String, _ payload: [String: Any], signing: Signing, quiet: Bool = false) async throws -> JSON {
        let ticket: AccountTicket?
        if signing == .anonymous { ticket = nil } else { ticket = await accounts.ticket() }
        if signing == .required, ticket?.cookies.sapisid == nil { throw MusicError.signedOut }
        var visitor = await identity.cached
        if visitor == nil { visitor = await identity.current() }
        var client: [String: Any] = ["clientName": site.clientName, "clientVersion": site.version, "hl": "en", "gl": "US"]
        if let visitor { client["visitorData"] = visitor }
        var body = payload
        var context: [String: Any] = ["client": client]
        if let page = ticket?.selection?.pageID { context["user"] = ["onBehalfOfUser": page] }
        body["context"] = context

        var request = URLRequest(url: URL(string: "\(site.origin)/youtubei/v1/\(endpoint)?prettyPrint=false")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        if quiet {
            request.networkServiceType = .background
            request.allowsConstrainedNetworkAccess = false
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(Clients.browserUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(site.origin, forHTTPHeaderField: "Origin")
        request.setValue(site.clientId, forHTTPHeaderField: "X-YouTube-Client-Name")
        request.setValue(site.version, forHTTPHeaderField: "X-YouTube-Client-Version")
        if let visitor { request.setValue(visitor, forHTTPHeaderField: "X-Goog-Visitor-Id") }
        if let ticket {
            for (field, value) in SAPISIDHash.headers(for: ticket.cookies, origin: site.origin, selection: ticket.selection) { request.setValue(value, forHTTPHeaderField: field) }
        }

        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if (error as? URLError)?.code == .cancelled { throw CancellationError() }
            throw MusicError.network
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if let ticket, let setCookie = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Set-Cookie") {
            await accounts.received(setCookie: [setCookie], for: ticket)
        }
        if status == 429 { throw MusicError.rateLimited }
        // A write under a session YouTube no longer honours answers 401 UNAUTHENTICATED.
        if status == 401, ticket != nil || signing == .required { throw MusicError.signedOut }
        guard status == 200 else { throw MusicError.badResponse(status) }
        guard let json = try? JSON(data: data), !json["error"].exists else { throw MusicError.network }
        if let ticket, let signedIn = AccountPages.signedIn(json) {
            await accounts.note(signedIn: signedIn, for: ticket)
            if !signedIn, signing == .required { throw MusicError.signedOut }
        }
        return json
    }

    /// A signed GET to one of YouTube's tracking URLs (history pings), as the active account.
    /// Only `HistoryPing.trackingURL` builds these, so the cookies go to YouTube's hosts alone.
    func ping(_ url: URL, referer: String, origin: String = "https://music.youtube.com") async throws {
        guard let ticket = await accounts.ticket(), ticket.cookies.sapisid != nil else { throw MusicError.signedOut }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue(Clients.browserUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(origin, forHTTPHeaderField: "Origin")
        request.setValue(referer, forHTTPHeaderField: "Referer")
        for (field, value) in SAPISIDHash.headers(for: ticket.cookies, origin: origin, selection: ticket.selection) { request.setValue(value, forHTTPHeaderField: field) }
        let response: URLResponse
        do {
            (_, response) = try await session.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if (error as? URLError)?.code == .cancelled { throw CancellationError() }
            throw MusicError.network
        }
        let http = response as? HTTPURLResponse
        if let setCookie = http?.value(forHTTPHeaderField: "Set-Cookie") {
            await accounts.received(setCookie: [setCookie], for: ticket)
        }
        let status = http?.statusCode ?? 0
        if status == 429 { throw MusicError.rateLimited }
        guard (200..<300).contains(status) else { throw MusicError.badResponse(status) }
    }
}

/// YouTube Music: browse, search, pages, radio and streams, signed in as `accounts`'
/// active profile when there is one (see Account/). Streams are always resolved anonymously.
public final class YouTubeMusic: Sendable {
    let api: InnerTube
    let streams: StreamResolver
    let pages = PageCache()
    /// Pages as last seen, on disk; nil keeps none (tests, trial sign-ins).
    let savedPages: PageStore?
    /// What plays for songs YouTube holds back.
    let standIns: StandIns
    /// The session requests are signed with; the app activates and clears it.
    public let accounts: AccountSessions
    /// What history `/player` calls carry; see PlaybackHistory.swift.
    let signatures: PlayerSignatureTimestamp

    /// `pagesDirectory`: where albums, artists, playlists and categories are kept between launches.
    public convenience init(defaultsSuite: String? = nil, accounts: AccountSessions = AccountSessions(), pagesDirectory: URL? = nil) {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 20
        config.httpMaximumConnectionsPerHost = 6
        config.urlCache = nil
        // Cookies are Koda's to send, per request and per profile. A shared jar would
        // mix one profile's cookies into another's requests and catch rotations nobody
        // credits to the right account; signed-out calls need none (nor does Android).
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        self.init(session: URLSession(configuration: config), defaultsSuite: defaultsSuite, accounts: accounts, pagesDirectory: pagesDirectory)
    }

    init(session: URLSession, defaultsSuite: String? = nil, accounts: AccountSessions = AccountSessions(), pagesDirectory: URL? = nil) {
        let identity = VisitorIdentity(session: session, suite: defaultsSuite)
        self.accounts = accounts
        savedPages = pagesDirectory.map { PageStore(directory: $0) }
        api = InnerTube(session: session, identity: identity, accounts: accounts)
        streams = StreamResolver(api: api, identity: identity)
        standIns = StandIns(suite: defaultsSuite)
        signatures = PlayerSignatureTimestamp(session: session, suite: defaultsSuite)
    }

    /// A cached page, kept per profile: signed in, pages carry the account's state
    /// (saved, subscribed), so one profile's are never shown to another.
    func page<T: Sendable>(_ key: String, load: @escaping @Sendable () async throws -> T) async throws -> T {
        let scope = await accounts.pageScope
        return try await pages.value(scope.key + "|" + key, epoch: scope.epoch, load: load) { [accounts] _ in
            await accounts.pageScope == scope
        }
    }

    /// The same for a page also kept on disk, for `known` to show the next time it is opened.
    /// `saves` off keeps it in memory only.
    private func page<T>(_ key: PageKey<T>, saves: Bool = true, load: @escaping @Sendable () async throws -> T) async throws -> T {
        if let known = await known(key), known.isFresh { return known.page }
        let scope = await accounts.pageScope
        let removals = await savedPages?.removals ?? 0
        return try await pages.value(scope.key + "|" + key.name, epoch: scope.epoch, load: load) { [accounts, savedPages] page in
            guard await accounts.pageScope == scope else { return false }
            if saves, let savedPages {
                // Written behind the page, which doesn't wait for it.
                Task.detached(priority: .utility) {
                    await savedPages.save(page, key.name, in: scope.folder, unlessRemovedSince: removals)
                }
            }
            return true
        }
    }

    /// A page as it was last seen here, however long ago, without asking YouTube: shown at once
    /// while `album(_:)` and the others ask again behind it. Only ever the active account's own.
    public func known<T>(_ key: PageKey<T>) async -> KnownPage<T>? {
        let scope = await accounts.pageScope
        let name = scope.key + "|" + key.name
        if let held: KnownPage<T> = await pages.known(name) { return held }
        guard let savedPages, let saved = savedPages.load(T.self, key.name, in: scope.folder),
              await accounts.pageScope == scope else { return nil }
        await pages.keep(saved.page, name, date: saved.date)
        return await pages.known(name)
    }

    /// The profile signed out, or signed in as someone else: none of its pages stay.
    public func forgetPages(of profile: UUID) async {
        await pages.remove(startingWith: profile.uuidString)
        await savedPages?.remove(foldersStartingWith: profile.uuidString)
    }

    /// Bytes of pages kept on disk.
    public func savedPagesSize() async -> Int { await savedPages?.size() ?? 0 }

    /// Forget every page, in memory and on disk, for the storage settings.
    public func clearSavedPages() async {
        await pages.removeAll()
        await savedPages?.removeAll()
    }

    /// Forget every search's results, in memory and on disk, when the search history is cleared.
    public func forgetSearches() async {
        await pages.remove(containing: "|" + PageStore.searches)
        await savedPages?.removeSearches()
    }

    /// Forget one search's results, whatever it was narrowed to.
    public func forgetSearch(_ query: String) async {
        for filter in SearchFilter.allCases {
            let name = PageKey.search(query, filter: filter).name
            await pages.remove(endingWith: "|" + name)
            await savedPages?.remove(name)
        }
    }

    /// A playlist changed or went: its page as it was would show the edit undone.
    func forgetPlaylist(_ id: String) async {
        for name in [PageKey.playlist(id).name, PageKey.playlist("VL" + id).name] {
            await pages.remove(endingWith: "|" + name)
            await savedPages?.remove(name)
        }
    }

    // MARK: Browse

    public func home(params: String? = nil) async throws -> ShelfPage {
        var payload: [String: Any] = ["browseId": "FEmusic_home"]
        if let params { payload["params"] = params }
        var root = try await api.music("browse", payload)
        var page = Pages.shelves(root)
        // Signed in, Home comes three shelves at a time and Quick picks isn't among the first
        // three (seen October 2026: Listen again, a seasonal shelf, Albums for you, then Quick
        // picks on the next page). Read on until it shows and there are enough of the account's
        // own shelves to fill Koda's Home, a few pages at most.
        for _ in 0..<Self.homePagesForQuickPicks where page.quickPicks.isEmpty || page.shelves.count < Self.homeShelvesWanted {
            guard let token = Pages.searchContinuation(root) else { break }
            root = try await api.music("browse", ["continuation": token])
            page.append(Pages.shelves(root))
        }
        return page
    }

    /// How many more pages of Home are read looking for Quick picks and the account's shelves.
    static let homePagesForQuickPicks = 3
    /// Shelves wanted from the account's Home, Quick picks among them.
    static let homeShelvesWanted = 9

    public func explore() async throws -> ShelfPage {
        try await page("explore") { [api] in
            Pages.shelves(try await api.music("browse", ["browseId": "FEmusic_explore"]))
        }
    }

    /// YouTube Music's charts for a country, by its two-letter code ("ZZ" is global), or for
    /// the region YouTube places the listener in when nil.
    public func charts(country: String? = nil) async throws -> ShelfPage {
        try await page("charts|\(country ?? "")") { [api] in
            var payload: [String: Any] = ["browseId": "FEmusic_charts"]
            if let country { payload["formData"] = ["selectedValues": [country]] }
            return Pages.shelves(try await api.music("browse", payload))
        }
    }

    /// One row of chart playlists, simplest first: the global charts, then the listener's
    /// region, then its genre or language charts. Artist charts are left out.
    public func chartPlaylists() async throws -> [PlaylistSummary] {
        async let global = try? charts(country: "ZZ")
        async let local = try? charts()
        let pages = [await global, await local].compactMap { $0 }
        guard !pages.isEmpty else { throw MusicError.network }
        var seen = Set<String>()
        var playlists: [PlaylistSummary] = []
        for page in pages {
            for shelf in page.shelves {
                for case .playlist(let playlist) in shelf.items where seen.insert(playlist.id).inserted {
                    playlists.append(playlist)
                }
            }
        }
        return playlists
    }

    /// A chart's top artists (40), for taste setup's grid: the region YouTube places the listener
    /// in when `country` is nil.
    public func chartArtists(country: String? = nil) async throws -> [ArtistSummary] {
        try await charts(country: country).artists
    }

    public func mood(_ mood: Mood) async throws -> ShelfPage {
        try await page(.mood(mood)) { [api] in
            var payload: [String: Any] = ["browseId": mood.browseId]
            if let params = mood.params { payload["params"] = params }
            return Pages.shelves(try await api.music("browse", payload))
        }
    }

    /// A new anonymous identity, for a switch to or from an account. The token is the bot
    /// check's identity; one account's carried into another's requests is how a session gets
    /// flagged `LOGIN_REQUIRED` (Koda for Android drops it on every switch for that reason).
    public func renewVisitorIdentity() async {
        _ = await api.identity.replace(api.identity.cached)
    }

    /// Fetch every page again when it is next asked for, for a pull to refresh. What is known of
    /// them can still be shown meanwhile.
    public func clearPageCache() async {
        await pages.expireAll()
    }

    // MARK: Search

    public func search(_ query: String, filter: SearchFilter = .all) async throws -> SearchResults {
        try await search(query, filter: filter, signing: .ifSignedIn)
    }

    /// A search the listener made. Its results are kept as pages are: the same one again within ten
    /// minutes isn't sent, and `known(.search(…))` has the last ones at once, after a relaunch too.
    /// `saves` off, as with search history turned off, leaves nothing on disk.
    public func results(for query: String, filter: SearchFilter = .all, saves: Bool) async throws -> SearchResults {
        try await page(.search(query, filter: filter), saves: saves) { try await self.search(query, filter: filter) }
    }

    /// Playback discovery uses the public catalogue, independent of the active channel's results.
    func searchForFallback(_ query: String, filter: SearchFilter) async throws -> SearchResults {
        try await search(query, filter: filter, signing: .anonymous)
    }

    /// The Videos results, which hold far more uploads than the few All shows.
    func videosForFallback(_ query: String) async throws -> SearchResults {
        try await searchPage(query, params: "EgWKAQIQAWoSEAUQCRADEAoQBBAQEBUQDhAR", signing: .anonymous)
    }

    private func search(_ query: String, filter: SearchFilter, signing: InnerTube.Signing) async throws -> SearchResults {
        if filter == .playlists {
            // The old filter requested featured playlists only. Keep the mixed catalogue
            // reachable, but put community results first without guessing from author names.
            async let community = try? searchPage(query, params: SearchFilter.communityPlaylistsParams, signing: signing)
            do {
                var found = try await searchPage(query, params: filter.params, signing: signing)
                let preferred = await community
                var seen = Set<String>()
                found.playlists = ((preferred?.playlists ?? []) + found.playlists).filter { seen.insert($0.id).inserted }
                return found
            } catch {
                if let preferred = await community { return preferred }
                throw error
            }
        }
        return try await searchPage(query, params: filter.params, signing: signing)
    }

    private func searchPage(_ query: String, params: String?, signing: InnerTube.Signing) async throws -> SearchResults {
        var payload: [String: Any] = ["query": query]
        if let params { payload["params"] = params }
        return Pages.search(try await api.music("search", payload, signing: signing))
    }

    /// Shared category art is public catalogue data, independent of account/channel routing. Asked
    /// of the suggestions, which name the artist first in a tenth of a second; a search takes
    /// several times that, and YouTube refuses a run of them.
    public func categoryPortrait(for name: String) async throws -> Artwork? {
        func key(_ value: String) -> String {
            value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
                .filter { $0.isLetter || $0.isNumber }
        }
        func portrait(in artists: [ArtistSummary]) -> Artwork? {
            artists.first { key($0.name) == key(name) && $0.artwork != nil }?.artwork
        }
        let suggested = try await searchSuggestions(name, signing: .anonymous).items.compactMap { item in
            if case .artist(let artist) = item { artist } else { nil }
        }
        if let found = portrait(in: suggested) { return found }
        let result = try await search(name, filter: .artists, signing: .anonymous)
        if case .artist(let artist) = result.top, let found = portrait(in: [artist]) { return found }
        return portrait(in: result.artists)
    }

    /// What `query` might become, and the few songs, artists and albums it most likely means.
    public func searchSuggestions(_ query: String) async throws -> SearchSuggestions {
        try await searchSuggestions(query, signing: .ifSignedIn)
    }

    private func searchSuggestions(_ query: String, signing: InnerTube.Signing) async throws -> SearchSuggestions {
        Pages.suggestions(try await api.music("music/get_search_suggestions", ["input": query], signing: signing))
    }

    // MARK: Pages

    public func album(_ id: String) async throws -> AlbumPage {
        try await page(.album(id)) { try await self.fetchAlbum(id) }
    }

    private func fetchAlbum(_ id: String) async throws -> AlbumPage {
        let root = try await api.music("browse", ["browseId": id])
        guard var page = Pages.album(root, id: id) else { throw MusicError.badResponse(200) }
        // Signed out, tracks that have a music video are listed as the video.
        if page.songs.contains(where: \.isVideo), let audioId = page.audioPlaylistId,
           let audio = try? await playlistSongs("VL" + audioId) {
            page.songs = Pages.withSongVersions(page.songs, audio: audio)
        }
        return page
    }

    public func artist(_ id: String) async throws -> ArtistPage {
        try await page(.artist(id)) { [api] in
            let root = try await api.music("browse", ["browseId": id])
            guard let page = Pages.artist(root, id: id) else { throw MusicError.badResponse(200) }
            return page
        }
    }

    public func playlist(_ id: String) async throws -> PlaylistPage {
        try await page(.playlist(id)) { try await self.fetchPlaylist(id) }
    }

    private func fetchPlaylist(_ id: String) async throws -> PlaylistPage {
        let browseId = id.hasPrefix("VL") ? id : "VL" + id
        let root = try await api.music("browse", ["browseId": browseId])
        guard let page = Pages.playlist(root, id: String(id.trimmingPrefix("VL"))) else { throw MusicError.badResponse(200) }
        return page
    }

    /// The next page of a playlist's tracks.
    public func playlistMore(_ continuation: String) async throws -> (songs: [Song], setVideoIds: [String?], continuation: String?) {
        let root = try await api.music("browse", ["continuation": continuation])
        let next = Pages.playlistContinuation(root)
        let rows = Pages.playlistRows(root)
        return (rows.map(\.song), rows.map(\.setVideoId), next == continuation ? nil : next)
    }

    /// Every track of a playlist, following continuations.
    func playlistSongs(_ browseId: String, limit: Int = 1000) async throws -> [Song] {
        let root = try await api.music("browse", ["browseId": browseId])
        var songs = Pages.playlistSongs(root)
        var token = Pages.playlistContinuation(root)
        var seen = Set<String>()
        while let current = token, songs.count < limit, seen.insert(current).inserted {
            let page = try await playlistMore(current)
            songs += page.songs
            token = page.continuation
        }
        return songs
    }

    // MARK: Radio

    /// The radio that follows `videoId`, the seed itself first.
    public func radio(for videoId: String) async throws -> (songs: [Song], continuation: String?) {
        guard !videoId.hasPrefix("sc:") else { return ([], nil) }
        let root = try await api.music("next", [
            "videoId": videoId, "playlistId": "RDAMVM" + videoId, "isAudioOnly": true,
            "tunerSettingValue": "AUTOMIX_SETTING_NORMAL",
        ])
        return Pages.queue(root)
    }

    public func radioMore(for videoId: String, continuation: String) async throws -> (songs: [Song], continuation: String?) {
        let root = try await api.music("next", [
            "videoId": videoId, "playlistId": "RDAMVM" + videoId, "isAudioOnly": true, "continuation": continuation,
        ])
        return Pages.queue(root)
    }

    /// The song as YouTube Music's player knows it, album included: for a song that reached
    /// Koda without one (some lists leave it out).
    public func songDetails(_ videoId: String) async throws -> Song? {
        guard !videoId.hasPrefix("sc:") else { return nil }
        return Pages.queue(try await api.music("next", ["videoId": videoId, "isAudioOnly": true])).songs.first { $0.id == videoId }
    }

    /// Songs by video id, as the player's queue knows them, in the order asked for; ids YouTube
    /// doesn't answer for are left out. For a queue another device handed over, which names
    /// its songs by id alone.
    public func songs(_ videoIds: [String]) async throws -> [Song] {
        guard !videoIds.isEmpty else { return [] }
        return Pages.queueDatas(try await api.music("music/get_queue", ["videoIds": videoIds]), asked: videoIds)
    }

    /// Each song by id with its other version where YouTube gives one (a video's song), for its
    /// explicit badge: one small answer for many songs. Public facts, so asked without the account.
    func versions(of videoIds: [String]) async throws -> [[Song]] {
        guard !videoIds.isEmpty else { return [] }
        return Pages.queueVersions(try await api.music("music/get_queue", ["videoIds": videoIds], signing: .anonymous, quiet: true))
    }

    /// The songs a search finds, for the badge of a video's or an upload's song.
    func songsFound(for text: String) async throws -> [Song] {
        let found = Pages.search(try await api.music("search", ["query": text, "params": SearchFilter.songs.params ?? ""],
                                                     signing: .anonymous, quiet: true))
        return found.topSongs + found.songs
    }

    /// A playlist's own play queue (`RDCLAK…` mixes, artist mixes).
    public func watchPlaylist(_ playlistId: String, videoId: String? = nil, params: String? = nil) async throws -> [Song] {
        var payload: [String: Any] = ["playlistId": playlistId, "isAudioOnly": true]
        if let videoId { payload["videoId"] = videoId }
        if let params { payload["params"] = params }
        return Pages.queue(try await api.music("next", payload)).songs
    }

    // MARK: Streams

    public func stream(for videoId: String, quality: StreamQuality = .high) async throws -> ResolvedStream {
        try await streams.resolve(videoId, quality: quality)
    }

    /// Forget a stream googlevideo refused mid-play, so the next resolve starts fresh.
    public func streamFailed(_ videoId: String) async {
        await streams.invalidate(videoId, refusedIdentity: true)
    }
}
