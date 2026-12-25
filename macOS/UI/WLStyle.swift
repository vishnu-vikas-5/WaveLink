import SwiftUI
import AppKit

// The hand-sketched look shared with the website and the other apps: ink borders,
// an offset shadow, serif headings, mono labels. Colours follow light and dark mode.

extension Font {
    static func wlSerif(_ size: CGFloat) -> Font { .system(size: size, weight: .bold, design: .serif) }
    static func wlMono(_ size: CGFloat = 11, weight: Font.Weight = .medium) -> Font { .system(size: size, weight: weight, design: .monospaced) }
}

/// Colours for the sketched look, picked from the window's light or dark mode.
/// (Never mix these with the system's dynamic colours: an ink shadow drawn over the card
/// is what made the cards unreadable in dark mode.)
struct WLPalette {
    let ink: Color, card: Color, paper: Color, shadow: Color, muted: Color, dashed: Color
    static func of(_ scheme: ColorScheme) -> WLPalette {
        scheme == .dark
            ? WLPalette(ink: Color(white: 0.93), card: Color(white: 0.13), paper: Color(white: 0.085),
                        shadow: Color(white: 0.42), muted: Color(white: 0.66), dashed: Color(white: 0.45))
            : WLPalette(ink: Color(white: 0.10), card: .white, paper: Color(red: 0.969, green: 0.969, blue: 0.965),
                        shadow: Color(white: 0.10), muted: Color(white: 0.33), dashed: Color(white: 0.54))
    }
}

/// One card style everywhere: solid ink border and an offset shadow behind the card.
/// `dashed` is for drop zones and notes (no shadow).
struct WLCard: ViewModifier {
    var dashed = false
    var padding: CGFloat = 18
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        let p = WLPalette.of(scheme)
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                ZStack {
                    if !dashed { shape.fill(p.shadow).offset(x: 4, y: 4) }
                    shape.fill(p.card)
                }
            }
            .overlay(shape.strokeBorder(p.ink, style: StrokeStyle(lineWidth: 2, dash: dashed ? [6, 4] : [])))
    }
}

/// Small bordered button with an offset shadow that presses in. `filled` is the one main action.
struct WLButtonStyle: ButtonStyle {
    var filled = false
    @Environment(\.colorScheme) private var scheme
    func makeBody(configuration: Configuration) -> some View {
        let p = WLPalette.of(scheme)
        let pressed = configuration.isPressed
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        return configuration.label
            .font(.system(size: 13, weight: .bold))
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(filled ? p.card : p.ink)
            .padding(.horizontal, 14)
            .frame(height: 34)
            .background {
                ZStack {
                    shape.fill(filled ? p.muted : p.shadow).offset(x: pressed ? 0 : 3, y: pressed ? 0 : 3)
                    shape.fill(filled ? p.ink : p.card)
                }
            }
            .overlay(shape.strokeBorder(p.ink, lineWidth: 2))
            .offset(x: pressed ? 2 : 0, y: pressed ? 2 : 0)
            .animation(.easeOut(duration: 0.12), value: pressed)
    }
}

/// Dotted paper behind everything, in the right shade for light or dark mode.
struct WLPaperBackground: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        ZStack {
            WLPalette.of(scheme).paper
            DottedGridBackgroundView()
        }
    }
}

extension View {
    func wlCard(dashed: Bool = false, padding: CGFloat = 18) -> some View { modifier(WLCard(dashed: dashed, padding: padding)) }

    /// Slow entrance: fades and rises in after `delay` seconds, once, when the window opens.
    func wlRise(_ delay: Double) -> some View { modifier(WLRise(delay: delay)) }
}

struct WLRise: ViewModifier {
    let delay: Double
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        content
            .opacity(shown || reduceMotion ? 1 : 0)
            .offset(y: shown || reduceMotion ? 0 : 14)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.7).delay(delay)) { shown = true }
            }
    }
}

/// Launch loader: counts 0 to 100 with a packet travelling from phone to laptop, then fades out.
struct WLLaunchLoader: View {
    @Binding var done: Bool
    @State private var value = 0
    @State private var start = Date()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let total: Double = 1.8

