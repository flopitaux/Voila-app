import SwiftUI

/// The meetings of today, or of one of the coming days, in time order, shown above the task list
/// in the Today view.
struct TodayAgenda: View {
    @Environment(AppModel.self) private var model
    /// Days ahead of today. Other days are a peek: the view opens on today every time.
    @State private var dayOffset: Int

    /// The whole day at once, with nothing to unfold: for the panel that shows only the calendar.
    var showsAll = false

    init(dayOffset: Int = 0, showsAll: Bool = false) {
        _dayOffset = State(initialValue: dayOffset)
        self.showsAll = showsAll
    }

    private var showsToday: Bool { dayOffset == 0 }

    /// Compact by default, so a full day of meetings doesn't push the tasks out of sight:
    /// the meeting that is on and the next few. "Show all" lists the rest of the day.
    @State private var expanded = false
    private static let compactCount = 3

    var body: some View {
        TimelineView(.periodic(from: .now, by: 20)) { context in
            content(now: context.date)
        }
    }

    @ViewBuilder
    private func content(now: Date) -> some View {
        let calendar = model.calendar
        let day = Calendar.current.date(byAdding: .day, value: dayOffset, to: now) ?? now
        let meetings = calendar.meetings(on: day)
        let issues = model.showsCalendar && calendar.hasLoaded ? calendar.issues(now: now) : []
        VStack(spacing: 6) {
            // Today the count is what is left of the day.
            header(day: day, count: meetings.filter { !$0.isDeclined && (!showsToday || $0.end > now) }.count)

            // What is worth a look in the coming days, whichever day is shown.
            if !issues.isEmpty { IssuesRow(issues: issues) }

            if !model.showsCalendar {
                ConnectCalendarCard()
            } else if let error = calendar.errorMessage {
                note(error, symbol: "exclamationmark.triangle", tint: Theme.overdue)
            } else if !calendar.hasLoaded {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(.vertical, 12)
            } else if meetings.isEmpty {
                note(emptyText(day), symbol: "sparkles", tint: .secondary)
            } else {
                // Today, meetings that are over are left out (the menu bar timeline keeps them).
                let remaining = showsToday ? meetings.filter { $0.end > now } : meetings
                let shown = expanded || showsAll ? remaining : compact(remaining, now: now)
                // The "now" line sits before the first meeting still to come (or stands alone when
                // the day is over), unless a meeting is on: its own row is highlighted instead.
                let showsNow = showsToday && calendar.current(at: now) == nil
                let nextIndex = shown.firstIndex { $0.start > now }
                let gaps = freeTime(before: remaining)
                ForEach(Array(shown.enumerated()), id: \.element.occurrenceKey) { index, meeting in
                    // The "now" line already says how long you are free until the next meeting.
                    if showsNow && index == nextIndex {
                        // A task dropped here starts now, until the next meeting at the latest.
                        let start = Date(timeIntervalSince1970: (now.timeIntervalSince1970 / 300).rounded(.up) * 300)
                        NowLine(now: now, next: calendar.next(after: now))
                            .taskSlot(start: start, limit: meeting.start.timeIntervalSince(start))
                    } else if let gap = gaps[meeting.occurrenceKey] {
                        FreeTimeRow(start: gap.start, duration: gap.duration)
                            .taskSlot(start: gap.start, limit: gap.duration)
                    }
                    MeetingRow(meeting: meeting, now: now,
                               warnings: issues.filter { $0.meeting.occurrenceKey == meeting.occurrenceKey })
                }
                if showsNow && nextIndex == nil {
                    NowLine(now: now, next: nil)
                        .taskSlot(start: Date(timeIntervalSince1970: (now.timeIntervalSince1970 / 300).rounded(.up) * 300), limit: nil)
                }
                if !showsAll, remaining.count > compact(remaining, now: now).count {
                    moreButton(hidden: remaining.count - shown.count)
                }
            }
        }
        .padding(.bottom, 8)
        .animation(.smooth(duration: 0.25), value: dayOffset)
        .animation(.smooth(duration: 0.25), value: expanded)
        .onChange(of: dayOffset) { expanded = false }
    }

