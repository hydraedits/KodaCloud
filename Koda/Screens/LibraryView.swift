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
/// collections. Edit turns the categories into a checklist in place, as Music does.
struct LibraryView: View {
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    @State private var showsProfile = false
    @State private var editing = false
    @State private var draftOrder: [LibrarySection] = []
    @State private var draftShown = Set<LibrarySection>()
    @Environment(\.dynamicTypeSize) private var typeSize

    private var sections: [LibrarySection] { library.librarySections.filter { $0 != .pinned } }

    var body: some View {
        Group {
            if editing { sectionEditor } else { overview }
        }
        .navigationTitle("Library")
        #if os(iOS)
        .toolbarTitleDisplayMode(.inlineLarge)
        #endif
        .task { app.soundCloud.syncIfDue() }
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

    /// Every category with a check to show it and a handle to move it. Nothing changes until Done.
    /// The checks are drawn here rather than by list selection, which would also shade the row.
    private var sectionEditor: some View {
        List {
            ForEach(draftOrder) { section in
                let shown = draftShown.contains(section)
                Button {
                    if shown { draftShown.remove(section) } else { draftShown.insert(section) }
                } label: {
                    HStack(spacing: 14) {
                        Image(systemName: shown ? "checkmark.circle.fill" : "circle")
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(shown ? AnyShapeStyle(.background) : AnyShapeStyle(.secondary), .primary)
                            .font(.scaled(.title3))
                            .contentTransition(.symbolEffect(.replace))
                        Image(systemName: section.symbol).font(.scaled(.title3)).frame(width: 26)
                        Text(section.title).font(.scaled(.body))
                    }
                    .foregroundStyle(.primary)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(shown ? .isSelected : [])
            }
            .onMove { draftOrder.move(fromOffsets: $0, toOffset: $1) }
        }
        .listStyle(.plain)
        #if os(iOS)
        .environment(\.editMode, .constant(.active))
        #endif
    }

    private func startEditing() {
        draftOrder = library.librarySectionOrder
        draftShown = Set(library.librarySections)
        withAnimation(.smooth) { editing = true }
    }

    private func finishEditing() {
        library.setLibrarySections(draftShown, order: draftOrder)
        withAnimation(.smooth) { editing = false }
    }

    private var overview: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                VStack(spacing: 0) {
                    ForEach(sections) { section in
                        category(section)
                        if section != sections.last { Divider().padding(.leading, 42) }
                    }
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 20)

                if library.librarySections.contains(.pinned), !library.pins.isEmpty { PinnedGrid() }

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
            .padding(.vertical, 12)
        }
        .refreshable {
            if app.roster.active.isSignedIn { await app.refreshAccount() }
            if app.soundCloud.connected || !app.soundCloud.publicURL.isEmpty { await app.soundCloud.sync() }
        }
    }

    @ViewBuilder
    private func category(_ section: LibrarySection) -> some View {
        switch section {
        case .liked:
            NavigationLink(value: Route.songs(title: "Liked Songs", source: .liked)) { categoryLabel(section) }
                .contextMenu { PinMenuItem(pin: .liked) }
        case .artists: NavigationLink(value: Route.libraryCollection(.artists)) { categoryLabel(section) }
        case .albums: NavigationLink(value: Route.libraryCollection(.albums)) { categoryLabel(section) }
        case .genres: NavigationLink(value: Route.libraryGenres) { categoryLabel(section) }
        case .playlists: NavigationLink(value: Route.libraryCollection(.playlists)) { categoryLabel(section) }
        case .downloads: NavigationLink(value: Route.songs(title: section.title, source: .downloaded)) { categoryLabel(section) }
        case .offline: NavigationLink(value: Route.songs(title: section.title, source: .offline)) { categoryLabel(section) }
        case .recent: NavigationLink(value: Route.songs(title: section.title, source: .recent)) { categoryLabel(section) }
        case .history: NavigationLink(value: Route.history) { categoryLabel(section) }
        case .stats: NavigationLink(value: Route.stats) { categoryLabel(section) }
        case .pinned: EmptyView()
        }
    }

    private func categoryLabel(_ section: LibrarySection) -> some View {
        HStack(spacing: 16) {
            Image(systemName: section.symbol).font(.scaled(.title2)).foregroundStyle(.primary).frame(width: 26)
            Text(section.title).font(.scaled(.title3)).foregroundStyle(.primary)
            Spacer(minLength: 8)
            Image(systemName: "chevron.right").font(.scaled(.footnote).weight(.semibold)).foregroundStyle(.tertiary)
        }
        .padding(.vertical, 11)
        .contentShape(.rect)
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
