import KodaCore
import SwiftUI

/// Shuffle, repeat and autoplay over the list of what plays next.
///
/// On the phone (`page`) the whole page scrolls, as in Music: the song playing on top of the toggles
/// and the queue, and above it what was played before, out of sight until it is pulled down.
struct QueuePanel: View {
    /// What the phone's player adds.
    struct Page {
        /// The song playing: its cover and title, which scroll with the queue.
        let header: AnyView
        let headerHeight: CGFloat
        /// From the bottom of the panel to that of the screen, where the controls are. They make
        /// room for the queue while one of its rows is moved.
        let foot: CGFloat
        let isMovingRow: Binding<Bool>
        #if os(iOS)
        let scroll: QueueScroll
        #endif
        let scrolls: () -> Void
    }

    var canInteract: () -> Bool = { true }
    var page: Page?
    @Environment(AppModel.self) private var model
    @Environment(Player.self) private var player
    @Environment(Library.self) private var library
    @Environment(ExplicitMarks.self) private var marks: ExplicitMarks?
    /// What the last Clear or Remove took out, offered back for a few seconds.
    @State private var undo: Undo?
    @State private var removals = 0
    @State private var isScrolling = false
    @State private var scrollEdges = ScrollEdges()
    @State private var seen = Seen()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    #if os(iOS)
    private var scroll: QueueScroll? { page?.scroll }
    /// The songs above, as they were when the page last came to rest: one more is put there once
    /// the queue has gone on, not while its rows move.
    @State private var past: [PlayedSong] = []
    @State private var whereabouts = Shown()
    private var place: QueueScroll.Place {
        get { whereabouts.place }
        nonmutating set { whereabouts.place = newValue }
    }
    @State private var asksToClear = false
    @AppStorage("queueHistoryClearedAt") private var clearedAt = 0.0
    #endif
    @ScaledMetric(relativeTo: .subheadline) private var textHeight: CGFloat = 40
    @ScaledMetric(relativeTo: .headline) private var headingHeight: CGFloat = 24

    /// How far the list reaches out past the toggles, to the edges of the phone's screen: a row that
    /// is picked up is a band right across it.
    fileprivate static let margin: CGFloat = 24

    /// What was next when the list was last drawn. Only looked at, so not observed.
    private final class Seen {
        var ids: [QueueItem.ID] = []
    }

    private var nextIDs: [QueueItem.ID] { player.upcoming.prefix(30).map(\.id) }

    /// The queue went on, or back, by a song or a few: the rows move up or down to where they belong,
    /// as in Music. Another queue altogether is drawn afresh, not shuffled about row by row.
    private var hasStepped: Bool {
        guard let last = seen.ids.first else { return false }
        let next = nextIDs
        guard let first = next.first else { return seen.ids.count == 1 }
        return first != last && (seen.ids.contains(first) || next.contains(last))
    }

    #if os(iOS)
    /// Where the page is, for what lies over the list, and only that. When the list's own view read
    /// it, the list was laid out again as the song went off the top, and a list that is pulled on
    /// past its end is put back there each time: it jumped under the finger.
    @Observable final class Shown {
        var place = QueueScroll.Place()
    }

    /// Drawn again as the page moves, without what is around it.
    private struct Following<Content: View>: View {
        let shown: Shown
        @ViewBuilder let content: (QueueScroll.Place) -> Content

        var body: some View { content(shown.place) }
    }
    #endif

    private struct ScrollEdges: Equatable {
        var top = false
        var bottom = false
    }

    private enum Undo: Equatable {
        case cleared([Song])
        /// One song, and where it stood among the upcoming ones.
        case removed(Song, at: Int)

        var label: String {
            switch self {
            case .cleared: "Undo"
            case .removed: "Undo Remove"
            }
        }
    }

