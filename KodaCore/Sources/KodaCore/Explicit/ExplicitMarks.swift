import Foundation
import Observation

/// Which songs are explicit, for the ones that reached Koda without YouTube's badge: saved before
/// Koda read badges, or a music video, which YouTube lists without one though its song has it.
///
/// Lists never wait for it. A row draws with what is known, says it is on screen (`want`), and
/// gets its badge when the answer comes. Answers are kept on disk, so a song is asked about once.
/// They are facts about the public catalogue, not the listener: asked for without the account,
/// shared by every profile on the device, and never part of a library, a backup or Koda Cloud.
@MainActor
@Observable
public final class ExplicitMarks {
    /// Songs found to be explicit, by id. The only part views watch: a song found clean changes
    /// nothing on screen, so it redraws nothing.
    private var explicit: Set<String> = []
    /// Songs asked about and not found explicit, by id, with the day it was asked.
    @ObservationIgnored private var asked: [String: Int] = [:]

    /// On screen now or a moment ago, the newest last. They go first, newest first.
    @ObservationIgnored private var visible: [Song] = []
    /// The rest of the library, behind everything on screen.
    @ObservationIgnored private var later: [Song] = []
    /// Songs whose own entry said nothing (`ExplicitRules.Answer.unknown`): each needs a search.
    @ObservationIgnored private var visibleSearches: [Song] = []
    @ObservationIgnored private var laterSearches: [Song] = []
    /// Parts of a request YouTube turned down for a song in it that it no longer has.
    @ObservationIgnored private var halves: [(songs: [Song], onScreen: Bool)] = []
    @ObservationIgnored private var waiting: Set<String> = []
    @ObservationIgnored private var searchesLeft: Int
    @ObservationIgnored private var quickSearches: Double
    @ObservationIgnored private var lastSearch: Date?
    @ObservationIgnored private var restUntil: Date?
    @ObservationIgnored private var refusals = 0
    @ObservationIgnored private var work: Task<Void, Never>?

    /// Told when songs were found explicit, for what shows songs without asking here (the player).
    @ObservationIgnored public var onFound: (() -> Void)?
    /// While true nothing is asked: a song the listener pressed play on is loading.
    @ObservationIgnored public var isBusy: () -> Bool = { false }
    @ObservationIgnored var isLowData: () -> Bool = { NetworkPath.shared.isConstrained }

    @ObservationIgnored var isMetered: () -> Bool = { NetworkPath.shared.isExpensive }

    @ObservationIgnored private let versions: @Sendable ([String]) async throws -> [[Song]]
    @ObservationIgnored private let search: @Sendable (String) async throws -> [Song]
    @ObservationIgnored private let pace: Pace
    @ObservationIgnored private let today: () -> Date
    @ObservationIgnored private let file: URL?
    @ObservationIgnored private let clock = SaveClock()

    /// How gently it goes.
    struct Pace: Sendable {
        /// Lets a screenful of rows gather into one request.
        var gather: Duration = .milliseconds(400)
        var betweenVisible: Duration = .seconds(1.5)
        /// A screenful of videos needs a search each, and at one every 1.5 s most had scrolled away
        /// before their badge came. So this many may follow each other quickly, and one more for
        /// every 1.5 s since: a burst, at the same rate in the long run.
        var burst = 10
        var inBurst: Duration = .milliseconds(250)
        var betweenLater: Duration = .seconds(6)
        /// Songs in one request.
        var batch = 50
        /// Searches in one run of the app. The rest of a large library follows on later runs.
        var searches = 250
        /// After a refusal or a rate limit, doubling with each in a row.
        var rest: TimeInterval = 30 * 60
    }

    /// Clean answers are asked again after this long: labels do correct them.
    static let daysKept = 60
    static let daysDoubted = 3
    static let askedLimit = 20_000
    private static let visibleLimit = 200

    public convenience init(music: YouTubeMusic, directory: URL?) {
        self.init(file: directory?.appending(path: "explicit-songs.json"),
                  versions: { try await music.versions(of: $0) }, search: { try await music.songsFound(for: $0) })
    }

    init(file: URL?, pace: Pace = Pace(), today: @escaping () -> Date = { Date() },
         versions: @escaping @Sendable ([String]) async throws -> [[Song]],
         search: @escaping @Sendable (String) async throws -> [Song]) {
        self.file = file
        self.pace = pace
        self.today = today
        self.versions = versions
        self.search = search
        searchesLeft = pace.searches
        quickSearches = Double(pace.burst)
        load()
    }

