import KodaCore
import SwiftUI

/// A music category can contain shelves, child categories, or an explicit empty state.
struct MoodView: View {
    let mood: Mood
    @Environment(AppModel.self) private var app
    @Environment(Player.self) private var player
    @Environment(\.displayScale) private var scale
    @State private var state: LoadState<ShelfPage> = .loading

    var body: some View {
        Group {
            if Platform.isMac {
                MacPage {
                    MacPageTitle(title: mood.title, subtitle: "Browse")
                    pageContent
                }
            } else {
                ScrollView { pageContent }
            }
        }
        .navigationTitle(mood.title)
        #if os(iOS)
        .toolbar(.visible, for: .navigationBar)
        #endif
        .task { if state.value == nil { await load() } }
    }

    private var pageContent: some View {
        AsyncContent(state: state, retry: load) { page in
            let children = BrowseCategories.visible(page.moods, excluding: mood.id)
            VStack(alignment: .leading, spacing: 24) {
                if !children.isEmpty {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                        ForEach(children) { child in
                            NavigationLink(value: Route.mood(child)) { MoodTile(mood: child) }.buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 20)
                }
                ForEach(page.shelves) { shelf in
                    if Platform.isMac { MacItemShelf(shelf: shelf) }
                    else { ItemShelf(shelf: shelf) { player.startRadio(from: $0) } }
                }
                if children.isEmpty, page.shelves.isEmpty {
                    ContentUnavailableView("No Music Here Yet", systemImage: "music.note",
                                           description: Text("This category currently has no available music."))
                        .frame(maxWidth: .infinity, minHeight: 260)
                }
            }
            .padding(.vertical, 12)
        }
    }

    private func load() async {
        // As it was last seen, at once; if that was a while ago it is asked for again behind it.
        let known = await app.music.known(.mood(mood))
        if let known { await show(known.page) } else { state = .loading }
        guard known?.isFresh != true else { return }
        do {
            let page = try await app.music.mood(mood)
            if page != state.value { await show(page) }
        } catch {
            if known == nil { state = .failed(error.friendlyMessage) }
        }
    }

    private func show(_ page: ShelfPage) async {
        await playerOpeningFinished()
        state = .loaded(page)
        await ImagePipeline.shared.prefetch(page.coversAhead, points: 156, scale: scale)
    }
}

/// Every item of a shelf, in a grid.
struct ShelfGridView: View {
    let shelf: Shelf
    @Environment(Player.self) private var player

    var body: some View {
        if Platform.isMac {
            MacPage(spacing: 24) {
                MacPageTitle(title: shelf.title, subtitle: shelf.strapline)
                MacGrid(items: shelf.items) { item, side in MacItemCard(item: item, width: side) }
            }
            .navigationTitle(shelf.title)
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 200), spacing: 16, alignment: .top)], spacing: 20) {
                    ForEach(shelf.items) { item in
                        ItemCard(item: item, width: 160) { player.startRadio(from: $0) }
                    }
                }
                .padding(20)
            }
            .navigationTitle(shelf.title)
        }
    }
}

/// Liked songs or recently played, from the library on this phone.
struct SavedSongsView: View {
    let title: String
    let source: Route.SongSource
    private let initialFilter: SongSourceFilter
    @Environment(AppModel.self) private var app
    @Environment(Player.self) private var player
    @Environment(Library.self) private var library
    @Environment(Downloads.self) private var downloads
    @AppStorage("koda.likedSort") private var sort: SongSort = .recent
    @State private var query = ""
    @State private var sourceFilter: SongSourceFilter
    /// Select (iPhone): the ids chosen while the list is in edit mode.
    @State private var selection = Set<String>()
    #if os(iOS)
    @State private var editMode: EditMode = .inactive
    @State private var searchPresented = false
    /// Follows `searchPresented` inside an animation: the system sets that unanimated, so the
    /// heading popped back in on Cancel and the list jumped under it.
    @State private var headingHidden = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #endif

    init(title: String, source: Route.SongSource, filter: SongSourceFilter = .all) {
        self.title = title
        self.source = source
        initialFilter = filter
        _sourceFilter = State(initialValue: filter)
    }

    private var songs: [Song] {
        switch source {
        case .recent: return library.recent
        case .downloaded: return downloads.songs
        // Read when the page draws; downloads finishing redraw it.
        case .offline: return downloads.store.completeSongs
        case .liked: break
        }
        let liked = sourceFilter.apply(to: library.liked)
        switch sort {
        case .recent: return liked
        case .title: return liked.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .artist: return liked.sorted { $0.artistLine.localizedStandardCompare($1.artistLine) == .orderedAscending }
        case .mostPlayed:
            // Stable for ties: songs played as often keep the order they were liked in.
            return liked.enumerated().sorted { a, b in
                let pa = library.plays(of: a.element), pb = library.plays(of: b.element)
                return pa != pb ? pa > pb : a.offset < b.offset
            }.map(\.element)
        }
    }

