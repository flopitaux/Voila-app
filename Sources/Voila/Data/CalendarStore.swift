import Foundation
import Observation

/// The optional second and third time zones of the Meetings settings.
enum SecondTimeZone {
    static let key = "secondTimeZone"
    /// Where each extra zone is stored: the second, then the third.
    static let keys = [key, "thirdTimeZone"]

    /// The zones as stored (none, one or two), for views that don't have the store at hand.
    static var extras: [TimeZone] {
        keys.compactMap { UserDefaults.standard.string(forKey: $0).flatMap(TimeZone.init(identifier:)) }
    }

    /// Time zone → country code ("Asia/Kolkata" → "IN"), from the system's own table.
    static let countries: [String: String] = {
        guard let table = try? String(contentsOfFile: "/usr/share/zoneinfo/zone.tab", encoding: .utf8) else { return [:] }
        var result: [String: String] = [:]
        for line in table.split(separator: "\n") where !line.hasPrefix("#") {
            let fields = line.split(separator: "\t")
            if fields.count >= 3 { result[String(fields[2])] = String(fields[0]) }
        }
        return result
    }()

    /// The flag of the zone's country ("🇮🇳"); nil for a zone that belongs to none (UTC).
    static func flag(_ zone: TimeZone) -> String? {
        guard let country = countries[zone.identifier], country.count == 2 else { return nil }
        let scalars = country.unicodeScalars.compactMap { UnicodeScalar(0x1F1E6 + $0.value - 65) }
        return scalars.count == 2 ? String(String.UnicodeScalarView(scalars)) : nil
    }

    /// The zones offered in the menu, west to east.
    static let choices: [(city: String, id: String)] = [
        ("Honolulu", "Pacific/Honolulu"), ("Los Angeles", "America/Los_Angeles"), ("Denver", "America/Denver"),
        ("Chicago", "America/Chicago"), ("New York", "America/New_York"), ("São Paulo", "America/Sao_Paulo"),
        ("London", "Europe/London"), ("Paris", "Europe/Paris"), ("Tel Aviv", "Asia/Jerusalem"),
        ("Dubai", "Asia/Dubai"), ("Bangalore", "Asia/Kolkata"), ("Singapore", "Asia/Singapore"),
        ("Tokyo", "Asia/Tokyo"), ("Sydney", "Australia/Sydney"), ("Auckland", "Pacific/Auckland"),
    ]

    /// "America/Argentina/Buenos_Aires" → "Buenos Aires".
    static func city(of id: String) -> String {
        (id.split(separator: "/").last.map(String.init) ?? id).replacingOccurrences(of: "_", with: " ")
    }

    /// "🇫🇷 Paris (France Time)": the country's flag, the city and the zone's name.
    static func title(city: String, id: String) -> String {
        guard let zone = TimeZone(identifier: id) else { return city }
        let name = "\(city) (\(zone.localizedName(for: .shortGeneric, locale: .current) ?? zone.identifier))"
        return flag(zone).map { "\($0) \(name)" } ?? name
    }

    /// "CET", "GMT+5:30"…
    static func short(_ zone: TimeZone, at date: Date) -> String {
        zone.abbreviation(for: date) ?? zone.identifier
    }

    /// "17:00" in that zone.
    static func time(_ date: Date, in zone: TimeZone) -> String {
        var style = Date.FormatStyle(date: .omitted, time: .shortened)
        style.timeZone = zone
        return date.formatted(style)
    }
}

/// What the menu bar says about meetings.
enum MeetingStatus: Equatable {
    /// A meeting is on: minutes until it ends.
    case ongoing(minutesLeft: Int)
    /// Minutes until the next meeting later today.
    case upcoming(minutes: Int)
}

/// Meetings of today and the coming days from the primary Google Calendar.
@MainActor
@Observable
final class CalendarStore {
    private let api: CalendarAPI
    private let auth: GoogleAuth
    /// The other Google account, whose events are copied as blocks (Settings ▸ Sync), and its calendar.
    private let syncAuth: GoogleAuth
    private let sourceAPI: CalendarAPI

    /// How many days after today are loaded, and can be browsed in the Today view.
    static let daysAhead = 14

    /// Timed meetings from the start of today to the end of the last loaded day, by start time.
    private(set) var meetings: [Meeting] = []
    private(set) var hasLoaded = false
    /// Shown inline in the Today view (background refreshes never raise a banner).
    private(set) var errorMessage: String?

    // MARK: Settings (Meetings menu)

    /// How long before the start the card appears: 0 = at start time, nil = never.
    private(set) var reminderLead: TimeInterval? = {
        let stored = UserDefaults.standard.object(forKey: "meetingReminderLead") as? Double ?? 0
        return stored < 0 ? nil : stored
    }()
    /// Which replies of yours keep a meeting on screen. Hidden meetings are ignored everywhere.
    private(set) var showDeclined = UserDefaults.standard.bool(forKey: "showDeclinedMeetings")
    private(set) var showUnanswered = UserDefaults.standard.object(forKey: "showUnansweredMeetings") as? Bool ?? true
    private(set) var showTentative = UserDefaults.standard.object(forKey: "showTentativeMeetings") as? Bool ?? true

    static let reminderChoices: [(title: String, lead: TimeInterval?)] = [
        ("At Start Time", 0), ("1 Minute Before", 60), ("2 Minutes Before", 120), ("5 Minutes Before", 300),
        ("10 Minutes Before", 600), ("Never", nil),
    ]

    func setReminderLead(_ lead: TimeInterval?) {
        reminderLead = lead
        UserDefaults.standard.set(lead ?? -1, forKey: "meetingReminderLead")
        onChange?()   // re-arm the next card
    }

    func setShow(_ response: Meeting.Response, _ show: Bool) {
        switch response {
        case .declined: showDeclined = show; UserDefaults.standard.set(show, forKey: "showDeclinedMeetings")
        case .needsAction: showUnanswered = show; UserDefaults.standard.set(show, forKey: "showUnansweredMeetings")
        case .tentative: showTentative = show; UserDefaults.standard.set(show, forKey: "showTentativeMeetings")
        case .accepted: break
        }
        onChange?()
    }

    /// Extra email domains counted as internal. Meetings are sorted again on the next load.
    private(set) var internalDomains = Meeting.internalDomains

    func setInternalDomains(_ domains: [String]) {
        internalDomains = domains
        UserDefaults.standard.set(domains, forKey: "internalDomains")
        Task { await refresh() }
    }

    /// The second and third time zones shown next to the local one (timeline hours, card
    /// times): one id per slot, nil for none.
    private(set) var extraTimeZoneIDs: [String?] = SecondTimeZone.keys.map { UserDefaults.standard.string(forKey: $0) }
    var extraTimeZones: [TimeZone] { extraTimeZoneIDs.compactMap { $0.flatMap(TimeZone.init(identifier:)) } }

    /// `slot` 0 is the second time zone, 1 the third.
    func setExtraTimeZone(_ id: String?, slot: Int) {
        extraTimeZoneIDs[slot] = id
        UserDefaults.standard.set(id, forKey: SecondTimeZone.keys[slot])
    }

    // MARK: Colours by type

    /// Whether events are coloured by their sort (travel, break, 1:1…): in Voilà and, with
    /// the permission to change events, in Google Calendar too. Off until the user turns it on.
    private(set) var colorsByType = UserDefaults.standard.bool(forKey: "colorMeetingsByType")
    /// The colour of each sort: an id of `EventColor.all`.
    private(set) var typeColors: [Meeting.Kind: String] = Dictionary(uniqueKeysWithValues: Meeting.Kind.allCases.map {
        ($0, UserDefaults.standard.string(forKey: "meetingColor.\($0.rawValue)") ?? $0.defaultColorID)
    })

    func setColorsByType(_ on: Bool) {
        colorsByType = on
        UserDefaults.standard.set(on, forKey: "colorMeetingsByType")
        // Once on, there are colours of Voilà's to take away when it is turned off again.
        if on { UserDefaults.standard.set(true, forKey: Self.cleanupKey) }
        applyTypeColors()
        Task { await loadLaterMeetings(); await syncColors() }
    }

