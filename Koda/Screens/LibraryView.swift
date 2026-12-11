import KodaCore
import SwiftUI

/// How saved albums, playlists and artists are ordered.
enum LibrarySort: String, CaseIterable, Identifiable {
    case recent, title, artist

    var id: Self { self }

    var title: String {
        switch self {
        case .recent: "Recently Added"
        case .title: "Title"
        case .artist: "Artist"
        }
    }

    var systemImage: String {
        switch self {
        case .recent: "clock"
        case .title: "textformat"
        case .artist: "music.mic"
        }
    }
}

/// Music's Library: the title beside its buttons, editable categories, then recently added
/// collections. It is one list, so Edit animates as Music's does: checks slide in, chevrons
/// give way to handles, hidden categories fade in where they belong and the rest fades out.
struct LibraryView: View {
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    @State private var showsProfile = false
    @State private var editing = false
    @State private var draftOrder: [LibrarySection] = []
    @State private var draftShown = Set<LibrarySection>()
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .title3) private var rowHeight: CGFloat = 50

    /// The rows on screen: every category while editing, otherwise the shown ones. Pinned is a
    /// grid below them, so it is only a row while editing.
    private var rows: [LibrarySection] {
        editing ? draftOrder : library.librarySections.filter { $0 != .pinned }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                categories
                if !editing {
                    if library.librarySections.contains(.pinned), !library.pins.isEmpty {
                        PinnedGrid().transition(.opacity)
                    }
                    recentlyAdded.transition(.opacity)
                }
            }
            .padding(.bottom, 12)
        }
        .navigationTitle("Library")
        #if os(iOS)
        .toolbarTitleDisplayMode(.inlineLarge)
        #endif
        .task { app.soundCloud.syncIfDue() }
        .refreshable {
            if app.roster.active.isSignedIn { await app.refreshAccount() }
            if app.soundCloud.connected || !app.soundCloud.publicURL.isEmpty { await app.soundCloud.sync() }
        }
        #if os(iOS)
        .toolbar {
            if editing {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { finishEditing() }
                }
            } else {
                // New Playlist lives in Playlists, so Edit is Library's only button.
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Edit", systemImage: "checklist") { startEditing() }
                }
                ToolbarSpacer(.fixed, placement: .topBarTrailing)
                ToolbarItem(placement: .topBarTrailing) { ProfileToolbarButton { showsProfile = true } }
            }
        }
        #endif
        .sheet(isPresented: $showsProfile) { ProfileView().appEnvironment(app) }
        .onChange(of: app.roster.activeID) { _, _ in editing = false }
    }

    /// The categories are a list of their own, sized to its rows, so Edit gets the system's
    /// animation and drag handles while the grids below stay ordinary links.
    private var categories: some View {
        var move: ((IndexSet, Int) -> Void)?
        if editing { move = { from, to in draftOrder.move(fromOffsets: from, toOffset: to) } }
        return List {
            ForEach(rows) { section in
                categoryRow(section)
                    .frame(height: rowHeight)
                    .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                    .listRowBackground(Color.clear)
            }
            .onMove(perform: move)
        }
        .listStyle(.plain)
        .scrollDisabled(true)
        .scrollContentBackground(.hidden)
        .contentMargins(.vertical, 0, for: .scrollContent)
        .environment(\.defaultMinListRowHeight, rowHeight)
        #if os(iOS)
        .environment(\.editMode, Binding<EditMode>.constant(editing ? .active : .inactive))
        #endif
        .frame(height: rowHeight * CGFloat(rows.count))
    }

    private func startEditing() {
        draftOrder = library.librarySectionOrder
        draftShown = Set(library.librarySections)
        withAnimation(.snappy) { editing = true }
    }

    /// Nothing changes until Done.
    private func finishEditing() {
        withAnimation(.snappy) {
            library.setLibrarySections(draftShown, order: draftOrder)
            editing = false
        }
    }

    /// The same row in both modes, so the list moves it rather than swapping it: a tap opens the
    /// category, or while editing shows or hides it. The check is drawn here, since list
    /// selection would also shade the row.
    private func categoryRow(_ section: LibrarySection) -> some View {
        let shown = draftShown.contains(section)
        return Button {
            if editing {
                if shown { draftShown.remove(section) } else { draftShown.insert(section) }
            } else if let route = route(section) {
                app.open(route)
            }
        } label: {
            HStack(spacing: 16) {
                if editing {
                    Image(systemName: shown ? "checkmark.circle.fill" : "circle")
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(shown ? AnyShapeStyle(.background) : AnyShapeStyle(.secondary), .primary)
                        .font(.scaled(.title2))
                        .contentTransition(.symbolEffect(.replace))
                        .transition(.move(edge: .leading).combined(with: .opacity))
                }
                Image(systemName: section.symbol).font(.scaled(.title2)).frame(width: 26)
                Text(section.title).font(.scaled(.title3))
                Spacer(minLength: 8)
                if !editing {
                    Image(systemName: "chevron.right")
                        .font(.scaled(.footnote).weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .transition(.opacity)
                }
            }
            .foregroundStyle(.primary)
            .contentShape(.rect)
        }
        .tint(.primary)
        .accessibilityAddTraits(editing && shown ? .isSelected : [])
        .contextMenu {
            if !editing, section == .liked { PinMenuItem(pin: .liked) }
        }
    }

    private func route(_ section: LibrarySection) -> Route? {
        switch section {
        case .liked: .songs(title: "Liked Songs", source: .liked)
        case .artists: .libraryCollection(.artists)
        case .albums: .libraryCollection(.albums)
        case .genres: .libraryGenres
        case .playlists: .libraryCollection(.playlists)
        case .downloads: .songs(title: section.title, source: .downloaded)
        case .offline: .songs(title: section.title, source: .offline)
        case .recent: .songs(title: section.title, source: .recent)
        case .history: .history
        case .stats: .stats
        case .pinned: nil
        }
    }

    private var recentlyAdded: some View {
        VStack(alignment: .leading, spacing: 16) {
            SectionHeader(title: "Recently Added")
            if library.recentAdditions.isEmpty {
                ContentUnavailableView("No Recently Added Music", systemImage: "square.stack",
                    description: Text("Albums and playlists you add appear here."))
                    .frame(maxWidth: .infinity)
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16, alignment: .top),
                                         count: typeSize.isAccessibilitySize ? 1 : 2), spacing: 22) {
                    ForEach(library.recentAdditions) { addition in
                        LibraryAdditionTile(addition: addition)
                    }
                }
            }
        }
        .padding(.horizontal, 20)
    }
}

