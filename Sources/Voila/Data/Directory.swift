import Foundation
import Observation

/// Colleagues' job titles, from the organization's Google directory (People API, read-only).
/// Titles are looked up once per person and remembered; a failed or empty lookup just means
/// the card shows the name alone.
@MainActor
@Observable
final class DirectoryStore {
    private let auth: GoogleAuth

    /// Lowercased email → job title ("" = looked up, none found).
    private(set) var titles: [String: String]
    /// Lowercased email → country code ("FR"), from the location or address of their profile.
    private(set) var countries: [String: String]
    /// Lowercased email → why there is no title ("notFound": the directory returned nobody for
    /// that address; "noTitle": their profile has no job title) and when that was checked, so
    /// it is asked again a day later instead of being remembered for good.
    @ObservationIgnored private var misses: [String: String]
    private static let version = 4
    /// What the last readings of the directory returned, in numbers only (no names): how many
    /// people, how many of them without an address, and how the single lookups ended. Kept to
    /// tell why someone shows without a title.
    private static let statsKey = "directoryStats"
    private static func note(_ counts: [String: Int], replacing: Bool = false) {
        var stats = replacing ? [:] : (UserDefaults.standard.dictionary(forKey: statsKey) as? [String: Int] ?? [:])
        for (key, value) in counts { stats[key] = replacing ? value : (stats[key] ?? 0) + value }
        if replacing {
            let kept = (UserDefaults.standard.dictionary(forKey: statsKey) as? [String: Int] ?? [:]).filter { $0.key.hasPrefix("search") }
            stats.merge(kept) { new, _ in new }
        }
        UserDefaults.standard.set(stats, forKey: statsKey)
    }
    /// The key of someone the directory lists without an address: found by their name instead.
    private static func nameKey(_ name: String) -> String {
        "name:" + name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
            .split(separator: " ").joined(separator: " ")
    }
    /// Lowercased email → profile picture URL.
    private(set) var photos: [String: String]
    @ObservationIgnored private var inFlight: Set<String> = []

    /// One person of the organization's directory, as the profile shows them.
    struct Profile: Codable, Hashable {
        var email: String
        var name: String
        var title: String?
        var photo: String?
        var country: String?
        /// Their address or office location, as their profile words it.
        var place: String?
        /// Their manager's email.
        var manager: String?
    }
    /// The whole directory, by every lowercased address a person has. Loaded once a day: it is
    /// what gives the reporting line, and who reports to someone.
    private(set) var org: [String: Profile] = [:]
    @ObservationIgnored private var orgLoadedAt = Date.distantPast
    @ObservationIgnored private var isLoadingOrg = false
    @ObservationIgnored private var isDemo = false
    @ObservationIgnored private var recent: [String: (at: Date, meetings: [Meeting])] = [:]
    @ObservationIgnored private lazy var calendar = CalendarAPI(auth: auth)

