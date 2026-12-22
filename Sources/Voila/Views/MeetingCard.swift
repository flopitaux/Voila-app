import AppKit
import SwiftUI

/// Borderless floating window for the meeting card. It never activates Voilà, so a card that
/// appears while you type elsewhere can't swallow a keystroke; Return / Esc work once you click it.
private final class MeetingPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .statusBar                       // above the Voilà panel and other floating windows
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovableByWindowBackground = true
        animationBehavior = .alertPanel
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
    }

    override var canBecomeKey: Bool { true }
}

/// Buttons respond to the very first click, although the card isn't the key window.
private final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Shows the meeting card. Meetings that start together share one card.
@MainActor
final class MeetingCardController {
    private var panel: MeetingPanel?
    private var autoClose: Task<Void, Never>?
    private var trackGeneration = 0
    /// What Join does (the app opens the link and pauses the running task).
    var onJoin: ((Meeting) -> Void)?
    /// What Snooze does on the card that announces a meeting: the card comes back at that time.
    var onSnooze: (([Meeting], Date) -> Void)?
    /// Colleagues' job titles, shown next to internal guests.
    var directory: DirectoryStore?
    /// How the card answers invitations (nil: no reply buttons).
    var replies: MeetingReplies?

    /// The meetings the card's previous and next buttons step through, in order.
    var meetingsToStep: (() -> [Meeting])?
    private var shown: [Meeting] = []
    private var lastBeside: NSRect?

    /// The card as part of the panel's own window (a click on an event), not a window of its own.
    weak var drawerHost: PanelController?
    private var inDrawer = false
    private var lastInPanel = false

    /// Whether this meeting is the one open in the panel (a second click on it closes it).
    func isShowing(_ meeting: Meeting) -> Bool {
        inDrawer && shown.count == 1 && shown[0].occurrenceKey == meeting.occurrenceKey
    }

    /// The panel closed its drawer by itself (it went compact, or docked).
    func drawerClosed() {
        guard inDrawer else { return }
        inDrawer = false
        autoClose?.cancel()
    }

    /// The meeting before (-1) or after (+1) the one on the card.
    private func neighbor(_ step: Int) -> Meeting? {
        let all = (meetingsToStep?() ?? []).sorted { $0.start < $1.start }
        let keys = Set(shown.map(\.occurrenceKey))
        guard let first = all.firstIndex(where: { keys.contains($0.occurrenceKey) }),
              let last = all.lastIndex(where: { keys.contains($0.occurrenceKey) }) else { return nil }
        let index = step < 0 ? first - 1 : last + 1
        return all.indices.contains(index) ? all[index] : nil
    }

    /// Which edge stays put when the card grows: nil for a centered card.
    private var pinnedEdge: NSRectEdge?

    /// `activate`: the user asked for the card (give it keyboard focus) rather than it popping up.
    /// `beside`: the window the card opens next to (the panel, for a meeting the user clicked);
    /// nil centers it on the screen, as for the card that announces a meeting.
    /// `inPanel`: a meeting clicked in the panel opens inside the panel's own window, which
    /// widens to make room, instead of in a window of its own.
    /// `snoozable`: the card popped up by itself, so it offers to come back later.
    func present(_ meetings: [Meeting], activate: Bool, beside: NSRect? = nil, inPanel: Bool = false,
                 snoozable: Bool = false) {
        guard !meetings.isEmpty else { return }
        let panel = self.panel ?? MeetingPanel()
        self.panel = panel
        shown = meetings
        lastBeside = beside
        lastInPanel = inPanel
        let previous = neighbor(-1), next = neighbor(1)
        var card = MeetingCardView(meetings: meetings,
                                   onJoin: { [weak self] meeting in self?.onJoin?(meeting); self?.close() },
                                   onOpenCalendar: { [weak self] meeting in
                                       if let url = meeting.calendarURL { NSWorkspace.shared.open(url) }
                                       self?.close()
                                   },
                                   onClose: { [weak self] in self?.close() })
        card.previous = previous
        card.next = next
        if snoozable, onSnooze != nil {
            card.onSnooze = { [weak self] date in self?.onSnooze?(meetings, date) }
        }
        card.onStep = { [weak self] meeting in
            guard let self else { return }
            self.present([meeting], activate: true, beside: self.lastBeside, inPanel: self.lastInPanel)
        }
        // The same size as the Day, Tasks and Insights drawer.
        let drawerSize = PanelController.drawerSize
        if inPanel, meetings.count == 1, let host = drawerHost,
           let side = host.sideForDrawer(width: drawerSize.width, allowsInPlace: false) {
            panel.orderOut(nil)
            card.drawer = side
            card.isDocked = host.dock != nil
            let hosting = FirstClickHostingView(rootView: card.environment(\.directory, directory)
                .environment(\.meetingReplies, replies))
            hosting.sizingOptions = []   // the panel sizes it
            hosting.safeAreaRegions = []
            host.openDrawer(hosting, side: side, width: drawerSize.width, minHeight: drawerSize.height) { [weak self] in
                self?.drawerClosed()
            }
            inDrawer = true
            scheduleAutoClose(for: meetings)
            return
        }
        if inDrawer {
            inDrawer = false
            drawerHost?.closeDrawer()
        }
        // The monitor you're looking at: the panel's for a click in it, else the one with the pointer.
        let mouse = NSEvent.mouseLocation
        let screen = beside.flatMap { anchor in NSScreen.screens.first { $0.frame.intersects(anchor) } }
            ?? NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        // The card is told how tall it may be, so a long guest list scrolls inside it
        // instead of running under the buttons.
        let hosting = FirstClickHostingView(rootView: card.environment(\.directory, directory)
            .environment(\.meetingReplies, replies)
            .environment(\.cardHeightLimit, visible.height - 80))
        hosting.safeAreaRegions = []
        panel.contentView = hosting
        var size = hosting.fittingSize
        size.height = min(size.height, visible.height - 80)
        // Centered, a little above the middle; or beside the panel, on the side with room for
        // it (the wider one when neither has enough), tops aligned.
        var origin = NSPoint(x: visible.midX - size.width / 2,
                             y: visible.minY + (visible.height - size.height) * 0.6)
        pinnedEdge = nil
        if let beside {
            let gap: CGFloat = 10
            let roomRight = visible.maxX - beside.maxX, roomLeft = beside.minX - visible.minX
            let onRight = roomRight >= size.width + gap || (roomLeft < size.width + gap && roomRight >= roomLeft)
            origin.x = onRight ? min(beside.maxX + gap, visible.maxX - size.width)
                               : max(beside.minX - gap - size.width, visible.minX)
            origin.y = min(max(beside.maxY - size.height, visible.minY), visible.maxY - size.height)
            pinnedEdge = onRight ? .minX : .maxX
        }
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        panel.invalidateShadow()
        if activate { panel.makeKeyAndOrderFront(nil) } else { panel.orderFrontRegardless() }

        trackTitles()
        scheduleAutoClose(for: meetings)
    }

