import SwiftUI

struct MainView: View {
    @Environment(AppModel.self) private var model
    @State private var showCompleted = false
    @State private var showAssigned = false
    #if DEBUG
    /// VOILA_DEMO_LATER=1 starts with Later expanded, for screenshots.
    @State private var showLater = ProcessInfo.processInfo.environment["VOILA_DEMO_LATER"] == "1"
    #else
    @State private var showLater = false
    #endif

    private var store: TaskStore { model.store }

    var body: some View {
        VStack(spacing: 0) {
            Header()
                .padding(.horizontal, 16)
                .padding(.top, 13)
                .padding(.bottom, 10)
                .background(WindowDragArea())   // drag the window from the header

            if model.isCalendarOnly {
                // Calendar only (Settings ▸ General): the day's meetings, all of them, and no tasks.
                ScrollView {
                    TodayAgenda(showsAll: true)
                        .padding(.horizontal, 8)
                        .padding(.bottom, 8)
                }
                .scrollIndicators(.never)
                .scrollContentBackground(.hidden)
            } else {
                tasksAndMeetings
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if !model.isCalendarOnly { AddTaskBar().padding(12) }
        }
        .animation(.spring(duration: 0.45, bounce: 0.25), value: store.focusTask?.id)
        .animation(.smooth(duration: 0.3), value: model.isCalendarOnly)
    }

    /// The usual panel: the task in focus, Now and Later (under the day's meetings in the Today
    /// view), and Completed at the bottom.
    @ViewBuilder private var tasksAndMeetings: some View {
            if let focus = store.focusTask {
                FocusCard(task: focus)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
                    .transition(.asymmetric(insertion: .scale(scale: 0.92).combined(with: .opacity),
                                            removal: .opacity))
            }

            ScrollView {
                LazyVStack(spacing: 6) {
                    // Today view: the day's meetings sit above the same task list.
                    if model.tab == .today {
                        TodayAgenda()
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                    // Counts follow the topic filter, like the rows.
                    NowHeader(count: store.openItems.count, doneToday: store.doneTodayCount)
                    if let groups = store.groups(in: .now) {
                        topicTree(groups)
                    } else {
                        ForEach(Array(store.openItems.enumerated()), id: \.element.id) { index, item in
                            TaskRow(task: item.task, depth: item.depth, index: index)
                                .transition(.asymmetric(insertion: .opacity.combined(with: .move(edge: .top)),
                                                        removal: .opacity.combined(with: .scale(scale: 0.9))))
                        }
                    }

                    if store.openItems.isEmpty && !store.isLoading {
                        EmptyState(hasDone: store.doneTodayCount > 0 && store.activeTopic == nil,
                                   laterCount: store.items(in: .later).count)
                            .dropTarget(section: .now)
                    }
                    EndDropZone(section: .now)

                    // Later: inline and collapsed, so the default view is just Now.
                    let later = store.items(in: .later)
                    if !later.isEmpty {
                        let dueCount = later.count { $0.depth == 0 && store.isDue($0.task) }
                        SectionHeader(title: "Later", icon: "moon", count: later.count,
                                      hint: dueCount > 0 ? "\(dueCount) due" : nil,
                                      prominent: true, expanded: $showLater)
                            .dropTarget(section: .later)
                            .padding(.top, 6)
                        if showLater {
                            if let groups = store.groups(in: .later) {
                                topicTree(groups)
                            } else {
                                ForEach(Array(later.enumerated()), id: \.element.id) { index, item in
                                    TaskRow(task: item.task, depth: item.depth, index: index)
                                        .transition(.opacity.combined(with: .move(edge: .top)))
                                }
                            }
                            EndDropZone(section: .later)
                        }
                    }

                    // Assigned: what you handed to someone else, by person, collapsed like Later.
                    let assigned = store.assignedGroups
                    if !assigned.isEmpty {
                        SectionHeader(title: "Assigned", icon: "person.2", count: store.assignedCount,
                                      prominent: true, expanded: $showAssigned)
                            .padding(.top, 6)
                        if showAssigned { AssignedList(groups: assigned) }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
                .animation(.smooth(duration: 0.35), value: store.openItems.map(\.id))
                .animation(.smooth(duration: 0.35), value: store.items(in: .later).map(\.id))
            }
            .scrollIndicators(.never)
            .scrollContentBackground(.hidden)

            // Completed is pinned to the bottom of the window, on the same line as the + button.
            CompletedFooter(tasks: store.completedTasks, expanded: $showCompleted)
    }

    /// A section as a tree: one foldable node per topic, its tasks indented below (and their
    /// subtasks one step further). Rows drop their own topic chip, which the node already shows.
    @ViewBuilder
    private func topicTree(_ groups: [TopicGroup]) -> some View {
        ForEach(groups) { group in
            let folded = store.collapsedTopics.contains(group.id)
            TopicGroupHeader(group: group, folded: folded, color: group.topic.map(store.color(ofTopic:)))
                .transition(.opacity)
            if !folded {
                ForEach(Array(group.items.enumerated()), id: \.element.id) { index, item in
                    TaskRow(task: item.task, depth: item.depth, index: index, showsTopic: item.depth > 0)
                        .padding(.leading, 20)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        }
    }
}

// MARK: - Header

private struct Header: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let store = model.store
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Color.clear.frame(width: model.trafficLightsInset - 16, height: 1)

                Text("Voilà")
                    .font(.voila(20, .bold))
                    .lineLimit(1)
                    .fixedSize()

                // List picker (only when there's more than one Google Tasks list).
                if store.lists.count > 1 && !model.isCalendarOnly {
                    Menu {
                        Picker("Google Tasks list", selection: Binding(
                            get: { store.selectedListID ?? "" },
                            set: { store.selectList($0) })) {
                            ForEach(store.lists) { list in
                                Text(list.title).tag(list.id)
                            }
                        }
                        .pickerStyle(.inline)
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.voila(11, .bold))
                            .foregroundStyle(.secondary)
                            .frame(width: 20, height: 20)
                            .contentShape(Rectangle())
                    }
                    .help("Switch list: \(store.selectedList?.title ?? "")")
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                }

                Spacer()

                if !model.isCalendarOnly {
                    IconButton(systemImage: "calendar",
                               help: model.tab == .today ? "Hide today's meetings" : "Today: meetings and tasks",
                               active: model.tab == .today) {
                        model.setTab(model.tab == .today ? .tasks : .today)
                    }
                }
                IconButton(systemImage: "arrow.clockwise", help: "Refresh") { model.refreshNow() }
                    .rotationEffect(.degrees(store.isLoading ? 360 : 0))
                    .animation(store.isLoading ? .linear(duration: 0.9).repeatForever(autoreverses: false)
                                               : .default, value: store.isLoading)
                IconButton(systemImage: model.dockEdge == .left ? "sidebar.left" : "sidebar.right",
                           help: model.dockEdge == nil ? "Dock as a sidebar on the nearest screen edge"
                                                       : "Back to a floating panel",
                           active: model.dockEdge != nil) {
                    model.toggleSidebar()
                }
                Menu {
                    Button("Compact Panel") { model.setCompact(true) }
                        .disabled(model.dockEdge != nil)
                    Button("Settings…") { model.showSettings() }
                        .keyboardShortcut(",")
                    if !model.isCalendarOnly {
                        Button("Tasks…") { model.showTasksBoard() }
                            .keyboardShortcut("t")
                    }
                    if model.showsCalendar { Button("Insights…") { model.showInsights() } }
                    Divider()
                    Button("Minimize") { model.minimizePanel() }
                        .keyboardShortcut("m")
                    Button("Close Panel") { model.closePanel() }
                        .keyboardShortcut("w")
                    Divider()
                    Button("Sign Out of Google") { model.signOut() }
                    if model.updater.isAvailable {
                        Button("Check for Updates…") { model.updater.checkForUpdates() }
                            .disabled(!model.updater.canCheckForUpdates)
                    }
                    Button("Quit Voilà") { NSApp.terminate(nil) }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.voila(13, .semibold))
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }

        }
    }
}

/// A topic's node in the Now or Later tree: "› ● Spotter 3" in the topic's colour. Click to fold or unfold
/// its tasks; drop a task on it to give the task that topic.
struct TopicGroupHeader: View {
    @Environment(AppModel.self) private var model
    var group: TopicGroup
    var folded: Bool
    var color: Color?
    @State private var targeted = false

