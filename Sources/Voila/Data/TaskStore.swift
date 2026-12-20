import AppKit
import Foundation
import Observation
import SwiftUI

/// The two statuses a task can have. **Now** = what you're actively working on, chosen by you and
/// stored as a `now` flag in Voilà's notes line; **Later** = everything else. Due dates are independent.
enum Bucket: Hashable {
    case now, later
}

/// A task shown in the open list, with its indentation depth (subtasks are depth 1).
struct TaskRowItem: Identifiable {
    let task: GTask
    let depth: Int
    var id: String { task.id }
}

/// The tasks of one section (Now or Later) that share a topic (nil = tasks without one): a node
/// of the topic tree.
struct TopicGroup: Identifiable {
    let section: Bucket
    let topic: String?
    let items: [TaskRowItem]
    var id: String { (section == .now ? "now:" : "later:") + (topic?.lowercased() ?? "") }
}

@MainActor
@Observable
final class TaskStore {
    private let api: TasksAPI

    private(set) var lists: [TaskList] = []
    private(set) var selectedListID: String?
    private(set) var tasks: [GTask] = [] {
        didSet {
            updateTopics()
            // Google writes these dates in one format, in UTC: their text sorts as the dates do,
            // so the whole history is ordered without parsing a date per comparison.
            completedTasks = Array(tasks.filter(\.isCompleted)
                .sorted { ($0.completed ?? "") > ($1.completed ?? "") }.prefix(30))
        }
    }
    /// The last tasks done, most recent first. Kept up to date with `tasks`: views read it often.
    private(set) var completedTasks: [GTask] = []
    /// Counts the changes made here (a task added, changed or deleted): a list read from Google
    /// before one of them must not replace what is shown.
    @ObservationIgnored private var localEdits = 0
    /// Called when a task is done or deleted, so the time held for it can be given back.
    @ObservationIgnored var onTaskClosed: ((String) -> Void)?
    /// Topics used by open tasks, in alphabetical order.
    private(set) var topics: [String] = []
    /// Palette slot of each topic (keyed by its lowercased name).
    private var topicSlots: [String: Int] = [:]
    private(set) var isLoading = false
    var errorMessage: String?

    /// The task shown in the focus card: only while it's running (pausing clears it).
    private(set) var focusTask: GTask?
    private(set) var focusListID: String?

    /// The topic the lists are narrowed to (nil = every topic). Not saved: a relaunch shows everything.
    private(set) var topicFilter: String?

    /// Whether Now and Later are shown as a tree with one node per topic (⋯ menu). On by default.
    var groupsByTopic = UserDefaults.standard.object(forKey: "groupLaterByTopic") as? Bool ?? true {
        didSet { UserDefaults.standard.set(groupsByTopic, forKey: "groupLaterByTopic") }
    }

    /// Topic nodes folded shut (group ids, per section).
    private(set) var collapsedTopics = Set(UserDefaults.standard.stringArray(forKey: "collapsedTopics") ?? [])

    func toggleCollapsed(_ group: TopicGroup) {
        if collapsedTopics.remove(group.id) == nil { collapsedTopics.insert(group.id) }
        UserDefaults.standard.set(Array(collapsedTopics), forKey: "collapsedTopics")
    }

    /// Set briefly after completing a task, to drive the celebration.
    private(set) var celebration = 0

    /// Called when a task's timer starts (the app uses it to collapse to the compact pill).
    @ObservationIgnored var onTaskStarted: (() -> Void)?
    /// Called when the focused task is paused (the app uses it to expand back to the full panel).
    @ObservationIgnored var onTaskPaused: (() -> Void)?

    init(auth: GoogleAuth) {
        api = TasksAPI(auth: auth)
        selectedListID = UserDefaults.standard.string(forKey: "selectedListID")
        if let ref = UserDefaults.standard.dictionary(forKey: "focusRef") as? [String: String] {
            focusListID = ref["list"]
            if let id = ref["task"] {
                focusTask = GTask(id: id, title: ref["title"], notes: nil, status: "needsAction")
            }
        }
    }

