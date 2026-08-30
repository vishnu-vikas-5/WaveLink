import SwiftUI

struct DottedGridBackgroundView: View {
    var body: some View {
        Canvas { context, size in
            let spacing: CGFloat = 24
            let dotRadius: CGFloat = 1.2

            let cols = Int(size.width / spacing) + 2
            let rows = Int(size.height / spacing) + 2

            for x in 0...cols {
                for y in 0...rows {
                    let pt = CGPoint(x: CGFloat(x) * spacing, y: CGFloat(y) * spacing)
                    var dotPath = Path()
                    dotPath.addEllipse(in: CGRect(x: pt.x - dotRadius, y: pt.y - dotRadius, width: dotRadius * 2, height: dotRadius * 2))
                    context.fill(dotPath, with: .color(.primary.opacity(0.18)))
                }
            }
        }
    }
}
