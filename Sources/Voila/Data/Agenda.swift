import Foundation
import Observation

/// What you want to raise with each person at your next 1:1: a short list per person, kept on
/// this Mac only. Nobody else sees it.
@Observable @MainActor
final class AgendaStore {
    static let shared = AgendaStore()

    struct Item: Codable, Identifiable, Equatable {
        var id = UUID()
        var text: String
        var isDone = false
        var added = Date()
    }

    /// Whether the agenda shows on profiles and 1:1 cards (Settings ▸ Meetings).
    private(set) var isOn = UserDefaults.standard.object(forKey: "oneOnOneAgenda") as? Bool ?? true
    /// By email address, lowercased.
    private(set) var lists: [String: [Item]] = [:]

    private static let key = "oneOnOneAgendaItems"

    #if DEBUG
    private static let isDemo = ProcessInfo.processInfo.environment["VOILA_DEMO"] == "1"
    #else
    private static let isDemo = false
    #endif

    private init() {
        if Self.isDemo {
            lists = ["sarah.lin@acme.com": [Item(text: "Headcount for the analytics launch"),
                                            Item(text: "Feedback on the Q4 memo"),
                                            Item(text: "Offsite dates", isDone: true)]]
        } else if let data = UserDefaults.standard.data(forKey: Self.key),
                  let saved = try? JSONDecoder().decode([String: [Item]].self, from: data) {
            lists = saved
        }
    }

    func setOn(_ on: Bool) {
        isOn = on
        UserDefaults.standard.set(on, forKey: "oneOnOneAgenda")
    }

    func items(for email: String) -> [Item] { lists[email.lowercased()] ?? [] }
    /// How many are still to raise.
    func openCount(for email: String) -> Int { items(for: email).filter { !$0.isDone }.count }

    func add(_ text: String, for email: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        lists[email.lowercased(), default: []].append(Item(text: text))
        save()
    }

    func toggle(_ item: Item, for email: String) {
        guard let index = lists[email.lowercased()]?.firstIndex(where: { $0.id == item.id }) else { return }
        lists[email.lowercased()]?[index].isDone.toggle()
        save()
    }

    func remove(_ item: Item, for email: String) {
        lists[email.lowercased()]?.removeAll { $0.id == item.id }
        save()
    }

    /// Drops what was raised.
    func clearDone(for email: String) {
        lists[email.lowercased()]?.removeAll(where: \.isDone)
        save()
    }

    private func save() {
        guard !Self.isDemo else { return }
        lists = lists.filter { !$0.value.isEmpty }
        if let data = try? JSONEncoder().encode(lists) { UserDefaults.standard.set(data, forKey: Self.key) }
    }
}
