import AppKit
import Foundation
import os

/// A timed calendar event, reduced to what Voilà shows.
struct Meeting: Identifiable, Hashable {
    enum Response: String {
        case accepted, tentative, declined, needsAction

        var title: String {
            switch self {
            case .accepted: "Accepted"
            case .tentative: "Maybe"
            case .declined: "Declined"
            case .needsAction: "No reply"
            }
        }
        var symbol: String {
            switch self {
            case .accepted: "checkmark.circle.fill"
            case .tentative: "questionmark.circle.fill"
            case .declined: "xmark.circle.fill"
            case .needsAction: "circle.dashed"
            }
        }
    }

    struct Attendee: Hashable {
        var name: String
        var response: Response
        var isSelf: Bool
        /// Email domain, lowercased ("acme.com").
        var domain: String? = nil
        var email: String? = nil
        /// From another organization than the user's (false when that can't be told).
        var isExternal = false

        /// The name to list them under. The user's own entry is called "You" elsewhere; here it
        /// is the name their address spells ("ana.silva@…" → "Ana Silva").
        var listedName: String {
            guard isSelf, let local = email?.split(separator: "@").first else { return name }
            let words = local.split(whereSeparator: { ".-_".contains($0) }).map { $0.capitalized }
            return words.count >= 2 ? words.joined(separator: " ") : name
        }

        /// A LinkedIn people search for this guest: their name plus their company, guessed from
        /// the email domain ("lena@northwind.com" → "Lena Fischer northwind").
        var linkedInSearchURL: URL? {
            var keywords = name
            if let domain, !Meeting.personalDomains.contains(domain),
               let company = domain.split(separator: ".").dropLast().last {
                keywords += " \(company)"
            }
            var comps = URLComponents(string: "https://www.linkedin.com/search/results/people/")
            comps?.queryItems = [URLQueryItem(name: "keywords", value: keywords)]
            return comps?.url
        }
    }

    /// Whether every guest is from the user's own organization.
    enum Audience: String {
        case inside = "Internal", outside = "External"
    }

    /// What sort of event it is, from its title, its guests and whether it repeats. Voilà can
    /// give each sort a colour. Listed in the order they are tried: the first that fits wins.
    enum Kind: String, CaseIterable, Identifiable {
        case travel, pause, personal, focus, external, oneOnOne, recurringTeam, oneOffTeam

        var id: String { rawValue }
        var title: String {
            switch self {
            case .travel: "Travel"
            case .pause: "Break"
            case .personal: "Personal"
            case .focus: "Focus block"
            case .external: "External"
            case .oneOnOne: "1:1"
            case .recurringTeam: "Recurring team meeting"
            case .oneOffTeam: "One-off team meeting"
            }
        }
        /// The colour a sort starts with.
        var defaultColorID: String {
            switch self {
            case .travel: "5"           // Banana
            case .pause: "8"            // Graphite
            case .personal: "4"         // Flamingo
            case .focus: "10"           // Basil
            case .external: "6"         // Tangerine
            case .oneOnOne: "2"         // Sage
            case .recurringTeam: "9"    // Blueberry
            case .oneOffTeam: "3"       // Grape
            }
        }
        /// The title words (or phrases, like "no meeting time") that make an event Travel, a
        /// Break, Personal or a Focus block, until the user edits them.
        var defaultWords: [String] {
            switch self {
            case .travel: ["flight", "train", "travel", "drive", "commute", "airport", "taxi", "hotel", "vol", "trajet"]
            case .pause: ["lunch", "break", "coffee", "gym", "walk", "déjeuner", "pause", "no meeting time"]
            case .personal: ["personal"]
            case .focus: ["focus time"]
            default: []
            }
        }
        /// The words in use (Settings), for the two sorts recognized by their title.
        var words: [String] {
            Self.cache.withLock { cache in
                if let known = cache[self] { return known }
                let words = UserDefaults.standard.stringArray(forKey: "meetingWords.\(rawValue)") ?? defaultWords
                cache[self] = words
                return words
            }
        }
        /// The word lists are read for every meeting, many times over: kept here, and dropped
        /// when the settings change them.
        private static let cache = OSAllocatedUnfairLock(initialState: [Kind: [String]]())
        static func forgetWords() { cache.withLock { $0 = [:] } }
    }

