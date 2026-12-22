import Foundation

/// The Focus settings (Settings ▸ Focus): when Voilà holds your free time with focus
/// blocks, and where it may put them.
struct FocusSettings: Codable, Equatable {
    var isOn = false
    /// A day is blocked when its free time is at or below this many minutes.
    var usesDaily = true
    var dailyMinutes = 150
    /// A week is blocked when its free time is at or below this many minutes.
    var usesWeekly = true
    var weeklyMinutes = 480
    /// Gaps shorter than this are neither counted as free time nor blocked.
    var minimumMinutes = 30
    /// Working hours, in minutes from midnight.
    var dayStart = 9 * 60
    var dayEnd = 18 * 60
    /// Working days, as `Calendar` numbers them (1 = Sunday).
    var weekdays: Set<Int> = [2, 3, 4, 5, 6]
    var title = "Focus time"
    /// How many weeks are checked and held, this week included.
    var weeksAhead = 2

    /// The furthest the setting above goes; events are read that far for the focus blocks.
    static let maxWeeksAhead = 8
    static let weeksChoices: [(weeks: Int, title: String)] = [
        (1, "This week"), (2, "This week and next"), (4, "4 weeks"), (8, "8 weeks"),
    ]

    init() {}

    /// The working hours of one day, as real instants. Counted on the clock, not as minutes
    /// after midnight: on a day the clocks change, 9:00 is not nine hours after midnight.
    func hours(on day: Date, calendar: Calendar = .current) -> DateInterval? {
        guard dayEnd > dayStart else { return nil }
        let midnight = calendar.startOfDay(for: day)
        func at(_ minutes: Int) -> Date? {
            minutes >= 24 * 60 ? calendar.date(byAdding: .day, value: 1, to: midnight)
                : calendar.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: midnight)
        }
        guard let opens = at(dayStart), let closes = at(dayEnd), closes > opens else { return nil }
        return DateInterval(start: opens, end: closes)
    }

    /// Settings saved by an earlier version lack the newer ones: those keep their standard value.
    init(from decoder: Decoder) throws {
        let saved = try decoder.container(keyedBy: CodingKeys.self)
        func value<T: Decodable>(_ key: CodingKeys, _ standard: T) -> T {
            (try? saved.decodeIfPresent(T.self, forKey: key)) ?? standard
        }
        isOn = value(.isOn, isOn)
        usesDaily = value(.usesDaily, usesDaily)
        dailyMinutes = value(.dailyMinutes, dailyMinutes)
        usesWeekly = value(.usesWeekly, usesWeekly)
        weeklyMinutes = value(.weeklyMinutes, weeklyMinutes)
        minimumMinutes = value(.minimumMinutes, minimumMinutes)
        dayStart = value(.dayStart, dayStart)
        dayEnd = value(.dayEnd, dayEnd)
        weekdays = value(.weekdays, weekdays)
        title = value(.title, title)
        weeksAhead = value(.weeksAhead, weeksAhead)
    }

    private static let key = "focusSettings"

    static func load() -> FocusSettings {
        var stored = UserDefaults.standard.string(forKey: key)
        #if DEBUG
        // VOILA_DEMO_FOCUS='{"isOn":true,…}' sets them for a demo.
        if let demo = ProcessInfo.processInfo.environment["VOILA_DEMO_FOCUS"] { stored = demo }
        #endif
        guard let json = stored?.data(using: .utf8),
              let settings = try? JSONDecoder().decode(FocusSettings.self, from: json) else { return FocusSettings() }
        return settings
    }

    func save() {
        guard let json = try? JSONEncoder().encode(self) else { return }
        UserDefaults.standard.set(String(data: json, encoding: .utf8), forKey: Self.key)
    }
}

/// Works out how much free time the working days hold and which gaps to block. It only reads:
/// `CalendarStore` turns the result into calendar events.
enum FocusPlanner {
    struct Week: Equatable {
        var start: Date
        /// Free time in the week's working hours, past days included.
        var free: TimeInterval
        /// Whether its free time is low enough for Voilà to hold it.
        var isHeld: Bool
    }