    var body: some View {
        Button {
            withAnimation(.smooth) { model.store.toggleCollapsed(group) }
        } label: {
            HStack(spacing: 5) {
                // Topic level: an indented pill in the topic's colour, one step under Now / Later.
                Image(systemName: "chevron.right")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(folded ? 0 : 90))
                TopicPill(text: group.topic ?? "No topic", color: color)
                Text("\(group.items.count)").monospacedDigit().foregroundStyle(.secondary)
                Spacer()
            }
            .font(.voila(11.5, .semibold))
            .padding(.leading, 20)
            .padding(.trailing, 12)
            .padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill((color ?? Theme.tint).opacity(targeted ? 0.18 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .dropDestination(for: String.self) { ids, _ in
            guard let id = ids.first, let task = model.store.task(withID: id) else { return false }
            Task { await model.store.move(task, to: group) }
            return true
        } isTargeted: { t in withAnimation(.easeOut(duration: 0.12)) { targeted = t } }
    }
}

/// Drop-down in the header that narrows Now and Later to one topic ("All Topics" shows everything).
struct TopicFilterMenu: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let store = model.store
        let active = store.activeTopic
        Menu {
            Picker("Topic", selection: Binding(
                get: { active ?? "" },
                set: { topic in withAnimation(.smooth(duration: 0.3)) { store.setTopicFilter(topic.isEmpty ? nil : topic) } })) {
                Text("All Topics").tag("")
                Divider()
                ForEach(store.topics, id: \.self) { topic in
                    Text(topic).tag(topic)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            // Same look as the header's icon buttons; lit in the topic's colour while filtering
            // (the topic's name then shows next to "Now").
            let color = active.map(store.color(ofTopic:))
            Image(systemName: active == nil ? "tag" : "tag.fill")
                .font(.voila(12, .semibold))
                .foregroundStyle(color.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.secondary))
                .frame(width: 26, height: 26)
                .background((color ?? .clear).opacity(0.18), in: Circle())
                .contentShape(Circle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(active.map { "Showing only \($0)" } ?? "Show one topic")
    }
}

/// "☀︎ Now 2 … ✓ 3 done today": the Now section title, styled like the Later header.
/// The done count appears only once something was finished today.
private struct NowHeader: View {
    @Environment(AppModel.self) private var model
    var count: Int
    var doneToday: Int

    var body: some View {
        HStack(spacing: 6) {
            // Section level: larger and in the main text colour, so it reads above the topic pills.
            // Click for the Tasks window: the same tasks with room to work.
            Button { model.showTasksBoard() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "sun.max").font(.system(size: 11.5, weight: .bold))
                    Text("Now").font(.voila(14, .bold))
                }
                .foregroundStyle(.primary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .help("Open the Tasks window")
            Text("\(count)").monospacedDigit().foregroundStyle(.tertiary)
            // The filtered topic, with ✕ to show every topic again.
            if let topic = model.store.activeTopic {
                Button {
                    withAnimation(.smooth(duration: 0.3)) { model.store.setTopicFilter(nil) }
                } label: {
                    Chip(text: topic, systemImage: "xmark", tint: model.store.color(ofTopic: topic), filled: true)
                }
                .buttonStyle(.plain)
                .pointerStyle(.link)
                .help("Show all topics")
            }
            Spacer()
            if doneToday > 0 {
                Label("\(doneToday) done today", systemImage: "checkmark")
                    .labelStyle(.titleAndIcon)
                    .foregroundStyle(Theme.done)
                    .contentTransition(.numericText())
            }
        }
        .font(.voila(12, .semibold))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .padding(.top, 2)
        .animation(.smooth, value: doneToday)
    }
}

struct IconButton: View {
    var systemImage: String
    var help: String
    /// Highlighted, for a toggle that is on.
    var active = false
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.voila(12, .semibold))
                .frame(width: 26, height: 26)
                .background(active ? AnyShapeStyle(Theme.tint2.opacity(hovering ? 0.26 : 0.18))
                                   : AnyShapeStyle(.primary.opacity(hovering ? 0.08 : 0)), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(active ? AnyShapeStyle(Theme.tint2) : AnyShapeStyle(.secondary))
        .help(help)
        .onHover { hovering = $0 }
    }
}

// MARK: - Focus card

struct FocusCard: View {
    @Environment(AppModel.self) private var model
    var task: GTask

    var body: some View {
        let store = model.store
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let track = task.track
            let progress = track.progress(at: context.date)
            let elapsed = track.elapsed(at: context.date)
            HStack(spacing: 14) {
                RingPlayButton(progress: progress, isRunning: track.isRunning, lineWidth: 6) {
                    Task { await store.toggleRunning(task) }
                }
                .frame(width: 64, height: 64)

                VStack(alignment: .leading, spacing: 3) {
                    Text(track.isRunning ? "Focusing" : "Paused")
                        .font(.voila(11, .medium))
                        .foregroundStyle(track.isRunning ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.secondary))
                    Text(task.displayTitle)
                        .font(.voila(15, .medium))
                        .lineLimit(2)
                    HStack(spacing: 4) {
                        Text(DurationFormat.clock(elapsed))
                            .font(.voila(20, .semibold))
                            .monospacedDigit()
                            .contentTransition(.numericText())
                            .animation(.smooth, value: Int(elapsed))
                        if let estimate = track.estimate {
                            Text("/ \(DurationFormat.short(estimate))")
                                .font(.voila(12, .medium))
                                .foregroundStyle(.secondary)
                        }
                        if let progress, progress > 1, let estimate = track.estimate {
                            Chip(text: "+\(DurationFormat.short(elapsed - estimate))", tint: Theme.overtime)
                        }
                    }
                }
                Spacer(minLength: 0)

                VStack {
                    Button {
                        Task { await store.complete(task) }
                    } label: {
                        Image(systemName: "checkmark")
                            .font(.voila(10, .bold))
                            .frame(width: 14, height: 14)
                    }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                    .controlSize(.small)
                    .pointerStyle(.link)
                    .help("Mark as done")
                }
            }
            .padding(14)
            .background {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Theme.surface)
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Theme.tint.opacity(track.isRunning ? 0.09 : 0.04)))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Theme.tint.opacity(track.isRunning ? 0.28 : 0.12), lineWidth: 1))
            }
            .overlay(alignment: .topTrailing) {
                if !track.isRunning {
                    Button { withAnimation { store.dismissFocus() } } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .pointerStyle(.link)
                    .offset(x: 5, y: -5)
                    .help("Hide focus card")
                }
            }
        }
    }
}

