/// Filters by the song's original identity, including SoundCloud songs using fallback audio.
public enum SongSourceFilter: String, CaseIterable, Identifiable, Sendable {
    case all, youtubeMusic, soundCloud

    public var id: Self { self }

    public func apply(to songs: [Song]) -> [Song] {
        switch self {
        case .all: songs
        case .youtubeMusic: songs.filter { !$0.isSoundCloud }
        case .soundCloud: songs.filter(\.isSoundCloud)
        }
    }
}
