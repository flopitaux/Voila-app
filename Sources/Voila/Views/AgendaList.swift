import SwiftUI

/// The list of things to raise with one person: tick what was discussed, add a line, and see
/// the tasks you assigned to them. Shown on their profile and on the card of a 1:1 with them.
struct AgendaList: View {
    var email: String
    var soft: Color = Theme.soft

    @State private var draft = ""
    @State private var hovered: UUID?
    private var agenda: AgendaStore { .shared }

    var body: some View {
        let items = agenda.items(for: email)
        let assigned = AppModel.shared.store.tasks.filter { !$0.isCompleted && $0.track.assigneeEmail == email.lowercased() }
        VStack(alignment: .leading, spacing: 7) {
            ForEach(items) { item in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Button { agenda.toggle(item, for: email) } label: {
                        Image(systemName: item.isDone ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(item.isDone ? Theme.done : soft)
                    }
                    .buttonStyle(.plain).pointerStyle(.link)
                    .help(item.isDone ? "Mark as still to raise" : "Mark as raised")
                    Text(item.text)
                        .strikethrough(item.isDone)
                        .foregroundStyle(item.isDone ? AnyShapeStyle(soft) : AnyShapeStyle(.primary))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button { agenda.remove(item, for: email) } label: {
                        Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(soft)
                    }
                    .buttonStyle(.plain).pointerStyle(.link)
                    .opacity(hovered == item.id ? 1 : 0)
                    .help("Remove")
                }
                .contentShape(Rectangle())
                .onHover { hovered = $0 ? item.id : (hovered == item.id ? nil : hovered) }
            }
            // What you are waiting on from them.
            ForEach(assigned) { task in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "person.crop.circle.badge.clock").foregroundStyle(Theme.tintText)
                    Text(task.displayTitle).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Text("assigned").font(.voila(11)).foregroundStyle(soft)
                }
                .help("A task you assigned to them")
            }
            HStack(spacing: 8) {
                Image(systemName: "plus").font(.system(size: 10, weight: .bold)).foregroundStyle(soft).frame(width: 15)
                TextField("Add something to raise", text: $draft)
                    .textFieldStyle(.plain)
                    .onSubmit {
                        agenda.add(draft, for: email)
                        draft = ""
                    }
                if items.contains(where: \.isDone) {
                    Button("Clear raised") { agenda.clearDone(for: email) }
                        .buttonStyle(.plain).pointerStyle(.link).font(.voila(11)).foregroundStyle(soft)
                }
            }
            .padding(.top, items.isEmpty && assigned.isEmpty ? 0 : 2)
        }
    }
}
