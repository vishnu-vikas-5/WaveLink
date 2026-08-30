import SwiftUI

struct SketchedLogoView: View {
    var size: CGFloat = 38

    var body: some View {
        ZStack {
            // Dark rounded icon background
            RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
                .fill(Color.primary.opacity(0.08))
                .overlay(
                    RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
                        .stroke(Color.primary, style: StrokeStyle(lineWidth: 1.5, dash: [4, 2]))
                )
                .frame(width: size, height: size)

            // Phone-to-laptop wave link drawing
            Canvas { context, canvasSize in
                let w = canvasSize.width
                let h = canvasSize.height

                // Outer circular ring
                var ringPath = Path()
                ringPath.addEllipse(in: CGRect(x: w * 0.1, y: h * 0.1, width: w * 0.8, height: h * 0.8))
                context.stroke(ringPath, with: .color(.primary.opacity(0.4)), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))

                // Top Wi-Fi arc
                var topArc = Path()
                topArc.addArc(center: CGPoint(x: w * 0.5, y: h * 0.45), radius: w * 0.25, startAngle: .degrees(220), endAngle: .degrees(320), clockwise: false)
                context.stroke(topArc, with: .color(.primary), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))

                // Bottom Wi-Fi arc
                var bottomArc = Path()
                bottomArc.addArc(center: CGPoint(x: w * 0.5, y: h * 0.55), radius: w * 0.25, startAngle: .degrees(40), endAngle: .degrees(140), clockwise: false)
                context.stroke(bottomArc, with: .color(.primary), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))

                // Left Phone outline
                let phoneRect = CGRect(x: w * 0.2, y: h * 0.35, width: w * 0.18, height: h * 0.32)
                let phonePath = Path(roundedRect: phoneRect, cornerRadius: 3)
                context.stroke(phonePath, with: .color(.primary), style: StrokeStyle(lineWidth: 1.8))

                // Right Laptop screen outline
                let laptopRect = CGRect(x: w * 0.62, y: h * 0.38, width: w * 0.22, height: h * 0.20)
                let laptopPath = Path(roundedRect: laptopRect, cornerRadius: 2)
                context.stroke(laptopPath, with: .color(.primary), style: StrokeStyle(lineWidth: 1.8))

                // Laptop base
                var laptopBase = Path()
                laptopBase.move(to: CGPoint(x: w * 0.58, y: h * 0.60))
                laptopBase.addLine(to: CGPoint(x: w * 0.88, y: h * 0.60))
                context.stroke(laptopBase, with: .color(.primary), style: StrokeStyle(lineWidth: 2, lineCap: .round))

                // Connecting S-Wave Ribbon
                var ribbonPath = Path()
                ribbonPath.move(to: CGPoint(x: w * 0.28, y: h * 0.50))
                ribbonPath.addCurve(
                    to: CGPoint(x: w * 0.68, y: h * 0.48),
                    control1: CGPoint(x: w * 0.40, y: h * 0.62),
                    control2: CGPoint(x: w * 0.54, y: h * 0.36)
                )
                context.stroke(ribbonPath, with: .color(.primary), style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
            }
            .frame(width: size * 0.85, height: size * 0.85)
        }
    }
}