    /// Gaps of a quarter of an hour or more between the meetings you are expected at, keyed by
    /// the row each one sits above. Declined meetings don't fill a gap: the gap goes above them.
    private func freeTime(before meetings: [Meeting]) -> [String: (start: Date, duration: TimeInterval)] {
        var gaps: [String: (start: Date, duration: TimeInterval)] = [:]
        var busyUntil: Date?
        var declinedInGap: Meeting?
        for meeting in meetings {
            if meeting.isDeclined {
                if declinedInGap == nil, let end = busyUntil, meeting.start >= end { declinedInGap = meeting }
                continue
            }
            if let end = busyUntil, meeting.start.timeIntervalSince(end) >= Self.shortestGap {
                gaps[(declinedInGap ?? meeting).occurrenceKey] = (end, meeting.start.timeIntervalSince(end))
            }
            if meeting.end >= busyUntil ?? meeting.end { busyUntil = meeting.end; declinedInGap = nil }
        }
        return gaps
    }
    private static let shortestGap: TimeInterval = 15 * 60

    /// What is on now, plus the next few to come.
    private func compact(_ meetings: [Meeting], now: Date) -> [Meeting] {
        let onNow = meetings.filter { $0.start <= now }
        return onNow + meetings.filter { $0.start > now }.prefix(Self.compactCount)
    }

    /// "9 more ⌄" under the compact list, "Show less ⌃" under the full one.
    private func moreButton(hidden: Int) -> some View {
        Button { expanded.toggle() } label: {
            HStack(spacing: 5) {
                Text(expanded ? "Show less" : "\(hidden) more")
                Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.system(size: 9, weight: .bold))
            }
            .font(.voila(11, .semibold))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5)
            .background(.primary.opacity(0.05), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .padding(.horizontal, 4)
        .help(expanded ? "Show only what is next" : "Show the rest of the day's meetings")
    }