    struct Plan: Equatable {
        /// The focus blocks Voilà should have from now on.
        var blocks: [DateInterval] = []
        /// The weeks checked, this week first.
        var weeks: [Week] = []
    }

    /// - Parameters:
    ///   - meetings: the loaded events, from the start of this week.
    ///   - until: the end of the loaded days; nothing is planned past it.
    static func plan(meetings: [Meeting], settings: FocusSettings, now: Date, until: Date,
                     calendar: Calendar = .current) -> Plan {
        var weeks: [DateInterval] = []
        var cursor = now
        for _ in 0..<max(1, min(settings.weeksAhead, FocusSettings.maxWeeksAhead)) {
            guard let week = calendar.dateInterval(of: .weekOfYear, for: cursor) else { break }
            weeks.append(week)
            cursor = week.end
        }
        let minimum = TimeInterval(settings.minimumMinutes * 60)
        // Blocks start on a quarter hour, never in the past.
        let earliest = Date(timeIntervalSince1970: (now.timeIntervalSince1970 / 900).rounded(.up) * 900)

        // What keeps you busy: everything but declined meetings, events marked "free" and focus
        // blocks (Voilà's, Google's Focus time, or named so): those hold free time, they don't use it.
        let busy = meetings.filter { !$0.isDeclined && !$0.isFree && !$0.isFocusBlock }
            .map { DateInterval(start: $0.start, end: $0.end) }
        // Focus time that is already held and not Voilà's to move: someone else's block, one of
        // Voilà's that you changed, or one that has begun.
        let held = meetings.filter { $0.isFocusBlock && !($0.isOwnFocusBlock && $0.start > now) }
            .map { DateInterval(start: $0.start, end: $0.end) }

        struct Day { var week: Int; var free: TimeInterval; var gaps: [DateInterval] }
        var days: [Day] = []
        var free = weeks.map { _ in 0.0 }
        for (index, week) in weeks.enumerated() {
            var day = week.start
            while day < week.end {
                defer { day = calendar.date(byAdding: .day, value: 1, to: day) ?? week.end }
                // A day past the events that were read can't be judged: it is left alone.
                guard day < until, settings.weekdays.contains(calendar.component(.weekday, from: day)),
                      let hours = settings.hours(on: day, calendar: calendar) else { continue }
                let gaps = subtract(busy, from: [hours]).filter { $0.duration >= minimum }
                let total = gaps.reduce(0) { $0 + $1.duration }
                free[index] += total
                days.append(Day(week: index, free: total, gaps: gaps))
            }
        }

        let daily = TimeInterval(settings.dailyMinutes * 60), weekly = TimeInterval(settings.weeklyMinutes * 60)
        let heldWeek = free.map { settings.usesWeekly && $0 <= weekly && $0 > 0 }
        var blocks: [DateInterval] = []
        for day in days where heldWeek[day.week] || (settings.usesDaily && day.free <= daily && day.free > 0) {
            // Only what is still ahead, and not already held by another focus block.
            let ahead = day.gaps.compactMap { gap -> DateInterval? in
                let start = max(gap.start, earliest), end = min(gap.end, until)
                return end > start ? DateInterval(start: start, end: end) : nil
            }
            blocks += subtract(held, from: ahead).filter { $0.duration >= minimum }
        }
        return Plan(blocks: blocks,
                    weeks: weeks.indices.map { Week(start: weeks[$0].start, free: free[$0], isHeld: heldWeek[$0]) })
    }

    /// `spans` without the time covered by `cuts`.
    static func subtract(_ cuts: [DateInterval], from spans: [DateInterval]) -> [DateInterval] {
        var result = spans
        for cut in cuts {
            result = result.flatMap { span -> [DateInterval] in
                guard cut.start < span.end, span.start < cut.end else { return [span] }
                var pieces: [DateInterval] = []
                if cut.start > span.start { pieces.append(DateInterval(start: span.start, end: cut.start)) }
                if cut.end < span.end { pieces.append(DateInterval(start: cut.end, end: span.end)) }
                return pieces
            }
        }
        return result
    }
}