    var body: some View {
        Group {
            #if os(iOS)
            if let page { scrollingPage(page) } else { panel }
            #else
            panel
            #endif
        }
        .sensoryFeedback(.selection, trigger: [player.isShuffled ? 1 : 0, player.repeatMode == .off ? 0 : player.repeatMode == .one ? 1 : 2,
                                               player.autoplay ? 1 : 0, player.transitions == .off ? 0 : player.transitions == .autoMix ? 1 : 2])
        .sensoryFeedback(.impact(weight: .light), trigger: removals)
        .accessibilityHidden(!canInteract())
        .task(id: undo) {
            guard undo != nil else { return }
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            undo = nil
        }
    }

    /// Beside the cover, on the Mac and the iPad: only the queue scrolls.
    private var panel: some View {
        VStack(spacing: 12) {
            modeToggles
            // Above the list rather than a sticky section header: iOS draws those on a band
            // of their own, which showed as an outline over the songs scrolling under it.
            heading
            List { queueRows(above: 0) { _ in } }
                .listStyle(.plain)
                .transaction(value: player.current?.id) { [hasStepped] in
                    if hasStepped, !reduceMotion, !player.isSkippingRapidly { $0.animation = .smooth(duration: 0.35) }
                }
                .onChange(of: nextIDs, initial: true) { _, ids in seen.ids = ids }
                // Shuffle reorders every row; a fresh list draws only the rows on screen,
                // where diffing would animate a move for each of hundreds of songs.
                .id(player.isShuffled)
                // Native effects leave the scroll indicator outside the fade. Only show an
                // edge while moving and when there is more content beyond that edge.
                .scrollEdgeEffectStyle(.soft, for: .all)
                .scrollEdgeEffectHidden(!isScrolling || !scrollEdges.top, for: .top)
                .scrollEdgeEffectHidden(!isScrolling || !scrollEdges.bottom, for: .bottom)
                .onScrollPhaseChange { _, phase in isScrolling = phase.isScrolling }
                .onChange(of: player.isShuffled) { _, _ in isScrolling = false }
                .onScrollGeometryChange(for: ScrollEdges.self) { geometry in
                    let overflows = geometry.contentSize.height + geometry.contentInsets.top +
                        geometry.contentInsets.bottom > geometry.containerSize.height + 1
                    return ScrollEdges(
                        top: overflows && geometry.contentOffset.y + geometry.contentInsets.top > 1,
                        bottom: overflows && geometry.contentOffset.y + geometry.containerSize.height <
                            geometry.contentSize.height + geometry.contentInsets.bottom - 1)
                } action: { _, edges in
                    scrollEdges = edges
                }
                .scrollContentBackground(.hidden)
                .padding(.horizontal, -Self.margin)
        }
    }

    private var heading: some View {
        HStack {
            Text(player.upcoming.isEmpty ? "Nothing Up Next" : "Up Next")
                .font(.scaled(.headline))
                .foregroundStyle(Color.primary)
            Spacer()
            if let undo {
                Button(undo.label) { perform(undo) }
                    .buttonStyle(.plain)
                    .font(.scaled(.subheadline).weight(.semibold))
                    .foregroundStyle(Color.primary)
                    .transition(.opacity)
            } else if !player.upcoming.isEmpty {
                Button("Clear") { clear() }
                    .buttonStyle(.plain)
                    .font(.scaled(.subheadline))
                    .foregroundStyle(Color.secondary)
                    .transition(.opacity)
            }
        }
        .animation(.smooth(duration: 0.2), value: undo)
    }

