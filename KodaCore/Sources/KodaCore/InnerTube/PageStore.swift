import Foundation

/// Pages as they were last seen, as files, so an album, artist, playlist or category opened
/// before shows at once after a relaunch and refreshes behind.
///
/// One folder per account (`PageScope.folder`), so no profile is shown another's and signing out
/// can take them all away. In Caches: the system may clear them, and a page then loads as it would
/// have without.
actor PageStore {
    private struct Saved<Page: Codable>: Codable {
        let name: String
        let date: Date
        let page: Page
    }

    private struct File {
        let url: URL
        let size: Int
        let date: Date
    }

    /// What the names of searches start with. Their files are told apart too, so clearing the
    /// search history can take them all without knowing what was searched for.
    static let searches = "search|"

    private let directory: URL
    private let sizeLimit: Int
    private let lifetime: TimeInterval
    /// Bytes held, once counted; kept up as files come and go.
    private var held: Int?
    /// How many times pages have been taken away. One fetched before that and saved after would
    /// bring back what a sign-out, an edit or Clear had just removed.
    private(set) var removals = 0

    init(directory: URL, sizeLimit: Int = 40 << 20, lifetime: TimeInterval = 30 * 86_400) {
        self.directory = directory
        self.sizeLimit = sizeLimit
        self.lifetime = lifetime
    }

    /// The page saved under `name`; nil when there is none, it is too old to be worth showing, or
    /// it was written by a version of Koda whose pages were different. Files are replaced whole,
    /// so this needs no turn on the actor behind a write.
    nonisolated func load<Page: Codable & Sendable>(_ type: Page.Type, _ name: String, in folder: String) -> (page: Page, date: Date)? {
        guard let data = try? Data(contentsOf: file(name, in: folder)),
              let saved = try? JSONDecoder().decode(Saved<Page>.self, from: data),
              saved.name == name, Date().timeIntervalSince(saved.date) < lifetime else { return nil }
        return (saved.page, saved.date)
    }

    func save<Page: Codable & Sendable>(_ page: Page, _ name: String, in folder: String, date: Date = Date(),
                                        unlessRemovedSince since: Int? = nil) {
        guard since == nil || since == removals,
              let data = try? JSONEncoder().encode(Saved(name: name, date: date, page: page)) else { return }
        let before = size()
        let url = file(name, in: folder)
        let replaced = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard (try? data.write(to: url, options: .atomic)) != nil else { return }
        held = before - replaced + data.count
        if before - replaced + data.count > sizeLimit { trim() }
    }

    /// Forget the page saved under `name`, in every account's folder.
    func remove(_ name: String) {
        removals += 1
        for folder in folders() { try? FileManager.default.removeItem(at: file(name, in: folder.lastPathComponent)) }
        held = nil
    }

    /// Forget every search, in every account's folder.
    func removeSearches() {
        removals += 1
        for file in files() where file.url.lastPathComponent.hasPrefix(Self.searchFile) { try? FileManager.default.removeItem(at: file.url) }
        held = nil
    }

    /// Forget everything in the folders whose names start with `prefix`.
    func remove(foldersStartingWith prefix: String) {
        removals += 1
        for folder in folders() where folder.lastPathComponent.hasPrefix(prefix) { try? FileManager.default.removeItem(at: folder) }
        held = nil
    }

    func removeAll() {
        removals += 1
        try? FileManager.default.removeItem(at: directory)
        held = 0
    }

    func size() -> Int {
        if let held { return held }
        let counted = files().reduce(0) { $0 + $1.size }
        held = counted
        return counted
    }

    /// Drops the pages seen longest ago, to a little under the limit so it isn't done every time.
    private func trim() {
        var total = 0
        for file in files().sorted(by: { $0.date > $1.date }) {
            total += file.size
            if total > sizeLimit * 4 / 5 {
                try? FileManager.default.removeItem(at: file.url)
                total -= file.size
            }
        }
        held = total
    }

    private static let searchFile = "search-"

    private nonisolated func file(_ name: String, in folder: String) -> URL {
        directory.appending(path: folder).appending(path: (name.hasPrefix(Self.searches) ? Self.searchFile : "") + SHA1.hex(name) + ".json")
    }

    private func folders() -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
    }

    private func files() -> [File] {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        return folders().flatMap { folder in
            ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))) ?? []).map { url in
                let values = try? url.resourceValues(forKeys: keys)
                return File(url: url, size: values?.fileSize ?? 0, date: values?.contentModificationDate ?? .distantPast)
            }
        }
    }
}