    private func header(day: Date, count: Int) -> some View {
        HStack(spacing: 6) {
            let canSummarize = model.showsCalendar && model.calendar.hasLoaded
            Button { model.showDayPlan(dayOffset: dayOffset) } label: {
                HStack(spacing: 6) {
                    Image(systemName: "calendar").font(.system(size: 10, weight: .semibold))
                    Text(day.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)))
                    if canSummarize {
                        Text("\(count)").monospacedDigit().foregroundStyle(.tertiary)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(.tertiary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointerStyle(canSummarize ? .link : .default)
            .disabled(!canSummarize)
            .help("Open the day: meetings, free time and tasks, and plan it")
            Spacer()
            if model.showsCalendar { dayPicker }
        }
        .font(.voila(12, .semibold))
        .foregroundStyle(.secondary)
        .padding(.leading, 10)
        .padding(.trailing, 4)
        .padding(.top, 2)
    }

    private func emptyText(_ day: Date) -> String {
        switch dayOffset {
        case 0: "No meetings today"
        case 1: "No meetings tomorrow"
        default: "No meetings on \(day.formatted(.dateTime.weekday(.wide)))"
        }
    }

    /// "‹ Today ›": step through the coming days, or jump back to today.
    private var dayPicker: some View {
        HStack(spacing: 2) {
            stepButton("chevron.left", by: -1, help: "Previous day")
            Button { dayOffset = 0 } label: {
                Text("Today")
                    .font(.voila(11, .semibold))
                    .fixedSize()   // never wraps in a narrow sidebar
                    .foregroundStyle(showsToday ? AnyShapeStyle(Theme.tint2) : AnyShapeStyle(.secondary))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background(Theme.tint2.opacity(showsToday ? 0.18 : 0), in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .help("Back to today")
            stepButton("chevron.right", by: 1, help: "Next day")
        }
        .padding(2)
        .background(.primary.opacity(0.05), in: Capsule())
    }

    private func stepButton(_ symbol: String, by step: Int, help: String) -> some View {
        let target = dayOffset + step
        let enabled = (0...CalendarStore.daysAhead).contains(target)
        return Button { dayOffset = target } label: {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(enabled ? AnyShapeStyle(.secondary) : AnyShapeStyle(.quaternary))
                .frame(width: 22, height: 20)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .pointerStyle(enabled ? .link : .default)
        .disabled(!enabled)
        .help(help)
    }

    private func note(_ text: String, symbol: String, tint: Color) -> some View {
        Label(text, systemImage: symbol)
            .font(.voila(12))
            .foregroundStyle(tint)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
    }
}

/// "● Now 14:05 · 45 min free": where the day stands between two meetings.
private struct NowLine: View {
    var now: Date
    var next: Meeting?

    private var hint: String {
        guard let next, Calendar.current.isDate(next.start, inSameDayAs: now) else { return "free for the rest of the day" }
        let gap = next.start.timeIntervalSince(now)
        return gap < 5 * 60 ? "next meeting in \(max(1, Int((gap / 60).rounded(.up)))) min"
                            : "\(DurationFormat.short(gap)) free"
    }

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(Theme.accent).frame(width: 7, height: 7)
            Text(now.formatted(date: .omitted, time: .shortened))
                .font(.voila(11, .semibold))
                .monospacedDigit()
                .foregroundStyle(Theme.accent)
            Text(hint)
                .font(.voila(11))
                .foregroundStyle(.secondary)
            Rectangle().fill(Theme.tint.opacity(0.35)).frame(height: 1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 3)
    }
}

/// "16:30 ┊ 1h 30m free": a slim marker for the open time between two meetings.
private struct FreeTimeRow: View {
    var start: Date
    var duration: TimeInterval

    var body: some View {
        HStack(spacing: 10) {
            Text(start.formatted(date: .omitted, time: .shortened))
                .font(.voila(10))
                .monospacedDigit()
                .foregroundStyle(.tertiary)
                .frame(width: 58, alignment: .trailing)
            Line().stroke(.tertiary, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [1, 4]))
                .frame(width: 3, height: 14)
            Text("\(DurationFormat.short(duration)) free")
                .font(.voila(11))
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 1)
        .help("Nothing on your calendar")
    }

    private struct Line: Shape {
        func path(in rect: CGRect) -> Path {
            Path { $0.move(to: CGPoint(x: rect.midX, y: rect.minY)); $0.addLine(to: CGPoint(x: rect.midX, y: rect.maxY)) }
        }
    }
}

private struct MeetingRow: View {
    @Environment(AppModel.self) private var model
    var meeting: Meeting
    var now: Date
    var warnings: [MeetingIssue] = []
    @State private var hovering = false

    private var isOngoing: Bool { meeting.isOngoing(at: now) && !meeting.isDeclined }
    private var isPast: Bool { meeting.end <= now }
    /// Join shows from 10 minutes before the start until the end.
    private var canJoin: Bool {
        meeting.link != nil && !meeting.isDeclined && !isPast && meeting.start.timeIntervalSince(now) <= 10 * 60
    }

    private var subtitle: String {
        if isOngoing {
            return "Now · \(max(1, Int((meeting.end.timeIntervalSince(now) / 60).rounded(.up)))) min left"
        }
        if meeting.isDeclined { return "Declined" }
        var parts: [String] = []
        if let audience = meeting.audience { parts.append(audience.rawValue) }
        if let link = meeting.link, link.service != .other { parts.append(link.service.rawValue) }
        else if let location = meeting.location {
            parts.append(LocationFlag.flag(for: location).map { "\($0) \(location)" } ?? location)
        }
        let others = meeting.attendees.filter { !$0.isSelf }.count
        if others > 0 { parts.append(others == 1 ? meeting.attendees.first { !$0.isSelf }!.name : "\(others) people") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .trailing, spacing: 1) {
                Text(meeting.start.formatted(date: .omitted, time: .shortened))
                    .font(.voila(12, .semibold))
                    .monospacedDigit()
                Text(DurationFormat.short(meeting.duration))
                    .font(.voila(10))
                    .foregroundStyle(.secondary)
            }
            .frame(width: 58, alignment: .trailing)

            Capsule()
                .fill(isOngoing ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(meeting.color.opacity(meeting.isDeclined ? 0.3 : 1)))
                .frame(width: 3)
                .padding(.vertical, 1)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(meeting.title)
                        .font(.voila(13, .medium))
                        .strikethrough(meeting.isDeclined)
                        .lineLimit(1)
                    if !warnings.isEmpty {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(Theme.warnText)
                            .help(warnings.map(\.text).joined(separator: "\n"))
                    }
                }
                if !subtitle.isEmpty {
                    HStack(spacing: 4) {
                        // The service's own icon, when its app is installed.
                        if let link = meeting.link, link.service.appIcon != nil, !meeting.isDeclined {
                            ServiceIcon(service: link.service, size: 14)
                        }
                        Text(subtitle)
                            .font(.voila(11, isOngoing ? .semibold : .regular))
                            .foregroundStyle(isOngoing ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.secondary))
                            .lineLimit(1)
                    }
                }
            }

            Spacer(minLength: 0)

            if canJoin, let link = meeting.link {
                Button { model.join(meeting) } label: {
                    HStack(spacing: 4) {
                        ServiceIcon(service: link.service, size: 16)
                        Text("Join")
                    }
                        .font(.voila(11, .semibold))
                        .foregroundStyle(.white)
                        .padding(.leading, 6)
                        .padding(.trailing, 9)
                        .padding(.vertical, 3)
                        .background(Theme.accent, in: Capsule())
                }
                .buttonStyle(.plain)
                .pointerStyle(.link)
                .help(link.joinTitle)
            } else if !isPast, meeting.myResponse == .needsAction || meeting.myResponse == .tentative {
                Image(systemName: meeting.myResponse.symbol)
                    .font(.voila(12))
                    .foregroundStyle(.tertiary)
                    .help(meeting.myResponse == .tentative ? "You replied Maybe" : "You haven't replied yet")
            }
        }
        .frame(minHeight: 30)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .opacity(isPast || meeting.isDeclined ? 0.5 : 1)
        .background {
            let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
            // Your reply shows in the row itself: a plain card when accepted, hatched for Maybe,
            // an empty dashed outline when you haven't answered, dimmed and struck through when declined.
            let unanswered = meeting.myResponse == .needsAction
            let flat = isPast || meeting.isDeclined || unanswered
            shape
                .fill(Theme.surface.opacity(unanswered ? 0.25 : flat ? 0.6 : 1))
                .overlay {
                    if meeting.myResponse == .tentative {
                        Stripes(color: meeting.color.opacity(0.13)).clipShape(shape)
                    }
                }
                .overlay(shape.fill(Theme.tint.opacity(isOngoing ? 0.14 : 0)))
                .overlay(shape.fill(.primary.opacity(hovering ? 0.04 : 0)))
                .overlay {
                    if isOngoing {
                        shape.strokeBorder(Theme.tint.opacity(0.45))
                    } else if unanswered {
                        shape.strokeBorder(meeting.color.opacity(0.7), style: StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
                    } else {
                        shape.strokeBorder(Theme.cardStroke)
                    }
                }
                .shadow(color: .black.opacity(flat ? 0 : 0.18), radius: 3, y: 1)
        }
        .contentShape(Rectangle())
        .onTapGesture { model.showMeeting(meeting) }
        .onHover { hovering = $0 }
        .pointerStyle(.link)
        .help("Show people and topics")
    }
}

