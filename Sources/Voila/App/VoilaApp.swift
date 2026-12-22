import AppKit
import Observation
import ServiceManagement
import SwiftUI
import UserNotifications

/// Light/dark appearance: follow the Mac setting, or force one.
enum AppearanceMode: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: "Match System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
    var nsAppearance: NSAppearance? {
        switch self {
        case .system: nil   // follows System Settings → Appearance, live
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

/// What the expanded panel shows: the task lists alone, or today's meetings above them.
enum PanelTab: String {
    case tasks, today
}

@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    let auth = GoogleAuth()
    #if DEBUG
    private var demoWindows: [NSWindow] = []
    #endif
    /// The other Google account whose calendar is copied as blocks (Settings ▸ Sync): read-only.
    let syncAuth = GoogleAuth(account: "sync", scope: GoogleAuth.syncSourceScope)
    let updater = Updater()
    let store: TaskStore
    let calendar: CalendarStore
    let directory: DirectoryStore
    private(set) var tab = PanelTab(rawValue: UserDefaults.standard.string(forKey: "panelTab") ?? "") ?? .tasks
    private(set) var isCompact = UserDefaults.standard.bool(forKey: "compact")
    /// Whether the add-task field is expanded (otherwise only the + button shows).
    var isAddingTask = false
    private(set) var isPanelVisible = true
    /// The panel as a full-height sidebar against a screen edge (nil: floating window).
    private(set) var dockEdge = DockEdge(rawValue: UserDefaults.standard.string(forKey: "panelDock") ?? "")
    private(set) var sidebarAutoHides = UserDefaults.standard.bool(forKey: "sidebarAutoHides")
    /// Leading space reserved for the standard close/minimize/zoom buttons.
    private(set) var trafficLightsInset: CGFloat = 78
    /// An event's details are open in the panel's window, on this side of the list.
    private(set) var drawerSide: DrawerSide?
    private(set) var launchAtLogin = SMAppService.mainApp.status == .enabled
    /// Off = no Dock icon / ⌘-Tab entry; Voilà stays reachable from the menu bar icon.
    private(set) var showInDock = !UserDefaults.standard.bool(forKey: "hideDockIcon")
    private(set) var appearance = AppearanceMode(rawValue: UserDefaults.standard.string(forKey: "appearance") ?? "") ?? .system
    #if DEBUG
    let isDemo = ProcessInfo.processInfo.environment["VOILA_DEMO"] == "1"
    #else
    let isDemo = false
    #endif

    var showsTasks: Bool { auth.isSignedIn || isDemo }

    @ObservationIgnored private var panel: PanelController?
    @ObservationIgnored private var refreshLoop: Task<Void, Never>?
    @ObservationIgnored private var clockTimer: Timer?
    @ObservationIgnored private let meetingCard = MeetingCardController()
    @ObservationIgnored private var meetingAlarm: Task<Void, Never>?
    /// The cards snoozed and still to come back, by the meetings they are about.
    @ObservationIgnored private var snoozes: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var settingsWindow: NSWindow?
    @ObservationIgnored private let workToolbar = WorkToolbar()
    /// The Day, Tasks and Insights window shows one of them, picked with the toggle in the
    /// middle of its title bar.
    enum WorkTab: String, CaseIterable { case day = "Day", tasks = "Tasks", insights = "Insights" }
    /// The tabs there are: no Tasks in calendar-only mode, no Insights without a calendar.
    var workTabs: [WorkTab] {
        WorkTab.allCases.filter { $0 == .day || ($0 == .tasks && hasTasksTab) || ($0 == .insights && showsCalendar) }
    }
    private(set) var workTab = WorkTab.day
    /// The day the Day tab shows, in days from today.
    var dayPlanOffset = 0
    @ObservationIgnored private var tasksWindow: NSWindow?
    /// The Day, Tasks and Insights views are open inside the panel's window.
    private(set) var isWorkDrawerOpen = false

    /// Ticks every 15 s so the menu bar can show the running task's minutes.
    private(set) var clock = Date()

    /// Minutes worked so far on the running task, for the menu bar (nil when nothing runs).
    var runningMinutes: Int? {
        guard let track = store.focusTask?.track, track.isRunning else { return nil }
        return Int(track.elapsed(at: clock) / 60)
    }

    /// Whether meetings are available (calendar permission granted, or demo data).
    /// Settings ▸ General: the panel leaves the tasks out and shows only the calendar.
    /// The Mac's time zone. Views that show times read it, so they redraw when it changes.
    private(set) var timeZoneID = TimeZone.current.identifier
    private(set) var hidesTasks = UserDefaults.standard.bool(forKey: "hidesTasks")

    func setHidesTasks(_ hides: Bool) {
        hidesTasks = hides
        UserDefaults.standard.set(hides, forKey: "hidesTasks")
    }

    /// The panel shows the calendar alone (needs calendar access, or there would be nothing left).
    var isCalendarOnly: Bool { hidesTasks && showsCalendar }

    var showsCalendar: Bool { (auth.isSignedIn && auth.hasCalendarAccess) || isDemo }

    /// Next or ongoing meeting, for the menu bar (nil when nothing is within the hour).
    var meetingStatus: MeetingStatus? { showsCalendar ? calendar.status(at: clock) : nil }

    /// "⏱ 42m" for the running task and "📅 12m" (or "📅 1h 12m") / "📹 23m left" for meetings, side by side.
    var menuBarParts: [MenuBarLabel.Part] {
        var parts: [MenuBarLabel.Part] = []
        if let minutes = runningMinutes { parts.append(.init(symbol: "timer", text: "\(minutes)m")) }
        switch meetingStatus {
        case .upcoming(let minutes):
            parts.append(.init(symbol: "calendar", text: DurationFormat.short(TimeInterval(minutes * 60))))
        case .ongoing(let left): parts.append(.init(symbol: "video.fill", text: "\(left)m left"))
        case nil: break
        }
        return parts
    }

    private init() {
        store = TaskStore(auth: auth)
        calendar = CalendarStore(auth: auth, syncAuth: syncAuth)
        directory = DirectoryStore(auth: auth)
        // The morning digest is gone: its settings go too.
        UserDefaults.standard.removeObject(forKey: "morningDigest")
        UserDefaults.standard.removeObject(forKey: "digestDay")
        // Access taken away at Google: nothing read with it stays on this Mac.
        auth.onForcedSignOut = { [weak self] in self?.signOut() }
        calendar.onChange = { [weak self] in
            guard let self else { return }
            self.armMeetingAlarm()
            self.schedulePrepReminders()
            // A reminder clicked before the calendar was read (it launched the app): open it now.
            if let key = self.pendingMeetingKey, self.calendar.hasLoaded {
                self.pendingMeetingKey = nil
                self.openMeeting(withKey: key)
            }
            // Colleagues' job titles for the coming meetings, ready before their card appears.
            Task { await self.directory.load(for: self.calendar.meetings) }
        }
        // Set from the start, so a click on a notification sent before this launch is heard.
        UNUserNotificationCenter.current().delegate = DigestPresenter.shared
        meetingCard.onJoin = { [weak self] meeting in self?.join(meeting) }
        meetingCard.onSnooze = { [weak self] meetings, date in self?.snooze(meetings, until: date) }
        meetingCard.directory = directory
        // Previous and next go through the meetings the Today view lists.
        meetingCard.meetingsToStep = { [weak self] in
            guard let self else { return [] }
            return self.calendar.meetings.filter { self.calendar.shows($0.myResponse) }
        }
        meetingCard.replies = MeetingReplies(
            isAllowed: { [weak self] in self.map { $0.isDemo || $0.auth.hasReplyAccess } ?? false },
            send: { [weak self] meeting, response, note in await self?.reply(response, note: note, to: meeting) },
            allowThenSend: { [weak self] meeting, response, note in self?.allowReplies(then: response, note: note, to: meeting) })
        // Starting a task means it's time to focus: collapse to the compact pill.
        // A task that is done or deleted gives back the time still held for it on the calendar.
        store.onTaskClosed = { [weak self] id in
            guard let self, let block = self.calendar.block(forTask: id), block.start > .now else { return }
            self.unschedule(taskID: id)
        }
        store.onTaskStarted = { [weak self] in
            guard let self, !self.isCompact else { return }
            self.setCompact(true)
        }
        // Pausing ends the focus session: back to the full panel.
        store.onTaskPaused = { [weak self] in
            guard let self, self.isCompact else { return }
            self.setCompact(false)
        }
    }

    func launch() {
        if !isDemo { updater.start() }
        trackOpened()
        analyticsTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in Analytics.flush() }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            Analytics.flush()
        }
        NSApp.appearance = appearance.nsAppearance
        clockTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.clock = Date()
                self?.announceDueMeetings()   // safety net for the precise alarm below
            }
        }
        let controller = PanelController(rootView: RootView().environment(self), compact: isCompact)
        panel = controller
        controller.onVisibilityChange = { [weak self] visible in self?.isPanelVisible = visible }
        meetingCard.drawerHost = controller
        controller.onDrawerChange = { [weak self, weak controller] side in
            guard let self, let controller else { return }
            self.drawerSide = side
            self.trafficLightsInset = controller.trafficLightsInset
        }
        trafficLightsInset = controller.trafficLightsInset
        controller.autoHides = sidebarAutoHides
        if dockEdge != nil {
            controller.setDock(dockEdge, animated: false)
            trafficLightsInset = controller.trafficLightsInset
        }
        controller.show()
        #if DEBUG
        if isDemo {
            store.loadDemo()
            calendar.loadDemo()
            directory.loadDemo()
            // VOILA_DEMO_CARD=m2 (or m2,m3 for meetings starting together) opens the card at launch.
            let ids = (ProcessInfo.processInfo.environment["VOILA_DEMO_CARD"] ?? "").split(separator: ",").map(String.init)
            // VOILA_DEMO_CARD_SIDE=1 opens it as a click in the panel does, beside it.
            let side = ProcessInfo.processInfo.environment["VOILA_DEMO_CARD_SIDE"] == "1"
            DispatchQueue.main.asyncAfter(deadline: .now() + (side ? 1 : 0)) { [weak self] in
                guard let self else { return }
                self.meetingCard.present(self.calendar.meetings.filter { ids.contains($0.id) }, activate: false,
                                         beside: side ? self.panel?.panel.frame : nil, inPanel: side, snoozable: !side)
            }
            // VOILA_DEMO_PERSON=chloe.martin@acme.com opens that person's profile in a window.
            if let email = ProcessInfo.processInfo.environment["VOILA_DEMO_PERSON"] {
                let host = NSHostingController(rootView: PersonProfile(directory: directory, email: email,
                                                                       fallbackName: ProcessInfo.processInfo.environment["VOILA_DEMO_PERSON_NAME"] ?? email,
                                                                       isInternal: directory.profile(for: email) != nil,
                                                                       linkedIn: URL(string: "https://www.linkedin.com/search/results/people/")).background(Theme.background))
                host.sizingOptions = .preferredContentSize
                let window = NSWindow(contentViewController: host)
                window.title = "Profile"
                window.isReleasedWhenClosed = false
                window.makeKeyAndOrderFront(nil)
                demoWindows.append(window)
            }
            // VOILA_DEMO_INSIGHTS=week or 1:1s opens the Insights window; VOILA_DEMO_DIGEST=1 prints the day's summary.
            if ProcessInfo.processInfo.environment["VOILA_DEMO_INSIGHTS"] != nil { showInsights() }
            if ProcessInfo.processInfo.environment["VOILA_DEMO_TASKS"] == "1" { showTasksBoard() }
            // VOILA_DEMO_DAY=1 opens the Day window on tomorrow (0: today); VOILA_DEMO_PLAN=1 also plans that day.
            if let offset = ProcessInfo.processInfo.environment["VOILA_DEMO_DAY"].flatMap({ Int($0) }) {
                showDayPlan(dayOffset: offset)
                if ProcessInfo.processInfo.environment["VOILA_DEMO_PLAN"] == "1",
                   let day = Calendar.current.date(byAdding: .day, value: offset, to: .now) { planDay(day) }
            }
            // VOILA_DEMO_SCHEDULE=3 holds time for that task in the next free slot.
            // "2:35" starts it that many minutes from now instead, for 20 minutes at most.
            if let ask = ProcessInfo.processInfo.environment["VOILA_DEMO_SCHEDULE"]?.split(separator: ":"), let id = ask.first {
                let start = ask.count > 1 ? Double(ask[1]).map { Date.now.addingTimeInterval($0 * 60) } : nil
                schedule(taskID: String(id), at: start, limit: start == nil ? nil : 20 * 60)
            }
            // VOILA_DEMO_PREP_REMINDER=1 prints the prep reminders of the coming external meetings.
            if ProcessInfo.processInfo.environment["VOILA_DEMO_PREP_REMINDER"] == "1" {
                for meeting in prepMeetings(now: .now) {
                    let text = prepReminder(for: meeting)
                    print("PREP \(text.title) | \(text.body.replacingOccurrences(of: "\n", with: " / "))")
                }
                fflush(stdout)
            }
            if ProcessInfo.processInfo.environment["VOILA_DEMO_DIGEST"] == "1" {
                let text = digest()
                print("DIGEST | \(text.title) | \(text.body)")
                print("ISSUES | " + calendar.issues().map { "\($0.kind.rawValue): \($0.meeting.title) – \($0.text)" }.joined(separator: " | "))
                fflush(stdout)
            }
            // VOILA_DEMO_SETTINGS=general, meetings, colors or focus opens Settings on that tab.
            if ProcessInfo.processInfo.environment["VOILA_DEMO_SETTINGS"] != nil { showSettings() }
            if ProcessInfo.processInfo.environment["VOILA_DEMO_MENUBAR"] == "1" {
                DemoSnapshot.showMenuBarPanel(model: self)
            }
            // VOILA_DEMO_DOCK=right,off,left replays the Sidebar menu, one choice every 2 s.
            let docks = (ProcessInfo.processInfo.environment["VOILA_DEMO_DOCK"] ?? "").split(separator: ",")
            for (i, edge) in docks.enumerated() {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2 * Double(i + 1)) { [weak self] in
                    self?.setDock(DockEdge(rawValue: String(edge)))
                }
            }
            if let dir = ProcessInfo.processInfo.environment["VOILA_DEMO_SNAPSHOT"] {
                DemoSnapshot.write(to: dir, model: self)
            }
        }
        #endif
        if auth.isSignedIn && !isDemo { startSync() }

        // A new time zone (travel), a clock that was set, or midnight: days, working hours and
        // all-day events are read again against the new local time. After a flight the Mac
        // often changes zone while Voilà is already running.
        for name in [NSNotification.Name.NSSystemTimeZoneDidChange, .NSSystemClockDidChange, .NSCalendarDayChanged] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.timeDidChange() }
            }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification,
                                                          object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshAfterWake() }
        }
    }

    func startSync() {
        refreshLoop?.cancel()
        refreshLoop = Task { [weak self] in
            await self?.calendar.refresh()
            await self?.store.bootstrap()
            var minutes = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard let self, self.auth.isSignedIn else { continue }
                await self.store.refresh(reportingOffline: false)   // background poll: don't nag while offline
                // Tasks sync every minute; the calendar changes less often: every 5 minutes.
                minutes += 1
                if minutes % 5 == 0 { await self.calendar.refresh() }
            }
        }
    }

    func refreshNow() {
        guard auth.isSignedIn else { return }
        Task {
            async let meetings: Void = calendar.refresh()
            if store.lists.isEmpty { await store.loadLists() }
            await store.refresh()
            await meetings
        }
    }

    private func timeDidChange() {
        NSTimeZone.resetSystemTimeZone()   // Foundation keeps the zone it first read
        timeZoneID = TimeZone.current.identifier
        calendar.timeDidChange()
        clock = Date()
        armMeetingAlarm()
        refreshAfterWake()
    }

    private func refreshAfterWake() {
        guard auth.isSignedIn else { return }
        Task {
            await store.refreshAfterWake()
            clock = Date()
            await calendar.refresh()
            announceDueMeetings()
        }
    }

    @ObservationIgnored private var analyticsTimer: Timer?

    /// One "app_opened" per launch, with which options are on (yes/no only).
    private func trackOpened() {
        Analytics.track("app_opened", [
            "signed_in": .flag(auth.isSignedIn),
            "focus_protection": .flag(calendar.focus.isOn),
            "calendar_sync": .flag(calendar.sync.isOn),
            "task_blocks": .flag(calendar.schedulesTasks),
            "one_on_one_agenda": .flag(AgendaStore.shared.isOn),
            "prep_reminder": .flag(sendsPrepReminder),
            "extra_time_zones": .count(calendar.extraTimeZones.count),
        ])
    }

    func signOut() {
        Analytics.track("signed_out")
        refreshLoop?.cancel()
        meetingAlarm?.cancel()
        meetingCard.close()
        snoozes.values.forEach { $0.cancel() }   // a snoozed card names a meeting and its guests
        snoozes = [:]
        auth.signOut()
        store.reset()
        calendar.reset()
        directory.reset()
        GoogleSession.forgetCachedResponses()
        // Reminders already queued name meetings and guests: none may arrive after signing out.
        schedulePrepReminders()
        let center = UNUserNotificationCenter.current()
        center.getDeliveredNotifications { delivered in
            center.removeDeliveredNotifications(withIdentifiers: delivered.map(\.request.identifier)
                .filter { $0.hasPrefix("prep-") || $0.hasPrefix("digest-") })
        }
    }

    /// After a successful sign-in: start fresh (it may be a different account) and sync.
    func didSignIn() {
        store.reset()
        calendar.reset()
        directory.reset()
        startSync()
    }

    // MARK: - Meetings

    func setTab(_ tab: PanelTab) {
        withAnimation(.smooth(duration: 0.3)) { self.tab = tab }
        UserDefaults.standard.set(tab.rawValue, forKey: "panelTab")
        if tab == .today { Task { await calendar.refresh() } }
    }

    /// Accounts connected before the calendar existed: go through Google's consent once more.
    func connectCalendar() {
        Task {
            do {
                try await auth.signIn()
                didSignIn()
            } catch is CancellationError {
            } catch {
                store.errorMessage = error.localizedDescription
            }
        }
    }

    /// Settings ▸ Sync ▸ Connect: signs in to the other Google account (read-only) and copies.
    func connectSyncAccount() {
        Task {
            do {
                try await syncAuth.signIn()
                calendar.syncNow()
            } catch is CancellationError {
            } catch {
                store.errorMessage = error.localizedDescription
            }
        }
    }

    /// Settings ▸ Sync ▸ Disconnect: removes the upcoming copied blocks, then forgets the account.
    func disconnectSyncAccount() {
        Task {
            await calendar.stopSync()
            syncAuth.signOut()
        }
    }

    /// Opens the Settings window, or brings it back to the front.
    func showSettings() {
        Analytics.track("window_opened", ["window": .word("settings")])
        if settingsWindow == nil {
            // The window follows the tab's height (see `fit`).
            let content = NSHostingController(rootView: SettingsView().environment(self).font(.voila(13))
                .reportingHeight { [weak self] height in self?.fit(self?.settingsWindow, width: 560, height: height) })
            let window = NSWindow(contentViewController: content)
            window.styleMask = [.titled, .closable]
            window.title = "Settings"
            window.isReleasedWhenClosed = false
            window.level = .floating   // the panel floats above ordinary windows; so must this
            window.center()
            // The window is kept when closed, so its fields never "disappear": end any editing
            // on the way out, which is what saves a text field.
            NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { note in
                MainActor.assumeIsolated { _ = (note.object as? NSWindow)?.makeFirstResponder(nil) }
            }
            settingsWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    /// Sizes a window to its content's height, keeping its top edge where it is. Done by hand,
    /// with a whole number of points: letting the hosting controller size the window
    /// (`sizingOptions = .preferredContentSize`) ends in an endless layout loop, and a crash,
    /// whenever the content's height is not a whole number.
    func fit(_ window: NSWindow?, width: CGFloat, height: CGFloat) {
        guard let window, height > 0 else { return }
        let limit = (window.screen ?? NSScreen.main)?.visibleFrame.height ?? 900
        var frame = window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: width, height: min(height, limit - 40)))
        guard abs(frame.height - window.frame.height) >= 1 || abs(frame.width - window.frame.width) >= 1 else { return }
        frame.origin = NSPoint(x: window.frame.minX, y: window.frame.maxY - frame.height)
        // Growing must not push the bottom of the window off the screen.
        if let visible = (window.screen ?? NSScreen.main)?.visibleFrame, frame.minY < visible.minY {
            frame.origin.y = min(visible.minY, visible.maxY - frame.height)
        }
        window.setFrame(frame, display: true)
    }

    /// Opens the Tasks tab of the Day and Tasks window: Now, Later and Completed side by side.
    func showTasksBoard() {
        Analytics.track("window_opened", ["window": .word("tasks")])
        showWork(.tasks)
    }

    /// Opens the Day tab: the meetings, the free time and the tasks of one day, and a way to
    /// put the tasks into the free time. `dayOffset` is the day it opens on, in days from today.
    func showDayPlan(dayOffset: Int = 0) {
        Analytics.track("window_opened", ["window": .word("day")])
        dayPlanOffset = dayOffset
        showWork(.day)
    }

    /// Whether the window has a Tasks tab to switch to (not in calendar-only mode).
    var hasTasksTab: Bool { showsTasks && !isCalendarOnly }

    /// The toggle in the window's title bar.
    func setWorkTab(_ tab: WorkTab) {
        workTab = workTabs.contains(tab) ? tab : .day
        if isWorkDrawerOpen { return }   // one size for the three views: the drawer just shows the other one
        guard let window = tasksWindow else { return }
        window.title = workTab == .day ? "Your Day" : workTab.rawValue
        // The Tasks columns need more width than the day: the window grows to it, from its top left corner.
        let minimum = workTab == .tasks ? NSSize(width: 980, height: 480) : NSSize(width: 720, height: 420)
        window.contentMinSize = minimum
        let content = window.contentRect(forFrameRect: window.frame).size
        if content.width < minimum.width || content.height < minimum.height {
            var frame = window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: max(content.width, minimum.width),
                                                                height: max(content.height, minimum.height)))
            frame.origin = NSPoint(x: window.frame.minX, y: window.frame.maxY - frame.height)
            if let visible = (window.screen ?? NSScreen.main)?.visibleFrame {
                frame.origin.x = max(visible.minX, min(frame.origin.x, visible.maxX - frame.width))
            }
            window.setFrame(frame, display: true, animate: true)
        }
    }

    /// Puts the Day, Tasks or Insights view inside the panel's window, which widens for it.
    /// False when the panel can't carry it (hidden, or the compact pill).
    @discardableResult
    private func openWorkDrawer() -> Bool {
        // One size for the three views (and an event's details), so the window doesn't change
        // when switching between them.
        let width = PanelController.drawerSize.width, height = PanelController.drawerSize.height
        guard let controller = panel, let side = controller.sideForDrawer(width: width, allowsInPlace: false) else { return false }
        let view = NSHostingView(rootView: WorkDrawer(side: side, isDocked: dockEdge != nil).environment(self).font(.voila(13)))
        view.sizingOptions = []   // the panel sizes it
        view.safeAreaRegions = []
        controller.openDrawer(view, side: side, width: width, minHeight: height) { [weak self] in self?.isWorkDrawerOpen = false }
        isWorkDrawerOpen = true
        return true
    }

    func closeWorkDrawer() {
        if isWorkDrawerOpen { panel?.closeDrawer() }
    }

    private func showWork(_ tab: WorkTab) {
        // Part of the panel when it is on screen; a window of its own otherwise.
        isWorkDrawerOpen = false
        workTab = workTabs.contains(tab) ? tab : .day
        if openWorkDrawer() {
            tasksWindow?.orderOut(nil)
            NSApp.activate(ignoringOtherApps: true)
            panel?.panel.makeKeyAndOrderFront(nil)
            return
        }
        if tasksWindow == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: WorkView().environment(self).font(.voila(13))))
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.isReleasedWhenClosed = false
            window.setContentSize(NSSize(width: 1180, height: 720))
            window.setFrameAutosaveName("WorkWindow2")   // comes back where it was left
            if !window.setFrameUsingName("WorkWindow2") { window.center() }
            // Day | Tasks | Insights, in the middle of the title bar.
            let toolbar = NSToolbar(identifier: "WorkToolbar")
            workToolbar.model = self
            toolbar.delegate = workToolbar
            toolbar.displayMode = .iconOnly
            toolbar.allowsUserCustomization = false
            toolbar.centeredItemIdentifiers = [WorkToolbar.tabs]
            window.toolbar = toolbar
            window.toolbarStyle = .unified
            tasksWindow = window
        }
        setWorkTab(tab)
        NSApp.activate(ignoringOtherApps: true)
        tasksWindow?.makeKeyAndOrderFront(nil)
    }

    /// Opens the Insights tab (where the week went, and the 1:1s).
    func showInsights() {
        Analytics.track("window_opened", ["window": .word("insights")])
        showWork(.insights)
    }

    /// The tasks whose deadline is coming, after `day`: due within the next `days` days, and
    /// not among the tasks of the day itself. Soonest first.
    func upcomingTasks(after day: Date, now: Date = .now, days: Int = 7) -> [GTask] {
        let cal = Calendar.current
        guard let from = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: day)),
              let until = cal.date(byAdding: .day, value: days, to: from) else { return [] }
        let ofDay = Set(tasks(on: day, now: now).map(\.id))
        return store.tasks.filter { task in
            guard !task.isCompleted, task.parent == nil, task.track.assignee == nil, !ofDay.contains(task.id),
                  let due = task.dueDate else { return false }
            return due >= from && due < until
        }.sorted { ($0.dueDate ?? .distantFuture) < ($1.dueDate ?? .distantFuture) }
    }

    /// The tasks that belong to a day. Today: what is in Now, what is due or overdue, and what
    /// has time held today. Another day: what is due that day or has time held that day.
    /// Your own top-level tasks only, in the order of the list.
    func tasks(on day: Date, now: Date = .now) -> [GTask] {
        let cal = Calendar.current
        let isToday = cal.isDate(day, inSameDayAs: now)
        return store.tasks.filter { task in
            guard !task.isCompleted, task.parent == nil, task.track.assignee == nil else { return false }
            if let block = calendar.block(forTask: task.id, now: now), cal.isDate(block.start, inSameDayAs: day) { return true }
            if isToday { return store.bucket(of: task) == .now || store.isDue(task) }
            return task.dueDate.map { cal.isDate($0, inSameDayAs: day) } ?? false
        }.sorted { isToday && store.bucket(of: $0) == .now && store.bucket(of: $1) != .now }
    }

    /// Where the day's tasks that have no time held yet would go: each, in order, at the start
    /// of the first free stretch it fits in. `left` are those that fit nowhere.
    func plan(for day: Date, now: Date = .now) -> (placed: [(task: GTask, start: Date, length: TimeInterval)], left: [GTask]) {
        var gaps = calendar.freeGaps(on: day, now: now)
        var placed: [(task: GTask, start: Date, length: TimeInterval)] = []
        var left: [GTask] = []
        for task in tasks(on: day, now: now) where calendar.block(forTask: task.id, now: now) == nil {
            let length = blockLength(for: task)
            if let index = gaps.firstIndex(where: { $0.duration >= length }) {
                placed.append((task, gaps[index].start, length))
                gaps[index] = DateInterval(start: gaps[index].start.addingTimeInterval(length), end: gaps[index].end)
            } else {
                left.append(task)
            }
        }
        return (placed, left)
    }

    /// Plan the Day: holds time for every task `plan(for:)` found room for, one after the other.
    func planDay(_ day: Date) {
        let placed = plan(for: day).placed
        Analytics.track("day_planned")
        guard canScheduleTasks, !placed.isEmpty else { return }
        Task {
            for item in placed {
                guard await hold(item.task, at: item.start, for: item.length) else { return }
            }
        }
    }

    // MARK: Summary of a day (the headline of the Day window)

    /// "5 meetings today, first at 9:30" with what to check and the tasks due. For another
    /// `day` (the one shown in the Today view or on the menu bar timeline): "3 meetings
    /// tomorrow, first at 9:30", what to check that day and the tasks due that day.
    func digest(for day: Date? = nil, now: Date = .now) -> (title: String, body: String) {
        let cal = Calendar.current
        let day = day ?? now
        let isToday = cal.isDate(day, inSameDayAs: now)
        let when = isToday ? "today" : cal.isDate(day, inSameDayAs: now.addingTimeInterval(86_400)) ? "tomorrow"
            : "on \(day.formatted(.dateTime.weekday(.wide)))"
        // Meetings you are going to: an invitation you haven't answered is "to answer", below.
        let today = calendar.meetings(on: day).filter { !$0.isDeclined && $0.hasGuests && !$0.isAllDay && $0.myResponse != .needsAction }
        let first = today.filter { $0.end > now }.min { $0.start < $1.start }
        var title = today.isEmpty ? "No meetings \(when)" : (today.count == 1 ? "1 meeting \(when)" : "\(today.count) meetings \(when)")
        if let first {
            let time = first.start.formatted(date: .omitted, time: .shortened)
            title += !isToday ? ", first at \(time)" : first.start > now ? ", next at \(time)" : ", one on now"
        }
        let issues = calendar.issues(now: now).filter { cal.isDate($0.meeting.start, inSameDayAs: day) }
        var lines: [String] = []
        let unanswered = issues.filter { $0.kind == .unanswered }.count
        let rest = issues.count - unanswered
        if unanswered > 0 { lines.append(unanswered == 1 ? "1 invitation to answer" : "\(unanswered) invitations to answer") }
        if rest > 0 { lines.append(rest == 1 ? "1 other thing to check" : "\(rest) other things to check") }
        // Today: due or overdue. Another day: due on that day.
        let due = store.tasks.filter { task in
            guard !task.isCompleted, task.parent == nil else { return false }
            if isToday { return store.isDue(task) }
            return task.dueDate.map { cal.isDate($0, inSameDayAs: day) } ?? false
        }.count
        if due > 0 { lines.append(due == 1 ? "1 task due" : "\(due) tasks due") }
        let hours = Meeting.occupied(today) / 3600   // overlapping meetings count once
        if !today.isEmpty { lines.insert("\(hours.formatted(.number.precision(.fractionLength(0...1))))h in meetings", at: 0) }
        return (title, lines.isEmpty ? "Nothing to check and no tasks due." : lines.joined(separator: " · "))
    }

    /// Settings ▸ Other…: any of the system's time zones, typed or picked from a list.
    func chooseTimeZone(slot: Int) {
        let alert = NSAlert()
        alert.messageText = slot == 0 ? "Second Time Zone" : "Third Time Zone"
        alert.informativeText = "Type a city or pick a time zone from the list. It is shown next to your local time on the timeline and the meeting card."
        let ids = TimeZone.knownTimeZoneIdentifiers.filter { $0.contains("/") }
        let titles = ids.map { $0.replacingOccurrences(of: "_", with: " ") }
        let box = NSComboBox(frame: NSRect(x: 0, y: 0, width: 300, height: 26))
        box.addItems(withObjectValues: titles)
        box.completes = true
        box.numberOfVisibleItems = 12
        box.placeholderString = "Europe/Paris"
        box.stringValue = calendar.extraTimeZoneIDs[slot]?.replacingOccurrences(of: "_", with: " ") ?? ""
        alert.accessoryView = box
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = box
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let typed = box.stringValue.trimmingCharacters(in: .whitespaces).lowercased()
        guard !typed.isEmpty else { calendar.setExtraTimeZone(nil, slot: slot); return }
        // "Europe/Paris" as listed, or just the city ("paris", "new york").
        let match = titles.firstIndex { $0.lowercased() == typed }
            ?? titles.firstIndex { $0.lowercased().hasSuffix("/" + typed) }
            ?? titles.firstIndex { $0.lowercased().contains(typed) }
        guard let match else { NSSound.beep(); return }
        calendar.setExtraTimeZone(ids[match], slot: slot)
    }

    // MARK: Prep reminder

    /// Whether a notification goes out ahead of each meeting with outside guests (Settings ▸ Meetings).
    private(set) var sendsPrepReminder = UserDefaults.standard.object(forKey: "prepReminder") as? Bool ?? true
    /// How many minutes ahead.
    private(set) var prepLeadMinutes = UserDefaults.standard.object(forKey: "prepReminderLead") as? Int ?? 15
    static let prepLeadChoices = [5, 10, 15, 30, 60]
    @ObservationIgnored fileprivate var prepGeneration = 0
    /// The meeting of a reminder clicked before the calendar was loaded.
    @ObservationIgnored private var pendingMeetingKey: String?

    func setSendsPrepReminder(_ on: Bool) {
        sendsPrepReminder = on
        UserDefaults.standard.set(on, forKey: "prepReminder")
        schedulePrepReminders()
    }

    func setPrepLeadMinutes(_ minutes: Int) {
        prepLeadMinutes = minutes
        UserDefaults.standard.set(minutes, forKey: "prepReminderLead")
        schedulePrepReminders()
    }

    /// "In 15 min: Customer demo" with who is coming from outside, your prep notes and the documents.
    func prepReminder(for meeting: Meeting) -> (title: String, body: String) {
        let outside = meeting.attendees.filter { !$0.isSelf && $0.isExternal }
        var lines: [String] = []
        if !outside.isEmpty {
            let names = outside.prefix(3).map(\.name).joined(separator: ", ") + (outside.count > 3 ? " +\(outside.count - 3)" : "")
            let domains = meeting.externalDomains.prefix(2).joined(separator: ", ")
            lines.append("With \(names)" + (domains.isEmpty ? "" : " (\(domains))"))
        }
        let notes = meeting.prepNotes.split(whereSeparator: \.isNewline).first.map(String.init)
        if let notes, !notes.isEmpty { lines.append("Prep: \(notes)") }
        let files = meeting.attachments.count + meeting.links.count
        if files > 0 { lines.append(files == 1 ? "1 document attached" : "\(files) documents attached") }
        if let service = meeting.link?.service, service != .other { lines.append("On \(service.rawValue)") }
        return ("In \(prepLeadMinutes) min: \(meeting.title)", lines.joined(separator: "\n"))
    }

    /// The meetings with outside guests you are expected at in the next two days.
    private func prepMeetings(now: Date) -> [Meeting] {
        calendar.meetings.filter {
            calendar.shows($0.myResponse) && !$0.isDeclined && $0.hasGuests && $0.audience == .outside
                && $0.start > now && $0.start < now.addingTimeInterval(48 * 3600)
        }
    }

    /// Queues one notification per coming external meeting, replacing those queued before: the
    /// system delivers them on time even if Voilà is busy or asleep.
    func schedulePrepReminders() {
        guard !isDemo else { return }
        // Runs after every calendar change: only the latest run may queue anything, or an
        // older one could bring back the reminder of a meeting just declined.
        prepGeneration += 1
        let generation = prepGeneration
        let center = UNUserNotificationCenter.current()
        let now = Date()
        let lead = TimeInterval(prepLeadMinutes * 60)
        let wanted = sendsPrepReminder && showsCalendar
            ? prepMeetings(now: now).filter { $0.start.addingTimeInterval(-lead) > now } : []
        let requests = wanted.map { meeting -> UNNotificationRequest in
            let text = prepReminder(for: meeting)
            let content = UNMutableNotificationContent()
            content.title = text.title
            content.body = text.body
            content.sound = .default
            content.userInfo = ["meeting": meeting.occurrenceKey]
            let delay = meeting.start.addingTimeInterval(-lead).timeIntervalSince(now)
            return UNNotificationRequest(identifier: "prep-\(meeting.occurrenceKey)", content: content,
                                         trigger: UNTimeIntervalNotificationTrigger(timeInterval: max(1, delay), repeats: false))
        }
        center.getPendingNotificationRequests { pending in
            // Only what is no longer wanted is removed; adding a request with a known identifier
            // replaces it, so a reminder about to fire is never taken away and sent again.
            let wanted = Set(requests.map(\.identifier))
            center.removePendingNotificationRequests(withIdentifiers: pending.map(\.identifier)
                .filter { $0.hasPrefix("prep-") && !wanted.contains($0) })
            guard !requests.isEmpty else { return }
            center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
                guard granted else { return }
                Task { @MainActor in
                    guard generation == AppModel.shared.prepGeneration else { return }
                    requests.forEach { center.add($0) }
                }
            }
        }
    }

    /// A click on a prep reminder opens that meeting's card.
    func openMeeting(withKey key: String) {
        guard let meeting = calendar.meetings.first(where: { $0.occurrenceKey == key }) else {
            if !calendar.hasLoaded { pendingMeetingKey = key }
            return
        }
        meetingCard.present([meeting], activate: true, beside: nil)
    }

    // MARK: Time held for a task

    /// Whether tasks can be put on the calendar: the option is on and a calendar is connected.
    var canScheduleTasks: Bool { calendar.schedulesTasks && showsCalendar }

    /// How long a task's block is: what is left of its estimate, half an hour without one.
    func blockLength(for task: GTask) -> TimeInterval {
        let track = task.track
        let left = track.estimate.map { $0 - track.spent } ?? 30 * 60
        return min(4 * 3600, max(15 * 60, (left / 300).rounded(.up) * 300))
    }

    /// Puts a task on the calendar at `start` (the next free slot when nil), never longer than `limit`.
    func schedule(taskID: String, at start: Date? = nil, limit: TimeInterval? = nil) {
        Analytics.track("task_time_held", ["picked_slot": .flag(start != nil)])
        guard canScheduleTasks, let task = store.task(withID: taskID), !task.isCompleted else { return }
        var length = blockLength(for: task)
        if let limit { length = max(15 * 60, min(length, limit)) }
        guard let start = start ?? calendar.freeSlots(of: length, count: 1).first?.start else {
            store.errorMessage = "No free slot of \(DurationFormat.short(length)) in the coming days."
            return
        }
        Task { await hold(task, at: start, for: length) }
    }

    /// Puts the block on the calendar; false when it could not be done.
    @discardableResult
    private func hold(_ task: GTask, at start: Date, for length: TimeInterval) async -> Bool {
        do {
            // Voilà can read the calendar but not yet change it: ask Google for that first.
            if !isDemo, !auth.hasReplyAccess {
                try await auth.signIn()
                didSignIn()
                guard auth.hasReplyAccess else {
                    store.errorMessage = "Voilà wasn't given the permission to add events to your calendar."
                    return false
                }
            }
            try await calendar.schedule(taskID: task.id, title: task.displayTitle, start: start, duration: length)
            return true
        } catch is CancellationError {
            return false
        } catch {
            store.errorMessage = error.localizedDescription
            return false
        }
    }

    func unschedule(taskID: String) {
        Task {
            do { try await calendar.unschedule(taskID: taskID) }
            catch { store.errorMessage = error.localizedDescription }
        }
    }

    /// "Today 14:00", "Tomorrow 9:30", "Mon 9:00".
    static func slotLabel(_ date: Date, now: Date = .now) -> String {
        let cal = Calendar.current
        let time = date.formatted(date: .omitted, time: .shortened)
        if cal.isDate(date, inSameDayAs: now) { return "Today \(time)" }
        if let tomorrow = cal.date(byAdding: .day, value: 1, to: now), cal.isDate(date, inSameDayAs: tomorrow) { return "Tomorrow \(time)" }
        return "\(date.formatted(.dateTime.weekday(.abbreviated))) \(time)"
    }

    /// Opens the meeting card on request (a click in the Today view or the menu bar).
    func showMeeting(_ meeting: Meeting) {
        // A second click on the event that is open closes it.
        if meetingCard.isShowing(meeting) { meetingCard.close(); return }
        // Inside the panel's window when it is on screen (beside the compact pill, which is too
        // small for that); the centered card is for the start-time notice.
        let anchor = (panel?.panel.isVisible ?? false) ? panel?.panel.frame : nil
        meetingCard.present([meeting], activate: true, beside: anchor, inPanel: true)
    }

    /// Answers an invitation from the meeting card; returns what went wrong, or nil.
    func reply(_ response: Meeting.Response, note: String, to meeting: Meeting) async -> String? {
        do {
            try await calendar.reply(response, comment: note, to: meeting, offline: isDemo)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// For accounts connected when Voilà only read the calendar: Google asks for the permission
    /// to change events, then the reply is sent.
    func allowReplies(then response: Meeting.Response, note: String, to meeting: Meeting) {
        Task {
            do {
                try await auth.signIn()
                didSignIn()
                guard auth.hasReplyAccess else {
                    store.errorMessage = "Voilà wasn't given the permission to reply to invitations."
                    return
                }
                try await calendar.reply(response, comment: note, to: meeting)
                await calendar.refresh()   // the sync started by the sign-in may have read the old reply
            } catch is CancellationError {
            } catch {
                store.errorMessage = error.localizedDescription
            }
        }
    }

    /// Opens the meeting in its app or the browser. Joining means the task at hand stops.
    func join(_ meeting: Meeting) {
        Analytics.track("meeting_joined", ["external": .flag(meeting.audience == .outside)])
        pauseRunningTask()
        meeting.link?.open()
    }

    /// A meeting takes over: stop the timer of the task in progress (it keeps its time).
    private func pauseRunningTask() {
        guard !isDemo, let task = store.focusTask, task.track.isRunning else { return }
        Task { await store.pause(task) }
    }

    /// Shows the card for meetings that are due, without taking keyboard focus, and pauses the
    /// running task when a meeting begins.
    private func announceDueMeetings() {
        guard showsCalendar, !isDemo else { return }
        if !calendar.takeStarted(at: .now).isEmpty { pauseRunningTask() }
        let due = calendar.takeDue(at: .now)
        if !due.isEmpty { meetingCard.present(due, activate: false, snoozable: true) }
    }

    /// Hides the card that announced these meetings and shows it again at `date`, unless they
    /// are over, cancelled or declined by then. Kept in memory: quitting Voilà forgets it.
    private func snooze(_ meetings: [Meeting], until date: Date) {
        Analytics.track("meeting_snoozed")
        meetingCard.close()
        let keys = Set(meetings.map(\.occurrenceKey))
        let id = keys.sorted().joined(separator: "\n")
        snoozes[id]?.cancel()
        snoozes[id] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, date.timeIntervalSinceNow)))
            guard !Task.isCancelled, let self else { return }
            self.snoozes[id] = nil
            guard self.showsCalendar else { return }
            let back = self.calendar.snoozed(keys, at: .now)
            if !back.isEmpty { self.meetingCard.present(back, activate: false, snoozable: true) }
        }
    }

    /// Sleeps until the next meeting's start so its card appears on time (the 15 s clock alone
    /// could be late). Re-armed after every calendar load.
    private func armMeetingAlarm() {
        meetingAlarm?.cancel()
        announceDueMeetings()
        guard let next = calendar.nextAnnouncement(after: .now) else { return }
        meetingAlarm = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, next.timeIntervalSinceNow)))
            guard !Task.isCancelled, let self else { return }
            self.clock = Date()
            self.armMeetingAlarm()
        }
    }

    func startAddingTask() {
        showPanel()
        if isCompact { setCompact(false) }
        isAddingTask = true
    }

    /// Docks the panel to a screen edge as a sidebar, or lets it float again.
    func setDock(_ edge: DockEdge?) {
        if edge != nil, isCompact { setCompact(false) }
        dockEdge = edge
        UserDefaults.standard.set(edge?.rawValue, forKey: "panelDock")
        panel?.setDock(edge)
        if let panel { trafficLightsInset = panel.trafficLightsInset }
    }

    /// The header's sidebar button: docks to whichever screen edge the panel is closer to,
    /// or lets it float again.
    func toggleSidebar() {
        if dockEdge != nil { setDock(nil); return }
        guard let window = panel?.panel, let screen = window.screen ?? NSScreen.main else { return setDock(.right) }
        setDock(window.frame.midX < screen.frame.midX ? .left : .right)
    }

    func setSidebarAutoHides(_ hides: Bool) {
        sidebarAutoHides = hides
        UserDefaults.standard.set(hides, forKey: "sidebarAutoHides")
        panel?.autoHides = hides
    }

    func setCompact(_ compact: Bool) {
        guard dockEdge == nil || !compact else { return }   // a sidebar is never the pill
        withAnimation(.smooth(duration: 0.3)) { isCompact = compact }
        UserDefaults.standard.set(compact, forKey: "compact")
        panel?.setCompact(compact)
    }

    func togglePanel() {
        if panel?.isVisible == true { closePanel() } else { showPanel() }
    }

    func showPanel() {
        panel?.show()
        refreshNow()
    }

    /// Hides the panel; the app keeps running in the menu bar and timers keep counting.
    func closePanel() { panel?.hide() }

    /// Sends the panel to the Dock.
    func minimizePanel() { panel?.minimize() }

    func setAppearance(_ mode: AppearanceMode) {
        appearance = mode
        UserDefaults.standard.set(mode.rawValue, forKey: "appearance")
        NSApp.appearance = mode.nsAppearance
    }

    func setShowInDock(_ show: Bool) {
        showInDock = show
        UserDefaults.standard.set(!show, forKey: "hideDockIcon")
        NSApp.setActivationPolicy(show ? .regular : .accessory)
        // Changing the activation policy can deactivate the app; keep the panel in front.
        DispatchQueue.main.async { self.panel?.show() }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            store.errorMessage = "Couldn't change Launch at Login: \(error.localizedDescription)"
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Apply "Show in Dock" before the Dock icon would appear.
    func applicationWillFinishLaunching(_ notification: Notification) {
        // Before any request: no response or token is kept on disk, and what an earlier version left is deleted.
        GoogleSession.keepNothingOnDisk()
        if UserDefaults.standard.bool(forKey: "hideDockIcon") { NSApp.setActivationPolicy(.accessory) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated { AppModel.shared.launch() }
    }

    /// Clicking the Dock icon brings the panel back after it was closed or minimized.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        MainActor.assumeIsolated { AppModel.shared.showPanel() }
        return false
    }

    /// Closing the panel keeps Voilà running (Dock + menu bar); timers live in Google Tasks anyway.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

@main
struct VoilaApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel.shared

    var body: some Scene {
        // A window rather than a plain menu, so it can draw the day's timeline.
        MenuBarExtra {
            MenuBarPanel().environment(model)
        } label: {
            let parts = model.menuBarParts
            if parts.isEmpty {
                Image(nsImage: MenuBarLabel.mark)
            } else {
                Image(nsImage: MenuBarLabel.image(parts))
            }
        }
        .menuBarExtraStyle(.window)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Task") { model.startAddingTask() }
                    .keyboardShortcut("n")
            }
            CommandGroup(before: .windowSize) {
                // Closes the window in front: Settings, Tasks or Insights when one is, else the panel.
                Button("Close") {
                    if let key = NSApp.keyWindow, key.styleMask.contains(.closable), key.styleMask.contains(.titled),
                       !(key is NSPanel) {
                        key.performClose(nil)
                    } else {
                        model.closePanel()
                    }
                }
                .keyboardShortcut("w")
                Divider()
            }
            CommandGroup(after: .windowArrangement) {
                Button("Show Voilà") { model.showPanel() }
                    .keyboardShortcut("0")
                Button(model.isCompact ? "Expand Panel" : "Compact Panel") { model.setCompact(!model.isCompact) }
                    .keyboardShortcut("c", modifiers: [.command, .shift])
            }
            CommandGroup(replacing: .help) {}
        }
    }
}

