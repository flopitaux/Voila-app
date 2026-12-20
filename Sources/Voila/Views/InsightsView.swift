import SwiftUI

/// The Insights window (⋯ → Insights…): where the time of this week, or of the last 30 or 60 days,
/// went by type of event and with whom, against the period before; and the people you meet one to one, with the last and the next time.
struct InsightsView: View {
    private enum Tab: String, CaseIterable { case week = "Time", oneOnOnes = "1:1s" }

    @Environment(AppModel.self) private var model
    @State private var tab = Tab(rawValue: ProcessInfo.processInfo.environment["VOILA_DEMO_INSIGHTS"] ?? "") ?? .week
    @State private var insights: Insights?
    @State private var period = Insights.Period(rawValue: ProcessInfo.processInfo.environment["VOILA_DEMO_PERIOD"] ?? "") ?? .week

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Picker("", selection: $tab) {
                ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize().frame(maxWidth: .infinity)
            if let insights {
                if insights.loaded < 1 {
                    HStack(spacing: 8) {
                        ProgressView(value: max(insights.loaded, 0.05)).frame(width: 120)
                        Text(insights.loaded >= 0.15 ? "Reading the last four months…" : "Reading your calendar…").font(.voila(11)).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                }
                switch tab {
                case .week:
                    Picker("", selection: $period) {
                        ForEach(Insights.Period.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented).controlSize(.small).labelsHidden().fixedSize().frame(maxWidth: .infinity)
                    if insights.readBack < period.needs.figures {
                        // The days this period covers are not all read yet.
                        ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(.vertical, 30)
                    } else if let figures = insights.periods[period] {
                        week(figures.now, before: figures.before, compares: insights.readBack >= period.needs.comparison)
                    }
                case .oneOnOnes: oneOnOnes(insights)
                }
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(.vertical, 30)
            }
        }
        .padding(18)
        .frame(width: 480, alignment: .leading)
        .background(Theme.background)
        .animation(.smooth(duration: 0.25), value: insights?.loaded)
        .task {
            // Your reports, then theirs (N-2), from the Google directory.
            let directory = model.directory
            let reports = model.calendar.ownEmail.map { directory.reports(ofEmail: $0) } ?? []
            var team = reports.map { Insights.Member(name: $0.name, email: $0.email) }
            for report in reports {
                team += directory.reports(of: report).map { Insights.Member(name: $0.name, email: $0.email, under: report.name) }
            }
            await model.calendar.loadInsights(team: team) { insights = $0 }
        }
    }

    // MARK: Week

    @ViewBuilder private func week(_ week: Insights.Week, before: Insights.Week, compares: Bool) -> some View {
        HStack(spacing: 10) {
            stat("In meetings", week.meetingSeconds, compares ? before.meetingSeconds : nil, moreIsBad: true)
            stat("Focus time", week.focusSeconds, compares ? before.focusSeconds : nil, moreIsBad: false)
            VStack(alignment: .leading, spacing: 2) {
                Text("Meetings").font(.voila(11)).foregroundStyle(.secondary)
                Text("\(week.meetingCount)").font(.voila(20, .bold)).monospacedDigit()
                Text(compares ? "\(before.meetingCount) \(period == .week ? "last week" : "before")" : "…").font(.voila(11)).foregroundStyle(.secondary)
            }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.cardStroke))
        }
        section("By Type") {
            if week.slices.isEmpty { Text("Nothing on your calendar in this period.").foregroundStyle(.secondary) }
            let top = week.slices.map(\.seconds).max() ?? 1
            ForEach(week.slices) { slice in
                let earlier = before.slices.first { $0.title == slice.title }?.seconds ?? 0
                bar(slice.title, seconds: slice.seconds, of: top, color: EventColor.color(slice.colorID), note: compares ? change(slice.seconds, earlier) : nil)
            }
        }
        section("With Whom") {
            if week.people.isEmpty { Text("No meetings with other people in this period.").foregroundStyle(.secondary) }
            let top = week.people.map(\.seconds).max() ?? 1
            ForEach(week.people) { person in
                bar(person.name, seconds: person.seconds, of: top, color: Theme.tint2, note: nil)
            }
            Text((period == .week ? "The whole week, past and planned" : "The \(period.days ?? 0) days up to now")
                 + ", compared with \(period.earlier). Declined events and those marked free are left out; meetings with more than eight guests don't count toward a person.")
                .font(.voila(11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func stat(_ title: String, _ seconds: TimeInterval, _ earlier: TimeInterval?, moreIsBad: Bool) -> some View {
        let before = earlier ?? seconds
        return VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.voila(11)).foregroundStyle(.secondary)
            Text(hours(seconds)).font(.voila(20, .bold)).monospacedDigit()
            Text(earlier == nil ? "…" : (change(seconds, before) ?? "no change")).font(.voila(11))
                .foregroundStyle(seconds == before ? AnyShapeStyle(.secondary)
                                 : AnyShapeStyle((seconds > before) == moreIsBad ? Theme.overdueText : Theme.doneText))
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.cardStroke))
    }