    // MARK: Asking

    /// Whether the song is known to be explicit, by its own badge or by what was found here.
    public func isExplicit(_ song: Song) -> Bool {
        song.isExplicit == true || explicit.contains(song.id)
    }

    /// The song is on screen.
    public func want(_ song: Song) {
        guard isOpen(song) else { return }
        visible.removeAll { $0.id == song.id }
        visible.append(song)
        // Scrolled far past: it asks again when it is next on screen.
        if visible.count > Self.visibleLimit { visible.removeFirst(visible.count - Self.visibleLimit) }
        start()
    }

    /// The listener's own songs, so they have their badges before they are next looked at.
    public func fill(_ songs: [Song]) {
        var seen = Set(later.map(\.id))
        later += songs.filter { isOpen($0) && seen.insert($0.id).inserted }
        if !later.isEmpty { start() }
    }

    private func isOpen(_ song: Song) -> Bool {
        guard song.isExplicit == nil, !song.isPlaceholder, !song.id.isEmpty, !explicit.contains(song.id), !waiting.contains(song.id) else { return false }
        // An answer the title contradicts is checked again soon: YouTube's vary now and then.
        let kept = ExplicitRules.titleSaysExplicit(song.title) ? Self.daysDoubted : Self.daysKept
        return asked[song.id].map { day - $0 >= kept } ?? true
    }

    private var day: Int { Int(today().timeIntervalSince1970 / 86_400) }

    // MARK: Working

    private func start() {
        guard work == nil else { return }
        work = Task(priority: .utility) { [weak self, pace] in
            try? await Task.sleep(for: pace.gather)
            while let gap = await self?.step() { try? await Task.sleep(for: gap) }
            self?.work = nil
        }
    }

    /// Waits for everything asked so far, for tests.
    func finish() async {
        while let work { await work.value }
    }

    /// One request; how long to wait before the next, or nil when there is nothing more to ask now.
    private func step() async -> Duration? {
        if isLowData() { return nil }
        if let restUntil, today() < restUntil { return nil }
        if isBusy() { return pace.betweenVisible }
        if let index = halves.lastIndex(where: \.onScreen) { return await ask(halves.remove(at: index).songs, onScreen: true) }
        // Rows on screen, then what those need searched, then the library in the same order.
        if !visible.isEmpty { return await ask(take(from: &visible, last: true), onScreen: true) }
        if !visibleSearches.isEmpty, searchesLeft > 0 { return await look(for: visibleSearches.removeLast(), onScreen: true) }
        // Mobile data pays only for what is looked at.
        if isMetered() { return nil }
        if let half = halves.popLast() { return await ask(half.songs, onScreen: false) }
        if !later.isEmpty { return await ask(take(from: &later, last: false), onScreen: false) }
        if !laterSearches.isEmpty, searchesLeft > 0 { return await look(for: laterSearches.removeFirst(), onScreen: false) }
        return nil
    }

    private func take(from list: inout [Song], last: Bool) -> [Song] {
        let count = min(pace.batch, list.count)
        let taken = Array(last ? list.suffix(count) : list.prefix(count))
        if last { list.removeLast(count) } else { list.removeFirst(count) }
        return taken.filter(isOpen)
    }

    private func ask(_ songs: [Song], onScreen: Bool) async -> Duration? {
        // SoundCloud's own flag is seldom filled in; its uploads go straight to a search.
        let uploads = songs.filter(\.isSoundCloud)
        let listed = songs.filter { !$0.isSoundCloud }
        waiting.formUnion(songs.map(\.id))
        var unknown = uploads
        if !listed.isEmpty {
            do {
                let entries = try await versions(listed.map(\.id))
                var byID: [String: [Song]] = [:]
                for entry in entries { for song in entry where byID[song.id] == nil { byID[song.id] = entry } }
                var found: [String] = []
                for song in listed {
                    switch ExplicitRules.answer(for: song.id, in: byID[song.id] ?? []) {
                    case .explicit: found.append(song.id)
                    case .clean: settle(song.id)
                    case .unknown:
                        // YouTube's own naming, which an older saved copy may lack.
                        unknown.append(byID[song.id]?.first { $0.id == song.id } ?? song)
                    }
                }
                record(found)
            } catch MusicError.badResponse(let status) where status == 404 || (status >= 500 && listed.count == 1) {
                // One song YouTube no longer has, and it answers for none of them. Taken for a
                // refusal, a single deleted video in a library kept every badge away for good.
                if listed.count > 1 {
                    let middle = listed.count / 2
                    halves += [(Array(listed[..<middle]), onScreen), (Array(listed[middle...]), onScreen)]
                } else {
                    // Gone itself (or, with a 500, an id it can't read). Its song may still be there to say.
                    let song = listed[0]
                    if song.isVideo || ExplicitRules.titleSaysExplicit(song.title) { unknown.append(song) } else { settle(song.id) }
                }
            } catch {
                waiting.subtract(songs.map(\.id))
                return refused(error)
            }
        }
        refusals = 0
        if onScreen { visibleSearches += unknown.reversed() } else { laterSearches += unknown }
        save()
        if listed.isEmpty { return .zero }
        if onScreen, halves.contains(where: \.onScreen) { return gapAfterSearch() }
        if onScreen, !unknown.isEmpty { return pace.inBurst }
        return onScreen ? pace.betweenVisible : pace.betweenLater
    }

