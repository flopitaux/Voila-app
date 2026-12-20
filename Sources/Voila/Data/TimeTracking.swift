import Foundation
import os

/// Voilà's per-task state (time tracking + Now). Persisted as a single line in the Google Task notes:
///
///     ⏱ 42m10s / 1h ▶ 2026-10-03T16:02:11Z · now
///     ⏱ now
///
/// `42m10s` = time already spent, `1h` = estimate, `▶ <date>` = running since,
/// `now` = the task is in Now (actively worked on), independent of its due date.
///
/// The task's topic (AgentDB, Spotter, Customer…) is a line of its own just above, so versions of
/// Voilà that don't know about topics keep it as part of the note:
///
///     🏷 Spotter
///
/// So is the person the task is assigned to. Google Tasks has no way to assign a task to someone
/// else through its API, so this is Voilà's own label, kept with the task:
///
///     👤 Ana Silva <ana.silva@acme.com>
struct TrackInfo: Equatable {
    var spent: TimeInterval = 0
    var estimate: TimeInterval?
    var runningSince: Date?
    var isNow = false
    /// The topic this task belongs to, if any.
    var topic: String?
    /// Who the task is assigned to: "Ana Silva <ana.silva@acme.com>", or a name alone.
    var assignee: String?

    /// "Ana Silva".
    var assigneeName: String? {
        guard let assignee else { return nil }
        let name = assignee.split(separator: "<").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        return name.isEmpty ? assigneeEmail : name
    }
    /// "ana.silva@acme.com", when the person was picked from the directory.
    var assigneeEmail: String? {
        guard let assignee, let open = assignee.lastIndex(of: "<"), let close = assignee.lastIndex(of: ">"), open < close
        else { return nil }
        return String(assignee[assignee.index(after: open)..<close]).lowercased()
    }

    var isRunning: Bool { runningSince != nil }
    var hasTime: Bool { spent >= 1 || estimate != nil || runningSince != nil }
    var isEmpty: Bool { !hasTime && !isNow }

    func elapsed(at now: Date = .now) -> TimeInterval {
        spent + (runningSince.map { max(0, now.timeIntervalSince($0)) } ?? 0)
    }

    func progress(at now: Date = .now) -> Double? {
        guard let estimate, estimate > 0 else { return nil }
        return elapsed(at: now) / estimate
    }

    /// Folds the running segment into `spent` and stops the clock.
    func paused(at now: Date = .now) -> TrackInfo {
        var copy = self
        copy.spent = elapsed(at: now).rounded()
        copy.runningSince = nil
        return copy
    }
}

enum NotesCodec {
    static let marker = "⏱"
    static let nowFlag = "now"
    static let topicMarker = "\u{1F3F7}"   // 🏷
    static let assigneeMarker = "\u{1F464}"   // 👤

    static func parse(_ notes: String?) -> (body: String, track: TrackInfo) {
        guard let notes, !notes.isEmpty else { return ("", TrackInfo()) }
        if let known = parsed.withLock({ $0[notes] }) { return known }
        let result = read(notes)
        parsed.withLock { cache in
            if cache.count > 4000 { cache.removeAll(keepingCapacity: true) }
            cache[notes] = result
        }
        return result
    }

    /// Views read a task's tracking many times per redraw: the same notes are parsed once.
    private static let parsed = OSAllocatedUnfairLock(initialState: [String: (body: String, track: TrackInfo)]())