    var body: some View {
        ZStack {
            WLPaperBackground().ignoresSafeArea()
            VStack(spacing: 16) {
                TimelineView(.animation) { tl in
                    let t = tl.date.timeIntervalSince(start)
                    Canvas { ctx, size in
                        let s = min(size.width / 360, size.height / 140)
                        ctx.scaleBy(x: s, y: s)
                        let ink = GraphicsContext.Shading.color(.primary)
                        let line = StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round)
                        ctx.stroke(Path(roundedRect: CGRect(x: 18, y: 34, width: 50, height: 86), cornerRadius: 10), with: ink, style: line)
                        ctx.stroke(Path { p in p.move(to: CGPoint(x: 38, y: 110)); p.addLine(to: CGPoint(x: 48, y: 110)) }, with: ink, style: line)
                        ctx.stroke(Path(roundedRect: CGRect(x: 266, y: 44, width: 76, height: 52), cornerRadius: 5), with: ink, style: line)
                        ctx.stroke(Path { p in p.move(to: CGPoint(x: 252, y: 106)); p.addLine(to: CGPoint(x: 356, y: 106)) }, with: ink, style: line)
                        let a = CGPoint(x: 70, y: 76), c1 = CGPoint(x: 130, y: 10), c2 = CGPoint(x: 210, y: 10), b = CGPoint(x: 264, y: 68)
                        var arc = Path(); arc.move(to: a); arc.addCurve(to: b, control1: c1, control2: c2)
                        let flow = reduceMotion ? 0 : -(t.truncatingRemainder(dividingBy: 1.2) / 1.2) * 20
                        ctx.stroke(arc, with: .color(.primary.opacity(0.7)), style: StrokeStyle(lineWidth: 2.2, lineCap: .round, dash: [3, 7], dashPhase: flow))
                        for (k, phase) in [0.0, 0.5].enumerated() {
                            let u = reduceMotion ? 0.5 : (t / 1.6 + phase).truncatingRemainder(dividingBy: 1)
                            let m = 1 - u
                            let x = m*m*m*a.x + 3*m*m*u*c1.x + 3*m*u*u*c2.x + u*u*u*b.x
                            let y = m*m*m*a.y + 3*m*m*u*c1.y + 3*m*u*u*c2.y + u*u*u*b.y
                            ctx.fill(Path(roundedRect: CGRect(x: x - 6, y: y - 4, width: 12, height: 8), cornerRadius: 2),
                                     with: .color(.primary.opacity(k == 0 ? 1 : 0.45)))
                        }
                    }
                    .frame(width: 300, height: 117)
                    .onChange(of: Int(t * 30)) {
                        let p = min(1, t / total)
                        value = Int((1 - pow(1 - p, 3)) * 100)
                        if p >= 1 && !done {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                                withAnimation(.easeOut(duration: 0.6)) { done = true }
                            }
                        }
                    }
                }
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text("\(value)").font(.wlSerif(64)).monospacedDigit().contentTransition(.numericText())
                    Text("%").font(.wlMono(16, weight: .semibold)).foregroundStyle(.secondary)
                }
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 4).strokeBorder(Color.primary, lineWidth: 1.5)
                    RoundedRectangle(cornerRadius: 3).fill(Color.primary).frame(width: 260 * CGFloat(value) / 100)
                }
                .frame(width: 260, height: 6)
                Text("WAVELINK · GETTING READY ON THIS WI-FI").font(.wlMono()).tracking(0.8).foregroundStyle(.secondary)
            }
        }
        .onAppear {
            start = Date()
            if reduceMotion { done = true }
        }
    }
}


// MARK: - Theme choice

/// Auto follows the Mac's setting; Light and Dark override it for every WaveLink window.
enum WLTheme: String, CaseIterable {
    case auto, light, dark

    static let key = "wl-theme"

    var title: String {
        switch self { case .auto: return "Auto"; case .light: return "Light"; case .dark: return "Dark" }
    }
    var symbol: String {
        switch self { case .auto: return "circle.lefthalf.filled"; case .light: return "sun.max"; case .dark: return "moon" }
    }
    var next: WLTheme {
        let all = WLTheme.allCases
        return all[(all.firstIndex(of: self)! + 1) % all.count]
    }

    static var saved: WLTheme { WLTheme(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .auto }

    /// Sets the whole app's appearance. Setting NSApp.appearance (rather than
    /// preferredColorScheme) also covers sheets and Settings, and goes back to Auto cleanly.
    func apply() {
        switch self {
        case .auto: NSApp?.appearance = nil
        case .light: NSApp?.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp?.appearance = NSAppearance(named: .darkAqua)
        }
    }
}

/// Header button that steps Auto, Light, Dark.
struct WLThemeButton: View {
    /// Icon only, for a narrow window.
    var compact = false
    @AppStorage(WLTheme.key) private var raw = WLTheme.auto.rawValue

    var body: some View {
        let theme = WLTheme(rawValue: raw) ?? .auto
        Button {
            let n = theme.next
            raw = n.rawValue
            n.apply()
        } label: {
            if compact { Image(systemName: theme.symbol) } else { Label(theme.title, systemImage: theme.symbol) }
        }
        .buttonStyle(WLButtonStyle())
        .help("Theme: \(theme.title). Click to change")
        .accessibilityLabel("Theme: \(theme.title). Change theme")
    }
}
