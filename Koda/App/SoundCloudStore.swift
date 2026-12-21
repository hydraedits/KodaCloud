import Foundation
import KodaCore
import Observation
import Security
import WebKit

private nonisolated struct SoundCloudState: Codable {
    var profile: SoundCloudProfile?
    var publicURL = ""
    var mirror = AccountMirror()
    var lastSync: Date?
}

/// One account per Koda profile. Tokens stay in this device's Keychain, never in backups.
private nonisolated enum SoundCloudKeychain {
    static func query(_ id: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "io.hydraedits.bitcloud.soundcloud",
         kSecAttrAccount as String: id.uuidString, kSecAttrSynchronizable as String: false]
    }
    static func read(_ id: UUID) -> String? {
        var q = query(id); q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
    static func save(_ token: String, _ id: UUID) throws {
        let q = query(id), data = Data(token.utf8)
        let status = SecItemUpdate(q as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw SoundCloudError.secureStorage(status) }
        var add = q; add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let added = SecItemAdd(add as CFDictionary, nil)
        guard added == errSecSuccess else { throw SoundCloudError.secureStorage(added) }
    }
    static func remove(_ id: UUID) { SecItemDelete(query(id) as CFDictionary) }
}

@MainActor @Observable
final class SoundCloudStore {
    private(set) var connected = false
    private(set) var syncing = false
    private(set) var message: String?
    private(set) var notice: String?
    private(set) var accountName: String?
    private(set) var lastSync: Date?
    var publicURL = ""
    var onClientChanged: (() -> Void)?
    private(set) var client = SoundCloudClient() {
        didSet { onClientChanged?() }
    }
    private(set) var webSession: SoundCloudWebSession?
    var needsVerification: Bool { webSession?.needsVerification ?? false }
    // A challenge on a write need not interrupt otherwise authorized incoming Likes.
    var canRefreshLikes: Bool { !needsVerification || webSession?.blockedOperation == .saveLikes }
    private var state = SoundCloudState()
    private var writeFailure: String?
    @ObservationIgnored private var profileID: UUID?
    @ObservationIgnored private var directory: URL?
    @ObservationIgnored private var library: Library?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var writes: Task<Void, Never>?
    @ObservationIgnored private var refresh: Task<Void, Never>?
    @ObservationIgnored private var lastSyncAttempt: Date?

    var pendingCount: Int { state.mirror.pending.count }
    var pendingTrackURL: URL? {
        guard case .liked(let song, _)? = state.mirror.pending.first, song.isSoundCloud else { return nil }
        return SoundCloudRules.verificationTrackURL(song.shareURL)
    }
    var remoteProfile: SoundCloudProfile? { state.profile }
    private var file: URL? { directory?.appending(path: "soundcloud.json") }

