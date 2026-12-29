import KodaCore
import Observation

/// Keeps explicit badges coming for songs that reached Koda without one. Rows on screen ask for
/// themselves (`ExplicitTitle`); this asks for the playing song, what is up next, and, quietly
/// and only on Wi‑Fi, everything the listener has kept.
extension AppModel {
    /// A queue screen shows about this many at once.
    private static let upNextAsked = 15

    func connectExplicitMarks() {
        explicitMarks.isBusy = { [player] in player.phase == .loading }
        explicitMarks.onFound = { [player] in player.explicitMarksChanged() }
        player.knownExplicit = { [explicitMarks] song in explicitMarks.isExplicit(song) }
        askForQueue()
    }

    /// The playing song and the next few, now and each time they change.
    private func askForQueue() {
        withObservationTracking {
            for item in player.upcoming.prefix(Self.upNextAsked).reversed() { explicitMarks.want(item.song) }
            if let song = player.current { explicitMarks.want(song) }
        } onChange: { [weak self] in
            Task { @MainActor in self?.askForQueue() }
        }
    }

    /// The listener's own songs, a while after the app opens so its first pages have the
    /// connection to themselves. Songs already answered cost nothing.
    func fillExplicitMarks() {
        explicitFill?.cancel()
        guard !UITestConfiguration.enabled else { return }
        explicitFill = Task {
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled else { return }
            let pinned = library.pins.compactMap { pin -> Song? in
                if case .song(let song) = pin { return song }
                return nil
            }
            explicitMarks.fill(pinned + library.recent + library.liked + library.userPlaylists.flatMap(\.songs)
                + library.history.map(\.song))
        }
    }
}
