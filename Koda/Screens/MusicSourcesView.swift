import KodaCore
import SwiftUI

/// Both music connections belong to the active Koda profile.
struct MusicSourcesView: View {
    var profileID: UUID?
    @Environment(AppModel.self) private var app
    @State private var usingProfile = false

    var body: some View {
        Form {
            if let profileID, profileID != app.roster.activeID, !usingProfile {
                Section {
                    Button("Use This Profile") { app.switchProfile(to: profileID); usingProfile = true }
                } footer: { Text("Switch to this profile to manage its music connections.") }
            } else {
                Section {
                    LabeledContent("Profile", value: app.roster.active.displayName)
                    NavigationLink { YouTubeMusicSettingsView() } label: {
                        LabeledContent { Text(app.roster.active.handle ?? (app.roster.active.isSignedIn ? "Connected" : "Not connected")) }
                        label: { Label("YouTube Music", systemImage: "play.rectangle.fill").foregroundStyle(.primary) }
                    }
                    NavigationLink { SoundCloudSettingsView() } label: {
                        LabeledContent { Text(app.soundCloud.accountName ?? "Not connected") }
                        label: { Label("SoundCloud", systemImage: "cloud.fill").foregroundStyle(.primary) }
                    }
                } footer: { Text("Connections, libraries and changes waiting to sync stay with this profile.") }
            }
        }
        .navigationTitle("Music Sources")
        .onAppear { if profileID == nil || profileID == app.roster.activeID { usingProfile = true } }
    }
}

struct YouTubeMusicSettingsView: View {
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    @State private var choosing = false
    @State private var signingOut = false
    @State private var channelsProfile: KodaProfile?
    @State private var hasMultipleChannels = false
    private var profile: KodaProfile { app.roster.active }

    var body: some View {
        Form {
            Section {
                if profile.isSignedIn {
                    if channelsProfile == profile, hasMultipleChannels, !profile.isExpired {
                        Button { choosing = true } label: {
                            LabeledContent("Channel", value: profile.handle ?? profile.displayName)
                        }
                        .accessibilityHint("Choose a YouTube channel")
                    } else {
                        LabeledContent("Channel", value: profile.handle ?? profile.displayName)
                    }
                    if profile.isExpired {
                        NavigationLink("Sign In Again") { YouTubeSignInView(into: profile.id) }
                    }
                    Button("Sign Out…", role: .destructive) { signingOut = true }
                } else {
                    NavigationLink("Connect YouTube Music") { YouTubeSignInView(into: profile.id) }
                }
            } footer: {
                Text("Likes and playlists belong to this channel. Each YouTube channel keeps its own Koda profile, so switching leaves the previous library and pending changes intact.")
            }
            if profile.isSignedIn {
                Section("Library") {
                    Button { app.syncAccount(force: true) } label: {
                        HStack { Text(app.isSyncingAccount ? "Syncing…" : "Sync Library Now"); Spacer(); if app.isSyncingAccount { ProgressView() } }
                    }.disabled(app.isSyncingAccount || profile.isExpired)
                    LabeledContent("YouTube Likes", value: "\(library.liked.filter { !$0.isSoundCloud }.count)")
                    NavigationLink { YouTubeAccountPlaylistsView() } label: {
                        LabeledContent("YouTube Playlists", value: "\(app.youtubePlaylists.count)")
                    }
                    if let count = app.pendingAccountChanges[profile.id], count > 0 {
                        Text("\(count) account change\(count == 1 ? "" : "s") waiting to sync").font(.footnote).foregroundStyle(.secondary)
                    }
                    if app.isSyncingAccount {
                        Text("Refreshing your YouTube Music library…").font(.footnote).foregroundStyle(.secondary)
                    } else if let message = app.accountSyncMessages[profile.id] {
                        Text(message).font(.footnote).foregroundStyle(.secondary)
                    } else if profile.isExpired {
                        Text("Sign in again to sync your library.").font(.footnote).foregroundStyle(.secondary)
                    } else if let date = app.accountLastSyncedAt[profile.id] {
                        MusicSyncConfirmation(date: date)
                    } else {
                        Text("No successful sync yet.").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Section {
                    Toggle("Add Plays to YouTube History", isOn: Binding(get: { profile.sendsPlaysToYouTube },
                        set: { on in app.roster.update(profile.id) { $0.sendsPlaysToYouTube = on } }))
                } footer: { Text("Songs played for 15 seconds appear in this channel's YouTube history. Nothing is sent while Koda's listening history is off.") }
            }
        }
        .navigationTitle("YouTube Music")
        .task(id: profile) {
            let current = profile
            channelsProfile = nil
            hasMultipleChannels = false
            guard current.isSignedIn, !current.isExpired else { return }
            do {
                let accounts = try await app.prepareYouTubeAccounts(for: current.id)
                guard !Task.isCancelled, profile == current else { return }
                hasMultipleChannels = accounts.choices.filter { !$0.isDisabled }.count > 1
                channelsProfile = current
            } catch { /* Keep the channel informational when its alternatives cannot be loaded. */ }
        }
        .sheet(isPresented: $choosing) { YouTubeAccountPicker(profileID: profile.id).appEnvironment(app) }
        .confirmationDialog("Sign out of YouTube Music?", isPresented: $signingOut, titleVisibility: .visible) {
            Button("Sign Out", role: .destructive) { app.signOut(profile.id) }
        } message: { Text("This profile stays on your device with its library and history.") }
        .onChange(of: app.roster.activeID) { _, _ in signingOut = false; choosing = false }
    }
}

struct MusicSyncConfirmation: View {
    let date: Date
    var body: some View {
        Label("Synced successfully · \(date.formatted(date: .omitted, time: .shortened)) · \(date.formatted(date: .abbreviated, time: .omitted))", systemImage: "checkmark.circle.fill")
            .font(.footnote).foregroundStyle(.secondary)
    }
}

struct YouTubeAccountPicker: View {
    let profileID: UUID
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var prepared: PreparedYouTubeSignIn?
    @State private var message: String?
    @State private var connecting = false
    @State private var attempt = 0

    var body: some View {
        NavigationStack {
            Group {
                if let prepared {
                    YouTubeAccountChoiceList(choices: prepared.choices, selected: app.roster.profile(profileID)?.youtubeAccount,
                        connecting: connecting, message: message) { choice in
                        connecting = true; message = nil
                        Task {
                            do { try await app.completeSignIn(prepared, choice: choice, into: profileID); dismiss() }
                            catch { message = "YouTube did not confirm this channel. Your current connection is unchanged." }
                            connecting = false
                        }
                    }
                } else if let message {
                    ContentUnavailableView {
                        Label("Couldn't Load Accounts", systemImage: "person.crop.circle.badge.exclamationmark")
                    } description: { Text(message) } actions: { Button("Try Again") { attempt += 1 } }
                } else {
                    ProgressView("Loading your YouTube channels…")
                }
            }
            .navigationTitle("Choose Account")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(connecting) } }
            .task(id: attempt) {
                message = nil
                do { prepared = try await app.prepareYouTubeAccounts(for: profileID) }
                catch { if !Task.isCancelled { message = "Sign in to YouTube Music again to load your accounts and channels." } }
            }
        }
        .interactiveDismissDisabled(connecting)
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 420)
        #endif
    }
}

