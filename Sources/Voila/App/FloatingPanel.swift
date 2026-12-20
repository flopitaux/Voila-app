import AppKit
import SwiftUI

/// Always-on-top window with the standard macOS title bar buttons (close, minimize, zoom/tile),
/// floating over every Space and full-screen app. The SwiftUI content draws its own opaque,
/// rounded background, so the window itself is transparent.
final class FloatingPanel: NSPanel {
    init(contentRect: NSRect) {
        super.init(contentRect: contentRect,
                   styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                   backing: .buffered, defer: false)
        title = "Voilà"
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        titlebarSeparatorStyle = .none
        // An empty unified toolbar makes the title bar 52pt tall, so the traffic lights
        // line up with our header row (and fit the 52pt compact pill).
        toolbar = NSToolbar(identifier: "VoilaToolbar")
        toolbarStyle = .unified
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        // Not movable from anywhere: task rows need their own drags. The window moves from the
        // header area, the compact pill and the sign-in screen (see WindowDragArea).
        isMovableByWindowBackground = false
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// The screen edge the panel is docked to as a full-height sidebar.
enum DockEdge: String, CaseIterable {
    case left, right
}

/// Owns the panel and handles show/hide, expanded ↔ compact resizing and docking to a screen edge.
@MainActor
final class PanelController {
    static let expandedDefault = NSSize(width: 380, height: 600)
    static let compactHeight: CGFloat = 52
    /// The pill keeps the expanded panel's width, so the window only changes height.
    static var compactSize: NSSize { NSSize(width: savedExpandedSize.width, height: compactHeight) }

    let panel: FloatingPanel

    init<Content: View>(rootView: Content, compact: Bool) {
        let size = compact ? Self.compactSize : Self.savedExpandedSize
        panel = FloatingPanel(contentRect: NSRect(origin: .zero, size: size))
        // Host SwiftUI inside a plain container: as a window's direct contentView, NSHostingView
        // also drives the window frame, which can feed back into layout ("too many layout passes"
        // crash). Here only AppKit and setCompact(_:) change the window size.
        let hosting = NSHostingView(rootView: rootView)
        hosting.sizingOptions = []
        // We lay out around the traffic lights ourselves; the title bar's safe-area inset (52pt)
        // would otherwise squeeze the 52pt compact pill.
        hosting.safeAreaRegions = []
        let container = NSView(frame: NSRect(origin: .zero, size: size))
        hosting.frame = container.bounds
        hosting.autoresizingMask = [.width, .height]
        container.addSubview(hosting)
        panel.contentView = container
        applyLimits(compact: compact)
        // init(contentRect:) adds title bar height on top; force the exact frame size we want.
        panel.setFrame(NSRect(origin: .zero, size: size), display: false)

        if let origin = UserDefaults.standard.string(forKey: "panelTopLeft").map(NSPointFromString),
           NSScreen.screens.contains(where: { $0.frame.contains(origin) }) {
            panel.setFrameTopLeftPoint(origin)
        } else if let screen = NSScreen.main?.visibleFrame {
            panel.setFrameTopLeftPoint(NSPoint(x: screen.maxX - size.width - 24, y: screen.maxY - 24))
        }

        NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: panel,
                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveFrame() }
        }
        for name in [NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
                     NSWindow.willCloseNotification] {
            NotificationCenter.default.addObserver(forName: name, object: panel, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    // willClose fires before the window is ordered out.
                    self.onVisibilityChange?(note.name == NSWindow.willCloseNotification ? false : self.isVisible)
                }
            }
        }
        NotificationCenter.default.addObserver(forName: NSWindow.didEndLiveResizeNotification, object: panel,
                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveFrame(resized: true) }
        }
    }

    // MARK: Sidebar (docked to a screen edge)

    private(set) var dock: DockEdge?
    /// Docked only: fade away when the pointer has left, come back when it touches the edge.
    var autoHides = false { didSet { updateEdgeWatch() } }
    private var isTuckedAway = false
    private var pointerLeftAt: Date?
    private var edgeWatch: Timer?
    private var screenObserver: NSObjectProtocol?
    /// The docked panel is flush with the screen edge, from the menu bar down to the Dock.
    private static let dockMargin: CGFloat = 0

    /// Docks the panel to an edge of its screen at full height, or (nil) lets it float again
    /// where it was.
    func setDock(_ edge: DockEdge?, animated: Bool = true) {
        guard edge != dock else { return }
        if dock == nil { saveFrame() }   // remember the floating frame before leaving it
        dock = edge
        reveal()
        setTitled(edge == nil)
        if edge == nil {
            panel.isMovable = true
            applyLimits(compact: false)
            let size = Self.savedExpandedSize
            let saved = UserDefaults.standard.string(forKey: "panelTopLeft").map(NSPointFromString)
            let top = saved ?? NSPoint(x: panel.frame.minX, y: panel.frame.maxY)
            setFrame(NSRect(x: top.x, y: top.y - size.height, width: size.width, height: size.height), animated: animated)
        } else {
            panel.isMovable = false
            applyDockFrame(animated: animated)
        }
        if screenObserver == nil {
            screenObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if self?.dock != nil { self?.applyDockFrame(animated: false) } }
            }
        }
        updateEdgeWatch()
    }

    /// A titled window always gets the system's rounded corners and traffic lights. The sidebar
    /// is a plain square strip attached to the screen edge, so it drops the title bar while docked.
    private func setTitled(_ titled: Bool) {
        guard panel.styleMask.contains(.titled) != titled else { return }
        if titled {
            panel.styleMask.insert([.titled, .closable, .miniaturizable, .fullSizeContentView])
            panel.titleVisibility = .hidden
            panel.titlebarAppearsTransparent = true
            panel.titlebarSeparatorStyle = .none
            if panel.toolbar == nil { panel.toolbar = NSToolbar(identifier: "VoilaToolbar") }
            panel.toolbarStyle = .unified
        } else {
            panel.styleMask.remove([.titled, .closable, .miniaturizable, .fullSizeContentView])
        }
        panel.contentView?.needsLayout = true
    }

    /// The docked frame: the panel's width, the screen's usable height, against the edge.
    private func dockFrame() -> NSRect? {
        guard let dock, let visible = (panel.screen ?? NSScreen.main)?.visibleFrame else { return nil }
        let margin = Self.dockMargin
        let width = min(max(Self.sidebarWidth, Self.sidebarMinWidth), 640)
        let x = dock == .left ? visible.minX + margin : visible.maxX - margin - width
        return NSRect(x: x, y: visible.minY + margin, width: width, height: visible.height - margin * 2)
    }

    private func applyDockFrame(animated: Bool) {
        guard let frame = dockFrame() else { return }
        // Width stays adjustable; the height is the screen's.
        panel.minSize = NSSize(width: Self.sidebarMinWidth, height: frame.height)
        panel.maxSize = NSSize(width: 640, height: frame.height)
        setFrame(frame, animated: animated)
    }

    private func setFrame(_ frame: NSRect, animated: Bool) {
        guard animated else { panel.setFrame(frame, display: true); return }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.28
            ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            panel.animator().setFrame(frame, display: true)
        }
    }

    private func updateEdgeWatch() {
        edgeWatch?.invalidate()
        edgeWatch = nil
        guard dock != nil, autoHides else { reveal(); return }
        // Default run loop mode only: it doesn't fire while a menu or a drag is tracking,
        // so the sidebar never fades under an open menu.
        edgeWatch = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkPointer() }
        }
    }

    private func checkPointer() {
        guard let dock, panel.isVisible, !panel.isMiniaturized, let screen = panel.screen else { return }
        let mouse = NSEvent.mouseLocation
        if isTuckedAway {
            // Back when the pointer reaches the screen edge the sidebar lives on.
            let atEdge = dock == .left ? mouse.x <= screen.frame.minX + 2 : mouse.x >= screen.frame.maxX - 2
            if atEdge && mouse.y >= screen.frame.minY && mouse.y <= screen.frame.maxY { reveal() }
            return
        }
        // Stays while the pointer is over it, while you type in it, or while it shows a sheet.
        let busy = panel.frame.insetBy(dx: -16, dy: -16).contains(mouse)
            || panel.attachedSheet != nil
            || !(panel.childWindows ?? []).isEmpty   // a popover of its own is open (the task editor)
            || (panel.isKeyWindow && panel.firstResponder is NSTextView)
        if busy { pointerLeftAt = nil; return }
        if let left = pointerLeftAt {
            if Date().timeIntervalSince(left) > 0.9 { tuckAway() }
        } else {
            pointerLeftAt = Date()
        }
    }

    private func tuckAway() {
        guard !isTuckedAway else { return }
        isTuckedAway = true
        panel.ignoresMouseEvents = true
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.22
            panel.animator().alphaValue = 0
        }
    }

    private func reveal() {
        pointerLeftAt = nil
        guard isTuckedAway else { return }
        isTuckedAway = false
        panel.ignoresMouseEvents = false
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.16
            panel.animator().alphaValue = 1
        }
    }

    /// Called whenever the panel is shown, closed, minimized or restored.
    var onVisibilityChange: ((Bool) -> Void)?

    var isVisible: Bool { panel.isVisible && !panel.isMiniaturized }

    /// Width taken by the traffic lights, so content can start right after them.
    var trafficLightsInset: CGFloat {
        guard panel.styleMask.contains(.titled) else { return 16 }   // sidebar: no window buttons
        return (panel.standardWindowButton(.zoomButton)?.frame.maxX ?? 64) + 12
    }

    func show() {
        reveal()
        if panel.isMiniaturized { panel.deminiaturize(nil) }
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
        onVisibilityChange?(true)
    }

    func hide() { panel.performClose(nil) }
    func minimize() { panel.performMiniaturize(nil) }

    func setCompact(_ compact: Bool) {
        guard dock == nil else { return }   // the sidebar is always the full panel
        let top = NSPoint(x: panel.frame.minX, y: panel.frame.maxY)
        if compact { saveFrame() }
        let size = compact ? Self.compactSize : Self.savedExpandedSize
        applyLimits(compact: compact)
        let frame = NSRect(x: top.x, y: top.y - size.height, width: size.width, height: size.height)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.28
            ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            panel.animator().setFrame(frame, display: true)
        }
    }

    private func applyLimits(compact: Bool) {
        if compact {
            panel.minSize = Self.compactSize
            panel.maxSize = Self.compactSize
        } else {
            panel.minSize = NSSize(width: 320, height: 360)
            panel.maxSize = NSSize(width: 640, height: 1400)
        }
    }

    /// The sidebar is narrower than the floating panel and remembers its own width.
    private static let sidebarMinWidth: CGFloat = 240
    private static var sidebarWidth: CGFloat {
        let saved = UserDefaults.standard.double(forKey: "sidebarWidth")
        return saved >= sidebarMinWidth ? saved : 280
    }

    private static var savedExpandedSize: NSSize {
        UserDefaults.standard.string(forKey: "panelExpandedSize").map(NSSizeFromString)
            .flatMap { $0.width >= 320 && $0.height >= 360 ? $0 : nil } ?? expandedDefault
    }

    private func saveFrame(resized: Bool = false) {
        if dock != nil {
            // Docked: only the width is the user's (the sidebar keeps its own, narrower than the
            // floating panel); put the panel back against its edge after a resize.
            if resized { UserDefaults.standard.set(Double(panel.frame.width), forKey: "sidebarWidth") }
            if !panel.inLiveResize, let frame = dockFrame(), frame != panel.frame { panel.setFrame(frame, display: true) }
            return
        }
        UserDefaults.standard.set(NSStringFromPoint(NSPoint(x: panel.frame.minX, y: panel.frame.maxY)),
                                  forKey: "panelTopLeft")
        if panel.frame.height > Self.compactHeight + 10 {
            UserDefaults.standard.set(NSStringFromSize(panel.frame.size), forKey: "panelExpandedSize")
        }
    }
}

/// Lets the user drag the panel from empty areas of the SwiftUI view it backs (header, pill, sign-in screen).
struct WindowDragArea: NSViewRepresentable {
    final class DragView: NSView {
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
        override var mouseDownCanMoveWindow: Bool { true }
    }
    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}