    let id: String
    var title: String
    var start: Date
    var end: Date
    /// The invite's description as plain text, without the conferencing boilerplate.
    var topics: String
    /// Your own notes for this meeting, taken from a "Prep…" event that starts at the same time.
    var prepNotes: String = ""
    var location: String?
    var organizer: String?
    var attendees: [Attendee]
    /// The user's own reply (accepted when they organize it or there are no guests).
    var myResponse: Response
    var link: MeetingLink?
    var attachments: [String]
    /// The same attachments with what they are and where they open. Empty for sample meetings
    /// made from titles alone: `attachedFiles` then makes them up from the titles.
    var files: [File] = []
    var attachedFiles: [File] { files.isEmpty ? attachments.map { File(title: $0) } : files }
    /// The links written in the description ("Rolling Meeting Notes"), other than the one to join.
    var links: [File] = []
    /// A meeting room that was invited declined the booking.
    var roomDeclined = false

    /// A file attached to the event.
    struct File: Hashable {
        enum Kind: String {
            case document = "Doc", sheet = "Sheet", slides = "Slides", pdf = "PDF", form = "Form", image = "Image",
                 video = "Video", folder = "Folder", other = "File", link = "Link"

            var symbol: String {
                switch self {
                case .document: "doc.text"
                case .sheet: "tablecells"
                case .slides: "rectangle.on.rectangle.angled"
                case .pdf: "doc.richtext"
                case .form: "list.bullet.clipboard"
                case .image: "photo"
                case .video: "play.rectangle"
                case .folder: "folder"
                case .other: "paperclip"
                case .link: "link"
                }
            }

            /// From the file's type as Google gives it, else from where its link points.
            init(mimeType: String?, url: URL?) {
                let type = (mimeType ?? "").lowercased()
                let path = (url?.host() ?? "") + (url?.path() ?? "")
                func has(_ words: String...) -> Bool { words.contains { type.contains($0) } }
                self = if has("spreadsheet", "excel", "csv") || path.contains("/spreadsheets/") { .sheet }
                    else if has("presentation", "powerpoint") || path.contains("/presentation/") { .slides }
                    else if has("google-apps.document", "wordprocessing", "msword", "text/") || path.contains("/document/") { .document }
                    else if has("pdf") || path.lowercased().hasSuffix(".pdf") { .pdf }
                    else if has("google-apps.form") || path.contains("/forms/") { .form }
                    else if has("google-apps.folder") || path.contains("/folders/") { .folder }
                    else if has("image/", "google-apps.drawing", "google-apps.photo") { .image }
                    else if has("video/") { .video }
                    else { .other }
            }
        }

        var title: String
        var url: URL? = nil
        var kind: Kind = .other
    }
    var calendarURL: URL?
    /// Nil when it can't be told: no other guests, or the user's own address is a personal one.
    var audience: Audience? = nil
    /// The other organizations in the meeting, for "External · northwind.com".
    var externalDomains: [String] = []
    /// Google Calendar's colour for this event ("1"…"11"); nil when it uses the calendar's own.
    var colorID: String? = nil
    /// The colour Voilà itself last gave this event in Google Calendar (kept in a private
    /// property of the event). When it differs from `colorID`, the colour was picked by hand.
    var autoColorID: String? = nil
    /// The Google Calendar colour of this meeting's sort, when colouring by type is on (see
    /// `CalendarStore`): what the event should have in Google Calendar.
    var typeColorID: String? = nil
    /// The colour of the sort as picked in Voilà, which may be one Google Calendar doesn't have.
    var typeShadeID: String? = nil
    /// The recurring event this is one occurrence of.
    var seriesID: String? = nil

    /// A flight, train or hotel booking that Google added from a Gmail confirmation.
    var isReservation = false

    /// Nil only when the guest list is hidden, so there is nothing to tell the sort from. A
    /// mailing list counts as one guest: Google doesn't say how many people are behind it.
    var kind: Kind? {
        if isReservation || titled(.travel) { return .travel }
        if audience != .outside, titled(.pause) { return .pause }
        if titled(.personal) || syncMarker != nil { return .personal }
        if isFocusBlock { return .focus }
        let others = attendees.filter { !$0.isSelf }.count
        if others == 0 {
            // Invited by someone else, yet alone on the list: the organizer hid the guests.
            let invited = attendees.contains(where: \.isSelf) && organizer != nil && organizer != "You"
            return invited ? nil : .focus
        }
        if audience == .outside { return .external }
        if others == 1 { return .oneOnOne }
        return seriesID != nil ? .recurringTeam : .oneOffTeam
    }

    /// Whether the title has one of the words (or phrases) of that sort.
    private func titled(_ kind: Kind) -> Bool {
        let words = Self.words(in: title)
        return kind.words.contains { word in
            let wanted = Self.words(in: word)
            return !wanted.isEmpty && wanted.allSatisfy(words.contains)
        }
    }