/// The Sync settings (Settings ▸ Sync): copying the events of another Google account onto the
/// user's own calendar as blocks, so that time shows as busy there.
struct SyncSettings: Codable, Equatable {
    /// What a block says, to the user and to the people who can see their calendar.
    enum Visibility: String, Codable, CaseIterable {
        case commitment, busy, detailsPrivate, detailsShared

        var title: String {
            switch self {
            case .commitment: "A title of your choice, for all"
            case .busy: "Busy, for all"
            case .detailsPrivate: "Event details for you, busy to others"
            case .detailsShared: "Event details for you and those with access"
            }
        }
        /// Google's visibility of the block: private shows everyone else "busy" and nothing more.
        var google: String { self == .detailsPrivate ? "private" : "default" }
    }

    enum AllDay: String, Codable, CaseIterable {
        case none, busyOnly, all

        var title: String {
            switch self {
            case .none: "Don't copy"
            case .busyOnly: "Only those marked busy"
            case .all: "All of them"
            }
        }
    }

    var isOn = false
    var visibility = Visibility.commitment
    var allDay = AllDay.none
    /// Off: only the events that fall in the working hours (Settings ▸ Focus) are copied.
    var allHours = true
    var customTitle = "Personal commitment"
    /// How many weeks ahead events are copied, from today.
    var weeksAhead = 4

    static let weeksChoices = [1, 2, 4, 8, 12]
    static let maxWeeksAhead = 12
    private static let key = "syncSettings"

    init() {}

    init(from decoder: Decoder) throws {
        let saved = try decoder.container(keyedBy: CodingKeys.self)
        func value<T: Decodable>(_ key: CodingKeys, _ standard: T) -> T {
            (try? saved.decodeIfPresent(T.self, forKey: key)) ?? standard
        }
        isOn = value(.isOn, isOn)
        // Before there were four choices, the setting was only the title.
        struct Earlier: Decodable { var titleStyle: String? }
        let earlier: Visibility? = switch (try? Earlier(from: decoder))?.titleStyle {
        case "busy": .busy
        case "original": .detailsPrivate
        default: nil
        }
        visibility = value(.visibility, earlier ?? visibility)
        allDay = value(.allDay, allDay)
        allHours = value(.allHours, allHours)
        customTitle = value(.customTitle, customTitle)
        weeksAhead = value(.weeksAhead, weeksAhead)
    }

    static func load() -> SyncSettings {
        var stored = UserDefaults.standard.string(forKey: key)
        #if DEBUG
        // VOILA_DEMO_SYNC='{"isOn":true}' sets them for a demo.
        if let demo = ProcessInfo.processInfo.environment["VOILA_DEMO_SYNC"] { stored = demo }
        #endif
        guard let json = stored?.data(using: .utf8),
              var settings = try? JSONDecoder().decode(SyncSettings.self, from: json) else { return SyncSettings() }
        // Preferences can be edited by any program of the user. Showing the other account's
        // event details to those with access to this calendar is the one choice that shares
        // more: it counts only when the Keychain, which other programs can't write to
        // silently, also says the user made it. Otherwise details stay for the user alone.
        if settings.visibility == .detailsShared, !Keychain.isDisabled, Keychain.get(Self.sharedKey) != "1" {
            settings.visibility = .detailsPrivate
        }
        return settings
    }
    private static let sharedKey = "syncDetailsShared"

    func save() {
        guard let json = try? JSONEncoder().encode(self) else { return }
        Keychain.set(visibility == .detailsShared ? "1" : nil, for: Self.sharedKey)
        UserDefaults.standard.set(String(data: json, encoding: .utf8), forKey: Self.key)
    }

    /// What a block copied from `event` is called.
    func title(for event: Meeting) -> String { title(for: event.title) }

    func title(for original: String) -> String {
        switch visibility {
        case .commitment: customTitle.isEmpty ? SyncSettings().customTitle : customTitle
        case .busy: "Busy"
        case .detailsPrivate, .detailsShared: original
        }
    }

    /// What the people who can see the user's calendar read on that block.
    func titleForOthers(_ original: String) -> String {
        visibility == .detailsPrivate ? "busy" : title(for: original)
    }
}