    var body: some View {
        Group {
            if source == .liked {
                collection.refreshable {
                    if app.roster.active.isSignedIn { await app.refreshAccount() }
                    if app.soundCloud.connected || !app.soundCloud.publicURL.isEmpty { await app.soundCloud.sync() }
                }
            } else {
                collection
            }
        }
        #if os(iOS)
        .toolbar(.visible, for: .navigationBar)
        #endif
        .scrollIndicatorPriority()
        .onChange(of: sourceFilter) { _, _ in selection = [] }
        .onChange(of: app.roster.activeID) { _, _ in sourceFilter = initialFilter; selection = [] }
        .task { if source == .liked { app.soundCloud.syncIfDue() } }
    }

    @ViewBuilder
    private var collection: some View {
        if Platform.isMac { macBody } else { phoneBody }
    }

    private var sourcePicker: some View {
        Picker("Source", selection: $sourceFilter) {
            ForEach(SongSourceFilter.allCases) { filter in
                Text(filter.title).tag(filter)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    private var symbol: (String, Color) {
        switch source {
        case .liked: ("heart.fill", .pink)
        case .recent: ("clock.fill", .orange)
        case .downloaded: ("arrow.down.to.line", .blue)
        case .offline: ("airplane", .green)
        }
    }

    /// The Mac's list: a symbol cover beside the title and count, then the songs in columns.
    private var macBody: some View {
        let songs = songs
        return MacPage(spacing: 28) {
            MacCollectionHeader(
                kind: "Library",
                title: title,
                detail: source != .liked && !songs.isEmpty ? songListDetail(songs) : nil,
                canPlay: !songs.isEmpty,
                play: { player.play(songs) },
                shuffle: { player.play(songs, startAt: Int.random(in: 0..<max(songs.count, 1)), shuffled: true) }
            ) { side in
                MacSymbolCover(systemImage: symbol.0, tint: symbol.1, size: side)
            } actions: {
                if source == .liked, !songs.isEmpty {
                    DownloadButton(songs: songs).buttonStyle(MacIconButtonStyle())
                }
                if source == .liked, songs.count > 1 {
                    Picker("Sort By", selection: $sort) {
                        ForEach(SongSort.allCases) { Text($0.title).tag($0) }
                    }
                    .fixedSize()
                }
                if source == .recent, !songs.isEmpty {
                    Button("Clear History", role: .destructive) { library.clearHistory() }
                        .buttonStyle(.glass)
                        .controlSize(.large)
                }
            }
            if source == .liked {
                sourcePicker.frame(maxWidth: 420).padding(.horizontal, MacMetrics.gutter)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if songs.isEmpty {
                emptyState.frame(maxWidth: .infinity, minHeight: 300)
            } else {
                MacTrackList(songs: songs, play: { player.play(songs, startAt: $0) }, rowMenu: { index in
                    let song = songs[index]
                    switch source {
                    case .liked:
                        return AnyView(Button("Remove from Liked", systemImage: "heart.slash", role: .destructive) { library.toggleLike(song) })
                    case .downloaded:
                        return AnyView(Button("Remove Download", systemImage: "trash", role: .destructive) { downloads.remove([song]) })
                    case .recent, .offline:
                        return AnyView(EmptyView())
                    }
                })
            }
        }
        .navigationTitle(title)
    }

    @ViewBuilder
    private var emptyState: some View {
        switch source {
        case .liked:
            ContentUnavailableView(sourceFilter == .all ? "No Liked Songs" : "No \(sourceFilter.title) Likes",
                                   systemImage: "heart", description: Text(sourceFilter == .all ? "Songs you like appear here." : "Try another source."))
        case .recent:
            ContentUnavailableView("Nothing Played Yet", systemImage: "clock", description: Text("Songs you play appear here."))
        case .downloaded:
            ContentUnavailableView("No Downloads", systemImage: "arrow.down.circle",
                                   description: Text("Download songs, albums and playlists to play them without a connection."))
        case .offline:
            ContentUnavailableView("Nothing Ready Offline", systemImage: "airplane",
                                   description: Text(SavedSongsView.offlineNote))
        }
    }

    /// What Ready Offline holds, said where the list is.
    static let offlineNote = "Songs you download, and songs you play all the way through while Keep Songs You Play is on, are kept on this device and play without a connection."

    /// What the selection bar's last button takes the selected songs out of.
    #if os(iOS)
    private var removal: SongSelectionBar.Removal? {
        switch source {
        case .liked: .init(title: "Unlike", systemImage: "heart.slash") { songs in
            for song in songs { library.toggleLike(song) }
        }
        case .downloaded: .init(title: "Remove Download", systemImage: "trash") { downloads.remove($0) }
        case .recent, .offline: nil
        }
    }
    #endif

    private var swipeRemoval: SongSwipeActions.Removal? {
        switch source {
        case .liked: .unlike
        case .downloaded: .download
        case .recent, .offline: nil
        }
    }

    private var phoneBody: some View {
        #if os(iOS)
        let selecting = editMode.isEditing
        #else
        let selecting = false
        #endif
        let songs = songs
        // Finding plays the matches, as Music does from a filtered list.
        let shown = LibrarySearch.songs(songs, matching: query)
        return List(selection: $selection) {
            #if os(iOS)
            if !selecting && !headingHidden { LibraryPageHeading(title: title) }
            #endif
            if !shown.isEmpty, !selecting {
                PlayShuffleButtons(play: { player.play(shown) }, shuffle: {
                    player.play(shown, startAt: Int.random(in: 0..<shown.count), shuffled: true)
                })
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            }
            if source == .liked, shown.isEmpty {
                Group {
                    if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        ContentUnavailableView.search(text: query)
                    } else {
                        emptyState
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 240)
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            }
            ForEach(Array(shown.enumerated()), id: \.element.id) { index, song in
                SongRow(song: song, swipeRemoval: swipeRemoval, swipesEnabled: !selecting) { player.play(shown, startAt: index) }
                    // While selecting, a tap is the list's: it selects the row.
                    .allowsHitTesting(!selecting)
                    .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 12))

            }
        }
        .listStyle(.plain)
        #if os(iOS)
        .modifier(PullDownSearch(text: $query, isPresented: $searchPresented, prompt: "Find in \(title)",
                                 enabled: source == .liked || !songs.isEmpty))
        .searchScopes($sourceFilter, activation: .onSearchPresentation) {
            if source == .liked {
                ForEach(SongSourceFilter.allCases) { filter in Text(filter.title).tag(filter) }
            }
        }
        .onChange(of: searchPresented) { _, presented in
            if !presented { sourceFilter = initialFilter }
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.3)) { headingHidden = presented }
        }
        #endif
        .overlay {
            if source != .liked {
                if songs.isEmpty { emptyState }
                else if shown.isEmpty { ContentUnavailableView.search(text: query) }
            }
        }
        #if os(iOS)
        .toolbar {
            if selecting {
                ToolbarItem(placement: .topBarLeading) {
                    let all = Set(shown.map(\.id))
                    Button(selection.isSuperset(of: all) ? "Deselect All" : "Select All") {
                        selection = selection.isSuperset(of: all) ? [] : all
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { withAnimation { editMode = .inactive } }.fontWeight(.semibold)
                }
            } else {
                if source == .recent, !songs.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Clear", role: .destructive) { library.clearHistory() }
                    }
                }
                if source == .liked, !songs.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) { DownloadButton(songs: songs) }
                }
                if !shown.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu("View Options", systemImage: "line.3.horizontal.decrease") {
                            if source == .liked {
                                Picker("Sort By", selection: $sort) {
                                    ForEach(SongSort.allCases) { option in
                                        Label(option.title, systemImage: option.systemImage).tag(option)
                                    }
                                }
                            }
                            Button("Select Songs", systemImage: "checkmark.circle") {
                                withAnimation { editMode = .active }
                            }
                        }
                    }
                }
            }
        }
        .navigationBarBackButtonHidden(selecting)
        .modifier(SongSelectionBar(selection: $selection, editMode: $editMode, songs: shown,
                                   showsDownload: source != .downloaded, removal: removal))
        .libraryPageTitle(selecting ? (selection.isEmpty ? "Select Songs" : "\(selection.count) Selected") : title, expanded: !selecting)
        #else
        .navigationTitle(title)
        #endif
    }
}