    /// Marked "free" in Google Calendar: it doesn't keep you busy.
    var isFree = false
    /// One of Google Calendar's own Focus time events.
    var isFocusTime = false
    /// On a block Voilà created to hold free time: its times and title as Voilà last set them.
    var focusMarker: String? = nil

    /// On a block that holds time for a task (dragged onto the calendar): the task's id.
    var taskID: String? = nil

    /// On a block copied from the other Google account (Settings ▸ Sync): the source event,
    /// and the times and title as Voilà last set them.
    var syncMarker: String? = nil
    /// An all-day event: only ever one read or copied by Sync.
    var isAllDay = false
    /// Google's visibility of the event ("private", "public"), nil for the calendar's default.
    var syncVisibility: String? = nil
    /// The event of the other account this block stands for.
    var syncSource: String? { syncMarker?.split(separator: "|", maxSplits: 1).first.map(String.init) }
    /// A copied block still as Voilà left it. Moved or renamed, it is the user's.
    func isOwnSyncBlock(for source: String) -> Bool {
        guard !hasGuests, let syncMarker else { return false }
        if syncMarker == Self.syncMarker(source: source, start: start, end: end, title: title, allDay: isAllDay) { return true }
        guard isAllDay else { return false }
        // An all-day block marked by an earlier version, with the instants of midnight in the
        // time zone the Mac was in then: the same days read in another zone are other instants.
        // Still Voilà's when it lasts as long, starts within a day of here and is named the same.
        let parts = syncMarker.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false)
        let span = parts.count == 3 ? parts[1].split(separator: "-").compactMap { Double($0) } : []
        guard parts.count == 3, String(parts[0]) == source, String(parts[2]) == title, span.count == 2 else { return false }
        let days = { (seconds: TimeInterval) in (seconds / 86400).rounded() }
        return days(span[1] - span[0]) == days(end.timeIntervalSince(start))
            && abs(span[0] - start.timeIntervalSince1970) <= 26 * 3600
    }

    /// An all-day block is marked with its days, not instants: the days are the same wherever
    /// the Mac is, while "midnight" is another instant in every time zone.
    static func syncMarker(source: String, start: Date, end: Date, title: String, allDay: Bool = false) -> String {
        allDay ? "\(source)|\(dayString(start))~\(dayString(end))|\(title)"
               : "\(source)|\(Int(start.timeIntervalSince1970))-\(Int(end.timeIntervalSince1970))|\(title)"
    }

    /// Time held for focus, whoever made the block: Voilà, Google's Focus time, or an event
    /// named so ("Focus time"). Such a block holds free time; it doesn't count as a meeting.
    var isFocusBlock: Bool { focusMarker != nil || isFocusTime || titled(.focus) }
    /// One of Voilà's blocks, still as Voilà left it. Moved or renamed, it is the user's.
    /// A block that has gained guests is a meeting: never Voilà's to move or delete.
    var isOwnFocusBlock: Bool { !hasGuests && focusMarker == Self.focusMarker(start: start, end: end, title: title) }

    static func focusMarker(start: Date, end: Date, title: String) -> String {
        "\(Int(start.timeIntervalSince1970))-\(Int(end.timeIntervalSince1970))|\(title)"
    }

    /// "Déjeuner d'équipe" → ["dejeuner", "d", "equipe"]: whole words, without case or accents,
    /// so "vol" is not found in "Volume review".
    private static func words(in text: String) -> Set<String> {
        Set(text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty })
    }

    /// Set when the user lets Voilà replace colours already on events, and this one has a sort.
    var replacesOwnColor = false
    /// True when the event's colour in Google Calendar was chosen by the user, not by Voilà,
    /// and is to be kept.
    var hasOwnColor: Bool { colorID != nil && colorID != autoColorID && !replacesOwnColor }
    /// The colour to draw: one picked by hand wins, then the colour of the meeting's sort.
    var shownColorID: String? { hasOwnColor ? colorID : (typeShadeID ?? colorID) }

    /// Distinguishes a rescheduled meeting from its earlier slot.
    var occurrenceKey: String { "\(id)@\(Int(start.timeIntervalSince1970))" }
    var duration: TimeInterval { end.timeIntervalSince(start) }

    /// The time these meetings take of a day: where two overlap, that time counts once.
    static func occupied(_ meetings: [Meeting]) -> TimeInterval {
        var total: TimeInterval = 0
        var until = Date.distantPast
        for meeting in meetings.sorted(by: { $0.start < $1.start }) where meeting.end > until {
            total += meeting.end.timeIntervalSince(max(meeting.start, until))
            until = meeting.end
        }
        return total
    }
    var isDeclined: Bool { myResponse == .declined }
    /// "Prep", "Prep: Roadmap review", "Prep – demo"… (but not "Prepare" or "Preparation").
    var isPrep: Bool {
        let lower = title.lowercased()
        guard lower.hasPrefix("prep") else { return false }
        return lower.dropFirst(4).first.map { !$0.isLetter } ?? true
    }
    /// What the prep is for: the title without "Prep" and punctuation, lowercased.
    var prepSubject: String {
        guard isPrep else { return "" }
        return title.dropFirst(4).lowercased()
            .trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
            .replacingOccurrences(of: "^for\\s+", with: "", options: .regularExpression)
    }
    /// False for a block on your own calendar with nobody else in it.
    var hasGuests: Bool { attendees.contains { !$0.isSelf } }

    /// True when the user is a guest with a reply of their own to give (not a block of their own).
    var canReply: Bool { hasGuests && attendees.contains(where: \.isSelf) }

    mutating func setMyResponse(_ response: Response) {
        myResponse = response
        for index in attendees.indices where attendees[index].isSelf { attendees[index].response = response }
    }

    func isOngoing(at date: Date) -> Bool { start <= date && date < end }
    func attendees(_ response: Response) -> [Attendee] { attendees.filter { $0.response == response } }

    var timeRange: String {
        "\(start.formatted(date: .omitted, time: .shortened)) – \(end.formatted(date: .omitted, time: .shortened))"
    }
}

