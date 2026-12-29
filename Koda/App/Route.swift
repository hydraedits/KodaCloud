import KodaCore
import SwiftUI

/// Every page a navigation stack can push.
enum Route: Hashable {
    case album(AlbumSummary)
    case artist(ArtistSummary)
    case playlist(PlaylistSummary)
    case mood(Mood)
    /// A plain list of songs the app already holds: liked, recently played.
    case songs(title: String, source: SongSource)
    case shelf(Shelf)
    /// A playlist made on this phone.
    case userPlaylist(UUID)
    /// Listening statistics in full (the Mac's; the iPhone has Recap).
    case stats
    /// Recap, opened on a period, or on the newest month when nil.
    case recap(RecapPeriod?)
    /// A period's top songs, up to a hundred.
    case recapSongs(RecapPeriod)
    /// Every play, by day.
    case history
    case libraryCollection(LibraryCollectionsView.Kind)
    case libraryGenres
    /// The playlists hidden from Library, to bring back.
    case hiddenPlaylists
    /// A YouTube video's watch page.
    case video(Video)
    /// A YouTube channel's page.
    case channel(id: String, name: String)
    /// The videos watched, most recent first.
    case watched
    /// A playlist of videos: Watch Later (`WL`), Liked Videos (`LL`).
    case videoPlaylist(id: String, title: String)
    /// Videos downloaded to watch without a connection.
    case videoDownloads
    /// A topic's shelves: Music, Live, News…
    case explore(ExploreTopic)
    /// The channels the account subscribes to.
    case subscribedChannels
    /// Songs the app put together, such as Your Mix.
    case songList(title: String, subtitle: String?, songs: [Song])
    /// The Christmas present's mix.
    case christmasMix([Song])
    /// The player, as a page of its own on the Mac, zooming out of the player bar's cover.
    case nowPlaying

    enum SongSource: Hashable {
        case liked, recent, downloaded
        /// Every song held whole on the device: downloads and songs kept from listening.
        case offline
    }

    init?(_ item: MusicItem) {
        switch item {
        case .album(let a): self = .album(a)
        case .artist(let a): self = .artist(a)
        case .playlist(let p): self = .playlist(p)
        case .song: return nil
        }
    }
}

extension View {
    /// The destinations every tab's stack can reach. A stack inside a sheet turns `zoomCollections`
    /// off: the system's zoom hides the whole sheet there until it has finished (#67).
    func routeDestinations(zoomCollections: Bool = true, rootHeaderInNavigationBar: Bool = false) -> some View {
        modifier(RouteDestinations(zoomCollections: zoomCollections, rootHeaderInNavigationBar: rootHeaderInNavigationBar))
    }

    /// Marks the cover a page opens from, so the page zooms out of it (iPhone): the system's
    /// zoom transition, as Photos and the App Store open things.
    func zoomSource(_ route: Route?, shape: RoundedRectangle = RoundedRectangle(cornerRadius: 10, style: .continuous)) -> some View {
        modifier(ZoomSource(route: route, shape: shape))
    }
}

private struct RouteDestinations: ViewModifier {
    let zoomCollections: Bool
    let rootHeaderInNavigationBar: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// One per stack: a cover marked in it is found by the page pushed onto the same stack.
    @Namespace private var zoom

    func body(content: Content) -> some View {
        let zoomCollections = self.zoomCollections && !reduceMotion
        content
            .navigationPageInteractionBoundary()
            .environment(\.routeZoom, zoomCollections ? zoom : nil)
            .navigationDestination(for: Route.self) { route in
                let zooms = zoomCollections && route.zooms
                destination(route)
                    .navigationPageInteractionBoundary(zoom: zooms ? CoverZoomID(route: route.zoomID, stack: zoom) : nil)
                    .background {
                        // A shared-bar fade also hides the root's incoming title/controls.
                        // UIKit already transitions these items when the root owns a toolbar.
                        if !rootHeaderInNavigationBar { NavigationBarTransitionFade() }
                    }
                    .zoomTransition(zooms ? route : nil, in: zoom)
                    // Set again here: a pushed page doesn't always take the stack's root environment.
                    .environment(\.routeZoom, zoomCollections ? zoom : nil)
            }
    }

    @ViewBuilder
    private func destination(_ route: Route) -> some View {
        switch route {
        case .album(let album): AlbumView(summary: album)
        case .artist(let artist): ArtistView(summary: artist)
        case .playlist(let playlist): PlaylistView(summary: playlist)
        case .mood(let mood): MoodView(mood: mood)
        case .songs(let title, let source): SavedSongsView(title: title, source: source)
        case .shelf(let shelf): ShelfGridView(shelf: shelf)
        case .userPlaylist(let id): UserPlaylistView(id: id)
        case .stats: StatsView()
        case .recap(let period): RecapView(start: period)
        case .recapSongs(let period): RecapSongsView(period: period)
        case .history: HistoryView()
        case .libraryCollection(let kind): LibraryCollectionsView(kind: kind)
        case .libraryGenres: LibraryGenresView()
        case .hiddenPlaylists: HiddenPlaylistsView()
        case .video(let video): VideoWatchView(video: video)
        case .channel(let id, let name): ChannelView(channelId: id, name: name)
        case .watched: VideoLibraryView()
        case .videoPlaylist(let id, let title): VideoPlaylistView(playlistId: id, title: title)
        case .videoDownloads: VideoDownloadsView()
        case .explore(let topic): ExploreView(topic: topic)
        case .subscribedChannels: SubscribedChannelsView()
        case .songList(let title, let subtitle, let songs): SongListView(title: title, subtitle: subtitle, songs: songs)
        case .christmasMix(let songs): ChristmasMixView(songs: songs)
        case .nowPlaying: NowPlayingPage()
        }
    }
}

