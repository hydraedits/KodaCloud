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
/// collections. Edit animates as Music's does: checks slide in, chevrons give way to handles,
/// hidden categories fade in where they belong and the rest of the page fades out.
struct LibraryView: View {
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    @State private var editing = false
    @State private var draftOrder: [LibrarySection] = []
    @State private var draftShown = Set<LibrarySection>()
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .title3) private var rowHeight: CGFloat = 50
    @ScaledMetric(relativeTo: .title2) private var checkWidth: CGFloat = 26
    /// The category being dragged by its handle, and how far it sits from its slot.
    @State private var dragging: LibrarySection?
    @State private var dragOffset: CGFloat = 0
    @State private var dragStart = 0

    /// Every category, in order. All stay on screen, the hidden ones closed to nothing, so Edit
    /// opens them in place, with the same slide as the rest, rather than adding them at once.
    private var rows: [LibrarySection] {
        editing ? draftOrder : library.librarySectionOrder
    }

    /// Shown outside Edit: chosen, and not Pinned, which is a grid below rather than a row.
    private func isOpen(_ section: LibrarySection) -> Bool {
        editing || (section != .pinned && library.librarySections.contains(section))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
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
        }
        #if os(iOS)
        .tabRootHeader {
            TabPageHeader(title: "Library", inNavigationBar: true) {
                RoundHeaderButton(title: editing ? "Done" : "Edit", systemImage: editing ? "checkmark" : "checklist") {
                    if editing { finishEditing() } else { startEditing() }
                }
            }
        }
        #endif
        .background(.background)
        .task { app.soundCloud.syncIfDue() }
        .refreshable {
            if app.roster.active.isSignedIn { await app.refreshAccount() }
            if app.soundCloud.connected || !app.soundCloud.publicURL.isEmpty { await app.soundCloud.sync() }
        }
        .onChange(of: app.roster.activeID) { _, _ in
            editing = false
        }
    }

    /// The categories, drawn here rather than by a system list so that everything Edit changes
    /// animates as Music's does: checks slide in from the left, handles from the right, hidden
    /// categories fade in where they belong. A handle drags its row to a new place.
    private var categories: some View {
        let lastOpen = rows.last(where: isOpen)
        return VStack(spacing: 0) {
            ForEach(rows) { section in
                let lifted = dragging == section
                let open = isOpen(section)
                categoryRow(section, last: section == lastOpen)
                    .frame(height: rowHeight)
                    .padding(.horizontal, 20)
                    .frame(height: open ? rowHeight : 0, alignment: .top)
                    .clipped()
                    .opacity(open ? 1 : 0)
                    .allowsHitTesting(open)
                    .accessibilityHidden(!open)
                    .background {
                        if lifted { Rectangle().fill(.background.secondary).shadow(color: .black.opacity(0.3), radius: 10, y: 4) }
                    }
                    .offset(y: lifted ? dragOffset : 0)
                    .zIndex(lifted ? 1 : 0)
            }
        }
        .coordinateSpace(.named("categories"))
        .sensoryFeedback(.selection, trigger: draftOrder)
    }

    /// The handle: follows the finger, and the row trades places with each neighbour it passes.
    private func handle(_ section: LibrarySection) -> some View {
        Image(systemName: "line.3.horizontal")
            .font(.scaled(.title3))
            .foregroundStyle(.secondary)
            .frame(width: 44, height: rowHeight)
            .contentShape(.rect)
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named("categories"))
                    .onChanged { value in
                        guard editing, let index = draftOrder.firstIndex(of: section) else { return }
                        if dragging != section {
                            dragging = section
                            dragStart = index
                        }
                        let target = min(max(dragStart + Int((value.translation.height / rowHeight).rounded()), 0), draftOrder.count - 1)
                        if target != index {
                            withAnimation(.snappy(duration: 0.25)) {
                                draftOrder.move(fromOffsets: [index], toOffset: target > index ? target + 1 : target)
                            }
                        }
                        let slot = draftOrder.firstIndex(of: section) ?? index
                        dragOffset = value.translation.height - CGFloat(slot - dragStart) * rowHeight
                    }
                    .onEnded { _ in
                        withAnimation(.snappy(duration: 0.25)) {
                            dragging = nil
                            dragOffset = 0
                        }
                    }
            )
            .accessibilityHidden(true)
    }

    private func startEditing() {
        draftOrder = library.librarySectionOrder
        draftShown = Set(library.librarySections)
        withAnimation(.snappy) {
            editing = true
        }
    }

    /// Nothing changes until Done.
    private func finishEditing() {
        withAnimation(.snappy) {
            library.setLibrarySections(draftShown, order: draftOrder)
            editing = false
        }
    }

    /// The same row in both modes, so Edit moves its parts rather than swapping it: a tap opens
    /// the category, or while editing shows or hides it. The check and the handle are always
    /// here, sized to nothing outside Edit, so they slide in and out with the row's content.
    private func categoryRow(_ section: LibrarySection, last: Bool) -> some View {
        let shown = draftShown.contains(section)
        return HStack(spacing: 0) {
            Button {
                if editing {
                    withAnimation(.snappy(duration: 0.2)) {
                        if shown { draftShown.remove(section) } else { draftShown.insert(section) }
                    }
                } else if let route = route(section) {
                    app.open(route)
                }
            } label: {
                HStack(spacing: 0) {
                    Image(systemName: shown ? "checkmark.circle.fill" : "circle")
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(shown ? AnyShapeStyle(.background) : AnyShapeStyle(.secondary), .primary)
                        .font(.scaled(.title2))
                        .frame(width: checkWidth)
                        .offset(x: editing ? 0 : -checkWidth)
                        .opacity(editing ? 1 : 0)
                        .frame(width: editing ? checkWidth + 16 : 0, alignment: .leading)
                        .clipped()
                    Image(systemName: section.symbol).font(.scaled(.title2)).frame(width: 26)
                        .padding(.trailing, 16)
                    Text(section.title).font(.scaled(.title3))
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.scaled(.footnote).weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .opacity(editing ? 0 : 1)
                }
                .foregroundStyle(.primary)
                .frame(maxHeight: .infinity)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .contextMenu {
                if !editing, section == .liked { PinMenuItem(pin: .liked) }
            }

            handle(section)
                .offset(x: editing ? 0 : 44)
                .opacity(editing ? 1 : 0)
                .frame(width: editing ? 44 : 0, alignment: .leading)
                .clipped()
                .padding(.trailing, editing ? -10 : 0)
        }
        .overlay(alignment: .bottom) {
            if !last {
                Divider().padding(.leading, (editing ? checkWidth + 16 : 0) + 42)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(editing && shown ? .isSelected : [])
        .accessibilityActions {
            if editing, let index = draftOrder.firstIndex(of: section) {
                if index > 0 {
                    Button("Move Up") { withAnimation(.snappy) { draftOrder.move(fromOffsets: [index], toOffset: index - 1) } }
                }
                if index < draftOrder.count - 1 {
                    Button("Move Down") { withAnimation(.snappy) { draftOrder.move(fromOffsets: [index], toOffset: index + 2) } }
                }
            }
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
            .contextMenu {
                PinMenuItem(pin: .userPlaylist(playlist.id))
                HidePlaylistMenuItem(playlist: .userPlaylist(playlist.id))
            }
        }
    }

    @ViewBuilder private func collection(_ item: MusicItem) -> some View {
        if let route = Route(item) {
            NavigationLink(value: route) {
                GeometryReader { geometry in
                    CoverCard(artwork: item.artwork, title: item.title, subtitle: subtitle(item), width: geometry.size.width, zoom: route,
                              isExplicit: item.isExplicit)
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
                            HidePlaylistMenuItem(playlist: pin)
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
                card(title: song.title, song: song, subtitle: song.artistLine) { side in
                    ArtworkView(artwork: song.artwork, size: side, cornerRadius: 10)
                }
            }
            .buttonStyle(.plain)
        case .album(let album):
            link(.album(album), title: album.title, isExplicit: album.isExplicit, subtitle: album.artistLine) { ArtworkView(artwork: album.artwork, size: $0, cornerRadius: 10) }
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
                PlaylistMosaic(songs: library.liked, size: side)
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "heart.fill")
                            .font(.scaledSystem(size: 13, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 28, height: 28)
                            .background(.black.opacity(0.45), in: .circle)
                            .padding(8)
                    }
            }
        }
    }

    private func link(_ route: Route, title: String, isExplicit: Bool? = nil, subtitle: String?, @ViewBuilder cover: @escaping (CGFloat) -> some View) -> some View {
        NavigationLink(value: route) { card(route, title: title, isExplicit: isExplicit, subtitle: subtitle, cover: cover) }
            .buttonStyle(.plain)
    }

    /// The cover fills the column's width; its size comes from the column, never the image.
    /// `route` is the page it opens, which zooms out of the cover.
    private func card(_ route: Route? = nil, title: String, isExplicit: Bool? = nil, song: Song? = nil, subtitle: String?, @ViewBuilder cover: @escaping (CGFloat) -> some View) -> some View {
        let round: Bool = if case .artist = route { true } else { false }
        return VStack(alignment: .leading, spacing: 5) {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay { GeometryReader { cover($0.size.width) } }
                .zoomSource(route, shape: RoundedRectangle(cornerRadius: round ? 400 : 10, style: .continuous))
            ExplicitTitle(title, isExplicit: isExplicit, song: song).font(.scaled(.footnote).weight(.medium)).lineLimit(1)
            if let subtitle {
                Text(subtitle).font(.scaled(.caption)).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}