/// Draws "⏱ 42m  📅 12m" as one template image: menu bar items reliably show a single image,
/// and a template image follows the menu bar's light/dark appearance.
enum MenuBarLabel {
    struct Part: Equatable {
        var symbol: String
        var text: String
    }

    /// The app icon's mark, for when there is nothing to count: the checkmark alone.
    static let mark: NSImage = {
        let side: CGFloat = 18
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { _ in
            let center = NSPoint(x: side / 2, y: side / 2)
            // Same proportions as the app icon's checkmark.
            let check = NSBezierPath()
            check.move(to: NSPoint(x: center.x - 5.6, y: center.y - 0.2))
            check.line(to: NSPoint(x: center.x - 1.8, y: center.y - 4.2))
            check.line(to: NSPoint(x: center.x + 5.8, y: center.y + 4.4))
            check.lineWidth = 2.5
            check.lineCapStyle = .round
            check.lineJoinStyle = .round
            NSColor.black.setStroke()
            check.stroke()
            return true
        }
        image.isTemplate = true
        return image
    }()

    static func image(_ parts: [Part]) -> NSImage {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.black]
        let height: CGFloat = 18, gap: CGFloat = 4, partGap: CGFloat = 9
        let items = parts.map { part in
            (symbol: NSImage(systemSymbolName: part.symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 13, weight: .medium)) ?? NSImage(),
             text: part.text as NSString, textSize: (part.text as NSString).size(withAttributes: attributes))
        }
        let width = items.reduce(CGFloat(0)) { $0 + $1.symbol.size.width + gap + $1.textSize.width }
            + partGap * CGFloat(max(0, items.count - 1))
        let image = NSImage(size: NSSize(width: ceil(width), height: height), flipped: false) { _ in
            var x: CGFloat = 0
            for item in items {
                item.symbol.draw(in: NSRect(x: x, y: (height - item.symbol.size.height) / 2,
                                            width: item.symbol.size.width, height: item.symbol.size.height))
                x += item.symbol.size.width + gap
                item.text.draw(at: NSPoint(x: x, y: (height - item.textSize.height) / 2), withAttributes: attributes)
                x += item.textSize.width + partGap
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}

/// The settings and app commands, shown under "⋯" in the menu bar window.
struct MenuBarSettingsItems: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        // The way back to a closed panel when Voilà isn't in the Dock.
        Button(model.isPanelVisible ? "Close Panel" : "Show Panel") { model.togglePanel() }
        Button(model.isCompact ? "Expand Panel" : "Compact Panel") { model.setCompact(!model.isCompact) }
            .disabled(model.dockEdge != nil)
        Button("Settings…") { model.showSettings() }
            .keyboardShortcut(",")
        if model.showsTasks && !model.isCalendarOnly { Button("Tasks…") { model.showTasksBoard() } }
        if model.showsCalendar { Button("Insights…") { model.showInsights() } }
        Divider()
        if model.updater.isAvailable {
            Button("Check for Updates…") { model.updater.checkForUpdates() }
                .disabled(!model.updater.canCheckForUpdates)
        }
        if model.auth.isSignedIn {
            Button("Sign Out of Google") { model.signOut() }
        }
        Button("Quit Voilà") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}

/// Lets a prep reminder show as a banner even while Voilà is the app in front, and opens its meeting on a click.
final class DigestPresenter: NSObject, UNUserNotificationCenterDelegate {
    static let shared = DigestPresenter()

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions { [.banner, .list, .sound] }

    /// A click on a prep reminder opens the meeting it is about.
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard let key = response.notification.request.content.userInfo["meeting"] as? String else { return }
        await MainActor.run { AppModel.shared.openMeeting(withKey: key) }
    }
}

extension View {
    /// Takes its own height, whatever the window's, and reports it rounded up to a whole point.
    func reportingHeight(_ onChange: @escaping (CGFloat) -> Void) -> some View {
        fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height.rounded(.up) }, action: onChange)
            .frame(maxHeight: .infinity, alignment: .top)
    }
}