extension Route {
    /// Pages that open out of a cover; the rest push as usual.
    var zooms: Bool {
        switch self {
        case .album, .artist, .playlist, .userPlaylist: true
        default: false
        }
    }

    /// The route as its cover is known by. A saved album can learn its explicit mark while its
    /// page is open; the page must still find the cover it came from.
    var zoomID: Route {
        guard case .album(var album) = self else { return self }
        album.isExplicit = nil
        return .album(album)
    }
}

private struct ZoomSource: ViewModifier {
    let route: Route?
    /// The cover's own corners, which the page keeps as it grows out of them (a circle is a
    /// square rounded by half its side).
    let shape: RoundedRectangle
    @Environment(\.routeZoom) private var zoom

    func body(content: Content) -> some View {
        #if os(iOS)
        if let route, route.zooms, let zoom {
            content
                .coverZoomSource(CoverZoomID(route: route.zoomID, stack: zoom))
                .matchedTransitionSource(id: route.zoomID, in: zoom) { $0.clipShape(shape) }
        } else {
            content
        }
        #else
        content
        #endif
    }
}

private extension View {
    @ViewBuilder
    func zoomTransition(_ route: Route?, in zoom: Namespace.ID) -> some View {
        #if os(iOS)
        if let route {
            navigationTransition(.zoom(sourceID: route.zoomID, in: zoom))
        } else {
            self
        }
        #else
        self
        #endif
    }
}

extension EnvironmentValues {
    /// The stack's namespace for zoom transitions; nil outside a stack.
    @Entry var routeZoom: Namespace.ID? = nil
}

/// Now Playing pushed onto a page's stack, with the system's zoom out of the player bar's cover
/// (`matchedTransitionSource` "player" in the namespace the window provides).
struct NowPlayingPage: View {
    @Environment(\.nowPlayingZoom) private var zoom
    @Environment(AppModel.self) private var app

    var body: some View {
        #if os(iOS)
        if let zoom {
            NowPlayingView(panel: app.lastPanel)
                .navigationTitle("Now Playing")
                .navigationTransition(.zoom(sourceID: "player", in: zoom))
        } else {
            NowPlayingView(panel: app.lastPanel)
                .navigationTitle("Now Playing")
        }
        #else
        // AppKit's SwiftUI has no zoom transition; the page pushes as any other does.
        NowPlayingView(panel: app.lastPanel)
            .navigationTitle("Now Playing")
        #endif
    }
}

extension EnvironmentValues {
    /// The namespace the player bar's cover is marked in, for Now Playing to zoom out of.
    @Entry var nowPlayingZoom: Namespace.ID? = nil
}

/// Coordinate the complete native bar, including Back, with the actual navigation
/// transition. An interactive pop drives the same animation in either direction.
private struct NavigationBarTransitionFade: View {
    var body: some View {
        #if os(iOS)
        Observer().frame(width: 0, height: 0).allowsHitTesting(false).accessibilityHidden(true)
        #else
        EmptyView()
        #endif
    }

    #if os(iOS)
    private struct Observer: UIViewControllerRepresentable {
        func makeUIViewController(context: Context) -> Controller { Controller() }
        func updateUIViewController(_ controller: Controller, context: Context) {}
    }

    private final class Controller: UIViewController {
        override func loadView() {
            view = UIView()
            view.isUserInteractionEnabled = false
        }
        private var needsAppearanceFade = true
        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            if parent != nil { fadeInIfNeeded() }
        }
        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            fadeInIfNeeded()
        }
        override func viewIsAppearing(_ animated: Bool) {
            super.viewIsAppearing(animated)
            fadeInIfNeeded()
        }
        override func viewWillLayoutSubviews() {
            super.viewWillLayoutSubviews()
            fadeInIfNeeded()
        }
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            needsAppearanceFade = false
        }
        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            needsAppearanceFade = true
            _ = fade(appearing: false)
        }
        private func fadeInIfNeeded() {
            if needsAppearanceFade, fade(appearing: true) { needsAppearanceFade = false }
        }
        private func fade(appearing: Bool) -> Bool {
            // SwiftUI can forward an unanimated child appearance during an animated
            // navigation transition. Use the actual coordinator, once parented.
            guard let nav = navigationController,
                  let coordinator = transitionCoordinator ?? nav.transitionCoordinator,
                  coordinator.isAnimated else { return false }
            // Between detail pages the navigation controller already transitions its items.
            let root = nav.viewControllers.first
            let other = coordinator.viewController(forKey: appearing ? .from : .to)
            guard other === root else { return false }
            let bar = nav.navigationBar
            if appearing { bar.alpha = 0 }
            coordinator.animate(alongsideTransition: { _ in
                bar.alpha = appearing ? 1 : 0
            }, completion: { _ in
                // Restore after both completion and cancellation; Search owns its visibility.
                bar.alpha = 1
            })
            #if DEBUG
            if ProcessInfo.processInfo.environment["KODA_UI_SMOKE"] == "1" {
                print("NAV_BAR_FADE appearing=\(appearing) interactive=\(coordinator.isInteractive) duration=\(coordinator.transitionDuration)")
            }
            #endif
            return true
        }
    }
    #endif
}