struct LibraryAdditionTile: View {
    let addition: LibraryAddition

    @ViewBuilder var body: some View {
        switch addition {
        case .album(let album): collection(.album(album))
        case .playlist(let playlist): collection(.playlist(playlist))
        case .userPlaylist(let playlist):
            NavigationLink(value: Route.userPlaylist(playlist.id)) {
                VStack(alignment: .leading, spacing: 6) {
                    Color.clear.aspectRatio(1, contentMode: .fit)
                        .overlay { GeometryReader { PlaylistCover(playlist: playlist, size: $0.size.width, cornerRadius: 8) } }
                        .zoomSource(.userPlaylist(playlist.id))
                    Text(playlist.name).font(.scaled(.subheadline)).lineLimit(1)
                    Text("Playlist").font(.scaled(.footnote)).foregroundStyle(.secondary)
                }
                .contentShape(.rect)
                .accessibilityElement(children: .combine)
            }
            .buttonStyle(.plain)
            .contextMenu { PinMenuItem(pin: .userPlaylist(playlist.id)) }
        }
    }

    @ViewBuilder private func collection(_ item: MusicItem) -> some View {
        if let route = Route(item) {
            NavigationLink(value: route) {
                GeometryReader { geometry in
                    CoverCard(artwork: item.artwork, title: item.title, subtitle: subtitle(item), width: geometry.size.width, zoom: route)
                }
                .aspectRatio(0.78, contentMode: .fit)
            }
            .buttonStyle(.plain)
            .contextMenu { CollectionMenuItems(item: item) } preview: { CollectionPreview(item: item) }
        }
    }

