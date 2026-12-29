import KodaCore
import SwiftUI

/// The full-screen player.
struct NowPlayingView: View {
    enum Panel: Equatable {
        case artwork, lyrics, queue
    }

    @Environment(AppModel.self) private var app
    @Environment(Player.self) private var player
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.closeNowPlaying) private var closeNowPlaying
    @State private var panel: Panel
    @State private var isPanelAnimating = false
    /// The panels are where they belong, and what isn't shown can be put where it next sets off from.
    @State private var isPanelAtRest = true
    @State private var panelTransition = 0
    // Keep the outgoing panel through a reversal, but don't build an invisible
    // queue or fetch lyrics on every song change behind the artwork.
    @State private var contentPanel: Panel?
    /// The queue is up and the song in its own page has taken over from the one that came up with it.
    @State private var isQueueSettled: Bool
    @State private var isMovingRow = false
    #if os(iOS)
    @State private var queueScroll = QueueScroll()
    #endif
    /// How far down its page the song was when the queue was left, with History pulled down over it,
    /// or how far up, when the queue had been scrolled on past it.
    @State private var songDrop: CGFloat = 0
    /// The song was behind the controls, where the cover can't be seen to come from: it fades in as it rises.
    @State private var coverFadesIn = false
    /// The controls and what is under them, down to the bottom of the screen.
    @State private var foot: CGFloat = 0
    @ScaledMetric(relativeTo: .title3) private var detailsHeight: CGFloat = 50
    /// The song's row over the queue: the cover at rest is in its middle.
    private var headerHeight: CGFloat { max(96, detailsHeight + 32) }
    /// The title beside the small cover is one in the queue's page and one over the lyrics.
    @State private var titlePass = MarqueePass()
    @State private var bylinePass = MarqueePass()
    /// The one over the lyrics stands in for the one in the queue's page, and is simply there: faded in,
    /// the title was gone for a moment on the way from the queue to the lyrics.
    @State private var titleTakesOver = false
    var flight: PlayerArtworkFlight
    @Namespace private var artworkSpace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Room for the cover and the lyrics or queue side by side: a Mac window, an iPad in landscape.
    @State private var isWide = false
    /// The album's tall loop is ready to show.
    @State private var hasTallArt = false
    #if os(iOS)
    @State private var startMotionArt = false
    #else
    private let startMotionArt = true
    #endif
    @State private var size: CGSize = .zero

    /// `panel` is there from the first frame, not opened once the player is: its cover flies up from
    /// the mini-player to wherever that panel has it.
    init(flight: PlayerArtworkFlight = PlayerArtworkFlight(), panel: Panel = .artwork) {
        self.flight = flight
        _panel = State(initialValue: panel)
        _contentPanel = State(initialValue: panel == .artwork ? nil : panel)
        _isQueueSettled = State(initialValue: panel == .queue)
    }

    /// With a tall loop the album's art moves in place of the square cover, as Music shows it:
    /// across the top of the one-column player while its cover page is open, and down the whole
    /// cover column of the wide one, beside lyrics or Up Next too.
    private var showsMotionArt: Bool { hasTallArt && !player.defersArtworkEffects && (isWide || panel == .artwork) }

    /// The wide player's controls sit over the art's middle while lyrics or Up Next are beside it.
    private var sideArtWidth: CGFloat { SideMotionArt.width(in: size, beside: panel != .artwork) }

    var body: some View {
        ZStack {
            MeshBackground(palette: app.nowPlayingPalette.palette, isAnimating: startMotionArt && player.wantsToPlay && app.settings.animatesPlayerBackground)
            if startMotionArt, isWide, player.current != nil, !player.defersArtworkEffects {
                SideMotionArt(song: player.current, isPlaying: player.wantsToPlay, beside: panel != .artwork) { hasTallArt = $0 }
                    .opacity(showsMotionArt ? 1 : 0)
                    .animation(.smooth(duration: 0.6), value: hasTallArt)
            }
            if startMotionArt, !isWide, player.current != nil, !player.defersArtworkEffects {
                // Kept while lyrics or the queue are open, paused, so coming back doesn't load it again.
                FullScreenMotionArt(song: player.current, isPlaying: player.wantsToPlay && panel == .artwork) { hasTallArt = $0 }
                    .opacity(showsMotionArt ? 1 : 0)
                    .animation(.smooth(duration: 0.6), value: hasTallArt)
            }
            if isWide { wideLayout } else { tallLayout }
        }
        // Escape closes the player, in either layout, as it closes a full view anywhere on the Mac.
        .background {
            Button("Close") { close() }
                .keyboardShortcut(.cancelAction)
                .hidden()
        }
        .onGeometryChange(for: Bool.self) { $0.size.width >= 900 && $0.size.height >= 560 } action: { isWide = $0 }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .accessibilityAction(.escape) { close() }
        #if os(iOS)
        // Keep video discovery and layer setup out of the opening zoom.
        .task {
            guard !startMotionArt else { return }
            if !reduceMotion {
                do { try await Task.sleep(for: .milliseconds(700)) } catch { return }
            }
            startMotionArt = true
        }
        // Motion art and AutoMix can change mid-gesture. The mini-player
        // always uses the selected song's still image as its destination.
        .onChange(of: player.current?.artwork?.url, initial: true) {
            _, url in flight.artwork = url
        }
        .onChange(of: showsMotionArt ? (isWide ? .side : .tall) : .none, initial: true) { _, art in flight.fullArt = art }
        .onChange(of: app.nowPlayingPalette.palette, initial: true) { _, palette in flight.palette = palette }
        #endif
        .onChange(of: player.current?.id) { _, _ in
            if panel == .artwork && !isPanelAnimating { contentPanel = nil }
        }
        .onChange(of: panel) { _, panel in app.lastPanel = panel }
        .onChange(of: player.current == nil) { _, isEmpty in if isEmpty { close() } }
        .onChange(of: app.requestedPanel, initial: true) { _, requested in
            guard let requested else { return }
            app.requestedPanel = nil
            setPanel(requested)
        }
        .playlistPicker(whenOnTop: true)
        .songSharer(whenOnTop: true)
        .spotifyImporter(whenOnTop: true)
    }

    /// The phone's player: one column, the cover giving way to lyrics or the queue.
    private var tallLayout: some View {
            VStack(spacing: 0) {
                topBar
                tallPanel
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    // Vertical panel travel stays out of the controls. Sideways there is room for the
                    // lyrics' breathing dots and glowing words and for the queue's full-width rows.
                    .clipShape(PanelClip(below: isMovingRow ? foot : 0))
                controls
                    // Out of the way of a song that is being moved, as in Music: the queue has the
                    // whole screen until it is let go.
                    .offset(y: isMovingRow ? foot : 0)
                    .opacity(isMovingRow ? 0 : 1)
                    // The queue goes on behind them, and has no use for a finger there.
                    .background {
                        Color.clear
                            .contentShape(.rect)
                            .onTapGesture {}
                            .accessibilityHidden(true)
                            .padding(.horizontal, -24)
                    }
                    .onGeometryChange(for: CGFloat.self) { $0.size.height + $0.safeAreaInsets.bottom + 8 } action: { foot = $0 }
            }
            .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: isMovingRow)
            .padding(.horizontal, 24)
            .padding(.bottom, 8)
            .overlay {
                if player.current != nil { floatingArtwork }
            }
    }

    private var controls: some View {
        VStack(spacing: 0) {
            if case .failed(let message) = player.phase {
                FailureBanner(message: message) { player.resume() }
                    .padding(.top, 12)
            } else if let notice = player.notice {
                FailureBanner(message: notice)
                    .padding(.top, 12)
            }
            Scrubber()
                .keepsPlayerStill()
                .padding(.top, 20)
            TransportControls()
                .padding(.vertical, 18)
            VolumeSlider()
                .frame(height: 34)
                .keepsPlayerStill()
            bottomBar
                .padding(.top, 14)
        }
    }

    private struct PanelClip: Shape {
        var below: CGFloat

        var animatableData: CGFloat {
            get { below }
            set { below = newValue }
        }

        nonisolated func path(in rect: CGRect) -> Path {
            Path(CGRect(x: rect.minX - 40, y: rect.minY, width: rect.width + 80, height: rect.height + below))
        }
    }

    /// The song playing, in the queue's page.
    private var queueSong: some View {
        HStack(spacing: 14) {
            Button { setPanel(.artwork) } label: {
                MixingCovers(artwork: player.current?.artwork, mixing: player.mixing, cornerRadius: 0, animated: nil,
                             isPlaying: false, previewOnly: true) { _ in }
                    .frame(width: 64, height: 64)
                    .clipShape(.rect(cornerRadius: 8, style: .continuous))
                    .shadow(color: .black.opacity(0.25), radius: 8, y: 4)
                    .playerZoomQueueCover(isShown: showsQueueSong, foot: foot)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .opacity(flight.isMoving ? 0 : 1)
            .animation(nil, value: flight.isMoving)
            .accessibilityLabel("Show Album Artwork")
            songLines(title: .headline, byline: .subheadline, isShown: showsQueueSong, fadesBetweenSongs: false, isSmall: true)
                .frame(height: detailsHeight)
        }
        .opacity(showsQueueSong ? 1 : 0)
        .allowsHitTesting(showsQueueSong)
        .accessibilityHidden(!showsQueueSong)
    }

    private func queuePage(headerHeight: CGFloat) -> QueuePanel.Page {
        #if os(iOS)
        .init(header: AnyView(queueSong), headerHeight: headerHeight, foot: foot, isMovingRow: $isMovingRow,
              scroll: queueScroll) { isQueueSettled = true }
        #else
        .init(header: AnyView(queueSong), headerHeight: headerHeight, foot: foot, isMovingRow: $isMovingRow) { isQueueSettled = true }
        #endif
    }

    private var showsQueueSong: Bool { !isWide && panel == .queue && isQueueSettled }

    private var panelSwap: AnyTransition {
        .asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity), removal: .opacity)
    }

    /// Stable layers can reverse from their current presentation instead of removing and
    /// recreating matched headers. Content moves and fades inside the control-free viewport.
    private var tallPanel: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let height = geometry.size.height
            let expanded = panel == .artwork
            let coverSpace = max(0, height - detailsHeight - 24)
            let coverSide = min(width, coverSpace)
            // From the title under the cover to the one beside the small cover.
            let sweep = max(0, height - detailsHeight / 2 - headerHeight / 2)
            // Measured frame by frame in Music (iOS 27, nine openings and closings of its queue), as
            // are the fades below. What leaves and what arrives don't travel equally far, and
            // each is out of sight as it changes from one distance to the other.
            let drop = sweep * (isPanelAtRest ? 1 : 1.235)
            let rise = sweep * (isPanelAtRest ? 1.31 : 0.905)

            ZStack(alignment: .topLeading) {
                // A real container, not a Group: a Group hands its offset and fade to each panel
                // separately, so a panel swapped in arrived already in place instead of rising.
                ZStack {
                    // Switching straight from one to the other, the new panel rises from the bottom
                    // as it does from the cover, while the old one fades where it is.
                    if contentPanel == .lyrics {
                        LyricsPanel()
                            .padding(.top, headerHeight)
                            .transition(panelSwap)
                    } else if contentPanel == .queue {
                        QueuePanel(canInteract: { !isPanelAnimating && panel == .queue }, page: queuePage(headerHeight: headerHeight))
                            .transition(panelSwap)
                    }
                }
                .frame(width: width, height: max(0, height))
                // As one sheet with the title above it, up from below the cover and back down.
                .offset(y: expanded ? drop : 0)
                .animation(reduceMotion ? nil : expanded ? .easeInOut(duration: 0.18) : .easeInOut(duration: 0.24).delay(0.13)) {
                    $0.opacity(expanded ? 0 : 1)
                }
                // It scrolls from the first moment, as in Music. Its buttons wait for it to arrive.
                .allowsHitTesting(!expanded)
                .accessibilityHidden(expanded || isPanelAnimating)

                Color.clear
                    .frame(width: expanded ? coverSide : 64, height: expanded ? coverSide : 64)
                    .playerZoomCover(scale: expanded && !player.wantsToPlay ? 0.84 : 1, flight: flight)
                    .matchedGeometryEffect(id: "artwork", in: artworkSpace)
                    .position(x: expanded ? width / 2 : 32,
                              y: expanded ? 12 + coverSpace / 2 : headerHeight / 2 + songDrop)

                // One title under the cover, which sets off with it and is gone before the queue shows,
                // and one beside the small cover, the last thing to appear and the first to go. Not
                // one that turns into the other: that was tried in build 169 and isn't what Music does.
                songLines(title: .title3.bold(), byline: .title3, isShown: expanded,
                          fade: expanded ? .easeInOut(duration: 0.18).delay(0.135) : .easeInOut(duration: 0.1).delay(0.065))
                    .frame(width: width, height: detailsHeight)
                    .position(x: width / 2, y: height - detailsHeight / 2 - (expanded ? 0 : rise))
                // A new song's is simply there: over the queue, which moves up by one, a fade as well
                // was one thing too many.
                songLines(title: .headline, byline: .subheadline, isShown: !expanded && !showsQueueSong && !coverFadesIn,
                          fade: expanded || showsQueueSong || titleTakesOver ? nil : .easeInOut(duration: 0.17).delay(0.215), fadesBetweenSongs: false, isSmall: true)
                    .frame(width: max(0, width - 78), height: detailsHeight)
                    .position(x: (width + 78) / 2, y: headerHeight / 2 + songDrop + (expanded ? drop : 0))

                // Keep hit testing independent of the floating cover's matched transform.
                Button { setPanel(.artwork) } label: {
                    Color.clear
                        .frame(width: 64, height: 64)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .position(x: 32, y: headerHeight / 2)
                .allowsHitTesting(!expanded && !showsQueueSong)
                .accessibilityHidden(expanded || showsQueueSong)
                .accessibilityLabel("Show Album Artwork")
            }
        }
    }

    /// The wide player: the cover and controls hold the left, and lyrics or the queue open
    /// beside them instead of over the cover, as Music does on the Mac and iPad.
    private var wideLayout: some View {
        VStack(spacing: 0) {
            topBar
                .padding(.horizontal, 28)
                // Above the art, which reaches up behind it.
                .zIndex(1)
            HStack(spacing: 64) {
                VStack(spacing: 0) {
                    Spacer(minLength: 16)
                    bigArtwork
                    Spacer(minLength: 20)
                    titleRow
                    if case .failed(let message) = player.phase {
                        FailureBanner(message: message) { player.resume() }
                            .padding(.top, 12)
                    } else if let notice = player.notice {
                        FailureBanner(message: notice)
                            .padding(.top, 12)
                    }
                    Scrubber()
                        .keepsPlayerStill()
                        .padding(.top, 16)
                    TransportControls()
                        .padding(.vertical, 12)
                    VolumeSlider()
                        .frame(height: 34)
                        .keepsPlayerStill()
                    bottomBar
                        .padding(.top, 10)
                    Spacer(minLength: 16)
                }
                .frame(maxWidth: 440)
                .overlay {
                    if player.current != nil { floatingArtwork }
                }
                // Over the art's middle: the art starts at the window's edge, the row 48 points in.
                .frame(width: showsMotionArt && panel != .artwork ? max(440, sideArtWidth - 48) : nil)
                if panel != .artwork {
                    Group {
                        if panel == .lyrics { LyricsPanel() } else { QueuePanel(canInteract: { !isPanelAnimating && panel == .queue }) }
                    }
                    .frame(maxWidth: 620, maxHeight: .infinity)
                    .padding(.vertical, 16)
                    .transition(.opacity.combined(with: .offset(x: 40)))
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 48)
            .padding(.bottom, 16)
        }
    }

    /// Presented, it dismisses; on the Mac, where it is a layer of the window, the window closes it.
    private func close() {
        #if os(iOS)
        if flight.card?.close() == true { return }
        #endif
        if let closeNowPlaying { closeNowPlaying() } else { dismiss() }
    }

    /// Only the grab handle, close under the status bar, as in Music. The sleep timer takes its place.
    private var topBar: some View {
        ZStack(alignment: .top) {
            if app.sleepTimer.isActive {
                SleepTimerPill()
                    .padding(.top, 7)
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
            } else if !Platform.isMac {
                // A tap closes the player as well as a pull, for VoiceOver and Switch Control above all.
                // On the Mac the toolbar's back button and Esc do.
                Button {
                    #if os(iOS)
                    // Not before the card has come to rest, as in Music.
                    guard flight.hasSettled else { return }
                    #endif
                    close()
                } label: {
                    Capsule().fill(.white.opacity(0.4)).frame(width: 60, height: 4)
                        .padding(.top, 7)
                        .frame(width: 140, height: 32, alignment: .top)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
            }
        }
        .frame(maxWidth: .infinity, alignment: .top)
        .frame(height: Platform.isMac ? 52 : app.sleepTimer.isActive ? 44 : 24, alignment: .top)
        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: app.sleepTimer.isActive)
    }

    private func moreMenu(for song: Song) -> some View {
        Menu {
            SongMenuItems(song: song, isInPlayer: true)
            Section {
                SleepTimerMenu()
                if panel == .lyrics { LyricsTimingMenu(songId: song.id) }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.scaled(.title3).weight(.semibold))
                .frame(width: 44, height: 44)
        }
        .buttonStyle(TransportButtonStyle(diameter: 44))
        .menuIndicator(.hidden)
        .accessibilityLabel("More")
    }

    /// Where the big cover goes. The cover itself is `floatingArtwork`, drawn once over
    /// the whole screen, so it moves and resizes between here and the compact header
    /// rather than fading out of one and into the other.
    private var bigArtwork: some View {
        GeometryReader { geometry in
            let side = min(geometry.size.width, geometry.size.height)
            Color.clear
                .frame(width: side, height: side)
                .playerZoomCover(scale: player.wantsToPlay ? 1 : 0.84, flight: flight)
                .matchedGeometryEffect(id: "artwork", in: artworkSpace)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .aspectRatio(1, contentMode: .fit)
    }

    private var floatingArtwork: some View {
        let big = isWide || panel == .artwork
        let radius: CGFloat = big ? 18 : 8
        // The animated cover plays only at full size, as in Music, not in the lyrics and queue header.
        // Rounded by the clip below, which goes from one radius to the other as the cover grows and
        // shrinks. The picture's own corners don't: they jumped, and showed inside the clip's.
        return MixingCovers(artwork: player.current?.artwork, mixing: player.mixing, cornerRadius: player.mixing == nil ? 0 : radius,
                            animated: startMotionArt && big && !showsMotionArt && !player.defersArtworkEffects ? player.current : nil,
                            isPlaying: player.wantsToPlay, previewOnly: player.defersArtworkEffects) { flight.showsSquareLoop = $0 }
            .clipShape(.rect(cornerRadius: radius, style: .continuous))
            .shadow(color: .black.opacity(big ? 0.35 : 0.25), radius: big ? 30 : 8, y: big ? 18 : 4)
            // Pause and resume own the scale. Buffer changes during Next shouldn't
            // restart the animation or bounce the artwork on every tap.
            .animation(reduceMotion ? nil : .smooth(duration: 0.3)) { cover in
                cover.scaleEffect(big && !player.wantsToPlay ? 0.84 : 1)
            }
            .matchedGeometryEffect(id: "artwork", in: artworkSpace, isSource: false)
            // The full-screen loop takes the square cover's place.
            .opacity(showsMotionArt && (isWide || panel == .artwork) ? 0 : 1)
            .animation(.smooth(duration: 0.6), value: hasTallArt)
            .opacity(flight.isMoving || showsQueueSong ? 0 : 1)
            .animation(nil, value: flight.isMoving || showsQueueSong)
            .opacity(coverFadesIn ? 0 : 1)
            // The visible compact placeholder owns the button's actual hit area.
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private var titleRow: some View {
        songLines(title: .title3.bold(), byline: .title3, isShown: true)
    }

    /// The byline: one artist opens at a tap, several offer a choice.
    private func artistButton(font: Font, isShown: Bool, pass: MarqueePass? = nil) -> some View {
        ArtistLinks(line: player.current?.artistLine ?? "", artists: player.current?.artists ?? [], open: { app.open(.artist($0)) }) {
            MarqueeText(text: player.current?.artistLine ?? "", font: font, isStill: !isShown, pass: pass)
                .foregroundStyle(.white.opacity(0.7))
        }
    }

    /// Title, byline and like button. A new song's lines fade in over the last one's, and
    /// lines too long to fit scroll sideways, as in Music. `fade` is how they come and go, heart and all.
    private func songLines(title: Font, byline: Font, isShown: Bool, fade: Animation? = nil, fadesBetweenSongs: Bool = true, isSmall: Bool = false) -> some View {
        HStack(alignment: .center, spacing: 4) {
            ZStack {
                HStack(alignment: .center, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        MarqueeText(text: player.current?.title ?? "", font: title, isExplicit: player.current?.isExplicit == true, isStill: !isShown, pass: isSmall ? titlePass : nil)
                        artistButton(font: byline, isShown: isShown, pass: isSmall ? bylinePass : nil)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if let song = player.current {
                        LikeButton(song: song)
                    }
                }
                .id(player.current?.id)
                .transition(.opacity)
            }
            .animation(reduceMotion || player.isSkippingRapidly || !fadesBetweenSongs ? nil : .smooth(duration: 0.35), value: player.current?.id)
            // Beside what a new song replaces, not in it, so its menu can stay open through one. The
            // dots end short of the margin, as in Music; the space to be pressed goes past it.
            if let song = player.current { moreMenu(for: song).padding(.trailing, -6) }
        }
        .animation(reduceMotion ? nil : fade) {
            $0.opacity(isShown ? 1 : 0)
        }
        .allowsHitTesting(isShown && !isPanelAnimating)
        .accessibilityHidden(!isShown || isPanelAnimating)
    }

    /// Lyrics, AirPlay and the queue, as plain symbols like the transport above them, each
    /// centred in the same third of the width as the control above it.
    private var bottomBar: some View {
        HStack(spacing: 0) {
            panelButton(.lyrics, systemImage: "quote.bubble", activeImage: "quote.bubble.fill", label: "Lyrics")
                .frame(maxWidth: .infinity)
            AirPlayButton()
                #if os(macOS)
                // AppKit's route button draws its symbol as large as its view, so the view is the
                // size of the symbols beside it.
                .frame(width: CGFloat(20).scaled, height: CGFloat(20).scaled)
                #endif
                .frame(width: 52, height: 40)
                .frame(maxWidth: .infinity)
            panelButton(.queue, systemImage: "list.bullet", activeImage: "list.bullet", label: "Queue")
                .frame(maxWidth: .infinity)
        }
    }

    /// `activeImage` is spelled out because not every symbol has a filled form; `list.bullet.fill` draws nothing.
    private func panelButton(_ target: Panel, systemImage: String, activeImage: String, label: String) -> some View {
        let active = panel == target
        return Button {
            #if os(iOS)
            // The cover is still on its way up, and can't set off for the corner from there.
            guard flight.hasSettled else { return }
            // At rest, but the copy of the cover that came up with the card is there for a while
            // yet. Left there, it stayed at full size while the player's own went to its corner.
            flight.finishOpening()
            #endif
            setPanel(panel == target ? .artwork : target)
        } label: {
            Image(systemName: active ? activeImage : systemImage)
                .font(.scaled(.body).weight(.semibold))
                .frame(width: 52, height: 40)
        }
        .buttonStyle(PlayerToggleStyle(isOn: active))
        .sensoryFeedback(.selection, trigger: active)
        .accessibilityLabel(label)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    /// With Reduce Motion the panel changes in place, without the cover travelling across the screen.
    private func setPanel(_ next: Panel) {
        guard next != panel else { return }
        panelTransition += 1
        let transition = panelTransition
        // Mount the requested panel behind the cover before starting its movement.
        // It is built, hidden, a frame before it moves: built in the same frame as the motion, a
        // panel took the motion's first frames on the phone and arrived already in place. This
        // holds while the last one is still going down, too: it is leaving, so it can go at once.
        if panel == .artwork, next != .artwork, contentPanel != next {
            var swap = Transaction()
            swap.disablesAnimations = true
            withTransaction(swap) { contentPanel = next }
            isPanelAnimating = !reduceMotion
            DispatchQueue.main.async {
                guard transition == panelTransition else { return }
                movePanel(to: next, transition: transition)
            }
            return
        }
        #if os(iOS)
        // The page rests at its song each time it is opened, wherever it was left, as in Music.
        if next == .queue { queueScroll.returnToSong() }
        // The cover that flies is put over the one in the page before it sets off.
        if showsQueueSong, let down = queueScroll.down, abs(down) >= 1 {
            let lowest = queueScroll.lowestSong(over: foot)
            var swap = Transaction()
            swap.disablesAnimations = true
            withTransaction(swap) {
                isQueueSettled = false
                titleTakesOver = true
                // Further on in the queue the song has gone off the top. The cover comes down from
                // there, as in Music: from just past the edge of the screen, however far it had gone,
                // since from further away it would have to rush.
                songDrop = down <= -headerHeight / 2 - 32 ? -headerHeight - 110 : min(down, lowest)
                coverFadesIn = down > lowest
            }
            isPanelAnimating = !reduceMotion
            DispatchQueue.main.async {
                guard transition == panelTransition else { return }
                movePanel(to: next, transition: transition)
            }
            return
        }
        #endif
        movePanel(to: next, transition: transition)
    }

    private func movePanel(to next: Panel, transition: Int) {
        let animation: Animation? = reduceMotion ? nil : .smooth(duration: 0.314)
        isPanelAnimating = !reduceMotion
        titleTakesOver = showsQueueSong
        isQueueSettled = false
        withAnimation(animation, completionCriteria: .logicallyComplete) {
            if next != .artwork { contentPanel = next }
            panel = next
            isPanelAtRest = false
            coverFadesIn = false
            // The title goes down with the page it was in.
            if next != .artwork { songDrop = 0 }
        } completion: {
            // An interrupted animation can complete after the replacement has started.
            guard transition == panelTransition else { return }
            isPanelAnimating = false
            isPanelAtRest = true
            songDrop = 0
            if next == .artwork {
                titlePass.end()
                bylinePass.end()
            }
            #if os(iOS)
            if next != .queue { queueScroll.returnToSong() }
            #endif
            guard next == .queue else { return }
            // Not before the title has faded in.
            Task {
                try? await Task.sleep(for: .milliseconds(reduceMotion ? 0 : 150))
                if transition == panelTransition { isQueueSettled = true }
            }
        }
    }
}

/// The cover's colours as a slowly moving mesh. It holds still while paused so it costs nothing then.
struct MeshBackground: View {
    let palette: Palette
    let isAnimating: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 15, paused: !isAnimating || reduceMotion)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            MeshGradient(width: 3, height: 3, points: points(t), colors: palette.mesh)
        }
        .overlay(Color.black.opacity(0.18))
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.8), value: palette)
    }

    private func points(_ t: TimeInterval) -> [SIMD2<Float>] {
        // Only the inner points drift; the corners and edges stay put so the mesh always fills the screen.
        let a = Float(sin(t * 0.35)) * 0.12, b = Float(cos(t * 0.27)) * 0.12
        return [
            [0, 0], [0.5 + a * 0.5, 0], [1, 0],
            [0, 0.5 + b * 0.5], [0.5 + a, 0.5 + b], [1, 0.5 - a * 0.5],
            [0, 1], [0.5 - b * 0.5, 1], [1, 1],
        ]
    }
}

