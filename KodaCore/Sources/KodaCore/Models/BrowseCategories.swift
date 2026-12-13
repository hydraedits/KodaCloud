import Foundation

/// Music destinations shown by Search, excluding navigation hubs and unsupported podcasts.
public enum BrowseCategories {
    public static func visible(_ moods: [Mood], excluding parentID: String? = nil) -> [Mood] {
        var seen = Set<String>()
        return moods.filter { mood in
            let title = key(mood.title)
            guard !title.isEmpty, mood.id != parentID, seen.insert(mood.id).inserted else { return false }
            if ["moodsgenres", "moodsandgenres", "podcasts", "podcast"].contains(title) { return false }
            if ["FEmusic_home", "FEmusic_podcasts"].contains(mood.browseId) { return false }
            return mood.browseId != "FEmusic_moods_and_genres" || mood.params != nil
        }
    }

    /// Representative artists supply portraits, never album/playlist covers with baked-in text.
    public static func portraitArtist(for title: String) -> String? {
        let artists: [String: String] = [
            "newreleases": "ROSALÍA", "charts": "Bad Bunny", "hits": "Dua Lipa",
            "chill": "Bonobo", "christmas": "Mariah Carey", "holiday": "Mariah Carey",
            "commute": "Nujabes", "energize": "The Prodigy", "feelgood": "Pharrell Williams",
            "focus": "Ólafur Arnalds", "gaming": "Anamanaguchi", "party": "Dua Lipa",
            "romance": "Sade", "sleep": "Brian Eno", "relax": "Tycho", "workout": "Skrillex",
            "fitness": "Skrillex", "pop": "Charli xcx",
            "hanukkah": "Matisyahu", "sad": "Phoebe Bridgers", "arabic": "Fairuz",
            "bollywoodindian": "Arijit Singh", "brazilian": "Anitta", "christiangospel": "Kirk Franklin",
            "countryamericana": "Kacey Musgraves", "family": "Jack Johnson", "folkacoustic": "Fleet Foxes",
            "indiealternative": "Clairo", "mandopopcantopop": "Jay Chou", "opm": "Ben&Ben",
            "reggaecaribbean": "Bob Marley", "songwritersproducers": "FINNEAS", "soundtracksmusicals": "Joe Hisaishi", "hiphop": "Kendrick Lamar",
            "hiphoprap": "Kendrick Lamar", "rock": "Paramore", "rb": "SZA", "rbsoul": "SZA",
            "electronic": "Aphex Twin", "dance": "Disclosure", "danceelectronic": "Disclosure",
            "indie": "Clairo", "alternative": "Radiohead", "alternativeindie": "Radiohead",
            "jazz": "Miles Davis", "classical": "Yuja Wang", "country": "Kacey Musgraves",
            "latin": "Bad Bunny", "reggaeton": "Bad Bunny", "kpop": "aespa", "jpop": "YOASOBI",
            "metal": "Deftones", "blues": "B.B. King", "reggae": "Bob Marley",
            "soul": "Erykah Badu", "funk": "Prince", "soulfunk": "Prince",
            "afrobeats": "Burna Boy", "african": "Burna Boy", "folk": "Fleet Foxes",
            "acoustic": "Adrianne Lenker", "soundtracks": "Joe Hisaishi", "anime": "YOASOBI",
            "decades": "David Bowie", "1980s": "Prince", "1990s": "Nirvana", "2000s": "Beyoncé",
            "2010s": "The Weeknd", "2020s": "Dua Lipa", "families": "Jack Johnson"
        ]
        return artists[key(title)]
    }

    private static func key(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .filter { $0.isLetter || $0.isNumber }
    }
}
