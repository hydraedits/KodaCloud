import KodaCore
import SwiftUI

@MainActor
@Observable
final class SearchModel {
    typealias Scope = SearchScope

    var query = "" {
        didSet { if query != oldValue { generation = UUID() } }
    }
    var submitted: String?
    var filter: SearchFilter = .all {
        didSet { if filter != oldValue { generation = UUID() } }
    }
    var scope: Scope = .catalog {
        didSet {
            guard scope != oldValue else { return }
            generation = UUID()
            filter = scope.normalized(filter)
            suggestions = []
            results = nil
            soundCloudResults = nil
        }
    }
    private var generation = UUID()
    private(set) var suggestions: [String] = []
    private(set) var results: LoadState<SearchResults>?
    private(set) var soundCloudResults: LoadState<[Song]>?
    private let guestSoundCloud = SoundCloudClient()
    /// Last launch's moods first, so the tiles are there at once; refreshed once per model.
    private(set) var moods: [Mood] = SearchModel.launchMoods
    private var moodsFresh = false

    private static let launchMoods = Snapshot.load([Mood].self, "moods") ?? []

    /// Two covers from each mood's own page, for its tile, as Music's category tiles carry art;
    /// asked for as tiles come into view, one page at a time, and kept between launches.
    private(set) var moodCovers: [String: [Artwork]] = SearchModel.launchCovers
    private var coversAsked: Set<String> = []
    private var coverQueue: Task<Void, Never>?
    private static let launchCovers = Snapshot.load([String: [Artwork]].self, "mood-covers") ?? [:]

    func loadCovers(for mood: Mood, music: YouTubeMusic) async {
        guard moodCovers[mood.id] == nil, coversAsked.insert(mood.id).inserted else { return }
        let previous = coverQueue
        let task = Task { [weak self] in
            await previous?.value
            let page = try? await music.mood(mood)
            var covers = Array((page?.shelves.flatMap(\.items) ?? []).compactMap(\.artwork).prefix(2))
            // Some category pages contain navigation only. Their playlist search still gives
            // relevant cover art instead of leaving the whole category grid blank.
            if covers.isEmpty, let results = try? await music.search(mood.title, filter: .playlists) {
                covers = Array(results.playlists.compactMap(\.artwork).prefix(2))
            }
            guard let self, !covers.isEmpty else { return }
            withAnimation(.smooth) { self.moodCovers[mood.id] = covers }
            Snapshot.save(self.moodCovers, "mood-covers")
        }
        coverQueue = task
        await task.value
    }

    func loadMoods(music: YouTubeMusic) async {
        guard !moodsFresh, let explore = try? await music.explore() else { return }
        let fresh = explore.moods.filter { $0.browseId != "FEmusic_home" }
        moodsFresh = true
        guard !fresh.isEmpty else { return }
        if fresh != moods { moods = fresh }
        Snapshot.save(fresh, "moods")
    }

    func suggest(music: YouTubeMusic) async {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let scope = scope
        guard scope != .library, scope != .soundcloud, !text.isEmpty, submitted != text else {
            suggestions = []
            return
        }
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled, let found = try? await music.suggestions(text) else { return }
        guard self.scope == scope, query.trimmingCharacters(in: .whitespacesAndNewlines) == text else { return }
        suggestions = Array(found.prefix(8))
    }