    /// A card for meetings still to end goes away by itself when the last one is over.
    private func scheduleAutoClose(for meetings: [Meeting]) {
        autoClose?.cancel()
        if let end = meetings.map(\.end).max(), end > .now {
            autoClose = Task { [weak self] in
                try? await Task.sleep(for: .seconds(end.timeIntervalSinceNow))
                if !Task.isCancelled { self?.close() }
            }
        }
    }

    func close() {
        autoClose?.cancel()
        if inDrawer {
            inDrawer = false
            drawerHost?.closeDrawer()
        }
        panel?.orderOut(nil)
    }

    /// Job titles can arrive after the card is up and add lines: grow the window to fit,
    /// keeping its top edge and horizontal centre where they are.
    private func trackTitles() {
        guard let directory else { return }
        // One watcher per card: an older card's watcher stops when a newer card replaces it.
        trackGeneration += 1
        let generation = trackGeneration
        watchTitles(directory, generation: generation)
    }

    private func watchTitles(_ directory: DirectoryStore, generation: Int) {
        withObservationTracking { _ = directory.titles; _ = directory.photos; _ = directory.countries } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, generation == self.trackGeneration,
                      let panel = self.panel, panel.isVisible, let view = panel.contentView else { return }
                let size = view.fittingSize
                let frame = panel.frame
                let x = switch self.pinnedEdge {
                case .minX: frame.minX
                case .maxX: frame.maxX - size.width
                default: frame.midX - size.width / 2
                }
                panel.setFrame(NSRect(x: x, y: frame.maxY - size.height,
                                      width: size.width, height: size.height), display: true, animate: true)
                panel.invalidateShadow()
                self.watchTitles(directory, generation: generation)
            }
        }
    }
}

/// What the card's Yes / Maybe / No buttons do.
struct MeetingReplies {
    /// Whether Google already lets Voilà change the user's reply.
    var isAllowed: () -> Bool
    /// Sends the reply with its note; returns what went wrong, or nil.
    var send: (Meeting, Meeting.Response, String) async -> String?
    /// Asks Google for the permission in the browser, then sends the reply.
    var allowThenSend: (Meeting, Meeting.Response, String) -> Void
}

extension EnvironmentValues {
    /// How the card answers invitations (nil: no reply buttons).
    @Entry var meetingReplies: MeetingReplies? = nil
    /// Where the card finds colleagues' job titles (nil: names only).
    @Entry var directory: DirectoryStore? = nil
    /// The tallest the meeting card may be on its screen.
    @Entry var cardHeightLimit: CGFloat = 820
}

/// The card window's content: one meeting in full, or several meetings that start together,
/// side by side, each with its own Join button.
struct MeetingCardView: View {
    var meetings: [Meeting]
    var onJoin: (Meeting) -> Void
    var onOpenCalendar: (Meeting) -> Void
    var onClose: () -> Void
    /// The meetings just before and after this one, and what going to one does.
    var previous: Meeting? = nil
    var next: Meeting? = nil
    var onStep: ((Meeting) -> Void)? = nil
    /// Set on the card that pops up before a meeting: hides it until the given time.
    var onSnooze: ((Date) -> Void)? = nil
    /// Set when the card is a drawer of the panel: it fills the drawer and scrolls, instead of
    /// being a card sized to its content.
    var drawer: DrawerSide? = nil
    /// The panel is a sidebar against the screen edge: square corners.
    var isDocked = false

    private static let columnWidth: CGFloat = 460

