import KodaCore
import SwiftUI
import WebKit

struct SoundCloudSettingsView: View {
    @Environment(AppModel.self) private var app
    @State private var signingIn = false
    var body: some View {
        @Bindable var cloud = app.soundCloud
        Form {
            Section {
                if let name = cloud.accountName { LabeledContent("Account", value: name) }
                Button(cloud.needsVerification ? "Verify SoundCloud" : cloud.connected ? "Reconnect SoundCloud" : "Connect SoundCloud", systemImage: "person.crop.circle.badge.plus") {
                    cloud.webSession?.openSignIn()
                    signingIn = true
                }
                if cloud.connected {
                    Button("Disconnect SoundCloud", role: .destructive) {
                        cloud.disconnect()
                        WKWebsiteDataStore(forIdentifier: app.roster.activeID).removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {}
                    }
                }
            } footer: {
                Text("Sign in on SoundCloud's own website. Likes and unlikes on SoundCloud songs sync both ways. YouTube Music keeps its existing account and syncing. Your SoundCloud session stays on this device.")
            }
            Section {
                if !cloud.connected {
                    TextField("https://soundcloud.com/username", text: $cloud.publicURL)
                        #if os(iOS)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        #endif
                }
                Button {
                    Task { await cloud.sync() }
                } label: {
                    HStack {
                        Text(cloud.syncing ? "Syncing Likes…" : "Sync SoundCloud Likes")
                        Spacer()
                        if cloud.syncing { ProgressView() }
                    }
                }
                .disabled(cloud.syncing || (!cloud.connected && cloud.publicURL.isEmpty))
                NavigationLink { SoundCloudLikesView() } label: { Label("SoundCloud Likes", systemImage: "heart.fill") }
                if let date = cloud.lastSync { LabeledContent("Last sync", value: date.formatted(date: .abbreviated, time: .shortened)) }
                if let message = cloud.message { Text(message).font(.footnote).foregroundStyle(.secondary) }
                if cloud.pendingCount > 0 { Text("\(cloud.pendingCount) account changes waiting to send").font(.footnote) }
            } header: { Text("Library") } footer: {
                Text("Likes refresh when you open or return to the app, or open Library or SoundCloud Likes. Automatic checks wait at least 30 seconds between attempts. Pull down in Library or SoundCloud Likes to refresh immediately. A public profile can be imported without signing in; account changes require a connection.")
            }
            Section {
                Text("Uses the highest-quality full stream SoundCloud makes available to your session, unless Data Saver is enabled. If a full stream is unavailable, it checks YouTube Music for the same recording. Original artwork and upload details stay attached.")
                Text("Original SoundCloud artwork is requested first, with a 500-pixel fallback. SoundCloud streaming is compressed audio; Go+ access is not unlocked by this app. SoundCloud downloads and radio are not included in this integration.")
            } header: { Text("Playback") }
        }
        .navigationTitle("SoundCloud")
        .sheet(isPresented: $signingIn) {
            let profile = app.roster.activeID
            SoundCloudSignIn(profileID: profile, existingWebView: cloud.webSession?.webView,
                             title: cloud.needsVerification ? "Verify SoundCloud" : "Sign in to SoundCloud") { token in
                guard profile == app.roster.activeID else { throw CancellationError() }
                try await cloud.connect(token: token)
            }
            .appEnvironment(app)
        }
        .onChange(of: cloud.needsVerification) { _, needed in if needed { signingIn = true } }
        .onAppear { if cloud.needsVerification { signingIn = true } }
    }
}