extension Meeting {
    /// Nil for anything that isn't a timed event of the day: all-day events, cancelled events,
    /// working locations and out-of-office. Focus time and the bookings Google adds from Gmail
    /// are kept: they are blocks of the day like any other.
    init?(_ event: GEvent) { self.init(event, allDay: false) }

    /// "2026-12-24", in the Mac's time zone: how Google dates all-day events.
    private static let dayFormat: DateFormatter = {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd"
        format.timeZone = .autoupdatingCurrent   // follows the Mac when it changes time zone
        return format
    }()
    static func dayString(_ date: Date) -> String { dayFormat.string(from: date) }

    /// With `allDay`, the all-day events instead of the timed ones (Settings ▸ Sync copies
    /// them; nothing else in Voilà shows them): from midnight to midnight.
    init?(_ event: GEvent, allDay: Bool) {
        guard event.status != "cancelled",
              ["default", "focusTime", "fromGmail"].contains(event.eventType ?? "default") else { return nil }
        let from = allDay ? event.start?.date.flatMap(Self.dayFormat.date(from:)) : event.start?.dateTime.flatMap(ISO8601.parse)
        let to = allDay ? event.end?.date.flatMap(Self.dayFormat.date(from:)) : event.end?.dateTime.flatMap(ISO8601.parse)
        guard let start = from, let end = to, end > start else { return nil }
        isAllDay = allDay
        syncVisibility = event.visibility

        let people = (event.attendees ?? []).filter { $0.resource != true }
        id = event.id
        let summary = (event.summary ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        title = summary.isEmpty ? "(No title)" : summary
        self.start = start
        self.end = end
        topics = MeetingText.topics(fromHTML: event.description)
        let place = event.location?.trimmingCharacters(in: .whitespacesAndNewlines)
        location = (place?.isEmpty ?? true) ? nil : place
        organizer = event.organizer.map { $0.isSelf == true ? "You" : Self.name(of: $0) }
        attendees = people.map {
            Attendee(name: $0.isSelf == true ? "You" : Self.name(of: $0),
                     response: Response(rawValue: $0.responseStatus ?? "") ?? .needsAction,
                     isSelf: $0.isSelf == true, domain: Self.domain(of: $0.email), email: $0.email)
        }
        myResponse = attendees.first(where: \.isSelf)?.response ?? .accepted
        link = MeetingLink.find(in: event)
        colorID = event.colorId
        autoColorID = event.extendedProperties?.personal?[GEvent.colorMarker]
        seriesID = event.recurringEventId
        isReservation = event.eventType == "fromGmail"
        isFocusTime = event.eventType == "focusTime"
        isFree = event.transparency == "transparent"
        focusMarker = event.extendedProperties?.personal?[GEvent.focusMarker]
        syncMarker = event.extendedProperties?.personal?[GEvent.syncMarker]
        taskID = event.extendedProperties?.personal?[GEvent.taskMarker]
        attachments = (event.attachments ?? []).compactMap(\.title)
        roomDeclined = (event.attendees ?? []).contains { $0.resource == true && $0.responseStatus == "declined" }
        let attached = Set((event.attachments ?? []).compactMap(\.fileUrl))
        links = MeetingText.links(inHTML: event.description).filter { file in
            guard let url = file.url else { return false }
            return url != link?.url && MeetingLink.service(for: url) == .other && !attached.contains(url.absoluteString)
        }
        files = (event.attachments ?? []).compactMap { attachment in
            guard let title = attachment.title else { return nil }
            let url = attachment.fileUrl.flatMap(URL.init(string:)).flatMap { $0.isWebLink ? $0 : nil }
            return File(title: title, url: url, kind: .init(mimeType: attachment.mimeType, url: url))
        }
        calendarURL = event.htmlLink.flatMap(URL.init(string:)).flatMap { $0.isWebLink ? $0 : nil }

        // Internal or external: compare the guests' email domains with the user's own, and with
        // the other domains the user counts as internal (Meetings settings).
        let alsoInternal = Self.internalDomains
        let mine = attendees.first(where: \.isSelf)?.domain
            ?? (event.organizer?.isSelf == true ? Self.domain(of: event.organizer?.email) : nil)
        // The organizer counts too: a meeting set on an outside calendar (an analyst firm's
        // booking address, a customer's shared calendar) is external even when every guest
        // listed is a colleague. Google's own calendar addresses (a secondary or resource
        // calendar) say nothing about who that is.
        let host = event.organizer?.isSelf == true ? nil
            : Self.domain(of: event.organizer?.email).flatMap { $0.hasSuffix("calendar.google.com") ? nil : $0 }
        let others = attendees.filter { !$0.isSelf }.compactMap(\.domain) + (host.map { [$0] } ?? [])
        if let mine, !Self.personalDomains.contains(mine), !others.isEmpty {
            var seen = Set<String>()
            func isOutside(_ domain: String) -> Bool {
                domain != mine && !alsoInternal.contains { HostMatch.matches(domain, $0) }
            }
            externalDomains = others.filter { isOutside($0) && seen.insert($0).inserted }
            for index in attendees.indices {
                attendees[index].isExternal = attendees[index].domain.map(isOutside) ?? false
            }
            audience = externalDomains.isEmpty ? .inside : .outside
        }
    }

    /// Email domains counted as internal on top of the user's own (a sister company, a domain
    /// kept after a merger…), as typed in the Meetings settings. Subdomains are included.
    static var internalDomains: [String] {
        UserDefaults.standard.stringArray(forKey: "internalDomains") ?? []
    }

    /// "@Mode.com, modeanalytics.com" → ["mode.com", "modeanalytics.com"].
    static func parseDomains(_ text: String) -> [String] {
        var seen = Set<String>()
        return text.lowercased()
            .components(separatedBy: CharacterSet(charactersIn: ",; \n\t"))
            .map { String($0.split(separator: "@").last ?? "").trimmingCharacters(in: CharacterSet(charactersIn: ".")) }
            .filter { $0.contains(".") && seen.insert($0).inserted }
    }

    /// With a personal address there is no "own organization" to compare with.
    fileprivate static let personalDomains: Set<String> = [
        "gmail.com", "googlemail.com", "outlook.com", "hotmail.com", "live.com", "yahoo.com", "icloud.com", "me.com",
    ]

    /// "Jane@Acme.com" → "acme.com"; nil for Google's group and room calendars.
    private static func domain(of email: String?) -> String? {
        guard let domain = email?.split(separator: "@").last?.lowercased(), email?.contains("@") == true,
              !domain.hasSuffix("calendar.google.com") else { return nil }
        return domain
    }

    /// "Display Name", or "jane.doe@x.com" → "Jane Doe" when Google gives no name.
    private static func name(of person: GEvent.Person) -> String {
        if let name = person.displayName?.trimmingCharacters(in: .whitespaces), !name.isEmpty { return name }
        guard let local = person.email?.split(separator: "@").first else { return "Someone" }
        return local.split(whereSeparator: { ".-_".contains($0) }).map { $0.capitalized }.joined(separator: " ")
    }
}

/// The colours a type of event can have, ordered by hue. Eleven are the colours Google
/// Calendar offers for an event (ids "1"…"11", `google` is the id itself). The others exist in
/// Voilà only: Google Calendar gets the closest of its eleven, named by `google`.
enum EventColor {
    static let all: [(id: String, name: String, hex: UInt32, google: String)] = [
        ("radicchio", "Radicchio", 0xAD1457, "11"), ("11", "Tomato", 0xD50000, "11"),
        ("cherry", "Cherry Blossom", 0xD81B60, "4"), ("4", "Flamingo", 0xE67C73, "4"),
        ("6", "Tangerine", 0xF4511E, "6"), ("pumpkin", "Pumpkin", 0xEF6C00, "6"),
        ("mango", "Mango", 0xF09300, "5"), ("5", "Banana", 0xF6BF26, "5"),
        ("citron", "Citron", 0xE4C441, "5"), ("avocado", "Avocado", 0xC0CA33, "2"),
        ("pistachio", "Pistachio", 0x7CB342, "2"), ("2", "Sage", 0x33B679, "2"),
        ("10", "Basil", 0x0B8043, "10"), ("eucalyptus", "Eucalyptus", 0x009688, "10"),
        ("7", "Peacock", 0x039BE5, "7"), ("cobalt", "Cobalt", 0x4285F4, "7"),
        ("9", "Blueberry", 0x3F51B5, "9"), ("1", "Lavender", 0x7986CB, "1"),
        ("wisteria", "Wisteria", 0xB39DDB, "1"), ("amethyst", "Amethyst", 0x9E69AF, "3"),
        ("3", "Grape", 0x8E24AA, "3"), ("cocoa", "Cocoa", 0x795548, "8"),
        ("birch", "Birch", 0xA79B8E, "8"), ("8", "Graphite", 0x616161, "8"),
    ]

