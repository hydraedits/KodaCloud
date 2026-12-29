import KodaCore
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(Player.self) private var player
    @State private var homePath: [Route] = []
    @State private var radioPath: [Route] = []
    @State private var libraryPath: [Route] = []
    @State private var searchPath: [Route] = []
    @State private var videosPath: [Route] = []
    @State private var subscriptionsPath: [Route] = []
    @State private var watchedPath: [Route] = []
    @State private var videoSearchPath: [Route] = []
    @Namespace private var playerTransition
    @State private var playerFlight = PlayerArtworkFlight()
    #if os(iOS)
    @State private var playerWindow = PlayerWindow()
    @State private var growingTabIcons = GrowingTabIcons()
    #endif
    /// Whether Now Playing is up, in a window of its own on iPhone (`PlayerWindow`). The model's
    /// `isNowPlayingPresented` mirrors it, for opening and closing from elsewhere.
    @State private var showsNowPlaying = false
    /// Another device's controls (Koda Cloud), opened from the mini player while it plays there.
    @State private var remoteSheet: RemoteSheetID?
    /// A recap's story asked for from outside a page (its notification, Siri); owned here for the
    /// same reason as Now Playing's, and mirrored from `AppModel.recapStory`.
    @State private var recapStory: RecapPeriod?
    /// This season's "Recap is here" greeting while it is up, and whether it was answered with
    /// See My Recap (opened once the sheet has gone, since a cover can't rise under a sheet).
    @State private var recapSplash: RecapPreview?
    @State private var opensSplashRecap = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.displayScale) private var displayScale

    private var showsSnow: Bool {
        let videos = model.videos
        let videoShows = videos.current != nil && (videos.isPlaying || videos.isOnItsPage)
        // Now Playing covers the window, which only pauses the snow, so the drifts are still
        // there when it closes.
        return model.settings.mode == .music && !showsVideoBar && !videoShows
    }

    private var showsVideoBar: Bool {
        let videos = model.videos
        return videos.current != nil && !videos.isOnItsPage && (model.settings.mode == .video || videos.isPlaying)
    }

    /// The splash due now, if nothing else is in front: in music mode (Recap is the music's),
    /// never over the welcome, a profile, an update notice, Now Playing, a story, another
    /// device's controls, or any sheet or alert the root shows. A second sheet asked for while one
    /// is up is never shown, so it would wait unanswered and hold the update notice back.
    private var dueRecapSplash: RecapPreview? {
        guard !Platform.isMac, model.settings.mode == .music, model.onboarding == nil, !model.isProfilePresented,
              model.updates.offered == nil, !showsNowPlaying, recapStory == nil, model.recapStory == nil, remoteSheet == nil,
              model.playlistTarget == nil, model.shareTarget == nil, model.videoDownloadTarget == nil,
              model.spotifyTarget == nil, !model.isAddingProfile, model.linkError == nil, model.sentOffer == nil
        else { return nil }
        return RecapSplash.due(on: .now, shownYear: model.settings.recapSplashYear(for: model.roster.activeID),
                               years: model.recap.previews[.year] ?? [])
    }

    /// Either answer, a swipe down included, is the answer for this season. See My Recap opens
    /// its page on the current tab with the story over it, so closing the story lands there.
    private func answeredRecapSplash() {
        defer { opensSplashRecap = false }
        guard let year = RecapSplash.year(on: .now) else { return }
        model.settings.setRecapSplashYear(year, for: model.roster.activeID)
        guard opensSplashRecap, let period = model.recap.previews[.year]?.first(where: {
            Calendar.current.component(.year, from: $0.period.start) == year
        })?.period else { return }
        model.open(.recap(period))
        recapStory = period
    }

    var body: some View {
        Group {
            #if os(iOS)
            phone
            #else
            MacRootView()
            #endif
        }
        // Again for another profile, whose pages are its own.
        .task(id: Preloader.Moment(app: model)) { await Preloader.run(app: model, scale: displayScale) }
    }