/// Shown when the Google connection predates the calendar permission.
private struct ConnectCalendarCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("See today's meetings here")
                .font(.voila(14, .semibold))
            Text("Voilà shows your day next to your tasks and brings up a card when a meeting starts. It only reads your calendar's events.")
                .font(.voila(12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if model.auth.isSigningIn {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Finish in your browser…").foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancel") { model.auth.cancelSignIn() }
                }
                .font(.voila(12))
            } else {
                Button { model.connectCalendar() } label: {
                    Label("Connect Google Calendar", systemImage: "calendar.badge.plus")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .tint(Theme.tint)
            }
        }
        .padding(14)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.cardStroke))
    }
}

/// "3 things to check": opens the list of what is worth a look before the coming meetings.
private struct IssuesRow: View {
    @Environment(AppModel.self) private var model
    var issues: [MeetingIssue]
    @State private var showsList = false

    var body: some View {
        Button { showsList = true } label: {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10))
                Text(issues.count == 1 ? "1 thing to check" : "\(issues.count) things to check")
                Spacer()
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).opacity(0.6)
            }
            .font(.voila(12, .semibold))
            .foregroundStyle(Theme.warnText)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Theme.warn.opacity(0.14), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .popover(isPresented: $showsList, arrowEdge: .trailing) {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(issues) { issue in
                        HStack(alignment: .top, spacing: 9) {
                            Image(systemName: issue.kind.symbol).frame(width: 18).foregroundStyle(Theme.warnText).padding(.top, 1)
                            Button {
                                showsList = false
                                model.showMeeting(issue.meeting)
                            } label: {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(issue.meeting.title).font(.voila(13, .semibold)).lineLimit(1)
                                    Text("\(issue.meeting.start.formatted(.dateTime.weekday(.abbreviated).hour().minute())) · \(issue.text)")
                                        .font(.voila(11)).foregroundStyle(Theme.soft).lineLimit(2)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .pointerStyle(.link)
                            .help("Open the meeting")
                            Button("Ignore") { model.calendar.ignore(issue) }
                                .controlSize(.small)
                                .help("Hide this for this meeting")
                        }
                    }
                }
                .padding(14)
            }
            .frame(width: 360)
            .frame(maxHeight: 420)
            .fixedSize(horizontal: false, vertical: true)
            .background(Theme.background.padding(-80))
        }
    }
}