    // MARK: - Derived

    var selectedList: TaskList? { lists.first { $0.id == selectedListID } }

    func bucket(of task: GTask) -> Bucket {
        // Subtasks follow their parent.
        if let parentID = task.parent, let parent = tasks.first(where: { $0.id == parentID }), !parent.isCompleted {
            return bucket(of: parent)
        }
        let track = task.track
        return track.isNow || track.isRunning ? .now : .later   // a running task is always active
    }

    /// Whether a task is due today or overdue (shown as a hint; it doesn't move the task).
    func isDue(_ task: GTask) -> Bool {
        guard let due = task.dueDate else { return false }
        return due <= Calendar.current.startOfDay(for: .now)
    }

    /// Later tasks that are due today or overdue.
    var dueInLaterCount: Int {
        tasks.lazy.filter { !$0.isCompleted && $0.parent == nil && $0.track.assignee == nil && self.bucket(of: $0) == .later && self.isDue($0) }.count
    }

    // MARK: - Topics

    /// A task's topic; subtasks without one take their parent's.
    func topic(of task: GTask) -> String? {
        if let own = task.track.topic { return own }
        guard let parentID = task.parent, let parent = tasks.first(where: { $0.id == parentID }) else { return nil }
        return parent.track.topic
    }

    private func updateTopics() {
        var byKey: [String: String] = [:]
        for task in tasks where !task.isCompleted {
            if let topic = task.track.topic, byKey[topic.lowercased()] == nil { byKey[topic.lowercased()] = topic }
        }
        let sorted = byKey.values.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        // Each topic's colour comes from its name; when two names land on the same colour, the
        // later one takes the next free colour, so topics stay distinct while the palette lasts.
        var slots: [String: Int] = [:]
        var taken = Set<Int>()
        for topic in sorted {
            var slot = Theme.topicSlot(topic)
            if taken.count < Theme.topicPalette.count {
                while taken.contains(slot) { slot = (slot + 1) % Theme.topicPalette.count }
            }
            taken.insert(slot)
            slots[topic.lowercased()] = slot
        }
        if sorted != topics { topics = sorted }
        if slots != topicSlots { topicSlots = slots }
    }

    func color(ofTopic topic: String) -> Color {
        Theme.topicPalette[topicSlots[topic.lowercased()] ?? Theme.topicSlot(topic)]
    }

    /// The topic filter in effect: it lapses once no open task has that topic any more.
    var activeTopic: String? {
        guard let filter = topicFilter else { return nil }
        let inUse = tasks.contains { !$0.isCompleted && $0.track.topic?.caseInsensitiveCompare(filter) == .orderedSame }
        return inUse ? filter : nil
    }

    func setTopicFilter(_ topic: String?) { topicFilter = topic }

    private func matches(_ task: GTask, topic filter: String?) -> Bool {
        guard let filter else { return true }
        return topic(of: task)?.caseInsensitiveCompare(filter) == .orderedSame
    }

    /// The name as already spelled on another task ("spotter" → "Spotter"), else as typed.
    private func canonicalTopic(_ name: String?) -> String? {
        guard let name = Topic.normalize(name) else { return nil }
        return topics.first { $0.caseInsensitiveCompare(name) == .orderedSame } ?? name
    }

    /// A section split by topic, in alphabetical order, tasks without a topic last. Nil when the
    /// section is shown as one list: grouping is off, a topic is filtered, or no open task has a
    /// topic at all. Now and Later switch together, so one is never a tree next to a flat other.
    func groups(in section: Bucket) -> [TopicGroup]? {
        guard groupsByTopic, activeTopic == nil, !topics.isEmpty else { return nil }
        var byKey: [String: [TaskRowItem]] = [:]
        var key = ""
        for item in items(in: section) {
            if item.depth == 0 { key = topic(of: item.task)?.lowercased() ?? "" }   // subtasks stay with their parent
            byKey[key, default: []].append(item)
        }
        var groups = topics.compactMap { topic in
            byKey[topic.lowercased()].map { TopicGroup(section: section, topic: topic, items: $0) }
        }
        if let untagged = byKey[""] { groups.append(TopicGroup(section: section, topic: nil, items: untagged)) }
        return groups
    }