    /// Events without a colour of their own use the calendar's colour; that isn't readable with
    /// the events-only permission, so they get Google's default calendar blue (Peacock).
    static func hex(_ id: String?) -> UInt32 {
        all.first { $0.id == id }?.hex ?? 0x039BE5
    }

    static func name(_ id: String) -> String { all.first { $0.id == id }?.name ?? "" }

    /// The Google Calendar colour ("1"…"11") written for a colour of this list.
    static func googleID(_ id: String) -> String? { all.first { $0.id == id }?.google }
}

/// Where the meeting happens online, and how to open it in the matching app.
struct MeetingLink: Hashable {
    enum Service: String {
        case meet = "Google Meet", zoom = "Zoom", teams = "Microsoft Teams", webex = "Webex", other = "Meeting"
    }

    var url: URL
    var service: Service

    var joinTitle: String { service == .other ? "Join Meeting" : "Join \(service.rawValue)" }

    /// Conference data first (Meet and calendar add-ons), then known providers in the location
    /// and description, then any link in the location, then a link the description itself
    /// presents as the way in ("Click to join the meeting: https://…").
    static func find(in event: GEvent) -> MeetingLink? {
        // Only web links are ever opened: an invite can't make Join launch another kind of URL.
        let video = event.conferenceData?.entryPoints?.first { $0.entryPointType == "video" }?.uri
        if let url = (video ?? event.hangoutLink).flatMap(URL.init(string:)), url.isWebLink {
            return MeetingLink(url: url, service: service(for: url))
        }
        let urls = Self.urls(in: event.location) + Self.urls(in: event.description)
        if let known = urls.first(where: { service(for: $0) != .other }) {
            return MeetingLink(url: known, service: service(for: known))
        }
        return (Self.urls(in: event.location).first ?? MeetingText.joinURL(inHTML: event.description))
            .map { MeetingLink(url: $0, service: .other) }
    }

