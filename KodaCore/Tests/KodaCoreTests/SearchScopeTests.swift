import Testing
@testable import KodaCore

@Suite struct SearchScopeTests {
    @Test func allSourcesIncludesSoundCloudOnlyForSongCategories() {
        for filter in SearchFilter.allCases {
            let request = MusicSearchRequest(query: "Fixture", scope: .catalog, filter: filter)
            #expect(request.searchesYouTube)
            #expect(request.searchesSoundCloud == (filter == .all || filter == .songs))
            #expect(request.filter == filter)
        }
    }

    @Test func soundCloudNormalizesUnsupportedCategoriesToSongs() {
        for filter in SearchFilter.allCases {
            let request = MusicSearchRequest(query: "Fixture", scope: .soundcloud, filter: filter)
            #expect(request.filter == .songs)
            #expect(request.searchesSoundCloud)
            #expect(!request.searchesYouTube)
        }
        #expect(SearchScope.soundcloud.filters == [.songs])
    }

    @Test func youtubeRetainsEveryCategoryAndDoesNotSearchSoundCloud() {
        for filter in SearchFilter.allCases {
            let request = MusicSearchRequest(query: "Fixture", scope: .youtube, filter: filter)
            #expect(request.filter == filter)
            #expect(request.searchesYouTube)
            #expect(!request.searchesSoundCloud)
        }
    }

    @Test func libraryAndEmptyQueriesNeverMakeProviderRequests() {
        for scope in SearchScope.allCases {
            let empty = MusicSearchRequest(query: " \n ", scope: scope, filter: .all)
            #expect(!empty.searchesYouTube && !empty.searchesSoundCloud)
        }
        let local = MusicSearchRequest(query: "Fixture", scope: .library, filter: .albums)
        #expect(!local.searchesYouTube && !local.searchesSoundCloud)
        #expect(SearchScope.library.filters.isEmpty)
        #expect(MusicSearchRequest(query: " Fixture \n", scope: .youtube, filter: .all).query == "Fixture")
    }
}
