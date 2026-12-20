import SwiftUI

/// The task editor, opened by clicking a task's card: every setting of the task on one sheet,
/// one line each (list, due date, estimate, topic, assignee, notes). A choice applies at once
/// and the editor stays open, so several can be set in one go; Done, Return in the title or a
/// click outside closes it.
struct TaskQuickEdit: View {
    @Environment(AppModel.self) private var model
    var task: GTask
    var dismiss: () -> Void

    @State private var title = ""
    @State private var note = ""
    @State private var custom = ""
    @State private var customInvalid = false
    @State private var newTopic = ""
    @State private var newAssignee = ""
    @State private var pickedDate = Date()
    @FocusState private var titleFocused: Bool
    /// Set by Delete and Mark as Done, which deal with the pending edits themselves.
    @State private var isFinished = false

    private var store: TaskStore { model.store }
    /// The freshest copy of the task (it changes as the editor sets things).
    private var liveTask: GTask { store.task(withID: task.id) ?? task }
    private var track: TrackInfo { liveTask.track }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TextField("Task title", text: $title, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.voila(15, .semibold))
                .lineLimit(1...3)
                .focused($titleFocused)
                .onSubmit { close() }
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 12)

            Rectangle().fill(Theme.cardStroke).frame(height: 1)

            VStack(alignment: .leading, spacing: 12) {
                if task.parent == nil {   // subtasks follow their parent's list and day
                    if track.assignee == nil { row("List", "tray") { listPicker } }
                    row("Due", "calendar") { dueControls }
                }
                row("Estimate", "timer") { estimateControls }
                if model.canScheduleTasks, !liveTask.isCompleted { row("Calendar", "calendar.badge.clock") { calendarControls } }
                row("Topic", "tag") { topicControls }
                row("Assigned to", "person") { assigneeControls }
                row("Notes", "text.alignleft") { notesField }
            }
            .padding(16)

            Rectangle().fill(Theme.cardStroke).frame(height: 1)
            footer
        }
        .frame(width: 470)
        .background(Theme.background.padding(-80))
        .onAppear {
            title = task.title ?? ""
            note = liveTask.noteBody
            pickedDate = liveTask.dueDate ?? .now
        }
        .onDisappear { if !isFinished { saveTitle(); saveNote() } }
    }

    // MARK: - Layout

    /// One setting: its name on the left, its controls on the right.
    private func row(_ name: String, _ symbol: String, @ViewBuilder content: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Label(name, systemImage: symbol)
                .font(.voila(11.5, .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 96, alignment: .leading)
            VStack(alignment: .leading, spacing: 6) { content() }
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// A one-click choice; the current one is filled.
    private func chip(_ text: String, selected: Bool, color: Color? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(text)
                .font(.voila(11.5, .semibold))
                .lineLimit(1)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .foregroundStyle(selected ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                .background(selected ? (color.map { AnyShapeStyle($0) } ?? AnyShapeStyle(Theme.accent)) : AnyShapeStyle(Theme.cardStroke), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
    }

    private func field(_ prompt: String, text: Binding<String>, invalid: Bool = false, onSubmit: @escaping () -> Void) -> some View {
        TextField(prompt, text: text)
            .textFieldStyle(.plain)
            .font(.voila(12))
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(Theme.overdue.opacity(invalid ? 0.8 : 0), lineWidth: 1))
            .onSubmit(onSubmit)
    }

    // MARK: - Calendar

    /// The slot held for the task, or the next free ones to pick from.
    @ViewBuilder private var calendarControls: some View {
        let length = model.blockLength(for: liveTask)
        if let block = model.calendar.block(forTask: task.id) {
            HStack(spacing: 8) {
                Text("\(AppModel.slotLabel(block.start)) – \(block.end.formatted(date: .omitted, time: .shortened))")
                    .font(.voila(12, .semibold))
                Button("Remove") { model.unschedule(taskID: task.id) }
                    .buttonStyle(.plain).pointerStyle(.link).font(.voila(11.5)).foregroundStyle(Theme.tintText)
            }
            Text("A block on your calendar holds this time. Nobody is invited.")
                .font(.voila(11)).foregroundStyle(.secondary)
        } else {
            let slots = model.calendar.freeSlots(of: length)
            if slots.isEmpty {
                Text("No free slot of \(DurationFormat.short(length)) in the coming days.")
                    .font(.voila(11.5)).foregroundStyle(.secondary)
            } else {
                FlowLayout(spacing: 6) {
                    ForEach(slots, id: \.start) { slot in
                        chip(AppModel.slotLabel(slot.start), selected: false) { model.schedule(taskID: task.id, at: slot.start) }
                    }
                }
                Text("Holds \(DurationFormat.short(length)) on your calendar. You can also drag the task onto a free stretch of the day.")
                    .font(.voila(11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - List

    private var listPicker: some View {
        let isNow = store.bucket(of: liveTask) == .now
        return HStack(spacing: 6) {
            chip("☀︎ Now", selected: isNow) { let target = liveTask; Task { await store.setNow(true, for: target) } }
            chip("☾ Later", selected: !isNow) { let target = liveTask; Task { await store.setNow(false, for: target) } }
        }
    }

    // MARK: - Due

    private var dueControls: some View {
        let due = liveTask.dueDate
        let cal = Calendar.current
        let today = cal.startOfDay(for: .now)
        func day(_ n: Int) -> Date { cal.date(byAdding: .day, value: n, to: today)! }
        let options: [(String, Date)] = [("Today", today), ("Tomorrow", day(1))]
            + (2...4).map { (day($0).formatted(.dateTime.weekday(.abbreviated)), day($0)) }
            + [("Next week", day(7))]
        return Group {
            FlowLayout(spacing: 6) {
                ForEach(options, id: \.0) { option in
                    chip(option.0, selected: due.map { cal.isDate($0, inSameDayAs: option.1) } ?? false) { setDay(option.1) }
                }
                chip("None", selected: due == nil) { setDay(nil) }
            }
            HStack(spacing: 6) {
                Text("Other date").font(.voila(11.5)).foregroundStyle(.secondary)
                // Set through the binding, not an onChange: only a date you pick changes the task
                // (opening the editor, or a chip setting the same day, must not).
                DatePicker("", selection: Binding(get: { pickedDate }, set: { picked in
                    let day = cal.startOfDay(for: picked)
                    pickedDate = day
                    if due.map({ !cal.isDate($0, inSameDayAs: day) }) ?? true { setDay(day) }
                }), displayedComponents: .date)
                    .datePickerStyle(.compact)
                    .labelsHidden()
                if let due {
                    let label = DueDate.label(for: due)
                    Text(label.text).font(.voila(11.5, .semibold)).foregroundStyle(label.urgency.tint)
                }
            }
        }
    }

    private func setDay(_ date: Date?) {
        let target = liveTask
        if let date { pickedDate = date }
        Task { await store.setDue(date, for: target) }
    }

    // MARK: - Estimate

    private var estimateControls: some View {
        let current = track.estimate
        let isPreset = current.map { value in EstimateOption.all.contains { abs($0 - value) < 1 } } ?? false
        return Group {
            FlowLayout(spacing: 6) {
                ForEach(EstimateOption.all, id: \.self) { seconds in
                    chip(DurationFormat.short(seconds).replacingOccurrences(of: " ", with: ""),
                         selected: current.map { abs($0 - seconds) < 1 } ?? false) { setEstimate(seconds) }
                }
                chip("None", selected: current == nil) { setEstimate(nil) }
            }
            HStack(spacing: 6) {
                field("Other: 1h20, 50…", text: $custom, invalid: customInvalid) {
                    if let seconds = DurationFormat.parse(custom), seconds > 0 { setEstimate(seconds); custom = "" }
                    else { customInvalid = true }
                }
                .frame(width: 130)
                .onChange(of: custom) { customInvalid = false }
                if let current, !isPreset {
                    Text(DurationFormat.short(current)).font(.voila(11.5, .semibold)).foregroundStyle(Theme.accent)
                }
                Spacer(minLength: 0)
                let spent = track.elapsed()
                if spent >= 1 {
                    Text("Tracked \(DurationFormat.short(spent))").font(.voila(11)).foregroundStyle(.secondary)
                    Button("Reset") { let target = liveTask; Task { await store.resetTime(for: target) } }
                        .buttonStyle(.plain).font(.voila(11, .medium)).foregroundStyle(.secondary).pointerStyle(.link)
                        .help("Set the tracked time back to zero")
                }
            }
        }
    }

    private func setEstimate(_ seconds: TimeInterval?) {
        let target = liveTask
        Task { await store.setEstimate(seconds, for: target) }
    }

    // MARK: - Topic

    private var topicControls: some View {
        let current = track.topic
        return Group {
            FlowLayout(spacing: 6) {
                ForEach(store.topics, id: \.self) { topic in
                    chip(topic, selected: current == topic, color: store.color(ofTopic: topic)) { setTopic(current == topic ? nil : topic) }
                }
                // A topic no other open task has yet.
                if let current, !store.topics.contains(current) { chip(current, selected: true) { setTopic(nil) } }
                chip("None", selected: current == nil) { setTopic(nil) }
            }
            field("New topic…", text: $newTopic) {
                if Topic.normalize(newTopic) != nil { setTopic(newTopic); newTopic = "" }
            }
            .frame(width: 180)
        }
    }

    private func setTopic(_ topic: String?) {
        let target = liveTask
        Task { await store.setTopic(topic, for: target) }
    }

    // MARK: - Assignee

    /// Type a name to pick a colleague from the directory, or press Return to keep it as typed.
    /// A label of your own: the person is not told.
    @ViewBuilder private var assigneeControls: some View {
        if let name = track.assigneeName {
            HStack(spacing: 7) {
                Avatar(name: name, photo: model.directory.photo(for: track.assigneeEmail), size: 22)
                VStack(alignment: .leading, spacing: 0) {
                    Text(name).font(.voila(12, .semibold))
                    if let title = model.directory.title(for: track.assigneeEmail) {
                        Text(title).font(.voila(10.5)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                Button("Remove") { setAssignee(nil) }
                    .buttonStyle(.plain).font(.voila(11, .medium)).foregroundStyle(.secondary).pointerStyle(.link)
                    .help("Assign to nobody")
            }
        } else {
            let matches = model.directory.people(matching: newAssignee, limit: 4)
            field("Me. Type a colleague's name…", text: $newAssignee) {
                if let first = matches.first { setAssignee("\(first.name) <\(first.email)>") }
                else if !newAssignee.trimmingCharacters(in: .whitespaces).isEmpty { setAssignee(newAssignee) }
            }
            ForEach(matches, id: \.email) { person in
                Button { setAssignee("\(person.name) <\(person.email)>") } label: {
                    HStack(spacing: 7) {
                        Avatar(name: person.name, photo: model.directory.photo(for: person.email), size: 20)
                        Text(person.name).font(.voila(12))
                        if let title = person.title {
                            Text(title).font(.voila(10.5)).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointerStyle(.link)
            }
        }
    }

    private func setAssignee(_ assignee: String?) {
        let target = liveTask
        newAssignee = ""
        Task { await store.setAssignee(assignee, for: target) }
    }

    // MARK: - Notes

    private var notesField: some View {
        TextField("Add a note…", text: $note, axis: .vertical)
            .textFieldStyle(.plain)
            .font(.voila(12))
            .lineLimit(2...6)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 10) {
            Button(role: .destructive) {
                let target = liveTask
                isFinished = true   // nothing to save onto a task that is going away
                dismiss()
                Task { await store.delete(target) }
            } label: { Label("Delete", systemImage: "trash") }
                .buttonStyle(.plain).font(.voila(12)).foregroundStyle(Theme.overdueText).pointerStyle(.link)
            Spacer()
            Button {
                // One after the other: completing rewrites the notes, so it must see the saved ones.
                let target = liveTask
                let newTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
                let newNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
                let store = store
                isFinished = true
                dismiss()
                Task {
                    if !newTitle.isEmpty, newTitle != (target.title ?? "") { await store.rename(target, to: newTitle) }
                    if newNote != target.noteBody { await store.setNote(newNote, for: store.task(withID: target.id) ?? target) }
                    await store.complete(store.task(withID: target.id) ?? target)
                }
            } label: { Label("Mark as Done", systemImage: "checkmark") }
                .controlSize(.regular)
            Button("Done") { close() }
                .keyboardShortcut(.defaultAction)
                .controlSize(.regular)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func close() {
        saveTitle(); saveNote()
        dismiss()
    }

    private func saveTitle() {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != (liveTask.title ?? "") else { return }
        let target = liveTask
        Task { await store.rename(target, to: trimmed) }
    }

    private func saveNote() {
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != liveTask.noteBody else { return }
        let target = liveTask
        Task { await store.setNote(trimmed, for: target) }
    }
}

/// Lays its children out in rows, wrapping to the next row when one is full.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(subviews, width: proposal.width ?? .infinity)
        return CGSize(width: proposal.width ?? rows.width, height: rows.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = arrange(subviews, width: bounds.width)
        for (index, point) in rows.points.enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y), proposal: .unspecified)
        }
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (points: [CGPoint], width: CGFloat, height: CGFloat) {
        var points: [CGPoint] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            points.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return (points, widest, y + rowHeight)
    }
}