    /// Whether an event that already has a colour (picked by hand, or by another tool) takes
    /// the colour of its sort too. The colour it had is not kept anywhere.
    private(set) var replacesOwnColors = UserDefaults.standard.bool(forKey: "replaceOwnMeetingColors")

    func setReplacesOwnColors(_ on: Bool) {
        replacesOwnColors = on
        UserDefaults.standard.set(on, forKey: "replaceOwnMeetingColors")
        applyTypeColors()
        Task { await loadLaterMeetings(); await syncColors() }
    }

    func setColor(_ colorID: String, for kind: Meeting.Kind) {
        typeColors[kind] = colorID
        UserDefaults.standard.set(colorID, forKey: "meetingColor.\(kind.rawValue)")
        applyTypeColors()
        Task { await loadLaterMeetings(); await syncColors() }
    }

    /// The title words of the sorts recognized by their title (Travel, Break, Personal).
    private(set) var typeWords: [Meeting.Kind: [String]] = Dictionary(uniqueKeysWithValues:
        Meeting.Kind.allCases.filter { !$0.defaultWords.isEmpty }.map { ($0, $0.words) })

    /// "Lunch, no meeting time; Gym" → ["lunch", "no meeting time", "gym"]. An empty list
    /// brings the standard words back.
    func setWords(_ text: String, for kind: Meeting.Kind) {
        var seen = Set<String>()
        let words = text.lowercased().components(separatedBy: CharacterSet(charactersIn: ",;\n"))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
        UserDefaults.standard.set(words.isEmpty ? nil : words, forKey: "meetingWords.\(kind.rawValue)")
        Meeting.Kind.forgetWords()
        typeWords[kind] = kind.words
        applyTypeColors()
        Task { await loadLaterMeetings(); await syncColors() }
    }

    /// Gives every loaded meeting the colour of its sort, or none when the setting is off.
    private func applyTypeColors() {
        func apply(_ list: inout [Meeting]) {
            for index in list.indices {
                let shade = colorsByType ? list[index].kind.flatMap { typeColors[$0] } : nil
                list[index].typeShadeID = shade
                list[index].typeColorID = shade.flatMap(EventColor.googleID)
                // An event with no sort (hidden guest list) keeps its colour whatever the setting.
                list[index].replacesOwnColor = replacesOwnColors && list[index].typeColorID != nil
            }
        }
        apply(&meetings)
        apply(&laterMeetings)
    }

    /// How far ahead events are coloured in Google Calendar, from today.
    static let colorMonthsAhead = 6
    /// How often the events beyond the days on screen are read again.
    private static let laterInterval: TimeInterval = 60 * 60
    private static let cleanupKey = "meetingColorsToRemove"

    /// Events after the days shown in Voilà, up to six months ahead. They are never displayed:
    /// they are read only to be coloured in Google Calendar.
    @ObservationIgnored private var laterMeetings: [Meeting] = []
    @ObservationIgnored private var laterLoadedAt: Date?

    /// Reads the later events once an hour, and only while there are colours to set or remove.
    private func loadLaterMeetings() async {
        guard auth.isSignedIn, auth.hasReplyAccess,
              colorsByType || UserDefaults.standard.bool(forKey: Self.cleanupKey) else { return }
        if let laterLoadedAt, Date().timeIntervalSince(laterLoadedAt) < Self.laterInterval { return }
        let cal = Calendar.current
        let today = cal.startOfDay(for: .now)
        guard let from = cal.date(byAdding: .day, value: Self.daysAhead + 1, to: today),
              let to = cal.date(byAdding: .month, value: Self.colorMonthsAhead, to: today),
              let events = try? await api.events(from: from, to: to) else { return }
        // An event that began earlier is already among the days on screen.
        laterMeetings = events.compactMap(Meeting.init).filter { $0.start >= from }
        laterLoadedAt = .now
        applyTypeColors()
    }

    /// Where the colouring of Google Calendar stands, for the Colors settings.
    enum ColorSync: Equatable {
        case idle
        /// Writing colours: `done` of `total` changes made (a recurring meeting counts once).
        case running(done: Int, total: Int)
        /// Stopped before the end (offline, or Google asked to slow down); the next refresh carries on.
        case paused(left: Int)
        case upToDate(Date)
    }
    private(set) var colorSync: ColorSync = .idle

    /// Event and series ids → the colour written to them since launch ("" when it was removed),
    /// so nothing is written twice when Google doesn't show the change on an occurrence.
    @ObservationIgnored private var colorWrites: [String: String] = [:]
    @ObservationIgnored private var isSyncingColors = false

    /// Brings Google Calendar in line with the colours by type: sets the colour of events that
    /// have none, updates the ones Voilà coloured earlier, and removes those when the setting
    /// is off. An event whose colour was picked by hand is never touched.
    private func syncColors() async {
        guard auth.isSignedIn, auth.hasReplyAccess, hasLoaded, !isSyncingColors else { return }
        isSyncingColors = true
        defer { isSyncingColors = false }

        var writes: [(id: String, color: String?)] = []
        // The days of this week that are over are loaded too, but the past is never recoloured.
        let today = Calendar.current.startOfDay(for: .now)
        let mine = (meetings + laterMeetings).filter { !$0.hasOwnColor && $0.start >= today }
        for group in Dictionary(grouping: mine, by: { $0.seriesID ?? $0.id }).values {
            var pending = group.filter { $0.colorID != $0.typeColorID }
            guard !pending.isEmpty else { continue }
            // A recurring meeting is coloured once, as a whole, with the colour most of its
            // occurrences call for; an odd one out (a guest added that day) gets its own.
            if let series = group[0].seriesID {
                let common = Dictionary(grouping: group, by: { $0.typeColorID ?? "" })
                    .max { ($0.value.count, $0.key) < ($1.value.count, $1.key) }?.key ?? ""
                if colorWrites[series] != common, pending.contains(where: { ($0.typeColorID ?? "") == common }) {
                    writes.append((series, common.isEmpty ? nil : common))
                    pending.removeAll { ($0.typeColorID ?? "") == common }
                }
            }
            for meeting in pending where colorWrites[meeting.id] != (meeting.typeColorID ?? "") {
                writes.append((meeting.id, meeting.typeColorID))
            }
        }

        for (done, write) in writes.enumerated() {
            colorSync = .running(done: done, total: writes.count)
            do {
                try await api.setColor(eventID: write.id, colorID: write.color)
            } catch let error as CalendarError where error.isMissingScope {
                auth.setReplyAccess(false)
                colorSync = .idle
                return
            } catch let error as CalendarError where !error.isTransient {
                colorWrites[write.id] = write.color ?? ""   // this event can't be changed: don't ask again
                continue
            } catch {
                colorSync = .paused(left: writes.count - done)   // offline or throttled: the next refresh carries on
                return
            }
            colorWrites[write.id] = write.color ?? ""
            func note(_ list: inout [Meeting]) {
                for index in list.indices
                where (list[index].id == write.id || list[index].seriesID == write.id) && !list[index].hasOwnColor {
                    list[index].colorID = write.color
                    list[index].autoColorID = write.color
                }
            }
            note(&meetings)
            note(&laterMeetings)
        }
        colorSync = .upToDate(.now)
        // Everything Voilà coloured has been put back: nothing more to read ahead for.
        if !colorsByType, laterLoadedAt != nil {
            UserDefaults.standard.set(false, forKey: Self.cleanupKey)
            laterMeetings = []
            laterLoadedAt = nil   // turned on again, they are read afresh
        }
    }

    // MARK: Checks

    /// Which checks run on upcoming meetings (Settings ▸ Checks).
    private(set) var checks = CheckSettings.load()
    /// The issues the user said to ignore, by issue id.
    private(set) var ignoredIssues = Set(UserDefaults.standard.stringArray(forKey: "ignoredIssues") ?? [])

    func setChecks(_ settings: CheckSettings) {
        checks = settings
        settings.save()
    }

    func ignore(_ issue: MeetingIssue) {
        ignoredIssues.insert(issue.id)
        UserDefaults.standard.set(Array(ignoredIssues), forKey: "ignoredIssues")
    }

    func clearIgnoredIssues() {
        ignoredIssues = []
        UserDefaults.standard.removeObject(forKey: "ignoredIssues")
    }

