import SwiftUI

struct RadarView: View {
    var body: some View {
        TimelineView(.animation) { timeline in
            let date = timeline.date
            let timeInterval = date.timeIntervalSince1970
            let angle = (timeInterval.truncatingRemainder(dividingBy: 3.0) / 3.0) * 360.0

            ZStack {
                Canvas { context, size in
                    let w = size.width
                    let h = size.height
                    let center = CGPoint(x: w / 2, y: h / 2)
                    let maxRadius = min(w, h) * 0.44

                    // Concentric hand-sketched radar rings (scaled to fit inside container)
                    for factor in [0.35, 0.65, 1.0] {
                        let radius = maxRadius * factor
                        var circlePath = Path()
                        circlePath.addEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
                        context.stroke(circlePath, with: .color(.primary.opacity(0.35)), style: StrokeStyle(lineWidth: 1.2, dash: [4, 4]))
                    }

                    // Central node dot
                    var centerDot = Path()
                    centerDot.addEllipse(in: CGRect(x: center.x - 5, y: center.y - 5, width: 10, height: 10))
                    context.fill(centerDot, with: .color(.primary))

                    // Peer node dots on radar
                    let peerOffsets = [
                        (angleOffset: 0.8, distFactor: 0.55),
                        (angleOffset: 2.4, distFactor: 0.90),
                        (angleOffset: 4.2, distFactor: 0.75)
                    ]

                    for pt in peerOffsets {
                        let px = center.x + CGFloat(cos(pt.angleOffset)) * maxRadius * pt.distFactor
                        let py = center.y + CGFloat(sin(pt.angleOffset)) * maxRadius * pt.distFactor

                        var pDot = Path()
                        pDot.addEllipse(in: CGRect(x: px - 4, y: py - 4, width: 8, height: 8))
                        context.fill(pDot, with: .color(.primary))

                        var pRing = Path()
                        pRing.addEllipse(in: CGRect(x: px - 9, y: py - 9, width: 18, height: 18))
                        context.stroke(pRing, with: .color(.primary.opacity(0.7)), style: StrokeStyle(lineWidth: 1.2))
                    }

                    // Rotating Radar Sweep Beam Line
                    let beamAngleRad = angle * .pi / 180.0
                    var beamPath = Path()
                    beamPath.move(to: center)
                    beamPath.addLine(to: CGPoint(
                        x: center.x + CGFloat(cos(beamAngleRad)) * maxRadius,
                        y: center.y + CGFloat(sin(beamAngleRad)) * maxRadius
                    ))
                    context.stroke(beamPath, with: .color(.primary.opacity(0.85)), style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}