/// Drop target below the last task of a section: moves the dragged task to its end
/// (and into that section if it came from the other one).
struct EndDropZone: View {
    @Environment(AppModel.self) private var model
    var section: Bucket
    @State private var targeted = false

    var body: some View {
        Color.clear
            .frame(height: 14)
            .contentShape(Rectangle())
            .overlay(alignment: .top) {
                if targeted { Capsule().fill(Theme.accent).frame(height: 2.5).padding(.horizontal, 14) }
            }
            .dropDestination(for: String.self) { ids, _ in
                guard let id = ids.first, let task = model.store.task(withID: id) else { return false }
                Task { await model.store.move(task, toEndOf: section) }
                return true
            } isTargeted: { targeted = $0 }
    }
}

extension View {
    /// Accepts a dragged task and moves it to the end of `section` (Now or Later), with a highlight.
    func dropTarget(section: Bucket) -> some View { modifier(SectionDropTarget(section: section)) }
}

private struct SectionDropTarget: ViewModifier {
    @Environment(AppModel.self) private var model
    var section: Bucket
    @State private var targeted = false

    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Theme.tint.opacity(targeted ? 0.15 : 0)))
            .dropDestination(for: String.self) { ids, _ in
                guard let id = ids.first, let task = model.store.task(withID: id) else { return false }
                Task { await model.store.move(task, toEndOf: section) }
                return true
            } isTargeted: { t in withAnimation(.easeOut(duration: 0.12)) { targeted = t } }
    }
}

