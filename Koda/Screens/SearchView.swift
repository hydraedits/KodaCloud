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
            matches = []
            results = nil
            soundCloudResults = nil
        }
    }
    private var generation = UUID()
    private(set) var suggestions: [String] = []
    /// The songs, artists and albums YouTube already means by what is typed, to open without
    /// sending the search.
    private(set) var matches: [MusicItem] = []
    /// Answers to what was typed lately, newest last: deleting a letter shows the last one at once.
    @ObservationIgnored private var suggested: [(text: String, found: SearchSuggestions)] = []
    private(set) var results: LoadState<SearchResults>?
    private(set) var soundCloudResults: LoadState<[Song]>?
    private let guestSoundCloud = SoundCloudClient()
    /// Last launch's moods first, or before there was one the app's own, so the tiles are there at
    /// once; refreshed once per model.
    private(set) var moods: [Mood] = SearchModel.savedMoods ?? BrowseCategories.standard
    /// The tiles are the app's own, which YouTube's list may replace.
    @ObservationIgnored private var isStandIn = SearchModel.savedMoods == nil
    private var moodsFresh = false

    /// The categories as last launch left them, or as `Preloader` found them on a first one.
    static var savedMoods: [Mood]? = {
        let saved = BrowseCategories.visible(Snapshot.load([Mood].self, "moods") ?? [])
        return saved.isEmpty ? nil : saved
    }()

    init() {
        #if DEBUG
        if UITestConfiguration.enabled {
            moods = (0..<24).map { Mood(title: "Category \($0 + 1)", browseId: "ui-category-\($0)", params: nil) }
            moodsFresh = true
        }
        #endif
    }

    func loadMoods(music: YouTubeMusic) async {
        guard !moodsFresh, let explore = try? await music.explore() else { return }
        let fresh = BrowseCategories.visible(explore.moods)
        moodsFresh = true
        guard !fresh.isEmpty else { return }
        Snapshot.save(fresh, "moods")
        // A list seen before stays as it is until the next launch, rather than moving its tiles
        // under the finger; only the app's own gives way to YouTube's.
        if isStandIn, fresh != moods { moods = fresh }
        isStandIn = false
    }

    func suggest(music: YouTubeMusic) async {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let scope = scope
        guard scope != .library, scope != .soundcloud, !text.isEmpty, submitted != text else {
            suggestions = []
            matches = []
            return
        }
        if let known = suggested(for: text) { return show(known) }
        // Long enough for the next letter of a word typed quickly, which cancels this.
        try? await Task.sleep(for: .milliseconds(120))
        guard !Task.isCancelled, let found = try? await music.searchSuggestions(text) else { return }
        remember(found, for: text)
        guard self.scope == scope, submitted != text, query.trimmingCharacters(in: .whitespacesAndNewlines) == text else { return }
        show(found)
    }

    private func show(_ found: SearchSuggestions) {
        suggestions = Array(found.queries.prefix(8))
        matches = found.items
    }

    private func suggested(for text: String) -> SearchSuggestions? {
        suggested.last { $0.text.caseInsensitiveCompare(text) == .orderedSame }?.found
    }

    private func remember(_ found: SearchSuggestions, for text: String) {
        suggested.removeAll { $0.text.caseInsensitiveCompare(text) == .orderedSame }
        suggested.append((text, found))
        if suggested.count > 40 { suggested.removeFirst() }
    }

    /// `saves`: whether the results may be kept on disk, as the search history is.
    func search(_ text: String, music: YouTubeMusic, library: Library, saves: Bool) async {
        savesResults = saves
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        query = trimmed
        submitted = trimmed
        suggestions = []
        matches = []
        await run(music: music, library: library)
    }

    @ObservationIgnored private var savesResults = false

    private enum ProviderResult: Sendable {
        case suggested(SearchSuggestions?)
        case youtube(SearchResults?)
        case youtubeSongs(SearchResults?)
        case soundcloud([Song]?)
    }

    func run(music: YouTubeMusic, library: Library) async {
        guard let submitted, query.trimmingCharacters(in: .whitespacesAndNewlines) == submitted else { return }
        #if DEBUG
        if UITestConfiguration.enabled, submitted == "ui navigation", scope == .youtube {
            generation = UUID()
            var fixture = SearchResults.empty
            fixture.albums = (1...12).map { AlbumSummary(id: "ui-album-\($0)", title: "Test Album \($0)", artistLine: "Test Artist") }
            fixture.artists = (1...20).map { ArtistSummary(id: "ui-artist-\($0)", name: "Test Artist \($0)") }
            fixture.playlists = (1...16).map { PlaylistSummary(id: "ui-playlist-\($0)", title: "Test Playlist \($0)") }
            results = .loaded(fixture)
            soundCloudResults = nil
            return
        }
        #endif
        let request = MusicSearchRequest(query: submitted, scope: scope, filter: filter)
        let token = UUID()
        generation = token
        let soundCloud = guestSoundCloud
        let saves = savesResults
        // Read and ranked off the main thread: it goes through everything the listener ever
        // played, for each answer that comes in.
        let personal = Task.detached(priority: .userInitiated) { [liked = library.liked, recent = library.recent, stats = library.songStats] in
            SearchPersonalization(liked: liked, history: recent + stats.values.sorted { $0.lastPlayed > $1.lastPlayed }.map(\.song),
                                  playCounts: stats.mapValues(\.plays))
        }
        @Sendable func ranked(_ found: SearchResults) async -> SearchResults {
            await Task.detached(priority: .userInitiated) {
                SearchRanking.results(found, query: request.query, filter: request.filter, personal: await personal.value)
            }.value
        }
        let needsSongs = request.searchesYouTube && request.filter == .all && request.query.split(whereSeparator: \.isWhitespace).count >= 2
        // The same search from last time, at once, with the songs that were asked for beside it.
        let known = request.searchesYouTube ? await music.known(.search(request.query, filter: request.filter)) : nil
        let knownSongs = known != nil && needsSongs ? await music.known(.search(request.query, filter: .songs)) : nil
        guard generation == token else { return }
        soundCloudResults = request.searchesSoundCloud ? .loading : nil
        if let known {
            let shown = await ranked(SearchRanking.combining(known.page, songs: knownSongs?.page))
            guard generation == token else { return }
            results = .loaded(shown)
        } else {
            results = request.searchesYouTube ? .loading : nil
        }
        // Seen today, what shows stays as it is, and the newer answer is there the next time.
        let changes = known.map { $0.date < .now.addingTimeInterval(-86_400) } ?? true
        let asksYouTube = request.searchesYouTube && !(known?.isFresh == true && (!needsSongs || knownSongs?.isFresh == true))
        let suggested = suggested(for: request.query)
        var youtubeBase: SearchResults?
        var youtubeSongs: SearchResults?
        var youtubeFinished = false
        var songsFinished = !needsSongs
        // Provider responses remain independent. A Songs request can find an exact recording
        // omitted from All's initial card, without waiting for either provider's other results.
        await withTaskGroup(of: ProviderResult.self) { group in
            if asksYouTube {
                group.addTask { .youtube(try? await music.results(for: request.query, filter: request.filter, saves: saves)) }
                if needsSongs { group.addTask { .youtubeSongs(try? await music.results(for: request.query, filter: .songs, saves: saves)) } }
                // The suggestions answer several times sooner, and lead with what the search will.
                if known == nil, request.filter == .all {
                    group.addTask {
                        if let suggested { return .suggested(suggested) }
                        return .suggested(try? await music.searchSuggestions(request.query))
                    }
                }
            }
            if request.searchesSoundCloud {
                group.addTask { .soundcloud(try? await soundCloud.search(request.query)) }
            }
            for await response in group {
                guard generation == token, !Task.isCancelled else { group.cancelAll(); return }
                switch response {
                case .suggested(let found):
                    guard let found, !found.items.isEmpty, youtubeBase == nil, youtubeSongs == nil else { continue }
                    remember(found, for: request.query)
                    let shown = await ranked(found.results)
                    guard generation == token else { group.cancelAll(); return }
                    results = .loaded(shown)
                    continue
                case .youtube(let found):
                    youtubeBase = found
                    youtubeFinished = true
                case .youtubeSongs(let found):
                    youtubeSongs = found
                    songsFinished = true
                case .soundcloud(let found):
                    guard let found else { soundCloudResults = .failed("SoundCloud could not be reached. Try again."); continue }
                    let shown = await Task.detached(priority: .userInitiated) {
                        SearchRanking.songs(found, query: request.query, personal: await personal.value, source: .soundcloud)
                    }.value
                    guard generation == token else { group.cancelAll(); return }
                    soundCloudResults = .loaded(shown)
                    continue
                }
                let finished = youtubeFinished && songsFinished
                guard changes else { continue }
                if youtubeBase != nil || youtubeSongs != nil {
                    // Over something already showing, wait for both and change it once.
                    guard finished || results?.value == nil else { continue }
                    let shown = await ranked(SearchRanking.combining(youtubeBase, songs: youtubeSongs))
                    guard generation == token else { group.cancelAll(); return }
                    if results?.value != shown { results = .loaded(shown) }
                } else if finished, results?.value == nil {
                    results = .failed("YouTube could not be reached. Try again.")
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
    @State private var searchActive = false
    @State private var isClosingSearch = false
    @FocusState private var fieldFocused: Bool
    @State private var headerHeight: CGFloat = 112
    @State private var landingOffset: CGFloat = 0
    @State private var searchOffset: CGFloat = 0
    @State private var titleHeight: CGFloat = 58
    /// The header keeps drawing until it has crossed the status bar too (phone only; the Mac has none).
    private var statusBarHeight: CGFloat {
        #if os(iOS)
        StatusBarEdgeEffect.statusBarHeight
        #else
        0
        #endif
    }
    @State private var returnScope: SearchScope?
    @State private var returnFilter: SearchFilter = .all
    /// The search layer (recent searches, suggestions, results) shows over the categories.
    @State private var showsSearch = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var headerTravel: CGFloat {
        min(max(0, showsSearch ? searchOffset : landingOffset), searchActive ? 0 : titleHeight)
    }

    var body: some View {
        @Bindable var model = model
        // Two layers, as in Music: the categories stay built under search, which fades over them on
        // its own background. Rebuilt on each close, the list had to fade out to black first, then
        // the categories came back in one by one. Only search fades: faded too, the categories' colours
        // washed through their portraits.
        ZStack {
            List { SearchLanding(model: model, active: false, submit: submit) }
                .modifier(SearchPageList(headerHeight: headerHeight) { landingOffset = $0 })
                // Runs on under the keyboard, so the categories show as it leaves, not a black band.
                .ignoresSafeArea(.keyboard)
                // The hidden layer doesn't scroll, so the scroll thumb follows the one in front.
                .scrollDisabled(showsSearch)
                .allowsHitTesting(!showsSearch)
                .accessibilityHidden(showsSearch)
            // Search's own backing, under the keyboard too, so the categories don't show through it.
            Rectangle().fill(.background).ignoresSafeArea()
                .opacity(showsSearch ? 1 : 0)
                .allowsHitTesting(false)
            List {
                if model.scope == .library, !model.query.isEmpty {
                    LibrarySearchResults(query: model.query)
                } else {
                    Section {
                        if model.submitted != nil, model.query == model.submitted {
                            SearchResultsView(model: model, showSoundCloud: showSoundCloud)
                        } else if !model.query.isEmpty {
                            suggestionsRows
                        } else {
                            SearchLanding(model: model, active: true, submit: submit)
                        }
                    }
                    // The implicit plain-List section exposed a top hairline on overscroll.
                    // Hide that decoration; dividers between actual results remain native.
                    .listSectionSeparator(.hidden, edges: .top)
                }
            }
            .modifier(SearchPageList(headerHeight: headerHeight) { searchOffset = $0 })
            .scrollDismissesKeyboard(.interactively)
            .scrollDisabled(!showsSearch)
            .opacity(showsSearch ? 1 : 0)
            .allowsHitTesting(showsSearch)
            .accessibilityHidden(!showsSearch)
        }
        .overlay(alignment: .top) {
            VStack(spacing: 0) {
                Group {
                    if !searchActive && landingOffset < titleHeight + statusBarHeight {
                        TabPageHeader(title: "Search", topPadding: 0) { EmptyView() }
                            .padding(.bottom, 2)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                                if $0 > 0 { titleHeight = $0 }
                            }
                    } else {
                        // Keep the measured space while removing the outgoing title from
                        // both rendering and accessibility; the field stays mounted.
                        Color.clear.frame(height: titleHeight).accessibilityHidden(true)
                    }
                }
                    .frame(height: searchActive ? 0 : nil, alignment: .top)
                    .clipped().opacity(searchActive ? 0 : 1)
                    // The field docks after the title slot passes, while the title itself
                    // must keep moving through the status bar until it leaves the screen.
                    .offset(y: searchActive ? 0 : -max(0, landingOffset - titleHeight))
                    // The shared edge sits above this title as it travels under the
                    // status bar. A local mask here would cut it off before it can blur.
                    .allowsHitTesting(false)
                    .accessibilityHidden(searchActive || headerTravel >= titleHeight)
                searchControls.padding(.bottom, searchActive ? 10 : 6)
            }
            .background {
                if searchActive {
                    // A dark Liquid Glass pane backs the whole active header. Clip only
                    // this decorative pane so its bottom edge stays hard; controls remain free.
                    Color.clear
                        .glassEffect(.clear.tint(.black.opacity(0.45)), in: Rectangle())
                        .overlay { Color.black.opacity(0.2) }
                        .clipped()
                        .ignoresSafeArea(edges: .top)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headerHeight = $0 }
            .offset(y: -headerTravel)
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: searchActive)
        .scrollingTabRoot()
        .scrollEdgeEffectHidden(true, for: .top)
        .onChange(of: fieldFocused) { _, focused in
            guard focused else { return }
            // Reopening before dismissal completes starts an empty search too.
            // Otherwise unmasking the field could briefly restore the outgoing query.
            if isClosingSearch { model.query = ""; model.clear() }
            isClosingSearch = false
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.25)) { searchActive = true; showsSearch = true }
        }
        .onChange(of: [model.scope.rawValue, model.filter.rawValue]) {
            Task { await model.run(music: app.music, library: library) }
        }
        .onChange(of: model.scope) { _, scope in if scope != .soundcloud { returnScope = nil } }
        .onChange(of: model.query) { _, text in if text.isEmpty { model.clear() } }
        .onChange(of: app.roster.activeID) {
            // Discard the previous profile's results and preference snapshot immediately.
            fieldFocused = false
            isClosingSearch = false
            searchActive = false
            showsSearch = false
            returnScope = nil
            model.query = ""
            model.clear()
        }
        .task(id: [model.query, model.scope.rawValue]) { await model.suggest(music: app.music) }
        .task { await model.loadMoods(music: app.music) }
    }

    private var searchControls: some View {
        @Bindable var model = model
        let hasResults = model.submitted != nil && model.query == model.submitted && model.scope != .library
        // Keyed to searchActive (focus implies it), whose changes are animated: focus changes
        // arrive from UIKit unanimated, which made the bar vanish in one frame on Cancel.
        let showsSources = searchActive && (fieldFocused || !hasResults)
        // Not while closing: results stay up as they fade, but their filter bar leaves with the field.
        let showsCategories = searchActive && !showsSources && hasResults && model.scope.filters.count > 1
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(model.scope == .library ? "Your Library" : "Songs, artists, albums or a link", text: Binding(get: { isClosingSearch ? "" : model.query }, set: { isClosingSearch = false; model.query = $0 }))
                        .font(.scaled(.body))
                        .focused($fieldFocused)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                        .submitLabel(.search)
                        .onSubmit { submit(model.query) }
                        .accessibilityLabel("Search")
                    if !isClosingSearch && !model.query.isEmpty {
                        Button { model.query = ""; fieldFocused = true } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain).accessibilityLabel("Clear Search")
                    }
                }
                .padding(.horizontal, 12).frame(height: 44)
                .glassEffect(.regular.interactive(), in: .capsule)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("search.field-bar")
                // Kept in place and shrunk away rather than removed: glass drops out in one frame
                // when its view leaves, so the X would vanish while the field slides back.
                RoundHeaderButton(title: "Cancel Search", systemImage: "xmark", action: cancelSearch)
                    .scaleEffect(searchActive ? 1 : 0.01)
                    .opacity(searchActive ? 1 : 0)
                    .frame(width: searchActive ? 44 : 0)
                    .padding(.leading, searchActive ? 11 : 0)
                    .allowsHitTesting(searchActive)
                    .accessibilityHidden(!searchActive)
            }
            .padding(.horizontal, 20)
            if returnScope != nil, hasResults, !fieldFocused {
                Button(action: restoreResults) {
                    Label("All Results", systemImage: "chevron.left")
                        .font(.scaled(.subheadline).weight(.medium))
                        .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain).padding(.horizontal, 20).padding(.top, 8)
            }
            if showsCategories {
                SearchCategoryPicker(selection: $model.filter, filters: model.scope.filters)
                    .padding(.top, 10).transition(.opacity)
            } else {
                // Folded away under the field rather than removed, so it leaves with the field.
                SearchSourcePicker(selection: $model.scope)
                    .scaleEffect(y: showsSources ? 1 : 0.6, anchor: .top)
                    .opacity(showsSources ? 1 : 0)
                    .padding(.top, 10)
                    .frame(height: showsSources ? nil : 0, alignment: .top)
                    .clipped()
                    .allowsHitTesting(showsSources)
                    .accessibilityHidden(!showsSources)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: fieldFocused)
        .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: hasResults)
    }

    /// Leaving search: the field and title move back while the search layer fades into the
    /// categories under it. The field clears immediately; outgoing results survive their fade.
    private func cancelSearch() {
        // Empty the field immediately, retaining the outgoing results until their fade ends.
        isClosingSearch = true
        fieldFocused = false
        returnScope = nil
        guard !reduceMotion else {
            searchActive = false; showsSearch = false
            model.query = ""; model.clear()
            isClosingSearch = false
            return
        }
        // Explicitly animated, so the scope bar and the round X leave with the field.
        withAnimation(.smooth(duration: 0.3)) { searchActive = false; showsSearch = false } completion: {
            // Reopened during the fade: keep what the new search shows.
            guard !searchActive else { return }
            var quiet = Transaction()
            quiet.disablesAnimations = true
            withTransaction(quiet) { model.query = ""; model.clear(); isClosingSearch = false }
        }
    }

    private func restoreResults() {
        guard let scope = returnScope else { return }
        returnScope = nil
        model.scope = scope
        model.filter = returnFilter
    }

    private func showSoundCloud() {
        returnScope = model.scope
        returnFilter = model.filter
        model.scope = .soundcloud
    }

    private func submit(_ text: String) {
        isClosingSearch = false
        if let link = YouTubeLink(text: text) { model.query = ""; app.openLink(link); return }
        if let link = SpotifyLink(text: text) { model.query = ""; app.openSpotify(link.url); return }
        // A recent search or suggestion fills the field, so Library's live filter shows its matches too.
        if model.query != text { model.query = text }
        guard model.scope != .library else {
            fieldFocused = false
            if app.settings.savesSearchHistory, !text.trimmingCharacters(in: .whitespaces).isEmpty { library.recordSearch(text) }
            return
        }
        fieldFocused = false
        searchActive = true
        showsSearch = true
        if app.settings.savesSearchHistory { library.recordSearch(text) }
        Task { await model.search(text, music: app.music, library: library, saves: app.settings.savesSearchHistory) }
    }

    private var suggestionsRows: some View {
        Group {
            Button { submit(model.query) } label: {
                Label("Search for “\(model.query)”", systemImage: "magnifyingglass")
            }
            if let title = YouTubeLink(text: model.query)?.openTitle ?? SpotifyLink(text: model.query)?.openTitle {
                Button { submit(model.query) } label: { Label(title, systemImage: "link") }
            }
            // Few enough that the matches under them show above the keyboard.
            ForEach(model.suggestions.prefix(model.matches.isEmpty ? 8 : 4), id: \.self) { suggestion in
                Button { submit(suggestion) } label: {
                    Label(suggestion, systemImage: "magnifyingglass").foregroundStyle(.primary)
                }
            }
            ForEach(model.matches) { item in SearchMatchRow(item: item) }
        }
    }
}

