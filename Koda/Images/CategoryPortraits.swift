import KodaCore
import SwiftUI

/// Public artist portraits are shared across categories and profiles, without account data.
@MainActor @Observable
final class CategoryPortraits {
    static let shared = CategoryPortraits()
    private(set) var artwork: [String: Artwork] = Snapshot.load([String: Artwork].self, "category-portraits-v1") ?? [:]
    /// Lookups waiting their turn: where their tile sits, then when it asked.
    @ObservationIgnored private var queue: [String: (order: Int, asked: Int)] = [:]
    @ObservationIgnored private var asked = 0
    @ObservationIgnored private var current: String?
    @ObservationIgnored private var waiting: [String: [CheckedContinuation<Void, Never>]] = [:]

    /// `order` is the tile's place on its page; lower orders are looked up first.
    func load(_ category: String, order: Int = .max, music: YouTubeMusic) async {
        guard let name = BrowseCategories.portraitArtist(for: category), artwork[name] == nil else { return }
        if name != current {
            asked += 1
            queue[name] = (min(order, queue[name]?.order ?? .max), queue[name]?.asked ?? asked)
        }
        if current == nil { Task { await work(music: music) } }
        await withCheckedContinuation { waiting[name, default: []].append($0) }
    }

    private func work(music: YouTubeMusic) async {
        guard current == nil else { return }
        current = ""
        // Lazy lists request many tiles together, and make their rows bottom first. Wait for the
        // rest of the page to ask, then finish each public lookup before starting the next, top
        // tile first, rather than flooding the provider or filling the page from the bottom up.
        try? await Task.sleep(for: .milliseconds(30))
        while let name = queue.min(by: { ($0.value.order, $0.value.asked) < ($1.value.order, $1.value.asked) })?.key {
            queue[name] = nil
            current = name
            var found: Artwork?
            for attempt in 0..<2 {
                do { found = try await music.categoryPortrait(for: name); break }
                catch {
                    if attempt == 0 { try? await Task.sleep(for: .seconds(1)) }
                }
            }
            if let found {
                artwork[name] = found
                Snapshot.save(artwork, "category-portraits-v1")
            }
            #if DEBUG
            if ProcessInfo.processInfo.environment["KODA_CATEGORY_DIAGNOSTICS"] == "1" {
                print("Category portrait: \(name), found=\(found != nil)")
            }
            #endif
            waiting.removeValue(forKey: name)?.forEach { $0.resume() }
        }
        current = nil
    }
}