/// Collapsible section title ("› Later 12").
private struct SectionHeader: View {
    var title: String
    var icon: String
    var count: Int
    /// Small highlighted note after the count, e.g. "2 due" (tasks due today or overdue).
    var hint: String? = nil
    /// Section level (Later): larger and in the main text colour, like the Now title.
    var prominent = false
    @Binding var expanded: Bool

    var body: some View {
        Button {
            withAnimation(.smooth) { expanded.toggle() }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .bold))
                    .rotationEffect(.degrees(expanded ? 90 : 0))
                Image(systemName: icon).font(.system(size: prominent ? 11.5 : 10, weight: prominent ? .bold : .semibold))
                    .foregroundStyle(prominent ? .primary : .secondary)
                Text(title)
                    .font(.voila(prominent ? 14 : 12, prominent ? .bold : .semibold))
                    .foregroundStyle(prominent ? .primary : .secondary)
                Text("\(count)").monospacedDigit().foregroundStyle(.tertiary)
                if let hint {
                    Chip(text: hint, systemImage: "calendar", tint: Theme.overdue)
                        .help("Due today or overdue")
                }
                Spacer()
            }
            .font(.voila(12, .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
    }
}

// MARK: - Empty & completed

private struct EmptyState: View {
    var hasDone: Bool
    var laterCount: Int

