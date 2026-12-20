import Foundation

/// Something about an upcoming meeting worth a look before it starts (Settings ▸ Checks).
struct MeetingIssue: Identifiable {
    enum Kind: String, CaseIterable, Codable {
        case unanswered, noPlace, roomDeclined, nobodyComing, outsideHours

        var title: String {
            switch self {
            case .unanswered: "Unanswered invitations"
            case .noPlace: "No way to join"
            case .roomDeclined: "Room declined"
            case .nobodyComing: "Nobody coming"
            case .outsideHours: "Outside working hours"
            }
        }
        var detail: String {
            switch self {
            case .unanswered: "You haven't replied and the meeting starts within two days."
            case .noPlace: "A meeting with guests has neither a video link nor a room or location."
            case .roomDeclined: "The meeting room declined the booking."
            case .nobodyComing: "Everyone else declined."
            case .outsideHours: "A meeting with guests outside the working hours of the Focus tab."
            }
        }
        var symbol: String {
            switch self {
            case .unanswered: "questionmark.circle"
            case .noPlace: "video.slash"
            case .roomDeclined: "door.left.hand.closed"
            case .nobodyComing: "person.slash"
            case .outsideHours: "moon"
            }
        }
    }

    var kind: Kind
    var meeting: Meeting
    /// "Overlaps with Weekly sync (10:00)".
    var text: String
    var id: String { "\(kind.rawValue)|\(meeting.occurrenceKey)" }
}

/// Which checks run and how far ahead (Settings ▸ Checks).
struct CheckSettings: Codable, Equatable {
    var off: Set<String> = [MeetingIssue.Kind.outsideHours.rawValue]
    var daysAhead = 7
    static let daysChoices = [1, 3, 7, 14]
    private static let key = "checkSettings"

    func isOn(_ kind: MeetingIssue.Kind) -> Bool { !off.contains(kind.rawValue) }

    static func load() -> CheckSettings {
        guard let json = UserDefaults.standard.string(forKey: key)?.data(using: .utf8),
              let settings = try? JSONDecoder().decode(CheckSettings.self, from: json) else { return CheckSettings() }
        return settings
    }

    func save() {
        guard let json = try? JSONEncoder().encode(self) else { return }
        UserDefaults.standard.set(String(data: json, encoding: .utf8), forKey: Self.key)
    }
}

enum MeetingChecks {
    /// The issues among `meetings` from now to `settings.daysAhead` days ahead, soonest first.
    /// `inHours` says whether a meeting touches the user's working hours.
    static func issues(in meetings: [Meeting], settings: CheckSettings, ignored: Set<String>, now: Date,
                       inHours: (Meeting) -> Bool) -> [MeetingIssue] {
        let until = now.addingTimeInterval(Double(settings.daysAhead) * 86_400)
        let coming = meetings.filter { $0.end > now && $0.start < until && !$0.isDeclined && !$0.isAllDay }
            .sorted { $0.start < $1.start }
        var found: [MeetingIssue] = []

        for meeting in coming where meeting.hasGuests {
            let others = meeting.attendees.filter { !$0.isSelf }
            if meeting.myResponse == .needsAction, meeting.canReply, meeting.start.timeIntervalSince(now) < 2 * 86_400 {
                found.append(.init(kind: .unanswered, meeting: meeting, text: "You haven't replied"))
            }
            if meeting.link == nil, meeting.location == nil {
                found.append(.init(kind: .noPlace, meeting: meeting, text: "No video link or location"))
            }
            if meeting.roomDeclined {
                found.append(.init(kind: .roomDeclined, meeting: meeting, text: "The room declined"))
            }
            if others.allSatisfy({ $0.response == .declined }) {
                found.append(.init(kind: .nobodyComing, meeting: meeting,
                                   text: others.count == 1 ? "\(others[0].name) declined" : "Everyone else declined"))
            }
            if !inHours(meeting) {
                found.append(.init(kind: .outsideHours, meeting: meeting, text: "Outside your working hours"))
            }
        }
        return found.filter { settings.isOn($0.kind) && !ignored.contains($0.id) }
            .sorted { ($0.meeting.start, $0.kind.rawValue) < ($1.meeting.start, $1.kind.rawValue) }
    }
}

/// Where the time of a week went, and who the user meets one to one.
struct Insights {
    struct Slice: Identifiable {
        var title: String
        var colorID: String?
        var seconds: TimeInterval
        var id: String { title }
    }
    struct Person: Identifiable {
        var name: String
        var email: String
        var seconds: TimeInterval
        var id: String { email }
    }
    struct Week {
        var start: Date
        var slices: [Slice] = []
        var people: [Person] = []
        /// Time with other people in it.
        var meetingSeconds: TimeInterval = 0
        var focusSeconds: TimeInterval = 0
        var meetingCount = 0
    }
    /// Someone below the user in the organization: a report, or a report's report.
    struct Member {
        var name: String
        var email: String
        /// Their manager's name when they are two levels down (N-2); nil for a direct report.
        var under: String?
    }
    struct OneOnOne: Identifiable {
        var name: String
        var email: String
        var under: String?
        var last: Meeting?
        var next: Meeting?
        /// The past is still being read: "none" can't be said yet.
        var loading = false
        var id: String { email }
        /// Nothing planned, and nothing in the last three weeks.
        func isStale(at now: Date) -> Bool {
            next == nil && (last.map { now.timeIntervalSince($0.end) > 21 * 86_400 } ?? true)
        }
    }

