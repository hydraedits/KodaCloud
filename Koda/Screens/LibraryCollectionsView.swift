import KodaCore
import SwiftUI

/// Each category stays available even with no saved collections.
struct LibraryCollectionsView: View {
    enum Kind: String, Hashable { case albums, artists, playlists }
    let kind: Kind
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    @AppStorage private var sort: LibrarySort

    init(kind: Kind) {
        self.kind = kind
        _sort = AppStorage(wrappedValue: .recent, "koda.library.\(kind.rawValue).sort")
    }
    @State private var query = ""
    @State private var namingPlaylist = false
    @State private var playlistName = ""

    private var hasCollections: Bool {
        switch kind {
        case .albums: !library.albums.isEmpty
        case .artists: !library.artists.isEmpty
        case .playlists: !(library.visibleUserPlaylists.isEmpty && library.visiblePlaylists.isEmpty)
        }
    }

    private var title: String {
        switch kind { case .albums: "Albums"; case .artists: "Artists"; case .playlists: "Playlists" }
    }

    var body: some View {
        let matches = query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : library.search(query)
        List {
            #if os(iOS)
            LibraryPageHeading(title: title)
            #endif
            switch kind {
            case .albums:
                let albums = ordered(matches?.albums ?? library.albums, title: { $0.title }, artist: { $0.artistLine })
                if albums.isEmpty { empty(symbol: "square.stack") }
                ForEach(albums) { album in
                    NavigationLink(value: Route.album(album)) { collectionRow(.album(album), title: album.title, isExplicit: album.isExplicit, subtitle: album.artistLine, artwork: album.artwork) }
                        .contextMenu { CollectionMenuItems(item: .album(album)) }
                }
            case .artists:
                let artists = ordered(matches?.artists ?? library.artists, title: { $0.name }, artist: { $0.name })
                if artists.isEmpty { empty(symbol: "music.mic") }
                ForEach(artists) { artist in
                    NavigationLink(value: Route.artist(artist)) { collectionRow(.artist(artist), title: artist.name, subtitle: nil, artwork: artist.artwork, round: true) }
                        .contextMenu { CollectionMenuItems(item: .artist(artist)) }
                }
            case .playlists:
                // As Music lists them: one list, a larger cover and the name, no sections. New
                // Playlist is the + beside the sort button.
                let local = ordered(matches?.userPlaylists ?? library.visibleUserPlaylists, title: { $0.name }, artist: { $0.name })
                let saved = ordered(matches?.playlists ?? library.visiblePlaylists, title: { $0.title }, artist: { $0.subtitle ?? "" })
                if local.isEmpty && saved.isEmpty { empty(symbol: "music.note.list") }
                ForEach(local) { playlist in
                    NavigationLink(value: Route.userPlaylist(playlist.id)) {
                        playlistRow(.userPlaylist(playlist.id), title: playlist.name) { PlaylistCover(playlist: playlist, size: Self.coverSize, cornerRadius: 6) }
                    }
                    .contextMenu {
                        PinMenuItem(pin: .userPlaylist(playlist.id))
                        HidePlaylistMenuItem(playlist: .userPlaylist(playlist.id))
                    }
                }
                ForEach(saved) { playlist in
                    NavigationLink(value: Route.playlist(playlist)) {
                        playlistRow(.playlist(playlist), title: playlist.title) { ArtworkView(artwork: playlist.artwork, size: Self.coverSize, cornerRadius: 6) }
                    }
                    .contextMenu { CollectionMenuItems(item: .playlist(playlist)) }
                }
                if matches == nil, !library.hiddenAdditions.isEmpty {
                    NavigationLink(value: Route.hiddenPlaylists) {
                        Label("Hidden Playlists", systemImage: "eye.slash")
                            .foregroundStyle(.secondary)
                            .badge(library.hiddenAdditions.count)
                    }
                }
            }
        }
        .listStyle(.plain)
        #if os(iOS)
        .libraryPageTitle(title)
        .toolbar(.visible, for: .navigationBar)
        #else
        .navigationTitle(title)
        #endif
        .background(.background)
        .alert("New Playlist", isPresented: $namingPlaylist) {
            TextField("Name", text: $playlistName)
            Button("Cancel", role: .cancel) {}
            Button("Create") { app.open(.userPlaylist(library.createPlaylist(named: playlistName).id)) }
        }

        #if os(iOS)
        .modifier(PullDownSearch(text: $query, prompt: "Find in \(title)", enabled: hasCollections))
        #else
        .searchable(text: $query, prompt: "Find in \(title)")
        #endif
        .toolbar {
            if kind == .playlists {
                Button("New Playlist", systemImage: "plus") { playlistName = ""; namingPlaylist = true }
            }
            Menu("View Options", systemImage: "line.3.horizontal.decrease") {
                Picker("Sort By", selection: $sort) {
                    ForEach(kind == .albums ? LibrarySort.allCases : [.recent, .title]) { option in
                        Text(option == .title && kind == .artists ? "Name" : option.title).tag(option)
                    }
                }
            }
        }
    }

