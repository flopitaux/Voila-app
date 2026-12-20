import SwiftUI

/// The Tasks window (⋯ → Tasks…): the same tasks as the panel with room to work. Now, Later and
/// Completed sit side by side; drag a task from one column to the other, search by title, filter
/// by topic, and add tasks from the field at the top. Everything is the panel's own data: a
/// change here shows there at once.
struct TasksBoard: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var draft = ""
    @FocusState private var adding: Bool
    /// Completed is folded to a thin strip until asked for, leaving the room to Now and Later.
    @AppStorage("tasksBoardShowsCompleted") private var showsCompleted = false

    private var store: TaskStore { model.store }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Rectangle().fill(Theme.cardStroke).frame(height: 1)
            HStack(alignment: .top, spacing: 0) {
                column("Now", icon: "sun.max", section: .now)
                Rectangle().fill(Theme.cardStroke).frame(width: 1)
                column("Later", icon: "moon", section: .later)
                Rectangle().fill(Theme.cardStroke).frame(width: 1)
                assigned
                Rectangle().fill(Theme.cardStroke).frame(width: 1)
                if showsCompleted { completed } else { completedStrip }
            }
            .animation(.smooth(duration: 0.25), value: showsCompleted)
        }
        .frame(minWidth: 980, idealWidth: 1280, minHeight: 480, idealHeight: 680)
        .background(Theme.background)
        // A click on the background ends a text edit.
        .contentShape(Rectangle())
        .onTapGesture { NSApp.keyWindow?.makeFirstResponder(nil) }
    }

    // MARK: Toolbar

    private var toolbar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "plus").foregroundStyle(Theme.accent)
                TextField("Add a task and press Return", text: $draft)
                    .textFieldStyle(.plain)
                    .focused($adding)
                    .onSubmit(add)
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Theme.cardStroke))

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search", text: $query).textFieldStyle(.plain)
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .frame(width: 220)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Theme.cardStroke))

            if !store.topics.isEmpty {
                if let topic = store.activeTopic {
                    Text(topic).font(.voila(12, .semibold)).foregroundStyle(store.color(ofTopic: topic))
                }
                TopicFilterMenu()
            }
            if store.lists.count > 1 {
                Picker("List", selection: Binding(get: { store.selectedListID ?? "" }, set: { store.selectList($0) })) {
                    ForEach(store.lists, id: \.id) { Text($0.title).tag($0.id) }
                }
                .labelsHidden().fixedSize()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func add() {
        let title = draft
        draft = ""
        Task { await store.addTask(title: title, estimate: nil, due: nil) }
    }

    // MARK: Columns

    private func matches(_ task: GTask) -> Bool {
        return query.isEmpty || task.displayTitle.localizedCaseInsensitiveContains(query)
    }

    /// One flat list while searching.
    private var isFiltering: Bool { !query.isEmpty }

    /// What you handed to someone else, by person.
    private var assigned: some View {
        let groups = store.assignedGroups.compactMap { group -> (name: String, items: [TaskRowItem])? in
            let items = group.items.filter { matches($0.task) }
            return items.isEmpty ? nil : (group.name, items)
        }
        return VStack(spacing: 0) {
            heading("Assigned", icon: "person.2", count: groups.reduce(0) { $0 + $1.items.count }, note: nil)
            ScrollView {
                LazyVStack(spacing: 6) {
                    AssignedList(groups: groups, titleLines: 3)
                    if groups.isEmpty {
                        Text(isFiltering ? "No task matches." : "Nothing assigned.\nClick a task's title to assign it.")
                            .multilineTextAlignment(.center)
                            .font(.voila(12)).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity).padding(.vertical, 24)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 12)
            }
        }
        .frame(minWidth: 260, maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func column(_ title: String, icon: String, section: Bucket) -> some View {
        let items = store.items(in: section).filter { matches($0.task) }
        let due = items.count { $0.depth == 0 && store.isDue($0.task) }
        return VStack(spacing: 0) {
            heading(title, icon: icon, count: items.count, note: due > 0 ? "\(due) due" : nil)
                .dropTarget(section: section)
            ScrollView {
                LazyVStack(spacing: 6) {
                    // The topic tree, as in the panel; a search shows one flat list.
                    if !isFiltering, let groups = store.groups(in: section) {
                        ForEach(groups) { group in
                            let folded = store.collapsedTopics.contains(group.id)
                            TopicGroupHeader(group: group, folded: folded, color: group.topic.map(store.color(ofTopic:)))
                            if !folded {
                                ForEach(Array(group.items.enumerated()), id: \.element.id) { index, item in
                                    TaskRow(task: item.task, depth: item.depth, index: index, showsTopic: item.depth > 0, titleLines: 3)
                                        .padding(.leading, 20)
                                }
                            }
                        }
                    } else {
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                            TaskRow(task: item.task, depth: item.depth, index: index, titleLines: 3)
                        }
                    }
                    if items.isEmpty {
                        Text(!isFiltering ? (section == .now ? "Nothing for now. Drag a task here." : "Nothing for later.")
                             : "No task matches.")
                            .font(.voila(12)).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity).padding(.vertical, 24)
                            .dropTarget(section: section)
                    }
                    EndDropZone(section: section)
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 12)
                .animation(.smooth(duration: 0.3), value: items.map(\.id))
            }
            .scrollIndicators(.automatic)
        }
        .frame(minWidth: 280, maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    /// Completed, folded: a strip with the count; click to open the column.
    private var completedStrip: some View {
        Button { showsCompleted = true } label: {
            VStack(spacing: 8) {
                Image(systemName: "sidebar.right").font(.system(size: 12, weight: .semibold))
                Image(systemName: "checkmark.circle").font(.system(size: 11, weight: .semibold))
                Text("\(store.completedTasks.filter(matches).count)").font(.voila(12, .semibold)).monospacedDigit()
                Spacer()
            }
            .foregroundStyle(.secondary)
            .padding(.top, 12)
            .frame(width: 40)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .help("Show completed tasks")
    }

    private var completed: some View {
        let tasks = store.completedTasks.filter(matches)
        return VStack(spacing: 0) {
            Button { showsCompleted = false } label: {
                heading("Completed", icon: "checkmark.circle", count: tasks.count,
                        note: store.doneTodayCount > 0 ? "\(store.doneTodayCount) today" : nil, folds: true)
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .help("Hide completed tasks")
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(tasks) { task in
                        HStack(spacing: 10) {
                            Button { Task { await store.reopen(task) } } label: {
                                Image(systemName: "checkmark.circle.fill").font(.voila(18)).foregroundStyle(Theme.done)
                            }
                            .buttonStyle(.plain).pointerStyle(.link).help("Mark as not done")
                            VStack(alignment: .leading, spacing: 1) {
                                Text(task.displayTitle).strikethrough().foregroundStyle(.secondary).lineLimit(2)
                                if let date = task.completedDate {
                                    Text(date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)))
                                        .font(.voila(10)).foregroundStyle(.tertiary)
                                }
                            }
                            Spacer(minLength: 4)
                            if task.track.spent > 0 {
                                Chip(text: DurationFormat.short(task.track.spent), systemImage: "timer")
                            }
                        }
                        .font(.voila(13))
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .contextMenu {
                            Button("Mark as Not Done") { Task { await store.reopen(task) } }
                            Button("Delete", role: .destructive) { Task { await store.delete(task) } }
                        }
                    }
                    if tasks.isEmpty {
                        Text(!isFiltering ? "Nothing completed yet." : "No task matches.")
                            .font(.voila(12)).foregroundStyle(.secondary).padding(.vertical, 24)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 12)
            }
        }
        .frame(width: 250).frame(maxHeight: .infinity, alignment: .top)
    }

    private func heading(_ title: String, icon: String, count: Int, note: String?, folds: Bool = false) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon).font(.system(size: 11, weight: .semibold))
            Text(title)
            Text("\(count)").monospacedDigit().foregroundStyle(.tertiary)
            Spacer()
            if let note { Text(note).font(.voila(11)).foregroundStyle(Theme.warnText) }
            if folds { Image(systemName: "sidebar.right").font(.system(size: 12, weight: .semibold)) }
        }
        .font(.voila(13, .semibold))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }
}