    func search(_ text: String, music: YouTubeMusic) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        query = trimmed
        submitted = trimmed
        suggestions = []
        await run(music: music)
    }

    private enum ProviderResult: Sendable {
        case youtube(SearchResults?)
        case soundcloud([Song]?)
    }

    func run(music: YouTubeMusic) async {
        guard let submitted, query.trimmingCharacters(in: .whitespacesAndNewlines) == submitted else { return }
        let request = MusicSearchRequest(query: submitted, scope: scope, filter: filter)
        let token = UUID()
        generation = token
        results = request.searchesYouTube ? .loading : nil
        soundCloudResults = request.searchesSoundCloud ? .loading : nil
        let soundCloud = guestSoundCloud
        // Each provider can finish independently; a slow or failed one must not hold up the other.
        await withTaskGroup(of: ProviderResult.self) { group in
            if request.searchesYouTube {
                group.addTask { .youtube(try? await music.search(request.query, filter: request.filter)) }
            }
            if request.searchesSoundCloud {
                group.addTask { .soundcloud(try? await soundCloud.search(request.query)) }
            }
            for await response in group {
                guard generation == token, !Task.isCancelled else { group.cancelAll(); return }
                switch response {
                case .youtube(let found):
                    results = found.map { .loaded($0) } ?? .failed("YouTube could not be reached. Try again.")
                case .soundcloud(let found):
                    soundCloudResults = found.map { .loaded($0) } ?? .failed("SoundCloud could not be reached. Try again.")
                }
            }
        }
    }

    func clear() {
        generation = UUID()
        submitted = nil
        results = nil
        soundCloudResults = nil
        filter = scope.normalized(.all)
    }
}

struct SearchView: View {
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    @State private var model = SearchModel()
    /// Searching keeps the sources and results up but puts the keyboard away, as Music does.
    @FocusState private var fieldFocused: Bool

    var body: some View {
        @Bindable var model = model
        Group {
            if model.scope == .library, !model.query.trimmingCharacters(in: .whitespaces).isEmpty {
                LibrarySearchResults(query: model.query)
            } else if model.submitted != nil, model.query == model.submitted {
                SearchResultsView(model: model)
            } else if !model.query.isEmpty {
                suggestionsList
            } else {
                SearchLanding(model: model, submit: submit)
            }
        }
        .tabPageTitle("Search")
        #if os(iOS)
        .searchable(text: $model.query, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: model.scope == .library ? "Your Library" : "Songs, artists, albums or a link")
        #else
        .searchable(text: $model.query, prompt: model.scope == .library ? "Your Library" : "Songs, artists, albums or a link")
        #endif
        .searchFocused($fieldFocused)
        .safeAreaInset(edge: .top, spacing: 0) {
            let hasResults = model.submitted != nil && model.query == model.submitted && model.scope != .library
            if fieldFocused || (!model.query.isEmpty && !hasResults) {
                SearchSourcePicker(selection: $model.scope)
                    .padding(.vertical, 6)
                    .background(.bar)
            } else if hasResults {
                SearchCategoryPicker(selection: $model.filter, filters: model.scope.filters)
                    .padding(.vertical, 6)
                    .background(.bar)
            }
        }
        .onChange(of: [model.scope.rawValue, model.filter.rawValue]) {
            Task { await model.run(music: app.music) }
        }
        .onSubmit(of: .search) { submit(model.query) }
        .onChange(of: model.query) { _, text in
            if text.isEmpty { model.clear() }
        }
        .task(id: [model.query, model.scope.rawValue]) { await model.suggest(music: app.music) }
        .task { await model.loadMoods(music: app.music) }
    }

    private func submit(_ text: String) {
        // A pasted YouTube link opens what it points at instead of searching for the URL.
        if let link = YouTubeLink(text: text) {
            model.query = ""
            app.openLink(link)
            return
        }
        // The library's matches are already showing as you type.
        guard model.scope != .library else { return }
        fieldFocused = false
        if app.settings.savesSearchHistory { library.recordSearch(text) }
        Task { await model.search(text, music: app.music) }
    }

    private var suggestionsList: some View {
        List {
            if model.scope == .soundcloud {
                Button { submit(model.query) } label: { Label("Search SoundCloud for “\(model.query)”", systemImage: "magnifyingglass") }
            }
            if let link = YouTubeLink(text: model.query) {
                Button { submit(model.query) } label: {
                    Label(link.openTitle, systemImage: "link")
                        .font(.scaled(.body).weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                }
            }
            ForEach(model.suggestions, id: \.self) { suggestion in
                Button { submit(suggestion) } label: {
                    Label(suggestion, systemImage: "magnifyingglass")
                        .foregroundStyle(.primary)
                }
            }
        }
        .listStyle(.plain)
    }
}

/// Before anything is typed: Moods & genres while Search is at rest, and the recent searches
/// only once the field is tapped, as Music's "Recently Searched".
private struct SearchLanding: View {
    let model: SearchModel
    let submit: (String) -> Void
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    @Environment(\.isSearching) private var isSearching

