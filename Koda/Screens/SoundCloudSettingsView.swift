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
                Button(cloud.connected ? "Reconnect SoundCloud" : "Connect SoundCloud", systemImage: "person.crop.circle.badge.plus") { signingIn = true }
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
                Text("Likes appear in Library alongside your YouTube likes, with a separate SoundCloud Likes list. Refreshes when you open the app or pull to refresh. A public profile can be imported without signing in; account changes require a connection.")
            }
            Section {
                Text("Uses the highest-quality full stream SoundCloud makes available to your session, unless Data Saver is enabled. If a full stream is unavailable, it checks YouTube Music for the same recording. Original artwork and upload details stay attached.")
                Text("Original SoundCloud artwork is requested first, with a 500-pixel fallback. SoundCloud streaming is compressed audio; Go+ access is not unlocked by this app. SoundCloud downloads and radio are not included in this integration.")
            } header: { Text("Playback") }
        }
        .navigationTitle("SoundCloud")
        .sheet(isPresented: $signingIn) {
            let profile = app.roster.activeID
            SoundCloudSignIn(profileID: profile) { token in
                guard profile == app.roster.activeID else { throw CancellationError() }
                try await cloud.connect(token: token)
            }
            .appEnvironment(app)
        }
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
        .refreshable { await app.soundCloud.sync() }
    }
}

/// The person signs in themselves. Only SoundCloud's own session cookie is read on Done.
private struct SoundCloudSignIn: View {
    let profileID: UUID
    let complete: (String) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var webView: WKWebView
    @State private var busy = false
    @State private var message: String?
    init(profileID: UUID, complete: @escaping (String) async throws -> Void) {
        self.profileID = profileID; self.complete = complete
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = WKWebsiteDataStore(forIdentifier: profileID)
        #if os(iOS)
        configuration.defaultWebpagePreferences.preferredContentMode = .desktop
        #endif
        _webView = State(initialValue: WKWebView(frame: .zero, configuration: configuration))
    }
    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let message { Text(message).font(.footnote).padding().frame(maxWidth: .infinity).background(.bar) }
                SoundCloudBrowser(webView: webView)
            }
            .navigationTitle("Sign in to SoundCloud")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(busy ? "Connecting…" : "Done") {
                        busy = true; message = nil
                        webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { cookies in
                            let token = cookies.first { ["soundcloud.com", ".soundcloud.com"].contains($0.domain) && $0.name == "oauth_token" }?.value.removingPercentEncoding
                            Task { @MainActor in
                                defer { busy = false }
                                guard let token, !token.isEmpty else { message = "Finish signing in on SoundCloud, then tap Done."; return }
                                do { try await complete(token); dismiss() }
                                catch { message = "SoundCloud could not confirm the connection. Finish signing in and try again." }
                            }
                        }
                    }
                    .disabled(busy)
                }
            }
            .onAppear { if webView.url == nil { webView.load(URLRequest(url: URL(string: "https://soundcloud.com/signin")!)) } }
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