    var body: some View {
        // Two quiet lines, so an empty Now doesn't take the room of three tasks.
        VStack(spacing: 2) {
            HStack(spacing: 6) {
                Image(systemName: hasDone ? "sparkles" : "sun.max")
                    .font(.voila(13, .semibold))
                    .foregroundStyle(Theme.accent)
                    .symbolEffect(.bounce, value: hasDone)
                Text(hasDone ? "All done for now!" : "Nothing for now")
                    .font(.voila(12.5, .semibold))
            }
            Text(hasDone ? "Enjoy it ✨" : laterCount > 0 ? "Pick a task from Later with ☀︎ or ▶." : "Add a task with +, then bring it to Now.")
                .font(.voila(11))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }
}

/// Fixed footer: "› ✓ Completed N" at the bottom-left (the + sits at the bottom-right);
/// expanding reveals recently completed tasks in a short scrollable area above it.
private struct CompletedFooter: View {
    @Environment(AppModel.self) private var model
    var tasks: [GTask]
    @Binding var expanded: Bool

    var body: some View {
        VStack(spacing: 0) {
            Rectangle().fill(Theme.cardStroke).frame(height: 1)

            if expanded && !tasks.isEmpty {
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(tasks) { task in row(task) }
                    }
                    .padding(.horizontal, 8)
                    .padding(.top, 6)
                }
                .scrollIndicators(.never)
                .frame(maxHeight: 190)
                .fixedSize(horizontal: false, vertical: true)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            HStack {
                if !tasks.isEmpty {
                    SectionHeader(title: "Completed", icon: "checkmark.circle", count: tasks.count,
                                  expanded: $expanded)
                        .fixedSize()
                }
                Spacer()
            }
            .frame(height: 30)
            .padding(.leading, 8)
            .padding(.trailing, 54)      // keep clear of the + button
            .padding(.vertical, 12)
        }
        .animation(.smooth(duration: 0.3), value: expanded)
    }

