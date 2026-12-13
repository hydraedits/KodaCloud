import Testing
@testable import KodaCore

@Suite struct BrowseCategoriesTests {
    @Test func navigationHubsAndUnsupportedPodcastLinksDoNotBecomeMusicCards() {
        let moods = [Mood(title: "Moods & genres", browseId: "hub", params: nil),
                     Mood(title: "Podcasts", browseId: "podcasts", params: nil),
                     Mood(title: "Home", browseId: "FEmusic_home", params: nil),
                     Mood(title: "Chill", browseId: "FEmusic_moods_and_genres", params: "chill")]
        #expect(BrowseCategories.visible(moods).map(\.title) == ["Chill"])
    }
    @Test func childNavigationExcludesItselfAndDuplicateDestinations() {
        let parent = Mood(title: "Chill", browseId: "genre", params: "chill")
        let child = Mood(title: "Ambient", browseId: "genre", params: "ambient")
        #expect(BrowseCategories.visible([parent, child, child], excluding: parent.id) == [child])
    }
    @Test func portraitSeedsMatchCategoryMeaningInsteadOfPlaylistSearch() {
        #expect(BrowseCategories.portraitArtist(for: "Hip-Hop") == "Kendrick Lamar")
        #expect(BrowseCategories.portraitArtist(for: "ＦＯＣＵＳ") == "Ólafur Arnalds")
        #expect(BrowseCategories.portraitArtist(for: "Unknown category") == nil)
    }
    @Test func everyCurrentMusicCategoryHasRelevantPortraitArt() {
        let categories = ["New releases", "Charts", "Chill", "Christmas", "Commute", "Energize", "Feel good", "Focus", "Gaming", "Hanukkah", "Party", "Romance", "Sad", "Sleep", "Workout", "African", "Arabic", "Blues", "Bollywood & Indian", "Brazilian", "Christian & gospel", "Classical", "Country & Americana", "Dance & electronic", "Decades", "Family", "Folk & acoustic", "Hip-hop", "Indie & alternative", "J-Pop", "Jazz", "K-Pop", "Latin", "Mandopop & cantopop", "Metal", "OPM", "Pop", "R&B & soul", "Reggae & caribbean", "Rock", "Songwriters & producers", "Soundtracks & musicals"]
        for category in categories { #expect(BrowseCategories.portraitArtist(for: category) != nil) }
    }

}