struct LikeButton: View {
    let song: Song
    @Environment(Library.self) private var library

    var body: some View {
        let liked = library.isLiked(song)
        Button {
            library.toggleLike(song)
        } label: {
            Image(systemName: liked ? "heart.fill" : "heart")
                .font(.scaled(.title3).weight(.semibold))
                .foregroundStyle(liked ? Color.pink : .white)
                .contentTransition(.symbolEffect(.replace))
                .symbolEffect(.bounce, value: liked)
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.impact(weight: .light), trigger: liked)
        .accessibilityLabel(liked ? "Unlike" : "Like")
    }
}

/// Previous, play/pause and next, each centred in a third of the width, the same thirds
/// the bottom bar uses, so the two rows line up. With skip buttons on (Settings), they sit
/// at either end, smaller, and the row is shared five ways.
struct TransportControls: View {
    @Environment(AppModel.self) private var app
    @Environment(Player.self) private var player
    @State private var rewinds = 0
    @State private var advances = 0

    var body: some View {
        let settings = app.settings
        let interval = settings.skipInterval
        HStack(spacing: 0) {
            if settings.showsSkipButtons {
                skipButton(interval.backSymbol, label: "Back \(interval.rawValue) Seconds", size: 24, taps: rewinds) {
                    rewinds += 1
                    player.skip(by: -interval.seconds)
                }
                .frame(maxWidth: .infinity)
                .disabled(player.phase != .ready)
            }
            SkipButton(isBack: true, size: 32, width: 72, height: 60)
                .frame(maxWidth: .infinity)
            PlayPauseButton(size: 44)
                .frame(maxWidth: .infinity)
            SkipButton(isBack: false, size: 32, width: 72, height: 60)
                .frame(maxWidth: .infinity)
            if settings.showsSkipButtons {
                skipButton(interval.forwardSymbol, label: "Ahead \(interval.rawValue) Seconds", size: 24, taps: advances) {
                    advances += 1
                    player.skip(by: interval.seconds)
                }
                .frame(maxWidth: .infinity)
                .disabled(player.phase != .ready)
            }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: rewinds + advances)
        .disabled(player.current == nil)
    }

