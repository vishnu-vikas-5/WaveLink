import SwiftUI

/// The main window's content: header, drop zone, transfers, devices. It takes plain data and
/// actions, so the app and the screenshot test (Tests/UISnapshotTests.swift) draw the same thing.
struct MainScreenBody<Staged: View>: View {
    var ip: String
    var running: [TransferItem]
    var finished: [TransferItem]
    var devices: [Device]
    @Binding var isTargeted: Bool
    var animate = true
    var onRefresh: () -> Void = {}
    var onIPhone: () -> Void = {}
    var onPairQR: () -> Void = {}
    var onDirectIP: () -> Void = {}
    var onSettings: () -> Void = {}
    var onDrop: ([URL]) -> Void = { _ in }
    var onChooseFiles: () -> Void = {}
    var onSend: (Device) -> Void = { _ in }
    var onCancel: (String) -> Void = { _ in }
    var onClear: () -> Void = {}
    @ViewBuilder var staged: () -> Staged

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = WLPalette.of(scheme)
        VStack(spacing: 0) {
            header
                .padding(.horizontal, 24)
                .padding(.vertical, 14)
                .background(p.card)
            Rectangle().fill(p.ink).frame(height: 2)

            ScrollView {
                HStack(alignment: .top, spacing: 22) {
                    VStack(spacing: 20) {
                        DropZoneView(isTargeted: $isTargeted, onFilesChosen: onDrop, onSelectFiles: onChooseFiles)
                            .rise(0.05, animate)
                        staged()
                        TransfersCard(running: running, finished: finished, onCancel: onCancel, onClear: onClear)
                            .rise(0.27, animate)
                    }
                    .frame(maxWidth: .infinity)

                    VStack(spacing: 20) {
                        LookingCard(found: !devices.isEmpty).rise(0.17, animate)
                        NearbyCard(devices: devices, onSend: onSend).rise(0.39, animate)
                        SecurityNote().rise(0.61, animate)
                    }
                    .frame(width: 340)
                }
                .padding(24)
            }
        }
        .foregroundStyle(p.ink)
        .background(WLPaperBackground())
    }

    private var header: some View {
        let p = WLPalette.of(scheme)
        return HStack {
            HStack(spacing: 14) {
                SketchedLogoView(size: 42)
                VStack(alignment: .leading, spacing: 3) {
                    Text("WaveLink").font(.wlSerif(22))
                    HStack(spacing: 8) {
                        Circle().fill(p.ink).frame(width: 7, height: 7)
                        Text("THIS MAC · ON WI-FI · \(ip)").font(.wlMono(12)).foregroundStyle(p.muted).lineLimit(1).truncationMode(.middle)
                        Button(action: onRefresh) {
                            Image(systemName: "arrow.clockwise").font(.system(size: 11, weight: .semibold))
                        }
                        .buttonStyle(.plain)
                        .help("Refresh local IP")
                    }
                }
            }
            Spacer(minLength: 12)
            // Full labels when the window is wide; icons only for the smaller buttons when it is not.
            ViewThatFits(in: .horizontal) {
                headerButtons(compact: false)
                headerButtons(compact: true)
            }
        }
    }
}

extension MainScreenBody {
    @ViewBuilder func headerButtons(compact: Bool) -> some View {
        HStack(spacing: compact ? 8 : 12) {
            WLThemeButton(compact: compact)
            Button(action: onIPhone) { Label("Connect iPhone", systemImage: "iphone") }
                .buttonStyle(WLButtonStyle(filled: true))
                .help("Send and receive with an iPhone: it scans a QR code, no app needed")
            Button(action: onPairQR) {
                if compact { Image(systemName: "qrcode") } else { Label("Pair QR", systemImage: "qrcode") }
            }
            .buttonStyle(WLButtonStyle())
            .help("QR code for the WaveLink Android app")
            Button(action: onDirectIP) { Text(compact ? "IP" : "Direct IP") }
                .buttonStyle(WLButtonStyle())
                .help("Connect by typing an IP address")
            Button(action: onSettings) { Image(systemName: "gearshape").font(.system(size: 15)) }
                .buttonStyle(WLButtonStyle())
                .help("Settings")
        }
    }
}

private extension View {
    @ViewBuilder func rise(_ delay: Double, _ on: Bool) -> some View {
        if on { wlRise(delay) } else { self }
    }
}

// MARK: - Cards