    private static var orgFile: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("com.lopitaux.Voila/directory.json")
    }

    /// People of the organization whose name or address starts like what was typed, best first.
    func people(matching text: String, limit: Int = 6) -> [Profile] {
        let words = text.lowercased().split(separator: " ")
        guard !words.isEmpty else { return [] }
        let found = Set(org.values).filter { person in
            guard !person.email.isEmpty else { return false }   // listed without an address: can't be assigned to
            let parts = person.name.lowercased().split(separator: " ") + [Substring(person.email)]
            return words.allSatisfy { word in parts.contains { $0.hasPrefix(word) } }
        }
        return Array(found.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }.prefix(limit))
    }

    func profile(for email: String?) -> Profile? { email.flatMap { resolve($0.lowercased()) } }

    /// The person behind an address. The directory lists people under their main address only,
    /// while invitations and manager links often use another one ("first.last@"): those are
    /// matched to the one person whose name is that first and last name.
    private func resolve(_ email: String) -> Profile? {
        if let profile = org[email] { return profile }
        if aliasesFor != org.count { aliases = [:]; aliasesFor = org.count }
        if let known = aliases[email] { return known }
        var match: Profile?
        let words = (email.split(separator: "@").first ?? "").split(whereSeparator: { ".-_".contains($0) }).map(String.init)
        if org.count > 0, words.count >= 2, let first = words.first, let last = words.last {
            func fold(_ text: String) -> String {
                text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
            }
            let domain = email.split(separator: "@").last.map(String.init) ?? ""
            // Same domain, or listed by Google without an address.
            let named = Set(org.values.filter { person in
                let name = fold(person.name).split(separator: " ")
                return name.count >= 2 && name.last.map(String.init) == last
                    && (person.email.isEmpty || person.email.hasSuffix("@" + domain))
            })
            func firstName(_ person: Profile) -> String { fold(person.name).split(separator: " ").first.map(String.init) ?? "" }
            let same = named.filter { firstName($0) == first }
            if same.count == 1 {
                match = same.first
            } else if same.isEmpty {
                // "elizabeth.johnston@" listed as Liz Johnston: the one person of that last name
                // whose first name is a usual short form of it (or the reverse).
                let close = named.filter { Self.isSameFirstName(firstName($0), first) }
                if close.count == 1 { match = close.first }
            }
        }
        aliases[email] = .some(match)
        return match
    }
    /// First names used for one another. Each line is one name and its short forms.
    private static let firstNames: [Set<String>] = [
        ["elizabeth", "liz", "beth", "eliza", "lisa", "betsy", "liza", "elisabeth"], ["michael", "mike", "mick"],
        ["william", "will", "bill", "billy", "liam"], ["robert", "rob", "bob", "bobby", "robbie"],
        ["richard", "rich", "rick", "dick", "ricky"], ["james", "jim", "jimmy", "jamie"], ["john", "jon", "johnny", "jack"],
        ["jonathan", "jon", "jonny", "jonathon"], ["joseph", "joe", "joey"], ["thomas", "tom", "tommy"],
        ["christopher", "chris", "kris"], ["christine", "christina", "chris", "tina", "chrissy", "kristina"],
        ["daniel", "dan", "danny"], ["david", "dave", "davy"], ["matthew", "matt", "mat"], ["andrew", "andy", "drew"],
        ["anthony", "tony", "ant"], ["nicholas", "nick", "nico", "nicolas"], ["alexander", "alex", "sasha", "xander"],
        ["alexandra", "alex", "sandra", "sasha", "alexa"], ["benjamin", "ben", "benji"], ["samuel", "sam", "sammy"],
        ["samantha", "sam", "sammy"], ["joshua", "josh"], ["jennifer", "jen", "jenny", "jenn"], ["jessica", "jess", "jessie"],
        ["katherine", "catherine", "kathryn", "kate", "katie", "kathy", "cathy", "kat", "cate"], ["margaret", "maggie", "meg", "peggy", "marge"],
        ["patricia", "pat", "patty", "tricia", "trish"], ["patrick", "pat", "paddy"], ["rebecca", "becky", "becca"],
        ["stephen", "steven", "steve", "stephan"], ["stephanie", "steph", "stefanie"], ["timothy", "tim", "timmy"],
        ["edward", "ed", "eddie", "ted", "ned"], ["theodore", "ted", "theo", "teddy"], ["charles", "charlie", "chuck", "chas"],
        ["gregory", "greg", "gregg"], ["jeffrey", "jeff", "geoff", "geoffrey"], ["kenneth", "ken", "kenny"],
        ["lawrence", "laurence", "larry", "laurie"], ["peter", "pete"], ["philip", "phillip", "phil"], ["raymond", "ray"],
        ["ronald", "ron", "ronnie"], ["donald", "don", "donnie"], ["douglas", "doug"], ["frederick", "fred", "freddie"],
        ["gerald", "gerry", "jerry"], ["jacob", "jake"], ["zachary", "zach", "zack", "zac"], ["nathaniel", "nathan", "nate", "nat"],
        ["victoria", "vicky", "vicki", "tori"], ["susan", "sue", "susie", "suzanne"], ["deborah", "debra", "deb", "debbie"],
        ["abigail", "abby", "abbie"], ["amanda", "mandy"], ["cynthia", "cindy"], ["pamela", "pam"], ["kimberly", "kim"],
        ["natalie", "nat", "nathalie"], ["veronica", "ronnie", "vero"], ["vincent", "vince", "vinny"], ["walter", "walt", "wally"],
        ["dominic", "dom", "dominique"], ["maximilian", "max", "maxime"], ["frances", "francesca", "fran", "frankie"],
        ["francis", "francois", "frank", "frankie"], ["henry", "harry", "hank"], ["harold", "harry", "hal"],
        ["leonard", "leo", "len", "lenny"], ["martin", "marty"], ["oliver", "ollie", "olivier"], ["sebastian", "seb", "sebastien"],
        ["frederic", "fred"], ["guillaume", "guy", "will"], ["jean-baptiste", "jb"], ["jean-pierre", "jp"], ["jean-philippe", "jp"],
        ["venkatesh", "venkat", "venky"], ["subramanian", "subbu", "mani"], ["krishnan", "krish", "krishna"],
        ["lakshmi", "laxmi"], ["mohammed", "mohammad", "muhammad", "mohamed", "mo"], ["abhishek", "abhi"], ["aditya", "adi"],
        ["siddharth", "sid", "siddhartha"], ["vikram", "vik", "vicky"], ["prashant", "prashanth"], ["srinivas", "srini", "srinivasan"],
    ]
    private static let shortForms: [String: [Int]] = {
        var index: [String: [Int]] = [:]
        for (line, names) in firstNames.enumerated() { for name in names { index[name, default: []].append(line) } }
        return index
    }()

    /// Liz and Elizabeth, Mike and Michael: one of the usual short forms of the other, or the
    /// first letters of it ("Abhi" for "Abhishek", four letters at least).
    static func isSameFirstName(_ one: String, _ other: String) -> Bool {
        if one == other { return true }
        if let lines = shortForms[one], let others = shortForms[other], !Set(lines).isDisjoint(with: others) { return true }
        let (short, long) = one.count <= other.count ? (one, other) : (other, one)
        return short.count >= 4 && long.hasPrefix(short)
    }

    /// An address that is a list, a room or a shared mailbox rather than a person: one word
    /// before the @ and no person's name on the invitation ("tsp.inquiry", "pm-team", "all").
    static func isNotAPerson(_ email: String, listedName: String?) -> Bool {
        let local = String(email.split(separator: "@").first ?? "")
        let words = ["team", "all", "group", "list", "room", "noreply", "no-reply", "info", "support", "sales", "admin",
                     "inquiry", "help", "hello", "office", "staff", "leads", "leadership", "eng", "product", "hr", "it",
                     "calendar", "events", "notifications", "bookings", "recruiting", "pm", "marketing", "finance", "legal"]
        let parts = local.lowercased().split(whereSeparator: { ".-_+".contains($0) }).map(String.init)
        if parts.contains(where: words.contains) { return true }
        // No separator, and the invitation gives no first and last name for it.
        let name = listedName?.trimmingCharacters(in: .whitespaces) ?? ""
        return parts.count == 1 && (name.isEmpty || name.contains("@") || !name.contains(" "))
    }

    @ObservationIgnored private var aliases: [String: Profile?] = [:]
    @ObservationIgnored private var aliasesFor = 0

    /// From the top of the organization down to their own manager.
    func managers(of profile: Profile) -> [Profile] {
        var chain: [Profile] = []
        var seen: Set<String> = [profile.email]
        var next = profile.manager
        while let email = next, let manager = resolve(email), seen.insert(manager.email.isEmpty ? manager.name : manager.email).inserted, chain.count < 12 {
            chain.insert(manager, at: 0)
            next = manager.manager
        }
        // A manager the directory doesn't list still gets a line, with the name their address spells.
        if let email = next, resolve(email) == nil, seen.insert(email).inserted {
            let name = (email.split(separator: "@").first ?? "").split(separator: ".").map { $0.capitalized }.joined(separator: " ")
            chain.insert(Profile(email: email, name: name.isEmpty ? email : name), at: 0)
        }
        return chain
    }

    /// The people whose manager they are, by name.
    func reports(of profile: Profile) -> [Profile] {
        Set(org.values.filter { !$0.email.isEmpty && $0.manager.flatMap { resolve($0)?.email } == profile.email && $0.email != profile.email })
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// The people whose manager has that address, for someone the directory may not list.
    func reports(ofEmail email: String) -> [Profile] {
        let email = email.lowercased()
        let own = resolve(email)?.email
        return Set(org.values.filter { person in
            guard let manager = person.manager, person.email != email else { return false }
            return manager == email || (own != nil && resolve(manager)?.email == own)
        })
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// The time zone their profile's place puts them in, when it settles one.
    func timeZone(of profile: Profile) -> TimeZone? {
        profile.country.flatMap { LocationFlag.timeZone(country: $0, place: profile.place) }
    }

    /// The last five meetings, over three months, that had both the user and that person.
    func recentMeetings(with email: String) async -> [Meeting] {
        let email = email.lowercased()
        if isDemo { return demoRecent }
        if let known = recent[email], Date().timeIntervalSince(known.at) < 600 { return known.meetings }
        guard auth.isSignedIn, auth.hasCalendarAccess else { return [] }
        let now = Date()
        let events = (try? await calendar.events(from: now.addingTimeInterval(-90 * 86_400), to: now, matching: email)) ?? []
        let meetings = events.compactMap { Meeting($0) }
            .filter { $0.end <= now && !$0.isDeclined && $0.attendees.contains { $0.email?.lowercased() == email } }
            .suffix(5).reversed()
        recent[email] = (now, Array(meetings))
        return Array(meetings)
    }
    @ObservationIgnored private var demoRecent: [Meeting] = []

    /// Reads the whole directory, at most once a day (the copy on disk serves in between).
    func loadOrg() async {
        guard !isDemo, !isLoadingOrg, auth.isSignedIn, auth.hasDirectoryAccess else { return }
        if org.isEmpty, let file = Self.orgFile, let data = try? Data(contentsOf: file),
           let saved = try? JSONDecoder().decode([String: Profile].self, from: data) {
            org = saved
            orgLoadedAt = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        }
        // Read again at once after an update that reads it differently (no numbers kept yet).
        let isCounted = (UserDefaults.standard.dictionary(forKey: Self.statsKey)?["listed"]) != nil
        guard Date().timeIntervalSince(orgLoadedAt) > 86_400 || !isCounted else { return }
        isLoadingOrg = true
        defer { isLoadingOrg = false }
        var all: [String: Profile] = [:]
        var pageToken: String?
        var pages = 0
        var listed = 0, withoutAddress = 0
        var sameName = Set<String>()
        do {
            repeat {
                var items: [URLQueryItem] = [
                    .init(name: "readMask", value: "names,emailAddresses,organizations,photos,locations,addresses,relations"),
                    .init(name: "sources", value: "DIRECTORY_SOURCE_TYPE_DOMAIN_PROFILE"),
                    .init(name: "pageSize", value: "1000"),
                ]
                if let pageToken { items.append(.init(name: "pageToken", value: pageToken)) }
                let page = try JSONDecoder().decode(SearchResponse.self, from: await request("people:listDirectoryPeople", items))
                for person in page.people ?? [] {
                    let emails = (person.emailAddresses ?? []).compactMap { $0.value?.lowercased() }
                    listed += 1
                    let found = Self.found(person)
                    let manager = person.relations?.first { $0.type?.lowercased() == "manager" }?.person?.lowercased()
                    guard let primary = emails.first else {
                        // Some profiles come without their address. They are kept under their
                        // name, so a guest of that exact name still gets a title and a flag;
                        // two people of one name can't be told apart and are left out.
                        withoutAddress += 1
                        if let name = person.names?.first?.displayName, name.contains(" ") {
                            let key = Self.nameKey(name)
                            if all[key] != nil || sameName.contains(key) {
                                all[key] = nil
                                sameName.insert(key)
                            } else {
                                all[key] = Profile(email: "", name: name, title: found.title, photo: found.photo, country: found.country,
                                                   place: Self.places(of: person).first,
                                                   manager: (manager?.contains("@") ?? false) ? manager : nil)
                            }
                        }
                        continue
                    }
                    let profile = Profile(email: primary, name: person.names?.first?.displayName ?? primary,
                                          title: found.title, photo: found.photo, country: found.country,
                                          place: Self.places(of: person).first,
                                          manager: (manager?.contains("@") ?? false) ? manager : nil)
                    for email in emails { all[email] = profile }
                }
                pageToken = page.nextPageToken
                pages += 1
            } while pageToken != nil && pages < 40
        } catch {
            return   // offline, throttled or not allowed: the copy already here stays, and the next refresh asks again
        }
        Self.note(["listed": listed, "withoutAddress": withoutAddress, "pages": pages], replacing: true)
        guard !all.isEmpty else { return }
        org = all
        orgLoadedAt = .now
        if let file = Self.orgFile, let data = try? JSONEncoder().encode(all) {
            let fm = FileManager.default
            try? fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.deletingLastPathComponent().path)
            try? data.write(to: file, options: .atomic)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
    }

    init(auth: GoogleAuth) {
        self.auth = auth
        // What was remembered before had the department in it and no country: look everyone up again.
        if UserDefaults.standard.integer(forKey: "directoryVersion") < Self.version {
            UserDefaults.standard.removeObject(forKey: "directoryTitles")
            UserDefaults.standard.set(Self.version, forKey: "directoryVersion")
        }
        titles = UserDefaults.standard.dictionary(forKey: "directoryTitles") as? [String: String] ?? [:]
        countries = UserDefaults.standard.dictionary(forKey: "directoryCountries") as? [String: String] ?? [:]
        misses = UserDefaults.standard.dictionary(forKey: "directoryMisses") as? [String: String] ?? [:]
        photos = UserDefaults.standard.dictionary(forKey: "directoryPhotos") as? [String: String] ?? [:]
    }

    func photo(for email: String?) -> URL? {
        guard let email, let string = photos[email.lowercased()] ?? resolve(email.lowercased())?.photo else { return nil }
        return URL(string: string)
    }

    func title(for email: String?) -> String? {
        guard let email else { return nil }
        if let title = titles[email.lowercased()], !title.isEmpty { return title }
        return resolve(email.lowercased())?.title
    }

    /// The flag of the country their profile places them in, nil when it names none.
    func flag(for email: String?) -> String? {
        guard let email, let country = countries[email.lowercased()] ?? resolve(email.lowercased())?.country else { return nil }
        return LocationFlag.flag(country: country)
    }

    /// A lookup that found no title is tried again after a day.
    private func isDue(_ email: String) -> Bool {
        guard let title = titles[email] else { return true }
        guard title.isEmpty else { return false }
        let checked = misses[email]?.split(separator: "|").last.flatMap { Double($0) } ?? 0
        return Date().timeIntervalSince1970 - checked > 86_400
    }

    /// Looks up the internal guests of these meetings that aren't known yet, a few at a time.
    func load(for meetings: [Meeting]) async {
        guard auth.isSignedIn, auth.hasDirectoryAccess else { return }
        await loadOrg()
        var seen = Set<String>()
        // The user too: they are listed on the card like everyone else.
        let guests = meetings.flatMap(\.attendees).filter { !$0.isExternal }
        // Their name as the invitation gives it, for those the directory doesn't find by address.
        let names = Dictionary(guests.compactMap { guest in guest.email.map { ($0.lowercased(), guest.listedName) } },
                               uniquingKeysWith: { first, _ in first })
        let emails = guests
            .compactMap { $0.email?.lowercased() }
            .filter { resolve($0) == nil && isDue($0) && !inFlight.contains($0) && seen.insert($0).inserted }
        guard !emails.isEmpty else { return }
        inFlight.formUnion(emails)
        defer { inFlight.subtract(emails) }

        for email in emails.prefix(60) {
            do {
                // A list, a room or a shared mailbox has no profile: don't ask, and don't ask again.
                if Self.isNotAPerson(email, listedName: names[email]) {
                    misses[email] = "notPerson|\(Int(Date().timeIntervalSince1970))"
                    titles[email] = ""
                    continue
                }
                // Listed by Google without an address: known by their name.
                if let name = names[email], let known = org[Self.nameKey(name)] {
                    if let photo = known.photo { photos[email] = photo }
                    countries[email] = known.country
                    misses[email] = known.title == nil ? "noTitle|\(Int(Date().timeIntervalSince1970))" : nil
                    titles[email] = known.title ?? ""
                    Self.note(["foundByName": 1])
                    continue
                }
                // Some addresses only match on the name part ("paul.smith"), so that is tried next.
                var person = try await lookUp(email, query: email)
                if !person.found, let name = email.split(separator: "@").first {
                    person = try await lookUp(email, query: String(name))
                }
                // Last, by their name: an address that is an alias isn't on the profile, so the
                // one person in the directory with exactly that name is taken.
                if !person.found, let name = names[email], name.contains(" "), !name.contains("@") {
                    person = try await lookUp(email, query: name, byName: name)
                }
                if let photo = person.photo { photos[email] = photo }
                countries[email] = person.country
                misses[email] = person.title == nil
                    ? "\(person.found ? "noTitle" : "notFound")|\(Int(Date().timeIntervalSince1970))" : nil
                titles[email] = person.title ?? ""
            } catch let error as CalendarError where error.isMissingScope {
                // The directory permission isn't on this sign-in: stop asking until the user reconnects.
                auth.setDirectoryAccess(false)
                break
            } catch {
                // Offline, throttled, the People API not enabled yet, or blocked by the organization:
                // keep the permission and try again on a later refresh.
                break
            }
        }
        UserDefaults.standard.set(titles, forKey: "directoryTitles")
        UserDefaults.standard.set(photos, forKey: "directoryPhotos")
        UserDefaults.standard.set(countries, forKey: "directoryCountries")
        UserDefaults.standard.set(misses, forKey: "directoryMisses")
    }

    func reset() {
        titles = [:]
        photos = [:]
        org = [:]
        orgLoadedAt = .distantPast
        recent = [:]
        if let file = Self.orgFile { try? FileManager.default.removeItem(at: file) }
        countries = [:]
        misses = [:]
        UserDefaults.standard.removeObject(forKey: "directoryCountries")
        UserDefaults.standard.removeObject(forKey: "directoryMisses")
        UserDefaults.standard.removeObject(forKey: "directoryTitles")
        UserDefaults.standard.removeObject(forKey: "directoryPhotos")
    }

    private struct SearchResponse: Decodable {
        struct Person: Decodable {
            struct Email: Decodable { var value: String? }
            struct Organization: Decodable {
                var title: String?
                var department: String?
                var current: Bool?
            }
            struct Photo: Decodable {
                var url: String?
                var `default`: Bool?    // Google's generated placeholder, not a real picture
            }
            struct Location: Decodable {
                var value: String?
                var buildingId: String?
                var current: Bool?
            }
            struct Address: Decodable {
                var formattedValue: String?
                var city: String?
                var region: String?
                var country: String?
                var countryCode: String?
            }
            struct Name: Decodable { var displayName: String? }
            struct Relation: Decodable {
                var person: String?
                var type: String?
            }
            var relations: [Relation]?
            var names: [Name]?
            var emailAddresses: [Email]?
            var organizations: [Organization]?
            var photos: [Photo]?
            var locations: [Location]?
            var addresses: [Address]?
        }
        var people: [Person]?
        var nextPageToken: String?
    }

    /// A GET on the People API, signed, with one retry on an expired token.
    private func request(_ method: String, _ items: [URLQueryItem], retry: Bool = true) async throws -> Data {
        var comps = URLComponents(string: "https://people.googleapis.com/v1/\(method)")!
        comps.queryItems = items
        comps.percentEncodedQuery = comps.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        var request = URLRequest(url: comps.url!)
        request.setValue("Bearer \(try await auth.validAccessToken(forceRefresh: !retry))", forHTTPHeaderField: "Authorization")
        let (data, response) = try await GoogleSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 && retry { return try await self.request(method, items, retry: false) }
        guard (200..<300).contains(status) else {
            let message = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])
                .flatMap { ($0["error"] as? [String: Any])?["message"] as? String }
                ?? HTTPURLResponse.localizedString(forStatusCode: status)
            throw CalendarError(status: status, message: message)
        }
        return data
    }

    private struct Found {
        var found = false
        var title: String?
        var photo: String?
        var country: String?
    }

    private func lookUp(_ email: String, query: String, byName: String? = nil, retry: Bool = true) async throws -> Found {
        let data = try await request("people:searchDirectoryPeople", [
            .init(name: "query", value: query),
            .init(name: "readMask", value: "names,emailAddresses,organizations,photos,locations,addresses"),
            .init(name: "sources", value: "DIRECTORY_SOURCE_TYPE_DOMAIN_PROFILE"),
            .init(name: "pageSize", value: "20"),
        ])
        let people = try JSONDecoder().decode(SearchResponse.self, from: data).people ?? []
        var match = people.first { person in
            person.emailAddresses?.contains { $0.value?.lowercased() == email } ?? false
        }
        if match == nil, let byName {
            let domain = email.split(separator: "@").last.map { "@" + $0 } ?? "@"
            // Of that exact name, with an address at the same domain, or with none at all (some
            // profiles come without it).
            let wanted = Self.nameKey(byName)
            let same = people.filter { person in
                (person.names ?? []).contains { $0.displayName.map(Self.nameKey) == wanted }
                    && ((person.emailAddresses ?? []).isEmpty
                        || (person.emailAddresses ?? []).contains { $0.value?.lowercased().hasSuffix(domain) ?? false })
            }
            if same.count == 1 { match = same[0] }
        }
        Self.note([match != nil ? "searchMatched" : people.isEmpty ? "searchReturnedNobody"
                   : people.contains(where: { ($0.emailAddresses ?? []).isEmpty }) ? "searchOnlyOthersSomeWithoutAddress"
                   : "searchOnlyOthers": 1])
        let organizations = match?.organizations ?? []
        guard let match else { return Found() }
        return Self.found(match)
    }

    /// The job title alone ("Senior AI Outcomes Manager"), the picture and the country of a profile.
    private static func found(_ person: SearchResponse.Person) -> Found {
        let organizations = person.organizations ?? []
        let organization = organizations.first { $0.current == true } ?? organizations.first
        let title = organization?.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let photo = person.photos?.first { $0.default != true }?.url
            .flatMap { $0.lowercased().hasPrefix("https://") ? $0 : nil }
        return Found(found: true, title: (title?.isEmpty ?? true) ? nil : title, photo: photo, country: country(of: person))
    }

    /// Their address, then their office location, as the profile words them.
    private static func places(of person: SearchResponse.Person) -> [String] {
        ((person.addresses ?? []).map { [$0.formattedValue, $0.city, $0.region, $0.country].compactMap(\.self).joined(separator: ", ") }
            + (person.locations ?? []).sorted { ($0.current ?? false) && !($1.current ?? false) }
                .flatMap { [$0.value, $0.buildingId].compactMap(\.self) })
            .map { $0.replacingOccurrences(of: "\n", with: ", ").trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// Where their profile places them: the address's country when it has one, else whatever
    /// country the address or the office location names. Nil when it names none.
    private static func country(of person: SearchResponse.Person) -> String? {
        for address in person.addresses ?? [] {
            if let code = address.countryCode?.uppercased(), code.count == 2 { return code }
        }
        return places(of: person).lazy.compactMap(LocationFlag.country(of:)).first
    }

    #if DEBUG
    func loadDemo() {
        isDemo = true
        func person(_ id: String, _ name: String, _ title: String, _ country: String, _ place: String, _ manager: String?) {
            org["\(id)@acme.com"] = Profile(email: "\(id)@acme.com", name: name, title: title, photo: nil, country: country,
                                            place: place, manager: manager.map { "\($0)@acme.com" })
        }
        person("grace.wu", "Grace Wu", "Chief Executive Officer", "US", "San Francisco, CA", nil)
        person("you", "Alex Morgan", "Director, Product Strategy", "US", "San Francisco, CA", "sarah.lin")
        person("sarah.lin", "Sarah Lin", "VP Product", "US", "San Francisco, CA", "grace.wu")
        person("arjun.patel", "Arjun Patel", "Staff Engineer", "IN", "Bangalore", "priya.shah")
        person("chloe.martin", "Chloé Martin", "Head of Design", "FR", "Paris", "sarah.lin")
        person("diego.alvarez", "Diego Alvarez", "Product Designer", "ES", "Madrid", "maya.cohen")
        person("noah.kim", "Noah Kim", "Data Scientist", "US", "New York, NY", "you")
        person("priya.shah", "Priya Shah", "Engineering Manager", "IN", "Bangalore", "grace.wu")
        person("leo.rossi", "Leo Rossi", "Product Manager", "IT", "Milan", "you")
        person("maya.cohen", "Maya Cohen", "Product Manager", "US", "Austin, TX", "you")
        let day = 86_400.0
        demoRecent = [("Q4 planning workshop", 2.0), ("Design review: onboarding", 6), ("Weekly product sync", 8),
                      ("Roadmap dry run", 15), ("Weekly product sync", 22)].enumerated().map { index, item in
            Meeting(id: "r\(index)", title: item.0, start: Date().addingTimeInterval(-item.1 * day),
                    end: Date().addingTimeInterval(-item.1 * day + 1800), topics: "", location: nil, organizer: "You",
                    attendees: [], myResponse: .accepted, link: nil, attachments: [], calendarURL: nil)
        }
        titles = [
            "sarah.lin@acme.com": "VP Product", "arjun.patel@acme.com": "Staff Engineer",
            "chloe.martin@acme.com": "Head of Design", "diego.alvarez@acme.com": "Product Designer",
            "emma.wilson@acme.com": "Finance Director", "noah.kim@acme.com": "Data Scientist",
            "priya.shah@acme.com": "Engineering Manager", "maya.cohen@acme.com": "Product Manager",
            "tom.reed@acme.com": "Solutions Engineer",
        ]
        countries = ["sarah.lin@acme.com": "US", "arjun.patel@acme.com": "IN", "chloe.martin@acme.com": "FR",
                     "diego.alvarez@acme.com": "ES", "noah.kim@acme.com": "US", "priya.shah@acme.com": "IN"]
    }
    #endif
}
