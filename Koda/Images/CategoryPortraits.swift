import KodaCore
import SwiftUI

/// Public artist portraits are shared across categories and profiles, without account data.
@MainActor @Observable
final class CategoryPortraits {
    static let shared = CategoryPortraits()
    private(set) var artwork: [String: Artwork] = Snapshot.load([String: Artwork].self, "category-portraits-v1") ?? [:]
    private var inFlight: [String: Task<Artwork?, Never>] = [:]

    func load(_ category: String, music: YouTubeMusic) async {
        guard let name = BrowseCategories.portraitArtist(for: category), artwork[name] == nil else { return }
        if let task = inFlight[name] { _ = await task.value; return }
        let task = Task<Artwork?, Never> {
            guard let result = try? await music.search(name, filter: .artists) else { return nil }
            func normalized(_ value: String) -> String {
                value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
                    .filter { $0.isLetter || $0.isNumber }
            }
            return result.artists.first { normalized($0.name) == normalized(name) }?.artwork
        }
        inFlight[name] = task
        let found = await task.value
        inFlight[name] = nil
        if let found {
            artwork[name] = found
            Snapshot.save(artwork, "category-portraits-v1")
        }
    }
}