    /// Nothing here: the message centred on the page, without list lines above and below it.
    private func empty(symbol: String) -> some View {
        Group {
            if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                ContentUnavailableView("No \(title)", systemImage: symbol)
            } else { ContentUnavailableView.search(text: query) }
        }
        .emptyListMessage()
    }

    private static let coverSize: CGFloat = 56

    /// `route` is the page the row opens, which zooms out of its cover.
    private func playlistRow<Cover: View>(_ route: Route, title: String, @ViewBuilder cover: () -> Cover) -> some View {
        HStack(spacing: 14) {
            cover().frame(width: Self.coverSize, height: Self.coverSize)
                .zoomSource(route, shape: RoundedRectangle(cornerRadius: 6, style: .continuous))
            Text(title).lineLimit(1)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    private func collectionRow(_ route: Route, title: String, isExplicit: Bool? = nil, subtitle: String?, artwork: Artwork?,
                               round: Bool = false) -> some View {
        HStack(spacing: 12) {
            ArtworkView(artwork: artwork, size: 52, cornerRadius: round ? 26 : 6)
                .zoomSource(route, shape: RoundedRectangle(cornerRadius: round ? 26 : 6, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                ExplicitTitle(title, isExplicit: isExplicit).lineLimit(2)
                if let subtitle { Text(subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func ordered<T>(_ items: [T], title: (T) -> String, artist: (T) -> String) -> [T] {
        guard sort != .recent else { return items }
        return items.sorted {
            let first = sort == .artist ? artist($0) : title($0)
            let second = sort == .artist ? artist($1) : title($1)
            let order = first.localizedStandardCompare(second)
            return order == .orderedSame ? title($0).localizedStandardCompare(title($1)) == .orderedAscending : order == .orderedAscending
        }
    }
}

/// The playlists hidden from Library, each with a button that brings it back.
struct HiddenPlaylistsView: View {
    @Environment(Library.self) private var library
    private static let title = "Hidden Playlists"
    private static let coverSize: CGFloat = 56

    var body: some View {
        let hidden = library.hiddenAdditions
        List {
            #if os(iOS)
            LibraryPageHeading(title: Self.title)
            #endif
            if hidden.isEmpty {
                ContentUnavailableView("No Hidden Playlists", systemImage: "eye.slash",
                                       description: Text("Playlists you hide from Library appear here."))
                    .emptyListMessage()
            }
            ForEach(hidden) { addition in
                switch addition {
                case .userPlaylist(let playlist):
                    row(.userPlaylist(playlist.id), title: playlist.name) {
                        PlaylistCover(playlist: playlist, size: Self.coverSize, cornerRadius: 6)
                    }
                case .playlist(let playlist):
                    row(.playlist(playlist), title: playlist.title) {
                        ArtworkView(artwork: playlist.artwork, size: Self.coverSize, cornerRadius: 6)
                    }
                case .album: EmptyView()
                }
            }
        }
        .listStyle(.plain)
        #if os(iOS)
        .libraryPageTitle(Self.title)
        .toolbar(.visible, for: .navigationBar)
        #else
        .navigationTitle(Self.title)
        #endif
        .background(.background)
    }

    private func row<Cover: View>(_ playlist: Pin, title: String, @ViewBuilder cover: () -> Cover) -> some View {
        HStack(spacing: 14) {
            cover().frame(width: Self.coverSize, height: Self.coverSize)
            Text(title).lineLimit(1)
            Spacer(minLength: 8)
            Button("Show") { withAnimation(.smooth) { library.setHidden(playlist, false) } }
                .buttonStyle(.bordered)
                .accessibilityLabel("Show \(title) in Library")
        }
        .padding(.vertical, 2)
    }
}

/// Genres already verified by the app's artist catalogue cache. No guesses or library-wide
/// network scan: a missing genre leaves its songs available in Liked Songs and Playlists.
struct LibraryGenresView: View {
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    @Environment(Downloads.self) private var downloads
    @State private var artistGenres: [String: String] = [:]
    @State private var loading = true

    private var songs: [Song] { library.liked + library.userPlaylists.flatMap(\.songs) + downloads.songs }
    private var artistIDs: [String] { Array(Set(songs.flatMap(\.artists).compactMap(\.id))).sorted() }

    var body: some View {
        let groups = LibraryGenre.groups(songs: songs, artistGenres: artistGenres)
        List {
            #if os(iOS)
            LibraryPageHeading(title: "Genres")
            #endif
            if groups.isEmpty {
                if loading { ProgressView() }
                else {
                    ContentUnavailableView("No Genres Available", systemImage: "guitars", description: Text("Your saved music has no known genre information."))
                        .emptyListMessage()
                }
            }
            ForEach(groups) { genre in
                NavigationLink(value: Route.songList(title: genre.name, subtitle: "Your Library", songs: genre.songs)) {
                    LabeledContent(genre.name, value: "\(genre.songs.count)")
                }
            }
        }
        .listStyle(.plain)
        #if os(iOS)
        .libraryPageTitle("Genres")
        .toolbar(.visible, for: .navigationBar)
        #else
        .navigationTitle("Genres")
        #endif
        .background(.background)
        .task(id: artistIDs) {
            loading = true
            var found: [String: String] = [:]
            for id in artistIDs {
                guard !Task.isCancelled else { return }
                if let genre = await app.motionArtwork.knownArtist(id)?.genre { found[id] = genre }
            }
            guard !Task.isCancelled else { return }
            artistGenres = found
            loading = false
        }
    }
}

extension View {
    /// A list's only row, saying it's empty: centred across the page and well down it, with no
    /// separators, as Music shows an empty list.
    func emptyListMessage() -> some View {
        frame(maxWidth: .infinity, minHeight: 360)
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }
}