    /// Only the pressed button answers: its own symbol bounces.
    private func skipButton(_ symbol: String, label: String, size: CGFloat, taps: Int, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.scaledSystem(size: size))
                .symbolEffect(.bounce.down, value: taps)
                // Up to 72 wide: five to a row still fits the narrowest iPhone.
                .frame(maxWidth: 72, minHeight: 60)
        }
        .buttonStyle(TransportButtonStyle())
        .accessibilityLabel(label)
    }
}

/// Every toggle in Now Playing: white with a dark symbol while on, plain or faintly filled
/// while off. Drawn by Koda rather than with an interactive glass layer, which can take the
/// touch for itself so the button's action never runs.
struct PlayerToggleStyle: ButtonStyle {
    var isOn: Bool
    /// The fill behind the symbol while off: none for a lone symbol, faint for a row of toggles.
    var offFill: Double = 0

    func makeBody(configuration: Configuration) -> some View {
        ToggleBody(label: configuration.label, isOn: isOn, offFill: offFill, pressed: configuration.isPressed)
    }

    private struct ToggleBody: View {
        let label: Configuration.Label
        let isOn: Bool
        let offFill: Double
        let pressed: Bool
        @Environment(\.colorScheme) private var colorScheme

        var body: some View {
            // Plain colours from the colour scheme, never the `.background` or hierarchical `.primary`
            // styles: in the Mac's side panel those resolve to the inspector's translucent material,
            // and the symbols took on whatever was behind the window or faded into it. Now Playing
            // forces the dark scheme, so it still reads white with a dark symbol while on.
            let ink = colorScheme == .dark ? Color.white : Color.black
            let paper = colorScheme == .dark ? Color.black : Color.white
            label
                .foregroundStyle(isOn ? paper : ink)
                .background {
                    Capsule().fill(ink.opacity(isOn ? (pressed ? 0.85 : 1) : offFill + (pressed ? 0.12 : 0)))
                }
                .contentShape(.capsule)
                .scaleEffect(pressed ? 0.95 : 1)
                .animation(.snappy(duration: 0.2), value: pressed)
                .animation(.smooth(duration: 0.25), value: isOn)
        }
    }
}

