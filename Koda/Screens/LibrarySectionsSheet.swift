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

struct LibrarySectionsSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var selected = Set<LibrarySection>()

    var body: some View {
        NavigationStack {
            List(selection: $selected) {
                ForEach(LibrarySection.allCases) { section in
                    Label(section.title, systemImage: section.symbol).tag(section)
                }
            }
            #if os(iOS)
            .environment(\.editMode, .constant(.active))
            #endif
            .navigationTitle("Edit Sections")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { library.setLibrarySections(selected); dismiss() }.bold()
                }
            }
        }
        .onAppear { selected = Set(library.librarySections) }
        .onChange(of: app.roster.activeID) { _, _ in dismiss() }
    }
}