    var body: some View {
        ZStack {
            if isSearching {
                recent.transition(.opacity)
            } else {
                moods.transition(.opacity)
            }
        }
        .animation(.smooth(duration: 0.25), value: isSearching)
    }

    private var recent: some View {
        List {
            if !library.searches.isEmpty {
                Section {
                    ForEach(library.searches.prefix(12), id: \.self) { query in
                        Button { submit(query) } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "clock.arrow.circlepath").foregroundStyle(.secondary)
                                Text(query).foregroundStyle(.primary)
                                Spacer()
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .swipeActions {
                            Button("Remove", systemImage: "trash", role: .destructive) { library.removeSearch(query) }
                        }
                    }
                } header: {
                    HStack {
                        Text("Recently Searched")
                            .font(.scaled(.title3).bold())
                            .foregroundStyle(.primary)
                        Spacer()
                        Button("Clear") { library.clearSearches() }
                            .font(.scaled(.subheadline))
                            .foregroundStyle(.red)
                    }
                    .textCase(nil)
                }
            }
        }
        .listStyle(.plain)
        .scrollDismissesKeyboard(.immediately)
    }

    private var moods: some View {
        ScrollView {
            if !model.moods.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    SectionHeader(title: "Moods & genres")
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                        ForEach(model.moods) { mood in
                            NavigationLink(value: Route.mood(mood)) { MoodTile(mood: mood, covers: model.moodCovers[mood.id] ?? []) }
                                .buttonStyle(.plain)
                                .task { await model.loadCovers(for: mood, music: app.music) }
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
            }
        }
    }
}

/// A full-cover mood tile with a readable label over the artwork.
struct MoodTile: View {
    let title: String
    var covers: [Artwork] = []

    init(mood: Mood, covers: [Artwork] = []) {
        title = mood.title
        self.covers = covers
    }

    init(title: String) { self.title = title }

    private var hue: Double {
        let hash = title.unicodeScalars.reduce(UInt32(5381)) { ($0 &<< 5) &+ $1.value }
        return Double(hash % 360) / 360
    }

