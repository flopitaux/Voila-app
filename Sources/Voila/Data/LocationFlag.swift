import Foundation

/// The country of a meeting's location, read from its text ("12 rue de la Paix, Paris, France",
/// "Mountain View, CA 94043", "London – Room Thames"), to show its flag. Nothing is looked up
/// online: it knows the countries' names in a few languages, the US states and the big cities,
/// and stays silent when none of them appears.
enum LocationFlag {
    /// "🇫🇷" for "FR".
    static func flag(country: String) -> String? {
        let scalars = country.uppercased().unicodeScalars.compactMap { UnicodeScalar(0x1F1E6 + Int($0.value) - 65) }
        return country.count == 2 && scalars.count == 2 ? String(String.UnicodeScalarView(scalars)) : nil
    }

    /// The flag for a location, nil when no country can be read from it.
    @MainActor static func flag(for location: String) -> String? {
        if let known = cache[location] { return known }
        let found = country(of: location).flatMap(flag(country:))
        cache[location] = .some(found)
        return found
    }
    @MainActor private static var cache: [String: String?] = [:]

    /// "FR", "US"… The last place named in the text wins ("Paris, Texas, USA" is in the US),
    /// and a longer name beats one inside it ("New Jersey" is not Jersey).
    static func country(of location: String) -> String? {
        let text = " " + normalized(location) + " "
        guard text.count > 2 else { return nil }
        var matches: [(range: Range<String.Index>, country: String, weight: Int)] = []
        for (name, entry) in names {
            var from = text.startIndex
            while let range = text.range(of: name, range: from..<text.endIndex) {
                from = range.upperBound
                let before = text[text.index(before: range.lowerBound)], after = text[range.upperBound]
                if !before.isLetter, !before.isNumber, !after.isLetter, !after.isNumber {
                    matches.append((range, entry.country, entry.weight))
                }
            }
        }
        // "CA 94043": a state's two letters count only in front of a ZIP code.
        if let zip = text.range(of: #" [a-z]{2} \d{5}(-\d{4})?[ ,]"#, options: .regularExpression) {
            let code = text[zip].dropFirst().prefix(2).uppercased()
            if stateCodes.contains(code) { matches.append((zip, "US", 3)) }
        }
        // Drop a name that sits inside a longer one.
        let kept = matches.filter { one in
            !matches.contains { $0.range != one.range && $0.range.lowerBound <= one.range.lowerBound
                && $0.range.upperBound >= one.range.upperBound }
        }
        // Countries and states say more than a city (a room can be called "Tokyo"); then the last one.
        return kept.max {
            ($0.weight, $0.range.lowerBound) < ($1.weight, $1.range.lowerBound)
        }?.country
    }

    /// The time zone of someone in `country`, at `place` when the country has several
    /// ("Mountain View, CA", "Sydney"). Nil when the place doesn't settle which one.
    static func timeZone(country: String, place: String?) -> TimeZone? {
        let zones = SecondTimeZone.countries.filter { $0.value == country }.map(\.key)
        if zones.count == 1 { return TimeZone(identifier: zones[0]) }
        if let single = ["IN": "Asia/Kolkata", "GB": "Europe/London", "DE": "Europe/Berlin", "FR": "Europe/Paris",
                         "ES": "Europe/Madrid", "CN": "Asia/Shanghai", "NZ": "Pacific/Auckland",
                         "PT": "Europe/Lisbon", "AR": "America/Argentina/Buenos_Aires"][country] {
            return TimeZone(identifier: single)
        }
        guard let place else { return nil }
        let text = " " + normalized(place).replacingOccurrences(of: ",", with: " ") + " "
        func names(_ word: String) -> Bool { text.contains(" " + normalized(word) + " ") }
        // A city that has its own zone ("Chicago", "Sydney"), then the cities and states known here.
        if let zone = zones.first(where: { names(SecondTimeZone.city(of: $0)) }) { return TimeZone(identifier: zone) }
        if let zone = cityZones.first(where: { $0.value.country == country && names($0.key) })?.value.zone {
            return TimeZone(identifier: zone)
        }
        if country == "US" {
            let upper = " " + place.replacingOccurrences(of: ",", with: " ") + " "
            for (zone, states) in stateZones where states.contains(where: { upper.contains(" \($0) ") || names($0) }) {
                return TimeZone(identifier: zone)
            }
        }
        return nil
    }