    private func look(for song: Song, onScreen: Bool) async -> Duration? {
        var answer = ExplicitRules.Answer.unknown
        if ExplicitRules.isMarkedClean(song.title) {
            answer = .clean
        } else if let text = ExplicitRules.searchText(for: song) {
            searchesLeft -= 1
            do {
                answer = ExplicitRules.answer(for: song, among: try await search(text))
            } catch {
                waiting.remove(song.id)
                return refused(error)
            }
        }
        refusals = 0
        if answer == .explicit || (answer == .unknown && ExplicitRules.titleSaysExplicit(song.title)) {
            record([song.id])
        } else {
            settle(song.id)
        }
        save()
        return onScreen ? gapAfterSearch() : pace.betweenLater
    }

    func gapAfterSearch() -> Duration {
        let now = today()
        if let lastSearch, pace.betweenVisible > .zero {
            let earned = now.timeIntervalSince(lastSearch) / (pace.betweenVisible / .seconds(1))
            quickSearches = min(Double(pace.burst), quickSearches + max(0, earned))
        }
        lastSearch = now
        guard quickSearches >= 1 else { return pace.betweenVisible }
        quickSearches -= 1
        return pace.inBurst
    }

    private func record(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        waiting.subtract(ids)
        for id in ids { asked[id] = nil }
        explicit.formUnion(ids)
        onFound?()
    }

    private func settle(_ id: String) {
        waiting.remove(id)
        asked[id] = day
    }

    /// Nothing is lost on a failure: a song still on screen, or in the library on the next run,
    /// asks again. Refused, everything stands down for a good while; nobody is waiting for this.
    private func refused(_ error: any Error) -> Duration? {
        waiting = []
        halves = []
        visible = []
        visibleSearches = []
        later = []
        laterSearches = []
        switch error {
        case MusicError.rateLimited, MusicError.botCheck, MusicError.badResponse:
            restUntil = today().addingTimeInterval(pace.rest * Double(1 << min(refusals, 5)))
            refusals += 1
        default:
            // No connection.
            restUntil = today().addingTimeInterval(60)
        }
        return nil
    }

    // MARK: On disk

    private nonisolated struct Saved: Codable, Sendable {
        var explicit: [String]
        var asked: [String: Int]

        init(explicit: [String], asked: [String: Int]) {
            self.explicit = explicit
            self.asked = asked
        }

        init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            explicit = try values.decodeIfPresent([String].self, forKey: .explicit) ?? []
            asked = try values.decodeIfPresent([String: Int].self, forKey: .asked) ?? [:]
        }
    }

    private func load() {
        guard let file, let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(Saved.self, from: data) else { return }
        explicit = Set(saved.explicit)
        asked = saved.asked
    }

    private func save() {
        guard let file else { return }
        if asked.count > Self.askedLimit {
            let oldest = asked.sorted { $0.value < $1.value }.prefix(asked.count - Self.askedLimit * 9 / 10)
            for (id, _) in oldest { asked[id] = nil }
        }
        let saved = Saved(explicit: Array(explicit), asked: asked)
        let version = clock.next()
        Task.detached(priority: .utility) { [clock] in
            try? await Task.sleep(for: .milliseconds(500))
            guard clock.isNewest(version), let data = try? JSONEncoder().encode(saved), clock.isNewest(version) else { return }
            try? data.write(to: file, options: .atomic)
        }
    }
}
