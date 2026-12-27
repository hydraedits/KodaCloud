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
    @State private var panel: Panel = .artwork
    @State private var isPanelAnimating = false
    @State private var panelTransition = 0
    // Keep the outgoing panel through a reversal, but don't build an invisible
    // queue or fetch lyrics on every song change behind the artwork.
    @State private var contentPanel: Panel?
    @ScaledMetric(relativeTo: .title3) private var detailsHeight: CGFloat = 50
    var flight = PlayerArtworkFlight()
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
                    // Lyrics already reserve side bleed for breathing dots and glowing words.
                    // Clip vertical panel travel while retaining that horizontal drawing room.
                    .padding(.horizontal, SyncedLyrics.bleed)
                    .clipped()
                    .padding(.horizontal, -SyncedLyrics.bleed)
                if case .failed(let message) = player.phase {
                    FailureBanner(message: message) { player.resume() }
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
            .padding(.horizontal, 24)
            .padding(.bottom, 8)
            .overlay {
                if player.current != nil { floatingArtwork }
            }
    }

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
            let headerHeight = max(96, detailsHeight + 32)
            let coverSpace = max(0, height - detailsHeight - 24)
            let coverSide = min(width, coverSpace)
            // From the title under the cover to the one beside the small cover.
            let sweep = max(0, height - detailsHeight / 2 - headerHeight / 2)

            ZStack(alignment: .topLeading) {
                // A real container, not a Group: a Group hands its offset and fade to each panel
                // separately, so a panel swapped in arrived already in place instead of rising.
                ZStack {
                    // Switching straight from one to the other, the new panel rises from the bottom
                    // as it does from the cover, while the old one fades where it is.
                    if contentPanel == .lyrics {
                        LyricsPanel()
                            .transition(panelSwap)
                    } else if contentPanel == .queue {
                        QueuePanel(canInteract: { !isPanelAnimating && panel == .queue })
                            .transition(panelSwap)
                    }
                }
                .frame(width: width, height: max(0, height - headerHeight))
                // As one sheet with the title above it, up from below the cover and back down, as in
                // Music. Any other distance and the queue's buttons cross the title (#83).
                .offset(y: headerHeight + (expanded ? sweep : 0))
                .animation(reduceMotion ? nil : .easeOut(duration: expanded ? 0.15 : 0.22)) {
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
                              y: expanded ? 12 + coverSpace / 2 : headerHeight / 2)

                // One title under the cover and one beside the small cover. They travel between the
                // two places on top of each other, the one that goes fading out, heart and all, as
                // the other fades in.
                songLines(title: .title3.bold(), byline: .title3, isShown: expanded, indent: expanded ? 0 : 78, scale: expanded ? (1, 1) : (1 / 1.15, 1 / 1.27))
                    .frame(width: width, height: detailsHeight)
                    .position(x: width / 2, y: height - detailsHeight / 2 - (expanded ? 0 : sweep))
                // Its words start where the other's do and at their size: a few points apart, the two
                // read as double while one gave way to the other.
                // A new song's is simply there: over the queue, which moves up by one, a fade as well
                // was one thing too many.
                songLines(title: .headline, byline: .subheadline, isShown: !expanded, indent: expanded ? -78 : 0, scale: expanded ? (1.15, 1.27) : (1, 1), fadesBetweenSongs: false)
                    .frame(width: max(0, width - 78), height: detailsHeight)
                    .position(x: (width + 78) / 2, y: headerHeight / 2 + (expanded ? sweep : 0))

                // Keep hit testing independent of the floating cover's matched transform.
                Button { setPanel(.artwork) } label: {
                    Color.clear
                        .frame(width: 64, height: 64)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .position(x: 32, y: headerHeight / 2)
                .allowsHitTesting(!expanded)
                .accessibilityHidden(expanded)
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
            SongMenuItems(song: song)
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
            .opacity(flight.isMoving ? 0 : 1)
            .animation(nil, value: flight.isMoving)
            // The visible compact placeholder owns the button's actual hit area.
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private var titleRow: some View {
        songLines(title: .title3.bold(), byline: .title3, isShown: true)
    }

    /// The byline: one artist opens at a tap, several offer a choice.
    private func artistButton(font: Font, isShown: Bool) -> some View {
        ArtistLinks(line: player.current?.artistLine ?? "", artists: player.current?.artists ?? [], open: { app.open(.artist($0)) }) {
            MarqueeText(text: player.current?.artistLine ?? "", font: font, isStill: !isShown)
                .foregroundStyle(.white.opacity(0.7))
        }
    }

    /// Title, byline and like button. A new song's lines fade in over the last one's, and
    /// lines too long to fit scroll sideways, as in Music. `indent` and
    /// `scale` move and size the words but not the heart; the scales are how much
    /// wider the same words are under the cover, measured. The font sets larger type closer, so its
    /// point sizes say too much, and the two lines drifted apart along their length.
    private func songLines(title: Font, byline: Font, isShown: Bool, indent: CGFloat = 0,
                           scale: (title: CGFloat, byline: CGFloat) = (1, 1), fadesBetweenSongs: Bool = true) -> some View {
        HStack(alignment: .center, spacing: 4) {
            ZStack {
                HStack(alignment: .center, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        MarqueeText(text: player.current?.title ?? "", font: title, isStill: !isShown)
                            // About the points that bring the lines as close together, or as far
                            // apart, as they are at the other size.
                            .scaleEffect(scale.title, anchor: UnitPoint(x: 0, y: 1.33))
                        artistButton(font: byline, isShown: isShown)
                            .scaleEffect(scale.byline, anchor: UnitPoint(x: 0, y: 0.18))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .offset(x: indent)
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
        // On their way before they fade, and fading in while there is still way to go, as in Music.
        // The two overlap: one after the other, and the heart, in the same place in both, blinked out.
        .animation(reduceMotion ? nil : isShown ? .easeOut(duration: 0.2).delay(0.05) : .easeInOut(duration: 0.17).delay(0.02)) {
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
        movePanel(to: next, transition: transition)
    }

    private func movePanel(to next: Panel, transition: Int) {
        let animation: Animation? = reduceMotion ? nil : .smooth(duration: 0.35)
        isPanelAnimating = !reduceMotion
        withAnimation(animation, completionCriteria: .logicallyComplete) {
            if next != .artwork { contentPanel = next }
            panel = next
        } completion: {
            // An interrupted animation can complete after the replacement has started.
            guard transition == panelTransition else { return }
            isPanelAnimating = false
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
    @State private var backs = 0
    @State private var forwards = 0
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
            skipButton("backward.fill", label: "Previous", taps: backs) {
                backs += 1
                player.previous()
            }
            .frame(maxWidth: .infinity)
            PlayPauseButton(size: 44)
                .frame(maxWidth: .infinity)
            skipButton("forward.fill", label: "Next", taps: forwards) {
                forwards += 1
                player.next()
            }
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
        .sensoryFeedback(.impact(weight: .light), trigger: backs + forwards + rewinds + advances)
        .disabled(player.current == nil)
    }

    /// Only the pressed button answers: its own symbol bounces.
    private func skipButton(_ symbol: String, label: String, size: CGFloat = 32, taps: Int, action: @escaping () -> Void) -> some View {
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

/// A soft circle behind the symbol while it is held, as Music's transport buttons show.
private struct TransportButtonStyle: ButtonStyle {
    var diameter: CGFloat = 64

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                Circle()
                    .fill(.white.opacity(configuration.isPressed ? 0.14 : 0))
                    .frame(width: diameter, height: diameter)
            }
            .contentShape(.rect)
            .scaleEffect(configuration.isPressed ? 0.9 : 1)
            .animation(.snappy(duration: 0.2), value: configuration.isPressed)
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
    let retry: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
            Text(message).font(.scaled(.footnote)).frame(maxWidth: .infinity, alignment: .leading)
            Button("Retry", action: retry).font(.scaled(.footnote).weight(.semibold)).buttonStyle(.glass)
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