    static func service(for url: URL) -> Service {
        let host = url.host()?.lowercased() ?? ""
        func on(_ domains: String...) -> Bool { domains.contains { HostMatch.matches(host, $0) } }
        if host == "meet.google.com" { return .meet }
        if on("zoom.us", "zoom.com", "zoomgov.com") { return .zoom }
        if on("teams.microsoft.com", "teams.live.com") { return .teams }
        if on("webex.com") { return .webex }
        return .other
    }

    private static func urls(in text: String?) -> [URL] {
        guard let text, let detector = MeetingText.linkDetector
        else { return [] }
        // Descriptions are HTML: read hrefs and visible links alike.
        let plain = text.replacingOccurrences(of: "&amp;", with: "&")
        return detector.matches(in: plain, range: NSRange(plain.startIndex..., in: plain))
            .compactMap(\.url)
            .filter(\.isWebLink)
    }

    /// The URL that opens straight in the installed app (Zoom, Teams), else the web link.
    var launchURL: URL {
        let candidate: URL? = switch service {
        case .zoom: zoomAppURL
        case .teams: teamsAppURL
        default: nil
        }
        if let candidate, NSWorkspace.shared.urlForApplication(toOpen: candidate) != nil { return candidate }
        return url
    }

    /// A Meet link goes to the Google Meet web app when it is installed from the default browser
    /// (Chrome, Edge, Brave…), so the call gets its own window and Dock icon; everything else,
    /// and Meet when another browser is the default, opens as before.
    func open() {
        // The web app's own bundle ignores a URL handed to it and shows its start page, so the
        // browser is asked to open the app at the link: a second instance passes the request
        // to the one already running and exits (it is simply the launch when none is running).
        guard service == .meet, let app = Self.meetWebApp().flatMap(Bundle.init(url:)),
              let appID = app.object(forInfoDictionaryKey: "CrAppModeShortcutID") as? String,
              let browserID = app.object(forInfoDictionaryKey: "CrBundleIdentifier") as? String,
              let browser = NSWorkspace.shared.urlForApplication(withBundleIdentifier: browserID),
              // Only when that browser is the default one: Join never picks a browser for you.
              let preferred = NSWorkspace.shared.urlForApplication(toOpen: url),
              Bundle(url: preferred)?.bundleIdentifier == browserID
        else {
            NSWorkspace.shared.open(launchURL)
            return
        }
        let url = url
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        config.arguments = ["--app-id=\(appID)", "--app-launch-url-for-shortcuts-menu-item=\(url.absoluteString)"]
        NSWorkspace.shared.openApplication(at: browser, configuration: config) { _, error in
            if error != nil { DispatchQueue.main.async { NSWorkspace.shared.open(url) } }
        }
    }

