import KodaCore
import SwiftUI

/// Shuffle, repeat and autoplay over the list of what plays next.
struct QueuePanel: View {
    var canInteract: () -> Bool = { true }
    @Environment(AppModel.self) private var model
    @Environment(Player.self) private var player
    @Environment(Library.self) private var library
    /// What the last Clear or Remove took out, offered back for a few seconds.
    @State private var undo: Undo?
    @State private var removals = 0
    @State private var isScrolling = false
    @State private var scrollEdges = ScrollEdges()
    @State private var seen = Seen()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
        VStack(spacing: 12) {
            modeToggles
            // Above the list rather than a sticky section header: iOS draws those on a band
            // of their own, which showed as an outline over the songs scrolling under it.
            HStack {
                Text(player.upcoming.isEmpty ? "Nothing Up Next" : "Up Next")
                    .font(.scaled(.headline))
                    .foregroundStyle(Color.primary)
                Spacer()
                if let undo {
                    Button(undo.label) { perform(undo) }
                        .font(.scaled(.subheadline).weight(.semibold))
                        .foregroundStyle(Color.primary)
                        .transition(.opacity)
                } else if !player.upcoming.isEmpty {
                    Button("Clear") { clear() }
                        .font(.scaled(.subheadline))
                        .foregroundStyle(Color.secondary)
                        .transition(.opacity)
                }
            }
            .animation(.smooth(duration: 0.2), value: undo)
            List {
                Section {
                    ForEach(player.upcoming) { item in
                        QueueRow(song: item.song, unavailable: player.unavailableUpcoming.contains(item.id))
                            .contentShape(.rect)
                            .onTapGesture {
                                guard canInteract() else { return }
                                player.jump(to: item.id)
                            }
                            // The cover lines up with the toggles and the heading above.
                            .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                            .listRowBackground(Color.clear)
                            .listRowSeparatorTint(Color.primary.opacity(0.15))
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button("Remove", systemImage: "minus.circle", role: .destructive) { remove(item) }
                            }
                            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                                Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") { moveToTop(item) }
                                    .tint(.indigo)
                            }
                            .contextMenu { menu(for: item) }
                            .accessibilityAction(named: "Remove from Queue") { remove(item) }
                            .accessibilityAction(named: "Play Next") { moveToTop(item) }
                    }
                    // Outside edit mode a row is picked up with a long press and dragged. Edit
                    // mode would show grab handles, but it also switches every swipe action off,
                    // which left songs impossible to remove.
                    .onMove { source, destination in
                        guard canInteract() else { return }
                        player.moveUpcoming(fromOffsets: source, toOffset: destination)
                    }
                }
            }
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
            .sensoryFeedback(.impact(weight: .light), trigger: removals)
        }
        .accessibilityHidden(!canInteract())
        .task(id: undo) {
            guard undo != nil else { return }
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            undo = nil
        }
    }

    @ViewBuilder
    private func menu(for item: QueueItem) -> some View {
        Section {
            Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") { moveToTop(item) }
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
        .sensoryFeedback(.selection, trigger: value ?? "\(isOn)")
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

    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(artwork: song.artwork, size: 44, cornerRadius: 6)
            VStack(alignment: .leading, spacing: 2) {
                Text(song.title).font(.scaled(.subheadline).weight(.medium)).lineLimit(1)
                Text(unavailable ? "Unavailable · Tap to retry" : song.artistLine).font(.scaled(.caption)).foregroundStyle(Color.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(Color.primary)
    }
}
