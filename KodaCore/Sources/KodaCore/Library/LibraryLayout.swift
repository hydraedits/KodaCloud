import Foundation

/// Library navigation choices, kept with the profile rather than changing its saved content.
public enum LibrarySection: String, Codable, CaseIterable, Identifiable, Sendable {
    case liked, artists, albums, genres, playlists, downloads
    case offline, recent, history, stats, pinned

    public var id: Self { self }
    public static let defaults: [Self] = [.liked, .artists, .albums, .genres, .playlists, .downloads, .pinned]
    /// Every category, shown ones first, in the order Edit lists them.
    public static let defaultOrder: [Self] = defaults + allCases.filter { !defaults.contains($0) }

    /// The given order with duplicates dropped and any category it leaves out added at the end.
    static func complete(_ order: [Self]) -> [Self] {
        var seen = Set<Self>()
        let kept = order.filter { seen.insert($0).inserted }
        return kept + defaultOrder.filter { !seen.contains($0) }
    }
}

/// A collection shown in Recently Added. Local playlists keep their own identity and cover.
public enum LibraryAddition: Identifiable, Sendable {
    case album(AlbumSummary)
    case playlist(PlaylistSummary)
    case userPlaylist(UserPlaylist)

    public var id: String {
        switch self {
        case .album(let album): "album:" + album.id
        case .playlist(let playlist): "playlist:" + playlist.id
        case .userPlaylist(let playlist): "local:" + playlist.id.uuidString
        }
    }
}

extension Library {
    /// Creation dates for local playlists, arrival dates for saved collections. Undated older
    /// saves stay last in their existing order; opening or editing a playlist doesn't re-add it.
    /// Hidden playlists are left out.
    public var recentAdditions: [LibraryAddition] {
        var dated: [(LibraryAddition, Date)] = []
        for item in recentlyAdded {
            switch item {
            case .album(let album): dated.append((.album(album), savedDates["album:" + album.id] ?? .distantPast))
            case .playlist(let playlist) where !isHidden(.playlist(playlist)): dated.append((.playlist(playlist), savedDates["playlist:" + playlist.id] ?? .distantPast))
            default: break
            }
        }
        dated += visibleUserPlaylists.map { (.userPlaylist($0), $0.created) }
        return dated.enumerated().sorted {
            $0.element.1 == $1.element.1 ? $0.offset < $1.offset : $0.element.1 > $1.element.1
        }.map { $0.element.0 }
    }
}

public struct LibraryGenre: Identifiable, Sendable {
    public var name: String
    public var songs: [Song]
    public var id: String { name }

    /// Only a verified artist genre is used. Titles and uploader names are not genre tags.
    public static func groups(songs: [Song], artistGenres: [String: String]) -> [Self] {
        var groups: [String: [Song]] = [:]
        var names: [String: String] = [:]
        var seen = Set<String>()
        for song in songs where seen.insert(song.id).inserted {
            let genres = Set(song.artists.compactMap { artist -> String? in
                guard let id = artist.id, let genre = artistGenres[id]?.trimmingCharacters(in: .whitespacesAndNewlines), !genre.isEmpty else { return nil }
                let key = genre.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                if names[key] == nil { names[key] = genre }
                return key
            })
            for genre in genres { groups[genre, default: []].append(song) }
        }
        return groups.map { Self(name: names[$0.key] ?? $0.key, songs: $0.value) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
