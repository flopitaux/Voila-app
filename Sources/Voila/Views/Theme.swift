import AppKit
import SwiftUI

/// Diagonal hatching, as Google Calendar draws a meeting you answered "Maybe" to.
struct Stripes: View {
    var color: Color
    var spacing: CGFloat = 7

    var body: some View {
        Canvas { context, size in
            var path = Path()
            var x = -size.height
            while x < size.width {
                path.move(to: CGPoint(x: x, y: size.height))
                path.addLine(to: CGPoint(x: x + size.height, y: 0))
                x += spacing
            }
            context.stroke(path, with: .color(color), lineWidth: 2)
        }
        .allowsHitTesting(false)
    }
}

extension Meeting {
    /// The event's colour as Google Calendar shows it, or the colour of its sort (1:1, group,
    /// external) when colouring by type is on and no colour was picked by hand.
    var color: Color { EventColor.color(shownColorID) }
}

extension EventColor {
    static func color(_ id: String?) -> Color {
        let hex = hex(id)
        return Color(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                     blue: Double(hex & 0xFF) / 255)
    }
}

extension Font {
    /// Voilà's typeface: the macOS interface font (San Francisco), so the app matches the rest of
    /// the system. Weights are capped at bold so text stays refined (heavy weights look chunky).
    static func voila(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        let refined: Font.Weight = (weight == .heavy || weight == .black) ? .bold : weight
        return .system(size: size, weight: refined)
    }
}

enum Theme {
    // One family of blues, from the navy of the icon to a sky blue, each with a lighter shade
    // for dark mode where navy would vanish. Meaning has its own colours: green for done,
    // amber for warnings, red for late.
    static let tint = dynamic("VoilaTint", light: NSColor(srgbRed: 0.184, green: 0.435, blue: 0.894, alpha: 1),      // #2F6FE4
                              dark: NSColor(srgbRed: 0.435, green: 0.647, blue: 1, alpha: 1))                        // #6FA5FF
    static let tint2 = dynamic("VoilaTint2", light: NSColor(srgbRed: 0.118, green: 0.227, blue: 0.541, alpha: 1),    // #1E3A8A navy
                               dark: NSColor(srgbRed: 0.353, green: 0.541, blue: 0.941, alpha: 1))                   // #5A8AF0
    /// Something to look at: a check on a meeting, a "maybe", a 1:1 gone stale.
    static let warn = Color(red: 0.878, green: 0.588, blue: 0.165)     // #E0962A amber
    static let overtime = Color(red: 0.898, green: 0.329, blue: 0.416) // #E5546A raspberry
    static let overdue = Color(red: 0.85, green: 0.30, blue: 0.33)
    static let done = Color(red: 0.36, green: 0.74, blue: 0.50)

    /// Filled buttons (Join, +, selected chips), under white text: navy to blue.
    static let accent = LinearGradient(colors: [
        dynamic("VoilaAccentStart", light: NSColor(srgbRed: 0.118, green: 0.227, blue: 0.541, alpha: 1),   // #1E3A8A
                dark: NSColor(srgbRed: 0.165, green: 0.341, blue: 0.784, alpha: 1)),                       // #2A57C8
        dynamic("VoilaAccentEnd", light: NSColor(srgbRed: 0.184, green: 0.435, blue: 0.894, alpha: 1),     // #2F6FE4
                dark: NSColor(srgbRed: 0.290, green: 0.494, blue: 0.910, alpha: 1)),                       // #4A7EE8
    ], startPoint: .topLeading, endPoint: .bottomTrailing)
    static let ring = AngularGradient(colors: [tint, tint2, tint], center: .center,
                                      startAngle: .degrees(-90), endAngle: .degrees(270))

    static let panelRadius: CGFloat = 16

