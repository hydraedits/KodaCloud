import KodaCore
import SwiftUI

@MainActor
@Observable
final class HomeModel {
    nonisolated struct Content: Codable, Sendable {
        var quickPicks: [Song] = []
        var quickPicksTitle = "Quick picks"
        var shelves: [Shelf] = []
        /// YouTube Music's chart playlists: global, the listener's region, then its genres or languages.
        /// The one row on Home that isn't built from the listener's own listening.
        var charts: [PlaylistSummary] = []
        var trending: [Song] = []
        /// Signed in, the account's own shelves from YouTube Music's Home (Listen again, mixes,
        /// albums for you), Quick picks aside. Optional so a snapshot from before still loads.
        var accountShelves: [Shelf]?

        /// The shape of a loaded Home, for drawing it redacted while the real one loads.
        static let placeholder: Content = {
            var content = Content()
            content.quickPicks = Song.placeholders(8)
            content.charts = (0..<6).map { PlaylistSummary(id: "placeholder-\($0)", title: "Top 100 Chart") }
            return content
        }()
    }

    /// Artists fans of one of the listener's top artists also like.
    nonisolated struct SimilarArtists: Codable, Sendable, Identifiable {
        var artist: String
        var artists: [ArtistSummary]
        var id: String { artist }
    }

    /// One of the listener's top artists whose moving portrait Apple has, for the Spotlight card.
    nonisolated struct Spotlight: Equatable, Codable, Sendable {
        var artist: ArtistSummary
        var apple: AppleArtist
    }

    /// Songs woven from the radios of what the listener plays most.
    nonisolated struct Mix: Equatable, Codable, Sendable {
        var artists: [String]
        var songs: [Song]
        /// Built from listening; otherwise trending songs for someone new.
        var isPersonal: Bool

        static let placeholder = Mix(artists: ["Artist name", "Artist"], songs: Song.placeholders(3), isPersonal: true)
    }

    /// Songs the listener hasn't been playing, chosen once a day so the shelf stays put.
    nonisolated struct SongsForYou: Codable, Sendable {
        var day = ""
        var songs: [Song] = []

        /// Fewer than this isn't a shelf.
        static let minimum = 4
    }

    private(set) var state: LoadState<Content> = .loading
    private(set) var mix: Mix?
    /// Your Mix is still to come: its card keeps its place, redacted, until it does.
    private(set) var mixPending = true
    /// Portraits for the listener's top artists, by channel id; fetched after the page shows.
    private(set) var artistPhotos: [String: Artwork] = [:]
    /// The listener's most-played artists, as of the last load.
    private(set) var yourArtists: [ArtistRef] = []
    /// This year's and last year's releases by those artists.
    private(set) var latestReleases: [AlbumSummary] = []
    /// Artists like the top two.
    private(set) var similar: [SimilarArtists] = []
    /// Songs played often, but not for a month.
    private(set) var forgotten: [Song] = []
    private(set) var songsForYou = SongsForYou()
    /// The songs Radio's Your Station starts from, here so the tab opens with them.
    private(set) var stationSeeds: [Song] = []
    private(set) var spotlight: Spotlight?
    /// The next artists for the card, should the listener Suggest Less of the one on it.
    private var spotlightAlternatives: [Spotlight] = []
    /// In season, YouTube Music's Christmas playlists and the top artists' Christmas songs.
    private(set) var holiday: HolidayMusic.Picks?
    /// The present's Christmas Mix, from the listener's plays this year; empty until read, or
    /// when there aren't enough plays to make one.
    private(set) var christmasMix: [Song] = []

    /// Reads every play off the main thread and makes the present's mix.
    func loadChristmasMix(library: Library) async {
        let plays = await library.allPlays()
        let hidden = library.notInterested
        let year = FestiveSeason.christmasYear(of: .now)
        let songs = await Task.detached(priority: .utility) {
            HolidayGift.songs(from: plays, year: year, hidden: hidden)
        }.value
        withAnimation(.smooth) { christmasMix = songs }
    }
    /// When Home last loaded, so a window coming back to it after a long while can refresh it.
    private(set) var loadedAt: Date?
    /// What's shown came from a snapshot without everything Home has now.
    private var isIncomplete = false

    /// Home as it was last shown, saved to disk so a cold launch opens on it.
    nonisolated private struct Saved: Codable, Sendable {
        var content: Content
        var mix: Mix?
        var artistPhotos: [String: Artwork]
        var loadedAt: Date
        var latestReleases: [AlbumSummary]?
        var similar: [SimilarArtists]?
        var spotlight: Spotlight?
        var holiday: HolidayMusic.Picks?
        var yourArtists: [ArtistRef]?
        var forgotten: [Song]?
        var stationSeeds: [Song]?
        var songsForYou: SongsForYou?
    }

    /// Whose Home this is: each profile's is its own, and so is its snapshot.
    let profile: UUID
    private var snapshotName: String { "home-\(profile.uuidString)" }