struct YouTubeAccountChoiceList: View {
    let choices: [YouTubeAccountChoice]
    let selected: YouTubeAccountSelection?
    let connecting: Bool
    let message: String?
    let choose: (YouTubeAccountChoice) -> Void
    private var groups: [String] { choices.reduce(into: []) { if !$0.contains($1.googleAccount ?? "Google Account") { $0.append($1.googleAccount ?? "Google Account") } } }

    var body: some View {
        List {
            ForEach(groups, id: \.self) { group in
                Section(group) {
                    ForEach(choices.filter { ($0.googleAccount ?? "Google Account") == group }) { choice in
                        Button { choose(choice) } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(choice.name).foregroundStyle(.primary)
                                    if let handle = choice.handle { Text(handle).font(.subheadline).foregroundStyle(.secondary) }
                                    if choice.isDisabled { Text("Unavailable").font(.footnote).foregroundStyle(.secondary) }
                                }
                                Spacer()
                                if choice.selection == selected || (selected == nil && choice.isSelected) { Image(systemName: "checkmark").accessibilityLabel("Current channel") }
                            }
                        }.disabled(connecting || choice.isDisabled)
                    }
                }
            }
            Section {
                if connecting { ProgressView("Connecting…") }
                if let message { Text(message).foregroundStyle(.secondary) }
            } footer: { Text("Each channel keeps a separate library and sync queue. Cancel to keep the current connection.") }
        }
    }
}

struct YouTubeAccountPlaylistsView: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        List {
            if app.youtubePlaylists.isEmpty {
                if app.isSyncingAccount { ProgressView("Loading playlists…") }
                else {
                    ContentUnavailableView("No YouTube Playlists", systemImage: "music.note.list",
                        description: Text(app.accountSyncMessages[app.roster.activeID] ?? "No playlists were returned for this channel. Choose another channel in Music Sources, or pull down to refresh."))
                }
            } else {
                ForEach(app.youtubePlaylists) { playlist in
                    NavigationLink { PlaylistView(summary: playlist).routeDestinations() } label: { Text(playlist.title) }
                }
                if let message = app.accountSyncMessages[app.roster.activeID] { Text(message).font(.footnote).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle("YouTube Playlists")
        .task(id: app.roster.activeID) { await app.refreshAccount() }
        .refreshable { await app.refreshAccount() }
    }
}

struct MacMusicSourcesPane: View {
    @Environment(AppModel.self) private var app
    @State private var youtube = false
    @State private var soundcloud = false
    var body: some View {
        MacSettingsGroup(title: "Music Sources", footer: "Connections belong to the active profile: \(app.roster.active.displayName).") {
            MacSettingsRow(title: "YouTube Music", detail: app.roster.active.handle ?? (app.roster.active.isSignedIn ? "Connected" : "Not connected")) {
                Button("Manage…") { youtube = true }
            }
            MacSettingsRow(title: "SoundCloud", detail: app.soundCloud.accountName ?? "Not connected") {
                Button("Manage…") { soundcloud = true }
            }
        }
        .sheet(isPresented: $youtube) { NavigationStack { YouTubeMusicSettingsView().toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { youtube = false } } } }.frame(minWidth: 520, minHeight: 560).appEnvironment(app) }
        .sheet(isPresented: $soundcloud) { NavigationStack { SoundCloudSettingsView().toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { soundcloud = false } } } }.frame(minWidth: 520, minHeight: 560).appEnvironment(app) }
    }
}