    /// What the figures cover: the calendar week (planned days included), or the days up to now.
    enum Period: String, CaseIterable {
        case week = "This Week", thirty = "Last 30 Days", sixty = "Last 60 Days"
        var days: Int? { self == .week ? nil : (self == .thirty ? 30 : 60) }
        /// "last week", "the 30 days before": what it is compared with.
        var earlier: String { days.map { "the \($0) days before" } ?? "last week" }
        /// How many days back the calendar must be read for the figures, then for the comparison.
        var needs: (figures: Int, comparison: Int) { days.map { ($0, $0 * 2) } ?? (0, 7) }
    }
    /// Each period, with the one before it of the same length.
    var periods: [Period: (now: Week, before: Week)]
    /// How many days before today have been read.
    var readBack = 0
    /// Direct reports first, then the N-2 by manager.
    var oneOnOnes: [OneOnOne]
    /// Left out as probably gone: still in the directory, but in none of the user's meetings
    /// for a month and in none to come.
    var gone: [String] = []
    /// How much of the calendar has been read, 0 to 1.
    var loaded = 1.0

    /// From the timed events read so far, of about four months around today.
    static func make(from meetings: [Meeting], team: [Member], colors: [Meeting.Kind: String], now: Date,
                     loaded: Double = 1, readBack: Int = 127) -> Insights {
        let cal = Calendar.current
        let weekStart = cal.dateInterval(of: .weekOfYear, for: now)?.start ?? cal.startOfDay(for: now)
        let lastStart = cal.date(byAdding: .weekOfYear, value: -1, to: weekStart) ?? weekStart
        let weekEnd = cal.date(byAdding: .weekOfYear, value: 1, to: weekStart) ?? weekStart
        let counted = meetings.filter { !$0.isDeclined && !$0.isFree && !$0.isAllDay }

        func week(from start: Date, to end: Date) -> Week {
            var week = Week(start: start)
            var slices: [String: Slice] = [:]
            var people: [String: Person] = [:]
            for meeting in counted where meeting.start >= start && meeting.start < end {
                let kind = meeting.kind
                let title = kind?.title ?? "Other"
                slices[title, default: Slice(title: title, colorID: kind.flatMap { colors[$0] }, seconds: 0)].seconds += meeting.duration
                if kind == .focus { week.focusSeconds += meeting.duration }
                guard meeting.hasGuests else { continue }
                week.meetingSeconds += meeting.duration
                week.meetingCount += 1
                // Big meetings say little about who you work with.
                let others = meeting.attendees.filter { !$0.isSelf && $0.response != .declined }
                guard others.count <= 8 else { continue }
                for other in others {
                    guard let email = other.email?.lowercased() else { continue }
                    people[email, default: Person(name: other.name, email: email, seconds: 0)].seconds += meeting.duration
                }
            }
            week.slices = slices.values.sorted { $0.seconds > $1.seconds }
            week.people = Array(people.values.sorted { $0.seconds > $1.seconds }.prefix(8))
            return week
        }

        // One to ones: meetings with exactly one other person, for the people below the user.
        var pairs: [String: OneOnOne] = [:]
        var order: [String] = []
        for member in team where pairs[member.email.lowercased()] == nil {
            let email = member.email.lowercased()
            pairs[email] = OneOnOne(name: member.name, email: email, under: member.under)
            order.append(email)
        }
        // Whoever shares a meeting with the user around today is still here.
        var active = Set<String>()
        for meeting in counted.sorted(by: { $0.start < $1.start }) {
            let others = meeting.attendees.filter { !$0.isSelf }
            if meeting.end > now.addingTimeInterval(-30 * 86_400) {
                for other in others where other.response != .declined || meeting.end <= now {
                    if let email = other.email?.lowercased() { active.insert(email) }
                }
            }
            guard others.count == 1, let email = others[0].email?.lowercased(), others[0].response != .declined,
                  var pair = pairs[email] else { continue }
            if meeting.end <= now { pair.last = meeting } else if pair.next == nil { pair.next = meeting }
            pairs[email] = pair
        }
        // Only once everything is read: a half-read calendar would hide people for a moment.
        // A report's report the user never meets is normal; only direct reports are judged.
        let all = order.compactMap { pairs[$0] }
        let gone = loaded >= 1 ? all.filter { $0.under == nil && !active.contains($0.email) } : []
        let goneNames = Set(gone.map(\.name))
        let kept = all.filter { pair in !gone.contains { $0.email == pair.email } && !(pair.under.map(goneNames.contains) ?? false) }
            .map { pair in
                var pair = pair
                pair.loading = loaded < 1 && pair.last == nil
                return pair
            }
        func back(_ days: Int) -> Date { now.addingTimeInterval(-Double(days) * 86_400) }
        var periods: [Period: (now: Week, before: Week)] = [.week: (week(from: weekStart, to: weekEnd), week(from: lastStart, to: weekStart))]
        for period in Period.allCases {
            guard let days = period.days else { continue }
            periods[period] = (week(from: back(days), to: now), week(from: back(days * 2), to: back(days)))
        }
        return Insights(periods: periods, readBack: readBack, oneOnOnes: kept, gone: gone.map(\.name), loaded: loaded)
    }
}
