import Foundation

/// A page that can be kept between launches, by what it was asked for with.
public struct PageKey<Page: Codable & Sendable>: Sendable {
    let name: String
}

extension PageKey where Page == AlbumPage {
    public static func album(_ id: String) -> Self { Self(name: "album|\(id)") }
}

extension PageKey where Page == ArtistPage {
    public static func artist(_ id: String) -> Self { Self(name: "artist|\(id)") }
}

extension PageKey where Page == PlaylistPage {
    public static func playlist(_ id: String) -> Self { Self(name: "playlist|\(id)") }
}

extension PageKey where Page == ShelfPage {
    public static func mood(_ mood: Mood) -> Self { Self(name: "mood|\(mood.browseId)|\(mood.params ?? "")") }
}

extension PageKey where Page == SearchResults {
    /// The same search however it was typed: capitals and spacing make no difference to YouTube.
    public static func search(_ query: String, filter: SearchFilter = .all) -> Self {
        let text = query.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return Self(name: "\(PageStore.searches)\(filter.rawValue)|\(text)")
    }
}

/// A page as it was last seen.
public struct KnownPage<Page: Sendable>: Sendable {
    public let page: Page
    public let date: Date
    /// Seen so recently that asking again isn't worth it.
    public let isFresh: Bool
}

/// Pages already fetched, kept for a few minutes so going back to one, or switching away and
/// back, shows it at once instead of loading it again. In memory only; the newest are kept.
/// An older one is still there to show (`known`) while it is fetched again.
actor PageCache {
    private struct Entry {
        let value: any Sendable
        let date: Date
    }

    private var entries: [String: Entry] = [:]
    /// Pages on their way, so a page asked for twice at once (prepared ahead and then opened, or
    /// by two parts of the app) is one request.
    private var loading: [String: (id: UUID, task: Task<any Sendable, any Error>)] = [:]
    /// Nothing seen before this counts as fresh.
    private var expired = Date.distantPast
    private let lifetime: TimeInterval
    private let limit: Int

    init(lifetime: TimeInterval = 600, limit: Int = 80) {
        self.lifetime = lifetime
        self.limit = limit
    }

    /// The cached page for `key` if it is fresh, otherwise `load`'s, which is then kept if `keeps`
    /// says so. Failures are never cached. `epoch` parts requests sent as different accounts. A
    /// load carries on when whoever asked goes away: the page is then there if they come back.
    func value<T: Sendable>(_ key: String, epoch: Int = 0, load: @escaping @Sendable () async throws -> T,
                            keeps: @Sendable (T) async -> Bool = { _ in true }) async throws -> T {
        if let known: KnownPage<T> = known(key), known.isFresh { return known.page }
        let flight = "\(epoch)|\(key)"
        if let running = loading[flight], let value = try await running.task.value as? T { return value }
        let id = UUID()
        let task = Task<any Sendable, any Error> { try await load() }
        loading[flight] = (id, task)
        let value: T
        do {
            guard let loaded = try await task.value as? T else { throw MusicError.network }
            value = loaded
        } catch {
            if loading[flight]?.id == id { loading[flight] = nil }
            throw error
        }
        let keeps = await keeps(value)
        // Forgotten while it loaded: the answer may be from before whatever it was forgotten for.
        guard loading[flight]?.id == id else { return value }
        loading[flight] = nil
        if keeps { keep(value, key, date: Date()) }
        return value
    }

    /// The page for `key` as last seen, fresh or not.
    func known<T: Sendable>(_ key: String) -> KnownPage<T>? {
        guard let entry = entries[key], let value = entry.value as? T else { return nil }
        // A date ahead of now is from before the clock was set back, and says nothing.
        let age = Date().timeIntervalSince(entry.date)
        return KnownPage(page: value, date: entry.date, isFresh: entry.date > expired && age >= 0 && age < lifetime)
    }

    /// Keeps a page seen at `date`, unless a newer one is here.
    func keep<T: Sendable>(_ value: T, _ key: String, date: Date) {
        if let entry = entries[key], entry.date > date { return }
        entries[key] = Entry(value: value, date: date)
        if entries.count > limit, let oldest = entries.min(by: { $0.value.date < $1.value.date })?.key {
            entries[oldest] = nil
        }
    }

    /// Everything seen until now is out of date, though it can still be shown.
    func expireAll() {
        expired = Date()
        loading = [:]
    }

    func removeAll() {
        entries = [:]
        loading = [:]
    }

    /// Forget the pages whose key ends with `suffix`, under every profile's scope.
    func remove(endingWith suffix: String) {
        entries = entries.filter { !$0.key.hasSuffix(suffix) }
        loading = loading.filter { !$0.key.hasSuffix(suffix) }
    }

    /// Forget the pages whose key has `part` in it, under every profile's scope.
    func remove(containing part: String) {
        entries = entries.filter { !$0.key.contains(part) }
        loading = loading.filter { !$0.key.contains(part) }
    }

    /// Forget the pages kept under scopes that start with `prefix`.
    func remove(startingWith prefix: String) {
        entries = entries.filter { !$0.key.hasPrefix(prefix) }
    }
}