/// What a search still being typed already means, to play or open without sending it.
private struct SearchMatchRow: View {
    let item: MusicItem
    @Environment(Player.self) private var player

    var body: some View {
        if case .song(let song) = item {
            SongRow(song: song) { player.startRadio(from: song) }
        } else if let route = Route(item) {
            NavigationLink(value: route) {
                HStack(spacing: 12) {
                    ArtworkView(artwork: item.artwork, size: 48, cornerRadius: 6, circle: isArtist)
                        .zoomSource(route, shape: RoundedRectangle(cornerRadius: isArtist ? 24 : 6, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title).font(.scaled(.body)).foregroundStyle(.primary).lineLimit(1)
                        Text(kind).font(.scaled(.subheadline)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .contextMenu { CollectionMenuItems(item: item) } preview: { CollectionPreview(item: item) }
        }
    }

    private var isArtist: Bool { if case .artist = item { true } else { false } }

    private var kind: String {
        switch item {
        case .artist: "Artist"
        case .album(let album): album.cardSubtitle
        case .playlist(let playlist): ["Playlist", playlist.subtitle].compactMap { $0 }.joined(separator: " · ")
        case .song(let song): song.artistLine
        }
    }
}

/// What both Search layers share: plain rows under the floating header, which follows the
/// scroll of whichever layer shows.
private struct SearchPageList: ViewModifier {
    let headerHeight: CGFloat
    let onScroll: (CGFloat) -> Void

    func body(content: Content) -> some View {
        content
            .listStyle(.plain)
            // Results open on a tap, as Music's do, without a disclosure arrow on each row.
            .navigationLinkIndicatorVisibility(.hidden)
            .environment(\.defaultMinListRowHeight, 0)
            .contentMargins(.top, headerHeight, for: .scrollContent)
            .scrollContentBackground(.hidden)
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { _, value in onScroll(value) }
    }
}

/// Direct List rows keep one scrolling page and native swipe actions beneath the search field.
private struct SearchLanding: View {
    let model: SearchModel
    let active: Bool
    let submit: (String) -> Void
    @Environment(Library.self) private var library
    @Environment(AppModel.self) private var app

    var body: some View {
        if active {
            if !library.searches.isEmpty {
                Group {
                    HStack {
                        Text("Recently Searched").font(.scaled(.headline))
                        Spacer()
                        Button("Clear") { library.clearSearches() }.buttonStyle(.plain).foregroundStyle(.red)
                    }
                    .listRowSeparator(.hidden)
                    ForEach(library.searches.prefix(12), id: \.self) { query in
                        Button { submit(query) } label: {
                            Label(query, systemImage: "clock.arrow.circlepath").foregroundStyle(.primary)
                        }
                        .swipeActions {
                            Button("Remove", systemImage: "trash", role: .destructive) { library.removeSearch(query) }
                        }
                    }
                }
            }
        } else {
            ForEach(Array(stride(from: 0, to: model.moods.count, by: 2)), id: \.self) { index in
                HStack(spacing: 12) {
                    category(model.moods[index], order: index)
                    if index + 1 < model.moods.count { category(model.moods[index + 1], order: index + 1) }
                    else { Color.clear.frame(maxWidth: .infinity) }
                }
                .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
                .listRowSeparator(.hidden)
            }
        }
    }

    private func category(_ mood: Mood, order: Int) -> some View {
        Button { app.open(.mood(mood)) } label: { MoodTile(mood: mood, order: order) }
            .buttonStyle(.plain).accessibilityLabel(mood.title)
    }
}

/// Artist portraits fill each card edge to edge; labels belong to the interface.
struct MoodTile: View {
    let title: String
    /// Place in its grid, so its page's portraits are looked up and shown top first.
    var order: Int?
    @State private var portraits = CategoryPortraits.shared
    @Environment(AppModel.self) private var app

    init(mood: Mood, order: Int? = nil) { title = mood.title; self.order = order }
    init(title: String) { self.title = title }

    private var artist: String? { BrowseCategories.portraitArtist(for: title) }

    private var color: Color {
        let hash = title.unicodeScalars.reduce(UInt32(5381)) { ($0 &<< 5) &+ $1.value }
        return Color(hue: Double(hash % 360) / 360, saturation: 0.65, brightness: 0.7)
    }

    private var label: some View {
        Text(title)
            .font(.scaled(.headline).bold()).foregroundStyle(.white)
            .shadow(color: .black.opacity(0.5), radius: 3, y: 1)
            .lineLimit(2).multilineTextAlignment(.leading)
            .padding(12)
    }

    var body: some View {
        MoodTileLayout { label }
            .frame(maxWidth: .infinity)
            .background {
                ZStack {
                    color
                    if let artist, let art = portraits.artwork[artist] {
                        CategoryPortraitImage(artwork: art, order: order) { [app] in
                            await portraits.renew(title, failed: art, music: app.music)
                        }
                            .colorMultiply(color.mix(with: .white, by: 0.65))
                    }
                    LinearGradient(colors: [.clear, .black.opacity(0.35)], startPoint: .center, endPoint: .bottom)
                }
            }
            .clipShape(.rect(cornerRadius: 12))
            .task(id: title) {
                guard let order else { await portraits.load(title, music: app.music); return }
                PortraitSequence.shared.ask(order)
                await portraits.load(title, order: order, music: app.music)
                // No portrait coming: don't hold up the tiles after this one. One that is coming
                // is let go once its portrait has appeared.
                if Task.isCancelled || artist.flatMap({ portraits.artwork[$0] }) == nil {
                    PortraitSequence.shared.done(order)
                }
            }
    }
}

/// Resolve the card height from its assigned width in the same layout pass. An unbounded
/// height inside List's lazy rows can change the row estimate as scrolling starts.
private struct MoodTileLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 189
        let label = subviews.first?.sizeThatFits(ProposedViewSize(width: width, height: nil)) ?? .zero
        return CGSize(width: width, height: max(width * 9 / 16, label.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: CGPoint(x: bounds.minX, y: bounds.maxY), anchor: .bottomLeading,
                              proposal: ProposedViewSize(width: bounds.width, height: nil))
    }
}

struct SearchResultsView: View {
    @Bindable var model: SearchModel
    @Environment(Library.self) private var library
    var showSoundCloud: (() -> Void)? = nil
    @Environment(AppModel.self) private var app
    @Environment(Player.self) private var player

    var body: some View {
        Group {
            if let results = model.results {
                if model.scope == .catalog { SectionHeader(title: "YouTube Music").padding(.bottom, 6).listRowSeparator(.hidden) }
                AsyncContent(state: results, retry: { await model.run(music: app.music, library: library) }) { found in
                    if found.isEmpty { ContentUnavailableView.search(text: model.submitted ?? "") }
                    else { content(found) }
                }
            }
            if let uploads = model.soundCloudResults {
                if model.scope == .catalog {
                    Button { if let showSoundCloud { showSoundCloud() } else { model.scope = .soundcloud } } label: {
                        HStack(spacing: 6) {
                            Text("SoundCloud").font(.scaled(.title3).bold())
                            Image(systemName: "chevron.right").font(.scaled(.subheadline).weight(.bold)).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 20).padding(.bottom, 6)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.primary).accessibilityLabel("Show all SoundCloud results")
                    .listRowSeparator(.hidden)
                }
                AsyncContent(state: uploads, retry: { await model.run(music: app.music, library: library) }) { songs in
                    if songs.isEmpty { Text("No SoundCloud tracks found.").foregroundStyle(.secondary) }
                    ForEach(Array(songs.prefix(model.scope == .soundcloud ? 40 : 5))) { song in
                        SongRow(song: song) { player.play([song]) }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func content(_ found: SearchResults) -> some View {
        switch model.filter {
        case .all: allResults(found)
        case .songs: songList(found.songs + found.videos)
        case .albums: grid(found.albums)
        case .artists: artistList(found.artists)
        case .playlists: playlistList(found.playlists)
        }
    }

    @ViewBuilder
    private func allResults(_ found: SearchResults) -> some View {
        if let top = found.top { TopResultCard(item: top, songs: found.topSongs, showsHeading: model.scope != .catalog) }
        if !found.songs.isEmpty {
            Group {
                SectionHeader(title: "Songs").padding(.top, 20).padding(.bottom, 6).listRowSeparator(.hidden)
                ForEach(found.songs.prefix(5)) { song in
                    SongRow(song: song) { player.startRadio(from: song) }
                }
            }
        }
        if !found.albums.isEmpty {
            ShelfView(title: "Albums") {
                ForEach(found.albums) { album in SearchCollectionCard(item: .album(album), width: 140) }
            }
            .padding(.top, 20).padding(.bottom, 8)
            .listRowInsets(EdgeInsets()).listRowSeparator(.hidden)
        }
        if !found.artists.isEmpty {
            ShelfView(title: "Artists") {
                ForEach(found.artists) { artist in SearchCollectionCard(item: .artist(artist), width: 125) }
            }
            .padding(.top, 20).padding(.bottom, 8)
            .listRowInsets(EdgeInsets()).listRowSeparator(.hidden)
        }
        if !found.playlists.isEmpty {
            ShelfView(title: "Playlists") {
                ForEach(found.playlists) { playlist in SearchCollectionCard(item: .playlist(playlist), width: 140) }
            }
            .padding(.top, 20).padding(.bottom, 8)
            .listRowInsets(EdgeInsets()).listRowSeparator(.hidden)
        }
        if !found.videos.isEmpty {
            Group {
                SectionHeader(title: "Videos").padding(.top, 20).padding(.bottom, 6).listRowSeparator(.hidden)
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
        ForEach(artists) { artist in
            NavigationLink(value: Route.artist(artist)) {
                HStack(spacing: 14) {
                    ArtworkView(artwork: artist.artwork, size: 56, circle: true)
                        .zoomSource(.artist(artist), shape: RoundedRectangle(cornerRadius: 28))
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
            .contextMenu { CollectionMenuItems(item: .artist(artist)) } preview: { CollectionPreview(item: .artist(artist)) }
            .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
            .accessibilityIdentifier("search.artist." + artist.id)
        }
    }

    /// Two columns, centred, with the same margin on each side; the cards open without a
    /// disclosure arrow beside them.
    private func grid(_ albums: [AlbumSummary]) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16, alignment: .top), count: 2), spacing: 20) {
            ForEach(albums) { album in
                SearchCollectionCard(item: .album(album), width: 160)
                    .accessibilityIdentifier("search.album." + album.id)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .listRowInsets(EdgeInsets())
        .listRowSeparator(.hidden)
    }

    /// Playlists as Music lists them in search: a row each, the cover, its name, and what it is.
    private func playlistList(_ playlists: [PlaylistSummary]) -> some View {
        ForEach(playlists) { playlist in
            NavigationLink(value: Route.playlist(playlist)) {
                HStack(spacing: 12) {
                    ArtworkView(artwork: playlist.artwork, size: 56, cornerRadius: 6)
                        .zoomSource(.playlist(playlist), shape: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(playlist.title).font(.scaled(.body)).foregroundStyle(.primary).lineLimit(1)
                        Text((["Playlist"] + [playlist.subtitle].compactMap { $0 }.filter { !$0.isEmpty }).joined(separator: " · "))
                            .font(.scaled(.subheadline)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .contextMenu { CollectionMenuItems(item: .playlist(playlist)) } preview: { CollectionPreview(item: .playlist(playlist)) }
            .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] + 68 }
        }
    }
}

/// Give each card its own hosting boundary so List cannot promote its native
/// context preview to the entire shelf. The button/preview match Home’s cards.
private struct SearchCollectionCard: View {
    let item: MusicItem
    let width: CGFloat
    @Environment(AppModel.self) private var app
    @Environment(\.routeZoom) private var zoom
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var cardWidth: CGFloat {
        if case .artist = item { width * 0.8 } else { width }
    }

    var body: some View {
        #if os(iOS)
        SearchCardHost(content: AnyView(card.appEnvironment(app)
            .environment(\.routeZoom, zoom)
            .environment(\.colorScheme, colorScheme)
            .environment(\.dynamicTypeSize, dynamicTypeSize)), width: cardWidth,
                       item: item, app: app, preview: AnyView(CollectionPreview(item: item, opens: true)
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("search.collection.preview." + item.id)
                        .appEnvironment(app).environment(\.colorScheme, colorScheme)
                        .environment(\.dynamicTypeSize, dynamicTypeSize)))
            .frame(width: cardWidth)
        #else
        card.contextMenu { CollectionMenuItems(item: item) } preview: { CollectionPreview(item: item) }
        #endif
    }

    private var card: some View {
        Button {
            if let route = Route(item) {
                // Finish the button’s release before the zoom snapshots its source.
                DispatchQueue.main.async { [app] in app.open(route) }
            }
        } label: {
            switch item {
            case .artist(let artist):
                ArtistCard(artist: artist, width: cardWidth)
            case .album(let album):
                CoverCard(artwork: album.artwork, title: album.title, subtitle: album.cardSubtitle,
                          width: width, zoom: .album(album), isExplicit: album.isExplicit)
            case .playlist(let playlist):
                CoverCard(artwork: playlist.artwork, title: playlist.title, subtitle: playlist.subtitle,
                          width: width, zoom: .playlist(playlist))
            case .song:
                EmptyView()
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("search.collection." + item.id)
    }
}

#if os(iOS)
private struct SearchCardHost: UIViewControllerRepresentable {
    let content: AnyView
    let width: CGFloat
    let item: MusicItem
    let app: AppModel
    let preview: AnyView

    func makeUIViewController(context: Context) -> SearchCardController {
        let controller = SearchCardController(content: content, item: item, app: app, preview: preview)
        controller.safeAreaRegions = []
        controller.sizingOptions = .intrinsicContentSize
        controller.view.backgroundColor = .clear
        return controller
    }

    func updateUIViewController(_ controller: SearchCardController, context: Context) {
        controller.rootView = content
        controller.item = item
        controller.preview = preview
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiViewController: SearchCardController, context: Context) -> CGSize? {
        uiViewController.sizeThatFits(in: CGSize(width: width, height: 10_000))
    }
}

/// The interaction belongs to this card’s view, never to the List cell. UIKit
/// supplies the preview lift, haptic and touch cancellation used by native menus.
private final class SearchCardController: UIHostingController<AnyView>, UIContextMenuInteractionDelegate {
    var item: MusicItem
    let app: AppModel
    var preview: AnyView

    init(content: AnyView, item: MusicItem, app: AppModel, preview: AnyView) {
        self.item = item
        self.app = app
        self.preview = preview
        super.init(rootView: content)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.addInteraction(UIContextMenuInteraction(delegate: self))
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        UIContextMenuConfiguration(identifier: item.id as NSString, previewProvider: { [weak self] in
            guard let self else { return nil }
            let controller = UIHostingController(rootView: preview)
            controller.preferredContentSize = controller.sizeThatFits(in: CGSize(width: 292, height: 10_000))
            return controller
        }, actionProvider: { [weak self] _ in self?.menu() })
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, previewForHighlightingMenuWithConfiguration configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
        targetedPreview()
    }
    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, previewForDismissingMenuWithConfiguration configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
        targetedPreview()
    }
    private func targetedPreview() -> UITargetedPreview {
        let parameters = UIPreviewParameters()
        parameters.backgroundColor = .clear
        return UITargetedPreview(view: view, parameters: parameters)
    }
    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, willPerformPreviewActionForMenuWith configuration: UIContextMenuConfiguration, animator: any UIContextMenuInteractionCommitAnimating) {
        guard let route = Route(item) else { return }
        animator.addCompletion { [weak self] in self?.app.open(route) }
    }

    private func menu() -> UIMenu {
        let library = app.library
        let pin: Pin
        let url: URL
        let saved: Bool
        let toggleSave: () -> Void
        var playback: [UIMenuElement] = []
        switch item {
        case .album(let album):
            pin = .album(album)
            url = URL(string: "https://music.youtube.com/browse/\(album.id)")!
            saved = library.isSaved(album: album.id)
            toggleSave = { library.toggleSave(album) }
            playback = [UIAction(title: "Play", image: UIImage(systemName: "play")) { [app] _ in app.playCollection(.album(album)) },
                        UIAction(title: "Shuffle", image: UIImage(systemName: "shuffle")) { [app] _ in app.playCollection(.album(album), shuffled: true) }]
        case .playlist(let playlist):
            pin = .playlist(playlist)
            url = URL(string: "https://music.youtube.com/playlist?list=\(playlist.id)")!
            saved = library.isSaved(playlist: playlist.id)
            toggleSave = { library.toggleSave(playlist) }
            playback = [UIAction(title: "Play", image: UIImage(systemName: "play")) { [app] _ in app.playCollection(.playlist(playlist)) },
                        UIAction(title: "Shuffle", image: UIImage(systemName: "shuffle")) { [app] _ in app.playCollection(.playlist(playlist), shuffled: true) }]
        case .artist(let artist):
            pin = .artist(artist)
            url = URL(string: "https://music.youtube.com/channel/\(artist.id)")!
            saved = library.isSaved(artist: artist.id)
            toggleSave = { library.toggleSave(artist) }
        case .song: return UIMenu(children: [])
        }
        let pinned = library.isPinned(pin)
        let actions = [
            UIAction(title: saved ? "Remove from Library" : "Add to Library", image: UIImage(systemName: saved ? "minus.circle" : "plus")) { _ in toggleSave() },
            UIAction(title: pinned ? "Unpin" : "Pin", image: UIImage(systemName: pinned ? "pin.slash" : "pin")) { _ in library.togglePin(pin) },
            UIAction(title: "Share", image: UIImage(systemName: "square.and.arrow.up")) { [weak self] _ in
                guard let self else { return }
                let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
                sheet.popoverPresentationController?.sourceView = view
                sheet.popoverPresentationController?.sourceRect = view.bounds
                present(sheet, animated: true)
            }
        ]
        var groups: [UIMenuElement] = []
        if !playback.isEmpty { groups.append(UIMenu(options: .displayInline, children: playback)) }
        groups.append(UIMenu(options: .displayInline, children: actions))
        return UIMenu(children: groups)
    }
}
#endif

struct SearchSourcePicker: View {
    @Binding var selection: SearchScope
    var body: some View {
        SearchPills(items: SearchScope.allCases, selection: $selection, title: { $0.title })
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Search In").accessibilityIdentifier("search.source-scopes")
    }
}

private struct SearchCategoryPicker: View {
    @Binding var selection: SearchFilter
    let filters: [SearchFilter]
    var body: some View {
        #if os(iOS)
        SearchResultFilters(titles: filters.map(\.title), selection: Binding(
            get: { filters.firstIndex(of: selection) ?? 0 },
            set: { if filters.indices.contains($0) { selection = filters[$0] } }
        ))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Result Type").accessibilityIdentifier("search.result-filters")
        #else
        SearchPills(items: filters, selection: $selection, title: { $0.title }).accessibilityLabel("Result Type")
        #endif
    }
}

private struct SearchPills<Item: Identifiable & Hashable>: View {
    let items: [Item]
    @Binding var selection: Item
    let title: (Item) -> String
    var body: some View {
        #if os(iOS)
        NativeSearchSegments(titles: items.map(title), selection: Binding(
            get: { items.firstIndex(of: selection) ?? 0 },
            set: { if items.indices.contains($0) { selection = items[$0] } }
        ))
        .padding(.horizontal, 20)
        #else
        Picker("Search", selection: $selection) {
            ForEach(items) { item in Text(title(item)).tag(item) }
        }.pickerStyle(.segmented)
        #endif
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
    var showsHeading = true
    @Environment(AppModel.self) private var app
    @Environment(Player.self) private var player
    /// An artist's Apple Music portrait, moving in their circle when Apple has one.
    @State private var apple: AppleArtist?

    var body: some View {
        Group {
            if showsHeading {
                SectionHeader(title: "Top result").listRowSeparator(.hidden, edges: .top)
            }
            if let route = Route(item) {
                NavigationLink(value: route) { header }
                    .buttonStyle(.plain)
                    .contextMenu { CollectionMenuItems(item: item) } preview: { CollectionPreview(item: item) }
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
                ExplicitTitle(item).font(.scaled(.title3).bold()).foregroundStyle(.primary).lineLimit(2)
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

extension SpotifyLink {
    /// The row offered when a Spotify link is pasted into search.
    var openTitle: String {
        switch self {
        case .track: "Find Spotify Song"
        case .album: "Find Spotify Album"
        case .playlist: "Find Spotify Playlist"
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