    var body: some View {
        Text(title)
            .font(.scaled(.headline).bold())
            .foregroundStyle(.white)
            .multilineTextAlignment(.leading)
            .lineLimit(3)
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 112, alignment: .topLeading)
            .background {
                ZStack {
                    LinearGradient(colors: [Color(hue: hue, saturation: 0.6, brightness: 0.75),
                                            Color(hue: hue + 0.06, saturation: 0.75, brightness: 0.5)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    if let cover = covers.first {
                        ArtworkView(artwork: cover, size: 240, cornerRadius: 0, fillsFrame: true)
                    }
                    LinearGradient(colors: [.black.opacity(0.6), .black.opacity(0.12)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                }
            }
            .clipShape(.rect(cornerRadius: 14, style: .continuous))
    }
}

struct SearchResultsView: View {
    @Bindable var model: SearchModel
    @Environment(AppModel.self) private var app
    @Environment(Player.self) private var player

    var body: some View {
        List {
            if let results = model.results {
                if model.scope == .catalog { SectionHeader(title: "YouTube Music").listRowSeparator(.hidden) }
                AsyncContent(state: results, retry: { await model.run(music: app.music) }) { found in
                    if found.isEmpty { ContentUnavailableView.search(text: model.submitted ?? "") }
                    else { content(found) }
                }
            }
            if let uploads = model.soundCloudResults {
                Section {
                    AsyncContent(state: uploads, retry: { await model.run(music: app.music) }) { songs in
                        if songs.isEmpty { Text("No SoundCloud tracks found.").foregroundStyle(.secondary) }
                        ForEach(Array(songs.prefix(model.scope == .soundcloud ? 40 : 5))) { song in
                            SongRow(song: song) { player.play([song]) }
                        }
                    }
                } header: {
                    if model.scope == .catalog {
                        Button { model.scope = .soundcloud } label: {
                            HStack {
                                Text("SoundCloud")
                                Spacer()
                                Image(systemName: "chevron.right")
                            }
                        }
                        .foregroundStyle(.primary)
                        .accessibilityLabel("Show all SoundCloud results")
                    }
                }
            }

        }
        .listStyle(.plain)
        .scrollDismissesKeyboard(.immediately)
    }

    @ViewBuilder
    private func content(_ found: SearchResults) -> some View {
        switch model.filter {
        case .all: allResults(found)
        case .songs: songList(found.songs + found.videos)
        case .albums: grid(found.albums.map(MusicItem.album))
        case .artists: artistList(found.artists)
        case .playlists: grid(found.playlists.map(MusicItem.playlist))
        }
    }

    @ViewBuilder
    private func allResults(_ found: SearchResults) -> some View {
        if let top = found.top { TopResultCard(item: top, songs: found.topSongs) }
        if !found.songs.isEmpty {
            Section("Songs") {
                ForEach(found.songs.prefix(5)) { song in
                    SongRow(song: song) { player.startRadio(from: song) }
                }
            }
        }
        if !found.albums.isEmpty {
            ShelfView(title: "Albums") {
                ForEach(found.albums) { album in ItemCard(item: .album(album), width: 140) { _ in } }
            }
            .listRowInsets(EdgeInsets()).listRowSeparator(.hidden)
        }
        if !found.artists.isEmpty {
            ShelfView(title: "Artists") {
                ForEach(found.artists) { artist in ItemCard(item: .artist(artist), width: 125) { _ in } }
            }
            .listRowInsets(EdgeInsets()).listRowSeparator(.hidden)
        }
        if !found.playlists.isEmpty {
            ShelfView(title: "Playlists") {
                ForEach(found.playlists) { playlist in ItemCard(item: .playlist(playlist), width: 140) { _ in } }
            }
            .listRowInsets(EdgeInsets()).listRowSeparator(.hidden)
        }
        if !found.videos.isEmpty {
            Section("Videos") {
                ForEach(found.videos.prefix(4)) { song in
                    SongRow(song: song) { player.startRadio(from: song) }
                }
            }
        }
    }

    private func songList(_ songs: [Song]) -> some View {
        ForEach(Array(songs.enumerated()), id: \.offset) { _, song in SongRow(song: song) { player.startRadio(from: song) } }
    }

    private func artistList(_ artists: [ArtistSummary]) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(artists) { artist in
                NavigationLink(value: Route.artist(artist)) {
                    HStack(spacing: 14) {
                        ArtworkView(artwork: artist.artwork, size: 56, circle: true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(artist.name).font(.scaled(.body)).foregroundStyle(.primary)
                            if let subtitle = artist.subtitle {
                                Text(subtitle).font(.scaled(.subheadline)).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                    }
                    .padding(.vertical, 6)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 20)
    }

    private func grid(_ items: [MusicItem]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 200), spacing: 16, alignment: .top)], spacing: 20) {
            ForEach(items) { item in
                ItemCard(item: item, width: 160) { player.startRadio(from: $0) }
            }
        }
        .padding(.horizontal, 20)
    }
}

struct SearchSourcePicker: View {
    @Binding var selection: SearchScope

    var body: some View {
        SearchPills(items: SearchScope.allCases, selection: $selection, title: { $0.title })
            .accessibilityLabel("Search In")
    }
}

private struct SearchCategoryPicker: View {
    @Binding var selection: SearchFilter
    let filters: [SearchFilter]

    var body: some View {
        SearchPills(items: filters, selection: $selection, title: { $0.title })
            .accessibilityLabel("Result Type")
    }
}

private struct SearchPills<Item: Identifiable & Hashable>: View {
    let items: [Item]
    @Binding var selection: Item
    let title: (Item) -> String