    /// Snooze, on the card that popped up by itself. Only the delays that end before the
    /// meeting does are offered, and "when it starts" only while it hasn't begun.
    @ViewBuilder
    private func snoozeMenu(_ onSnooze: @escaping (Date) -> Void) -> some View {
        TimelineView(.periodic(from: .now, by: 20)) { context in
            let now = context.date
            let start = meetings.map(\.start).min() ?? now
            let end = meetings.map(\.end).max() ?? now
            let delays = [5, 15, 30].filter { now.addingTimeInterval(Double($0) * 60) < end }
            let untilStart = start.timeIntervalSince(now) > 60
            if !delays.isEmpty || untilStart {
                Menu {
                    ForEach(delays, id: \.self) { minutes in
                        Button("\(minutes) Minutes") {
                            onSnooze(Date().addingTimeInterval(Double(minutes) * 60))
                        }
                    }
                    if untilStart {
                        Divider()
                        Button(meetings.count == 1 ? "Until It Starts" : "Until They Start") { onSnooze(start) }
                    }
                } label: {
                    Label("Snooze", systemImage: "moon.zzz")
                        .font(.voila(12, .semibold))
                        .foregroundStyle(Theme.soft)
                        .padding(.horizontal, 11)
                        .frame(height: 28)
                        .background(.primary.opacity(0.08), in: Capsule())
                        .contentShape(Capsule())
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .pointerStyle(.link)
                .help("Hide this card and show it again later")
            }
        }
    }

    /// Snooze, previous, next and close, in the top right corner.
    private var controls: some View {
        HStack(spacing: 6) {
            if let onSnooze { snoozeMenu(onSnooze) }
            if onStep != nil, previous != nil || next != nil {
                stepButton(previous, symbol: "chevron.left", word: "Previous", key: .leftArrow)
                stepButton(next, symbol: "chevron.right", word: "Next", key: .rightArrow)
            }
            MeetingDetail.closeButton(onClose)
        }
    }

    @ViewBuilder
    var body: some View {
        if let drawer, let meeting = meetings.first {
            drawerBody(meeting, side: drawer)
        } else {
            card
        }
    }

    private func drawerBody(_ meeting: Meeting, side: DrawerSide) -> some View {
        let shape = side.shape(isDocked: isDocked)
        // People beside the notes when the drawer has its full width; one column on a screen
        // too small to give it.
        return GeometryReader { geo in
            MeetingDetail(source: meeting, stacked: geo.size.width < 700, isAlone: true, onJoin: { onJoin(meeting) },
                          onOpenCalendar: { onOpenCalendar(meeting) }, onClose: onClose)
                .id(meeting.occurrenceKey)   // another event starts at its top
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
            .font(.voila(14))
            .overlay(alignment: .topTrailing) { controls.padding(12) }
            .background(Theme.background, in: shape)
            .clipShape(shape)
            .overlay(shape.strokeBorder(Theme.panelStroke, lineWidth: 1))
    }

    private func stepButton(_ meeting: Meeting?, symbol: String, word: String, key: KeyEquivalent) -> some View {
        Button { if let meeting { onStep?(meeting) } } label: {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(Theme.soft)
                .frame(width: 28, height: 28)
                .background(.primary.opacity(0.08), in: Circle())
                .contentShape(Circle())
                .opacity(meeting == nil ? 0.35 : 1)
        }
        .buttonStyle(.plain)
        .disabled(meeting == nil)
        .pointerStyle(meeting == nil ? .default : .link)
        .keyboardShortcut(key, modifiers: .command)
        .help(meeting.map { "\(word) meeting: \($0.title), \($0.start.formatted(.dateTime.weekday(.abbreviated).hour().minute()))" }
              ?? "No \(word.lowercased()) meeting")
    }

    private var card: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        return Group {
            if meetings.count == 1, let meeting = meetings.first {
                MeetingDetail(source: meeting, stacked: false, onJoin: { onJoin(meeting) },
                              onOpenCalendar: { onOpenCalendar(meeting) }, onClose: onClose)
                    .padding(44)
            } else {
                VStack(alignment: .leading, spacing: 20) {
                    Label("\(meetings.count) meetings at the same time", systemImage: "rectangle.stack")
                        .font(.voila(13, .semibold))
                        .foregroundStyle(Theme.accent)
                    // Side by side, so both are readable at a glance; a fourth one scrolls sideways.
                    ScrollView(.horizontal) {
                        HStack(alignment: .top, spacing: 14) {
                            ForEach(meetings, id: \.occurrenceKey) { meeting in
                                MeetingDetail(source: meeting, stacked: true, onJoin: { onJoin(meeting) },
                                              onOpenCalendar: { onOpenCalendar(meeting) }, onClose: onClose)
                                    .padding(24)
                                    .frame(width: Self.columnWidth)
                                    .frame(maxHeight: .infinity, alignment: .top)
                                    .background(Theme.surface.opacity(0.55),
                                                in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .strokeBorder(Theme.cardStroke))
                            }
                        }
                        .fixedSize(horizontal: false, vertical: true)   // columns share the tallest one's height
                    }
                    .scrollIndicators(meetings.count > 3 ? .automatic : .never)
                    .frame(width: CGFloat(min(meetings.count, 3)) * (Self.columnWidth + 14) - 14)
                }
                .padding(32)
            }
        }
        .font(.voila(14))
        .overlay(alignment: .topTrailing) { controls.padding(meetings.count == 1 ? 14 : 12) }
        .background(WindowDragArea())   // drag the card anywhere by its empty areas
        .background(Theme.background, in: shape)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Theme.panelStroke, lineWidth: 1))
    }
}