    /// `above` is how many rows the list has before these.
    private func queueRows(above: Int, moving: @escaping (Bool) -> Void) -> some View {
        ForEach(player.upcoming) { item in
            QueueRow(song: item.song, unavailable: player.unavailableUpcoming.contains(item.id), canMove: canInteract, rows: above..<(above + player.upcoming.count), moving: moving)
                .frame(height: page == nil ? nil : rowHeight - 12)
                .contentShape(.rect)
                .onTapGesture(coordinateSpace: .global) { point in
                    guard canInteract(), !isUnderHeading(point) else { return }
                    comeToSong()
                    player.jump(to: item.id)
                }
                // The cover lines up with the toggles and the heading above.
                .listRowInsets(EdgeInsets(top: 6, leading: Self.margin, bottom: 6, trailing: Self.margin))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                    Button("Remove", systemImage: "minus.circle", role: .destructive) { remove(item) }
                }
                .contextMenu {
                    menu(for: item)
                } preview: {
                    // Drawn apart from the page, it doesn't have what the page's views share.
                    SongPreview(song: item.song).environment(marks)
                }
                .accessibilityAction(named: "Remove from Queue") { remove(item) }
                // For VoiceOver, which can't drag a row by its lines.
                .accessibilityAction(named: "Play Next") { moveToTop(item) }
        }
        // On the phone a row is moved by the lines at its end (`QueueGrip`), on the Mac
        // by itself. Edit mode has such lines of its own, but it also switches every
        // swipe action off, which left songs impossible to remove.
        .onMove { source, destination in
            guard canInteract() else { return }
            player.moveUpcoming(fromOffsets: source, toOffset: destination)
        }
    }

    /// The song that was picked is about to play. The page goes to it.
    private func comeToSong() {
        #if os(iOS)
        scroll?.comeToSong(glides: !reduceMotion)
        #endif
    }

    /// The headings at the top are drawn over the rows, which are still there for a finger.
    private func isUnderHeading(_ point: CGPoint) -> Bool {
        #if os(iOS)
        scroll?.isUnderHeading(point) == true
        #else
        false
        #endif
    }

    private var rowHeight: CGFloat { max(44, textHeight) + 12 }

    #if os(iOS)
    /// The toggles and "Up Next", which stay at the top when the song has scrolled away.
    private var barHeight: CGFloat { 40 + 12 + headingHeight + 8 }
    private var historyHeight: CGFloat { headingHeight + 20 }

    private var bar: some View {
        VStack(spacing: 12) {
            modeToggles
            heading.frame(height: headingHeight)
        }
        .padding(.bottom, 8)
        .frame(height: barHeight)
    }

    private func scrollingPage(_ page: Page) -> some View {
        GeometryReader { geometry in
            let height = geometry.size.height + page.foot
            let rows = page.headerHeight + barHeight + CGFloat(player.upcoming.count) * rowHeight
            // How much further than to the song the page goes. If that is part of the way over the
            // song, it goes all the way: the song isn't left half off the screen.
            let further = rows + page.foot + 12 - height
            let rest = max(page.foot + 12, height - rows) + (further > 0 ? max(0, page.headerHeight - further) : 0)
            // What of the page nothing is over.
            let shown = height - (page.isMovingRow.wrappedValue ? 0 : page.foot)
            ZStack(alignment: .top) {
                List {
                    if !past.isEmpty {
                        // The heading's place. Without one it lay over the oldest song, which was
                        // all there was to see of a short History.
                        Color.clear
                            .frame(height: historyHeight)
                            .modifier(PlainRow())
                            .accessibilityHidden(true)
                    }
                    ForEach(past) { song in pastRow(song) }
                    page.header
                        // A new song is simply there: only the rows move up.
                        .transaction(value: player.current?.id) { $0.animation = nil }
                        .frame(height: page.headerHeight)
                        .background { QueueListFinder(scroll: page.scroll, isSong: true) }
                        .modifier(PlainRow())
                    bar.modifier(PlainRow())
                    queueRows(above: Self.rows(for: past) + 2) { isMoving in
                        if isMoving { page.scroll.letGo() } else { page.scroll.cameToRest() }
                        page.isMovingRow.wrappedValue = isMoving
                    }
                    // The last song can be scrolled up clear of the controls, and under a short
                    // queue there is enough for the song playing to be at the top all the same.
                    Color.clear
                        .frame(height: rest)
                        .modifier(PlainRow())
                        .accessibilityHidden(true)
                }
                .listStyle(.plain)
                .environment(\.defaultMinListRowHeight, 0)
                .contentMargins(.bottom, page.foot, for: .scrollIndicators)
                .scrollContentBackground(.hidden)
                .scrollEdgeEffectHidden(true, for: .all)
                .transaction(value: player.current?.id) { [hasStepped, scroll = page.scroll] in
                    // The songs that come down with the one picked are there from the start.
                    if hasStepped, !reduceMotion, !player.isSkippingRapidly, !scroll.comesDown { $0.animation = .smooth(duration: 0.35) }
                }
                .onChange(of: nextIDs, initial: true) { _, ids in seen.ids = ids }
                // Shuffle reorders every row, and a move for each of hundreds of songs is no use to anyone.
                .transaction(value: player.isShuffled) { $0.disablesAnimations = true }
                .onScrollPhaseChange { _, phase in
                    isScrolling = phase.isScrolling
                    if phase == .idle { page.scroll.cameToRest() }
                    if phase == .tracking || phase == .interacting {
                        page.scroll.letGo()
                        page.scrolls()
                    }
                }
                .onScrollGeometryChange(for: QueueScroll.Place.self) { [scroll = page.scroll, historyHeight] geometry in
                    scroll.place(at: geometry.contentOffset.y, heading: historyHeight,
                                 below: geometry.contentSize.height - rest - geometry.contentOffset.y - shown)
                } action: { _, place in
                    self.place = place
                }
                .mask(alignment: .top) {
                    // Nothing shows behind the headings, under which the songs fade out as they reach
                    // them, and the last row in sight fades out over the controls, or, while they are away, over the bottom of the screen. The last of
                    // the queue doesn't: nothing comes after it.
                    Following(shown: whereabouts) { place in
                        VStack(spacing: 0) {
                            Color.clear.frame(height: place.isPastSong ? barHeight : place.history)
                            LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: place.above)
                            Color.black
                            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: place.below)
                            Color.clear.frame(height: page.isMovingRow.wrappedValue ? 0 : page.foot)
                        }
                    }
                }
                .frame(height: height)
                .padding(.horizontal, -Self.margin)

                Following(shown: whereabouts) { place in
                    ZStack(alignment: .top) {
                        if place.isPastSong { bar }
                        if place.history > 0 {
                            pastHeading
                                .frame(height: historyHeight)
                                .offset(y: place.history - historyHeight)
                                .transition(.offset(y: -historyHeight).combined(with: .opacity))
                        }
                    }
                }
            }
        }
        .onChange(of: page.headerHeight, initial: true) { _, height in page.scroll.header = height }
        .onChange(of: barHeight, initial: true) { _, height in page.scroll.bar = height }
        .onAppear {
            page.scroll.moved = { [scroll = page.scroll] place in
                withAnimation(scroll.closesUp && !reduceMotion ? .smooth(duration: 0.3) : nil) { self.place = place }
            }
            showPast()
        }
        // Once the queue has gone on, and not under a finger.
        .task(id: PastCheck(played: player.played.last?.id, count: player.played.count, isScrolling: isScrolling)) {
            guard !isScrolling else { return }
            repeat { try? await Task.sleep(for: .milliseconds(500)) } while page.scroll.isSliding && !Task.isCancelled
            guard !Task.isCancelled else { return }
            showPast()
        }
        .alert("Are you sure you want to clear your history?", isPresented: $asksToClear) {
            Button("Cancel", role: .cancel) {}
            Button("Clear", role: .destructive) { clearPast() }
        }
    }

    private struct PastCheck: Equatable {
        var played: UUID?
        var count: Int
        var isScrolling: Bool
    }

    private var pastHeading: some View {
        HStack {
            Text("History").font(.headline)
            Spacer()
            Button("Clear") { asksToClear = true }
                .buttonStyle(.plain)
                .font(.subheadline)
                .foregroundStyle(Color.secondary)
                .accessibilityLabel("Clear History")
        }
        .foregroundStyle(Color.primary)
    }

    private func pastRow(_ past: PlayedSong) -> some View {
        QueueRow(song: past.song, unavailable: false, canMove: nil)
            .frame(height: rowHeight - 12)
            .contentShape(.rect)
            // Now, with the rest of the queue after it.
            .onTapGesture(coordinateSpace: .global) { point in
                guard canInteract(), !isUnderHeading(point) else { return }
                comeToSong()
                player.playNext([past.song])
                player.next()
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                Button("Remove", systemImage: "minus.circle", role: .destructive) { remove(past) }
            }
            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") { playNext(past) }
                    .tint(.indigo)
            }
            .contextMenu {
                // "Play Next" is the first of a song's own.
                SongMenuItems(song: past.song)
                Section {
                    Button("Remove from History", systemImage: "minus.circle", role: .destructive) { remove(past) }
                }
            } preview: {
                SongPreview(song: past.song).environment(marks)
            }
            .accessibilityAction(named: "Play Next") { playNext(past) }
            .accessibilityAction(named: "Remove from History") { remove(past) }
            .background { QueueListFinder(scroll: scroll) }
            .modifier(PlainRow(vertical: 6))
    }

    /// How many rows the list has for these.
    private static func rows(for past: [PlayedSong]) -> Int { past.isEmpty ? 0 : past.count + 1 }

    /// As in Music the queue comes up to the top in the songs' place. They are taken out of the list
    /// only then, when they are out of sight: taken out from over the song playing, the
    /// list drew that one afresh, and it was cut to where it belongs.
    private func clearPast() {
        clearedAt = Date().timeIntervalSince1970
        player.clearPlayed()
        guard let scroll, !reduceMotion else { return showPast() }
        scroll.slideToSong { showPast() }
    }

    private func playNext(_ past: PlayedSong) {
        guard canInteract() else { return }
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.3)) { player.playNext([past.song]) }
        removals += 1
    }

    /// Out of this list only, as Clear.
    private func remove(_ past: PlayedSong) {
        guard canInteract() else { return }
        // Its row has to go with the first change there is, and with an animation: the red button takes
        // the row out by itself, and a list told of it otherwise took out the next one as well, up to
        // the song playing.
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.3)) {
            var removed = removedPlays
            if player.played.contains(where: { $0.id == past.id }) {
                player.removePlayed(past.id)
                // The library's play of it would be back here once the app has been started again.
                if let play = library.history.first(where: { $0.song.id == past.song.id && $0.date >= player.began && !removed.contains($0.id) }) {
                    removed.insert(play.id)
                }
            } else {
                removed.insert(past.id)
            }
            removedPlays = removed
            showPast(animated: true)
        }
        removals += 1
    }

    /// The library's plays that were taken out of this list.
    private var removedPlays: Set<UUID> {
        get { Set((UserDefaults.standard.stringArray(forKey: "queueHistoryRemoved") ?? []).compactMap(UUID.init(uuidString:))) }
        nonmutating set {
            // Those that have dropped out of the library's own list since are no use here.
            let known = newValue.count > 200 ? newValue.intersection(library.history.map(\.id)) : newValue
            UserDefaults.standard.set(known.map(\.uuidString), forKey: "queueHistoryRemoved")
        }
    }

    /// The last hundred songs: this session's, skipped ones too, and before those the library's plays.
    private func showPast(animated: Bool = false) {
        let session = player.played.suffix(100)
        let cleared = Date(timeIntervalSince1970: clearedAt)
        let removed = removedPlays
        let before = library.history.lazy.drop { $0.date >= player.began }
            .prefix(while: { $0.date > cleared }).filter { !removed.contains($0.id) }.prefix(100 - session.count)
        let songs = before.reversed().map { PlayedSong($0) } + Array(session)
        guard songs.map(\.id) != past.map(\.id) else { return }
        scroll?.willChange(rowsAbove: Self.rows(for: songs), holdsSong: !animated)
        var change = Transaction(animation: animated && !reduceMotion ? .smooth(duration: 0.3) : nil)
        change.disablesAnimations = !animated
        withTransaction(change) {
            past = songs
            // The heading goes with the last of them.
            if songs.isEmpty, animated { (place.history, place.above) = (0, 0) }
        }
    }

    private struct PlainRow: ViewModifier {
        var vertical: CGFloat = 0

        func body(content: Content) -> some View {
            content
                .listRowInsets(EdgeInsets(top: vertical, leading: QueuePanel.margin, bottom: vertical, trailing: QueuePanel.margin))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
        }
    }
    #endif

    @ViewBuilder
    private func menu(for item: QueueItem) -> some View {
        Section {
            Button("Remove from Queue", systemImage: "minus.circle", role: .destructive) { remove(item) }
        }
        Section {
            let liked = library.isLiked(item.song)
            Button(liked ? "Remove from Liked" : "Like", systemImage: liked ? "heart.slash" : "heart") { library.toggleLike(item.song) }
            AddToPlaylistMenu(songs: [item.song])
            if let album = item.song.album {
                Button("Go to Album", systemImage: "square.stack") {
                    model.open(.album(AlbumSummary(id: album.id, title: album.title, artistLine: item.song.artistLine,
                                                   artists: item.song.artists, artwork: item.song.artwork)))
                }
            }
            GoToArtistItems(song: item.song) { model.open(.artist($0)) }
        }
        // Asked for less of, it needn't come up here either.
        Section { NotInterestedMenu(song: item.song) { remove(item) } }
    }

    private func remove(_ item: QueueItem) {
        guard canInteract() else { return }
        guard let index = player.upcoming.firstIndex(where: { $0.id == item.id }) else { return }
        withAnimation { player.remove(item.id) }
        undo = .removed(item.song, at: index)
        removals += 1
    }

    private func moveToTop(_ item: QueueItem) {
        guard canInteract() else { return }
        guard let index = player.upcoming.firstIndex(where: { $0.id == item.id }), index > 0 else { return }
        withAnimation { player.moveUpcoming(fromOffsets: [index], toOffset: 0) }
    }

    private func clear() {
        guard canInteract() else { return }
        undo = .cleared(player.upcoming.map(\.song))
        withAnimation { player.clearUpcoming() }
    }

    private func perform(_ undo: Undo) {
        guard canInteract() else { return }
        self.undo = nil
        withAnimation {
            switch undo {
            case .cleared(let songs):
                // Autoplay may have filled the queue again since; what was cleared comes back in its place.
                player.clearUpcoming()
                player.addToQueue(songs)
            case .removed(let song, let index):
                // Back where it was: inserted first, then moved down; a move to offset n lands it at n - 1.
                player.playNext([song])
                if index > 0 { player.moveUpcoming(fromOffsets: [0], toOffset: min(index, player.upcoming.count - 1) + 1) }
            }
        }
    }

    private var modeToggles: some View {
        HStack(spacing: 8) {
            toggle("Shuffle", isOn: player.isShuffled) { symbol("shuffle") } action: {
                player.setShuffle(!player.isShuffled)
            }
            toggle(player.repeatMode == .one ? "Repeat One" : "Repeat", isOn: player.repeatMode != .off) {
                symbol(player.repeatMode == .one ? "repeat.1" : "repeat")
            } action: {
                player.cycleRepeat()
            }
            toggle("Autoplay", isOn: player.autoplay) { symbol("infinity") } action: {
                player.autoplay.toggle()
            }
            // Round through all three, as Repeat does, rather than off to Settings for the other one.
            toggle("Song Transitions", isOn: player.transitions != .off, value: transitionName) {
                TransitionIcon(isAutomatic: player.transitions == .autoMix)
            } action: {
                player.cycleTransitions()
            }
        }
    }

    private var transitionName: String {
        switch player.transitions {
        case .off: "Off"
        case .crossfade: "Crossfade"
        case .autoMix: "AutoMix"
        }
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name)
            .font(.scaled(.body).weight(.semibold))
            .contentTransition(.symbolEffect(.replace))
    }

    private func toggle(_ title: String, isOn: Bool, value: String? = nil, @ViewBuilder icon: () -> some View, action: @escaping () -> Void) -> some View {
        Button {
            guard canInteract() else { return }
            action()
        } label: {
            icon()
                .frame(maxWidth: .infinity, minHeight: 40)
        }
        .buttonStyle(PlayerToggleStyle(isOn: isOn, offFill: 0.12))
        .accessibilityLabel(title)
        .accessibilityValue(value ?? (isOn ? "On" : "Off"))
    }
}

