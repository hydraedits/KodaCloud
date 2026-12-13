import Foundation

/// Sources and result types supported by the music search clients.
public enum SearchScope: String, CaseIterable, Sendable, Identifiable {
    case catalog, youtube, soundcloud, library
    public var id: String { rawValue }

    public var filters: [SearchFilter] {
        switch self {
        case .catalog, .youtube: SearchFilter.allCases
        case .soundcloud: [.songs]
        case .library: []
        }
    }

    public func normalized(_ filter: SearchFilter) -> SearchFilter {
        filters.contains(filter) ? filter : filters.first ?? .all
    }
}

/// One immutable search context: unsupported categories never reach a provider.
public struct MusicSearchRequest: Equatable, Sendable {
    public let query: String
    public let scope: SearchScope
    public let filter: SearchFilter

    public init(query: String, scope: SearchScope, filter: SearchFilter) {
        self.query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        self.scope = scope
        self.filter = scope.normalized(filter)
    }

    public var searchesYouTube: Bool {
        !query.isEmpty && (scope == .catalog || scope == .youtube)
    }

    public var searchesSoundCloud: Bool {
        !query.isEmpty && (scope == .soundcloud || (scope == .catalog && (filter == .all || filter == .songs)))
    }
}