    /// The installed web app whose start page is on meet.google.com. Chromium browsers keep
    /// these in `~/Applications/<Browser> Apps`, each with its start URL in its Info.plist;
    /// looked up on every Join, so installing or removing the app needs no relaunch.
    static func meetWebApp() -> URL? {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.appending(path: "Applications")
        func contents(_ dir: URL) -> [URL] {
            (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        }
        let top = contents(home)
        let apps = (top + top.filter { $0.pathExtension != "app" && $0.hasDirectoryPath }.flatMap(contents))
            .filter { $0.pathExtension == "app" }
        return apps.first { app in
            guard let start = Bundle(url: app)?.object(forInfoDictionaryKey: "CrAppModeShortcutURL") as? String
            else { return false }
            return URL(string: start)?.host()?.lowercased() == "meet.google.com"
        }
    }

    /// https://acme.zoom.us/j/123?pwd=abc → zoommtg://acme.zoom.us/join?action=join&confno=123&pwd=abc
    private var zoomAppURL: URL? {
        guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false), let host = comps.host else { return nil }
        let parts = comps.path.split(separator: "/")
        guard parts.count >= 2, ["j", "w", "s"].contains(parts[0]), parts[1].allSatisfy(\.isNumber) else { return nil }
        var app = URLComponents()
        app.scheme = "zoommtg"
        app.host = host
        app.path = "/join"
        app.queryItems = [.init(name: "action", value: "join"), .init(name: "confno", value: String(parts[1]))]
            + (comps.queryItems ?? []).filter { ["pwd", "tk", "zak"].contains($0.name) }
        return app.url
    }

    /// https://teams.microsoft.com/l/meetup-join/… → msteams:/l/meetup-join/…
    private var teamsAppURL: URL? {
        guard url.host()?.lowercased() == "teams.microsoft.com",
              var comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              comps.path.hasPrefix("/l/") else { return nil }
        comps.scheme = "msteams"
        comps.host = nil
        return comps.url
    }
}

enum HostMatch {
    /// True for the domain itself and its subdomains only: "acme.zoom.us" is on "zoom.us",
    /// "notzoom.us" is not. (A plain suffix test would let look-alike domains pass as the service.)
    static func matches(_ host: String, _ domain: String) -> Bool {
        host == domain || host.hasSuffix("." + domain)
    }
}

extension URL {
    /// Only encrypted web links are shown and opened: not another kind of URL, and not plain
    /// http, which anyone on the network could redirect.
    var isWebLink: Bool { scheme?.lowercased() == "https" }
}

enum MeetingText {
    /// Built once: every event's description goes through them.
    static let linkDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
    static let anchor = try? NSRegularExpression(pattern: "<a\\b[^>]*href=[\"']([^\"']+)[\"'][^>]*>(.*?)</a>",
                                                 options: [.caseInsensitive, .dotMatchesLineSeparators])

    /// Words that introduce the meeting's link in an invite written by hand or by a booking tool.
    private static let joinCues = ["join", "meeting link", "meeting url", "connect to the meeting", "attend the meeting",
                                   "enter the meeting", "access the meeting", "launch meeting", "start the meeting"]