/// The icons Music has for its two kinds of transition, neither of them in SF Symbols: for Crossfade
/// two levels crossing, for AutoMix a ring with a heavier one over its edge. One blurs into the other,
/// as the symbols beside it do.
private struct TransitionIcon: View {
    let isAutomatic: Bool
    @ScaledMetric(relativeTo: .body) private var height: CGFloat = 13
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let height = height.scaled
        let line = height * 0.16
        ZStack {
            if isAutomatic {
                Rings()
                    .fill(.foreground)
                    .frame(width: height * Rings.proportion, height: height)
                    .transition(.blurReplace)
            } else {
                // The song going out is the fainter, as on the iPhone; on the Mac Music draws them alike.
                ZStack {
                    Level(rises: false).stroke(.foreground.opacity(0.47), style: StrokeStyle(lineWidth: line, lineCap: .round))
                    Level(rises: true).stroke(.foreground, style: StrokeStyle(lineWidth: line, lineCap: .round))
                }
                    .padding(line / 2)
                    .frame(width: height * 1.28, height: height)
                    .transition(.blurReplace)
            }
        }
        // As wide as the wider, or the one that leaves is squeezed.
        .frame(width: height * Rings.proportion, height: height)
        .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: isAutomatic)
    }

    private struct Level: Shape {
        let rises: Bool

        nonisolated func path(in rect: CGRect) -> Path {
            let bend = rect.width * 0.44
            let from = rises ? rect.maxY : rect.minY, to = rises ? rect.minY : rect.maxY
            var path = Path()
            path.move(to: CGPoint(x: rect.minX, y: from))
            path.addCurve(to: CGPoint(x: rect.maxX, y: to),
                          control1: CGPoint(x: rect.minX + bend, y: from), control2: CGPoint(x: rect.maxX - bend, y: to))
            return path
        }
    }

    private struct Rings: Shape {
        /// Of the width to the height.
        static let proportion: CGFloat = 1.68

        nonisolated func path(in rect: CGRect) -> Path {
            func disc(_ x: CGFloat, _ radius: CGFloat) -> Path {
                Path(ellipseIn: CGRect(x: x - radius, y: rect.midY - radius, width: radius * 2, height: radius * 2))
            }
            let radius = rect.height / 2
            let left = rect.minX + radius, right = rect.maxX - radius
            return disc(left, radius).subtracting(disc(left, radius * 0.7)).subtracting(disc(right, radius))
                .union(disc(right, radius).subtracting(disc(right, radius * 0.325)))
        }
    }
}