    func activate(profile: UUID, directory: URL?, library: Library) {
        guard profileID != profile else { return }
        writes?.cancel(); refresh?.cancel(); generation = UUID(); syncing = false; message = nil; notice = nil; writeFailure = nil
        lastSyncAttempt = nil
        profileID = profile; self.directory = directory; self.library = library
        state = file.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(SoundCloudState.self, from: $0) } ?? SoundCloudState()
        publicURL = state.publicURL; accountName = state.profile?.name; lastSync = state.lastSync
        let token = SoundCloudKeychain.read(profile)
        // A write challenge is not remembered across launches: queued Likes retry on start.
        let session = SoundCloudWebSession(profile: profile)
        webSession = session
        connected = token != nil
        client = makeClient(token: token, profile: profile, stamp: generation, session: session)
        syncIfDue()
    }

    private func makeClient(token: String?, profile: UUID, stamp: UUID, session: SoundCloudWebSession) -> SoundCloudClient {
        SoundCloudClient(token: token,
            accountWrite: { request in try await session.request(request) },
            accountRead: { request in try await session.request(request) },
            sessionRefresh: { [weak self] in
                guard let self else { throw CancellationError() }
                return try await self.refreshSession(profile: profile, stamp: stamp, session: session)
            })
    }

    private func refreshSession(profile: UUID, stamp: UUID, session: SoundCloudWebSession) async throws -> String {
        guard stamp == generation, profile == profileID, connected, let ownerID = state.profile?.id else { throw CancellationError() }
        var attempted = Set([SoundCloudKeychain.read(profile)].compactMap { $0 })
        try await session.reloadForSessionRefresh()
        // Website refresh can finish after navigation. Validate each new cookie once,
        // and never accept a different account for this profile's durable outbox.
        for _ in 0..<20 {
            try Task.checkCancellation()
            guard stamp == generation, profile == profileID else { throw CancellationError() }
            for token in await session.sessionTokens() where attempted.count < 4 && attempted.insert(token).inserted {
                let candidate = SoundCloudClient(token: token,
                    accountRead: { request in try await session.request(request) })
                do {
                    let owner = try await candidate.me()
                    guard owner.id == ownerID else { continue }
                    try Task.checkCancellation()
                    guard stamp == generation, profile == profileID else { throw CancellationError() }
                    try SoundCloudKeychain.save(token, profile)
                    return token
                } catch SoundCloudError.signedOut {
                    continue
                }
            }
            try await Task.sleep(for: .milliseconds(500))
        }
        throw SoundCloudError.signedOut
    }

    private func persist() throws {
        guard let file else { return }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(state).write(to: file, options: .atomic)
    }

    func connect(token: String, checking check: UUID?) async throws {
        guard let id = profileID, let session = webSession, check == session.verificationID else { throw CancellationError() }
        let stamp = generation
        let candidate = SoundCloudClient(token: token, accountRead: { request in
            try await session.request(request, checking: check)
        })
        let captured = state.mirror.pending
        let snapshot: SoundCloudSnapshot?
        let owner: SoundCloudProfile
        if check != nil, session.blockedOperation == .saveLikes {
            guard let expected = state.profile?.id else { throw SoundCloudError.signedOut }
            let incoming = try await candidate.verifyBrowserLikes(expectedOwner: expected)
            snapshot = incoming
            owner = incoming.profile
        } else {
            snapshot = nil
            owner = try await (check == nil ? candidate.me() : candidate.verifyBrowserAccount())
        }
        try Task.checkCancellation()
        guard stamp == generation, id == profileID, session === webSession else { throw CancellationError() }
        try session.confirm(check, owner: owner.id, expected: connected || pendingCount > 0 ? state.profile?.id : nil) {
            try SoundCloudKeychain.save(token, id)
        }
        // Never replay another SoundCloud account's offline likes against this one.
        if state.profile?.id != owner.id { state.mirror = AccountMirror(); writeFailure = nil }
        snapshot?.confirmPendingLikes(in: &state.mirror, captured: captured)
        state.profile = owner; state.publicURL = owner.url.absoluteString
        publicURL = state.publicURL; accountName = owner.name; connected = true
        client = makeClient(token: token, profile: id, stamp: stamp, session: session)
        try persist()
        if snapshot != nil {
            // A successful /me does not prove permission to save Likes. Wait for the
            // actual queue before dismissing, and stop on the first refusal.
            await scheduleWrites().value
            try Task.checkCancellation()
            guard stamp == generation, session === webSession else { throw CancellationError() }
            if needsVerification { throw SoundCloudError.verificationRequired }
            guard pendingCount == 0 else { throw SoundCloudError.network }
            message = nil
            return
        }
        // Account validation completes sign-in; importing a large library continues after dismissal.
        refresh?.cancel()
        refresh = Task { [weak self] in await self?.sync() }
    }

    func disconnect() {
        guard let id = profileID else { return }
        writes?.cancel(); refresh?.cancel(); generation = UUID(); syncing = false; writeFailure = nil
        SoundCloudKeychain.remove(id)
        webSession = SoundCloudWebSession(profile: id)
        client = SoundCloudClient(); connected = false
        message = "Disconnected. Saved songs remain on this device."
        notice = nil
    }

    func forget(_ id: UUID) { SoundCloudKeychain.remove(id) }

    func changed(_ change: LibraryChange) {
        guard case .liked(let song, _) = change, song.isSoundCloud else { return }
        guard connected, state.profile != nil else {
            message = "Saved on this device. Connect SoundCloud to send likes and unlikes to your account."
            return
        }
        state.mirror.queue(change)
        do { try persist() } catch { message = "The account change could not be saved. Please try again."; return }
        resumeBlockedWrites()
        if !needsVerification { _ = scheduleWrites() }
    }

    /// Manual sync and edits share the same chain, so a sync cannot replay a request
    /// while an edit is already sending it.
    private func scheduleWrites() -> Task<Void, Never> {
        let stamp = generation, previous = writes
        let work = Task { [weak self] in
            await previous?.value
            guard let self, stamp == self.generation, !Task.isCancelled else { return }
            await self.flush(stamp)
        }
        writes = work
        return work
    }

    private func flush(_ stamp: UUID) async {
        guard connected, !needsVerification, let owner = state.profile else { return }
        let client = client
        for change in state.mirror.pending {
            guard stamp == generation, !Task.isCancelled, !needsVerification, case .liked(let song, let on) = change, let trackID = song.soundCloudID else { return }
            do {
                guard state.mirror.pending.contains(change) else { continue }
                try await client.setLiked(trackID: trackID, userID: owner.id, liked: on)
                guard stamp == generation else { return }
                state.mirror.sent(change)
                try persist()
            } catch {
                if stamp == generation, !Task.isCancelled {
                    let reason = (error as? SoundCloudError)?.localizedDescription ?? "SoundCloud could not be reached. Please try again."
                    writeFailure = reason
                    message = "\(reason) Your account changes are saved here and will retry on the next sync."
                }
                return
            }
        }
        if stamp == generation, state.mirror.pending.isEmpty { writeFailure = nil }
    }

    // The owner wants Likes to send on their own, as they did before #94. After SoundCloud
    // challenges a write, the next Like, sync or return to the app tries the queue again,
    // at most once a minute. Verifying in Settings stays available but is never required.
    private static let writeRetryWait: TimeInterval = 60
    private static let soundCloudSettleTime: TimeInterval = 120
    private func resumeBlockedWrites() { _ = webSession?.resumeWritesIfDue(after: Self.writeRetryWait) }

    func syncIfDue() {
        // Returning to the app or opening Likes checks for changes. A brief cooldown
        // also bounds retries after a failure; pulling to refresh bypasses it.
        guard !syncing, canRefreshLikes, connected || !state.publicURL.isEmpty,
              lastSyncAttempt.map({ Date().timeIntervalSince($0) >= 30 }) ?? true else { return }
        refresh = Task { [weak self] in await self?.sync() }
    }

    func sync() async {
        resumeBlockedWrites()
        guard !Task.isCancelled, !syncing, canRefreshLikes, let library else { return }
        lastSyncAttempt = Date()
        syncing = true; message = nil; notice = nil
        let stamp = generation, client = client, wasConnected = connected
        defer { if stamp == generation { syncing = false } }
        do {
            if !wasConnected { state.publicURL = try SoundCloudRules.profileURL(publicURL).absoluteString; try persist() }
            await scheduleWrites().value
            guard stamp == generation, !Task.isCancelled, canRefreshLikes else { return }
            let captured = state.mirror.pending
            let snapshot = try await client.likes(publicProfile: wasConnected ? nil : state.publicURL)
            guard stamp == generation, !Task.isCancelled else { return }
            if let previous = state.profile, previous.id != snapshot.profile.id {
                if wasConnected { throw SoundCloudError.signedOut }
                state.mirror = AccountMirror()
            } else if wasConnected {
                snapshot.confirmPendingLikes(in: &state.mirror, captured: captured)
            }
            // SoundCloud's Likes list doesn't lag a write the way YouTube's does, and the owner
            // wants an unlike made on SoundCloud to leave Koda at the next sync. So a sent Like
            // still missing after two minutes was unliked there. SoundCloud also leaves out some
            // uploads it can't serve, so a Like of one of those leaves Koda too (#94).
            library.reconcile(with: AccountLibrary(liked: snapshot.songs), mirror: &state.mirror,
                              settleTime: Self.soundCloudSettleTime)
            if state.mirror.pending.isEmpty { writeFailure = nil }
            library.flush(force: true)
            state.profile = snapshot.profile; state.lastSync = Date(); try persist()
            accountName = snapshot.profile.name; lastSync = state.lastSync
            notice = nil
            if let reported = snapshot.profile.reportedLikes, reported != snapshot.songs.count {
                notice = "SoundCloud reports \(reported) Likes; \(snapshot.songs.count) are available."
            }
            message = pendingCount > 0 ? writeFailure : nil
        } catch is CancellationError {
        } catch let error as SoundCloudError {
            if stamp == generation { message = error.localizedDescription }
        } catch {
            if stamp == generation { message = "SoundCloud sync could not finish. Your previous Likes remain saved. Try again." }
        }
    }
}