    private func row(_ task: GTask) -> some View {
        HStack(spacing: 10) {
            Button {
                Task { await model.store.reopen(task) }
            } label: {
                Image(systemName: "checkmark.circle.fill")
                    .font(.voila(18))
                    .foregroundStyle(Theme.done)
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .help("Mark as not done")

            Text(task.displayTitle)
                .strikethrough()
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer()
            if task.track.spent > 0 {
                Chip(text: DurationFormat.short(task.track.spent), systemImage: "timer")
            }
        }
        .font(.voila(13))
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .contextMenu {
            Button("Mark as Not Done") { Task { await model.store.reopen(task) } }
            Button("Delete", role: .destructive) { Task { await model.store.delete(task) } }
        }
    }
}

// MARK: - Add bar

private struct AddTaskBar: View {
    @Environment(AppModel.self) private var model
    @State private var title = ""
    @State private var estimate: TimeInterval?
    @State private var due: Date?
    @State private var topic: String?
    @State private var datePickerShown = false
    @FocusState private var focused: Bool

    var body: some View {
        ZStack(alignment: .trailing) {
            if model.isAddingTask {
                field
                    .transition(.asymmetric(
                        insertion: .scale(scale: 0.15, anchor: .trailing).combined(with: .opacity),
                        removal: .scale(scale: 0.15, anchor: .trailing).combined(with: .opacity)))
            } else {
                Button { model.isAddingTask = true } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 30, height: 30)
                        .background(Theme.accent, in: Circle())
                        .shadow(color: .black.opacity(0.2), radius: 5, y: 2)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .pointerStyle(.link)
                .help("Add a task (⌘N)")
                .transition(.scale(scale: 0.5).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.35, bounce: 0.18), value: model.isAddingTask)
        .onChange(of: model.isAddingTask) {
            if model.isAddingTask { DispatchQueue.main.async { focused = true } }
        }
        .onChange(of: focused) {
            // Clicking away from an untouched field folds it back into the + button.
            guard !focused else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                if !focused && !datePickerShown && title.isEmpty && estimate == nil && due == nil && topic == nil { close() }
            }
        }
    }