    /// What is worth a look among the meetings the Today view lists, soonest first.
    func issues(now: Date = .now) -> [MeetingIssue] {
        MeetingChecks.issues(in: meetings.filter { shows($0.myResponse) }, settings: checks, ignored: ignoredIssues,
                             now: now, inHours: isInWorkingHours)
    }

    // MARK: Insights

    @ObservationIgnored private var insightsCache: (at: Date, meetings: [Meeting])?

    /// The Mac changed time zone, or its clock or the day changed: what was worked out from
    /// "today" and from local midnights is no longer right.
    func timeDidChange() {
        insightsCache = nil
    }

    /// The user's own address, as their calendar names it.
    var ownEmail: String? {
        // The primary calendar is usually named after its address, but it can be renamed.
        if let name = api.calendarName?.lowercased(), name.contains("@") { return name }
        return meetings.lazy.flatMap(\.attendees).first(where: \.isSelf)?.email?.lowercased()
    }

    /// Where this week and the last went, and the 1:1s of the last three months and the coming
    /// one. The calendar is read in pieces, nearest first; `update` gets the picture after each.
    func loadInsights(team: [Insights.Member], update: (Insights) -> Void) async {
        let now = Date()
        if isSample {
            var all = meetings
            // Sample 1:1s around today, so the demo has a history to show.
            func oneOnOne(_ name: String, _ address: String, days: Int) -> Meeting {
                let start = now.addingTimeInterval(Double(days) * 86_400)
                return Meeting(id: "o-\(address)\(days)", title: "1:1 with \(name.split(separator: " ")[0])", start: start,
                               end: start.addingTimeInterval(1800), topics: "", location: nil, organizer: name,
                               attendees: [Meeting.Attendee(name: "You", response: .accepted, isSelf: true, email: "you@acme.com"),
                                           Meeting.Attendee(name: name, response: .accepted, isSelf: false, email: "\(address)@acme.com")],
                               myResponse: .accepted, link: nil, attachments: [], calendarURL: nil, audience: .inside)
            }
            all += [oneOnOne("Sarah Lin", "sarah.lin", days: -7), oneOnOne("Maya Cohen", "maya.cohen", days: -10),
                    oneOnOne("Maya Cohen", "maya.cohen", days: 4), oneOnOne("Noah Kim", "noah.kim", days: -30),
                    oneOnOne("Arjun Patel", "arjun.patel", days: -40), oneOnOne("Arjun Patel", "arjun.patel", days: -26)]
            update(Insights.make(from: all, team: team, colors: typeColors, now: now))
            return
        }
        if let cache = insightsCache, now.timeIntervalSince(cache.at) < 600 {
            update(Insights.make(from: cache.meetings, team: team, colors: typeColors, now: now))
            return
        }
        // What is already loaded shows at once: this week, without last week to compare to.
        update(Insights.make(from: meetings, team: team, colors: typeColors, now: now, loaded: 0, readBack: 0))
        guard auth.isSignedIn, auth.hasCalendarAccess else { return }
        let cal = Calendar.current
        let weekStart = cal.dateInterval(of: .weekOfYear, for: now)?.start ?? cal.startOfDay(for: now)
        func day(_ offset: Int) -> Date { cal.date(byAdding: .day, value: offset, to: weekStart) ?? weekStart }
        // This week and the last, then the coming month, then back in time: four months, so the
        // last 60 days have 60 days before them to compare with.
        let reach = [7, 7, 37, 67, 97, 127]
        let pieces = [(day(-7), day(7)), (day(7), day(37)), (day(-37), day(-7)), (day(-67), day(-37)), (day(-97), day(-67)),
                      (day(-127), day(-97))]
        var read: [String: Meeting] = [:]
        var failed = false
        var reached = 0
        for (index, piece) in pieces.enumerated() {
            if Task.isCancelled { return }   // the window was closed
            guard let events = try? await api.events(from: piece.0, to: piece.1) else {
                failed = true
                continue
            }
            for meeting in events.compactMap({ Meeting($0) }) { read[meeting.occurrenceKey] = meeting }
            // A hole in what was read would show people as gone and totals too low: what comes
            // after a failed piece is neither counted as reaching further back nor kept.
            if !failed { reached = reach[index] }
            guard index < pieces.count - 1 else { break }
            update(Insights.make(from: Array(read.values), team: team, colors: typeColors, now: now,
                                 loaded: Double(index + 1) / Double(pieces.count), readBack: reached))
        }
        if !failed { insightsCache = (now, Array(read.values)) }
        // Always a last word, so nothing stays "loading". After a failure the picture is marked
        // as not complete (just short of 1), which keeps anyone from being listed as gone.
        update(Insights.make(from: Array(read.values), team: team, colors: typeColors, now: now,
                             loaded: failed ? 0.99 : 1, readBack: reached))
    }

    // MARK: Sync from another account

    /// Whether and how the other account's events are copied (Settings ▸ Sync).
    private(set) var sync = SyncSettings.load()
    /// The other account's address, once its calendar has been read.
    private(set) var syncAccountName = UserDefaults.standard.string(forKey: "syncAccountName")
    /// What the last pass did, for the Sync settings.
    enum SyncState: Equatable {
        case idle
        case running
        case upToDate(Date, blocks: Int)
        case failed(String)
    }
    private(set) var syncState: SyncState = .idle
    @ObservationIgnored private var isSyncingCopies = false
    /// Sample events of the "other account", for a demo.
    @ObservationIgnored private var sampleSource: [Meeting] = []
    @ObservationIgnored private var sampleBlocks: [Meeting] = []
    private static let syncCleanupKey = "syncBlocksToRemove"

    func setSync(_ settings: SyncSettings) {
        guard settings != sync else { return }
        sync = settings
        settings.save()
        // Once on, there are copied blocks to take away when it is turned off again.
        if settings.isOn { UserDefaults.standard.set(true, forKey: Self.syncCleanupKey) }
        Task {
            // A pass already under way works from the old settings: let it end, then apply these.
            while isSyncingCopies { try? await Task.sleep(for: .milliseconds(300)) }
            await syncCopies()
        }
    }

    /// Copies now, after the other account was connected.
    func syncNow() { Task { await syncCopies() } }

    /// Removes the upcoming copied blocks, before the other account is disconnected.
    func stopSync() async {
        var off = sync
        off.isOn = false
        sync = off
        off.save()
        while isSyncingCopies { try? await Task.sleep(for: .milliseconds(300)) }
        await syncCopies()
        syncAccountName = nil
        UserDefaults.standard.removeObject(forKey: "syncAccountName")
        syncState = .idle
    }

