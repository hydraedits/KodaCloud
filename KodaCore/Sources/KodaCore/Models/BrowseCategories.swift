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

    /// Search's categories as YouTube lists them, for a first visit that has no list yet: its tiles
    /// are there while the real list loads. Without the seasonal ones. [December 2026]
    public static let standard: [Mood] = [
        Mood(title: "New releases", browseId: "FEmusic_new_releases", params: nil),
        Mood(title: "Charts", browseId: "FEmusic_charts", params: "sgYPRkVtdXNpY19leHBsb3Jl"),
    ] + [
        ("Chill", "ggMPOg1uX1JOQWZFeDByc2Jm"),
        ("Commute", "ggMPOg1uX044Z2o5WERLckpU"),
        ("Energize", "ggMPOg1uX2lRZUZiMnNrQnJW"),
        ("Feel good", "ggMPOg1uXzZQbDB5eThLRTQ3"),
        ("Focus", "ggMPOg1uX0NvNGNhWThMYWRh"),
        ("Gaming", "ggMPOg1uX3NmUVV4Vzl3WGQ0"),
        ("Party", "ggMPOg1uX2w1aW1CRDFTSUNo"),
        ("Romance", "ggMPOg1uX1JCQnB2QXVYVEIz"),
        ("Sad", "ggMPOg1uX3NISTh4UmtWcFgz"),
        ("Sleep", "ggMPOg1uX1MxaFQ3Z0JMZkN4"),
        ("Workout", "ggMPOg1uXzIxYkNac21YZ2Z0"),
        ("African", "ggMPOg1uX0UzWGxlRE5jMDVk"),
        ("Arabic", "ggMPOg1uX3VOQWxsblVZTFNE"),
        ("Blues", "ggMPOg1uX2NXUkgxdW0zUHJp"),
        ("Bollywood & Indian", "ggMPOg1uX2hacTRJOU5KcndD"),
        ("Brazilian", "ggMPOg1uX3Vmb2NXbUdLcHNU"),
        ("Christian & gospel", "ggMPOg1uX3E1VnpSRHhLVElG"),
        ("Classical", "ggMPOg1uX1N4VmduTmdUR3dm"),
        ("Country & Americana", "ggMPOg1uX1RXcFlyZEpRb1d3"),
        ("Dance & electronic", "ggMPOg1uX1NPTld3SDN3WGs4"),
        ("Decades", "ggMPOg1uX3NjZllsNGVEMkZo"),
        ("Family", "ggMPOg1uXzMyY3J2SGM0bVh5"),
        ("Folk & acoustic", "ggMPOg1uXzBTRFBmQ3N4b0R6"),
        ("Hip-hop", "ggMPOg1uX01sVVAwVmNXcEIx"),
        ("Indie & alternative", "ggMPOg1uX21NWWpBbU01SDgy"),
        ("J-Pop", "ggMPOg1uXzAwSjVITDBZckJR"),
        ("Jazz", "ggMPOg1uX3lPcDFRaE9wM1BS"),
        ("K-Pop", "ggMPOg1uX0JrbjBDOFFPSzJW"),
        ("Latin", "ggMPOg1uX29wWTRjMHV1dWN5"),
        ("Mandopop & cantopop", "ggMPOg1uX2hXVUQwc0JTNXlE"),
        ("Metal", "ggMPOg1uXzdlSXhKZ0hMV1Z4"),
        ("OPM", "ggMPOg1uX2JScEx5R3J4bmp5"),
        ("Pop", "ggMPOg1uX1BmNzc2V2p0YXJ5"),
        ("R&B & soul", "ggMPOg1uX2JxQ2hxc2J5UFhR"),
        ("Reggae & caribbean", "ggMPOg1uX1JUc2lFcDFuUUth"),
        ("Rock", "ggMPOg1uXzJKTm5jUEZ5Uzlu"),
        ("Songwriters & producers", "ggMPOg1uX0cyenN2blVadXBC"),
        ("Soundtracks & musicals", "ggMPOg1uX2tWZXBsRm05cHNR"),
    ].map { Mood(title: $0.0, browseId: "FEmusic_moods_and_genres_category", params: $0.1) }

    /// Representative artists supply portraits, never album/playlist covers with baked-in text.
    public static func portraitArtist(for title: String) -> String? {
        let artists: [String: String] = [
            "newreleases": "ROSALÍA", "charts": "Bad Bunny", "hits": "Dua Lipa",
            "chill": "Bonobo", "christmas": "Mariah Carey", "holiday": "Mariah Carey",
            "commute": "Nujabes", "energize": "The Prodigy", "feelgood": "Pharrell Williams",
            "focus": "Ólafur Arnalds", "gaming": "Anamanaguchi", "party": "Dua Lipa",
            "romance": "Sade", "sleep": "Brian Eno", "relax": "Tycho", "workout": "Tinashe",
            "fitness": "Tinashe", "pop": "Charli xcx",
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