/// One meeting: what it is, who is coming, what it is about, and a Join button.
/// Airy, with regular-size text: people on the left, topics on the right.
/// `stacked`: one of several in the same card, so a single narrow column, and Close is shared below.
private struct MeetingDetail: View {
    /// The meeting as it was when the card opened.
    var source: Meeting
    /// The same, with the reply just given from this card.
    private var meeting: Meeting {
        var meeting = source
        if let replied { meeting.setMyResponse(replied) }
        return meeting
    }
    var stacked: Bool
    /// In the panel's drawer: fills it and scrolls (stacked there only for lack of width).
    var isAlone = false
    var onJoin: () -> Void
    var onOpenCalendar: () -> Void
    var onClose: () -> Void

    @Environment(\.directory) private var directory
    @Environment(\.cardHeightLimit) private var cardHeightLimit
    @Environment(\.meetingReplies) private var replies
    @State private var replied: Meeting.Response?
    /// The row is asking why you decline.
    @State private var declining = false
    @State private var reason = ""
    /// A reply waiting for Google's permission to be asked.
    @State private var pending: Meeting.Response?
    @State private var replyError: String?
    @FocusState private var reasonFocused: Bool
    /// Which text the right column shows when the meeting has both.
    @State private var showsPrep = ProcessInfo.processInfo.environment["VOILA_DEMO_PREP"] == "1"

    private var hasTopics: Bool {
        !meeting.topics.isEmpty || !meeting.prepNotes.isEmpty || !meeting.attachments.isEmpty || agendaGuest != nil
    }
    /// In a 1:1, the other person, when the agenda option is on: the card lists what to raise with them.
    private var agendaGuest: Meeting.Attendee? {
        guard AgendaStore.shared.isOn, meeting.kind == .oneOnOne else { return nil }
        return meeting.attendees.first { !$0.isSelf && $0.email != nil }
    }
    /// Long notes (a prep brief): the topics get most of a wider card.
    private var hasLongTopics: Bool { max(meeting.topics.count, meeting.prepNotes.count) > 500 }
    /// The invite's description and your prep notes both exist: show them as two tabs.
    private var hasTabs: Bool { !meeting.topics.isEmpty && !meeting.prepNotes.isEmpty }

    @ViewBuilder
    var body: some View {
        if isAlone { drawerLayout } else { cardLayout }
    }