    init(profile: UUID) {
        self.profile = profile
        guard let saved = Snapshot.load(Saved.self, "home-\(profile.uuidString)") else { return }
        state = .loaded(saved.content)
        mix = saved.mix
        mixPending = saved.mix == nil
        artistPhotos = saved.artistPhotos
        loadedAt = saved.loadedAt
        latestReleases = saved.latestReleases ?? []
        similar = saved.similar ?? []
        spotlight = saved.spotlight
        holiday = saved.holiday
        yourArtists = saved.yourArtists ?? []
        forgotten = saved.forgotten ?? []
        stationSeeds = saved.stationSeeds ?? []
        songsForYou = saved.songsForYou ?? SongsForYou()
        isIncomplete = saved.yourArtists == nil || saved.stationSeeds == nil || saved.songsForYou == nil
    }

    /// Nothing shown yet, or a Home half an hour old: load it again, in place, over what's on
    /// screen. One from a launch a few minutes ago is as good as this run's: asked for again at
    /// every launch, its rows changed under the finger just as they were reached for.
    var needsRefresh: Bool {
        guard state.value != nil, !isIncomplete, let loadedAt else { return true }
        return !(0...1800).contains(Date().timeIntervalSince(loadedAt))
    }

    /// `signedIn`: the profile has a YouTube Music account, whose own Home then gives Quick picks.
    /// `includesMix`: off when the listener turned Your Mix off, which then isn't made at all.
    /// `motion`: Apple's catalogue, for the Spotlight card; nil with Animated Art off.
    /// `festive`: in season with Christmas on Home turned on, so the holiday rows are found too.
    func load(music: YouTubeMusic, library: Library, signedIn: Bool, includesMix: Bool = true, festive: Bool = false,
              motion: MotionArtwork? = nil) async {
        if state.value == nil { state = .loading }
        if mix == nil, includesMix { mixPending = true }
        let recent = library.recent
        // What the listener asked not to be offered stays out of everything Home suggests.
        let hidden = library.notInterested
        let stats = library.songStats
        // Worked out here, not in the view's body: the body is drawn again every few seconds
        // while music plays, as listening time is added, and this ranks every song ever played,
        // which is also why it isn't done on the main thread, in the launch's first frames.
        let (artists, taste, lapsed) = await Task.detached(priority: .userInitiated) {
            [liked = library.liked, kept = library.taste.songs] in
            let taste = Taste(stats: stats, liked: liked, kept: kept, hidden: hidden)
            return (Self.topArtists(taste, stats: stats), taste, HomePicks.forgottenFavourites(stats.values, hidden: hidden))
        }.value
        if artists != yourArtists { yourArtists = artists }
        if lapsed != forgotten { forgotten = lapsed }
        await findStationSeeds(library: library)
        // Liked first, then what was kept in taste setup: Quick picks' seed when nothing's been played.
        let liked = library.liked + library.taste.songs
        let pickedArtists = library.taste.artists
        // Home is the listener's own: Your Mix, Quick picks, what they go back to and play. From
        // YouTube it takes the charts, as one row, trending songs for someone new, and signed in,
        // the account's own Quick picks.
        async let explore = music.explore()
        async let charts = try? music.chartPlaylists()
        async let picks = quickPicks(music: music, recent: recent, liked: liked, signedIn: signedIn)
        do {
            var content = Content()
            let explorePage = try await explore
            content.trending = trending(explorePage).filter { !hidden.hides($0) }
            content.charts = await charts ?? []
            let (title, songs, accountShelves) = await picks
            content.quickPicksTitle = title
            let offered = songs.filter { !hidden.hides($0) }
            content.quickPicks = offered.isEmpty ? content.trending : offered
            content.accountShelves = accountShelves.compactMap { shelf in
                var shelf = shelf
                shelf.items = shelf.items.filter { item in
                    if case .song(let song) = item { return !hidden.hides(song) }
                    return true
                }
                return shelf.items.count >= 3 ? shelf : nil
            }
            state = .loaded(content)
            loadedAt = Date()
            if includesMix, mix == nil, taste.isEmpty, !content.trending.isEmpty {
                mix = Mix(artists: Array(Set(content.trending.map(Taste.leadArtist))).sorted().prefix(3).map { $0 },
                          songs: content.trending, isPersonal: false)
            }
        } catch {
            if state.value == nil { state = .failed(error.friendlyMessage) }
        }
        if songsForYou.songs.contains(where: hidden.hides) { songsForYou.songs.removeAll(where: hidden.hides) }
        let choosesSongs = songsForYou.day != Self.day() || songsForYou.songs.count < SongsForYou.minimum
        await withTaskGroup(of: Void.self) { group in
            if includesMix || choosesSongs {
                group.addTask {
                    await self.buildMix(music: music, taste: taste, picks: pickedArtists, recent: recent, hidden: hidden,
                                        stats: stats, includesMix: includesMix, choosesSongs: choosesSongs)
                }
            }
            group.addTask { await self.loadArtists(music: music, picks: pickedArtists, library: library, hidden: hidden, motion: motion) }
            if festive {
                group.addTask { await self.loadHoliday(music: music, hidden: hidden) }
            }
        }
        if !festive { holiday = nil }
        // Radios that all failed still leave a card: trending songs, as for someone new.
        if includesMix, mix == nil, let trending = state.value?.trending, !trending.isEmpty {
            mix = Mix(artists: Array(Set(trending.map(Taste.leadArtist))).sorted().prefix(3).map { $0 }, songs: trending, isPersonal: false)
        }
        withAnimation(.smooth) { mixPending = false }
        if let content = state.value, let loadedAt {
            isIncomplete = false
            Snapshot.save(Saved(content: content, mix: mix, artistPhotos: artistPhotos, loadedAt: loadedAt,
                                latestReleases: latestReleases, similar: similar, spotlight: spotlight, holiday: holiday,
                                yourArtists: yourArtists, forgotten: forgotten, stationSeeds: stationSeeds,
                                songsForYou: songsForYou), snapshotName)
        }
    }

