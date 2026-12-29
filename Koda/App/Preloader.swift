import KodaCore
import SwiftUI

/// Gets what the listener is about to see ready before they get there: Home's covers for the very
/// first frame, then Radio's and Search's from disk, then what Search still needs from the network.
///
/// All of it is behind whatever is being used. It takes turns with the player's opening, and what
/// it fetches stops at the first sign that the connection, the battery or YouTube would rather it
/// didn't (`PrefetchAllowance`).
@MainActor
enum Preloader {
    /// The categories on Search's first screen, behind the tab bar too, whose portraits are held decoded.
    private static let visibleCategories = 16
    /// Categories whose pages are fetched unopened, at most once a day each.
    private static let categoryPages = 6
    private static let pageAge: TimeInterval = 86_400

    /// What decides whether it is time: once the welcome is over, on the music side, per profile.
    struct Moment: Equatable {
        let profile: UUID
        let isReady: Bool

        init(app: AppModel) {
            profile = app.roster.activeID
            isReady = app.settings.mode == .music && app.onboarding == nil && !UITestConfiguration.enabled
        }
    }

    /// Decodes the covers Home opens on while the app is still putting its window together, so they
    /// are in its first frame after a relaunch. From disk only; a cover that isn't there is
    /// fetched by its view, as ever.
    static func holdFirstScreen(home: HomeModel) {
        guard !UITestConfiguration.enabled, let content = home.state.value else { return }
        #if os(iOS)
        // Before there is a window. Every phone Koda runs on is 2x or 3x, and most are 3x.
        let scale = UITraitCollection.current.displayScale >= 2 ? UITraitCollection.current.displayScale : 3
        #else
        let scale: CGFloat = 2
        #endif
        let mix = Artwork.distinct(in: home.mix?.songs ?? [], limit: 3)
        let cards = home.songsForYou.songs.prefix(4).compactMap(\.artwork)
        let rows = content.quickPicks.prefix(8).compactMap(\.artwork)
        Task.detached(priority: .userInitiated) {
            let images = ImagePipeline.shared
            await images.hold(mix, points: 100, scale: scale, urgent: true)
            await images.hold(cards, points: 156, scale: scale, urgent: true)
            await images.hold(rows, points: 48, scale: scale, urgent: true)
        }
    }

    static func run(app: AppModel, scale: CGFloat) async {
        guard Moment(app: app).isReady else { return }
        // Home's first frames go first.
        try? await Task.sleep(for: .milliseconds(400))
        guard !Task.isCancelled else { return }
        if app.home.stationSeeds.isEmpty { await app.home.findStationSeeds(library: app.library) }
        await ImagePipeline.shared.hold(RadioView.firstCovers(home: app.home, library: app.library), points: 104, scale: scale)
        await CategoryPortraits.shared.prepare(app.library.taste.genres, ready: 6, music: app.music, scale: scale)
        // Not after Home: Search is a tap away from the start.
        let categories = SearchModel.savedMoods ?? BrowseCategories.standard
        await CategoryPortraits.shared.prepare(categories.map(\.title), ready: visibleCategories, music: app.music, scale: scale)
        // The pages wait for Home's own requests, which leave the list of categories in the page cache.
        for _ in 0..<40 where app.home.needsRefresh && !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(500))
        }
        guard !Task.isCancelled, !app.home.needsRefresh, PrefetchAllowance.current.covers > 0,
              let explore = try? await app.music.explore(), !Task.isCancelled else { return }
        let moods = BrowseCategories.visible(explore.moods)
        guard !moods.isEmpty else { return }
        // Search opens on these the next time.
        Snapshot.save(moods, "moods")
        if SearchModel.savedMoods == nil { SearchModel.savedMoods = moods }
        for mood in moods.prefix(categoryPages) {
            guard !Task.isCancelled, PrefetchAllowance.current.pages else { return }
            if let known = await app.music.known(.mood(mood)), known.date > .now.addingTimeInterval(-pageAge) { continue }
            // Refused or failed: nobody asked for this, so it isn't tried again.
            guard let page = try? await app.music.mood(mood) else { return }
            // The covers a category opens on; the rest are fetched when it is opened.
            await ImagePipeline.shared.prefetch(Array(page.coversAhead.prefix(8)), points: 156, scale: scale)
            try? await Task.sleep(for: .seconds(2))
        }
    }
}