    private static let cityZones: [String: (country: String, zone: String)] = {
        var all: [String: (country: String, zone: String)] = [:]
        for (zone, country, cities) in [
            ("America/Los_Angeles", "US", ["San Francisco", "Mountain View", "Palo Alto", "San Jose", "Sunnyvale", "Santa Clara",
                                           "Menlo Park", "Redwood City", "Cupertino", "Oakland", "San Diego", "Seattle",
                                           "Bellevue", "Portland", "Las Vegas", "Bay Area", "SF", "MTV"]),
            ("America/Denver", "US", ["Salt Lake City", "Boulder"]),
            ("America/Chicago", "US", ["Austin", "Dallas", "Houston", "Minneapolis", "Nashville"]),
            ("America/New_York", "US", ["Boston", "Atlanta", "Miami", "Philadelphia", "Raleigh", "NYC", "Manhattan",
                                        "Brooklyn", "Washington DC"]),
            ("America/Toronto", "CA", ["Montreal", "Ottawa"]), ("America/Edmonton", "CA", ["Calgary"]),
            ("Australia/Sydney", "AU", ["Canberra"]), ("America/Sao_Paulo", "BR", ["Rio de Janeiro", "São Paulo"]),
            ("America/Mexico_City", "MX", ["Guadalajara"]),
        ] { for city in cities { all[city] = (country, zone) } }
        return all
    }()

    /// The zone most of each state keeps: its two letters ("CA") and its name.
    private static let stateZones: [String: [String]] = [
        "America/Los_Angeles": ["CA", "WA", "OR", "NV", "California", "Washington", "Oregon", "Nevada"],
        "America/Denver": ["CO", "UT", "MT", "WY", "NM", "ID", "Colorado", "Utah", "Montana", "Wyoming", "New Mexico", "Idaho"],
        "America/Phoenix": ["AZ", "Arizona"],
        "America/Chicago": ["TX", "IL", "MN", "WI", "MO", "TN", "LA", "OK", "KS", "NE", "IA", "AR", "MS", "AL", "ND", "SD",
                            "Texas", "Illinois", "Minnesota", "Wisconsin", "Missouri", "Tennessee", "Louisiana", "Oklahoma",
                            "Kansas", "Nebraska", "Iowa", "Arkansas", "Mississippi", "Alabama"],
        "America/New_York": ["NY", "MA", "NJ", "PA", "FL", "GA", "NC", "SC", "VA", "MD", "DC", "OH", "MI", "CT", "NH", "VT",
                             "ME", "RI", "DE", "WV", "KY", "IN", "New York", "Massachusetts", "New Jersey", "Pennsylvania",
                             "Florida", "Georgia", "North Carolina", "South Carolina", "Virginia", "Maryland", "Ohio",
                             "Michigan", "Connecticut"],
        "Pacific/Honolulu": ["HI", "Hawaii"], "America/Anchorage": ["AK", "Alaska"],
    ]

    private static func normalized(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
            .replacingOccurrences(of: ".", with: "")
    }

    /// Every name the text is searched for, with its country. Weight 2: a country or a US state;
    /// 1: a city.
    private static let names: [String: (country: String, weight: Int)] = {
        var all: [String: (country: String, weight: Int)] = [:]
        for (city, country) in cities { all[normalized(city)] = (country, 1) }
        // Names that are far more often something else than the country.
        let skipped: Set<String> = ["jersey", "georgia", "chad", "niger", "guinea", "turkey", "reunion", "man", "male"]
        let languages = ["en", "fr", "de", "es", "it", "pt", "nl", Locale.current.identifier]
        for region in Locale.Region.isoRegions where region.identifier.count == 2 {
            for language in languages {
                guard let name = Locale(identifier: language).localizedString(forRegionCode: region.identifier) else { continue }
                let key = normalized(name)
                if key.count > 3, !skipped.contains(key) { all[key] = (region.identifier, 2) }
            }
        }
        for state in states { all[normalized(state)] = ("US", 2) }
        for (name, country) in ["usa": "US", "us": "US", "united states of america": "US", "uk": "GB", "england": "GB",
                                "scotland": "GB", "wales": "GB", "great britain": "GB", "uae": "AE", "holland": "NL",
                                "south korea": "KR", "korea": "KR", "russia": "RU", "czech republic": "CZ",
                                "turkiye": "TR", "deutschland": "DE", "espana": "ES", "italia": "IT", "brasil": "BR",
                                "nederland": "NL", "schweiz": "CH", "suisse": "CH", "osterreich": "AT", "belgie": "BE",
                                "sverige": "SE", "norge": "NO", "danmark": "DK", "suomi": "FI", "polska": "PL",
                                "bharat": "IN", "nippon": "JP"] {
            all[name] = (country, 2)
        }
        return all
    }()

    private static let stateCodes: Set<String> = [
        "AL", "AK", "AZ", "AR", "CA", "CO", "CT", "DE", "FL", "GA", "HI", "ID", "IL", "IN", "IA", "KS", "KY", "LA", "ME",
        "MD", "MA", "MI", "MN", "MS", "MO", "MT", "NE", "NV", "NH", "NJ", "NM", "NY", "NC", "ND", "OH", "OK", "OR", "PA",
        "RI", "SC", "SD", "TN", "TX", "UT", "VT", "VA", "WA", "WV", "WI", "WY", "DC",
    ]

