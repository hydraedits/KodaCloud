import Foundation

/// A snapshot of one profile's preferences. It is used locally and never sent to a provider.
public struct SearchPersonalization: Sendable {
    let liked: [Song]
    let history: [Song]
    let playCounts: [String: Int]

    public init(liked: [Song] = [], history: [Song] = [], playCounts: [String: Int] = [:]) {
        self.liked = liked
        self.history = history
        self.playCounts = playCounts
    }
}

public enum SearchRanking {
    private static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    private static func titleWords(_ title: String) -> [String] {
        let credits = #"(?i)\s*[\(\[]\s*(?:feat\.?|ft\.?|featuring|with)\b[^\)\]]*[\)\]]"#
        let labels = #"(?i)\s*[\(\[]\s*(?:official (?:music video|video|audio)|lyric(?:s| video)?)\s*[\)\]]"#
        let cleaned = title.replacingOccurrences(of: credits, with: "", options: .regularExpression)
            .replacingOccurrences(of: labels, with: "", options: .regularExpression)
        return words(cleaned)
    }

    private static let versions: Set<String> = ["remix", "live", "cover", "karaoke", "instrumental", "acoustic", "slowed", "sped", "nightcore", "tribute"]

    /// Relevance always comes before personal preference. Feature credits are optional;
    /// an unrequested remix/cover must not displace an exact main-recording match.
    static func relevance(_ song: Song, query: [String]) -> Int {
        guard !query.isEmpty else { return 0 }
        let title = titleWords(song.title)
        let artist = words(song.artists.first?.name ?? song.artistLine)
        let all = Set(title + words(song.artistLine))
        let matched = query.filter { all.contains($0) }.count
        guard matched == query.count else { return matched * 100 / query.count }
        let extraVersion = !versions.intersection(Set(title)).subtracting(query).isEmpty
        let exact = title == query || (title + artist).sorted() == query.sorted()
        return (exact ? 400 : 300) - (extraVersion ? 80 : 0)
    }

    /// Adds relevant saved/heard recordings only from the requested source, retaining IDs.
    public static func songs(_ candidates: [Song], query: String, personal: SearchPersonalization = .init(), source: SearchScope) -> [Song] {
        let queryWords = words(query)
        guard !queryWords.isEmpty else { return candidates }
        func allowed(_ song: Song) -> Bool { source == .soundcloud ? song.isSoundCloud : !song.isSoundCloud }
        let liked = Set(personal.liked.map(\.id))
        let history = Dictionary(personal.history.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: min)
        let artists = Set((personal.liked + personal.history.prefix(100)).map { words($0.artists.first?.name ?? $0.artistLine).joined(separator: " ") })
        func preference(_ song: Song) -> Int {
            let recent = history[song.id].map { max(0, 25 - $0) } ?? 0
            let artist = words(song.artists.first?.name ?? song.artistLine).joined(separator: " ")
            return (liked.contains(song.id) ? 100 : 0) + min(50, max(0, personal.playCounts[song.id] ?? 0)) * 2
                + recent + (artists.contains(artist) ? 15 : 0)
        }
        var seen = Set<String>()
        // Every word must be there before the title is worth reading closely: this looks through
        // everything the listener liked or played, for each answer that comes in.
        let wanted = Set(queryWords)
        let local = (personal.liked + personal.history).filter { song in
            wanted.isSubset(of: words(song.title) + words(song.artists.first?.name ?? song.artistLine) + words(song.artistLine))
                && relevance(song, query: queryWords) >= 200
        }
        return (candidates + local).filter { allowed($0) && seen.insert($0.id).inserted }
            .enumerated().map { (song: $0.element, relevance: relevance($0.element, query: queryWords), preference: preference($0.element), order: $0.offset) }
            .sorted {
                if $0.relevance != $1.relevance { return $0.relevance > $1.relevance }
                if $0.preference != $1.preference { return $0.preference > $1.preference }
                return $0.order < $1.order
            }.map(\.song)
    }

    /// All and Songs share ranking; an exact song can replace a less relevant provider card.
    public static func results(_ input: SearchResults, query: String, filter: SearchFilter, personal: SearchPersonalization = .init()) -> SearchResults {
        guard filter == .all || filter == .songs else { return input }
        var result = input
        var candidates = input.songs + input.videos + input.topSongs
        if case .song(let song) = input.top { candidates.insert(song, at: 0) }
        var ordered = songs(candidates, query: query, personal: personal, source: .youtube)
        if filter == .songs {
            result.top = nil
            result.topSongs = []
            result.songs = ordered
            result.videos = []
            return result
        }
        if let best = ordered.first, relevance(best, query: words(query)) >= 400 {
            // Keep the old card reachable in its normal category after promoting the song.
            switch input.top {
            case .artist(let artist): if !result.artists.contains(where: { $0.id == artist.id }) { result.artists.insert(artist, at: 0) }
            case .album(let album): if !result.albums.contains(where: { $0.id == album.id }) { result.albums.insert(album, at: 0) }
            case .playlist(let playlist): if !result.playlists.contains(where: { $0.id == playlist.id }) { result.playlists.insert(playlist, at: 0) }
            default: break
            }
            result.top = .song(best)
            result.topSongs = []
        }
        var shown = Set(result.topSongs.map(\.id))
        if case .song(let song) = result.top { shown.insert(song.id) }
        ordered.removeAll { shown.contains($0.id) }
        result.songs = ordered.filter { !$0.isVideo }
        result.videos = ordered.filter(\.isVideo)
        return result
    }

    public static func combining(_ base: SearchResults?, songs supplement: SearchResults?) -> SearchResults {
        var result = base ?? .empty
        guard let supplement else { return result }
        var seen = Set((result.songs + result.videos).map(\.id))
        for song in supplement.songs + supplement.videos + supplement.topSongs where seen.insert(song.id).inserted {
            if song.isVideo { result.videos.append(song) } else { result.songs.append(song) }
        }
        if case .song(let song) = supplement.top, seen.insert(song.id).inserted {
            if song.isVideo { result.videos.append(song) } else { result.songs.append(song) }
        }
        return result
    }
}
