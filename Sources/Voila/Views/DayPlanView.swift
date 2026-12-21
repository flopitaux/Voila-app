import SwiftUI

/// The Day window (a click on the date in the Today view, or Summary under the menu bar
/// timeline): one day at a glance, and the place to plan it. The headline of the morning
/// digest and four figures (meetings, time in them, free time, tasks) across the top; then two
/// columns: the day as a calendar, drawn to scale with its free stretches, and the day's tasks,
/// each of which can be given one of those stretches. **Plan the Day** does it for all at once.
struct DayPlanView: View {
    @Environment(AppModel.self) private var model
    /// Days ahead of today: kept by the model, which opens the window on the day asked for.
    private var dayOffset: Int {
        get { model.dayPlanOffset }
        nonmutating set { model.dayPlanOffset = newValue }
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let now = context.date
            let day = Calendar.current.date(byAdding: .day, value: dayOffset, to: now) ?? now
            content(day: day, now: now)
        }
        .frame(minWidth: 720, maxWidth: .infinity, minHeight: 420, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.background)
        .animation(.smooth(duration: 0.25), value: dayOffset)
    }

    // MARK: Header

    private func header(day: Date, now: Date) -> some View {
        let text = model.digest(for: day, now: now)
        return HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(day.formatted(.dateTime.weekday(.wide).day().month(.wide)))
                    .font(.voila(20, .bold))
                    .lineLimit(1)
                if model.showsCalendar {
                    Text(text.title)
                        .font(.voila(12, .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            HStack(spacing: 2) {
                stepButton("chevron.left", by: -1, help: "Previous day")
                Button { dayOffset = 0 } label: {
                    Text("Today")
                        .font(.voila(11, .semibold))
                        .fixedSize()
                        .foregroundStyle(dayOffset == 0 ? AnyShapeStyle(Theme.tint2) : AnyShapeStyle(.secondary))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3)
                        .background(Theme.tint2.opacity(dayOffset == 0 ? 0.18 : 0), in: Capsule())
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

    // MARK: Content

    @ViewBuilder
    private func content(day: Date, now: Date) -> some View {
        let cal = Calendar.current
        let calendar = model.calendar
        let isToday = cal.isDate(day, inSameDayAs: now)
        let events = model.showsCalendar ? calendar.meetings(on: day).filter { !$0.isDeclined } : []
        // Meetings you are going to: an invitation you haven't answered is under To Check.
        let meetings = events.filter { $0.hasGuests && !$0.isAllDay && $0.myResponse != .needsAction }
        let unanswered = events.filter { $0.hasGuests && !$0.isAllDay && $0.myResponse == .needsAction }.count
        let gaps = model.showsCalendar ? calendar.freeGaps(on: day, now: now) : []
        let tasks = model.tasks(on: day, now: now)
        let issues = model.showsCalendar && calendar.hasLoaded
            ? calendar.issues(now: now).filter { cal.isDate($0.meeting.start, inSameDayAs: day) } : []
        let plan = model.plan(for: day, now: now)
        let upcoming = model.upcomingTasks(after: day, now: now)
        // Every task shown that has no time held yet: what a free stretch's + menu offers.
        let unplaced = plan.placed.map(\.task) + plan.left + upcoming.filter { calendar.block(forTask: $0.id, now: now) == nil }
        let free = gaps.reduce(0) { $0 + $1.duration }
        let need = tasks.filter { calendar.block(forTask: $0.id, now: now) == nil }.reduce(0) { $0 + model.blockLength(for: $1) }

        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                header(day: day, now: now)
                if model.showsCalendar {
                    HStack(spacing: 10) {
                        stat("Meetings", "\(meetings.count)", meetings.isEmpty ? "none" : spanText(meetings))
                            .help(unanswered == 0 ? "The meetings with other people that you accepted or answered Maybe to"
                                  : "The meetings with other people that you accepted or answered Maybe to. Not counted: \(unanswered) you haven't answered")
                        stat("In meetings", DurationFormat.short(Meeting.occupied(meetings)), audienceText(meetings))
                            .help("The time those meetings take. Where two overlap, the time counts once")
                        stat(isToday ? "Free time left" : "Free time", gaps.isEmpty ? "0m" : DurationFormat.short(free),
                             gaps.isEmpty ? "in your working hours" : "longest \(DurationFormat.short(gaps.map(\.duration).max() ?? 0))")
                        stat("Tasks", "\(tasks.count)", tasks.isEmpty ? "none for this day"
                             : need == 0 ? "all have time held" : "\(DurationFormat.short(need)) to place",
                             tint: need > free && need > 0 ? Theme.overdueText : nil)
                    }
                }
            }
            .padding(.horizontal, 18).padding(.top, 16).padding(.bottom, 14)
            Rectangle().fill(Theme.cardStroke).frame(height: 1)

            HStack(alignment: .top, spacing: 0) {
                // The day, as a calendar.
                Group {
                    if !model.showsCalendar {
                        note("Connect Google Calendar from the Today view to see your meetings and free time here.")
                            .padding(18)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    } else if !calendar.hasLoaded {
                        ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        DayCalendar(events: events, gaps: gaps, tasks: unplaced, now: now, day: day)
                            .id(dayOffset)   // a fresh scroll position for each day
                    }
                }
                .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)

                Rectangle().fill(Theme.cardStroke).frame(width: 1)

                // The day's tasks, and what to check.
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        tasksSection(tasks: tasks, plan: plan, gaps: gaps, day: day, now: now, isToday: isToday)
                        if !upcoming.isEmpty {
                            section("Coming Up") {
                                ForEach(upcoming, id: \.id) { task in
                                    TaskLine(task: task, day: day, now: now, gaps: gaps, showsDeadline: true)
                                }
                                note("Due in the 7 days after this one. Plan the Day leaves them where they are; hold time for one yourself to get ahead.")
                            }
                        }
                        if !issues.isEmpty { checks(issues) }
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .defaultScrollAnchor(.top)
                .frame(width: 350)
            }
        }
    }

    @ViewBuilder
    private func tasksSection(tasks: [GTask], plan: (placed: [(task: GTask, start: Date, length: TimeInterval)], left: [GTask]),
                              gaps: [DateInterval], day: Date, now: Date, isToday: Bool) -> some View {
        section("Tasks", trailing: {
            if model.canScheduleTasks, !plan.placed.isEmpty {
                Button { model.planDay(day) } label: {
                    Label("Plan the Day", systemImage: "wand.and.stars")
                        .font(.voila(11, .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(Theme.accent, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .pointerStyle(.link)
                .help(plan.placed.count == 1 ? "Hold time for the task that has none, in the first free stretch it fits in"
                      : "Hold time for the \(plan.placed.count) tasks that have none, each in the first free stretch it fits in")
            }
        }) {
            if tasks.isEmpty {
                note(isToday ? "No task in Now and none due today." : "No task due on this day.")
            }
            ForEach(tasks, id: \.id) { task in
                TaskLine(task: task, day: day, now: now, gaps: gaps)
            }
            if model.canScheduleTasks, !plan.left.isEmpty, !tasks.isEmpty {
                note(gaps.isEmpty
                     ? (isToday ? "No free time left in your working hours today: these tasks can't be placed."
                                : "No free time in your working hours that day: these tasks can't be placed.")
                     : plan.left.count == 1 ? "1 task is longer than any free stretch of the day."
                     : "\(plan.left.count) tasks don't fit in the free stretches of the day.")
            } else if !model.canScheduleTasks, model.showsCalendar, !tasks.isEmpty {
                note("To put tasks on the calendar, turn on “Hold time for tasks on the calendar” in Settings ▸ General.")
            } else if model.canScheduleTasks, !gaps.isEmpty, !(plan.placed.isEmpty && plan.left.isEmpty) {
                note("Drag a task onto a free stretch of the day, or use its Hold Time menu.")
            }
        }
    }

    private func checks(_ issues: [MeetingIssue]) -> some View {
        section("To Check") {
            ForEach(issues) { issue in
                Button { model.showMeeting(issue.meeting) } label: {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: issue.kind.symbol)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Theme.warnText)
                            .frame(width: 16)
                            .padding(.top, 2)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(issue.meeting.title).font(.voila(12, .medium)).lineLimit(1)
                            Text(issue.text).font(.voila(11)).foregroundStyle(.secondary).lineLimit(2)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(Theme.warn.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointerStyle(.link)
                .help("Open the meeting")
            }
        }
    }

    /// "09:30 – 17:45": from the first start to the last end.
    private func spanText(_ meetings: [Meeting]) -> String {
        guard let first = meetings.map(\.start).min(), let last = meetings.map(\.end).max() else { return "" }
        return "\(first.formatted(date: .omitted, time: .shortened)) – \(last.formatted(date: .omitted, time: .shortened))"
    }

    private func audienceText(_ meetings: [Meeting]) -> String {
        let outside = meetings.filter { $0.audience == .outside }.count
        return outside == 0 ? "none external" : "\(outside) external"
    }

    // MARK: Pieces

    private func stat(_ title: String, _ value: String, _ detail: String, tint: Color? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.voila(11)).foregroundStyle(.secondary).lineLimit(1)
            Text(value).font(.voila(18, .bold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            Text(detail).font(.voila(10)).foregroundStyle(tint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.secondary))
                .lineLimit(1).minimumScaleFactor(0.8)
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.cardStroke))
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        section(title, trailing: { EmptyView() }, content: content)
    }

    private func section(_ title: String, @ViewBuilder trailing: () -> some View, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.voila(13, .bold))
                Spacer()
                trailing()
            }
            .frame(minHeight: 24)
            content()
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.voila(11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 2)
    }
}

/// A task of the day: its title, how long it needs, and the time held for it or a menu of the
/// day's free stretches to hold one. It can also be dragged onto a free stretch.
private struct TaskLine: View {
    @Environment(AppModel.self) private var model
    var task: GTask
    var day: Date
    var now: Date
    var gaps: [DateInterval]
    /// For a task that is not due yet: "due Wed 23 Dec" next to what it needs.
    var showsDeadline = false

    /// "due tomorrow", "due Wed 23 Dec".
    private var deadline: String? {
        guard showsDeadline, let due = task.dueDate else { return nil }
        let cal = Calendar.current
        if let tomorrow = cal.date(byAdding: .day, value: 1, to: now), cal.isDate(due, inSameDayAs: tomorrow) { return "due tomorrow" }
        return "due \(due.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)))"
    }

    var body: some View {
        let store = model.store
        let block = model.calendar.block(forTask: task.id, now: now)
        let length = model.blockLength(for: task)
        HStack(spacing: 8) {
            Image(systemName: block == nil ? "circle" : "calendar.badge.checkmark")
                .font(.system(size: 12))
                .foregroundStyle(block == nil ? AnyShapeStyle(.tertiary) : AnyShapeStyle(Theme.tintText))
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(task.displayTitle).font(.voila(13, .medium)).lineLimit(1)
                HStack(spacing: 5) {
                    Text(task.track.estimate == nil ? "\(DurationFormat.short(length)) (no estimate)" : "\(DurationFormat.short(length)) left")
                    if let deadline {   // before the topic: it is what the row is listed for
                        Text("·")
                        Text(deadline).foregroundStyle(Theme.warnText)
                    }
                    if let topic = store.topic(of: task) {
                        Text("·")
                        Text(topic).foregroundStyle(store.color(ofTopic: topic))
                    }
                    if store.isDue(task) {
                        Text("·")
                        Text(task.dueDate.map { Calendar.current.isDate($0, inSameDayAs: now) } == true ? "due today" : "overdue")
                            .foregroundStyle(Theme.overdueText)
                    }
                }
                .font(.voila(11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            Spacer(minLength: 4)
            if let block {
                HStack(spacing: 4) {
                    Text(Calendar.current.isDate(block.start, inSameDayAs: day)
                         ? block.start.formatted(date: .omitted, time: .shortened) : AppModel.slotLabel(block.start, now: now))
                        .font(.voila(11, .semibold)).monospacedDigit()
                    Button { model.unschedule(taskID: task.id) } label: {
                        Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                            .frame(width: 16, height: 16).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .pointerStyle(.link)
                    .help("Take it off the calendar")
                }
                .foregroundStyle(Theme.tintText)
                .padding(.leading, 9).padding(.trailing, 3).padding(.vertical, 2)
                .background(Theme.tint.opacity(0.14), in: Capsule())
                .help("Time held: \(block.timeRange)")
            } else if model.canScheduleTasks, !gaps.isEmpty {
                Menu {
                    ForEach(gaps, id: \.start) { gap in
                        Button("\(gap.start.formatted(date: .omitted, time: .shortened)) · \(DurationFormat.short(gap.duration)) free"
                               + (gap.duration < length ? " (shorter than the task)" : "")) {
                            model.schedule(taskID: task.id, at: gap.start, limit: gap.duration)
                        }
                    }
                } label: {
                    Text("Hold Time").font(.voila(11, .semibold))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Pick a free stretch of the day for this task")
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.cardStroke))
        .contentShape(Rectangle())
        .draggable(task.id)
    }
}

/// The day as a calendar: hours down the side, every event drawn to scale (overlapping ones
/// side by side), the time held for tasks, and the free stretches of the working hours as
/// dashed blocks that take a task (dropped on them, or picked from their + menu).
private struct DayCalendar: View {
    @Environment(AppModel.self) private var model
    /// The day's events, declined ones left out.
    var events: [Meeting]
    var gaps: [DateInterval]
    /// The day's tasks with no time held yet.
    var tasks: [GTask]
    var now: Date
    var day: Date

    private static let hourHeight: CGFloat = 64
    private static let gutter: CGFloat = 52

    private var isToday: Bool { Calendar.current.isDate(day, inSameDayAs: now) }
    private var timed: [Meeting] { events.filter { !$0.isAllDay } }

    private struct Slot: Identifiable {
        let meeting: Meeting
        let column: Int
        let columns: Int
        var id: String { meeting.occurrenceKey }
    }

    /// Working hours, stretched to include earlier or later events and the current time.
    private var hours: ClosedRange<Int> {
        let cal = Calendar.current
        let focus = model.calendar.focus
        var first = focus.dayStart / 60, last = (focus.dayEnd + 59) / 60
        for meeting in timed {
            first = min(first, cal.component(.hour, from: meeting.start))
            let end = cal.dateComponents([.hour, .minute], from: meeting.end)
            last = max(last, cal.isDate(meeting.end, inSameDayAs: meeting.start) ? (end.hour ?? 0) + ((end.minute ?? 0) > 0 ? 1 : 0) : 24)
        }
        if isToday {
            let hour = cal.component(.hour, from: now)
            first = min(first, hour)
            last = max(last, hour + 1)
        }
        return max(0, first)...max(max(0, first) + 1, min(24, last))
    }

    /// Overlapping events share the width, side by side.
    private var slots: [Slot] {
        var result: [Slot] = []
        var cluster: [(meeting: Meeting, column: Int)] = []
        var clusterEnd = Date.distantPast
        func flush() {
            let columns = (cluster.map(\.column).max() ?? 0) + 1
            result += cluster.map { Slot(meeting: $0.meeting, column: $0.column, columns: columns) }
            cluster = []
        }
        for meeting in timed.sorted(by: { $0.start < $1.start }) {
            if meeting.start >= clusterEnd { flush() }
            var column = 0
            while cluster.contains(where: { $0.column == column && $0.meeting.end > meeting.start }) { column += 1 }
            cluster.append((meeting, column))
            clusterEnd = max(clusterEnd, meeting.end)
        }
        flush()
        return result
    }

    private func y(_ date: Date, in hours: ClosedRange<Int>) -> CGFloat {
        let hour = date.timeIntervalSince(Calendar.current.startOfDay(for: day)) / 3600
        return CGFloat(min(max(hour, Double(hours.lowerBound)), Double(hours.upperBound)) - Double(hours.lowerBound)) * Self.hourHeight
    }

    var body: some View {
        let hours = self.hours
        let height = CGFloat(hours.upperBound - hours.lowerBound) * Self.hourHeight
        VStack(alignment: .leading, spacing: 0) {
            let allDay = events.filter(\.isAllDay)
            if !allDay.isEmpty {
                HStack(spacing: 6) {
                    Text("All day").font(.voila(10, .medium)).foregroundStyle(.secondary)
                        .frame(width: Self.gutter - 8, alignment: .trailing)
                    ForEach(allDay, id: \.occurrenceKey) { event in
                        Text(event.title).font(.voila(11, .medium)).lineLimit(1)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(event.color.opacity(0.22), in: Capsule())
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                Rectangle().fill(Theme.cardStroke).frame(height: 1)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    ZStack(alignment: .topLeading) {
                        ForEach(Array(hours), id: \.self) { hour in
                            HStack(spacing: 8) {
                                Text(hour == 24 ? "" : label(hour))
                                    .font(.voila(10, .medium)).monospacedDigit().foregroundStyle(.secondary)
                                    .frame(width: Self.gutter - 8, alignment: .trailing)
                                Rectangle().fill(Theme.cardStroke).frame(height: 1)
                            }
                            .frame(height: 12)
                            .offset(y: CGFloat(hour - hours.lowerBound) * Self.hourHeight - 6)
                        }
                        if isToday {
                            // What the calendar scrolls to when it opens.
                            VStack(spacing: 0) {
                                Color.clear.frame(height: max(0, y(now, in: hours)))
                                Color.clear.frame(height: 1).id("now")
                            }
                            .allowsHitTesting(false)
                        }
                        if isToday {   // under the blocks: the meeting that is on is highlighted itself
                            HStack(spacing: 0) {
                                Spacer().frame(width: Self.gutter - 5)
                                Circle().fill(Theme.overtime).frame(width: 8, height: 8)
                                Rectangle().fill(Theme.overtime).frame(height: 1.5)
                            }
                            .frame(height: 8)
                            .offset(y: y(now, in: hours) - 4)
                            .allowsHitTesting(false)
                        }
                        GeometryReader { geo in
                            let width = geo.size.width - Self.gutter
                            ForEach(gaps, id: \.start) { gap in
                                let top = y(gap.start, in: hours)
                                let blockHeight = max(14, y(gap.end, in: hours) - top - 3)
                                GapBlock(gap: gap, tasks: tasks, height: blockHeight)
                                    .frame(width: width - 3, height: blockHeight)
                                    .offset(x: Self.gutter, y: top + 1.5)
                            }
                            ForEach(slots) { slot in
                                let top = y(slot.meeting.start, in: hours)
                                let blockHeight = max(18, y(slot.meeting.end, in: hours) - top - 2)
                                let columnWidth = width / CGFloat(slot.columns)
                                Group {
                                    if slot.meeting.taskID != nil {
                                        TaskBlock(block: slot.meeting, now: now, height: blockHeight)
                                    } else {
                                        MeetingBlock(meeting: slot.meeting, now: now, height: blockHeight,
                                                     onOpen: { model.showMeeting($0) }, onJoin: { model.join($0) })
                                    }
                                }
                                .frame(width: columnWidth - 3, height: blockHeight)
                                .offset(x: Self.gutter + CGFloat(slot.column) * columnWidth, y: top + 1)
                            }
                        }
                    }
                    .frame(height: height + 8, alignment: .top)
                    .padding(.top, 12).padding(.bottom, 10).padding(.trailing, 14).padding(.leading, 6)
                }
                // Once the calendar is laid out: now, a third of the way down.
                .task {
                    guard isToday else { return }
                    try? await Task.sleep(for: .milliseconds(80))
                    proxy.scrollTo("now", anchor: UnitPoint(x: 0.5, y: 0.33))
                }
            }
        }
    }

    private func label(_ hour: Int) -> String {
        Calendar.current.startOfDay(for: day).addingTimeInterval(TimeInterval(hour) * 3600)
            .formatted(date: .omitted, time: .shortened)
    }
}

/// The time held for a task, on the calendar: the task's name, and ✕ to take it off.
private struct TaskBlock: View {
    @Environment(AppModel.self) private var model
    var block: Meeting
    var now: Date
    var height: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        HStack(alignment: .top, spacing: 5) {
            Image(systemName: "checkmark.circle").font(.system(size: 10, weight: .semibold)).padding(.top, 1.5)
            VStack(alignment: .leading, spacing: 1) {
                Text(block.title).font(.voila(11.5, .semibold)).lineLimit(height >= 52 ? 2 : 1)
                if height >= 34 {
                    Text(block.timeRange).font(.voila(10, .medium)).opacity(0.75).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if let id = block.taskID, block.end > now {
                Button { model.unschedule(taskID: id) } label: {
                    Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                        .frame(width: 16, height: 14).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointerStyle(.link)
                .help("Take it off the calendar")
            }
        }
        .padding(.leading, 7).padding(.trailing, 4).padding(.vertical, height >= 26 ? 4 : 1)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .foregroundStyle(Theme.tintText)
        .background(Theme.tint.opacity(0.18), in: shape)
        .background(Theme.background, in: shape)   // over the hour lines
        .overlay(shape.strokeBorder(Theme.tint.opacity(0.45)))
        .opacity(block.end <= now ? 0.5 : 1)
        .help("Time held for a task · \(block.timeRange)")
    }
}

/// An open stretch of the working hours, drawn to scale. A task dropped on it, or picked from
/// its + menu, gets that time, from the start of the stretch.
private struct GapBlock: View {
    @Environment(AppModel.self) private var model
    var gap: DateInterval
    /// The day's tasks with no time held yet.
    var tasks: [GTask]
    var height: CGFloat

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Text("\(DurationFormat.short(gap.duration)) free")
                .font(.voila(height >= 22 ? 11 : 9.5, .medium)).foregroundStyle(.tertiary).lineLimit(1)
            Spacer(minLength: 0)
            if model.canScheduleTasks, !tasks.isEmpty {
                Menu {
                    ForEach(tasks, id: \.id) { task in
                        Button("\(task.displayTitle) · \(DurationFormat.short(model.blockLength(for: task)))") {
                            model.schedule(taskID: task.id, at: gap.start, limit: gap.duration)
                        }
                    }
                } label: {
                    Image(systemName: "plus").font(.system(size: height >= 22 ? 10 : 8, weight: .bold))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Put a task here")
            }
        }
        .padding(.horizontal, 8).padding(.vertical, height >= 22 ? 4 : 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: height >= 22 ? .topLeading : .leading)
        .background(Theme.background, in: RoundedRectangle(cornerRadius: 6, style: .continuous))   // over the hour lines
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
            .strokeBorder(.quaternary, style: StrokeStyle(lineWidth: 1, dash: [3, 3])))
        .taskSlot(start: gap.start, limit: gap.duration)
        .help("\(gap.start.formatted(date: .omitted, time: .shortened)) – \(gap.end.formatted(date: .omitted, time: .shortened)) free. Drop a task here to hold this time for it")
    }
}
