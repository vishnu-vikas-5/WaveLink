import SwiftUI

// The hand-sketched look shared with the website and the other apps: ink borders,
// an offset shadow, serif headings, mono labels. Colours follow light and dark mode.

extension Font {
    static func wlSerif(_ size: CGFloat) -> Font { .system(size: size, weight: .bold, design: .serif) }
    static func wlMono(_ size: CGFloat = 11, weight: Font.Weight = .medium) -> Font { .system(size: size, weight: weight, design: .monospaced) }
}

/// One card style everywhere: solid ink border and an offset shadow. `dashed` is for drop zones and notes.
struct WLCard: ViewModifier {
    var dashed = false
    var padding: CGFloat = 18
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color.primary)
                    .offset(x: dashed ? 0 : 4, y: dashed ? 0 : 4)
                    .opacity(dashed ? 0 : 1)
            )
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color(nsColor: .textBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color.primary, style: StrokeStyle(lineWidth: 2, dash: dashed ? [6, 4] : []))
            )
    }
}

/// Small bordered button with an offset shadow that presses in.
struct WLButtonStyle: ButtonStyle {
    var filled = false
    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        configuration.label
            .font(.system(size: 13, weight: .bold))
            .foregroundStyle(filled ? Color(nsColor: .textBackgroundColor) : Color.primary)
            .padding(.horizontal, 14)
            .frame(height: 34)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(filled ? Color.secondary : Color.primary)
                    .offset(x: pressed ? 0 : 3, y: pressed ? 0 : 3)
            )
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(filled ? Color.primary : Color(nsColor: .textBackgroundColor))
            )
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Color.primary, lineWidth: 2))
            .offset(x: pressed ? 2 : 0, y: pressed ? 2 : 0)
            .animation(.easeOut(duration: 0.12), value: pressed)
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
            DottedGridBackgroundView().ignoresSafeArea()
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