private struct FailureBanner: View {
    let message: String
    /// Nil when there is nothing to try again.
    var retry: (() -> Void)?

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
            Text(message).font(.scaled(.footnote)).frame(maxWidth: .infinity, alignment: .leading)
            if let retry {
                Button("Retry", action: retry).font(.scaled(.footnote).weight(.semibold)).buttonStyle(.glass)
            }
        }
        .padding(12)
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
    }
}

/// Time left on the sleep timer, at the top of Now Playing; a tap changes or ends it.
private struct SleepTimerPill: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        Menu {
            SleepTimerMenu()
        } label: {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Label(app.sleepTimer.label(at: context.date), systemImage: "moon.fill")
                    .font(.scaled(.footnote).weight(.semibold).monospacedDigit())
                    .padding(.horizontal, 12)
                    .frame(height: 30)
            }
            .glassEffect(.regular.interactive(), in: .capsule)
        }
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .accessibilityLabel("Sleep timer")
    }
}

/// Shift synced lyrics for the playing song, when they run ahead of or behind the singing.
private struct LyricsTimingMenu: View {
    let songId: String
    @Environment(Library.self) private var library

    var body: some View {
        let offset = library.lyricsOffset(for: songId)
        Menu {
            Button("Show Lyrics Earlier", systemImage: "backward") { library.setLyricsOffset(offset - 0.2, for: songId) }
            Button("Show Lyrics Later", systemImage: "forward") { library.setLyricsOffset(offset + 0.2, for: songId) }
            if offset != 0 {
                Button("Reset Timing", systemImage: "arrow.counterclockwise") { library.setLyricsOffset(0, for: songId) }
            }
        } label: {
            Label(offset == 0 ? "Lyrics Timing" : String(format: "Lyrics Timing (%+.1fs)", offset), systemImage: "timer")
        }
        // The menu stays open between steps, so the listener can nudge and watch the lyrics move.
        #if os(iOS)
        .menuActionDismissBehavior(.disabled)
        #endif
    }
}

extension EnvironmentValues {
    /// Closes Now Playing when it is shown as part of a window rather than presented.
    @Entry var closeNowPlaying: (() -> Void)? = nil
}
