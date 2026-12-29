import Foundation

/// An image as InnerTube serves it, with the size it was served at.
public struct Artwork: Hashable, Codable, Sendable {
    public var url: URL
    public var width: Int
    public var height: Int

    public init(url: URL, width: Int = 0, height: Int = 0) {
        self.url = url
        self.width = width
        self.height = height
    }

    /// A video frame (16:9) rather than square cover art; drawn cropped to a square.
    public var isLandscape: Bool { width > 0 && height > 0 && Double(width) / Double(height) > 1.2 }

    /// The same image asked for at `pixels` on its longest side.
    ///
    /// Only Google's image hosts take a size, and the size directive lives
    /// after the last `=`: the opaque token before it can itself contain
    /// `s<digits>`, so rewriting the whole URL corrupts it into a 404.
    public func url(pixels: Int) -> URL {
        let string = url.absoluteString
        guard string.contains("googleusercontent.com") || string.contains("ggpht.com"),
              let separator = string.lastIndex(of: "=") else { return url }
        return URL(string: string[..<separator] + Self.resized(string[separator...], to: pixels)) ?? url
    }

    /// `w<n>-h<n>` and `s<n>` in a size directive, with `pixels` for each number. Read by hand:
    /// every cover drawn asks for its address, and lists ask for thousands at once, which as
    /// regular expressions held the main thread up.
    private static func resized(_ directives: Substring, to pixels: Int) -> String {
        let text = Array(directives.utf8)
        /// Where the digits starting at `start` end, or nil without any.
        func digits(_ start: Int) -> Int? {
            var end = start
            while end < text.count, (48...57).contains(text[end]) { end += 1 }
            return end > start ? end : nil
        }
        var out: [UInt8] = []
        var index = 0
        while index < text.count {
            if text[index] == UInt8(ascii: "w"), let width = digits(index + 1), width + 1 < text.count,
               text[width] == UInt8(ascii: "-"), text[width + 1] == UInt8(ascii: "h"), let height = digits(width + 2) {
                out += Array("w\(pixels)-h\(pixels)".utf8)
                index = height
            } else if text[index] == UInt8(ascii: "s"), index == 0 || !(97...122).contains(text[index - 1]), let end = digits(index + 1) {
                out += Array("s\(pixels)".utf8)
                index = end
            } else {
                out.append(text[index])
                index += 1
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// The first `limit` different covers among `songs`, for a mosaic. Stops once it has them: the
    /// songs can be every one the listener ever liked, and this is asked for each time one is drawn.
    public static func distinct(in songs: some Sequence<Song>, limit: Int) -> [Artwork] {
        var seen = Set<URL>()
        var found: [Artwork] = []
        guard limit > 0 else { return found }
        for song in songs {
            guard let artwork = song.artwork, seen.insert(artwork.url(pixels: 120)).inserted else { continue }
            found.append(artwork)
            if found.count == limit { break }
        }
        return found
    }

    /// The sizes covers are downloaded at. Asked for at the exact size of every view, one cover was
    /// a different download in a row (144), a card (468), a page's header (744) and behind the
    /// colours (200), and each of them waited for the network although another was on hand.
    public static let steps = [200, 320, 480, 800, 1200]

    /// The step a picture drawn at `pixels` is downloaded at: the next one up, or the size itself
    /// past the largest.
    public static func step(for pixels: Int) -> Int { steps.first { $0 >= pixels } ?? pixels }

    /// The size this address asks Google's image hosts for; nil when it names none.
    public var askedPixels: Int? {
        let string = url.absoluteString
        guard string.contains("googleusercontent.com") || string.contains("ggpht.com"),
              let separator = string.lastIndex(of: "=") else { return nil }
        // By hand, as in `resized`: `w<n>-h<n>` anywhere, or `s<n>` first.
        let text = Array(string[separator...].utf8)
        func number(_ start: Int) -> (value: Int, end: Int)? {
            var end = start
            while end < text.count, (48...57).contains(text[end]) { end += 1 }
            return Int(String(decoding: text[start..<end], as: UTF8.self)).map { ($0, end) }
        }
        if text.count > 2, text[1] == UInt8(ascii: "s"), let size = number(2) { return size.value }
        for index in text.indices where text[index] == UInt8(ascii: "w") {
            guard let width = number(index + 1), width.end + 2 < text.count, text[width.end] == UInt8(ascii: "-"),
                  text[width.end + 1] == UInt8(ascii: "h"), number(width.end + 2) != nil else { continue }
            return width.value
        }
        return nil
    }
}

public struct ArtistRef: Hashable, Codable, Sendable {
    /// A `UC…` channel id; nil when the response named the artist without a link.
    public var id: String?
    public var name: String

    public init(id: String?, name: String) {
        self.id = id
        self.name = name
    }
}

public struct AlbumRef: Hashable, Codable, Sendable {
    /// An `MPRE…` browse id.
    public var id: String
    public var title: String

    public init(id: String, title: String) {
        self.id = id
        self.title = title
    }
}

public struct Song: Identifiable, Hashable, Codable, Sendable {
    /// The YouTube video id.
    public var id: String
    public var title: String
    /// The byline as YouTube wrote it ("A, B & C"), including artists it did not link.
    public var artistLine: String
    /// The artists YouTube linked, for navigation.
    public var artists: [ArtistRef]
    public var album: AlbumRef?
    public var duration: TimeInterval?
    public var artwork: Artwork?
    /// A music video or upload rather than the audio track itself.
    public var isVideo: Bool
    public var year: Int?

    /// Kept with the original upload even when another service supplies its audio.
    public var soundCloud: SoundCloudIdentity?

    /// True when the service marks it explicit, otherwise nil: a missing mark says nothing, and
    /// songs saved before Koda read marks have none.
    public var isExplicit: Bool?

    public init(
        id: String, title: String, artistLine: String, artists: [ArtistRef] = [], album: AlbumRef? = nil,
        duration: TimeInterval? = nil, artwork: Artwork? = nil, isVideo: Bool = false, year: Int? = nil,
        soundCloud: SoundCloudIdentity? = nil, isExplicit: Bool? = nil
    ) {
        self.id = id
        self.title = title
        self.artistLine = artistLine
        self.artists = artists
        self.album = album
        self.duration = duration
        self.artwork = artwork
        self.isVideo = isVideo
        self.year = year
        self.soundCloud = soundCloud
        self.isExplicit = isExplicit
    }
}

public enum ReleaseKind: String, Codable, Sendable, CaseIterable {
    case album = "Album", ep = "EP", single = "Single"
}

public struct AlbumSummary: Identifiable, Hashable, Codable, Sendable {
    public var id: String
    public var title: String
    public var artistLine: String
    public var artists: [ArtistRef]
    public var year: Int?
    public var kind: ReleaseKind?
    public var artwork: Artwork?
    /// True when YouTube marks it explicit, otherwise nil, as `Song.isExplicit`.
    public var isExplicit: Bool?

    public init(id: String, title: String, artistLine: String, artists: [ArtistRef] = [], year: Int? = nil, kind: ReleaseKind? = nil,
                artwork: Artwork? = nil, isExplicit: Bool? = nil) {
        self.id = id
        self.title = title
        self.artistLine = artistLine
        self.artists = artists
        self.year = year
        self.kind = kind
        self.artwork = artwork
        self.isExplicit = isExplicit
    }
}

/// What can carry an explicit mark. The mark is something each device reads for itself, not
/// part of what the listener saved, so it stays out of what Koda Cloud writes: songs saved
/// before it would otherwise all differ from what was last synced and be written again.
protocol ExplicitMarked {
    var isExplicit: Bool? { get set }
}

extension ExplicitMarked {
    /// Without the mark, as Koda Cloud writes it.
    var unmarked: Self {
        var copy = self
        copy.isExplicit = nil
        return copy
    }

    /// With the mark `known`, this device's own copy, already had: a copy from another device,
    /// or one kept from before marks, never takes it away.
    func keepingMark(of known: Self?) -> Self {
        var copy = self
        copy.isExplicit = isExplicit ?? known?.isExplicit
        return copy
    }
}

extension Song: ExplicitMarked {}
extension AlbumSummary: ExplicitMarked {}

public struct ArtistSummary: Identifiable, Hashable, Codable, Sendable {
    public var id: String
    public var name: String
    /// "238M monthly audience", "2.29M subscribers".
    public var subtitle: String?
    public var artwork: Artwork?

    public init(id: String, name: String, subtitle: String? = nil, artwork: Artwork? = nil) {
        self.id = id
        self.name = name
        self.subtitle = subtitle
        self.artwork = artwork
    }
}

public struct PlaylistSummary: Identifiable, Hashable, Codable, Sendable {
    /// The playlist id without the `VL` browse prefix.
    public var id: String
    public var title: String
    public var subtitle: String?
    public var artwork: Artwork?

    public init(id: String, title: String, subtitle: String? = nil, artwork: Artwork? = nil) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.artwork = artwork
    }
}

public enum MusicItem: Identifiable, Hashable, Codable, Sendable {
    case song(Song)
    case album(AlbumSummary)
    case artist(ArtistSummary)
    case playlist(PlaylistSummary)

    public var id: String {
        switch self {
        case .song(let s): "s:" + s.id
        case .album(let a): "a:" + a.id
        case .artist(let a): "r:" + a.id
        case .playlist(let p): "p:" + p.id
        }
    }

    public var title: String {
        switch self {
        case .song(let s): s.title
        case .album(let a): a.title
        case .artist(let a): a.name
        case .playlist(let p): p.title
        }
    }

    public var artwork: Artwork? {
        switch self {
        case .song(let s): s.artwork
        case .album(let a): a.artwork
        case .artist(let a): a.artwork
        case .playlist(let p): p.artwork
        }
    }

    /// Only songs and albums are marked.
    public var isExplicit: Bool? {
        switch self {
        case .song(let s): s.isExplicit
        case .album(let a): a.isExplicit
        case .artist, .playlist: nil
        }
    }
}

public struct Shelf: Identifiable, Hashable, Codable, Sendable {
    public var id: String { title + ":" + (items.first?.id ?? "") }
    public var title: String
    /// The small line YouTube puts above some titles ("FOR FEELING GOOD").
    public var strapline: String?
    public var items: [MusicItem]

    public init(title: String, strapline: String? = nil, items: [MusicItem]) {
        self.title = title
        self.strapline = strapline
        self.items = items
    }
}

/// A mood or genre chip; browsing it opens a page of shelves.
public struct Mood: Identifiable, Hashable, Codable, Sendable {
    public var id: String { browseId + (params ?? "") }
    public var title: String
    public var browseId: String
    public var params: String?

    public init(title: String, browseId: String, params: String?) {
        self.title = title
        self.browseId = browseId
        self.params = params
    }
}

public struct ShelfPage: Hashable, Codable, Sendable {
    public var shelves: [Shelf]
    public var moods: [Mood]
    /// The songs of the page's first shelf of song rows: signed in, the account's Quick picks on
    /// YouTube Music's Home, which is what Koda for Android takes for its own.
    public var quickPicks: [Song]

    public init(shelves: [Shelf], moods: [Mood], quickPicks: [Song] = []) {
        self.shelves = shelves
        self.moods = moods
        self.quickPicks = quickPicks
    }

    /// The next page of the same list: its shelves after these, Quick picks from the first that has them.
    public mutating func append(_ next: ShelfPage) {
        shelves += next.shelves
        if moods.isEmpty { moods = next.moods }
        if quickPicks.isEmpty { quickPicks = next.quickPicks }
    }

    /// The page's covers in the order they are likely to be seen: the first few of every shelf,
    /// which scrolling down shows, then the rest of each, which only paging sideways does.
    public var coversAhead: [Artwork] { Self.coversAhead(shelves) }

    public static func coversAhead(_ shelves: [Shelf], across: Int = 3) -> [Artwork] {
        var seen = Set<URL>()
        return (shelves.flatMap { $0.items.prefix(across) } + shelves.flatMap { $0.items.dropFirst(across) })
            .compactMap(\.artwork).filter { seen.insert($0.url).inserted }
    }

    /// Every shelf but Quick picks: signed in, the account's own (Listen again, mixes, albums
    /// for you), which Koda's Home shows after its Quick picks.
    public var shelvesBesideQuickPicks: [Shelf] {
        let picks = Set(quickPicks.map(\.id))
        return shelves.filter { shelf in
            guard !picks.isEmpty else { return true }
            let songs = shelf.items.compactMap { item -> String? in
                if case .song(let song) = item { return song.id }
                return nil
            }
            return songs.count < shelf.items.count || !picks.isSubset(of: Set(songs))
        }
    }

    /// Every artist on the page, in shelf order, each once: a chart's "Top artists".
    public var artists: [ArtistSummary] {
        var seen = Set<String>()
        return shelves.flatMap(\.items).compactMap { item in
            guard case .artist(let artist) = item, seen.insert(artist.id).inserted else { return nil }
            return artist
        }
    }

    /// Every song on the page, in shelf order, each once.
    public var songs: [Song] {
        var seen = Set<String>()
        return shelves.flatMap(\.items).compactMap { item in
            guard case .song(let song) = item, !song.title.trimmingCharacters(in: .whitespaces).isEmpty,
                  seen.insert(song.id).inserted else { return nil }
            return song
        }
    }
}

public struct AlbumPage: Hashable, Codable, Sendable {
    public var album: AlbumSummary
    public var description: String?
    /// "14 songs • 56 minutes".
    public var detailLine: String?
    public var songs: [Song]
    public var otherVersions: [AlbumSummary]
    /// The album's `OLAK5uy_…` audio playlist.
    public var audioPlaylistId: String?
}

public struct ArtistPage: Hashable, Codable, Sendable {
    public var artist: ArtistSummary
    public var description: String?
    public var banner: Artwork?
    public var topSongs: [Song]
    /// The playlist behind the Top songs shelf's "See all".
    public var allSongsPlaylistId: String?
    public var albums: [AlbumSummary]
    public var singles: [AlbumSummary]
    public var featuredOn: [PlaylistSummary]
    public var similar: [ArtistSummary]
    /// "40.2M", from the header's subscribe button.
    public var subscribers: String? = nil
    /// Their music videos, and live performances, as YouTube's shelves list them (16:9 frames).
    public var videos: [Song] = []
    public var livePerformances: [Song] = []
    /// Playlists the artist's channel made.
    public var playlists: [PlaylistSummary] = []
}

public struct PlaylistPage: Hashable, Codable, Sendable {
    public var playlist: PlaylistSummary
    public var author: String?
    public var detailLine: String?
    public var description: String?
    public var songs: [Song]
    public var continuation: String?
    /// Whether the signed-in account owns it: YouTube Music wraps the header of a playlist
    /// the account can rename and delete in `musicEditablePlaylistDetailHeaderRenderer`.
    /// Never true signed out.
    public var isEditable: Bool = false
    /// Each row's own id in the playlist (`playlistSetVideoId`), beside `songs`. Edits name
    /// rows by it, since a song can be in a playlist twice; nil where YouTube gave none.
    public var setVideoIds: [String?] = []
}

public struct SearchResults: Equatable, Codable, Sendable {
    /// The card YouTube puts first, usually an artist or album.
    public var top: MusicItem?
    /// Songs the top card offers alongside it.
    public var topSongs: [Song]
    public var songs: [Song]
    public var albums: [AlbumSummary]
    public var artists: [ArtistSummary]
    public var playlists: [PlaylistSummary]
    public var videos: [Song]
    /// The videos YouTube Music marks as an artist's official ones, by id.
    var officialVideos: Set<String> = []

    public var isEmpty: Bool {
        top == nil && songs.isEmpty && albums.isEmpty && artists.isEmpty && playlists.isEmpty && videos.isEmpty
    }

    public static let empty = SearchResults(top: nil, topSongs: [], songs: [], albums: [], artists: [], playlists: [], videos: [])
}

/// What YouTube Music offers for a query still being typed.
public struct SearchSuggestions: Equatable, Sendable {
    public var queries: [String]
    /// The songs, artists, albums and playlists it most likely means, best first.
    public var items: [MusicItem]

    public init(queries: [String] = [], items: [MusicItem] = []) {
        self.queries = queries
        self.items = items
    }

    /// The items as a page of results, to show until the real ones arrive.
    public var results: SearchResults {
        var found = SearchResults.empty
        for item in items {
            switch item {
            case .song(let song): if song.isVideo { found.videos.append(song) } else { found.songs.append(song) }
            case .album(let album): found.albums.append(album)
            case .artist(let artist): found.artists.append(artist)
            case .playlist(let playlist): found.playlists.append(playlist)
            }
        }
        // The first is the card on top, as in the results, and not said twice.
        found.top = items.first
        switch items.first {
        case .song(let song): found.songs.removeAll { $0.id == song.id }; found.videos.removeAll { $0.id == song.id }
        case .album(let album): found.albums.removeAll { $0.id == album.id }
        case .artist(let artist):
            found.artists.removeAll { $0.id == artist.id }
            // Their songs go under their card, as the results put them.
            found.topSongs = found.songs.filter { $0.artists.contains { $0.id == artist.id } }
            found.songs.removeAll { found.topSongs.contains($0) }
        case .playlist(let playlist): found.playlists.removeAll { $0.id == playlist.id }
        case nil: break
        }
        return found
    }
}

public enum SearchFilter: String, CaseIterable, Sendable, Identifiable {
    case all, songs, albums, artists, playlists

    public var id: String { rawValue }

    /// A separate community query lets Playlists prefer listener-curated results.
    static let communityPlaylistsParams = "EgeKAQQoAEABagwQDhAKEAMQBBAJEAU%3D"

    /// The `params` the YouTube Music search chips send. [verified October 2026]
    var params: String? {
        switch self {
        case .all: nil
        case .songs: "EgWKAQIIAWoSEAUQCRADEAoQBBAQEBUQDhAR"
        case .albums: "EgWKAQIYAWoSEAUQCRADEAoQBBAQEBUQDhAR"
        case .artists: "EgWKAQIgAWoSEAUQCRADEAoQBBAQEBUQDhAR"
        case .playlists: "Eg-KAQwIABAAGAAgACgBMABqChAEEAMQCRAFEAo%3D"
        }
    }
}