    /// Your Station's seeds, from what is played most or, with nothing played, liked or kept.
    func findStationSeeds(library: Library) async {
        let found = await Task.detached(priority: .userInitiated) {
            [stats = library.songStats, liked = library.liked, kept = library.taste.songs, hidden = library.notInterested] in
            let seeds = Taste(stats: stats, liked: liked, kept: kept, hidden: hidden, maxSeeds: 8).seeds
            return seeds.isEmpty ? Array((liked + kept).prefix(8)) : seeds
        }.value
        if found != stationSeeds { stationSeeds = found }
    }

    /// Today, for rows made once a day.
    private static func day() -> String {
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// The season's rows, asked once a day: Home loads every half hour, and these don't change.
    private func loadHoliday(music: YouTubeMusic, hidden: NotInterested) async {
        let day = Self.day()
        if let holiday, holiday.day == day, !holiday.isEmpty { return }
        let picks = await HolidayMusic.load(music: music, artists: yourArtists, hidden: hidden, day: day)
        // A failed search keeps yesterday's rows rather than emptying them.
        guard !picks.isEmpty || holiday == nil else { return }
        withAnimation(.smooth) { holiday = picks }
    }

    /// Your Mix: a radio from each top artist's favourite song, woven together. Once a day, Songs
    /// for you comes from what the mix leaves of the same radios, so it costs no requests of its own.
    private func buildMix(music: YouTubeMusic, taste: Taste, picks: [ArtistSummary], recent: [Song], hidden: NotInterested,
                          stats: [String: SongStats], includesMix: Bool, choosesSongs: Bool) async {
        var taste = taste
        if taste.isEmpty, !picks.isEmpty {
            // Nothing played, liked or kept yet: start from the artists picked in taste setup.
            let chosen = Array(picks.filter { $0.id.hasPrefix("UC") }.prefix(4))
            let tops = await withTaskGroup(of: (Int, Song?).self) { group in
                for (index, artist) in chosen.enumerated() {
                    group.addTask { (index, try? await music.artist(artist.id).topSongs.first(where: { !hidden.hides($0) })) }
                }
                var byIndex: [Int: Song] = [:]
                for await (index, song) in group { if let song { byIndex[index] = song } }
                return chosen.indices.compactMap { byIndex[$0] }
            }
            taste = Taste(artists: chosen.map(\.name), seeds: tops)
        }
        guard !taste.isEmpty else {
            // The history and likes it was chosen from were cleared, and nothing was picked.
            if picks.isEmpty { songsForYou = SongsForYou() }
            return
        }
        let radios = await withTaskGroup(of: (Int, [Song]).self) { group in
            for (index, seed) in taste.seeds.enumerated() {
                group.addTask { (index, (try? await music.radio(for: seed.id).songs) ?? []) }
            }
            var byIndex: [Int: [Song]] = [:]
            for await (index, songs) in group { byIndex[index] = songs }
            return taste.seeds.indices.map { byIndex[$0] ?? [] }
        }
        // The seeds and the last few songs played are left out, so the mix is something to go on to.
        // So are the day's Songs for you, unless they are about to change.
        let skip = Set(taste.seeds.map(\.id) + recent.prefix(10).map(\.id) + (choosesSongs ? [] : songsForYou.songs.map(\.id)))
        let woven = Taste.weave(radios.map { $0.filter { !hidden.hides($0) } }, excluding: skip, limit: .max)
        guard !woven.isEmpty else { return }
        // A listener of one or two artists has few radios: the mix leaves some of them over.
        let songs = Array(woven.prefix(choosesSongs ? min(50, woven.count * 2 / 3) : 50))
        if includesMix, !songs.isEmpty {
            withAnimation(.smooth) { mix = Mix(artists: Array(taste.artists.prefix(3)), songs: songs, isPersonal: true) }
        }
        guard choosesSongs else { return }
        // Everything Home shows elsewhere, so the shelf is something else to go to.
        var showing = taste.seeds + recent.prefix(50) + forgotten + (includesMix ? songs : [])
        if let content = state.value {
            showing += content.quickPicks
            for case .song(let song) in (content.accountShelves ?? []).flatMap(\.items) { showing.append(song) }
        }
        let chosen = await Task.detached(priority: .utility) { [showing, previous = songsForYou.songs] in
            HomePicks.songsForYou(radios, stats: stats, showing: showing, previous: previous, hidden: hidden)
        }.value
        // Radios that failed keep yesterday's rather than emptying the shelf; the next load asks again.
        guard chosen.count >= SongsForYou.minimum else { return }
        withAnimation(.smooth) { songsForYou = SongsForYou(day: Self.day(), songs: chosen) }
    }

    /// The top artists' pages: their portraits, and from the first few, their latest releases
    /// and the artists like them. Pages come through the page cache, and only the first
    /// `pagesForPicks` are asked every load; further portraits only while missing.
    private func loadArtists(music: YouTubeMusic, picks: [ArtistSummary], library: Library, hidden: NotInterested,
                             motion: MotionArtwork?) async {
        let played = yourArtists.compactMap(\.id)
        // With nothing played yet, the artists picked in taste setup stand in.
        let leading = Array((played.isEmpty ? picks.map(\.id).filter { $0.hasPrefix("UC") } : played).prefix(Self.pagesForPicks))
        let portraitsOnly = played.filter { !leading.contains($0) && artistPhotos[$0] == nil }
        let pages = await withTaskGroup(of: (String, ArtistPage?).self) { group in
            for id in leading + portraitsOnly {
                group.addTask { (id, try? await music.artist(id)) }
            }
            var found: [String: ArtistPage] = [:]
            for await (id, page) in group { if let page { found[id] = page } }
            return found
        }
        for (id, page) in pages {
            if let artwork = page.artist.artwork { artistPhotos[id] = artwork }
        }
        let ordered = leading.compactMap { pages[$0] }
        // A failed load keeps what was there rather than emptying the rows.
        guard !ordered.isEmpty else { return }
        let known = Set(played + library.artists.map(\.id) + picks.map(\.id))
        var likes: [SimilarArtists] = []
        for page in ordered where likes.count < 2 {
            let artists = HomePicks.similar(to: page, excluding: known.union(likes.flatMap { $0.artists.map(\.id) }), hidden: hidden)
            if artists.count >= 4 { likes.append(SimilarArtists(artist: page.artist.name, artists: Array(artists.prefix(12)))) }
        }
        withAnimation(.smooth) {
            latestReleases = HomePicks.latestReleases(ordered)
            similar = likes
        }
        if let motion {
            // Artists the listener asked to hear less of are never featured.
            let featurable = ordered.filter { !hidden.hides(ArtistRef(id: $0.artist.id, name: $0.artist.name)) }
            let found = await Self.spotlights(from: Array(featurable.prefix(4)), photos: artistPhotos, motion: motion)
            spotlightAlternatives = Array(found.dropFirst())
            if found.first != spotlight { withAnimation(.smooth) { spotlight = found.first } }
        } else {
            spotlight = nil
        }
    }

    /// Suggest Less on the Because You Play card: the artist joins Suggest Less (undone in
    /// Settings), and the next of the top artists with a moving portrait takes the card.
    func suggestLess(_ artist: ArtistSummary, library: Library) {
        library.hide(artist: ArtistRef(id: artist.id, name: artist.name))
        spotlightAlternatives.removeAll { $0.artist.id == artist.id }
        withAnimation(.smooth) { spotlight = spotlightAlternatives.isEmpty ? nil : spotlightAlternatives.removeFirst() }
    }

    /// The top artists whose Apple artist has a wide moving portrait, in order. Their pages,
    /// already read, tell their Apple artist from others of the same name.
    private static func spotlights(from pages: [ArtistPage], photos: [String: Artwork], motion: MotionArtwork) async -> [Spotlight] {
        let found = await withTaskGroup(of: (Int, AppleArtist?).self) { group in
            for (index, page) in pages.enumerated() {
                let id = page.artist.id, name = page.artist.name
                let titles = page.topSongs.map(\.title) + page.albums.map(\.title) + page.singles.map(\.title)
                group.addTask { (index, await motion.artist(id, name: name, allowsCellular: true) { titles }) }
            }
            var byIndex: [Int: AppleArtist] = [:]
            for await (index, artist) in group { if let artist { byIndex[index] = artist } }
            return byIndex
        }
        return pages.enumerated().compactMap { index, page in
            guard let apple = found[index], apple.motion?.masters[.wide] != nil else { return nil }
            let artist = ArtistSummary(id: page.artist.id, name: page.artist.name, artwork: photos[page.artist.id] ?? page.artist.artwork)
            return Spotlight(artist: artist, apple: apple)
        }
    }

    /// Home's covers in the order they come into sight, for fetching the ones further down before
    /// they are scrolled to. The quick picks are drawn small and fetched apart.
    var coversAhead: [Artwork] {
        guard let content = state.value else { return [] }
        var shelves = [Shelf(title: "", items: songsForYou.songs.map(MusicItem.song))]
        shelves += content.accountShelves ?? []
        shelves.append(Self.latestShelf(latestReleases))
        shelves += similar.map { Self.similarShelf($0) }
        shelves.append(Shelf(title: "", items: forgotten.map(MusicItem.song)))
        shelves.append(Shelf(title: "", items: content.charts.map(MusicItem.playlist)))
        return ShelfPage.coversAhead(shelves)
    }

    static func latestShelf(_ releases: [AlbumSummary]) -> Shelf {
        Shelf(title: "New from your artists", strapline: "Out this year and last", items: releases.map(MusicItem.album))
    }

    static func similarShelf(_ likes: SimilarArtists) -> Shelf {
        Shelf(title: "More like \(likes.artist)", strapline: "Fans also like", items: likes.artists.map(MusicItem.artist))
    }

    /// Artist pages asked for on every load, for New from your artists and the artists like them.
    private static let pagesForPicks = 6

    /// The listener's most-played artists that can be opened, strongest first.
    nonisolated private static func topArtists(_ taste: Taste, stats played: [String: SongStats], limit: Int = 10) -> [ArtistRef] {
        var refs: [String: ArtistRef] = [:]
        for stats in played.values {
            if let ref = stats.song.artists.first, ref.id != nil { refs[ref.name] = ref }
        }
        return taste.artists.compactMap { refs[$0] }.prefix(limit).map { $0 }
    }

    /// Signed in, the account's Quick picks from YouTube Music's own Home, as Koda for Android
    /// takes them. Otherwise, or when that comes back short, songs like the last one played or,
    /// with nothing played yet, the newest liked; with neither, nothing (trending fills in).
    /// The account's other shelves come back with them, from the same pages.
    private func quickPicks(music: YouTubeMusic, recent: [Song], liked: [Song], signedIn: Bool) async -> (String, [Song], [Shelf]) {
        var shelves: [Shelf] = []
        if signedIn, let home = try? await music.home() {
            shelves = home.shelvesBesideQuickPicks
            let songs = home.quickPicks
            if songs.count >= 3 { return ("Quick picks", Array(songs.prefix(20)), shelves) }
        }
        guard let seed = recent.first ?? liked.first, let radio = try? await music.radio(for: seed.id) else { return ("Quick picks", [], shelves) }
        let songs = Array(radio.songs.filter { $0.id != seed.id }.prefix(20))
        return ("Quick picks", songs, shelves)
    }

    private func trending(_ explore: ShelfPage?) -> [Song] {
        explore?.shelves.first { $0.title == "Trending" }?.items.compactMap {
            if case .song(let s) = $0 { return s }
            return nil
        } ?? []
    }
}

struct HomeView: View {
    @Environment(AppModel.self) private var app
    @Environment(Player.self) private var player
    @Environment(Library.self) private var library
    @State private var recapStory: RecapPeriod?
    @Environment(\.displayScale) private var scale
    private var model: HomeModel { app.home }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                FairyLightString()
                Group {
                    switch model.state {
                    case .loading:
                        // Home's own sections from stand-in content, so loading has the page's shape.
                        LazyVStack(alignment: .leading, spacing: 30) {
                            sections(.placeholder)
                        }
                        .padding(.top, 8)
                        .padding(.bottom, 28)
                        .loadingPlaceholder()
                    case .failed(let message):
                        ContentUnavailableView {
                            Label("Couldn't Load", systemImage: "wifi.exclamationmark")
                        } description: {
                            Text(message)
                        } actions: {
                            Button("Try Again") { Task { await load() } }
                                .buttonStyle(.glass)
                        }
                        .frame(minHeight: 400)
                    case .loaded(let content):
                        // Moods and genres live on Search, as tiles; Home leads with what is yours.
                        LazyVStack(alignment: .leading, spacing: 30) {
                            sections(content)
                        }
                        .padding(.top, 8)
                        .padding(.bottom, 28)
                        .transition(.opacity)
                    }
                }
            .animation(.smooth, value: model.state.value == nil)
            .environment(\.snowSettles, true)
            }
        }
        #if os(iOS)
        .tabRootHeader {
            TabPageHeader(title: "Home", showsModeSelector: app.settings.videoModeEnabled, inNavigationBar: true) {
                ProfileToolbarButton { app.isProfilePresented = true }
            }
        }
        #endif
        .background(.background)
        .refreshable {
            await app.music.clearPageCache()
            await load()
        }
        // A snapshot from the last launch shows at once; the fresh Home replaces it in place.
        .task {
            await fetchCoversAhead()
            if model.needsRefresh { await load() }
        }
        // Turned back on: made now, since a Home without it never asked for it.
        .onChange(of: app.settings.showsMixOnHome) { _, shows in
            if shows, model.mix == nil { Task { await load() } }
        }
        // Whether a recap is due for its card: the plays are read off the main thread as Home
        // appears, and only if they changed since. Not on every play: Home stays alive in its tab.
        .task {
            if app.settings.showsRecapOnHome, !Platform.isMac { await app.recap.refresh() }
        }
        .task(id: christmasMixKey) {
            if christmasMixKey.map({ $0 >= 0 }) == true { await model.loadChristmasMix(library: library) }
        }
        .recapStories($recapStory)
    }

    @ViewBuilder
    private func sections(_ content: HomeModel.Content) -> some View {
        if app.settings.showsMixOnHome {
            if let mix = model.mix {
                MixHero(mix: mix)
                    .snowLedge(cornerRadius: 26)
                    .padding(.horizontal, 20)
                    .contextMenu { HideMixButton() }
                    .transition(.scale(scale: 0.96).combined(with: .opacity))
            } else if model.mixPending {
                MixHero(mix: .placeholder)
                    .loadingPlaceholder()
                    .padding(.horizontal, 20)
            }
        }

        if showsPresent, !model.christmasMix.isEmpty {
            HolidayPresentCard(songs: model.christmasMix)
                .snowLedge(cornerRadius: HolidayPresentCard.cornerRadius)
                .padding(.horizontal, 20)
        }

        if app.settings.showsRecapOnHome, !Platform.isMac, let due = app.recap.homeMoment {
            RecapHomeCard(preview: due) { recapStory = due.period }
                .snowLedge(cornerRadius: 26)
                .padding(.horizontal, 20)
                .transition(.scale(scale: 0.96).combined(with: .opacity))
        }

        SongsForYouShelf(songs: model.songsForYou.songs)

        if !content.quickPicks.isEmpty {
            SongColumnsShelf(title: content.quickPicksTitle, strapline: content.quickPicks == content.trending ? "Trending now" : "Start with these", songs: content.quickPicks) { index in
                player.play(content.quickPicks, startAt: index)
            }
        }
        if showsHoliday, let holiday = model.holiday {
            holidayShelves(holiday)
        }
        if !library.recent.isEmpty {
            ShelfView(title: "Recently played", seeAll: .songs(title: "Recently Played", source: .recent)) {
                ForEach(Array(library.recent.prefix(12).enumerated()), id: \.element.id) { index, song in
                    Button { player.play(Array(library.recent.prefix(50)), startAt: index) } label: {
                        CoverCard(artwork: song.artwork, title: song.title, subtitle: song.artistLine, width: 140, song: song)
                    }
                    .buttonStyle(.plain)
                    .songMenu(song)
                }
            }
        }
        if let spotlight = model.spotlight,
           !library.isHidden(artist: ArtistRef(id: spotlight.artist.id, name: spotlight.artist.name)) {
            ArtistSpotlight(spotlight: spotlight)
                .padding(.horizontal, 20)
                .transition(.opacity)
        }
        // Signed in, the account's own shelves from YouTube Music's Home.
        ForEach(content.accountShelves ?? []) { shelf in
            ItemShelf(shelf: shelf) { player.startRadio(from: $0) }
        }
        if model.latestReleases.count >= 3 {
            // News, so larger than the shelves around it.
            ShelfView(title: "New from your artists", strapline: "Out this year and last") {
                ForEach(model.latestReleases) { album in
                    ItemCard(item: .album(album), width: 184,
                             subtitle: [album.artistLine, album.year.map(String.init)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")) { _ in }
                }
            }
        }
        let yours = model.yourArtists
        if yours.count >= 3 {
            ShelfView(title: "Your top artists", strapline: "Based on your listening") {
                ForEach(yours, id: \.name) { ref in
                    if let id = ref.id {
                        let artist = ArtistSummary(id: id, name: ref.name, artwork: model.artistPhotos[id])
                        NavigationLink(value: Route.artist(artist)) { ArtistCard(artist: artist, width: 112) }
                            .buttonStyle(.plain)
                    }
                }
            }
        }
        ForEach(model.similar) { likes in
            ItemShelf(shelf: HomeModel.similarShelf(likes)) { player.startRadio(from: $0) }
        }
        if model.forgotten.count >= 4 {
            ShelfView(title: "Forgotten favourites", strapline: "Played often, not lately") {
                ForEach(Array(model.forgotten.enumerated()), id: \.element.id) { index, song in
                    Button { player.play(model.forgotten, startAt: index) } label: {
                        CoverCard(artwork: song.artwork, title: song.title, subtitle: song.artistLine, width: 140, song: song)
                    }
                    .buttonStyle(.plain)
                    .songMenu(song)
                }
            }
        }
        if app.settings.showsChartsOnHome, !content.charts.isEmpty {
            ShelfView(title: "Charts", strapline: "Global and near you") {
                ForEach(content.charts) { chart in
                    ItemCard(item: .playlist(chart)) { _ in }
                }
            }
        }
    }

    private func play(_ song: Song) {
        player.startRadio(from: song)
    }

    /// Christmas on Home: in season, on the music side, unless turned off in Settings.
    private var showsHoliday: Bool {
        app.settings.festiveMusic && FestiveSeason.isSnowing(on: .now)
    }

    private var showsPresent: Bool { showsHoliday && FestiveSeason.showsPresent(on: .now) }

    /// Read again as plays arrive until there are enough for a mix; once there is one it stays.
    private var christmasMixKey: Int? {
        guard showsPresent else { return nil }
        return model.christmasMix.isEmpty ? library.playsVersion : -1
    }

    @ViewBuilder
    private func holidayShelves(_ holiday: HolidayMusic.Picks) -> some View {
        let songs = holiday.fromYourArtists
        if songs.count >= 3 {
            ShelfView(title: "Christmas from your artists", strapline: "Their holiday songs") {
                ForEach(Array(songs.enumerated()), id: \.element.id) { index, song in
                    Button { player.play(songs, startAt: index) } label: {
                        CoverCard(artwork: song.artwork, title: song.title, subtitle: song.artistLine, width: 140, song: song)
                    }
                    .buttonStyle(.plain)
                    .songMenu(song)
                }
            }
        }
        if !holiday.playlists.isEmpty {
            ShelfView(title: "Christmas", strapline: "Holiday playlists from YouTube Music") {
                ForEach(holiday.playlists) { playlist in
                    ItemCard(item: .playlist(playlist)) { _ in }
                }
            }
        }
    }

    private func load() async {
        await app.loadHome(model)
        await fetchCoversAhead()
    }

    private func fetchCoversAhead() async {
        await ImagePipeline.shared.prefetch(model.coversAhead, points: 156, scale: scale)
        await ImagePipeline.shared.prefetch((model.state.value?.quickPicks ?? []).compactMap(\.artwork), points: 48, scale: scale)
    }


}

// MARK: - Spotlight

/// One of the listener's top artists, large, in Apple's wide moving portrait of them: the still
/// frame at once, the loop over it once it's here and while the card is in sight. It opens their
/// page, zooming out of the card.
struct ArtistSpotlight: View {
    let spotlight: HomeModel.Spotlight
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    @State private var onScreen = false

    var body: some View {
        let artist = spotlight.artist
        NavigationLink(value: Route.artist(artist)) {
            Color.clear
                .aspectRatio(4.0 / 3, contentMode: .fit)
                .overlay {
                    ZStack(alignment: .bottomLeading) {
                        ArtworkView(artwork: spotlight.apple.still(.wide, pixels: 1200) ?? artist.artwork,
                                    size: 400, cornerRadius: 0, fillsFrame: true)
                        MotionLoop(covers: spotlight.apple.motion, shape: .wide, isPlaying: onScreen)
                        LinearGradient(colors: [.clear, .black.opacity(0.65)], startPoint: .center, endPoint: .bottom)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Because you play")
                                .font(.scaled(.caption).weight(.semibold))
                                .textCase(.uppercase)
                                .opacity(0.8)
                            Text(artist.name)
                                .font(.scaledSystem(size: 30, weight: .bold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.6)
                            if let line {
                                Text(line)
                                    .font(.scaled(.subheadline).weight(.medium))
                                    .opacity(0.85)
                                    .lineLimit(1)
                            }
                        }
                        .foregroundStyle(.white)
                        .padding(18)
                    }
                }
                .clipShape(.rect(cornerRadius: 22, style: .continuous))
                .snowLedge(cornerRadius: 22)
                .zoomSource(.artist(artist), shape: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onScrollVisibilityChange(threshold: 0.5) { onScreen = $0 }
        .contextMenu {
            CollectionMenuItems(item: .artist(artist))
            Divider()
            Button("Suggest Less", systemImage: "hand.thumbsdown") { app.home.suggestLess(artist, library: library) }
        } preview: { CollectionPreview(item: .artist(artist)) }
        .accessibilityLabel("\(artist.name), because you play them")
    }

    /// Their newest release when it's new, else their genre.
    private var line: String? {
        if let latest = spotlight.apple.latest, let date = latest.date, date <= .now,
           Date.now.timeIntervalSince(date) < 60 * 86400 {
            return "New \(latest.isSingle ? "single" : "release"): \(latest.title)"
        }
        return spotlight.apple.genre
    }
}

// MARK: - Your Mix

/// Turns Your Mix off, from the card's own menu; Settings → Home turns it back on.
struct HideMixButton: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        Button("Hide Your Mix", systemImage: "eye.slash") {
            withAnimation(.smooth) { app.settings.showsMixOnHome = false }
        }
    }
}

/// The first thing on Home: the listener's mix as a card in its covers' colours, three
/// of its covers along the top and a button that plays it.
struct MixHero: View {
    let mix: HomeModel.Mix
    @Environment(Player.self) private var player
    /// One palette per cover; the background weaves all three together.
    @State private var palettes = [PaletteModel(), PaletteModel(), PaletteModel()]
    @State private var taps = 0
    @State private var isPressed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .largeTitle) private var coverSize: CGFloat = 100

    private static let cornerRadius: CGFloat = 26
    private static let padding: CGFloat = 20
    private static let playSize: CGFloat = 52

    private var covers: [Artwork] { Artwork.distinct(in: mix.songs, limit: 3) }

    private var title: String { mix.isPersonal ? "Your Mix" : "Start Here" }

    /// A 3×3 mesh from the three covers: the first cover's colours to the top left, the
    /// second's along the top right and right edge, the third's along the bottom and in
    /// the middle, so the card reads as all of them rather than one. Fewer covers repeat.
    private var meshColors: [Color] {
        let count = max(min(covers.count, 3), 1)
        let a = palettes[0].palette.mesh, b = palettes[1 % count].palette.mesh, c = palettes[2 % count].palette.mesh
        return [
            a[0], a[1], b[2],
            a[3], c[4], b[5],
            c[6], c[7], b[8],
        ]
    }
    private var caption: String {
        guard mix.isPersonal else { return "Trending songs to get Koda to know you" }
        switch mix.artists.count {
        case 0: return "Made from what you play"
        case 1: return "\(mix.artists[0]) and more"
        default: return "\(mix.artists.prefix(2).joined(separator: ", ")) and more"
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
        NavigationLink(value: Route.songList(title: title, subtitle: caption, songs: mix.songs)) {
            VStack(alignment: .leading, spacing: 0) {
                coverRow
                    .padding(.bottom, 24)
                Text(mix.isPersonal ? "Made for you" : "New here")
                    .font(.scaled(.caption).weight(.semibold))
                    .textCase(.uppercase)
                    .foregroundStyle(.white.opacity(0.7))
                Text(title)
                    .font(.scaled(.largeTitle).bold())
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                HStack(spacing: 16) {
                    Text(caption)
                        .font(.scaled(.subheadline))
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    // Room for the play button, which sits over the card rather than inside the link.
                    Color.clear.frame(width: Self.playSize, height: Self.playSize)
                }
            }
            .padding(Self.padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background { MixBackground(colors: meshColors, isAnimating: !reduceMotion) }
            .clipShape(shape)
            .overlay(shape.strokeBorder(.white.opacity(0.08), lineWidth: 0.5))
            .contentShape(shape)
        }
        .buttonStyle(PressReporting(isPressed: $isPressed))
        .overlay(alignment: .bottomTrailing) {
            Button {
                taps += 1
                player.play(mix.songs)
            } label: {
                Image(systemName: "play.fill")
                    .font(.scaled(.title3).weight(.semibold))
                    .frame(width: Self.playSize, height: Self.playSize)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .padding(Self.padding)
            .accessibilityLabel("Play \(title)")
            .sensoryFeedback(.impact(weight: .medium), trigger: taps)
        }
        // The card and its play button press down together, as one object.
        .scaleEffect(isPressed ? 0.97 : 1)
        .animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.7), value: isPressed)
        .environment(\.colorScheme, .dark)
        .task(id: covers) {
            // The covers are already loaded for the row, so these come from the cache.
            for (index, cover) in covers.enumerated() where index < palettes.count {
                await palettes[index].load(cover)
            }
        }
        .accessibilityElement(children: .contain)
    }

    /// Up to three covers overlapping left to right, the first on top; empty slots while
    /// there are none, so the card keeps its height.
    @ViewBuilder
    private var coverRow: some View {
        let covers = covers
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        HStack(spacing: -coverSize * 0.3) {
            if covers.isEmpty {
                // One flat shape, each slot cut out of the one behind it, so the overlaps
                // don't stack translucent grey and shadows into darker patches.
                ForEach(0..<3, id: \.self) { index in
                    shape.fill(.white)
                        .frame(width: coverSize, height: coverSize)
                        .background { shape.padding(-3).blendMode(.destinationOut) }
                        .zIndex(Double(-index))
                }
            } else {
                ForEach(covers.indices, id: \.self) { index in
                    // Opaque under the image, so a cover still loading hides the one behind it.
                    ArtworkView(artwork: covers[index], size: coverSize, cornerRadius: 12)
                        .background(Color(white: 0.22), in: shape)
                        .shadow(color: .black.opacity(0.3), radius: 10, y: 5)
                        .zIndex(Double(-index))
                }
            }
        }
        .compositingGroup()
        .opacity(covers.isEmpty ? 0.16 : 1)
        .accessibilityHidden(true)
    }
}

/// The mix card's colours, their inner points drifting slowly so the colours move.
private struct MixBackground: View {
    let colors: [Color]
    let isAnimating: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20, paused: !isAnimating)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let a = Float(sin(t * 0.3)) * 0.1, b = Float(cos(t * 0.23)) * 0.1
            MeshGradient(width: 3, height: 3, points: [
                [0, 0], [0.5 + a * 0.6, 0], [1, 0],
                [0, 0.5 + b * 0.6], [0.55 + a, 0.45 + b], [1, 0.5 - a * 0.6],
                [0, 1], [0.5 - b * 0.6, 1], [1, 1],
            ], colors: colors)
        }
        .animation(.easeInOut(duration: 0.8), value: colors)
    }
}