private extension SongSourceFilter {
    var title: String {
        switch self {
        case .all: "All"
        case .youtubeMusic: "YouTube"
        case .soundCloud: "SoundCloud"
        }
    }
}

/// How liked songs are ordered.
enum SongSort: String, CaseIterable, Identifiable {
    case recent, title, artist, mostPlayed

    var id: Self { self }

    var title: String {
        switch self {
        case .recent: "Recently Liked"
        case .title: "Title"
        case .artist: "Artist"
        case .mostPlayed: "Most Played"
        }
    }

    var systemImage: String {
        switch self {
        case .recent: "clock"
        case .title: "textformat"
        case .artist: "music.mic"
        case .mostPlayed: "flame"
        }
    }
}

/// A list of songs the app put together, with play and shuffle.
struct SongListView: View {
    let title: String
    let subtitle: String?
    let songs: [Song]
    @Environment(Player.self) private var player
    @Environment(AppModel.self) private var app

    var body: some View {
        if Platform.isMac {
            MacPage(spacing: 28) {
                MacCollectionHeader(
                    kind: "Mix",
                    title: title,
                    detail: [subtitle, songs.isEmpty ? nil : songListDetail(songs)].compactMap { $0 }.joined(separator: " · "),
                    canPlay: !songs.isEmpty,
                    play: { player.play(songs) },
                    shuffle: { player.play(songs, startAt: Int.random(in: 0..<max(songs.count, 1)), shuffled: true) }
                ) { side in
                    PlaylistMosaic(songs: songs, size: side, cornerRadius: 12)
                } actions: {
                    MacMoreMenu {
                        Button("Add to Queue", systemImage: "text.line.last.and.arrowtriangle.forward") { player.addToQueue(songs) }
                        AddToPlaylistMenu(songs: songs)
                    }
                }
                MacTrackList(songs: songs) { player.play(songs, startAt: $0) }
            }
            .navigationTitle(title)
        } else {
            phoneBody
        }
    }