    private static let states = [
        "Alabama", "Alaska", "Arizona", "Arkansas", "California", "Colorado", "Connecticut", "Delaware", "Florida",
        "Hawaii", "Idaho", "Illinois", "Indiana", "Iowa", "Kansas", "Kentucky", "Louisiana", "Maine", "Maryland",
        "Massachusetts", "Michigan", "Minnesota", "Mississippi", "Missouri", "Montana", "Nebraska", "Nevada",
        "New Hampshire", "New Jersey", "New Mexico", "New York", "North Carolina", "North Dakota", "Ohio", "Oklahoma",
        "Oregon", "Pennsylvania", "Rhode Island", "South Carolina", "South Dakota", "Tennessee", "Texas", "Utah",
        "Vermont", "Virginia", "Washington", "West Virginia", "Wisconsin", "Wyoming",
    ]

    private static let cities: [String: String] = [
        "San Francisco": "US", "Mountain View": "US", "Palo Alto": "US", "San Jose": "US", "Sunnyvale": "US",
        "Santa Clara": "US", "Menlo Park": "US", "Redwood City": "US", "Cupertino": "US", "Oakland": "US",
        "Los Angeles": "US", "San Diego": "US", "Seattle": "US", "Bellevue": "US", "Portland": "US", "Denver": "US",
        "Austin": "US", "Dallas": "US", "Houston": "US", "Chicago": "US", "Boston": "US", "Atlanta": "US",
        "Miami": "US", "Philadelphia": "US", "Las Vegas": "US", "Phoenix": "US", "Minneapolis": "US", "Detroit": "US",
        "Nashville": "US", "Raleigh": "US", "Salt Lake City": "US", "Honolulu": "US", "NYC": "US", "Manhattan": "US",
        "Brooklyn": "US",
        "Toronto": "CA", "Vancouver": "CA", "Montreal": "CA", "Ottawa": "CA", "Calgary": "CA",
        "Mexico City": "MX", "Guadalajara": "MX", "São Paulo": "BR", "Rio de Janeiro": "BR", "Buenos Aires": "AR",
        "Bogotá": "CO", "Santiago de Chile": "CL", "Lima": "PE",
        "London": "GB", "Manchester": "GB", "Edinburgh": "GB", "Birmingham": "GB", "Bristol": "GB", "Leeds": "GB",
        "Glasgow": "GB", "Dublin": "IE", "Paris": "FR", "Lyon": "FR", "Marseille": "FR", "Toulouse": "FR",
        "Bordeaux": "FR", "Nantes": "FR", "Lille": "FR", "Nice": "FR", "Strasbourg": "FR", "Grenoble": "FR",
        "La Défense": "FR", "Berlin": "DE", "Munich": "DE", "München": "DE", "Frankfurt": "DE", "Hamburg": "DE",
        "Cologne": "DE", "Köln": "DE", "Stuttgart": "DE", "Düsseldorf": "DE", "Amsterdam": "NL", "Rotterdam": "NL",
        "Utrecht": "NL", "Eindhoven": "NL", "Brussels": "BE", "Bruxelles": "BE", "Antwerp": "BE", "Zurich": "CH",
        "Geneva": "CH", "Genève": "CH", "Lausanne": "CH", "Basel": "CH", "Vienna": "AT", "Wien": "AT", "Madrid": "ES",
        "Barcelona": "ES", "Valencia": "ES", "Lisbon": "PT", "Lisboa": "PT", "Porto": "PT", "Rome": "IT", "Roma": "IT",
        "Milan": "IT", "Milano": "IT", "Turin": "IT", "Stockholm": "SE", "Gothenburg": "SE", "Oslo": "NO",
        "Copenhagen": "DK", "Helsinki": "FI", "Warsaw": "PL", "Kraków": "PL", "Prague": "CZ", "Budapest": "HU",
        "Bucharest": "RO", "Athens": "GR", "Istanbul": "TR", "Tel Aviv": "IL", "Jerusalem": "IL", "Dubai": "AE",
        "Abu Dhabi": "AE", "Riyadh": "SA", "Doha": "QA", "Cairo": "EG", "Johannesburg": "ZA", "Cape Town": "ZA",
        "Nairobi": "KE", "Lagos": "NG", "Casablanca": "MA",
        "Bangalore": "IN", "Bengaluru": "IN", "Mumbai": "IN", "Delhi": "IN", "New Delhi": "IN", "Hyderabad": "IN",
        "Chennai": "IN", "Pune": "IN", "Gurgaon": "IN", "Gurugram": "IN", "Noida": "IN", "Kolkata": "IN",
        "Thiruvananthapuram": "IN", "Trivandrum": "IN", "Kochi": "IN", "Ahmedabad": "IN",
        "Singapore": "SG", "Hong Kong": "HK", "Tokyo": "JP", "Osaka": "JP", "Kyoto": "JP", "Seoul": "KR",
        "Beijing": "CN", "Shanghai": "CN", "Shenzhen": "CN", "Taipei": "TW", "Bangkok": "TH", "Jakarta": "ID",
        "Kuala Lumpur": "MY", "Manila": "PH", "Ho Chi Minh City": "VN", "Hanoi": "VN",
        "Sydney": "AU", "Melbourne": "AU", "Brisbane": "AU", "Perth": "AU", "Canberra": "AU", "Auckland": "NZ",
        "Wellington": "NZ",
    ]
}