    private static func read(_ notes: String) -> (body: String, track: TrackInfo) {
        var lines = notes.components(separatedBy: "\n")
        var track = TrackInfo()
        if let idx = lines.lastIndex(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix(marker) }) {
            track = parseLine(lines[idx])
            lines.remove(at: idx)
        }
        if let idx = lines.lastIndex(where: { topic(inLine: $0) != nil }) {
            track.topic = topic(inLine: lines[idx])
            lines.remove(at: idx)
        }
        if let idx = lines.lastIndex(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix(assigneeMarker) }) {
            let name = lines[idx].trimmingCharacters(in: .whitespaces).dropFirst(assigneeMarker.count)
                .trimmingCharacters(in: .whitespaces)
            track.assignee = name.isEmpty ? nil : name
            lines.remove(at: idx)
        }
        return (lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines), track)
    }

    static func compose(body: String, track: TrackInfo) -> String {
        let body = body.trimmingCharacters(in: .whitespacesAndNewlines)
        var meta: [String] = []
        if let assignee = track.assignee?.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces),
           !assignee.isEmpty { meta.append("\(assigneeMarker) \(assignee)") }
        if let topic = Topic.normalize(track.topic) { meta.append("\(topicMarker) \(topic)") }
        if !track.isEmpty { meta.append(trackLine(track)) }
        guard !meta.isEmpty else { return body }
        let lines = meta.joined(separator: "\n")
        return body.isEmpty ? lines : "\(body)\n\n\(lines)"
    }

    /// "Spotter" for a "🏷 Spotter" line (with or without the emoji's variation selector).
    private static func topic(inLine line: String) -> String? {
        var scalars = Substring(line.trimmingCharacters(in: .whitespaces)).unicodeScalars
        guard scalars.first == topicMarker.unicodeScalars.first else { return nil }
        scalars.removeFirst()
        if scalars.first == "\u{FE0F}" { scalars.removeFirst() }
        return Topic.normalize(String(scalars))
    }

    private static func trackLine(_ track: TrackInfo) -> String {
        var parts: [String] = []
        if track.hasTime {
            var time = DurationFormat.compact(track.spent)
            if let estimate = track.estimate { time += " / \(DurationFormat.compact(estimate))" }
            if let since = track.runningSince { time += " ▶ \(ISO8601.format(since))" }
            parts.append(time)
        }
        if track.isNow { parts.append(nowFlag) }
        return "\(marker) " + parts.joined(separator: " · ")
    }

    private static func parseLine(_ line: String) -> TrackInfo {
        var rest = line.trimmingCharacters(in: .whitespaces).dropFirst(marker.count)
            .trimmingCharacters(in: .whitespaces)
        var track = TrackInfo()
        // Trailing flags: "… · now" (or just "now" when there's no time yet).
        var segments = rest.components(separatedBy: "·").map { $0.trimmingCharacters(in: .whitespaces) }
        if segments.last?.lowercased() == nowFlag {
            track.isNow = true
            segments.removeLast()
        }
        rest = segments.joined(separator: "·").trimmingCharacters(in: .whitespaces)
        guard !rest.isEmpty else { return track }
        if let r = rest.range(of: "▶") {
            track.runningSince = ISO8601.parse(rest[r.upperBound...].trimmingCharacters(in: .whitespaces))
            rest = rest[..<r.lowerBound].trimmingCharacters(in: .whitespaces)
        }
        let parts = rest.components(separatedBy: "/").map { $0.trimmingCharacters(in: .whitespaces) }
        track.spent = parts.first.flatMap(DurationFormat.parse) ?? 0
        if parts.count > 1 { track.estimate = DurationFormat.parse(parts[1]) }
        return track
    }
}

/// Topic names, and the `#topic` shortcut typed in a task title.
enum Topic {
    /// Trimmed, single-line name without a leading "#"; nil when nothing is left.
    static func normalize(_ name: String?) -> String? {
        guard let name else { return nil }
        var text = name.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        while text.hasPrefix("#") { text.removeFirst() }
        text = text.trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : text
    }

    /// Splits "Fix login #Spotter" into the title and its topic. A word counts as a topic when it
    /// starts with "#" and contains a letter, so "#123" stays in the title.
    static func extract(from title: String) -> (title: String, topic: String?) {
        var words: [Substring] = []
        var topic: String?
        for word in title.split(separator: " ") {
            if word.hasPrefix("#"), word.dropFirst().contains(where: \.isLetter) {
                topic = normalize(String(word))
            } else {
                words.append(word)
            }
        }
        guard topic != nil, !words.isEmpty else { return (title, nil) }
        return (words.joined(separator: " "), topic)
    }
}