    /// Soft mid-tones for topic chips, readable on both the light and the dark panel.
    static let topicPalette: [Color] = [
        Color(red: 0.310, green: 0.561, blue: 0.878),   // #4F8FE0 blue
        Color(red: 0.184, green: 0.659, blue: 0.627),   // #2FA8A0 teal
        Color(red: 0.357, green: 0.667, blue: 0.369),   // #5BAA5E green
        Color(red: 0.820, green: 0.580, blue: 0.137),   // #D19423 amber
        Color(red: 0.898, green: 0.506, blue: 0.290),   // #E5814A orange
        Color(red: 0.851, green: 0.396, blue: 0.608),   // #D9659B pink
        Color(red: 0.608, green: 0.435, blue: 0.878),   // #9B6FE0 purple
        Color(red: 0.478, green: 0.525, blue: 0.600),   // #7A8699 slate
    ]

    /// A topic's starting place in the palette: derived from its name, so it is the same on every Mac.
    static func topicSlot(_ topic: String) -> Int {
        var hash: UInt32 = 5381
        for scalar in topic.lowercased().unicodeScalars { hash = hash &* 33 &+ scalar.value }
        return Int(hash % UInt32(topicPalette.count))
    }

    /// Panel background: warm off-white in light mode, deep plum-charcoal in dark mode.
    static let background = Color(nsColor: NSColor(name: "VoilaBackground") { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.106, green: 0.102, blue: 0.122, alpha: 1)    // #1B1A1F
            : NSColor(srgbRed: 0.961, green: 0.961, blue: 0.957, alpha: 1)    // #F5F5F4: a crisp neutral, a step darker than the white cards
    })

    private static func dynamic(_ name: String, light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: name) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light })
    }

    /// Supporting text on the meeting card (job titles, times, declined guests). The system's
    /// secondary grey is too pale on a light card, so light mode gets a darker one.
    static let soft = dynamic("VoilaSoft", light: NSColor(srgbRed: 0.29, green: 0.29, blue: 0.28, alpha: 1),
                              dark: NSColor.white.withAlphaComponent(0.58))
    /// Counts and other minor marks.
    static let faint = dynamic("VoilaFaint", light: NSColor(srgbRed: 0.42, green: 0.42, blue: 0.40, alpha: 1),
                               dark: NSColor.white.withAlphaComponent(0.30))

    /// The accent colours as text: themselves in dark mode, a deeper shade on a light background.
    static let tintText = dynamic("VoilaTintText", light: NSColor(srgbRed: 0.118, green: 0.310, blue: 0.722, alpha: 1),   // #1E4FB8
                                  dark: NSColor(srgbRed: 0.612, green: 0.761, blue: 1, alpha: 1))                         // #9CC2FF
    static let tint2Text = dynamic("VoilaTint2Text", light: NSColor(srgbRed: 0.118, green: 0.227, blue: 0.541, alpha: 1), // #1E3A8A
                                   dark: NSColor(srgbRed: 0.561, green: 0.722, blue: 1, alpha: 1))                        // #8FB8FF
    static let warnText = dynamic("VoilaWarnText", light: NSColor(srgbRed: 0.541, green: 0.322, blue: 0, alpha: 1),       // #8A5200
                                  dark: NSColor(srgbRed: 0.941, green: 0.706, blue: 0.353, alpha: 1))                     // #F0B45A
    static let doneText = dynamic("VoilaDoneText", light: NSColor(srgbRed: 0.12, green: 0.42, blue: 0.23, alpha: 1),
                                  dark: NSColor(srgbRed: 0.36, green: 0.74, blue: 0.50, alpha: 1))
    static let overdueText = dynamic("VoilaOverdueText", light: NSColor(srgbRed: 0.62, green: 0.16, blue: 0.18, alpha: 1),
                                     dark: NSColor(srgbRed: 0.85, green: 0.30, blue: 0.33, alpha: 1))

    /// The shade of an accent colour to write with.
    static func readable(_ color: Color) -> Color {
        switch color {
        case tint: tintText
        case tint2: tint2Text
        case warn: warnText
        case done: doneText
        case overdue: overdueText
        default: color
        }
    }

    /// Outline of cards and boxes. Light mode needs a firmer line than dark to read on white.
    static let cardStroke = Color(nsColor: NSColor(name: "VoilaCardStroke") { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor.white.withAlphaComponent(0.07)
            : NSColor.black.withAlphaComponent(0.16)
    })

    /// Outline of the panel and the meeting card themselves.
    static let panelStroke = Color(nsColor: NSColor(name: "VoilaPanelStroke") { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor.white.withAlphaComponent(0.12)
            : NSColor.black.withAlphaComponent(0.24)
    })

    /// Task cards: a surface a step lighter than the background.
    static let surface = Color(nsColor: NSColor(name: "VoilaSurface") { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.153, green: 0.145, blue: 0.173, alpha: 1)    // #27252C
            : NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)                // #FFFFFF
    })
}