/// Reports the press instead of drawing it, so a view around the button (the mix card
/// with its play button) can press down as a whole.
private struct PressReporting: ButtonStyle {
    @Binding var isPressed: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .onChange(of: configuration.isPressed) { _, pressed in isPressed = pressed }
    }
}

// MARK: - Songs for you

/// Songs recommended from what the listener plays. A view of its own so that Suggest Less, on the
/// song or its artist, takes it out at once without drawing the whole page again.
struct SongsForYouShelf: View {
    let songs: [Song]
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player

    private static let title = "Songs for you"
    private static let strapline = "Picked from your listening"

    var body: some View {
        let songs = songs.filter { !library.notInterested.hides($0) }
        if songs.count >= HomeModel.SongsForYou.minimum {
            let seeAll = Route.songList(title: Self.title, subtitle: Self.strapline, songs: songs)
            #if os(macOS)
            MacShelf(title: Self.title, subtitle: Self.strapline, seeAll: seeAll) {
                ForEach(Array(songs.enumerated()), id: \.element.id) { index, song in
                    Button { player.play(songs, startAt: index) } label: {
                        MacCoverCard(artwork: song.artwork, title: song.title, subtitle: song.artistLine,
                                     onPlay: { player.play(songs, startAt: index) }, song: song)
                    }
                    .buttonStyle(.plain)
                    .contextMenu { SongMenuItems(song: song) }
                }
            }
            #else
            ShelfView(title: Self.title, strapline: Self.strapline, seeAll: seeAll) {
                ForEach(Array(songs.enumerated()), id: \.element.id) { index, song in
                    Button { player.play(songs, startAt: index) } label: {
                        CoverCard(artwork: song.artwork, title: song.title, subtitle: song.artistLine, width: 156, song: song)
                    }
                    .buttonStyle(.plain)
                    .songMenu(song)
                }
            }
            #endif
        }
    }
}