struct TransfersCard: View {
    var running: [TransferItem]
    var finished: [TransferItem]
    var onCancel: (String) -> Void
    var onClear: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = WLPalette.of(scheme)
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("Transfers").font(.wlSerif(17))
                Spacer()
                Text("SAVED TO DOWNLOADS / WAVELINK").font(.wlMono()).foregroundStyle(p.muted)
            }
            if running.isEmpty && finished.isEmpty {
                Text("Nothing yet. Drop files above, then choose a device.")
                    .font(.system(size: 13)).foregroundStyle(p.muted)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 18)
            }
            // Re-draws every second so the timer ticks.
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                VStack(spacing: 10) {
                    ForEach(running) { item in runningRow(item, p) }
                }
            }
            if !finished.isEmpty {
                HStack {
                    Text("RECENT").font(.wlMono()).foregroundStyle(p.muted)
                    Spacer()
                    Button("Clear history", action: onClear)
                        .buttonStyle(WLButtonStyle())
                        .help("Removes the finished transfers from this list. The files stay in Downloads.")
                }
                VStack(spacing: 0) {
                    ForEach(finished.prefix(30)) { item in finishedRow(item, p) }
                }
            }
        }
        .wlCard()
    }

    private func runningRow(_ item: TransferItem, _ p: WLPalette) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("\(item.direction == .sending ? "Sending" : "Receiving") \(item.fileName)")
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1).truncationMode(.middle)
                Spacer()
                Text("\(bytes(item.transferredBytes)) / \(bytes(item.totalBytes))").font(.wlMono(12))
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 6).fill(p.card)
                    RoundedRectangle(cornerRadius: 6).fill(p.ink)
                        .frame(width: g.size.width * CGFloat(item.fractionComplete))
                        .animation(.easeOut(duration: 0.6), value: item.fractionComplete)
                    RoundedRectangle(cornerRadius: 6).strokeBorder(p.ink, lineWidth: 1.5)
                }
            }
            .frame(height: 10)
            HStack {
                Label { Text(timerText(item)).font(.wlMono(12, weight: .semibold)) }
                    icon: { Image(systemName: "timer").font(.system(size: 11, weight: .semibold)) }
                Spacer()
                if canCancel(item) {
                    Button("Cancel") { onCancel(item.id) }
                        .buttonStyle(WLButtonStyle())
                        .help("Stop this transfer. What arrived so far is deleted on the receiving side.")
                } else {
                    Text("ENCRYPTED · RESUMES IF WI-FI DROPS").font(.wlMono()).foregroundStyle(p.muted)
                }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(p.dashed, style: StrokeStyle(lineWidth: 1.5, dash: [5, 3])))
    }

    /// Encrypted (v2) transfers and iPhone page uploads can be stopped; older 1.x ones cannot yet.
    private func canCancel(_ item: TransferItem) -> Bool {
        if item.direction == .sending { return item.id.hasPrefix("v2_") }
        if item.id.hasPrefix("web-") { return true }
        return item.id.count == 32 && item.id.allSatisfy(\.isHexDigit)
    }

    private func timerText(_ item: TransferItem) -> String {
        var t = "\(clockText(item.elapsedSecs)) · \(String(format: "%.1f", item.speedBytesPerSec / 1e6)) MB/s"
        if let left = item.secsLeft { t += " · ~\(clockText(left)) left" }
        return t
    }

    private func finishedRow(_ item: TransferItem, _ p: WLPalette) -> some View {
        let verb = item.direction == .sending ? "Sent" : "Received"
        let tail: String
        switch item.state {
        case .completed:
            if let took = item.tookSecs {
                tail = "TOOK \(clockText(took)) · \(String(format: "%.1f", item.speedBytesPerSec / 1e6)) MB/s · VERIFIED"
            } else { tail = "DONE" }
        case .cancelled: tail = item.message == nil ? "CANCELLED" : "CANCELLED BY THE OTHER DEVICE"
        default: tail = "DID NOT FINISH"
        }
        return HStack(spacing: 10) {
            Text(item.state == .completed ? "✓" : "✕").font(.wlMono(12, weight: .bold)).frame(width: 14)
            Text("\(verb) \(item.fileName)").font(.system(size: 13)).lineLimit(1).truncationMode(.middle)
            Spacer()
            Text(tail).font(.wlMono()).foregroundStyle(p.muted).lineLimit(1)
        }
        .padding(.vertical, 8)
        .help(item.message ?? "")
        .overlay(alignment: .bottom) { Rectangle().fill(p.dashed.opacity(0.5)).frame(height: 1) }
    }

    private func bytes(_ b: Int64) -> String {
        let f = ByteCountFormatter()
        f.allowedUnits = [.useMB, .useGB]
        f.countStyle = .file
        return f.string(fromByteCount: b)
    }
}

struct LookingCard: View {
    var found: Bool
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let p = WLPalette.of(scheme)
        HStack(spacing: 16) {
            RadarView().frame(width: 74, height: 74)
            VStack(alignment: .leading, spacing: 4) {
                Text(found ? "Ready to send" : "Looking for devices").font(.wlSerif(17))
                Text("Keep WaveLink open on the other device, on this Wi-Fi.")
                    .font(.system(size: 13)).foregroundStyle(p.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .wlCard()
    }
}

struct NearbyCard: View {
    var devices: [Device]
    var onSend: (Device) -> Void
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let p = WLPalette.of(scheme)
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Nearby devices").font(.wlSerif(17))
                Spacer()
                if !devices.isEmpty {
                    Text("\(devices.count) FOUND").font(.wlMono()).foregroundStyle(p.muted)
                }
            }
            if devices.isEmpty {
                Text("No devices yet. They appear here when WaveLink is open on them.")
                    .font(.system(size: 12)).foregroundStyle(p.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 6)
            } else {
                VStack(spacing: 10) {
                    ForEach(devices) { d in DeviceRow(device: d) { onSend(d) } }
                }
            }
        }
        .wlCard()
    }
}

struct SecurityNote: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let p = WLPalette.of(scheme)
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "lock").font(.system(size: 17, weight: .medium)).padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                Text("Encrypted between WaveLink apps").font(.wlSerif(14))
                Text("TLS 1.3 after a one-time pairing, straight from device to device. Older 1.x apps still connect, without encryption.")
                    .font(.system(size: 12)).foregroundStyle(p.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .wlCard(dashed: true, padding: 16)
    }
}
