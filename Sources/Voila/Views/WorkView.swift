import AppKit
import SwiftUI

/// The Day, Tasks and Insights window: the day to plan (`DayPlanView`), the tasks side by side
/// (`TasksBoard`) or where the time went (`InsightsView`), one at a time, picked with the
/// toggle in the middle of the title bar.
struct WorkView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            switch model.workTab {
            case .day: DayPlanView()
            case .tasks: TasksBoard()
            case .insights:
                // Read again every time the tab is opened.
                ScrollView { InsightsView().frame(maxWidth: .infinity) }
                    .defaultScrollAnchor(.top)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.background)
    }
}

/// The same views as part of the panel's window: the toggle and a close button on top, where
/// the separate window has its title bar.
struct WorkDrawer: View {
    @Environment(AppModel.self) private var model
    var side: DrawerSide
    var isDocked: Bool

    var body: some View {
        let shape = side.shape(isDocked: isDocked)
        VStack(spacing: 0) {
            ZStack {
                if model.workTabs.count > 1 {
                    WorkTabPicker()
                } else {
                    Text("Your Day").font(.voila(14, .semibold))
                }
                HStack {
                    Spacer()
                    Button { model.closeWorkDrawer() } label: {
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
            .padding(.horizontal, 12)
            .frame(height: 52)
            .background(WindowDragArea())
            Rectangle().fill(Theme.cardStroke).frame(height: 1)
            WorkView()
        }
        .background(Theme.background, in: shape)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Theme.panelStroke, lineWidth: 1))
    }
}

/// Day | Tasks | Insights. With only the Day tab (calendar-only mode, no calendar) there is
/// nothing to switch to, so no toggle.
struct WorkTabPicker: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.workTabs.count > 1 {
            Picker("", selection: Binding(get: { model.workTab }, set: { model.setWorkTab($0) })) {
                ForEach(model.workTabs, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .help("Switch between the day, the tasks and the insights")
        }
    }
}

/// Puts the toggle in the middle of the window's title bar.
@MainActor
final class WorkToolbar: NSObject, NSToolbarDelegate {
    static let tabs = NSToolbarItem.Identifier("tabs")
    weak var model: AppModel?

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [Self.tabs] }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [Self.tabs] }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard id == Self.tabs, let model else { return nil }
        let item = NSToolbarItem(itemIdentifier: id)
        let host = NSHostingView(rootView: WorkTabPicker().environment(model))
        host.frame.size = host.fittingSize
        item.view = host
        item.label = "View"
        return item
    }
}