#if os(iOS)
    // Keep the edge above the stack throughout push and interactive pop. Removing it
    // when the path changes makes a quick swipe-back lose the blur and then snap it on.
    private var showsMusicScrollEdge: Bool {
        switch model.selectedTab {
        case .home, .radio, .library, .search: true
        default: false
        }
    }

    private func openPlayer() {
        // Not while its card is still closing up into the mini-player, as in Music: opened again
        // from there, the new card and what was left of the old one were on screen together (#77).
        guard !showsNowPlaying, playerFlight.landingCard == nil, player.current != nil else { return }
        showsNowPlaying = true
    }

    /// In a window of its own, so that a page still opening or closing carries on under it.
    private func presentPlayer() {
        PlayerCoverZoom.rememberThumbnail(playerFlight, artwork: player.current?.artwork?.url)
        playerFlight.line = { AnyView(MiniPlayerLine(isInline: $0).environment(player)) }
        playerFlight.hasLanded = { playerWindow.hide() }
        playerFlight.dismiss = {
            playerWindow.close(animated: false)
            showsNowPlaying = false
        }
        playerWindow.open(playerFlight, content: NowPlayingView(flight: playerFlight, panel: model.lastPanel)
            .environment(\.closeNowPlaying) { showsNowPlaying = false }
            .appEnvironment(model))
    }

    private var phone: some View {
        @Bindable var model = model
        return TabView(selection: $model.selectedTab) {
            if model.settings.mode == .music {
                Tab("Home", systemImage: "house.fill", value: AppTab.home) {
                    NavigationStack(path: $homePath) {
                        // A fresh Home for each profile: its own mix, picks and snapshot.
                        HomeView().id(model.roster.activeID).routeDestinations(rootHeaderInNavigationBar: true)
                    }.scrollIndicatorPriority(revision: homePath.hashValue)
                }
                Tab("Radio", systemImage: "dot.radiowaves.left.and.right", value: AppTab.radio) {
                    NavigationStack(path: $radioPath) {
                        RadioView().routeDestinations(rootHeaderInNavigationBar: true)
                    }.scrollIndicatorPriority(revision: radioPath.hashValue)
                }
                Tab("Library", systemImage: "square.stack.fill", value: AppTab.library) {
                    NavigationStack(path: $libraryPath) {
                        LibraryView().routeDestinations(rootHeaderInNavigationBar: true)
                    }.scrollIndicatorPriority(revision: libraryPath.hashValue)
                }
                Tab(value: AppTab.search, role: .search) {
                    NavigationStack(path: $searchPath) {
                        SearchView().routeDestinations()
                    }.scrollIndicatorPriority(revision: searchPath.hashValue)
                }
            } else {
                Tab("Home", systemImage: "play.rectangle.fill", value: AppTab.videos) {
                    NavigationStack(path: $videosPath) {
                        // Each profile's own feed and watched list.
                        VideoHomeView(feed: model.videoFeed(.home)).id(model.roster.activeID).routeDestinations()
                    }.scrollIndicatorPriority(revision: videosPath.hashValue)
                }
                if model.roster.active.isSignedIn {
                    Tab("Subscriptions", systemImage: "person.2.crop.square.stack.fill", value: AppTab.subscriptions) {
                        NavigationStack(path: $subscriptionsPath) {
                            VideoHomeView(feed: model.videoFeed(.subscriptions)).id(model.roster.activeID).routeDestinations()
                        }.scrollIndicatorPriority(revision: subscriptionsPath.hashValue)
                    }
                }
                Tab("Library", systemImage: "rectangle.stack.fill", value: AppTab.watched) {
                    NavigationStack(path: $watchedPath) {
                        VideoLibraryView().routeDestinations()
                    }.scrollIndicatorPriority(revision: watchedPath.hashValue)
                }
                Tab(value: AppTab.videoSearch, role: .search) {
                    NavigationStack(path: $videoSearchPath) {
                        VideoSearchView().routeDestinations()
                    }.scrollIndicatorPriority(revision: videoSearchPath.hashValue)
                }
            }
        }
        // Each mode opens on its own Home.
        .onChange(of: model.settings.mode) { _, mode in
            if model.selectedTab.mode != mode { model.selectedTab = mode == .music ? .home : .videos }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .task { await growingTabIcons.watch() }
        // iOS 27 made the automatic edge effect hard: an opaque band under the bars. A soft one
        // blurs content progressively instead. It applies to every scroll view below here.
        .scrollEdgeEffectStyle(.soft, for: .all)
        .overlay(alignment: .top) {
            StatusBarEdgeEffect().opacity(showsMusicScrollEdge ? 1 : 0)
        }
        // One bar under the tabs: a video left playing away from its page (in video mode, or
        // still playing in music mode, so it can always be stopped), else the songs' player,
        // which belongs to music mode.
        .modifier(MiniPlayerAccessory(isEnabled: !model.isSelectingSongs
                                      && (showsVideoBar || ((player.current != nil || model.live.remote != nil) && model.settings.mode == .music))) {
            if showsVideoBar {
                VideoMiniPlayer(playback: model.videos) {
                    if let video = model.videos.current { model.open(.video(video)) }
                }
            } else if let remote = model.live.remote {
                // Another of the profile's devices plays and this one doesn't: show and control it there.
                RemoteMiniPlayer(peer: remote) { remoteSheet = RemoteSheetID(id: remote.id) }
            } else {
                // The zoom starts from the thumbnail, which grows into the player's cover (#77).
                MiniPlayer(zoom: playerTransition, flight: playerFlight) { openPlayer() }
            }
        })
        // The tabs stay where they are behind the player's zoom, as behind an album's (#77).
        .background { PlayerZoomStillTabs(isOpen: showsNowPlaying) }
        .background { PlayerWarmUp(isOpen: showsNowPlaying) }
        // In season, snow over the music side, settling on Home's cards and the mini player.
        // Never over a video; a full-screen cover such as Now Playing pauses it.
        .overlay { SnowfallOverlay(isWanted: showsSnow, isPaused: showsNowPlaying || recapStory != nil || model.onboarding != nil) }
        .sheet(item: $remoteSheet) { sheet in
            RemotePlayerSheet(peerID: sheet.id).appEnvironment(model)
        }
        .onChange(of: model.isNowPlayingPresented) { _, shown in
            // The card closes itself up into the mini-player and then calls `dismiss`.
            if !shown, showsNowPlaying, playerFlight.card?.close() == true { return }
            showsNowPlaying = shown
        }
        .onChange(of: showsNowPlaying) { _, shown in
            model.isNowPlayingPresented = shown
            if shown { presentPlayer() } else { playerWindow.close(animated: true) }
        }
        .onChange(of: scenePhase) { _, phase in playerWindow.scenePhase = phase }
        // Now Playing opens already in the song's colours, rather than fading into them mid-zoom.
        .task(id: player.defersArtworkEffects ? nil : player.current?.artwork) {
            if !player.defersArtworkEffects { await model.nowPlayingPalette.load(player.current?.artwork) }
        }
        .playlistPicker(whenOnTop: !showsNowPlaying)
        .songSharer(whenOnTop: !showsNowPlaying)
        .videoDownloader(whenOnTop: !showsNowPlaying)
        .spotifyImporter(whenOnTop: !showsNowPlaying)
        .sheet(isPresented: $model.isProfilePresented) { ProfileView().appEnvironment(model) }
        // A new release found by the daily check; never over the welcome or Settings, which
        // shows it itself when asked from there.
        .sheet(item: Binding(get: { model.onboarding == nil && !model.isProfilePresented && recapSplash == nil && recapStory == nil
                                    ? model.updates.offered : nil },
                             set: { if $0 == nil { model.updates.dismiss() } })) { release in
            UpdateNoticeView(release: release).appEnvironment(model)
        }
        .sheet(isPresented: $model.isAddingProfile) { AddProfileView().appEnvironment(model) }
        // "Your 2026 Recap is here", once a season for a listener with a year to look back on.
        .sheet(item: $recapSplash, onDismiss: answeredRecapSplash) { preview in
            RecapSplashView(preview: preview) { opensSplashRecap = true }
                .appEnvironment(model)
        }
        .onChange(of: dueRecapSplash?.id, initial: true) {
            if recapSplash == nil, let due = dueRecapSplash { recapSplash = due }
        }
        // The splash needs this season's year read from the plays, which Home reads only with
        // its own Recap card on; asked again on coming back, as the season may have begun since.
        .task(id: RecapSplashCheck(phase: scenePhase, profile: model.roster.activeID)) {
            guard scenePhase == .active, let year = RecapSplash.year(on: .now), model.settings.recapSplashYear(for: model.roster.activeID) != year else { return }
            // A moment after launch, so it doesn't greet the listener before the app does.
            try? await Task.sleep(for: .seconds(1.5))
            await model.recap.refresh()
        }
        #if os(iOS)
        // The Christmas icon goes on by itself once a season (and comes off after it), a moment
        // after the app is in front and never over the welcome, since iOS confirms it with an alert.
        .task(id: FestiveIconCheck(phase: scenePhase, onboarding: model.onboarding != nil)) {
            guard scenePhase == .active, model.onboarding == nil else { return }
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            await FestiveIconAuto.check(settings: model.settings)
        }
        #endif
        .fullScreenCover(item: $model.onboarding) { start in
            OnboardingView(start: start, music: model.music, library: model.library).appEnvironment(model)
        }
        .recapStories($recapStory)
        .onChange(of: model.recapStory, initial: true) { _, period in
            guard let period else { return }
            recapStory = period
            model.recapStory = nil
        }
        // Pages opened in another profile (its playlists, its liked songs) aren't this one's.
        .onChange(of: model.roster.activeID) {
            homePath = []
            radioPath = []
            libraryPath = []
            searchPath = []
            videosPath = []
            subscriptionsPath = []
            watchedPath = []
            videoSearchPath = []
        }
        .onOpenURL { url in
            if !model.open(url) { model.linkError = "Koda can open links to YouTube and YouTube Music (songs, videos, albums, playlists, artists and channels) and Spotify (songs, albums and playlists)." }
        }
        // A command to another device (or something sent to one) that didn't get there; the
        // remote player's sheet shows it itself while it is up.
        .modifier(CommandFailureAlert(isEnabled: remoteSheet == nil && !showsNowPlaying && !model.isProfilePresented))
        // Something another device sent here to open; waits for the sheets to go.
        .modifier(SentOfferAlert(isEnabled: remoteSheet == nil && !showsNowPlaying && !model.isProfilePresented))
        .alert("Couldn't Open Link", isPresented: Binding(get: { model.linkError != nil }, set: { if !$0 { model.linkError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.linkError ?? "")
        }
        .onChange(of: model.pendingRoute) { _, route in
            guard let route else { return }
            model.pendingRoute = nil
            switch model.selectedTab {
            case .home: homePath.append(route)
            case .radio: radioPath.append(route)
            case .library: libraryPath.append(route)
            case .videos: videosPath.append(route)
            case .subscriptions: subscriptionsPath.append(route)
            case .watched: watchedPath.append(route)
            case .videoSearch: videoSearchPath.append(route)
            case .search: searchPath.append(route)
            }
        }
    }
#endif
}

/// Which device's controls are open.
struct RemoteSheetID: Identifiable, Hashable {
    let id: String
}

#if os(iOS)
/// The mini player as the tab bar's accessory; hidden while nothing is queued where the system allows it.
private struct MiniPlayerAccessory<Accessory: View>: ViewModifier {
    let isEnabled: Bool
    @ViewBuilder var accessory: () -> Accessory

    func body(content: Content) -> some View {
        if #available(iOS 26.1, *) {
            content.tabViewBottomAccessory(isEnabled: isEnabled, content: accessory)
        } else {
            content.tabViewBottomAccessory(content: accessory)
        }
    }
}
#endif

/// When to look at the Christmas icon again: coming back to the app, or the welcome closing.
private struct FestiveIconCheck: Equatable {
    var phase: ScenePhase
    var onboarding: Bool
}

/// When to read the plays for the Recap splash again: coming back to the app, or another profile.
private struct RecapSplashCheck: Equatable {
    var phase: ScenePhase
    var profile: UUID
}