private struct QueueRow: View {
    let song: Song
    let unavailable: Bool
    /// Nil for a song that was played, which has no lines to move it by.
    let canMove: (() -> Bool)?
    var rows = 0..<0
    var moving: (Bool) -> Void = { _ in }
    @State private var isLifted = false

    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(artwork: song.artwork, size: 44, cornerRadius: 6)
            VStack(alignment: .leading, spacing: 2) {
                ExplicitTitle(song.title, isExplicit: song.isExplicit).font(.scaled(.subheadline).weight(.medium)).lineLimit(1)
                Text(unavailable ? "Unavailable · Tap to retry" : song.artistLine).font(.scaled(.caption)).foregroundStyle(Color.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            #if os(iOS)
            if !Platform.isMac, let canMove {
                QueueGrip(canMove: canMove, rows: rows) {
                    isLifted = $0
                    moving($0)
                }
                    .frame(width: 44)
                    // The lines end where the toggles above do.
                    .padding(.trailing, -11)
            }
            #endif
        }
        .foregroundStyle(Color.primary)
        // Out of the list at the touch, before it has gone anywhere: Music lays the song on a band
        // right across the screen, through which the songs under it are a blur. Only then is it made:
        // one out of sight in every row was most of what a row cost as the page went past.
        .background {
            if isLifted {
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .overlay { Color.white.opacity(0.05) }
                    .shadow(color: .black.opacity(0.18), radius: 6)
                    .padding(EdgeInsets(top: -6, leading: -QueuePanel.margin, bottom: -6, trailing: -QueuePanel.margin))
                    .transition(.opacity)
            }
        }
        .animation(.smooth(duration: isLifted ? 0.12 : 0.2), value: isLifted)
        .sensoryFeedback(.impact(weight: .medium), trigger: isLifted) { _, lifted in lifted }
    }
}