    /// Whether an event touches the working hours of a working day (Settings ▸ Focus).
    private func isInWorkingHours(_ event: Meeting) -> Bool {
        let cal = Calendar.current
        var day = cal.startOfDay(for: event.start)
        while day < event.end {
            if focus.weekdays.contains(cal.component(.weekday, from: day)) {
                if event.isAllDay { return true }
                if let hours = focus.hours(on: day, calendar: cal), event.start < hours.end, event.end > hours.start { return true }
            }
            guard let next = cal.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return false
    }

    /// Makes the user's calendar hold one block for each upcoming event of the other account:
    /// creates the missing ones, moves those whose event moved, removes those whose event is
    /// gone. Only blocks Voilà made, that haven't begun and that the user hasn't changed, are
    /// ever touched; and nothing is removed when the other calendar can't be read.
    private func syncCopies() async {
        guard hasLoaded, !isSyncingCopies, isSample || (auth.isSignedIn && auth.hasReplyAccess) else { return }
        let cleaning = !sync.isOn && UserDefaults.standard.bool(forKey: Self.syncCleanupKey)
        guard sync.isOn || cleaning else { return }
        guard isSample || !sync.isOn || syncAuth.isSignedIn else { return }
        isSyncingCopies = true
        defer { isSyncingCopies = false }
        syncState = .running

        let cal = Calendar.current
        let now = Date()
        let today = cal.startOfDay(for: now)
        let wantedEnd = cal.date(byAdding: .weekOfYear, value: sync.weeksAhead, to: today) ?? today
        let furthest = cal.date(byAdding: .weekOfYear, value: SyncSettings.maxWeeksAhead + 1, to: today) ?? today
        do {
            // The other account's upcoming events that keep you busy.
            var source: [Meeting] = []
            if sync.isOn {
                if isSample {
                    source = sampleSource
                } else {
                    let events = try await sourceAPI.events(from: now, to: wantedEnd)
                    source = events.compactMap { Meeting($0) }
                    if sync.allDay != .none { source += events.compactMap { Meeting($0, allDay: true) } }
                    if let name = sourceAPI.calendarName, name != syncAccountName {
                        syncAccountName = name
                        UserDefaults.standard.set(name, forKey: "syncAccountName")
                    }
                    // The same account twice would copy the calendar onto itself, block after block.
                    if let mine = api.calendarName, mine == sourceAPI.calendarName {
                        syncState = .failed("That is the account Voilà already uses. Connect a different one.")
                        return
                    }
                }
                // An event that already invites this account is on this calendar as itself: a block
                // on top of it would only double it. (A block made for one earlier is removed below,
                // like any block whose event is gone.)
                let mine = ownEmail
                // A free all-day event (a birthday) is copied, still free, only when all of them are.
                source = source.filter { event in
                    mine == nil || !event.attendees.contains { $0.email?.lowercased() == mine }
                }
                source = source.filter {
                    !$0.isDeclined && (!$0.isFree || ($0.isAllDay && sync.allDay == .all))
                        && $0.end > now && $0.start < wantedEnd
                        && $0.syncMarker == nil && $0.focusMarker == nil
                        && (sync.allHours || isInWorkingHours($0))
                }
            }
            // The blocks already on the user's calendar, however far ahead.
            var blocks = isSample ? sampleBlocks
                : try await api.events(from: today, to: furthest, privateProperty: "\(GEvent.syncFlag)=1")
                    .compactMap { Meeting($0) ?? Meeting($0, allDay: true) }
            blocks = blocks.filter { $0.syncMarker != nil }

            func remember(_ old: Meeting?, _ new: Meeting?) {
                localEdits += 1
                if let old {
                    meetings.removeAll { $0.occurrenceKey == old.occurrenceKey }
                    sampleBlocks.removeAll { $0.occurrenceKey == old.occurrenceKey }
                }
                guard let new else { return }
                if isSample { sampleBlocks.append(new) }
                // All-day blocks live on Google Calendar only: Voilà's day shows timed events.
                if new.start < loadedEnd, !new.isAllDay { upsert(new) }
            }
            func sample(_ event: Meeting, _ title: String) -> Meeting {
                var block = Meeting(id: "sync-\(event.id)", title: title, start: event.start, end: event.end, topics: "",
                                    location: nil, organizer: "You", attendees: [], myResponse: .accepted, link: nil,
                                    attachments: [], calendarURL: nil)
                block.syncMarker = Meeting.syncMarker(source: event.id, start: event.start, end: event.end, title: title,
                                                      allDay: event.isAllDay)
                block.syncVisibility = sync.visibility.google
                return block
            }
            let visibility = sync.visibility.google
            func wanted(_ event: Meeting, _ title: String) -> CalendarAPI.SyncBlock {
                .init(source: event.id, title: title, start: event.start, end: event.end, isAllDay: event.isAllDay,
                      isFree: event.isFree, visibility: visibility)
            }

            var changed = false
            var kept = 0
            var handled = Set<String>()
            for event in source {
                let title = sync.title(for: event)
                let existing = blocks.filter { $0.syncSource == event.id }
                handled.insert(event.id)
                guard let block = existing.first else {
                    let made = isSample ? sample(event, title)
                        : (event.isAllDay ? Meeting(try await api.createSyncBlock(wanted(event, title)), allDay: true)
                                          : Meeting(try await api.createSyncBlock(wanted(event, title))))
                    remember(nil, made)
                    changed = true
                    kept += 1
                    continue
                }
                kept += 1
                // One the user changed by hand is theirs; one that is right needs nothing.
                guard block.isOwnSyncBlock(for: event.id), block.start > now,
                      block.start != event.start || block.end != event.end || block.title != title
                        || block.isAllDay != event.isAllDay || block.isFree != event.isFree
                        || (block.syncVisibility ?? "default") != visibility else { continue }
                let changedBlock = try await isSample ? nil : api.updateSyncBlock(eventID: block.id, wanted(event, title))
                let moved = changedBlock.flatMap { event.isAllDay ? Meeting($0, allDay: true) : Meeting($0) }
                    ?? (isSample ? sample(event, title) : nil)
                remember(block, moved)
                changed = true
            }
            // Blocks whose event is gone, declined, or past the look-ahead. With Sync turned off,
            // every upcoming block goes, those the user moved or renamed included.
            for block in blocks {
                guard let origin = block.syncSource, !handled.contains(origin),
                      block.isOwnSyncBlock(for: origin) || !sync.isOn, block.start > now else { continue }
                if !isSample {
                    do { try await api.deleteEvent(eventID: block.id) }
                    catch let error as CalendarError where error.status == 404 || error.status == 410 {}   // already gone
                }
                remember(block, nil)
                changed = true
            }
            if !sync.isOn { UserDefaults.standard.set(false, forKey: Self.syncCleanupKey) }
            syncState = sync.isOn ? .upToDate(.now, blocks: kept) : .idle
            if changed {
                meetings.sort { $0.start < $1.start }
                applyTypeColors()
                onChange?()
            }
        } catch let error as CalendarError where error.isMissingScope {
            syncState = .failed("Voilà doesn't have the permission it needs. Connect the account again.")
        } catch AuthError.notSignedIn {
            syncState = .failed("The other account was disconnected. Connect it again.")
        } catch {
            if error is CancellationError || error is URLError { syncState = .idle; return }   // offline: next time
            syncState = .failed(error.localizedDescription)
        }
    }

    // MARK: Focus time

    /// When and where Voilà holds free time with focus blocks (Settings ▸ Focus).
    private(set) var focus = FocusSettings.load()
    /// The free time of this week and the next, and the blocks Voilà means to have.
    private(set) var focusPlan = FocusPlanner.Plan()
    /// Sample data: focus blocks are kept in memory, nothing is sent to Google.
    @ObservationIgnored private var isSample = false
    @ObservationIgnored private var isSyncingFocus = false

    func setFocus(_ settings: FocusSettings) {
        guard settings != focus else { return }
        focus = settings
        settings.save()
        // Once on, there are blocks of Voilà's to take away when it is turned off again.
        if settings.isOn { UserDefaults.standard.set(true, forKey: Self.focusCleanupKey) }
        Task { await syncFocus() }
    }

    /// How many blocks of Voilà's are ahead.
    private(set) var focusBlocksAhead = 0

    private static let focusCleanupKey = "focusBlocksToRemove"
    /// How often the events beyond the days on screen are read again for the focus blocks.
    private static let focusLaterInterval: TimeInterval = 15 * 60
    /// Events after the days shown in Voilà, up to the furthest the focus setting reaches. Never
    /// displayed: they tell where the later weeks are free, and hold Voilà's blocks there.
    @ObservationIgnored private var focusLater: [Meeting] = []
    @ObservationIgnored private var focusLaterAt: Date?

    /// The end of the weeks read for the focus blocks.
    private var focusEnd: Date {
        let cal = Calendar.current
        let week = cal.dateInterval(of: .weekOfYear, for: .now)?.start ?? cal.startOfDay(for: .now)
        return max(loadedEnd, cal.date(byAdding: .weekOfYear, value: FocusSettings.maxWeeksAhead, to: week) ?? loadedEnd)
    }

    /// Reads the later weeks every 15 minutes, and only while there are blocks to keep or remove.
    private func loadFocusLater() async {
        guard !isSample, focus.isOn || UserDefaults.standard.bool(forKey: Self.focusCleanupKey) else { return }
        if let focusLaterAt, Date().timeIntervalSince(focusLaterAt) < Self.focusLaterInterval { return }
        let from = loadedEnd
        guard let events = try? await api.events(from: from, to: focusEnd) else { return }
        focusLater = events.compactMap(Meeting.init).filter { $0.start >= from }
        focusLaterAt = .now
    }

    /// The end of the loaded days.
    private var loadedEnd: Date {
        let cal = Calendar.current
        return cal.date(byAdding: .day, value: Self.daysAhead + 1, to: cal.startOfDay(for: .now)) ?? .now
    }

    private struct FocusChanges {
        var remove: [Meeting] = []
        var move: [(block: Meeting, to: DateInterval)] = []
        var create: [DateInterval] = []
        /// Blocks in the right slot that are still plain events, from before Voilà created
        /// them with Google's "Focus time" type: each is replaced by one of that type.
        var convert: [Meeting] = []
        var isEmpty: Bool { remove.isEmpty && move.isEmpty && create.isEmpty && convert.isEmpty }
    }

    /// Compares the blocks Voilà should have with the ones it has. Only its own blocks that
    /// haven't begun and that the user hasn't changed are ever moved or removed.
    private func focusChanges(now: Date) -> FocusChanges {
        // Without the later weeks (not read yet, or offline), only the loaded days are judged.
        // After midnight a day can be in both lists until the later weeks are read again: a
        // block counted twice would look like a stray one and be deleted.
        let all = meetings + focusLater.filter { $0.start >= loadedEnd }
        focusPlan = FocusPlanner.plan(meetings: all, settings: focus, now: now,
                                      until: focusLaterAt == nil ? loadedEnd : focusEnd)
        var wanted = focus.isOn ? focusPlan.blocks : []
        var changes = FocusChanges()
        var loose: [Meeting] = []
        for block in all where block.isOwnFocusBlock && block.start > now {
            // Same slot and title: nothing to do.
            if block.title == focus.title, let index = wanted.firstIndex(where: { $0.start == block.start && $0.end == block.end }) {
                wanted.remove(at: index)
                if !isSample, !block.isFocusTime { changes.convert.append(block) }
            } else {
                loose.append(block)
            }
        }
        for block in loose {
            if let index = wanted.firstIndex(where: { $0.start < block.end && block.start < $0.end }) {
                changes.move.append((block, wanted.remove(at: index)))
            } else {
                changes.remove.append(block)
            }
        }
        changes.create = wanted
        return changes
    }

    /// Brings the focus blocks in line with the plan: in Google Calendar, or in memory only
    /// for the sample data.
    private func syncFocus() async {
        guard hasLoaded, !isSyncingFocus, isSample || (auth.isSignedIn && auth.hasReplyAccess) else { return }
        isSyncingFocus = true
        defer {
            isSyncingFocus = false
            focusBlocksAhead = (meetings + focusLater).filter { $0.focusMarker != nil && $0.end > .now }.count
        }
        await loadFocusLater()
        let changes = focusChanges(now: .now)
        let title = focus.title
        let shownUntil = loadedEnd
        var failed = false

        func drop(_ block: Meeting) {
            localEdits += 1
            meetings.removeAll { $0.occurrenceKey == block.occurrenceKey }
            focusLater.removeAll { $0.occurrenceKey == block.occurrenceKey }
        }
        // A block past the days on screen is kept aside: it is not for the Today view.
        func add(_ meeting: Meeting) {
            if meeting.start >= shownUntil {
                focusLater.removeAll { $0.occurrenceKey == meeting.occurrenceKey }
                focusLater.append(meeting)
            } else {
                upsert(meeting)
            }
        }
        func sample(_ slot: DateInterval) -> Meeting {
            var block = Meeting(id: "focus-\(Int(slot.start.timeIntervalSince1970))", title: title, start: slot.start, end: slot.end,
                                topics: "", location: nil, organizer: "You", attendees: [], myResponse: .accepted,
                                link: nil, attachments: [], calendarURL: nil)
            block.focusMarker = Meeting.focusMarker(start: slot.start, end: slot.end, title: title)
            return block
        }
        do {
            for block in changes.remove {
                if !isSample {
                    do { try await api.deleteEvent(eventID: block.id) }
                    catch let error as CalendarError where error.status == 404 || error.status == 410 {}   // already gone
                }
                drop(block)
            }
            // Google never changes an event's type: a plain block becomes a "Focus time" one
            // by creating the new block first, then deleting the old one.
            func replace(_ block: Meeting, at slot: DateInterval) async throws -> Bool {
                guard !isSample, !block.isFocusTime, api.offersFocusTime,
                      let made = try await api.createFocusTimeBlock(title: title, start: slot.start, end: slot.end)
                else { return false }
                if let made = Meeting(made) { add(made) }
                do { try await api.deleteEvent(eventID: block.id) }
                catch let error as CalendarError where error.status == 404 || error.status == 410 {}   // already gone
                drop(block)
                return true
            }
            for block in changes.convert {
                guard try await replace(block, at: DateInterval(start: block.start, end: block.end)) else { break }
            }
            for (block, slot) in changes.move {
                if try await replace(block, at: slot) { continue }
                let moved = isSample ? sample(slot)
                    : Meeting(try await api.moveFocusBlock(eventID: block.id, title: title, start: slot.start, end: slot.end))
                drop(block)
                if let moved { add(moved) }
            }
            for slot in changes.create {
                let made = isSample ? sample(slot)
                    : Meeting(try await api.createFocusBlock(title: title, start: slot.start, end: slot.end))
                if let made { add(made) }
            }
        } catch let error as CalendarError where error.isMissingScope {
            auth.setReplyAccess(false)
            failed = true
        } catch {
            failed = true   // offline, throttled or refused: what was done stays, the next refresh carries on
        }
        // Turned off and every block of Voilà's is gone: nothing more to read ahead for.
        if !focus.isOn, !failed, isSample || focusLaterAt != nil {
            UserDefaults.standard.set(false, forKey: Self.focusCleanupKey)
            focusLater = []
            focusLaterAt = nil
        }
        guard !changes.isEmpty else { return }
        meetings.sort { $0.start < $1.start }
        applyTypeColors()
        onChange?()
    }

    // MARK: - Time held for tasks

    /// Whether a task can be given a slot on the calendar (Settings ▸ General).
    private(set) var schedulesTasks = UserDefaults.standard.object(forKey: "scheduleTasks") as? Bool ?? true

    func setSchedulesTasks(_ on: Bool) {
        schedulesTasks = on
        UserDefaults.standard.set(on, forKey: "scheduleTasks")
    }

    /// The block that holds time for a task, if one is still ahead or on.
    func block(forTask id: String, now: Date = .now) -> Meeting? {
        meetings.first { $0.taskID == id && $0.end > now }
    }

    /// The next open slots of that length in your working hours, one per gap, soonest first.
    /// Focus blocks don't count as busy: a task is what that time is for.
    func freeSlots(of duration: TimeInterval, now: Date = .now, count: Int = 3) -> [DateInterval] {
        let cal = Calendar.current
        let earliest = Date(timeIntervalSince1970: (now.timeIntervalSince1970 / 900).rounded(.up) * 900)
        let busy = meetings.filter { !$0.isDeclined && !$0.isFree && !$0.isFocusBlock || $0.taskID != nil }
            .map { DateInterval(start: $0.start, end: $0.end) }
        var slots: [DateInterval] = []
        var day = cal.startOfDay(for: now)
        for _ in 0..<min(Self.daysAhead, 10) where slots.count < count {
            defer { day = cal.date(byAdding: .day, value: 1, to: day) ?? day.addingTimeInterval(86400) }
            guard focus.weekdays.contains(cal.component(.weekday, from: day)), let hours = focus.hours(on: day, calendar: cal)
            else { continue }
            for gap in FocusPlanner.subtract(busy, from: [hours]).sorted(by: { $0.start < $1.start }) {
                let start = max(gap.start, earliest)
                if gap.end.timeIntervalSince(start) >= duration, slots.count < count {
                    slots.append(DateInterval(start: start, duration: duration))
                }
            }
        }
        return slots
    }

    /// The open stretches of one day's working hours, a quarter of an hour or more, in time
    /// order; today, only what is still ahead. Busy as `freeSlots` reads it.
    func freeGaps(on day: Date, now: Date = .now, minimum: TimeInterval = 15 * 60) -> [DateInterval] {
        guard let hours = focus.hours(on: day) else { return [] }
        let earliest = Date(timeIntervalSince1970: (now.timeIntervalSince1970 / 900).rounded(.up) * 900)
        let busy = meetings.filter { !$0.isDeclined && !$0.isFree && !$0.isFocusBlock || $0.taskID != nil }
            .map { DateInterval(start: $0.start, end: $0.end) }
        return FocusPlanner.subtract(busy, from: [hours]).compactMap { gap -> DateInterval? in
            let start = max(gap.start, earliest)
            return gap.end.timeIntervalSince(start) >= minimum ? DateInterval(start: start, end: gap.end) : nil
        }.sorted { $0.start < $1.start }
    }

    struct ScheduleError: LocalizedError {
        var errorDescription: String? { "Voilà needs the permission to add events to your calendar." }
    }

    /// Holds time for a task: a block on your calendar with nobody invited, named after the
    /// task. A task already on the calendar moves to the new slot.
    func schedule(taskID: String, title: String, start: Date, duration: TimeInterval) async throws {
        guard isSample || (auth.isSignedIn && auth.hasReplyAccess) else { throw ScheduleError() }
        let end = start.addingTimeInterval(duration)
        let made: Meeting?
        if isSample {
            var block = Meeting(id: "task-\(taskID)-\(Int(start.timeIntervalSince1970))", title: title, start: start, end: end,
                                topics: "", location: nil, organizer: "You", attendees: [], myResponse: .accepted,
                                link: nil, attachments: [], calendarURL: nil)
            block.taskID = taskID
            made = block
        } else {
            do { made = Meeting(try await api.createTaskBlock(title: title, taskID: taskID, start: start, end: end)) }
            catch let error as CalendarError where error.isMissingScope {
                auth.setReplyAccess(false)
                throw ScheduleError()
            }
        }
        // Only once the new block exists does the old one go.
        try? await removeBlocks(forTask: taskID)
        if let made, made.start < loadedEnd { upsert(made) }
        meetings.sort { $0.start < $1.start }
        applyTypeColors()
        onChange?()
    }

    /// Takes a task off the calendar: its blocks still ahead are deleted.
    func unschedule(taskID: String) async throws {
        try await removeBlocks(forTask: taskID)
        onChange?()
    }

    private func removeBlocks(forTask taskID: String) async throws {
        // A block someone was since invited to is a meeting: it stays.
        for block in meetings where block.taskID == taskID && block.end > .now && !block.hasGuests {
            localEdits += 1
            if !isSample {
                do { try await api.deleteEvent(eventID: block.id) }
                catch let error as CalendarError where error.status == 404 || error.status == 410 {}   // already gone
            }
            meetings.removeAll { $0.occurrenceKey == block.occurrenceKey }
        }
    }

    func shows(_ response: Meeting.Response) -> Bool {
        switch response {
        case .accepted: true
        case .declined: showDeclined
        case .needsAction: showUnanswered
        case .tentative: showTentative
        }
    }

    /// Meetings already announced with a card, so each start is shown once.
    @ObservationIgnored private var announced: Set<String> = []
    /// Meetings whose start was already acted on (running task paused).
    @ObservationIgnored private var started: Set<String> = []
    /// Called after every successful load, so the app can re-arm the next card.
    @ObservationIgnored var onChange: (() -> Void)?
    /// Counts the changes Voilà made to the events itself (a block added, moved or removed, a
    /// reply): a list read from Google before one of them must not replace what is shown.
    @ObservationIgnored private var localEdits = 0
    @ObservationIgnored private var isRefreshing = false
    /// `localEdits` as it stood when the list last shown was asked for.
    @ObservationIgnored private var editsAtFetch = 0

    /// Adds an event Voilà just created or changed, in place of any copy already listed.
    private func upsert(_ meeting: Meeting) {
        localEdits += 1
        meetings.removeAll { $0.id == meeting.id && $0.occurrenceKey == meeting.occurrenceKey }
        meetings.append(meeting)
    }

    /// How long after its start a meeting is still announced (app launched or Mac woken late).
    static let announceWindow: TimeInterval = 5 * 60

    init(auth: GoogleAuth, syncAuth: GoogleAuth) {
        self.auth = auth
        self.syncAuth = syncAuth
        api = CalendarAPI(auth: auth)
        sourceAPI = CalendarAPI(auth: syncAuth)
    }

    // MARK: - Derived

    /// Meetings of one day, as filtered by the Meetings settings.
    func meetings(on day: Date) -> [Meeting] {
        meetings.filter { shows($0.myResponse) && Calendar.current.isDate($0.start, inSameDayAs: day) }
    }

    /// Meetings the user is expected at: shown by the settings and not declined. Declined ones,
    /// even when shown in the list, never get a card or a countdown.
    private var attending: [Meeting] { meetings.filter { shows($0.myResponse) && !$0.isDeclined } }

    /// `withGuests` leaves out blocks on your own calendar with nobody else invited (lunch, focus time).
    func current(at date: Date, withGuests: Bool = false) -> Meeting? {
        attending.filter { $0.isOngoing(at: date) && (!withGuests || $0.hasGuests) }.max { $0.start < $1.start }
    }

    func next(after date: Date, withGuests: Bool = false) -> Meeting? {
        attending.first { $0.start > date && (!withGuests || $0.hasGuests) }
    }

    /// The menu bar countdown: only meetings with other people in them count.
    func status(at date: Date) -> MeetingStatus? {
        if let current = current(at: date, withGuests: true) {
            return .ongoing(minutesLeft: max(1, Int((current.end.timeIntervalSince(date) / 60).rounded(.up))))
        }
        if let next = next(after: date, withGuests: true), Calendar.current.isDate(next.start, inSameDayAs: date) {
            return .upcoming(minutes: max(1, Int((next.start.timeIntervalSince(date) / 60).rounded(.up))))
        }
        return nil
    }

    /// Meetings whose card is due (start time minus the reminder setting) and hasn't been shown
    /// yet; marks them announced. Events with nobody but the user never get a card.
    func takeDue(at date: Date) -> [Meeting] {
        guard let lead = reminderLead else { return [] }
        let due = attending.filter {
            $0.hasGuests && $0.start.addingTimeInterval(-lead) <= date && date < min($0.end, $0.start.addingTimeInterval(Self.announceWindow))
                && !announced.contains($0.occurrenceKey)
        }
        announced.formUnion(due.map(\.occurrenceKey))
        return due
    }

    /// The meetings of a snoozed card that still deserve one: not over, cancelled or declined
    /// since. As they are now, so a change made meanwhile shows.
    func snoozed(_ keys: Set<String>, at date: Date) -> [Meeting] {
        attending.filter { keys.contains($0.occurrenceKey) && $0.end > date }
    }

    /// Meetings that have just begun (whatever the card setting) and weren't reported yet:
    /// the app pauses the running task for them.
    func takeStarted(at date: Date) -> [Meeting] {
        let begun = attending.filter {
            $0.hasGuests && $0.start <= date && date < min($0.end, $0.start.addingTimeInterval(Self.announceWindow))
                && !started.contains($0.occurrenceKey)
        }
        started.formUnion(begun.map(\.occurrenceKey))
        return begun
    }

    /// When the next card is due.
    func nextAnnouncement(after date: Date) -> Date? {
        guard let lead = reminderLead else { return nil }
        return attending.lazy.filter { $0.hasGuests && !self.announced.contains($0.occurrenceKey) }
            .map { $0.start.addingTimeInterval(-lead) }
            .first { $0 > date }
    }

    // MARK: - Replying

    struct ReplyError: LocalizedError {
        var errorDescription: String? { "You are not on this event's guest list, so there is nothing to reply to." }
    }

    /// Answers an invitation (Yes / Maybe / No, with an optional note for the organizer). The
    /// list shows the new reply at once and goes back to the old one if Google refuses it.
    func reply(_ response: Meeting.Response, comment: String, to meeting: Meeting, offline: Bool = false) async throws {
        if !offline { Analytics.track("invitation_answered", ["with_note": .flag(!comment.isEmpty)]) }
        guard let me = meeting.attendees.first(where: \.isSelf), offline || me.email != nil else { throw ReplyError() }
        func apply(_ response: Meeting.Response) {
            guard let index = meetings.firstIndex(where: { $0.occurrenceKey == meeting.occurrenceKey }) else { return }
            meetings[index].setMyResponse(response)
        }
        apply(response)
        onChange?()
        guard !offline else { return }
        do {
            try await api.respond(eventID: meeting.id, email: me.email ?? "", status: response.rawValue, comment: comment)
        } catch {
            apply(meeting.myResponse)
            onChange?()
            if let error = error as? CalendarError, error.isMissingScope { auth.setReplyAccess(false) }
            throw error
        }
    }

    // MARK: - Loading

    func refresh() async {
        guard auth.isSignedIn, auth.hasCalendarAccess else { return }
        let cal = Calendar.current
        let today = cal.startOfDay(for: .now)
        // From the start of the week, not of today: the week's free time counts its past days.
        let from = min(today, cal.dateInterval(of: .weekOfYear, for: today)?.start ?? today)
        guard let to = cal.date(byAdding: .day, value: Self.daysAhead + 1, to: today) else { return }
        // One read at a time: a second caller would only fetch the same list again.
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            var fetched = try await api.events(from: from, to: to)
            // Voilà changed an event while the list was on its way: that list predates the
            // change. Read once more rather than show the older picture.
            for _ in 0..<2 {
                let stamp = localEdits
                guard stamp != editsAtFetch else { break }
                editsAtFetch = stamp
                fetched = try await api.events(from: from, to: to)
            }
            editsAtFetch = localEdits
            meetings = Self.mergingPrep(fetched.compactMap(Meeting.init))
            applyTypeColors()
            hasLoaded = true
            errorMessage = nil
            onChange?()
            // Copied blocks first: the focus planning must see them as busy time.
            Task { await syncCopies(); await syncFocus(); await loadLaterMeetings(); await syncColors() }
        } catch let error as CalendarError where error.isMissingScope {
            auth.setCalendarAccess(false)
            reset()
        } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled { return }
            // Offline blips keep the last known day on screen.
            if error is URLError, hasLoaded { return }
            // So does Google throttling a background refresh; the next one will go through.
            if let error = error as? CalendarError, error.isTransient, hasLoaded { return }
            errorMessage = error.localizedDescription
        }
    }

    /// A "Prep…" event starting at the same time as a meeting is your own preparation for it:
    /// its description becomes the meeting's prep notes (kept apart from the invite's own
    /// description) and the Prep event itself disappears. With several meetings at that time, the one named in the
    /// Prep title wins; a Prep event with no clear match is left as a normal event.
    static func mergingPrep(_ meetings: [Meeting]) -> [Meeting] {
        var result = meetings
        for prep in meetings where prep.isPrep && !prep.hasGuests {
            let subject = prep.prepSubject
            let companions = result.indices.filter {
                !result[$0].isPrep && abs(result[$0].start.timeIntervalSince(prep.start)) < 60
            }
            // "Prep: Guidewire - Spotter Implementation Review" goes with
            // "[Guidewire/ThoughtSpot] Spotter Implementation Review": most words in common wins.
            let wanted = Self.words(subject)
            let scored = companions.map { (index: $0, score: Self.words(result[$0].title).intersection(wanted).count) }
            let named = scored.filter { $0.score > 0 }.max { $0.score < $1.score }?.index
            guard let target = named ?? (companions.count == 1 ? companions.first : nil) else { continue }
            result[target].prepNotes = prep.topics
            result[target].attachments = prep.attachments + result[target].attachments
            let key = prep.occurrenceKey
            result.removeAll { $0.occurrenceKey == key }
        }
        return result
    }

    /// The significant words of a title, for matching a Prep event with its meeting.
    private static func words(_ text: String) -> Set<String> {
        Set(text.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count >= 3 })
    }

    func reset() {
        meetings = []
        hasLoaded = false
        errorMessage = nil
        announced = []
        started = []
        colorWrites = [:]
        colorSync = .idle
        insightsCache = nil
        syncState = .idle
        focusLater = []
        focusLaterAt = nil
        focusBlocksAhead = 0
        laterMeetings = []
        laterLoadedAt = nil
    }

    #if DEBUG
    /// Sample day for UI checks (`VOILA_DEMO=1`): one past, one ongoing, one soon, one declined.
    func loadDemo() {
        let now = Date()
        func at(_ minutes: Double) -> Date { now.addingTimeInterval(minutes * 60) }
        func people(_ list: [(String, Meeting.Response)]) -> [Meeting.Attendee] {
            [Meeting.Attendee(name: "You", response: .accepted, isSelf: true, email: "you@acme.com")]
                + list.map {
                    // "Chloé Martin" → chloe.martin@acme.com, so the sample directory has her title.
                    let local = $0.0.lowercased().folding(options: .diacriticInsensitive, locale: nil)
                        .replacingOccurrences(of: " ", with: ".")
                    return Meeting.Attendee(name: $0.0, response: $0.1, isSelf: false, email: "\(local)@acme.com")
                }
        }
        meetings = [
            Meeting(id: "m1", title: "Team stand-up", start: at(-150), end: at(-135), topics: "", location: nil,
                    organizer: "Maya Cohen", attendees: people([("Maya Cohen", .accepted), ("Tom Reed", .accepted)]),
                    myResponse: .accepted,
                    link: MeetingLink(url: URL(string: "https://meet.google.com/abc-defg-hij")!, service: .meet),
                    attachments: [], calendarURL: nil, audience: .inside),
            Meeting(id: "m2", title: "Q4 roadmap review", start: at(-12), end: at(33),
                    topics: "• Where we landed on the Q4 priorities\n• Open risks on the analytics launch\n• Hiring plan for the design team\n\nPlease read the memo before the call.",
                    location: "Paris – Salle Monet", organizer: "Sarah Lin",
                    attendees: people([("Sarah Lin", .accepted), ("Arjun Patel", .accepted), ("Chloé Martin", .accepted),
                                       ("Diego Alvarez", .tentative), ("Emma Wilson", .declined), ("Noah Kim", .needsAction),
                                       ("Priya Shah", .needsAction)]),
                    myResponse: .accepted,
                    link: MeetingLink(url: URL(string: "https://acme.zoom.us/j/93812345678?pwd=demo")!, service: .zoom),
                    attachments: ["Q4 strategy memo", "Roadmap – draft v3"], calendarURL: nil, audience: .inside),
            Meeting(id: "m3", title: "Customer demo: Northwind", start: at(58), end: at(118),
                    topics: "Walk through the retail dashboard, then questions.", location: nil, organizer: "You",
                    attendees: people([("Arjun Patel", .accepted), ("Chloé Martin", .tentative), ("Lena Fischer", .accepted),
                                       ("Omar Haddad", .needsAction)]),
                    myResponse: .accepted,
                    link: MeetingLink(url: URL(string: "https://teams.microsoft.com/l/meetup-join/demo")!, service: .teams),
                    attachments: [], calendarURL: nil, audience: .outside, externalDomains: ["northwind.com"]),
            Meeting(id: "m4", title: "Vendor pitch", start: at(150), end: at(180), topics: "", location: nil,
                    organizer: "Jules Bernard", attendees: people([("Jules Bernard", .accepted)]),
                    myResponse: .declined, link: nil, attachments: [], calendarURL: nil, audience: .inside),
            Meeting(id: "m5", title: "1:1 with Sarah", start: at(200), end: at(230), topics: "", location: nil,
                    organizer: "Sarah Lin", attendees: people([("Sarah Lin", .accepted)]),
                    myResponse: .needsAction,
                    link: MeetingLink(url: URL(string: "https://meet.google.com/xyz-abcd-efg")!, service: .meet),
                    attachments: [], calendarURL: nil, audience: .inside),
        ]
        .filter { Calendar.current.isDate($0.start, inSameDayAs: now) || $0.isOngoing(at: now) }
        // A private prep block at the same time as the customer demo: its notes become the topics.
        if let demo = meetings.first(where: { $0.id == "m3" }) {
            meetings.append(Meeting(id: "p3", title: "Prep: Customer demo", start: demo.start, end: demo.end,
                                    topics: "NORTHWIND - CUSTOMER\n[Northwind/Acme] Retail dashboard demo\n\nTHE 30-SECOND VERSION\n- Lena Fischer (Head of Retail Analytics) plus one new attendee from finance.\n- Pilot of 40 stores since September; renewal decision in January.\n- Last call: asked for store-level drill-down and clearer pricing tiers.\n- Do on this call: show the drill-down, agree on the pilot sign-off.\n\nWHO IS IN THE ROOM\nLena Fischer - Head of Retail Analytics. Met twice; champion of the pilot.\nOmar Haddad - Finance. Not met yet; confirm his role at the start.\n\nACCOUNT AND PIPELINE\nPilot: 40 stores, 3 months\nExpansion: all 220 stores, decision in January\n\nADOPTION\nWeekly active users up from 18 to 31 since October.\nMost used: the stock-out dashboard.\n\nOPEN QUESTIONS\n- Who signs off on the pilot?\n- Is the finance team a new set of users?",
                                    location: nil, organizer: "You", attendees: [], myResponse: .accepted, link: nil,
                                    attachments: [], calendarURL: nil))
        }
        // Tomorrow, at fixed times.
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: now))!
        func next(_ hour: Double) -> Date { tomorrow.addingTimeInterval(hour * 3600) }
        meetings += [
            Meeting(id: "t1", title: "Weekly product sync", start: next(9.5), end: next(10.5), topics: "", location: nil,
                    organizer: "Maya Cohen", attendees: people([("Maya Cohen", .accepted), ("Tom Reed", .accepted), ("Arjun Patel", .tentative)]),
                    myResponse: .accepted,
                    link: MeetingLink(url: URL(string: "https://meet.google.com/abc-defg-hij")!, service: .meet),
                    attachments: [], calendarURL: nil, audience: .inside),
            Meeting(id: "t5", title: "Lunch", start: next(12.5), end: next(13.25), topics: "", location: nil,
                    organizer: "You", attendees: [], myResponse: .accepted, link: nil, attachments: [], calendarURL: nil),
            Meeting(id: "t6", title: "Train to Lyon", start: next(18.5), end: next(20.5), topics: "", location: "Gare de Lyon",
                    organizer: "You", attendees: [], myResponse: .accepted, link: nil, attachments: [], calendarURL: nil),
            Meeting(id: "t7", title: "Write the Q4 memo", start: next(13.5), end: next(14.5), topics: "", location: nil,
                    organizer: "You", attendees: [], myResponse: .accepted, link: nil, attachments: [], calendarURL: nil),
            Meeting(id: "t2", title: "Design review: onboarding", start: next(11), end: next(11.75), topics: "", location: "Paris – Salle Monet",
                    organizer: "Chloé Martin", attendees: people([("Chloé Martin", .accepted), ("Diego Alvarez", .accepted)]),
                    myResponse: .tentative, link: nil, attachments: [], calendarURL: nil, audience: .inside),
            Meeting(id: "t3", title: "Partner check-in: Contoso", start: next(15), end: next(15.5), topics: "", location: nil,
                    organizer: "You", attendees: people([("Hana Sato", .accepted)]),
                    myResponse: .accepted,
                    link: MeetingLink(url: URL(string: "https://acme.zoom.us/j/93812345678?pwd=demo")!, service: .zoom),
                    attachments: [], calendarURL: nil, audience: .outside, externalDomains: ["contoso.com"]),
        ]
        // A big one, to check that a long guest list scrolls inside the card.
        let crowd: [(String, Meeting.Response)] = (1...44).map {
            ("Guest Number\($0)", [.accepted, .tentative, .declined, .needsAction][$0 % 4])
        }
        meetings.append(Meeting(id: "t4", title: "Company offsite day", start: next(17), end: next(18),
                                topics: "Bring your laptop. Lunch is provided.", location: "220 Montgomery St, San Francisco",
                                organizer: "Maya Cohen", attendees: people(crowd + [("Hana Sato", .needsAction), ("Lena Fischer", .needsAction)]),
                                myResponse: .accepted, link: nil, attachments: [], calendarURL: nil,
                                audience: .outside, externalDomains: ["contoso.com"]))
        // Guests from the sample customers and partners are external.
        let outsiders: Set<String> = ["Lena Fischer", "Omar Haddad", "Hana Sato"]
        for m in meetings.indices {
            for a in meetings[m].attendees.indices where outsiders.contains(meetings[m].attendees[a].name) {
                meetings[m].attendees[a].isExternal = true
                meetings[m].attendees[a].domain = meetings[m].externalDomains.first ?? "northwind.com"
            }
        }
        // The weekly sync repeats; the others are one-off.
        if let index = meetings.firstIndex(where: { $0.id == "t1" }) { meetings[index].seriesID = "t1-series" }
        // A few events with a colour of their own, as set in Google Calendar.
        for (id, color) in ["m3": "11", "m5": "2", "t2": "5", "t3": "3"] {
            if let index = meetings.firstIndex(where: { $0.id == id }) { meetings[index].colorID = color }
        }
        meetings = Self.mergingPrep(meetings).sorted { $0.start < $1.start }
        // Typed, clickable attachments on the meeting the demo card shows.
        if let index = meetings.firstIndex(where: { $0.id == "m2" }) {
            func file(_ title: String, _ kind: Meeting.File.Kind, _ path: String) -> Meeting.File {
                Meeting.File(title: title, url: URL(string: "https://docs.google.com/\(path)/d/demo"), kind: kind)
            }
            // The links a description carries, read the way a real one is.
            meetings[index].links = MeetingText.links(inHTML: "Notes: <a href=\"https://docs.google.com/document/d/1AbC/edit\">Rolling Meeting Notes</a> · <a href=\"https://acme.atlassian.net/jira/boards/42\">CCB board</a> · see https://acme.com/roadmap/q4 and <a href=\"https://acme.com/x?a=1&amp;b=2\">here</a>")
            meetings[index].files = [file("Q4 strategy memo", .document, "document"), file("Roadmap – draft v3", .slides, "presentation"),
                                     file("Launch metrics", .sheet, "spreadsheets"),
                                     Meeting.File(title: "Analyst report.pdf", url: URL(string: "https://drive.google.com/file/d/demo"), kind: .pdf)]
        }
        isSample = true
        hasLoaded = true
        // Two events of a sample "other account", copied as blocks when Sync is on in the demo.
        sampleSource = [
            Meeting(id: "s1", title: "School pickup", start: next(16), end: next(16.5), topics: "", location: nil,
                    organizer: "You", attendees: [], myResponse: .accepted, link: nil, attachments: [], calendarURL: nil),
            Meeting(id: "s2", title: "Dentist", start: next(8), end: next(8.75), topics: "", location: nil,
                    organizer: "You", attendees: [], myResponse: .accepted, link: nil, attachments: [], calendarURL: nil),
            // Invites the main account too: already on this calendar, so never copied.
            Meeting(id: "s3", title: "Dinner with Sam", start: next(19), end: next(21), topics: "", location: nil,
                    organizer: "You",
                    attendees: [Meeting.Attendee(name: "You", response: .accepted, isSelf: false, email: "you@acme.com")],
                    myResponse: .accepted, link: nil, attachments: [], calendarURL: nil),
        ]
        if sync.isOn {
            syncAccountName = "you@example.com"
            // Through the real pass, so a demo exercises the same rules as a real calendar.
            Task { await syncCopies() }
        }
        // The focus blocks the sample days call for, straight away (no network in a demo).
        let changes = focusChanges(now: now)
        for slot in changes.create {
            var block = Meeting(id: "focus-\(Int(slot.start.timeIntervalSince1970))", title: focus.title, start: slot.start, end: slot.end,
                                topics: "", location: nil, organizer: "You", attendees: [], myResponse: .accepted,
                                link: nil, attachments: [], calendarURL: nil)
            block.focusMarker = Meeting.focusMarker(start: slot.start, end: slot.end, title: focus.title)
            meetings.append(block)
        }
        focusBlocksAhead = changes.create.count
        meetings.sort { $0.start < $1.start }
        applyTypeColors()
        // VOILA_DEMO_SETTINGS=colors shows the Colors settings in the middle of a colouring.
        if ProcessInfo.processInfo.environment["VOILA_DEMO_SETTINGS"] == "colors" { colorSync = .running(done: 120, total: 340) }
    }
    #endif
}