    /// In the panel's drawer: everything scrolls together, the reply and Join stay at the bottom.
    private var drawerLayout: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: stacked ? 18 : 26) {
                    header
                    let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 18))
                                         : AnyLayout(HStackLayout(alignment: .top, spacing: 36))
                    layout {
                        people.frame(maxWidth: stacked ? .infinity : (hasTopics ? 400 : 620), alignment: .topLeading)
                        if hasTopics { topics.frame(maxWidth: .infinity, alignment: .topLeading) }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, stacked ? 22 : 32)
                .padding(.top, 54)      // under the previous, next and close buttons
                .padding(.bottom, stacked ? 18 : 24)
            }
            Divider().opacity(0.6)
            // Wide: the reply on the left, Join on the right, on one line.
            let bar = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                              : AnyLayout(HStackLayout(spacing: 24))
            bar {
                if replies != nil, source.canReply { replyRow.frame(maxWidth: stacked ? .infinity : 400) }
                if !stacked { Spacer(minLength: 0) }
                buttons.frame(maxWidth: stacked ? .infinity : 340)
            }
            .padding(.horizontal, stacked ? 22 : 32)
            .padding(.vertical, 16)
        }
    }

    private var cardLayout: some View {
        VStack(alignment: .leading, spacing: stacked ? 18 : 30) {
            header
            // On its own: people beside topics. Sharing the card: one narrow column each.
            let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 18))
                                 : AnyLayout(HStackLayout(alignment: .top, spacing: 36))
            layout {
                people.frame(maxWidth: hasLongTopics && !stacked ? 300 : .infinity, alignment: .topLeading)
                if hasTopics { topics.frame(maxWidth: .infinity, alignment: .topLeading) }
            }
            .frame(minHeight: stacked ? 0 : 220, alignment: .top)
            if stacked { Spacer(minLength: 0) }   // Join buttons line up at the bottom
            VStack(alignment: .leading, spacing: stacked ? 12 : 16) {
                if replies != nil, source.canReply { replyRow }
                buttons
            }
        }
        .frame(width: stacked ? nil : (hasLongTopics ? 952 : hasTopics ? 792 : 552), alignment: .leading)
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            TimelineView(.periodic(from: .now, by: 10)) { context in
                let state = Self.state(of: meeting, at: context.date)
                HStack(spacing: 7) {
                    if state.live { LiveDot(isRunning: true, size: 8).frame(width: 14, height: 14) }
                    Text(state.text)
                        .font(.voila(13, .semibold))
                        .foregroundStyle(state.live ? Theme.tintText : Theme.soft)
                    Spacer()
                }
            }
            // Internal or external, as an icon in front of the title.
            HStack(alignment: .firstTextBaseline, spacing: stacked ? 8 : 10) {
                audienceBadge
                    .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + (stacked ? 7 : 9) }
                Text(meeting.title)
                    .font(.voila(stacked ? 21 : 28, .bold))
                    .lineLimit(stacked ? 2 : 3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: stacked ? 12 : 18) {
                // With other time zones shown, your own time says which country it is too.
                Label("\(SecondTimeZone.extras.isEmpty ? "" : SecondTimeZone.flag(.current).map { "\($0) " } ?? "")\(meeting.timeRange) · \(DurationFormat.short(meeting.duration))",
                      systemImage: "clock")
                    .lineLimit(1).fixedSize()   // never wraps: the location gives way first
                // The same times in the other time zones of the Meetings settings, each with
                // its country's flag (a globe for a zone that has none).
                ForEach(SecondTimeZone.extras, id: \.identifier) { zone in
                    let times = "\(SecondTimeZone.time(meeting.start, in: zone)) – \(SecondTimeZone.time(meeting.end, in: zone)) \(SecondTimeZone.short(zone, at: meeting.start))"
                    if let flag = SecondTimeZone.flag(zone) {
                        Text("\(flag) \(times)").lineLimit(1)
                    } else {
                        Label(times, systemImage: "globe").lineLimit(1)
                    }
                }
                if let link = meeting.link, link.service != .other {
                    HStack(spacing: 5) {
                        ServiceIcon(service: link.service, size: 18, fallback: "video")
                        Text(link.service.rawValue)
                    }
                }
                if let location = meeting.location, URL(string: location)?.scheme == nil {
                    // With the flag of the country the address or the city names, when it names one.
                    Label(LocationFlag.flag(for: location).map { "\($0) \(location)" } ?? location,
                          systemImage: "mappin.and.ellipse").lineLimit(1)
                }
            }
            .font(.voila(13, .medium))
            .foregroundStyle(Theme.soft)
        }
    }

    /// A building for a meeting inside your organization, a globe in amber when some guests are
    /// outside it; the tooltip says which, and names the outside domains.
    @ViewBuilder
    private var audienceBadge: some View {
        if let audience = meeting.audience {
            let outside = audience == .outside
            let domains = meeting.externalDomains.prefix(3).joined(separator: ", ")
                + (meeting.externalDomains.count > 3 ? " +\(meeting.externalDomains.count - 3)" : "")
            let side: CGFloat = stacked ? 26 : 32
            Image(systemName: outside ? "globe" : "building.2")
                .font(.system(size: stacked ? 13 : 16, weight: .semibold))
                .foregroundStyle(outside ? Theme.warnText : Theme.soft)
                .frame(width: side, height: side)
                .background((outside ? Theme.warn : Color.secondary).opacity(0.16), in: Circle())
                .help(outside ? (domains.isEmpty ? "External: some guests are outside your organization" : "External: guests from \(domains)")
                              : "Internal: everyone is in your organization")
                .accessibilityLabel(audience.rawValue)
        }
    }

    private static func state(of meeting: Meeting, at now: Date) -> (text: String, live: Bool) {
        func minutes(_ interval: TimeInterval) -> String { DurationFormat.short(max(60, interval)) }
        if now >= meeting.end { return ("Ended", false) }
        if now < meeting.start {
            let wait = meeting.start.timeIntervalSince(now)
            return (wait < 60 ? "Starting now" : "Starts in \(minutes(wait))", wait < 10 * 60)
        }
        let since = now.timeIntervalSince(meeting.start)
        let left = "\(minutes(meeting.end.timeIntervalSince(now))) left"
        return (since < 60 ? "Starting now · \(left)" : "Started \(minutes(since)) ago · \(left)", true)
    }

    // MARK: People

    private var people: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 6) {
                sectionTitle("People", count: meeting.attendees.isEmpty ? nil : meeting.attendees.count)
                Spacer()
                if let organizer = meeting.organizer {
                    Text("Organized by \(organizer)")
                        .font(.voila(12))
                        .foregroundStyle(Theme.soft)
                        .lineLimit(1)
                }
            }
            if meeting.attendees.isEmpty {
                Text("No guests on this event.").foregroundStyle(Theme.soft)
            } else {
                // As tall as the guest list when the screen has room; otherwise it scrolls.
                if isAlone {
                    VStack(alignment: .leading, spacing: 0) { peopleBoxes }   // the drawer scrolls as a whole
                } else {
                    ViewThatFits(in: .vertical) {
                        peopleBoxes
                        ScrollView { peopleBoxes }
                    }
                    .frame(maxHeight: peopleHeightLimit, alignment: .top)
                }
            }
        }
    }

    /// What the screen leaves for the guest list once the title, the buttons and the margins
    /// (and, in a shared card, its own heading and Close row) are counted.
    private var peopleHeightLimit: CGFloat {
        max(200, cardHeightLimit - (stacked ? 450 : 380))
    }

    /// The notes get as much height as the screen leaves (the same room as the guest list, less
    /// their own heading and the attachments), so a long prep brief isn't read through a slit.
    private var notesHeightLimit: CGFloat {
        if stacked { return 160 }
        let attachments = meeting.attachments.isEmpty ? 0 : CGFloat(min(meeting.attachments.count, 4)) * 26 + 50
        return max(240, peopleHeightLimit - 44 - attachments)
    }

    @ViewBuilder
    private var peopleBoxes: some View {
        let outside = meeting.attendees.filter(\.isExternal)
        VStack(alignment: .leading, spacing: 14) {
            if outside.isEmpty {
                peopleBox(meeting.attendees, title: nil, symbol: nil, tint: .secondary,
                          withTitles: meeting.audience == .inside)
            } else {
                // Mixed meeting: your colleagues first, then the guests from outside.
                peopleBox(meeting.attendees.filter { !$0.isExternal }, title: "Internal", symbol: "building.2",
                          tint: .secondary, withTitles: true)
                peopleBox(outside, title: "External · \(meeting.externalDomains.prefix(3).joined(separator: ", "))",
                          symbol: "globe", tint: Theme.warn, withLinkedIn: true)
            }
        }
    }

    /// One box of guests grouped by reply, optionally titled ("Internal 4").
    /// `withTitles`: colleagues, listed one per line with their job title from the directory.
    private func peopleBox(_ members: [Meeting.Attendee], title: String?, symbol: String?, tint: Color,
                           withTitles: Bool = false, withLinkedIn: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            if let title {
                HStack(spacing: 6) {
                    if let symbol { Image(systemName: symbol) }
                    Text(title).lineLimit(1)
                    Text("\(members.count)").monospacedDigit().opacity(0.6)
                }
                .font(.voila(12, .semibold))
                .foregroundStyle(Theme.readable(tint))
            }
            group(.accepted, in: members, tint: Theme.done, withTitles: withTitles, withLinkedIn: withLinkedIn)
            group(.tentative, in: members, tint: Theme.warn, withTitles: withTitles, withLinkedIn: withLinkedIn)
            group(.declined, in: members, tint: Theme.overdue, withTitles: withTitles, withLinkedIn: withLinkedIn)
            group(.needsAction, in: members, tint: .secondary, withTitles: withTitles, withLinkedIn: withLinkedIn)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.cardStroke))
    }

    /// "✓ Accepted 4" with the names underneath: on one line, or, for colleagues, one per line
    /// with their job title ("Sarah Lin · VP Product").
    /// Outside guests, also one per line, get a link that searches LinkedIn for them.
    @ViewBuilder
    private func group(_ response: Meeting.Response, in all: [Meeting.Attendee], tint: Color,
                       withTitles: Bool, withLinkedIn: Bool) -> some View {
        let members = all.filter { $0.response == response }
        if !members.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Image(systemName: response.symbol).foregroundStyle(tint)
                    Text(response.title)
                    Text("\(members.count)").monospacedDigit().foregroundStyle(Theme.faint)
                }
                .font(.voila(13, .semibold))
                Group {
                    if (withTitles && directory != nil) || withLinkedIn, !stacked || members.count <= 4 {
                        let limit = stacked ? 4 : 10
                        VStack(alignment: .leading, spacing: 7) {
                            ForEach(Array(members.prefix(limit).enumerated()), id: \.offset) { _, member in
                             HStack(spacing: 9) {
                              // You are listed like everyone else: your own name, picture, title and flag.
                              Avatar(name: member.isSelf ? (directory?.profile(for: member.email)?.name ?? member.listedName) : member.name,
                                     photo: withTitles ? directory?.photo(for: member.email) : nil, size: 28)
                              VStack(alignment: .leading, spacing: 1) {
                                HStack(alignment: .center, spacing: 6) {
                                    // The flag of the country their Google profile places them in, if any.
                                    if withTitles, let flag = directory?.flag(for: member.email) {
                                        Text(flag).help("From their Google profile")
                                    }
                                    PersonName(member: member, directory: directory).layoutPriority(1)
                                    if withLinkedIn, let url = member.linkedInSearchURL {
                                        Button { NSWorkspace.shared.open(url) } label: {
                                            LinkedInIcon(size: 22).contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        .pointerStyle(.link)
                                        .help("Search LinkedIn for \(member.name)")
                                    }
                                }
                                .lineLimit(1)
                                // "Senior AI Outcomes Manager": the job title, without the department.
                                if withTitles, let title = directory?.title(for: member.email) {
                                    Text(title)
                                        .font(.voila(11.5))
                                        .foregroundStyle(Theme.soft)
                                        .lineLimit(1)
                                        .help(title)
                                }
                              }
                             }
                            }
                            if members.count > limit {
                                Text("and \(members.count - limit) more").foregroundStyle(Theme.soft)
                            }
                        }
                    } else {
                        let shown = members.prefix(14).map(\.name).joined(separator: ", ")
                        Text(members.count > 14 ? "\(shown) and \(members.count - 14) more" : shown)
                            .lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .font(.voila(14))
                .foregroundStyle(response == .declined ? AnyShapeStyle(Theme.soft) : AnyShapeStyle(.primary))
                .padding(.leading, 2)
            }
        }
    }

    // MARK: Topics

    private var topics: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let guest = agendaGuest, let email = guest.email {
                sectionTitle("To raise with \(guest.name.split(separator: " ").first.map(String.init) ?? guest.name)",
                             count: AgendaStore.shared.openCount(for: email))
                AgendaList(email: email)
                    .font(.voila(14))
                    .padding(.bottom, 6)
            }
            if hasTabs {
                topicsPicker
                // Both texts are laid out, so the card keeps one size whichever tab is showing.
                ZStack(alignment: .topLeading) {
                    notes(meeting.topics).opacity(showsPrep ? 0 : 1).allowsHitTesting(!showsPrep)
                    notes(meeting.prepNotes).opacity(showsPrep ? 1 : 0).allowsHitTesting(showsPrep)
                }
            } else if !meeting.prepNotes.isEmpty {
                sectionTitle("Prep notes", count: nil)
                notes(meeting.prepNotes)
            } else if !meeting.topics.isEmpty || agendaGuest == nil {
                sectionTitle("Description", count: nil)
                if !meeting.topics.isEmpty { notes(meeting.topics) }
            }
            if !meeting.links.isEmpty {
                // The links written in the description, as chips like the attachments.
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(meeting.links.prefix(6), id: \.self) { FileChip(file: $0) }
                }
            }
            if !meeting.attachments.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(meeting.attachedFiles.prefix(4), id: \.self) { file in
                        FileChip(file: file)
                    }
                    if meeting.attachments.count > 4 {
                        Chip(text: "+\(meeting.attachments.count - 4)")
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func notes(_ text: String) -> some View {
        if isAlone {
            TopicsText(text: text).frame(maxWidth: .infinity, alignment: .leading)
        } else {
            scrollingNotes(text)
        }
    }

    private func scrollingNotes(_ text: String) -> some View {
        ScrollView {
            TopicsText(text: text)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 10)
        }
        .scrollIndicators(.automatic)
        .frame(maxHeight: notesHeightLimit)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// "Description | Prep notes" pill: the invite's own text, or your notes from the Prep event.
    private var topicsPicker: some View {
        HStack(spacing: 2) {
            ForEach([false, true], id: \.self) { prep in
                let selected = showsPrep == prep
                Button { showsPrep = prep } label: {
                    Label(prep ? "Prep notes" : "Description", systemImage: prep ? "note.text" : "text.alignleft")
                        .font(.voila(12, .semibold))
                        .foregroundStyle(selected ? Theme.tint2Text : Theme.soft)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(Theme.tint2.opacity(selected ? 0.18 : 0), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .pointerStyle(.link)
            }
        }
        .padding(2)
        .background(.primary.opacity(0.06), in: Capsule())
        .padding(.top, -5)   // sits on the same line as the "People" title
    }

    private func sectionTitle(_ title: String, count: Int?) -> some View {
        HStack(spacing: 6) {
            Text(title)
            if let count { Text("\(count)").monospacedDigit().foregroundStyle(Theme.faint) }
        }
        .font(.voila(13, .semibold))
        .foregroundStyle(Theme.soft)
    }

    // MARK: Reply

    /// "Going?  Yes  Maybe  No": your own reply, changed in one click. No first asks for a reason
    /// (optional), sent to the organizer with the reply. One row whatever it shows, so the card
    /// keeps its size.
    private var replyRow: some View {
        HStack(spacing: 8) {
            if let pending {
                Text("Google asks once to let Voilà reply for you.")
                    .foregroundStyle(Theme.soft)
                    .lineLimit(1)
                Spacer(minLength: 0)
                pill("Continue in Browser", symbol: "arrow.up.forward", tint: Theme.tint2, selected: true) {
                    replies?.allowThenSend(source, pending, reason.trimmingCharacters(in: .whitespacesAndNewlines))
                    onClose()
                }
                cancelReply
            } else if declining {
                TextField("Add a reason (optional)", text: $reason)
                    .textFieldStyle(.plain)
                    .focused($reasonFocused)
                    .onSubmit { send(.declined) }
                    .padding(.horizontal, 12)
                    .frame(height: 30)
                    .background(.primary.opacity(0.07), in: Capsule())
                pill("Decline", symbol: "xmark", tint: Theme.overdue, selected: true) { send(.declined) }
                cancelReply
            } else {
                Text(replyError ?? "Going?")
                    .foregroundStyle(replyError == nil ? Theme.soft : Theme.overdueText)
                    .lineLimit(1)
                    .help(replyError ?? "Your reply to this invitation")
                Spacer(minLength: 0)
                pill("Yes", symbol: "checkmark", tint: Theme.done, selected: meeting.myResponse == .accepted) { send(.accepted) }
                pill("Maybe", symbol: "questionmark", tint: Theme.warn, selected: meeting.myResponse == .tentative) { send(.tentative) }
                pill("No", symbol: "xmark", tint: Theme.overdue, selected: meeting.myResponse == .declined) {
                    replyError = nil
                    declining = true
                    reasonFocused = true
                }
            }
        }
        .font(.voila(13, .semibold))
        .frame(height: 30)
        .buttonStyle(.plain)
        .pointerStyle(.link)
    }

    private func pill(_ title: String, symbol: String, tint: Color, selected: Bool,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 10, weight: .bold))
                Text(title)
            }
            .foregroundStyle(selected ? Color.white : Theme.readable(tint))
            .padding(.horizontal, 13)
            .frame(height: 30)
            .background(selected ? AnyShapeStyle(tint) : AnyShapeStyle(tint.opacity(0.18)), in: Capsule())
            .contentShape(Capsule())
        }
    }

    private var cancelReply: some View {
        Button {
            declining = false
            pending = nil
        } label: {
            Image(systemName: "arrow.uturn.backward")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(Theme.soft)
                .frame(width: 30, height: 30)
                .background(.primary.opacity(0.08), in: Circle())
                .contentShape(Circle())
        }
        .help("Back")
    }

    private func send(_ response: Meeting.Response) {
        guard let replies else { return }
        let note = response == .declined ? reason.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        declining = false
        replyError = nil
        guard replies.isAllowed() else {
            pending = response
            return
        }
        let before = replied
        replied = response
        Task {
            if let problem = await replies.send(source, response, note) {
                replied = before
                replyError = problem
            } else {
                reason = ""
            }
        }
    }

    // MARK: Buttons

    /// Drawn by hand rather than with system button styles: those look disabled while the
    /// card isn't the key window, which is exactly when it pops up.
    /// Join, or the way to the event in Google Calendar; nothing when the event has neither.
    @ViewBuilder
    private var buttons: some View {
      if meeting.link != nil || meeting.calendarURL != nil {
        HStack(spacing: 12) {
            if let link = meeting.link {
                Button(action: onJoin) {
                    HStack(spacing: 8) {
                        ServiceIcon(service: link.service, size: 26)
                        Text(link.joinTitle)
                    }
                        .font(.voila(15, .bold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 48)
                        .background(Theme.accent, in: Capsule())
                        .shadow(color: Theme.tint2.opacity(0.35), radius: 8, y: 3)
                        .contentShape(Capsule())
                }
                .keyboardShortcut((stacked && !isAlone) || declining ? nil : .defaultAction)   // Return joins only when there is no choice
                .help("Opens \(link.url.host() ?? link.url.absoluteString)")
            } else if meeting.calendarURL != nil {
                Button(action: onOpenCalendar) {
                    Label("Open in Google Calendar", systemImage: "calendar")
                        .font(.voila(15, .semibold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 48)
                        .background(.primary.opacity(0.08), in: Capsule())
                        .contentShape(Capsule())
                }
            }
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
      }
    }

    /// The cross in the card's top right corner (Esc does the same).
    static func closeButton(_ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(Theme.soft)
                .frame(width: 28, height: 28)
                .background(.primary.opacity(0.08), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .keyboardShortcut(.cancelAction)
        .help("Close")
    }
}

/// Topics laid out for reading at a glance: lines in capitals ("WHO IS IN THE ROOM") become
/// section headings, "- " lines become bullets, the rest is plain text.
private struct TopicsText: View {
    var text: String

    private enum Line {
        case heading(String), bullet(String), body(String), gap
    }

    private var lines: [Line] {
        text.components(separatedBy: .newlines).map { raw in
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { return .gap }
            for marker in ["- ", "• ", "* ", "– "] where line.hasPrefix(marker) {
                return .bullet(String(line.dropFirst(marker.count)))
            }
            let letters = line.filter(\.isLetter)
            if letters.count >= 3, line.count <= 60, letters.allSatisfy(\.isUppercase) { return .heading(line) }
            return .body(line)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                switch line {
                case .heading(let title):
                    Text(title)
                        .font(.voila(11.5, .bold))
                        .kerning(0.6)
                        .foregroundStyle(Theme.tint2)
                        .padding(.top, index == 0 ? 0 : 8)
                case .bullet(let item):
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Text("•").foregroundStyle(Theme.soft)
                        Text(item).fixedSize(horizontal: false, vertical: true)
                    }
                case .body(let content):
                    Text(content).fixedSize(horizontal: false, vertical: true)
                case .gap:
                    Color.clear.frame(height: 2)
                }
            }
        }
        .font(.voila(14))
        .lineSpacing(3)
        .textSelection(.enabled)
    }
}

/// An attached file: its type as an icon and a word ("Sheet"), then its title. A click opens it.
private struct FileChip: View {
    var file: Meeting.File
    @State private var hovering = false

    /// Each type its colour, as people know them: blue documents, green sheets, yellow slides, red PDFs.
    private var tint: Color {
        switch file.kind {
        case .document: Color(red: 0.26, green: 0.52, blue: 0.96)
        case .sheet: Theme.done
        case .slides: Color(red: 0.95, green: 0.70, blue: 0.16)
        case .pdf: Theme.overdue
        case .form: Theme.tint2
        default: Theme.tint2
        }
    }
    private var ink: Color {
        switch file.kind {
        case .document: Color(nsColor: NSColor(name: "VoilaDocText") {
            $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(srgbRed: 0.55, green: 0.73, blue: 1, alpha: 1)
                                                                : NSColor(srgbRed: 0.10, green: 0.35, blue: 0.75, alpha: 1) })
        case .slides: Color(nsColor: NSColor(name: "VoilaSlidesText") {
            $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(srgbRed: 0.97, green: 0.78, blue: 0.35, alpha: 1)
                                                                : NSColor(srgbRed: 0.50, green: 0.33, blue: 0.02, alpha: 1) })
        default: Theme.readable(tint)
        }
    }

    var body: some View {
        Button {
            if let url = file.url { NSWorkspace.shared.open(url) }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: file.kind.symbol)
                Text(file.kind.rawValue).fontWeight(.bold)
                Text(file.title).lineLimit(1).truncationMode(.middle).underline(hovering && file.url != nil)
                if file.url != nil { Image(systemName: "arrow.up.forward").font(.system(size: 8, weight: .bold)).opacity(0.7) }
            }
            .font(.voila(11, .semibold))
            .foregroundStyle(ink)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(tint.opacity(hovering && file.url != nil ? 0.26 : 0.16), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(file.url == nil)
        .pointerStyle(file.url == nil ? .default : .link)
        .onHover { hovering = $0 }
        // The words of a link are the sender's: the site it really goes to is always named.
        .help(file.url.map { "Open \(file.title)\n\($0.host() ?? $0.absoluteString)" } ?? file.title)
    }
}