    private var phoneBody: some View {
        List {
            VStack(alignment: .leading, spacing: 14) {
                if let subtitle {
                    Text(subtitle).font(.scaled(.subheadline)).foregroundStyle(.secondary)
                }
                PlayShuffleButtons(play: { player.play(songs) }, shuffle: {
                    player.play(songs, startAt: Int.random(in: 0..<max(songs.count, 1)), shuffled: true)
                })
            }
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            ForEach(Array(songs.enumerated()), id: \.element.id) { index, song in
                SongRow(song: song) { player.play(songs, startAt: index) }
                    .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 12))

            }
        }
        .listStyle(.plain)
        .navigationTitle(title)
        .toolbar {
            Menu("More", systemImage: "ellipsis") {
                Button("Add to Queue", systemImage: "text.line.last.and.arrowtriangle.forward") { player.addToQueue(songs) }
                AddToPlaylistMenu(songs: songs)
            }
        }
    }
}

/// "42 songs · 2 hr 31 min", under a list's title on the Mac.
func songListDetail(_ songs: [Song]) -> String {
    var parts = [songs.count == 1 ? "1 song" : "\(songs.count) songs"]
    let minutes = Int(songs.compactMap(\.duration).reduce(0, +) / 60)
    if minutes > 0 { parts.append(minutes >= 60 ? "\(minutes / 60) hr \(minutes % 60) min" : "\(minutes) min") }
    return parts.joined(separator: " · ")
}

#if os(iOS)
/// Library pages, as in Music: the search field waits above the list until it is pulled down,
/// even when the list is shorter than the screen, and an empty page offers nothing to search.
struct PullDownSearch: ViewModifier {
    @Binding var text: String
    var isPresented: Binding<Bool>?
    let prompt: String
    let enabled: Bool
    /// Just enough extra scroll room that a short list can still tuck the field away.
    @State private var filler: CGFloat = 0

    func body(content: Content) -> some View {
        let padded = content
            // The list runs on under the keyboard rather than shrinking above it. Shrunk, closing
            // search grew it back while the keyboard left: the rows slid down, then snapped up.
            // A scroll puts the keyboard away, so no match stays hidden behind it.
            .ignoresSafeArea(.keyboard)
            .scrollDismissesKeyboard(.immediately)
            .contentMargins(.bottom, enabled ? filler : 0, for: .scrollContent)
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                geometry.containerSize.height - geometry.contentInsets.top - geometry.contentInsets.bottom - geometry.contentSize.height
            } action: { _, gap in
                guard enabled else { return }
                let next = max(0, ceil(filler + gap + 1))
                if abs(next - filler) > 0.5 { filler = next }
            }
        if enabled {
            if let isPresented {
                padded.searchable(text: $text, isPresented: isPresented, placement: .navigationBarDrawer(displayMode: .automatic), prompt: prompt)
            } else {
                padded.searchable(text: $text, placement: .navigationBarDrawer(displayMode: .automatic), prompt: prompt)
            }
        } else {
            padded
        }
    }
}
#endif