struct SoundCloudLikesView: View {
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    private var songs: [Song] { library.liked.filter(\.isSoundCloud) }
    var body: some View {
        List {
            if songs.isEmpty {
                ContentUnavailableView("No SoundCloud Likes Yet", systemImage: "heart", description: Text("Connect SoundCloud in Settings, then sync your Likes."))
            } else {
                Section {
                    Button("Play", systemImage: "play.fill") { player.play(songs) }
                    Button("Shuffle", systemImage: "shuffle") { player.play(songs, shuffled: true) }
                }
                ForEach(Array(songs.enumerated()), id: \.element.id) { index, song in
                    SongRow(song: song) { player.play(songs, startAt: index) }
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle("SoundCloud Likes")
        .task { app.soundCloud.syncIfDue() }
        .refreshable { await app.soundCloud.sync() }
    }
}

/// The person signs in themselves; a validated website session closes the sheet automatically.
private struct SoundCloudSignIn: View {
    let profileID: UUID
    let complete: (String) async throws -> Void
    let title: String
    @Environment(\.dismiss) private var dismiss
    @State private var webView: WKWebView
    @State private var busy = false
    @State private var checkingSession = false
    @State private var finished = false
    @State private var attemptedTokens: Set<String> = []
    @State private var manualAttempt = 0
    @State private var message: String?
    init(profileID: UUID, existingWebView: WKWebView? = nil, title: String = "Sign in to SoundCloud", complete: @escaping (String) async throws -> Void) {
        self.profileID = profileID; self.complete = complete; self.title = title
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = WKWebsiteDataStore(forIdentifier: profileID)
        #if os(iOS)
        // Keep SoundCloud's sign-in form within the iPhone's viewport.
        configuration.defaultWebpagePreferences.preferredContentMode = .mobile
        #endif
        _webView = State(initialValue: existingWebView ?? WKWebView(frame: .zero, configuration: configuration))
    }
    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let message { Text(message).font(.footnote).padding().frame(maxWidth: .infinity).background(.bar) }
                SoundCloudBrowser(webView: webView)
            }
            .navigationTitle(title)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if busy {
                        ProgressView().accessibilityLabel("Connecting to SoundCloud")
                    } else if message != nil {
                        Button("Try Again") { manualAttempt += 1 }
                    }
                }
            }
            .onAppear { if webView.url == nil { webView.load(URLRequest(url: URL(string: "https://soundcloud.com/signin")!)) } }
            .task(id: manualAttempt) {
                // Cookie changes can happen without navigation in SoundCloud's mobile app.
                // Keep checking only while this sheet is open; never log or export the token.
                var manual = manualAttempt > 0
                while !Task.isCancelled && !finished {
                    await finishSignIn(manual: manual)
                    manual = false
                    do { try await Task.sleep(for: .seconds(1)) }
                    catch { break }
                }
            }
        }
    }

    @MainActor private func finishSignIn(manual: Bool) async {
        guard !checkingSession, !finished else { return }
        checkingSession = true
        defer { checkingSession = false; busy = false }
        let cookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
        guard !Task.isCancelled else { return }
        guard let host = webView.url?.host, ["soundcloud.com", "m.soundcloud.com", "www.soundcloud.com"].contains(host),
              webView.url?.scheme == "https" else { return }
        let tokens = SoundCloudRules.sessionTokens(from: cookies)
        guard !tokens.isEmpty else {
            if manual { message = "Sign in on SoundCloud. This window closes automatically when your account connects." }
            return
        }
        // A rejected session waits for a new sign-in or an explicit retry, avoiding repeated requests.
        let candidates = tokens.filter { manual || !attemptedTokens.contains($0) }
        guard !candidates.isEmpty else { return }
        busy = true; message = "Connecting to SoundCloud…"
        for token in candidates {
            guard !Task.isCancelled else { return }
            attemptedTokens.insert(token)
            do {
                try await complete(token)
                guard !Task.isCancelled else { return }
                finished = true
                dismiss()
                return
            } catch is CancellationError {
                return
            } catch {
                message = (error as? SoundCloudError)?.localizedDescription
                    ?? "SoundCloud could not confirm the connection. Try again."
            }
        }
    }
}

#if os(iOS)
private struct SoundCloudBrowser: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
#else
private struct SoundCloudBrowser: NSViewRepresentable {
    let webView: WKWebView
    func makeNSView(context: Context) -> WKWebView { webView }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}
#endif
