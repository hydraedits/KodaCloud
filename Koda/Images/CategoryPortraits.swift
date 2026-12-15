import KodaCore
import SwiftUI

/// Public artist portraits are shared across categories and profiles, without account data.
@MainActor @Observable
final class CategoryPortraits {
    static let shared = CategoryPortraits()
    private(set) var artwork: [String: Artwork] = Snapshot.load([String: Artwork].self, "category-portraits-v1") ?? [:]
    private var inFlight: [String: Task<Artwork?, Never>] = [:]
    private var pending: Task<Void, Never>?

    func load(_ category: String, music: YouTubeMusic) async {
        guard let name = BrowseCategories.portraitArtist(for: category), artwork[name] == nil else { return }
        if let task = inFlight[name] { _ = await task.value; return }
        let previous = pending
        let task = Task<Artwork?, Never> {
            // Lazy lists can request many tiles together. Finish each public lookup before
            // starting the next, rather than flooding the provider when Search first opens.
            await previous?.value
            for attempt in 0..<2 {
                do { return try await music.categoryPortrait(for: name) }
                catch {
                    if attempt == 0 { try? await Task.sleep(for: .seconds(1)) }
                }
            }
            return nil
        }
        inFlight[name] = task
        pending = Task { _ = await task.value }
        let found = await task.value
        inFlight[name] = nil
        if let found {
            artwork[name] = found
            Snapshot.save(artwork, "category-portraits-v1")
        }
        #if DEBUG
        if ProcessInfo.processInfo.environment["KODA_CATEGORY_DIAGNOSTICS"] == "1" {
            print("Category portrait: \(name), found=\(found != nil)")
        }
        #endif
    }
}