    private func subtitle(_ item: MusicItem) -> String? {
        switch item {
        case .album(let album): album.artistLine
        case .playlist(let playlist): playlist.subtitle ?? "Playlist"
        default: nil
        }
    }
}

/// What the listener pinned, as tiles at the top of Library, as Music shows its pins: three
/// across, a song playing at a tap and everything else opening its page.
private struct PinnedGrid: View {
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "Pinned")
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: 3), spacing: 16) {
                ForEach(library.pins) { pin in
                    tile(pin)
                        .contextMenu {
                            PinMenuItem(pin: pin)
                            Button("Move Earlier", systemImage: "arrow.left") { withAnimation(.smooth) { library.movePin(pin, by: -1) } }
                                .disabled(library.pins.first == pin)
                            Button("Move Later", systemImage: "arrow.right") { withAnimation(.smooth) { library.movePin(pin, by: 1) } }
                                .disabled(library.pins.last == pin)
                        }
                }
            }
        }
        .padding(.horizontal, 20)
    }

    @ViewBuilder
    private func tile(_ pin: Pin) -> some View {
        switch pin {
        case .song(let song):
            Button { player.play([song]) } label: {
                card(title: song.title, subtitle: song.artistLine) { side in
                    ArtworkView(artwork: song.artwork, size: side, cornerRadius: 10)
                }
            }
            .buttonStyle(.plain)
        case .album(let album):
            link(.album(album), title: album.title, subtitle: album.artistLine) { ArtworkView(artwork: album.artwork, size: $0, cornerRadius: 10) }
        case .playlist(let playlist):
            link(.playlist(playlist), title: playlist.title, subtitle: playlist.subtitle) { ArtworkView(artwork: playlist.artwork, size: $0, cornerRadius: 10) }
        case .artist(let artist):
            link(.artist(artist), title: artist.name, subtitle: "Artist") { side in
                ArtworkView(artwork: artist.artwork, size: side, cornerRadius: side / 2)
            }
        case .userPlaylist(let id):
            if let playlist = library.userPlaylist(id) {
                link(.userPlaylist(id), title: playlist.name, subtitle: "Playlist") { PlaylistCover(playlist: playlist, size: $0, cornerRadius: 10) }
            }
        case .liked:
            link(.songs(title: "Liked Songs", source: .liked), title: "Liked Songs", subtitle: "Playlist") { side in
                JumpBackIn.cover(.liked(count: library.liked.count, songs: library.liked), size: side)
            }
        }
    }

    private func link(_ route: Route, title: String, subtitle: String?, @ViewBuilder cover: @escaping (CGFloat) -> some View) -> some View {
        NavigationLink(value: route) { card(route, title: title, subtitle: subtitle, cover: cover) }
            .buttonStyle(.plain)
    }

    /// The cover fills the column's width; its size comes from the column, never the image.
    /// `route` is the page it opens, which zooms out of the cover.
    private func card(_ route: Route? = nil, title: String, subtitle: String?, @ViewBuilder cover: @escaping (CGFloat) -> some View) -> some View {
        let round: Bool = if case .artist = route { true } else { false }
        return VStack(alignment: .leading, spacing: 5) {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay { GeometryReader { cover($0.size.width) } }
                .zoomSource(route, shape: RoundedRectangle(cornerRadius: round ? 400 : 10, style: .continuous))
            Text(title).font(.scaled(.footnote).weight(.medium)).lineLimit(1)
            if let subtitle {
                Text(subtitle).font(.scaled(.caption)).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}