/// Circular progress: gradient arc for time vs. estimate, raspberry arc on top once over time,
/// a spinning arc when running without an estimate.
struct ProgressRing: View {
    var progress: Double?
    var isRunning: Bool
    var lineWidth: CGFloat = 6

    @State private var spin = false

    var body: some View {
        ZStack {
            Circle().stroke(.primary.opacity(0.10), lineWidth: lineWidth)

            if let progress {
                Circle()
                    .trim(from: 0, to: min(max(progress, 0.001), 1))
                    .stroke(Theme.ring, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                if progress > 1 {
                    Circle()
                        .trim(from: 0, to: min(progress - 1, 1))
                        .stroke(Theme.overtime, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .shadow(color: Theme.overtime.opacity(0.25), radius: 3)
                }
            } else if isRunning {
                Circle()
                    .trim(from: 0, to: 0.28)
                    .stroke(Theme.ring, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees(spin ? 270 : -90))
                    .animation(.linear(duration: 1.6).repeatForever(autoreverses: false), value: spin)
                    .onAppear { spin = true }
            }
        }
        .animation(.smooth, value: progress)
    }
}

/// Progress ring that shows completion % (or a status icon when there's no estimate),
/// and turns into a play/pause button on mouse over.
struct RingPlayButton: View {
    var progress: Double?
    var isRunning: Bool
    var lineWidth: CGFloat = 6
    var gap: CGFloat = 4
    /// Icon shown at rest when there's no estimate (defaults to the running/paused state).
    var idleSymbol: String?
    /// Off: a small pulsing dot sits in the middle at rest instead of the % (for tight spaces).
    var showsPercent = true
    var action: () -> Void

    @State private var hovering = false

    var body: some View {
        ZStack {
            ProgressRing(progress: progress, isRunning: isRunning, lineWidth: lineWidth)
            Button(action: action) {
                GeometryReader { geo in
                    let size = geo.size.width
                    ZStack {
                        // At rest: completion % or a status icon.
                        Group {
                            if !showsPercent {
                                LiveDot(isRunning: isRunning, size: size * 0.32)
                            } else if let progress {
                                Text("\(Int((progress * 100).rounded()))%")
                                    .font(.voila(size * (progress >= 1 ? 0.26 : 0.3), .bold))
                                    .monospacedDigit()
                                    .minimumScaleFactor(0.6)
                                    .foregroundStyle(progress > 1 ? AnyShapeStyle(Theme.overtime) : AnyShapeStyle(.primary))
                            } else {
                                Image(systemName: idleSymbol ?? (isRunning ? "bolt.fill" : "pause.fill"))
                                    .font(.voila(size * 0.32, .bold))
                                    .foregroundStyle(Theme.accent)
                            }
                        }
                        .opacity(hovering ? 0 : 1)
                        .scaleEffect(hovering ? 0.7 : 1)

                        // On hover: the play/pause button.
                        Image(systemName: isRunning ? "pause.fill" : "play.fill")
                            .font(.voila(size * 0.36, .bold))
                            .foregroundStyle(.white)
                            .offset(x: isRunning ? 0 : size * 0.03)   // optical centering of ▶
                            .frame(width: size, height: size)
                            .background(Theme.accent, in: Circle())
                            .opacity(hovering ? 1 : 0)
                            .scaleEffect(hovering ? 1 : 0.6)
                    }
                    .frame(width: size, height: geo.size.height)
                    .contentShape(Circle())
                }
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .padding(lineWidth + gap)
            .help(isRunning ? "Pause" : "Start")
        }
        .contentShape(Circle())
        .onHover { h in withAnimation(.spring(duration: 0.22, bounce: 0.2)) { hovering = h } }
    }
}

/// Accent dot that gently breathes while running (still and faint when paused).
struct LiveDot: View {
    var isRunning: Bool
    var size: CGFloat

    @State private var pulse = false

    var body: some View {
        Circle()
            .fill(Theme.accent)
            .frame(width: size, height: size)
            .background {
                Circle()
                    .fill(Theme.tint.opacity(0.35))
                    .scaleEffect(pulse ? 2.1 : 1)
                    .opacity(pulse ? 0 : 1)
            }
            .opacity(isRunning ? 1 : 0.5)
            .onAppear {
                guard isRunning else { return }
                withAnimation(.easeOut(duration: 1.6).repeatForever(autoreverses: false)) { pulse = true }
            }
    }
}

/// Burst of colored dots, fired whenever `trigger` changes.
/// The keyframes run 0 → 1 on each change; at rest the value is 1, so the dots stay hidden
/// (also when the view is re-created after a burst).
struct CelebrationBurst: View {
    var trigger: Int

    private let colors: [Color] = [Theme.tint, Theme.tint2, Theme.overtime, .white.opacity(0.8), Theme.tint2.opacity(0.7), Theme.tint.opacity(0.7)]

    var body: some View {
        KeyframeAnimator(initialValue: 1.0, trigger: trigger) { t in
            ZStack {
                ForEach(0..<14, id: \.self) { i in dot(i, at: t) }
            }
        } keyframes: { _ in
            MoveKeyframe(0)
            CubicKeyframe(1, duration: 0.8, startVelocity: 2.5, endVelocity: 0)   // ease out
        }
        .allowsHitTesting(false)
    }

    /// Dot `i` of 14 at time `t` (0 = start, 1 = gone). Kept separate so the type checker stays fast.
    private func dot(_ i: Int, at t: Double) -> some View {
        let angle: Double = Double(i) / 14 * 2 * .pi
        let distance: Double = 46 * t
        let size: CGFloat = i.isMultiple(of: 3) ? 7 : 5
        return Circle()
            .fill(colors[i % colors.count])
            .frame(width: size, height: size)
            .offset(x: CGFloat(cos(angle) * distance), y: CGFloat(sin(angle) * distance))
            .opacity(1 - t)
            .scaleEffect(CGFloat(1 - 0.6 * t))
    }
}

/// Small capsule tag used for due dates and time.
struct Chip: View {
    var text: String
    var systemImage: String?
    var tint: Color = .secondary
    var filled = false

    var body: some View {
        HStack(spacing: 3) {
            if let systemImage { Image(systemName: systemImage) }
            Text(text)
        }
        .font(.voila(10.5, .semibold))
        .foregroundStyle(filled ? .white : tint)
        .padding(.horizontal, 6)
        .padding(.vertical, 2.5)
        .background(filled ? AnyShapeStyle(tint) : AnyShapeStyle(tint.opacity(0.14)), in: Capsule())
    }
}

/// A topic's name as a pill: a solid dot in the topic's colour, then the name in a deepened
/// (light mode) or lightened (dark mode) shade of it, so it stays readable on a tinted background.
struct TopicPill: View {
    @Environment(\.colorScheme) private var scheme
    var text: String
    /// Nil for "No topic": drawn in grey.
    var color: Color?
    var size: CGFloat = 12.5

    var body: some View {
        let base = color ?? .gray
        let ink = scheme == .dark ? base.mix(with: .white, by: 0.45) : base.mix(with: .black, by: 0.5)
        HStack(spacing: size * 0.38) {
            Circle().fill(base).frame(width: size * 0.58, height: size * 0.58)
            Text(text).lineLimit(1)
        }
        .font(.voila(size, .semibold))
        .foregroundStyle(ink)
        .padding(.horizontal, size * 0.62)
        .padding(.vertical, size * 0.28)
        .background(base.opacity(scheme == .dark ? 0.26 : 0.2), in: Capsule())
        .overlay(Capsule().strokeBorder(base.opacity(scheme == .dark ? 0.4 : 0.45), lineWidth: 0.75))
    }
}

extension DueDate.Urgency {
    var tint: Color {
        switch self {
        case .overdue: Theme.overdue
        case .today: Theme.tint2
        case .soon: Theme.tint
        case .later: .secondary
        }
    }
}
