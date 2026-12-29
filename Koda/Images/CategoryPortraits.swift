import KodaCore
import SwiftUI

/// Public artist portraits are shared across categories and profiles, without account data. Most
/// come with the app as addresses (`CategoryPortraitTable`), so nothing is asked of YouTube for
/// them; only an artist missing there, or whose address has stopped answering, is looked up.
@MainActor @Observable
final class CategoryPortraits {
    static let shared = CategoryPortraits()
    private(set) var artwork: [String: Artwork]
    /// The ones looked up here, kept between launches. They go before the app's own.
    @ObservationIgnored private var found: [String: Artwork]
    /// Artists whose portrait didn't load and was looked up again this run, once each.
    @ObservationIgnored private var renewed: Set<String> = []
    /// Lookups waiting their turn: where their tile sits, then when it asked.
    @ObservationIgnored private var queue: [String: (order: Int, asked: Int)] = [:]
    @ObservationIgnored private var asked = 0
    /// Artists being looked up now, two at most: one at a time, a first visit's forty took some
    /// twenty seconds, and all together is the burst YouTube refuses.
    @ObservationIgnored private var current: Set<String> = []
    @ObservationIgnored private var working = false
    private static let atOnce = 2
    /// Until when nothing is looked up, after YouTube asked for a rest.
    @ObservationIgnored private var restingUntil: Date?
    @ObservationIgnored private var waiting: [String: [CheckedContinuation<Void, Never>]] = [:]

    private init() {
        let found = Snapshot.load([String: Artwork].self, "category-portraits-v1") ?? [:]
        self.found = found
        artwork = CategoryPortraitTable.portraits.mapValues(\.artwork).merging(found) { _, found in found }
    }

    private func keep(_ portrait: Artwork, for name: String) {
        artwork[name] = portrait
        found[name] = portrait
        Snapshot.save(found, "category-portraits-v1")
    }

    /// `failed` didn't load: asks where the artist's portrait is now. Offline, that fails too and
    /// changes nothing.
    func renew(_ category: String, failed: Artwork, music: YouTubeMusic) async {
        guard let name = BrowseCategories.portraitArtist(for: category), artwork[name] == failed,
              restingUntil.map({ $0 < .now }) ?? true, renewed.insert(name).inserted,
              let fresh = try? await music.categoryPortrait(for: name), fresh != failed else { return }
        keep(fresh, for: name)
    }

    /// `order` is the tile's place on its page; lower orders are looked up first.
    func load(_ category: String, order: Int = .max, music: YouTubeMusic) async {
        guard let name = BrowseCategories.portraitArtist(for: category), artwork[name] == nil else { return }
        if let restingUntil, restingUntil > .now { return }
        if !current.contains(name) {
            asked += 1
            queue[name] = (min(order, queue[name]?.order ?? .max), queue[name]?.asked ?? asked)
        }
        if !working {
            working = true
            Task { await work(music: music) }
        }
        await withCheckedContinuation { waiting[name, default: []].append($0) }
    }

    private func work(music: YouTubeMusic) async {
        // Lazy lists request many tiles together, and make their rows bottom first. Wait for the
        // rest of the page to ask, then look artists up in order, top tile first, rather than
        // flooding the provider or filling the page from the bottom up.
        try? await Task.sleep(for: .milliseconds(30))
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<Self.atOnce {
                group.addTask { await self.lookUpNext(music: music) }
            }
        }
        working = false
        // Asked for in the moment between the last lookup and here.
        if !queue.isEmpty {
            working = true
            Task { await work(music: music) }
        }
    }

    private func lookUpNext(music: YouTubeMusic) async {
        while let name = queue.min(by: { ($0.value.order, $0.value.asked) < ($1.value.order, $1.value.asked) })?.key {
            queue[name] = nil
            current.insert(name)
            var found: Artwork?
            for attempt in 0..<2 {
                do { found = try await music.categoryPortrait(for: name); break }
                catch MusicError.rateLimited { rest() }
                catch MusicError.badResponse(403) { rest() }
                catch {
                    if attempt == 0 { try? await Task.sleep(for: .seconds(1)) }
                }
                if let restingUntil, restingUntil > .now { break }
            }
            if let found { keep(found, for: name) }
            #if DEBUG
            if ProcessInfo.processInfo.environment["KODA_CATEGORY_DIAGNOSTICS"] == "1" {
                print("Category portrait: \(name), found=\(found != nil)")
            }
            #endif
            current.remove(name)
            waiting.removeValue(forKey: name)?.forEach { $0.resume() }
        }
    }

    /// YouTube wants fewer requests: the tiles keep their colours, and the rest of the portraits
    /// wait until a later visit instead of being asked for one after another.
    private func rest() {
        restingUntil = Date(timeIntervalSinceNow: 600)
        queue = [:]
        for name in waiting.keys where !current.contains(name) {
            waiting.removeValue(forKey: name)?.forEach { $0.resume() }
        }
    }

    /// Gets the portraits of `categories` ready before anyone opens Search: the first `ready` held
    /// decoded, to be there with their tiles, and the rest on disk. Those on disk already need no
    /// connection; the others stop at what `PrefetchAllowance` leaves.
    func prepare(_ categories: [String], ready: Int, music: YouTubeMusic, scale: CGFloat) async {
        var seen = Set<String>()
        let names = categories.compactMap(BrowseCategories.portraitArtist).filter { seen.insert($0).inserted }
        let covers = PrefetchAllowance.current.covers
        await withTaskGroup(of: Void.self) { group in
            for (index, name) in names.prefix(ready).enumerated() {
                guard let art = artwork[name] else { continue }
                // A few at once: they are small, and wanted together.
                if index >= Self.preparedAtOnce { await group.next() }
                // Decoding waits for the player's opening.
                await playerOpeningFinished()
                guard !Task.isCancelled else { return }
                group.addTask { await CategoryPortraitImage.prepare(art, scale: scale, downloads: index < covers) }
            }
        }
        guard !Task.isCancelled else { return }
        let rest = names.dropFirst(ready).compactMap { artwork[$0] }
        let pixels = Int(240 * scale)
        await ImagePipeline.shared.prefetch(rest.map { CategoryPortraitLayout.imageURL(for: $0, pixels: pixels) }, pixels: pixels)
        // Artists the app has no address for, after any tile showing now, whose place is its own.
        for (index, category) in categories.enumerated() {
            guard !Task.isCancelled, PrefetchAllowance.current.covers > 0 else { return }
            guard let name = BrowseCategories.portraitArtist(for: category), artwork[name] == nil else { continue }
            await load(category, order: 1000 + index, music: music)
        }
    }

    private static let preparedAtOnce = 4
}
