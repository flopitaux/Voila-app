import SwiftUI

/// The Settings window (⋯ → Settings…), in tabs: General (startup, appearance, sidebar,
/// tasks, updates), then, with a calendar connected, Meetings (when the card appears, which
/// meetings are listed, the other time zones, who counts as internal), Colors (the colour of
/// each sort of event) and Focus (holding free time with focus blocks).
struct SettingsView: View {
    private enum Tab: String, CaseIterable {
        case general = "General", meetings = "Meetings", colors = "Colors", focus = "Focus", sync = "Sync",
             checks = "Checks"
    }

    @Environment(AppModel.self) private var model
    @State private var tab: Tab = Tab.allCases.first {
        $0.rawValue.lowercased() == ProcessInfo.processInfo.environment["VOILA_DEMO_SETTINGS"]
    } ?? .general
    @State private var domains = ""
    @State private var sharesUsage = Analytics.isOn
    @FocusState private var editingDomains: Bool
    @State private var confirmingReplace = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Picker("Section", selection: $tab) {
                // The meeting tabs only mean something with a calendar connected.
                ForEach(model.showsCalendar ? Tab.allCases : [.general], id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            .frame(maxWidth: .infinity)
            // A tab taller than the screen scrolls; the others show whole, with nothing to scroll.
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch tab {
                    case .general: general
                    case .meetings: meetings
                    case .colors: colors
                    case .focus: focus
                    case .sync: sync
                    case .checks: checks
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: max(320, (NSScreen.main?.visibleFrame.height ?? 900) - 150))
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .frame(width: 560)
        .background(Theme.background)
        // A click anywhere outside a text field ends its editing (which also saves it), as in
        // any macOS settings window. Buttons, toggles and pickers still take their own clicks.
        .contentShape(Rectangle())
        .onTapGesture { NSApp.keyWindow?.makeFirstResponder(nil) }
        .onAppear { domains = model.calendar.internalDomains.joined(separator: ", ") }
        .onDisappear(perform: saveDomains)
        .alert("Replace the colors already set on your events?", isPresented: $confirmingReplace) {
            Button("Replace Colors", role: .destructive) { model.calendar.setReplacesOwnColors(true) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Every event of the next six months that has a type takes the color of that type in Google Calendar, including events you colored yourself. The colors they have now are not kept, and turning this off later does not bring them back.")
        }
    }

    @ViewBuilder private var general: some View {
        let updater = model.updater
        section("Startup") {
            Toggle("Launch at login", isOn: Binding(get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) }))
            Toggle("Show in Dock", isOn: Binding(get: { model.showInDock }, set: { model.setShowInDock($0) }))
        }
        section("Appearance") {
            Picker("Appearance", selection: Binding(get: { model.appearance }, set: { model.setAppearance($0) })) {
                ForEach(AppearanceMode.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
        }
        section("Sidebar") {
            row("Dock to screen edge") {
                Picker("Dock to screen edge", selection: Binding(get: { model.dockEdge?.rawValue ?? "" },
                                                                 set: { model.setDock(DockEdge(rawValue: $0)) })) {
                    Text("Off (floating panel)").tag("")
                    Text("Left edge").tag(DockEdge.left.rawValue)
                    Text("Right edge").tag(DockEdge.right.rawValue)
                }
                .labelsHidden().fixedSize()
            }
            Toggle("Hide when not in use", isOn: Binding(get: { model.sidebarAutoHides }, set: { model.setSidebarAutoHides($0) }))
                .disabled(model.dockEdge == nil)
        }
        section("Tasks") {
            if model.showsCalendar {
                Toggle("Show tasks in the panel", isOn: Binding(get: { !model.hidesTasks },
                                                              set: { on in withAnimation(.smooth) { model.setHidesTasks(!on) } }))
                if model.hidesTasks {
                    note("The panel shows only your calendar: the day's meetings, with no task list. Your tasks are kept and come back when you turn this on.")
                }
            }
            Toggle("Group by topic", isOn: Binding(get: { model.store.groupsByTopic },
                                                   set: { on in withAnimation(.smooth) { model.store.groupsByTopic = on } }))
            if model.showsCalendar {
                Toggle("Hold time for tasks on the calendar", isOn: Binding(get: { model.calendar.schedulesTasks },
                                                                            set: { model.calendar.setSchedulesTasks($0) }))
                note("Drag a task onto a free stretch of the day, or pick a slot in its editor: a block named after the task goes on your calendar, with nobody invited.")
            }
        }
        if updater.isAvailable {
            section("Updates") {
                Toggle("Check for updates automatically", isOn: Binding(get: { updater.checksAutomatically },
                                                                        set: { updater.setChecksAutomatically($0) }))
                Toggle("Install updates automatically", isOn: Binding(get: { updater.installsAutomatically },
                                                                      set: { updater.setInstallsAutomatically($0) }))
                    .disabled(!updater.checksAutomatically)
                Button("Check for Updates…") { updater.checkForUpdates() }
                    .disabled(!updater.canCheckForUpdates)
            }
        }
        if Analytics.isAvailable {
            section("Privacy") {
                Toggle("Share anonymous usage statistics", isOn: Binding(get: { sharesUsage }, set: { sharesUsage = $0; Analytics.setOn($0) }))
                note("Helps improve Voilà: which features are used and on which version, with a random ID for this Mac. Never your tasks, meetings, names or email addresses.")
            }
        }
        section("Morning Digest") {
            Toggle("Send a summary of the day each morning", isOn: Binding(get: { model.sendsDigest }, set: { model.setSendsDigest($0) }))
            note("One notification on your working days, the first time Voilà is open after 6:00: your meetings, what to check, and the tasks that are due.")
        }
        if model.auth.isSignedIn {
            section("Google Account") {
                Button("Sign Out of Google") { model.signOut() }
            }
        }
    }

    @ViewBuilder private var meetings: some View {
        let calendar = model.calendar
        Group {
            section("Meeting Card") {
                row("Show the card") {
                    Picker("Show the card", selection: Binding(get: { calendar.reminderLead ?? -1 },
                                                               set: { calendar.setReminderLead($0 < 0 ? nil : $0) })) {
                        ForEach(CalendarStore.reminderChoices, id: \.title) { choice in
                            Text(choice.title).tag(choice.lead ?? -1)
                        }
                    }
                    .labelsHidden().fixedSize()
                }
                Toggle("List what to raise in 1:1s", isOn: Binding(get: { AgendaStore.shared.isOn },
                                                                   set: { AgendaStore.shared.setOn($0) }))
                note("A list per person, on their profile and on the card of a 1:1 with them, with the tasks you assigned to them. Kept on this Mac; nobody else sees it.")
            }

            section("Prep Reminder") {
                Toggle("Remind me before meetings with outside guests", isOn: Binding(get: { model.sendsPrepReminder },
                                                                                      set: { model.setSendsPrepReminder($0) }))
                row("How long before") {
                    Picker("How long before", selection: Binding(get: { model.prepLeadMinutes }, set: { model.setPrepLeadMinutes($0) })) {
                        ForEach(AppModel.prepLeadChoices, id: \.self) { Text($0 == 60 ? "1 hour" : "\($0) minutes").tag($0) }
                    }
                    .labelsHidden().fixedSize()
                }
                .disabled(!model.sendsPrepReminder)
                note("A notification with who is coming, the first line of your prep notes and the documents attached. Click it to open the meeting.")
            }

            section("Meetings to Show") {
                Toggle("Meetings you haven't answered", isOn: Binding(get: { calendar.showUnanswered },
                                                                      set: { calendar.setShow(.needsAction, $0) }))
                Toggle("Meetings you answered Maybe", isOn: Binding(get: { calendar.showTentative },
                                                                    set: { calendar.setShow(.tentative, $0) }))
                Toggle("Meetings you declined", isOn: Binding(get: { calendar.showDeclined },
                                                              set: { calendar.setShow(.declined, $0) }))
            }

            section("Time Zones") {
                // Your own zone: the Mac's, which follows you when you travel.
                HStack {
                    Text("Primary").frame(width: 56, alignment: .leading)
                    Text(SecondTimeZone.title(city: SecondTimeZone.city(of: TimeZone.current.identifier), id: TimeZone.current.identifier))
                    Text("· your Mac's time zone").foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.vertical, 2)
                ForEach(0..<2, id: \.self) { slot in
                    HStack {
                        Text(slot == 0 ? "Second" : "Third").frame(width: 56, alignment: .leading)
                        Picker(slot == 0 ? "Second time zone" : "Third time zone",
                               selection: Binding(get: { calendar.extraTimeZoneIDs[slot] ?? "" },
                                                  set: { calendar.setExtraTimeZone($0.isEmpty ? nil : $0, slot: slot) })) {
                            Text("None").tag("")
                            Divider()
                            ForEach(SecondTimeZone.choices, id: \.id) { choice in
                                Text(SecondTimeZone.title(city: choice.city, id: choice.id)).tag(choice.id)
                            }
                            // A zone picked with "Other…" that isn't in the list above.
                            if let id = calendar.extraTimeZoneIDs[slot], !SecondTimeZone.choices.contains(where: { $0.id == id }) {
                                Divider()
                                Text(SecondTimeZone.title(city: SecondTimeZone.city(of: id), id: id)).tag(id)
                            }
                        }
                        .labelsHidden().fixedSize()
                        Button("Other…") { model.chooseTimeZone(slot: slot) }
                        Spacer()
                    }
                }
                note("The second and third are shown on the meeting card, and on a line above the timeline (now, or the time you point at), each with its country's flag. To change the primary one, change the time zone in System Settings.")
            }

            section("Internal Email Domains") {
                TextField("example.com, example.org", text: $domains)
                    .textFieldStyle(.roundedBorder)
                    .focused($editingDomains)
                    .onSubmit(saveDomains)
                    .onChange(of: editingDomains) { _, editing in if !editing { saveDomains() } }
                note("Guests from your own domain are always internal. Add other domains that count as internal too, separated by commas.")
                if model.auth.isSignedIn, !model.auth.hasDirectoryAccess {
                    // Connected before job titles existed (or the permission was unticked).
                    Button("Show Colleagues' Job Titles…") { model.connectCalendar() }
                }
            }

        }
    }

    @ViewBuilder private var colors: some View {
        let calendar = model.calendar
        section("Colors by Type") {
            Toggle("Color events by type", isOn: Binding(get: { calendar.colorsByType },
                                                         set: { calendar.setColorsByType($0) }))
                .toggleStyle(.switch)
            note("Also sets the color in Google Calendar, which has eleven colors: any other shows there as the closest one. An event takes the first type it fits, from top to bottom.")
            Toggle("Also replace colors already set on events", isOn: Binding(get: { calendar.replacesOwnColors }, set: { on in
                if on { confirmingReplace = true } else { calendar.setReplacesOwnColors(false) }
            }))
            .disabled(!calendar.colorsByType)
            note(calendar.replacesOwnColors
                 ? "Events you colored yourself take the color of their type. The colors they had are not kept."
                 : "Events that already have a color in Google Calendar keep it.")
            switch calendar.colorSync {
            case .idle:
                EmptyView()
            case .running(let done, let total):
                ProgressView(value: Double(done), total: Double(max(total, 1))) {
                    Text("Coloring Google Calendar: \(done) of \(total)").font(.voila(11))
                }
                .tint(Theme.tint2)
            case .paused(let left):
                Label("Paused with \(left) left. Voilà carries on at the next refresh, within 5 minutes.",
                      systemImage: "pause.circle")
                    .font(.voila(11)).foregroundStyle(.secondary)
            case .upToDate(let date):
                Label("Google Calendar is up to date (checked at \(date.formatted(date: .omitted, time: .shortened))).",
                      systemImage: "checkmark.circle")
                    .font(.voila(11)).foregroundStyle(.secondary)
            }
        }
        section("Types") {
            VStack(alignment: .leading, spacing: 11) {
                ForEach(Meeting.Kind.allCases) { kind in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(kind.title).font(.voila(13, .medium))
                                Text(kind.detail).font(.voila(11)).foregroundStyle(.secondary)
                            }
                            .fixedSize()
                            Spacer(minLength: 12)
                            ColorSwatches(selection: calendar.typeColors[kind] ?? kind.defaultColorID) {
                                calendar.setColor($0, for: kind)
                            }
                        }
                        if !kind.defaultWords.isEmpty { WordsField(kind: kind) }
                    }
                }
            }
            .disabled(!calendar.colorsByType)
            .opacity(calendar.colorsByType ? 1 : 0.45)
        }
    }

    // MARK: Focus

    /// A binding to one of the Focus settings; a change is saved and applied at once.
    private func focusSetting<Value>(_ key: WritableKeyPath<FocusSettings, Value>) -> Binding<Value> {
        Binding(get: { model.calendar.focus[keyPath: key] },
                set: { value in
                    var settings = model.calendar.focus
                    settings[keyPath: key] = value
                    model.calendar.setFocus(settings)
                })
    }

    @ViewBuilder private var focus: some View {
        let calendar = model.calendar
        let settings = calendar.focus
        section("Focus Time") {
            Toggle("Protect focus time", isOn: focusSetting(\.isOn)).toggleStyle(.switch)
            note("When the free time in your working hours runs low, Voilà adds focus blocks to your Google Calendar to hold what is left. It only moves or removes the blocks it created, and leaves one alone once you change it. Turning this off removes its upcoming blocks.")
            row("Look ahead") {
                Picker("Look ahead", selection: focusSetting(\.weeksAhead)) {
                    ForEach(FocusSettings.weeksChoices, id: \.weeks) { Text($0.title).tag($0.weeks) }
                }
                .labelsHidden().fixedSize()
            }
            ForEach(Array(calendar.focusPlan.weeks.prefix(2).enumerated()), id: \.offset) { index, week in
                Label("\(index == 0 ? "This week" : "Next week"): \(Self.hours(week.free)) free\(week.isHeld && settings.isOn ? ", held" : "")",
                      systemImage: week.isHeld && settings.isOn ? "lock" : "calendar")
                    .font(.voila(11)).foregroundStyle(.secondary)
            }
            if settings.isOn {
                Label("\(calendar.focusBlocksAhead) focus block\(calendar.focusBlocksAhead == 1 ? "" : "s") ahead", systemImage: "moon")
                    .font(.voila(11)).foregroundStyle(.secondary)
            }
        }
        Group {
            section("Hold Free Time When") {
                HStack {
                    Toggle("A day has no more than", isOn: focusSetting(\.usesDaily))
                    Picker("Daily target", selection: focusSetting(\.dailyMinutes)) {
                        ForEach(Array(stride(from: 60, through: 600, by: 30)), id: \.self) { Text(Self.hours(TimeInterval($0 * 60))).tag($0) }
                    }
                    .labelsHidden().fixedSize().disabled(!settings.usesDaily)
                    Text("free")
                    Spacer()
                }
                HStack {
                    Toggle("A week has no more than", isOn: focusSetting(\.usesWeekly))
                    Picker("Weekly target", selection: focusSetting(\.weeklyMinutes)) {
                        ForEach(Array(stride(from: 60, through: 3000, by: 60)), id: \.self) { Text(Self.hours(TimeInterval($0 * 60))).tag($0) }
                    }
                    .labelsHidden().fixedSize().disabled(!settings.usesWeekly)
                    Text("free")
                    Spacer()
                }
                row("Shortest block") {
                    Picker("Shortest block", selection: focusSetting(\.minimumMinutes)) {
                        ForEach([15, 30, 45, 60, 90, 120], id: \.self) { Text(Self.hours(TimeInterval($0 * 60))).tag($0) }
                    }
                    .labelsHidden().fixedSize()
                }
                note("Gaps shorter than the shortest block don't count as free time. Focus blocks that are already there are not meetings: their time counts as free.")
            }
            section("Working Hours") {
                HStack {
                    Picker("From", selection: focusSetting(\.dayStart)) {
                        ForEach(Array(stride(from: 0, through: 23 * 60 + 30, by: 30)), id: \.self) { Text(Self.clock($0)).tag($0) }
                    }
                    .labelsHidden().fixedSize()
                    Text("to")
                    Picker("To", selection: focusSetting(\.dayEnd)) {
                        ForEach(Array(stride(from: 30, through: 24 * 60, by: 30)), id: \.self) { Text(Self.clock($0)).tag($0) }
                    }
                    .labelsHidden().fixedSize()
                    Spacer()
                }
                HStack(spacing: 5) {
                    ForEach(Self.weekdays, id: \.number) { day in
                        Toggle(day.name, isOn: Binding(get: { settings.weekdays.contains(day.number) }, set: { on in
                            var days = settings.weekdays
                            if on { days.insert(day.number) } else { days.remove(day.number) }
                            focusSetting(\.weekdays).wrappedValue = days
                        }))
                        .toggleStyle(.button)
                    }
                }
            }
            section("Block Title") {
                CommitField(prompt: "Focus time", value: settings.title) {
                    focusSetting(\.title).wrappedValue = $0.isEmpty ? FocusSettings().title : $0
                }
            }
        }
    }

    // MARK: Checks

    @ViewBuilder private var checks: some View {
        let calendar = model.calendar
        let settings = calendar.checks
        section("Check Upcoming Meetings For") {
            ForEach(MeetingIssue.Kind.allCases, id: \.self) { kind in
                Toggle(isOn: Binding(get: { settings.isOn(kind) },
                                     set: { on in
                                         var changed = settings
                                         if on { changed.off.remove(kind.rawValue) } else { changed.off.insert(kind.rawValue) }
                                         calendar.setChecks(changed)
                                     })) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(kind.title)
                        Text(kind.detail).font(.voila(11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        section("Look Ahead") {
            row("Check the next") {
                Picker("Check the next", selection: Binding(get: { settings.daysAhead },
                                                            set: { days in
                                                                var changed = settings
                                                                changed.daysAhead = days
                                                                calendar.setChecks(changed)
                                                            })) {
                    ForEach(CheckSettings.daysChoices, id: \.self) { Text($0 == 1 ? "Day" : "\($0) days").tag($0) }
                }
                .labelsHidden().fixedSize()
            }
            note("What is found shows at the top of the Today view, and as a warning mark on the meeting. Ignore hides one issue for one meeting.")
            if !calendar.ignoredIssues.isEmpty {
                Button("Show the \(calendar.ignoredIssues.count) Ignored Again") { calendar.clearIgnoredIssues() }
            }
        }
    }

    // MARK: Sync

    private func syncSetting<Value>(_ key: WritableKeyPath<SyncSettings, Value>) -> Binding<Value> {
        Binding(get: { model.calendar.sync[keyPath: key] },
                set: { value in
                    var settings = model.calendar.sync
                    settings[keyPath: key] = value
                    model.calendar.setSync(settings)
                })
    }

    @ViewBuilder private var sync: some View {
        let calendar = model.calendar
        let settings = calendar.sync
        let connected = model.syncAuth.isSignedIn || (model.isDemo && settings.isOn)
        section("Other Google Account") {
            if connected {
                HStack {
                    Label(calendar.syncAccountName ?? "Connected", systemImage: "person.crop.circle.badge.checkmark")
                    Spacer()
                    Button("Disconnect") { model.disconnectSyncAccount() }
                }
                note("Disconnecting removes the upcoming blocks copied from this account.")
            } else {
                Button(model.syncAuth.isSigningIn ? "Waiting for Google…" : "Connect a Google Account…") { model.connectSyncAccount() }
                    .disabled(model.syncAuth.isSigningIn)
                note("For example your personal account. Voilà only reads the events of its calendar: it never changes anything there.")
            }
        }
        section("Copy to Your Calendar") {
            Toggle("Copy its events as blocks", isOn: syncSetting(\.isOn)).toggleStyle(.switch)
            note("Each upcoming event of the other account becomes a block on your calendar, so you show as busy at that time. When the event moves or goes, so does the block. Voilà leaves a block alone once you change it. Turning this off removes every upcoming block.")
            row("Look ahead") {
                Picker("Look ahead", selection: syncSetting(\.weeksAhead)) {
                    ForEach(SyncSettings.weeksChoices, id: \.self) { Text($0 == 1 ? "1 week" : "\($0) weeks").tag($0) }
                }
                .labelsHidden().fixedSize()
            }
            switch calendar.syncState {
            case .idle:
                if settings.isOn, !connected {
                    Label("Connect the other account to start copying.", systemImage: "exclamationmark.circle")
                        .font(.voila(11)).foregroundStyle(.secondary)
                }
            case .running:
                Label("Copying…", systemImage: "arrow.triangle.2.circlepath").font(.voila(11)).foregroundStyle(.secondary)
            case .upToDate(let date, let blocks):
                Label("\(blocks) block\(blocks == 1 ? "" : "s") in place (checked at \(date.formatted(date: .omitted, time: .shortened))).",
                      systemImage: "checkmark.circle")
                    .font(.voila(11)).foregroundStyle(.secondary)
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.triangle").font(.voila(11)).foregroundStyle(Theme.overdue)
            }
        }
        section("How the Blocks Appear") {
            Picker("How the blocks appear", selection: syncSetting(\.visibility)) {
                ForEach(SyncSettings.Visibility.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.radioGroup).labelsHidden()
            if settings.visibility == .commitment {
                CommitField(prompt: SyncSettings().customTitle, value: settings.customTitle) {
                    syncSetting(\.customTitle).wrappedValue = $0.isEmpty ? SyncSettings().customTitle : $0
                }
            }
            if settings.visibility == .detailsShared {
                Label("Colleagues who can see the details of your calendar will read the titles of these events.",
                      systemImage: "exclamationmark.triangle")
                    .font(.voila(11)).foregroundStyle(Theme.overdue).fixedSize(horizontal: false, vertical: true)
            }
            HStack(alignment: .top, spacing: 8) {
                syncPreview("Source event", "Doctor's appointment")
                syncPreview("To you", settings.title(for: "Doctor's appointment"))
                syncPreview("To everyone else", settings.titleForOthers("Doctor's appointment"))
            }
            .padding(.top, 2)
            note("What everyone else reads also depends on how your calendar is shared: people who only see your free/busy time always read \"busy\".")
        }
        section("Which Events") {
            row("All-day events") {
                Picker("All-day events", selection: syncSetting(\.allDay)) {
                    ForEach(SyncSettings.AllDay.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden().fixedSize()
            }
            if settings.allDay != .none {
                note("An all-day block marked busy shows you as unavailable for the whole day. All-day blocks appear in Google Calendar, not in Voilà's day.")
            }
            Toggle("Copy events at all hours", isOn: syncSetting(\.allHours))
            note("Off: only events during your working hours are copied (\(clock(calendar.focus.dayStart)) – \(clock(calendar.focus.dayEnd)) on your working days, set in the Focus tab).")
        }
    }

    /// One of the three sample blocks that show what a copied event looks like.
    private func syncPreview(_ caption: String, _ title: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(caption).font(.voila(10, .semibold)).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.voila(11, .semibold)).lineLimit(1)
                Text("5:15 – 6:15 PM").font(.voila(10)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.background, in: RoundedRectangle(cornerRadius: 6))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 540 → "9:00 AM", as the Mac shows times.
    private func clock(_ minutes: Int) -> String {
        (Calendar.current.startOfDay(for: .now).addingTimeInterval(TimeInterval(minutes * 60)))
            .formatted(date: .omitted, time: .shortened)
    }

    /// "2.5h", "45m", "56h 10m".
    private static func hours(_ seconds: TimeInterval) -> String {
        let minutes = Int((seconds / 60).rounded())
        if minutes < 60 { return "\(minutes)m" }
        if minutes % 60 == 0 { return "\(minutes / 60)h" }
        return minutes % 30 == 0 ? "\(minutes / 60).5h" : "\(minutes / 60)h \(minutes % 60)m"
    }

    /// Minutes from midnight as a time of day, in the user's format ("9:00 AM", "18:00").
    private static func clock(_ minutes: Int) -> String {
        let midnight = Calendar.current.startOfDay(for: .now)
        return midnight.addingTimeInterval(TimeInterval((minutes % (24 * 60)) * 60)).formatted(date: .omitted, time: .shortened)
    }

    /// The days of the week in the user's order ("Mon" … "Sun"), with `Calendar`'s numbers.
    private static var weekdays: [(number: Int, name: String)] {
        let calendar = Calendar.current
        return (0..<7).map { offset in
            let number = (calendar.firstWeekday - 1 + offset) % 7 + 1
            return (number, calendar.shortWeekdaySymbols[number - 1])
        }
    }

    private func saveDomains() {
        let parsed = Meeting.parseDomains(domains)
        if parsed != model.calendar.internalDomains { model.calendar.setInternalDomains(parsed) }
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.voila(11, .semibold)).foregroundStyle(.secondary).textCase(.uppercase)
            VStack(alignment: .leading, spacing: 7) { content() }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.cardStroke))
        }
    }

    private func row(_ title: String, @ViewBuilder control: () -> some View) -> some View {
        HStack {
            Text(title)
            Spacer()
            control()
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.voila(11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// A text field that hands its text over on Return or when it is left.
private struct CommitField: View {
    var prompt: String
    var value: String
    var onCommit: (String) -> Void
    @State private var text = ""
    @FocusState private var editing: Bool

    var body: some View {
        TextField(prompt, text: $text)
            .textFieldStyle(.roundedBorder)
            .focused($editing)
            .onSubmit(commit)
            .onChange(of: editing) { _, editing in if !editing { commit() } }
            .onChange(of: value, initial: true) { _, value in text = value }
            .onDisappear(perform: commit)
    }

    private func commit() {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed != value { onCommit(trimmed) }
    }
}

/// The title words of Travel, Break, Personal or Focus block, separated by commas. Saved on Return or when the field
/// is left; emptied, it goes back to the standard words.
private struct WordsField: View {
    @Environment(AppModel.self) private var model
    var kind: Meeting.Kind
    @State private var text = ""
    @FocusState private var editing: Bool

    var body: some View {
        TextField("Title words, separated by commas", text: $text)
            .textFieldStyle(.roundedBorder)
            .font(.voila(12))
            .focused($editing)
            .onSubmit(save)
            .onChange(of: editing) { _, editing in if !editing { save() } }
            .onAppear(perform: load)
            .onDisappear(perform: save)
            .help("An event whose title has one of these words or phrases is \(kind.title)")
    }

    private func load() { text = (model.calendar.typeWords[kind] ?? kind.words).joined(separator: ", ") }

    private func save() {
        guard text != (model.calendar.typeWords[kind] ?? kind.words).joined(separator: ", ") else { return }
        model.calendar.setWords(text, for: kind)
        load()
    }
}

/// The colour of one type: a button showing it, which opens the palette.
private struct ColorSwatches: View {
    var selection: String
    var onPick: (String) -> Void
    @State private var open = false

    var body: some View {
        Button { open = true } label: {
            HStack(spacing: 6) {
                Circle().fill(EventColor.color(selection)).frame(width: 14, height: 14)
                Text(EventColor.name(selection))
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 9).padding(.vertical, 5)
            .background(.primary.opacity(0.07), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .popover(isPresented: $open, arrowEdge: .trailing) {
            VStack(alignment: .leading, spacing: 10) {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(24), spacing: 8), count: 6), spacing: 8) {
                    ForEach(EventColor.all, id: \.id) { choice in
                        Button {
                            onPick(choice.id)
                            open = false
                        } label: {
                            Circle().fill(EventColor.color(choice.id))
                                .frame(width: 24, height: 24)
                                .overlay {
                                    if choice.id == selection {
                                        Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                        .help(choice.id == choice.google ? choice.name
                              : "\(choice.name) (\(EventColor.name(choice.google)) in Google Calendar)")
                        .accessibilityLabel(choice.name)
                        .accessibilityAddTraits(choice.id == selection ? .isSelected : [])
                    }
                }
                if let google = EventColor.googleID(selection), google != selection {
                    Text("Shown as \(EventColor.name(google)) in Google Calendar")
                        .font(.voila(11)).foregroundStyle(.secondary)
                }
            }
            .padding(14)
        }
    }
}

private extension Meeting.Kind {
    var detail: String {
        switch self {
        case .travel: "A title word below, or a booking from Gmail"
        case .pause: "A title word below, and no outside guest"
        case .personal: "A title word below"
        case .focus: "Nobody else invited, or a title word below"
        case .external: "At least one guest from outside"
        case .oneOnOne: "One other guest, a colleague"
        case .recurringTeam: "Several colleagues, repeats"
        case .oneOffTeam: "Several colleagues, happens once"
        }
    }
}