    var body: some View {
        GlassEffectContainer(spacing: 4) {
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(items) { item in
                        pill(item)
                            .buttonBorderShape(.capsule)
                            .accessibilityAddTraits(selection == item ? .isSelected : [])
                    }
                }
            }
            .scrollIndicators(.hidden)
            .contentMargins(.horizontal, 20, for: .scrollContent)
        }
        .sensoryFeedback(.selection, trigger: selection)
    }

    @ViewBuilder
    private func pill(_ item: Item) -> some View {
        let button = Button { selection = item } label: {
            Text(title(item))
                .font(.scaled(.subheadline).weight(.medium))
                .padding(.horizontal, 5)
                .fixedSize()
        }
        if selection == item {
            button.buttonStyle(.glassProminent).tint(.accentColor)
        } else {
            button.buttonStyle(.glass)
        }
    }

}

extension SearchScope {
    var title: String {
        switch self {
        case .catalog: "All"
        case .youtube: "YouTube"
        case .soundcloud: "SoundCloud"
        case .library: "Library"
        }
    }
}

extension SearchFilter {
    var title: String {
        switch self {
        case .all: "All"
        case .songs: "Songs"
        case .albums: "Albums"
        case .artists: "Artists"
        case .playlists: "Playlists"
        }
    }
}

/// The first result, large, with the songs YouTube offers alongside it.
private struct TopResultCard: View {
    let item: MusicItem
    let songs: [Song]
    @Environment(AppModel.self) private var app
    @Environment(Player.self) private var player
    /// An artist's Apple Music portrait, moving in their circle when Apple has one.
    @State private var apple: AppleArtist?

    var body: some View {
        Group {
            SectionHeader(title: "Top result")
            if let route = Route(item) {
                NavigationLink(value: route) { header }
                    .buttonStyle(.plain)
            } else if case .song(let song) = item {
                Button { player.startRadio(from: song) } label: { header }
                    .buttonStyle(.plain)
            }
            ForEach(Array(songs.enumerated()), id: \.element.id) { index, song in
                SongRow(song: song) { player.play(songs, startAt: index) }
            }
        }
        .task(id: item.id) {
            // The songs offered beside the artist are theirs: enough to find their Apple artist.
            guard case .artist(let artist) = item, app.settings.animatedArt != .off else { return }
            apple = await app.appleArtist(artist, titles: songs.map(\.title))
        }
    }

    private var header: some View {
        HStack(spacing: 16) {
            if case .artist(let artist) = item {
                ArtworkView(artwork: item.artwork, size: 84, circle: true)
                    .overlay { MotionLoop(covers: apple?.motion, shape: .square).clipShape(.circle) }
                    .zoomSource(.artist(artist), shape: RoundedRectangle(cornerRadius: 42))
            } else {
                ArtworkView(artwork: item.artwork, size: 84, cornerRadius: 10)
                    .zoomSource(Route(item))
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(item.title).font(.scaled(.title3).bold()).foregroundStyle(.primary).lineLimit(2)
                Text(kind).font(.scaled(.subheadline)).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(14)
        .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 18, style: .continuous))
        .contentShape(.rect)
    }

    private var kind: String {
        switch item {
        case .artist(let a): ["Artist", a.subtitle].compactMap { $0 }.joined(separator: " · ")
        case .album(let a): a.cardSubtitle
        case .playlist(let p): ["Playlist", p.subtitle].compactMap { $0 }.joined(separator: " · ")
        case .song(let s): ["Song", s.artistLine].joined(separator: " · ")
        }
    }
}

extension YouTubeLink {
    /// The row offered when a link is pasted into search.
    var openTitle: String {
        switch self {
        case .song: "Play Song from Link"
        case .album: "Open Album from Link"
        case .playlist: "Open Playlist from Link"
        case .artist: "Open Artist from Link"
        }
    }
}
