import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        // Docked as a sidebar, the panel is flush with the screen edge: square corners.
        // Beside an open event, the edge they share is straight: one window, one outline.
        let radius: CGFloat = model.dockEdge == nil ? Theme.panelRadius : 0
        let leading = model.drawerSide == .left ? 0 : radius
        let trailing = model.drawerSide == .right ? 0 : radius
        let shape = UnevenRoundedRectangle(topLeadingRadius: leading, bottomLeadingRadius: leading,
                                           bottomTrailingRadius: trailing, topTrailingRadius: trailing, style: .continuous)
        ZStack {
            if !model.showsTasks {
                OnboardingView()
                    .background(WindowDragArea())
                    .transition(.opacity)
            } else if model.isCompact {
                CompactPill()
                    .background(WindowDragArea())
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            } else {
                MainView()
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .font(.voila(13))
        // Fully opaque: whatever is behind the panel never shows through, in any window state.
        .background(Theme.background, in: shape)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Theme.panelStroke, lineWidth: 1))
        .overlay(alignment: .top) { ErrorBanner() }
        .overlay { VoilaToast(trigger: model.store.celebration) }
        .animation(.smooth(duration: 0.3), value: model.showsTasks)
        .ignoresSafeArea()   // draw under the transparent title bar; the traffic lights sit on our background
    }
}

private struct ErrorBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let message = model.store.errorMessage {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                Text(message).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button { model.store.errorMessage = nil } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain)
            }
            .font(.voila(11))
            .foregroundStyle(.white)
            .padding(10)
            .background(Theme.overdue.gradient, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .padding(8)
            .transition(.move(edge: .top).combined(with: .opacity))
            .task(id: message) {
                // Replaced by a newer message: that one has its own six seconds.
                guard (try? await Task.sleep(for: .seconds(6))) != nil else { return }
                withAnimation { model.store.errorMessage = nil }
            }
        }
    }
}

/// The signature moment: a "Voilà !" badge that pops in whenever a task is completed.
private struct VoilaToast: View {
    var trigger: Int
    @State private var visible = false

    var body: some View {
        Text("Voilà\u{202F}!")
            .font(.voila(22, .bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 22)
            .padding(.vertical, 10)
            .background(Theme.accent, in: Capsule())
            .shadow(color: .black.opacity(0.2), radius: 10, y: 3)
            .rotationEffect(.degrees(visible ? -4 : 6))
            .scaleEffect(visible ? 1 : 0.4)
            .opacity(visible ? 1 : 0)
            .allowsHitTesting(false)
            .task(id: trigger) {
                guard trigger > 0 else { return }
                withAnimation(.spring(duration: 0.4, bounce: 0.55)) { visible = true }
                guard (try? await Task.sleep(for: .milliseconds(1100))) != nil else { return }
                withAnimation(.easeIn(duration: 0.25)) { visible = false }
            }
    }
}