    /// Now's open tasks (the main list).
    var openItems: [TaskRowItem] { items(in: .now) }

    /// Open tasks of a section, narrowed to the active topic if there is one.
    func items(in bucket: Bucket) -> [TaskRowItem] {
        let open = tasks.filter { !$0.isCompleted }
        let openIDs = Set(open.map(\.id))
        let filter = activeTopic
        let byPosition: (GTask, GTask) -> Bool = { ($0.position ?? "") < ($1.position ?? "") }
        // A task assigned to someone else leaves Now and Later for the Assigned list.
        let roots = open.filter { ($0.parent == nil || !openIDs.contains($0.parent!)) && self.bucket(of: $0) == bucket
                                  && $0.track.assignee == nil && self.matches($0, topic: filter) }
            .sorted(by: byPosition)
        let children = Dictionary(grouping: open.filter { $0.parent != nil && openIDs.contains($0.parent!) },
                                  by: { $0.parent! })
        return roots.flatMap { root in
            [TaskRowItem(task: root, depth: 0)]
                + (children[root.id] ?? []).sorted(by: byPosition).map { TaskRowItem(task: $0, depth: 1) }
        }
    }

    /// The open tasks assigned to someone else, by person (in name order), each with its
    /// subtasks, narrowed to the active topic if there is one.
    var assignedGroups: [(name: String, items: [TaskRowItem])] {
        let open = tasks.filter { !$0.isCompleted }
        let filter = activeTopic
        let byPosition: (GTask, GTask) -> Bool = { ($0.position ?? "") < ($1.position ?? "") }
        let children = Dictionary(grouping: open.filter { $0.parent != nil }, by: { $0.parent! })
        var byName: [String: (name: String, items: [TaskRowItem])] = [:]
        for root in open.filter({ $0.track.assignee != nil && self.matches($0, topic: filter) }).sorted(by: byPosition) {
            let name = root.track.assigneeName ?? ""
            let own = (children[root.id] ?? []).filter { $0.track.assignee == nil }.sorted(by: byPosition)
            byName[name.lowercased(), default: (name, [])].items += [TaskRowItem(task: root, depth: root.parent == nil ? 0 : 0)]
                + own.map { TaskRowItem(task: $0, depth: 1) }
        }
        return byName.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    var assignedCount: Int { assignedGroups.reduce(0) { $0 + $1.items.count } }

    func count(in bucket: Bucket) -> Int {
        tasks.lazy.filter { !$0.isCompleted && $0.track.assignee == nil && self.bucket(of: $0) == bucket }.count
    }

    /// Open tasks in Now (drives the header stats and the pill).
    var openCount: Int { count(in: .now) }

    var doneTodayCount: Int {
        // Most recent first: stop at the first one done before today.
        completedTasks.prefix { $0.completedDate.map(Calendar.current.isDateInToday) ?? false }.count
    }

    var nextTask: GTask? { items(in: .now).first?.task }

    /// Forgets everything cached for the current account (sign-out, or a different account signing in).
    func reset() {
        lists = []
        tasks = []
        selectedListID = nil
        focusTask = nil
        focusListID = nil
        topicFilter = nil
        errorMessage = nil
        for key in ["selectedListID", "focusRef"] { UserDefaults.standard.removeObject(forKey: key) }
    }

    // MARK: - Loading

    func bootstrap() async {
        await loadLists()
        await refresh()
    }

    func loadLists() async {
        do {
            lists = try await api.lists()
            if selectedListID == nil || !lists.contains(where: { $0.id == selectedListID }) {
                selectList(lists.first?.id, reload: false)
            }
        } catch {
            report(error)
        }
    }

    func selectList(_ id: String?, reload: Bool = true) {
        guard id != selectedListID || !reload else { return }
        selectedListID = id
        UserDefaults.standard.set(id, forKey: "selectedListID")
        tasks = []
        topicFilter = nil
        if reload { Task { await refresh() } }
    }

    /// Reloads the selected list. Returns false only when it failed because the network is down
    /// and `reportingOffline` is off (that error is then kept quiet, so the caller can retry).
    @discardableResult
    func refresh(reportingOffline: Bool = true) async -> Bool {
        guard let listID = selectedListID else { return true }
        isLoading = true
        defer { isLoading = false }
        do {
            var stamp = localEdits
            var fetched = try await api.tasks(in: listID)
            // Something was changed here while the list was on its way: read it once more
            // rather than bring back the older picture.
            if stamp != localEdits, listID == selectedListID {
                stamp = localEdits
                fetched = try await api.tasks(in: listID)
            }
            guard listID == selectedListID else { return true }
            // Still changing: keep what is shown, the next poll catches up.
            guard stamp == localEdits else { return true }
            tasks = fetched
            await syncFocus()
        } catch {
            if !reportingOffline, Self.isOffline(error) { return false }
            report(error)
        }
        return true
    }

    /// After the Mac wakes, the network often takes a few seconds to come back: retry quietly
    /// for a little while instead of flashing an "offline" error.
    func refreshAfterWake() async {
        for delay in [2, 5, 10, 20] {
            try? await Task.sleep(for: .seconds(delay))
            if Task.isCancelled { return }
            if await refresh(reportingOffline: false) { return }
        }
        await refresh()
    }

    private static func isOffline(_ error: Error) -> Bool {
        guard let code = (error as? URLError)?.code else { return false }
        return [.notConnectedToInternet, .networkConnectionLost, .timedOut,
                .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed].contains(code)
    }

    /// Keeps the focus card in sync with the server, adopting a task started elsewhere.
    private func syncFocus() async {
        if let focusTask, let focusListID {
            if focusListID == selectedListID {
                if let fresh = tasks.first(where: { $0.id == focusTask.id }), !fresh.isCompleted, fresh.track.isRunning {
                    self.focusTask = fresh
                } else {
                    setFocus(nil, listID: nil)
                }
            } else if let fresh = try? await api.task(focusTask.id, in: focusListID), !fresh.isCompleted, fresh.track.isRunning {
                self.focusTask = fresh
            } else {
                setFocus(nil, listID: nil)
            }
        }
        if focusTask?.track.isRunning != true,
           let running = tasks.filter({ !$0.isCompleted && $0.track.isRunning })
               .max(by: { ($0.track.runningSince ?? .distantPast) < ($1.track.runningSince ?? .distantPast) }) {
            setFocus(running, listID: selectedListID)
        }
    }

    private func setFocus(_ task: GTask?, listID: String?) {
        focusTask = task
        focusListID = task == nil ? nil : listID
        if let task, let listID {
            UserDefaults.standard.set(["list": listID, "task": task.id, "title": task.displayTitle], forKey: "focusRef")
        } else {
            UserDefaults.standard.removeObject(forKey: "focusRef")
        }
    }

    func dismissFocus() {
        guard let task = focusTask, !task.track.isRunning else { return }
        setFocus(nil, listID: nil)
    }

    // MARK: - Mutations

    /// A task added while a topic is filtered takes that topic, unless another one is given.
    /// `isNow` puts it in Now rather than Later; `assignee` ("Ana Silva <ana@acme.com>") in Assigned.
    func addTask(title: String, estimate: TimeInterval?, due: Date?, topic: String? = nil,
                 isNow: Bool = false, assignee: String? = nil) async {
        guard let listID = selectedListID else { return }
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        Analytics.track("task_added", ["column": .word(assignee != nil ? "assigned" : isNow ? "now" : "later"),
                                       "has_estimate": .flag(estimate != nil), "has_due": .flag(due != nil)])
        var fields: [String: Any] = ["title": title]
        let assignee = assignee?.trimmingCharacters(in: .whitespacesAndNewlines)
        let notes = NotesCodec.compose(body: "", track: TrackInfo(estimate: estimate, isNow: isNow,
                                                                 topic: canonicalTopic(topic) ?? activeTopic,
                                                                 assignee: assignee?.isEmpty == false ? assignee : nil))
        if !notes.isEmpty { fields["notes"] = notes }
        if let due { fields["due"] = DueDate.string(from: due) }
        do {
            let created = try await api.insert(in: listID, fields: fields)
            localEdits += 1
            if listID == selectedListID, !tasks.contains(where: { $0.id == created.id }) { tasks.append(created) }
        } catch {
            report(error)
        }
    }

    func start(_ task: GTask) async {
        Analytics.track("task_started")
        let listID = listID(for: task)
        if let current = focusTask, current.id != task.id, current.track.isRunning, let currentList = focusListID {
            await setTrack(current.track.paused(), on: current, listID: currentList)
        }
        var track = task.track
        guard !track.isRunning else { return }
        track.runningSince = .now
        track.isNow = true      // starting work makes the task active
        setFocus(task, listID: listID)
        onTaskStarted?()
        await setTrack(track, on: task, listID: listID)
    }

    func pause(_ task: GTask) async {
        guard task.track.isRunning else { return }
        let listID = listID(for: task)
        if focusTask?.id == task.id {
            setFocus(nil, listID: nil)
            onTaskPaused?()
        }
        await setTrack(task.track.paused(), on: task, listID: listID)
    }

    func toggleRunning(_ task: GTask) async {
        if task.track.isRunning { await pause(task) } else { await start(task) }
    }

    func complete(_ task: GTask) async {
        Analytics.track("task_completed", ["had_estimate": .flag(task.track.estimate != nil), "was_tracked": .flag(task.track.spent > 0)])
        let listID = listID(for: task)
        var track = task.track.paused()
        track.isNow = false     // done: no longer active
        var fields: [String: Any] = ["status": "completed"]
        if task.track.isRunning || task.track.isNow {
            fields["notes"] = NotesCodec.compose(body: task.noteBody, track: track)
        }
        if focusTask?.id == task.id { setFocus(nil, listID: nil) }
        celebration += 1
        let wasNow = bucket(of: task) == .now
        await mutate(task, listID: listID, fields: fields) {
            $0.status = "completed"
            $0.completed = ISO8601.format(.now)
            if let notes = fields["notes"] as? String { $0.notes = notes }
        }
        if self.task(withID: task.id)?.isCompleted == true { onTaskClosed?(task.id) }
        // Open subtasks of a Now task were active through their parent: keep them in Now.
        if wasNow {
            for child in tasks where child.parent == task.id && !child.isCompleted && !child.track.isNow {
                await setNow(true, for: child)
            }
        }
    }

    func reopen(_ task: GTask) async {
        await mutate(task, listID: listID(for: task), fields: ["status": "needsAction", "completed": NSNull()]) {
            $0.status = "needsAction"
            $0.completed = nil
        }
    }

    func setEstimate(_ estimate: TimeInterval?, for task: GTask) async {
        var track = task.track
        track.estimate = estimate
        await setTrack(track, on: task, listID: listID(for: task))
    }

    func resetTime(for task: GTask) async {
        var track = task.track
        track.spent = 0
        if track.isRunning { track.runningSince = .now }
        await setTrack(track, on: task, listID: listID(for: task))
    }

    func setDue(_ date: Date?, for task: GTask) async {
        let value: Any = date.map(DueDate.string(from:)) ?? NSNull()
        await mutate(task, listID: listID(for: task), fields: ["due": value]) {
            $0.due = date.map(DueDate.string(from:))
        }
    }

    /// One-click switch between Now and Later (the due date is left alone).
    func toggleBucket(_ task: GTask) async {
        await setNow(bucket(of: task) != .now, for: task)
    }

    func setNow(_ isNow: Bool, for task: GTask) async {
        var track = (tasks.first { $0.id == task.id } ?? task).track
        guard track.isNow != isNow else { return }
        track.isNow = isNow
        await setTrack(track, on: tasks.first { $0.id == task.id } ?? task, listID: listID(for: task))
    }

    /// Renames the task; a `#topic` typed in the new title sets the topic instead of staying in it.
    func rename(_ task: GTask, to title: String) async {
        let parsed = Topic.extract(from: title.trimmingCharacters(in: .whitespacesAndNewlines))
        let title = parsed.title
        if !title.isEmpty, title != task.title {
            await mutate(task, listID: listID(for: task), fields: ["title": title]) { $0.title = title }
        }
        if let topic = parsed.topic { await setTopic(topic, for: task) }
    }

    /// Sets the task's topic (nil = none).
    func setTopic(_ topic: String?, for task: GTask) async {
        let current = tasks.first { $0.id == task.id } ?? task
        var track = current.track
        let topic = canonicalTopic(topic)
        guard track.topic != topic else { return }
        track.topic = topic
        await setTrack(track, on: current, listID: listID(for: task))
    }

    /// Marks the task as assigned to someone ("Ana Silva <ana.silva@acme.com>", or a name), or
    /// to nobody (nil). A label of Voilà's own: Google Tasks can't hand a task to another person.
    func setAssignee(_ assignee: String?, for task: GTask) async {
        let current = tasks.first { $0.id == task.id } ?? task
        var track = current.track
        let assignee = assignee?.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = (assignee?.isEmpty ?? true) ? nil : assignee
        guard track.assignee != value else { return }
        track.assignee = value
        await setTrack(track, on: current, listID: listID(for: task))
    }

    /// Replaces the task's note (the text above Voilà's own lines).
    func setNote(_ body: String, for task: GTask) async {
        let current = tasks.first { $0.id == task.id } ?? task
        guard current.noteBody != body else { return }
        let notes = NotesCodec.compose(body: body, track: current.track)
        await mutate(current, listID: listID(for: task), fields: ["notes": notes]) { $0.notes = notes }
    }

    /// The people open tasks are assigned to, by name, each once.
    var assignees: [String] {
        var seen = Set<String>()
        return tasks.filter { !$0.isCompleted }.compactMap { $0.track.assignee }
            .filter { seen.insert(($0.split(separator: "<").first.map(String.init) ?? $0).trimmingCharacters(in: .whitespaces).lowercased()).inserted }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    // MARK: - Reordering

    func task(withID id: String) -> GTask? { tasks.first { $0.id == id } }

    /// Open siblings in display order; top-level ones are limited to one section (Now or Later)
    /// and to the active topic, so moves go by what is on screen.
    private func openSiblings(parent: String?, in section: Bucket) -> [GTask] {
        let filter = activeTopic
        // As `items(in:)` lists them: assigned tasks have their own list.
        return tasks.filter { !$0.isCompleted && $0.parent == parent
                              && (parent != nil || ($0.track.assignee == nil && bucket(of: $0) == section && matches($0, topic: filter))) }
            .sorted { ($0.position ?? "") < ($1.position ?? "") }
    }

    /// Drag & drop: place `task` just before `target` (taking the target's parent). Dropping into the
    /// other section also moves it between Now and Later.
    func move(_ task: GTask, before target: GTask) async {
        guard task.id != target.id else { return }
        let section = bucket(of: target)
        // In the topic tree, dropping a task into another topic's node gives it that topic.
        if target.parent == nil, groups(in: section) != nil,
           topic(of: task)?.lowercased() != topic(of: target)?.lowercased() {
            await setTopic(topic(of: target), for: task)
        }
        if target.parent == nil, bucket(of: task) != section {
            await setNow(section == .now, for: task)
        }
        await move(task, parent: target.parent, beforeID: target.id, section: section)
    }

    /// Drop on a topic's node: the task joins that topic (nil = none), in the node's section.
    func move(_ task: GTask, to group: TopicGroup) async {
        if bucket(of: task) != group.section { await setNow(group.section == .now, for: task) }
        await setTopic(group.topic, for: task)
    }

    /// Drop below the last task of a section: move to its end (switching Now/Later if needed).
    func move(_ task: GTask, toEndOf section: Bucket) async {
        if bucket(of: task) != section || task.parent != nil {
            await setNow(section == .now, for: task)
        }
        await move(task, parent: nil, beforeID: nil, section: section)
    }

    func moveUp(_ task: GTask) async {
        let siblings = openSiblings(parent: task.parent, in: bucket(of: task))
        guard let i = siblings.firstIndex(where: { $0.id == task.id }), i > 0 else { return }
        await move(task, parent: task.parent, beforeID: siblings[i - 1].id, section: bucket(of: task))
    }

    func moveDown(_ task: GTask) async {
        let siblings = openSiblings(parent: task.parent, in: bucket(of: task))
        guard let i = siblings.firstIndex(where: { $0.id == task.id }), i < siblings.count - 1 else { return }
        await move(task, parent: task.parent, beforeID: i + 2 < siblings.count ? siblings[i + 2].id : nil,
                   section: bucket(of: task))
    }

    func moveToTop(_ task: GTask) async {
        await move(task, parent: task.parent,
                   beforeID: openSiblings(parent: task.parent, in: bucket(of: task)).first?.id, section: bucket(of: task))
    }

    func canMove(_ task: GTask, up: Bool) -> Bool {
        let siblings = openSiblings(parent: task.parent, in: bucket(of: task))
        guard let i = siblings.firstIndex(where: { $0.id == task.id }) else { return false }
        return up ? i > 0 : i < siblings.count - 1
    }

    /// Reorders locally right away, then asks Google to move the task after the preceding sibling.
    private func move(_ task: GTask, parent: String?, beforeID: String?, section: Bucket) async {
        guard let listID = selectedListID, parent != task.id else { return }
        if parent != nil, tasks.contains(where: { $0.parent == task.id && !$0.isCompleted }) {
            errorMessage = "A task with subtasks can't become a subtask."
            return
        }
        var siblings = openSiblings(parent: parent, in: section).filter { $0.id != task.id }
        let index = beforeID.flatMap { id in siblings.firstIndex { $0.id == id } } ?? siblings.count
        let previous = index > 0 ? siblings[index - 1].id : nil

        var moved = tasks.first { $0.id == task.id } ?? task
        moved.parent = parent
        siblings.insert(moved, at: index)
        for (i, sibling) in siblings.enumerated() {
            var updated = sibling
            updated.position = String(format: "%020d", i)
            apply(updated)
        }

        do {
            apply(try await api.move(task.id, in: listID, parent: parent, previous: previous))
        } catch {
            report(error)
        }
        await refresh()
    }

    func delete(_ task: GTask) async {
        let listID = listID(for: task)
        if focusTask?.id == task.id { setFocus(nil, listID: nil) }
        localEdits += 1
        tasks.removeAll { $0.id == task.id }
        do {
            try await api.delete(task.id, in: listID)
            onTaskClosed?(task.id)
        } catch {
            // Only this task comes back: what else changed meanwhile stays.
            localEdits += 1
            if !tasks.contains(where: { $0.id == task.id }) { tasks.append(task) }
            report(error)
            await refresh()
        }
    }

    #if DEBUG
    /// Sample data for UI checks without a Google account (`VOILA_DEMO=1`, debug builds only).
    func loadDemo() {
        let now = Date()
        func notes(_ t: TrackInfo) -> String { NotesCodec.compose(body: "", track: t) }
        lists = [TaskList(id: "demo", title: "My Tasks"), TaskList(id: "work", title: "Work")]
        selectedListID = "demo"
        tasks = [
            GTask(id: "1", title: "Write Q4 product strategy memo",
                  notes: notes(TrackInfo(spent: 1500, estimate: 3600, runningSince: now.addingTimeInterval(-642), isNow: true, topic: "Spotter")),
                  status: "needsAction", due: DueDate.string(from: now), position: "1"),
            GTask(id: "2", title: "Review design mocks for onboarding", notes: notes(TrackInfo(spent: 2400, estimate: 1800, isNow: true, topic: "AgentSpot")),
                  status: "needsAction", due: DueDate.string(from: now.addingTimeInterval(86400 * 3)), position: "2"),
            GTask(id: "2a", title: "Leave feedback in Figma", notes: nil, status: "needsAction", parent: "2", position: "1"),
            GTask(id: "3", title: "Prep customer demo", notes: "Use the retail dataset\n\n" + notes(TrackInfo(estimate: 2700, topic: "Customer")),
                  status: "needsAction", due: DueDate.string(from: now.addingTimeInterval(86400)), position: "3"),
            GTask(id: "4", title: "Book flights to NYC", notes: nil, status: "needsAction",
                  due: DueDate.string(from: now.addingTimeInterval(-86400)), position: "4"),
            GTask(id: "7", title: "Benchmark vector index options", notes: notes(TrackInfo(topic: "AgentDB", assignee: "Arjun Patel <arjun.patel@acme.com>")),
                  status: "needsAction", position: "7"),
            GTask(id: "8", title: "Draft eval plan for follow-up questions", notes: notes(TrackInfo(estimate: 1800, topic: "Spotter")),
                  status: "needsAction", position: "8"),
            GTask(id: "5", title: "Reply to Sarah about roadmap", notes: notes(TrackInfo(spent: 600)), status: "completed",
                  completed: ISO8601.format(now.addingTimeInterval(-3600)), position: "5"),
            GTask(id: "6", title: "Expense report", notes: nil, status: "completed",
                  completed: ISO8601.format(now.addingTimeInterval(-7200)), position: "6"),
        ]
        focusTask = tasks[0]
        focusListID = "demo"
        // VOILA_DEMO_TOPIC=Spotter starts with that topic filtered.
        topicFilter = ProcessInfo.processInfo.environment["VOILA_DEMO_TOPIC"]
    }
    #endif

    // MARK: - Helpers

    private func listID(for task: GTask) -> String {
        if task.id == focusTask?.id, let focusListID { return focusListID }
        return selectedListID ?? ""
    }

    private func setTrack(_ track: TrackInfo, on task: GTask, listID: String) async {
        let notes = NotesCodec.compose(body: task.noteBody, track: track)
        await mutate(task, listID: listID, fields: ["notes": notes]) { $0.notes = notes }
    }

    /// Optimistically applies `change` locally, PATCHes the server, then adopts the server's copy.
    private func mutate(_ task: GTask, listID: String, fields: [String: Any], change: (inout GTask) -> Void) async {
        let before = tasks.first { $0.id == task.id } ?? task
        var local = before
        change(&local)
        localEdits += 1
        apply(local)
        do {
            let server = try await api.patch(task.id, in: listID, fields: fields)
            localEdits += 1
            apply(server)
        } catch {
            // Not saved: show the task as it was, even if the list can't be read again (offline).
            localEdits += 1
            apply(before)
            report(error)
            await refresh()
        }
    }

    private func apply(_ task: GTask) {
        if let i = tasks.firstIndex(where: { $0.id == task.id }) { tasks[i] = task }
        if focusTask?.id == task.id { focusTask = task }
    }

    private func report(_ error: Error) {
        if error is CancellationError { return }
        if (error as? URLError)?.code == .cancelled { return }
        errorMessage = error.localizedDescription
    }
}
