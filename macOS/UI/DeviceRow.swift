import SwiftUI

struct DeviceRow: View {
    let device: Device
    var onSelect: (() -> Void)? = nil

    var body: some View {
        Button(action: {
            onSelect?()
        }) {
            HStack(spacing: 14) {
                // Dashed circle around device icon
                ZStack {
                    Circle()
                        .stroke(Color.primary.opacity(0.5), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                        .frame(width: 44, height: 44)

                    Image(systemName: device.symbolName)
                        .font(.system(size: 20))
                        .foregroundStyle(Color.primary)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(device.name)
                        .font(.system(size: 16, weight: .bold, design: .serif))
                        .foregroundStyle(Color.primary)

                    HStack(spacing: 4) {
                        Text("\(device.host ?? "Local IP") • P2P Ready")
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                            .foregroundStyle(Color.primary.opacity(0.65))
                    }
                }

                Spacer()

                // Sketched Send button matching HTML Web UI
                HStack(spacing: 4) {
                    Text("Send")
                        .font(.system(size: 13, weight: .bold))
                    Text("➔")
                        .font(.system(size: 13, weight: .bold))
                }
                .foregroundStyle(Color.primary)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.primary.opacity(0.08))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color.primary, lineWidth: 1.5)
                )
                .shadow(color: Color.black.opacity(0.2), radius: 2, x: 1, y: 1)
            }
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.primary.opacity(0.04))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Color.primary.opacity(0.18), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }
}