    private var field: some View {
        HStack(spacing: 8) {
            Image(systemName: "plus.circle.fill")
                .font(.voila(18))
                .foregroundStyle(Theme.accent)

            TextField("Add a task…", text: $title)
                .textFieldStyle(.plain)
                .font(.voila(14))
                .focused($focused)
                .onSubmit(submit)
                .onExitCommand { close() }

            Menu {
                ForEach(EstimateOption.all, id: \.self) { seconds in
                    Button(DurationFormat.short(seconds)) { estimate = seconds }
                }
                Divider()
                Button("No estimate") { estimate = nil }
            } label: {
                Chip(text: estimate.map(DurationFormat.short) ?? "Est.", systemImage: "timer",
                     tint: estimate == nil ? .secondary : Theme.tint)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Time estimate")

            if !model.store.topics.isEmpty {
                Menu {
                    ForEach(model.store.topics, id: \.self) { name in
                        Button(name) { topic = name }
                    }
                    Divider()
                    Button("No topic") { topic = nil }
                } label: {
                    // Icon only until a topic is picked, to leave room for the title.
                    if let topic {
                        Chip(text: topic, systemImage: "tag", tint: model.store.color(ofTopic: topic))
                    } else {
                        Image(systemName: "tag")
                            .font(.voila(10.5, .semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3.5)
                            .background(Color.secondary.opacity(0.14), in: Capsule())
                    }
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Topic (or type #topic)")
            }

            DueMenu(due: due, showPicker: $datePickerShown) { due = $0 } label: {
                Chip(text: due.map { DueDate.label(for: $0).text } ?? "Due",
                     systemImage: "calendar",
                     tint: due.map { DueDate.label(for: $0).urgency.tint } ?? .secondary)
            }
            .help("Due date")

            Button { close() } label: {
                Image(systemName: "xmark")
                    .font(.voila(9, .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 18, height: 18)
                    .background(.primary.opacity(0.08), in: Circle())
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .help("Close (Esc)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Theme.background,
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(Theme.tint.opacity(focused ? 0.45 : 0.15), lineWidth: 1))
        .shadow(color: .black.opacity(0.25), radius: 10, y: 3)
        .animation(.smooth(duration: 0.2), value: focused)
    }

    private func close() {
        title = ""
        estimate = nil
        due = nil
        topic = nil
        focused = false
        model.isAddingTask = false
    }

    /// Supports inline shortcuts: "Write report ~45m !tomorrow #spotter".
    private func submit() {
        var words: [Substring] = []
        var est = estimate
        var date = due
        let tagged = Topic.extract(from: title)
        for word in tagged.title.split(separator: " ") {
            if word.hasPrefix("~"), let parsed = DurationFormat.parse(String(word.dropFirst())) {
                est = parsed
            } else if word.hasPrefix("!"), let parsed = QuickDate.parse(String(word.dropFirst())) {
                date = parsed
            } else {
                words.append(word)
            }
        }
        let text = words.joined(separator: " ")
        guard !text.isEmpty else { return }
        let picked = tagged.topic ?? topic
        title = ""
        estimate = nil
        due = nil
        // The picked topic stays for the next task, like a filter would; closing the bar clears it.
        // New tasks go to Later (no date unless one was chosen); pick them into Now when ready.
        Task { await model.store.addTask(title: text, estimate: est, due: date, topic: picked) }
    }
}

enum EstimateOption {
    static let all: [TimeInterval] = [10, 15, 25, 30, 45, 60, 90, 120, 180, 240].map { $0 * 60 }
}

enum QuickDate {
    static func parse(_ word: String) -> Date? {
        let cal = Calendar.current
        let today = cal.startOfDay(for: .now)
        switch word.lowercased() {
        case "today", "tod": return today
        case "tomorrow", "tom", "tmr": return cal.date(byAdding: .day, value: 1, to: today)
        case "week", "nextweek": return cal.date(byAdding: .day, value: 7, to: today)
        default:
            // Fixed-format parsing must not depend on the user's locale or calendar.
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.calendar = Calendar(identifier: .gregorian)
            f.dateFormat = "yyyy-MM-dd"
            return f.date(from: word)
        }
    }
}

/// Menu with common due-date choices plus a calendar picker.
struct DueMenu<Label: View>: View {
    var due: Date?
    @Binding var showPicker: Bool
    var onSelect: (Date?) -> Void
    @ViewBuilder var label: () -> Label
    @State private var picked = Date()

    var body: some View {
        Menu {
            Button("Today") { onSelect(QuickDate.parse("today")) }
            Button("Tomorrow") { onSelect(QuickDate.parse("tomorrow")) }
            Button("Next Week") { onSelect(QuickDate.parse("week")) }
            Button("Pick a Date…") { picked = due ?? .now; showPicker = true }
            if due != nil {
                Divider()
                Button("No Due Date") { onSelect(nil) }
            }
        } label: {
            label()
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .popover(isPresented: $showPicker) {
            VStack(spacing: 10) {
                DatePicker("", selection: $picked, displayedComponents: .date)
                    .datePickerStyle(.graphical)
                    .labelsHidden()
                Button("Set Due Date") {
                    onSelect(Calendar.current.startOfDay(for: picked))
                    showPicker = false
                }
                .buttonStyle(.glassProminent)
                .tint(Theme.tint)
            }
            .padding(12)
        }
    }
}

/// The tasks assigned to other people, under one line per person.
struct AssignedList: View {
    @Environment(AppModel.self) private var model
    var groups: [(name: String, items: [TaskRowItem])]
    var titleLines = 1

    var body: some View {
        ForEach(groups, id: \.name) { group in
            let email = group.items.first?.task.track.assigneeEmail
            HStack(spacing: 6) {
                Avatar(name: group.name, photo: model.directory.photo(for: email), size: 18)
                Text(group.name).font(.voila(12, .semibold))
                Text("\(group.items.count { $0.depth == 0 })").font(.voila(11, .semibold)).monospacedDigit().foregroundStyle(.tertiary)
                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.top, 4)
            ForEach(Array(group.items.enumerated()), id: \.element.id) { index, item in
                TaskRow(task: item.task, depth: item.depth, index: index, showsAssignee: false, titleLines: titleLines)
                    .padding(.leading, 20)
            }
        }
    }
}