enum DurationFormat {
    /// Whole seconds, never negative, and safe for a value that is not a real length of time
    /// (a note edited elsewhere can hold anything): converting those to Int would crash.
    private static func whole(_ seconds: TimeInterval) -> Int {
        seconds.isFinite ? Int(min(max(0, seconds), 360_000_000)) : 0
    }

    /// "1h05m", "42m10s", "0m" — machine-friendly but readable.
    static func compact(_ seconds: TimeInterval) -> String {
        let total = whole(seconds.rounded())
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        var out = ""
        if h > 0 { out += "\(h)h" }
        if m > 0 { out += h > 0 ? String(format: "%02dm", m) : "\(m)m" }
        if s > 0 { out += String(format: "%02ds", s) }
        return out.isEmpty ? "0m" : out
    }

    /// Parses "1h30m", "45m", "90s", "1h05m10s", or a bare number of minutes.
    static func parse(_ text: String) -> TimeInterval? {
        let t = text.lowercased().replacingOccurrences(of: " ", with: "")
        // "inf", "1e30" and the like parse as numbers too: only a sane length of time counts.
        if let minutes = Double(t) { return minutes.isFinite && minutes >= 0 && minutes <= 100_000 ? minutes * 60 : nil }
        guard let match = t.wholeMatch(of: #/(?:(\d+)h)?(?:(\d+)m(?:in)?)?(?:(\d+)s)?/#),
              match.1 != nil || match.2 != nil || match.3 != nil else { return nil }
        let h = match.1.flatMap { Double($0) } ?? 0
        let m = match.2.flatMap { Double($0) } ?? 0
        let s = match.3.flatMap { Double($0) } ?? 0
        return h * 3600 + m * 60 + s
    }

    /// Stopwatch style: "4:07", "42:10", "1:05:30".
    static func clock(_ seconds: TimeInterval) -> String {
        let total = whole(seconds)
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    /// Human style: "42m", "1h 5m", "<1m".
    static func short(_ seconds: TimeInterval) -> String {
        let total = whole(seconds)
        if total < 60 { return total == 0 ? "0m" : "<1m" }
        let h = total / 3600, m = (total % 3600) / 60
        if h == 0 { return "\(m)m" }
        return m == 0 ? "\(h)h" : "\(h)h \(m)m"
    }
}

enum ISO8601 {
    nonisolated(unsafe) private static let plain = ISO8601DateFormatter()
    nonisolated(unsafe) private static let fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    static func parse(_ string: String) -> Date? { fractional.date(from: string) ?? plain.date(from: string) }
    static func format(_ date: Date) -> String { plain.string(from: date) }
}

/// Google Tasks stores due as a date at midnight UTC; only the date part is meaningful.
enum DueDate {
    static func date(from due: String?) -> Date? {
        guard let due, due.count >= 10 else { return nil }
        let parts = due.prefix(10).split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return Calendar.current.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    static func string(from date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02dT00:00:00.000Z", c.year!, c.month!, c.day!)
    }

    enum Urgency { case overdue, today, soon, later }

    static func label(for date: Date) -> (text: String, urgency: Urgency) {
        let cal = Calendar.current
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: .now), to: cal.startOfDay(for: date)).day ?? 0
        switch days {
        case ..<(-1): return ("\(-days)d overdue", .overdue)
        case -1: return ("Yesterday", .overdue)
        case 0: return ("Today", .today)
        case 1: return ("Tomorrow", .soon)
        case 2..<7: return (date.formatted(.dateTime.weekday(.abbreviated)), .later)
        default: return (date.formatted(.dateTime.month(.abbreviated).day()), .later)
        }
    }
}