/// Makes a free stretch of the day take a task dragged from the list: the task gets a block on
/// the calendar that starts there, for its estimate or until the stretch ends.
struct TaskSlot: ViewModifier {
    @Environment(AppModel.self) private var model
    var start: Date
    var limit: TimeInterval?
    @State private var targeted = false

    func body(content: Content) -> some View {
        if model.canScheduleTasks, (limit ?? .infinity) >= 15 * 60 {
            content
                .padding(.vertical, targeted ? 6 : 0)
                .background {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Theme.tint.opacity(targeted ? 0.16 : 0))
                        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(Theme.tint.opacity(targeted ? 0.6 : 0), style: StrokeStyle(lineWidth: 1.2, dash: [4, 3])))
                }
                .overlay(alignment: .trailing) {
                    if targeted {
                        Text("Hold this time").font(.voila(11, .semibold)).foregroundStyle(Theme.tintText).padding(.trailing, 12)
                    }
                }
                .contentShape(Rectangle())
                .dropDestination(for: String.self) { ids, _ in
                    guard let id = ids.first, model.store.task(withID: id) != nil else { return false }
                    model.schedule(taskID: id, at: start, limit: limit)
                    return true
                } isTargeted: { over in withAnimation(.smooth(duration: 0.15)) { targeted = over } }
                .help("Drop a task here to hold this time for it")
        } else {
            content
        }
    }
}

extension View {
    func taskSlot(start: Date, limit: TimeInterval?) -> some View { modifier(TaskSlot(start: start, limit: limit)) }
}