    private func bar(_ title: String, seconds: TimeInterval, of top: TimeInterval, color: Color, note: String?) -> some View {
        HStack(spacing: 8) {
            Text(title).lineLimit(1).frame(width: 150, alignment: .leading)
            GeometryReader { space in
                Capsule().fill(color).frame(width: max(4, space.size.width * seconds / max(top, 1)))
                    .frame(maxHeight: .infinity, alignment: .center)
            }
            .frame(height: 8)
            Text(hours(seconds)).monospacedDigit().frame(width: 56, alignment: .trailing)
            Text(note ?? "").font(.voila(11)).foregroundStyle(.secondary).frame(width: 70, alignment: .trailing)
        }
    }

    /// "+1h 30m", "−45m" against last week; nil when it is the same.
    private func change(_ now: TimeInterval, _ before: TimeInterval) -> String? {
        let difference = now - before
        guard abs(difference) >= 60 else { return nil }
        return "\(difference > 0 ? "+" : "−")\(hours(abs(difference)))"
    }

    private func hours(_ seconds: TimeInterval) -> String {
        let minutes = Int((seconds / 60).rounded())
        if minutes < 60 { return "\(minutes)m" }
        return minutes % 60 == 0 ? "\(minutes / 60)h" : "\(minutes / 60)h \(minutes % 60)m"
    }

    // MARK: 1:1s

    @ViewBuilder private func oneOnOnes(_ insights: Insights) -> some View {
        let pairs = insights.oneOnOnes
        if pairs.isEmpty {
            Text(insights.loaded < 1 ? "Looking for your reports…"
                 : "The Google directory lists nobody reporting to you.").foregroundStyle(.secondary)
        } else {
            let now = Date()
            let reports = pairs.filter { $0.under == nil }
            // Their reports, in one list, in the order of the reports they belong to.
            let skips = pairs.filter { $0.under != nil }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if !reports.isEmpty { section("Your Reports") { ForEach(reports) { pair($0, now: now) } } }
                    if !skips.isEmpty { section("N-2") { ForEach(skips) { pair($0, now: now) } } }
                    Text("From the last three months and the coming one. A report is flagged when nothing is planned and the last 1:1 is more than three weeks old."
                         + (insights.gone.isEmpty ? "" : " Left out, with no meeting with you in a month and none to come: \(insights.gone.joined(separator: ", "))."))
                        .font(.voila(11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxHeight: 560)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func pair(_ pair: Insights.OneOnOne, now: Date) -> some View {
        let name = model.directory.profile(for: pair.email)?.name ?? pair.name
        // A skip-level 1:1 is occasional: only direct reports are flagged.
        let stale = pair.under == nil && pair.isStale(at: now) && !pair.loading
        return HStack(spacing: 9) {
            Avatar(name: name, photo: model.directory.photo(for: pair.email), size: 28)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    if let flag = model.directory.flag(for: pair.email) { Text(flag) }
                    // Click the name for the profile, as on the invitation card.
                    PersonName(member: Meeting.Attendee(name: name, response: .accepted, isSelf: false, email: pair.email),
                               directory: model.directory)
                        .lineLimit(1)
                    if stale {
                        Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10)).foregroundStyle(Theme.warnText)
                    }
                }
                if let title = model.directory.title(for: pair.email) {
                    Text(title).font(.voila(11)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 6)
            VStack(alignment: .trailing, spacing: 1) {
                when("Last", pair.last, now: now, missing: pair.loading ? "…" : "none in 3 months")
                    .foregroundStyle(stale ? AnyShapeStyle(Theme.warnText) : AnyShapeStyle(.primary))
                when("Next", pair.next, now: now, missing: "nothing planned").foregroundStyle(.secondary)
            }
            .font(.voila(11))
        }
    }

    private func when(_ label: String, _ meeting: Meeting?, now: Date, missing: String) -> some View {
        Button {
            if let url = meeting?.calendarURL { NSWorkspace.shared.open(url) }
        } label: {
            if let meeting {
                let days = abs(Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: meeting.start),
                                                               to: Calendar.current.startOfDay(for: now)).day ?? 0)
                let distance = days == 0 ? "today" : (meeting.start < now ? "\(days)d ago" : "in \(days)d")
                Text("\(label): \(meeting.start.formatted(.dateTime.month(.abbreviated).day())) · \(distance)")
            } else {
                Text("\(label): \(missing)")
            }
        }
        .buttonStyle(.plain)
        .disabled(meeting?.calendarURL == nil)
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.voila(11, .semibold)).foregroundStyle(.secondary).textCase(.uppercase)
            VStack(alignment: .leading, spacing: 8) { content() }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.cardStroke))
        }
    }
}
