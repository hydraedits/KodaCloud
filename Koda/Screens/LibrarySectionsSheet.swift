import KodaCore
import SwiftUI

extension LibrarySection {
    var title: String {
        switch self {
        case .liked: "Liked Songs"
        case .artists: "Artists"
        case .albums: "Albums"
        case .genres: "Genres"
        case .playlists: "Playlists"
        case .downloads: "Downloads"
        case .offline: "Ready Offline"
        case .recent: "Recently Played"
        case .history: "History"
        case .stats: "Listening Stats"
        case .pinned: "Pinned"
        }
    }

    var symbol: String {
        switch self {
        case .liked: "heart"
        case .artists: "music.mic"
        case .albums: "square.stack"
        case .genres: "guitars"
        case .playlists: "music.note.list"
        case .downloads: "arrow.down.circle"
        case .offline: "airplane"
        case .recent: "clock"
        case .history: "clock.arrow.circlepath"
        case .stats: "chart.bar"
        case .pinned: "pin"
        }
    }
}
