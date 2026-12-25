import SwiftUI

struct DeviceRow: View {
    let device: Device
    var onSelect: (() -> Void)? = nil

    private var initials: String {
        let words = device.name.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        let s = words.prefix(2).compactMap { $0.first }.map { String($0) }.joined()
        return s.isEmpty ? "?" : s.uppercased()
    }

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = WLPalette.of(scheme)
        return HStack(spacing: 12) {
            Text(initials)
                .font(.wlMono(12, weight: .bold))
                .frame(width: 36, height: 36)
                .overlay(Circle().strokeBorder(p.ink, lineWidth: 1.5))

            VStack(alignment: .leading, spacing: 1) {
                Text(device.name)
                    .font(.wlSerif(15))
                    .lineLimit(1)
                Text(device.kind.rawValue.uppercased())
                    .font(.wlMono())
                    .foregroundStyle(p.muted)
            }

            Spacer(minLength: 6)

            Button {
                onSelect?()
            } label: {
                HStack(spacing: 5) {
                    Text("Send")
                    Image(systemName: "arrow.right").font(.system(size: 11, weight: .bold))
                }
            }
            .buttonStyle(WLButtonStyle())
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(p.dashed, style: StrokeStyle(lineWidth: 1.5, dash: [5, 3])))
        .contentShape(Rectangle())
        .onTapGesture { onSelect?() }
    }
}