    /// The link a description presents as the way into the meeting, for providers Voilà doesn't
    /// know by name: either a link labelled "Join…" or a URL that follows such words closely.
    /// Other links in a description (documents, agendas) are left alone.
/// The links of a description, in order, each once: `<a href>` ones with their own words
    /// as title, then addresses written out in full.
    static func links(inHTML html: String?) -> [Meeting.File] {
        guard let html, !html.isEmpty else { return [] }
        var found: [Meeting.File] = []
        var seen = Set<String>()
        func add(_ string: String, title: String?) {
            let cleaned = string.replacingOccurrences(of: "&amp;", with: "&")
            guard let url = URL(string: cleaned), url.isWebLink, seen.insert(url.absoluteString).inserted, found.count < 12 else { return }
            var words = (title ?? "").replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                .replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&nbsp;", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            // "here", or the address itself, says nothing: name the site and the end of the path.
            if words.count < 5 || words.lowercased().hasPrefix("http") {
                let last = url.pathComponents.last { $0 != "/" && $0 != "edit" && $0 != "view" } ?? ""
                words = [url.host()?.replacingOccurrences(of: "www.", with: ""), last.count > 28 ? nil : last]
                    .compactMap(\.self).filter { !$0.isEmpty }.joined(separator: " · ")
            }
            let kind = Meeting.File.Kind(mimeType: nil, url: url)
            found.append(Meeting.File(title: words, url: url, kind: kind == .other ? .link : kind))
        }
        var rest = html
        if let anchor = MeetingText.anchor {
            for match in anchor.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
                guard let href = Range(match.range(at: 1), in: html), let label = Range(match.range(at: 2), in: html) else { continue }
                add(String(html[href]), title: String(html[label]))
            }
            rest = anchor.stringByReplacingMatches(in: html, range: NSRange(html.startIndex..., in: html), withTemplate: " ")
        }
        if let detector = MeetingText.linkDetector {
            let plain = rest.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
            for match in detector.matches(in: plain, range: NSRange(plain.startIndex..., in: plain)) {
                if let url = match.url { add(url.absoluteString, title: nil) }
            }
        }
        return found
    }

        static func joinURL(inHTML html: String?) -> URL? {
        guard let html, !html.isEmpty else { return nil }
        func hasCue(_ text: String) -> Bool { joinCues.contains(where: text.lowercased().contains) }
        func web(_ string: String) -> URL? {
            guard let url = URL(string: string.replacingOccurrences(of: "&amp;", with: "&")),
                  url.isWebLink else { return nil }
            return url
        }
        // <a href="https://…">Join the meeting</a>
        if let anchor = MeetingText.anchor {
            for match in anchor.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
                guard let href = Range(match.range(at: 1), in: html), let label = Range(match.range(at: 2), in: html)
                else { continue }
                let text = html[label].replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                if hasCue(text), !text.lowercased().hasPrefix("http"), let url = web(String(html[href])) { return url }
            }
        }
        // "Click to join the meeting:\nhttps://…": the words come just before the URL.
        let text = html.replacingOccurrences(of: "(?i)<br\\s*/?>|</p>|</div>|</li>", with: "\n", options: .regularExpression)
            .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&nbsp;", with: " ")
        guard let detector = MeetingText.linkDetector else { return nil }
        for match in detector.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text), let url = match.url, url.isWebLink
            else { continue }
            let before = text[..<range.lowerBound].suffix(90)
            // Only the sentence leading up to the link counts, not an earlier paragraph.
            let lead = before.components(separatedBy: "\n\n").last ?? ""
            if hasCue(lead) { return url }
        }
        return nil
    }

    /// Lines from which an invite is only dial-in details added by the conferencing tool.
    private static let boilerplate = [
        "is inviting you to a scheduled zoom meeting", "join zoom meeting", "microsoft teams meeting",
        "microsoft teams need help", "join with google meet", "join the meeting now", "-::~:~::~",
        "──────────", "________________", "join webex meeting",
    ]

    /// Google returns descriptions as light HTML: keep the text and line breaks, drop the tags
    /// and whatever the conferencing tool appended.
    static func topics(fromHTML html: String?) -> String {
        guard var text = html, !text.isEmpty else { return "" }
        for (pattern, replacement) in [("(?i)<br\\s*/?>|</p>|</div>|</li>|</h[1-6]>|</tr>", "\n"), ("(?i)<li[^>]*>", "• "),
                                       ("<[^>]+>", "")] {
            text = text.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        for (entity, char) in ["&nbsp;": " ", "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'"] {
            text = text.replacingOccurrences(of: entity, with: char)
        }
        var lines: [String] = []
        for line in text.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if boilerplate.contains(where: trimmed.lowercased().contains) { break }
            if trimmed.isEmpty && (lines.last?.isEmpty ?? true) { continue }   // collapse blank runs
            lines.append(trimmed)
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
