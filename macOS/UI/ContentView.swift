import SwiftUI
import AppKit

struct ContentView: View {
    @EnvironmentObject var appState: AppState
    @State private var isTargeted: Bool = false
    @State private var showSettings: Bool = false
    @State private var showIPConnect: Bool = false
    @State private var showQRCode: Bool = false
    @State private var showIPhone: Bool = false
    @State private var ipInput: String = ""
    @State private var qrImage: NSImage? = nil
    @State private var loaded = false
    @ObservedObject private var v2 = V2Controller.shared

    var body: some View {
        ZStack {
            DottedGridBackgroundView()
                .ignoresSafeArea()

            VStack(spacing: 0) {
                headerBar
                    .padding(.horizontal, 24)
                    .padding(.vertical, 14)
                    .background(Color(nsColor: .textBackgroundColor))

                Rectangle().fill(Color.primary).frame(height: 2)

                if loaded {
                    ScrollView {
                        HStack(alignment: .top, spacing: 22) {
                            // Left column: drop zone, staged files, transfers
                            VStack(spacing: 20) {
                                dropZone.wlRise(0.05)

                                if !appState.stagedFiles.isEmpty {
                                    stagedFilesCard
                                }

                                activeTransfersSection.wlRise(0.27)
                            }
                            .frame(maxWidth: .infinity)

                            // Right column: looking for devices, devices, security note
                            VStack(spacing: 20) {
                                radarCard.wlRise(0.17)

                                nearbyDevicesSection.wlRise(0.39)

                                securityBadge.wlRise(0.61)
                            }
                            .frame(width: 340)
                        }
                        .padding(24)
                    }
                } else {
                    Spacer()
                }
            }

            if !loaded {
                WLLaunchLoader(done: $loaded)
                    .transition(.opacity.combined(with: .scale(scale: 1.02)))
                    .zIndex(1)
            }
        }
        .frame(minWidth: 860, minHeight: 620)
        .sheet(isPresented: $showSettings) {
            SettingsView()
        }
        .sheet(isPresented: $showIPConnect) {
            ipConnectDialog
        }
        .sheet(isPresented: $showQRCode) {
            qrCodeDialog
        }
        .sheet(isPresented: $showIPhone) {
            iPhoneSheet
        }
        // Warnings and errors from transfers (2.4 GHz, not enough space, network blocks devices...)
        // used to show only inside Settings; show them where people are looking.
        .alert("WaveLink", isPresented: Binding(get: { v2.notice != nil && !showSettings },
                                                set: { if !$0 { v2.notice = nil } })) {
            Button("OK") { v2.notice = nil }
        } message: {
            Text(v2.notice ?? "")
        }
    }

    private var headerBar: some View {
        HStack {
            HStack(spacing: 14) {
                SketchedLogoView(size: 42)

                VStack(alignment: .leading, spacing: 3) {
                    Text("WaveLink")
                        .font(.system(size: 22, weight: .bold, design: .serif))
                        .foregroundStyle(Color.primary)
                    HStack(spacing: 8) {
                        Circle()
                            .fill(Color.primary)
                            .frame(width: 7, height: 7)
                        Text("THIS MAC · ON WI-FI · \(appState.localIP)")
                            .font(.wlMono(12))
                            .foregroundStyle(Color.primary.opacity(0.65))

                        Button {
                            appState.refreshNetwork()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Color.primary)
                        }
                        .buttonStyle(.plain)
                        .help("Refresh local IP")
                    }
                }
            }
            Spacer()

            HStack(spacing: 10) {
                Button {
                    showIPhone = true
                } label: {
                    Label("Connect iPhone", systemImage: "iphone")
                }
                .buttonStyle(WLButtonStyle(filled: true))
                .help("Send and receive with an iPhone: it scans a QR code, no app needed")

                Button {
                    let payload = "AETHERLINK:HOST=\(appState.localIP);PORT=52341"
                    self.qrImage = QRCodeGenerator.generateQRCode(from: payload)
                    self.showQRCode = true
                } label: {
                    Label("Pair QR", systemImage: "qrcode")
                }
                .buttonStyle(WLButtonStyle())
                .help("QR code for the WaveLink Android app")

                Button {
                    showIPConnect = true
                } label: {
                    Text("Direct IP")
                }
                .buttonStyle(WLButtonStyle())

                Button {
                    showSettings = true
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 15))
                }
                .buttonStyle(WLButtonStyle())
                .help("Settings")
            }
        }
    }

    private var iPhoneSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Connect an iPhone", systemImage: "iphone")
                    .font(.title2.bold())
                Spacer()
                Button { showIPhone = false } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 20)).foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            V2BrowserShareView(showQrAtStart: true)
            HStack {
                Spacer()
                Button("Done") { showIPhone = false }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 420)
    }

    private var dropZone: some View {
        DropZoneView(isTargeted: $isTargeted) { urls in
            appState.selectedFilesDropped(urls: urls)
        } onSelectFiles: {
            openFilePicker()
        }
    }

    private var stagedFilesCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Staged Files (\(appState.stagedFiles.count))")
                    .font(.system(size: 15, weight: .bold, design: .serif))
                Spacer()
                Button {
                    appState.clearStagedFiles()
                } label: {
                    Text("Clear All")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.primary.opacity(0.7))
                }
                .buttonStyle(.plain)
            }

            VStack(alignment: .leading, spacing: 6) {
                ForEach(appState.stagedFiles.prefix(4), id: \.self) { url in
                    HStack {
                        Image(systemName: "doc.text.fill")
                            .foregroundStyle(Color.primary)
                        Text(url.lastPathComponent)
                            .font(.subheadline)
                            .lineLimit(1)
                    }
                    .padding(8)
                    .background(Color.primary.opacity(0.04))
                    .cornerRadius(6)
                }
            }

            if let targetDevice = appState.nearbyDevices.first {
                Button {
                    appState.sendStagedFilesTo(device: targetDevice)
                } label: {
                    HStack {
                        Image(systemName: "paperplane.fill")
                        Text("Send Files to \(targetDevice.name)")
                            .font(.system(size: 13, weight: .bold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent)
                .tint(Color.primary)
            } else {
                Button {
                    showIPConnect = true
                } label: {
                    HStack {
                        Image(systemName: "network")
                        Text("Enter Device IP to Send")
                            .font(.system(size: 13, weight: .bold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent)
                .tint(Color.primary)
            }
        }
        .padding(16)
        .background(Color.primary.opacity(0.03))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(Color.primary.opacity(0.2), style: StrokeStyle(lineWidth: 1.5, dash: [4, 2]))
        )
        .cornerRadius(14)
    }

    /// Running transfers first, then the finished ones (newest first).
    private var runningTransfers: [TransferItem] { appState.activeTransfers.filter { $0.state == .inProgress } }
    private var finishedTransfers: [TransferItem] {
        let ended = appState.activeTransfers.filter { $0.state != .inProgress } + appState.transferHistory
        var seen = Set<String>()
        return ended.filter { seen.insert($0.id).inserted }.sorted { $0.timestamp > $1.timestamp }
    }

    private var activeTransfersSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("Transfers").font(.wlSerif(17))
                Spacer()
                Text("SAVED TO DOWNLOADS / WAVELINK").font(.wlMono()).foregroundStyle(.secondary)
            }

            if runningTransfers.isEmpty && finishedTransfers.isEmpty {
                Text("Nothing yet. Drop files above, then choose a device.")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 18)
            }

            // Re-draws every second so the timer ticks.
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                VStack(spacing: 10) {
                    ForEach(runningTransfers) { item in runningRow(item) }
                }
            }

            if !finishedTransfers.isEmpty {
                HStack {
                    Text("RECENT").font(.wlMono()).foregroundStyle(.secondary)
                    Spacer()
                    Button("CLEAR") { appState.clearAllTransfers() }
                        .font(.wlMono())
                        .buttonStyle(.plain)
                        .underline()
                }
                VStack(spacing: 0) {
                    ForEach(finishedTransfers.prefix(30)) { item in finishedRow(item) }
                }
            }
        }
        .wlCard()
    }

    private func runningRow(_ item: TransferItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("\(item.direction == .sending ? "Sending" : "Receiving") \(item.fileName)")
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Text("\(formatBytes(item.transferredBytes)) / \(formatBytes(item.totalBytes))")
                    .font(.wlMono(12)).foregroundStyle(.primary.opacity(0.8))
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor))
                    RoundedRectangle(cornerRadius: 6).fill(Color.primary)
                        .frame(width: g.size.width * CGFloat(item.fractionComplete))
                        .animation(.easeOut(duration: 0.6), value: item.fractionComplete)
                    RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary, lineWidth: 1.5)
                }
            }
            .frame(height: 10)
            HStack {
                Label {
                    Text(timerText(item)).font(.wlMono(12, weight: .semibold))
                } icon: {
                    Image(systemName: "timer").font(.system(size: 11, weight: .semibold))
                }
                Spacer()
                if canCancel(item) {
                    Button("Cancel") { MacTransferManager.shared.cancel(id: item.id) }
                        .buttonStyle(WLButtonStyle())
                        .controlSize(.small)
                        .help("Stop this transfer. What arrived so far is deleted on the receiving side.")
                }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.secondary, style: StrokeStyle(lineWidth: 1.5, dash: [5, 3])))
    }

    /// Encrypted (v2) transfers can be stopped; browser and older 1.x transfers cannot yet.
    private func canCancel(_ item: TransferItem) -> Bool {
        if item.direction == .sending { return item.id.hasPrefix("v2_") }
        return item.id.count == 32 && item.id.allSatisfy(\.isHexDigit)
    }

    private func timerText(_ item: TransferItem) -> String {
        var t = "\(clockText(item.elapsedSecs)) · \(String(format: "%.1f", item.speedBytesPerSec / 1e6)) MB/s"
        if let left = item.secsLeft { t += " · ~\(clockText(left)) left" }
        return t
    }

    private func finishedRow(_ item: TransferItem) -> some View {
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
            Text(tail).font(.wlMono()).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(.vertical, 8)
        .help(item.message ?? "")
        .overlay(alignment: .bottom) { Rectangle().fill(Color.secondary.opacity(0.25)).frame(height: 1) }
    }

    private var radarCard: some View {
        HStack(spacing: 16) {
            RadarView().frame(width: 74, height: 74)
            VStack(alignment: .leading, spacing: 4) {
                Text(appState.nearbyDevices.isEmpty ? "Looking for devices" : "Ready to send").font(.wlSerif(17))
                Text("Keep WaveLink open on the other device, on this Wi-Fi.")
                    .font(.system(size: 13)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .wlCard()
    }

    private var nearbyDevicesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Nearby devices").font(.wlSerif(17))
                Spacer()
                if !appState.nearbyDevices.isEmpty {
                    Text("\(appState.nearbyDevices.count) FOUND").font(.wlMono()).foregroundStyle(.secondary)
                }
            }

            if appState.nearbyDevices.isEmpty {
                Text("No devices yet. They appear here when WaveLink is open on them.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            } else {
                VStack(spacing: 10) {
                    ForEach(appState.nearbyDevices) { device in
                        DeviceRow(device: device) {
                            if !appState.stagedFiles.isEmpty {
                                appState.sendStagedFilesTo(device: device)
                            } else {
                                selectFilesAndSend(to: device)
                            }
                        }
                    }
                }
            }
        }
        .wlCard()
    }

    private var securityBadge: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "lock")
                .font(.system(size: 17, weight: .medium))
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                Text("Encrypted between WaveLink apps").font(.wlSerif(14))
                Text("TLS 1.3 after a one-time pairing, straight from device to device. Older 1.x apps still connect, without encryption.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .wlCard(dashed: true, padding: 16)
    }

    private var ipConnectDialog: some View {
        VStack(spacing: 16) {
            Text("Connect Device by IP")
                .font(.system(size: 16, weight: .bold, design: .serif))
            Text("Enter the local IP address of your phone:")
                .font(.subheadline)
                .foregroundStyle(Color.primary.opacity(0.7))

            TextField("e.g. 192.168.1.15", text: $ipInput)
                .textFieldStyle(.roundedBorder)
                .frame(width: 250)

            HStack {
                Button("Cancel") {
                    showIPConnect = false
                }
                Button("Connect & Send") {
                    if !ipInput.isEmpty {
                        let dev = Device(id: ipInput, name: "Phone (\(ipInput))", kind: .android, status: .available, host: ipInput, port: 52341)
                        if !appState.stagedFiles.isEmpty {
                            appState.sendStagedFilesTo(device: dev)
                        } else {
                            selectFilesAndSend(to: dev)
                        }
                        showIPConnect = false
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(Color.primary)
            }
        }
        .padding()
        .frame(width: 320)
    }

    private var qrCodeDialog: some View {
        VStack(spacing: 16) {
            Text("Scan with the WaveLink Android app")
                .font(.system(size: 16, weight: .bold, design: .serif))

            if let img = qrImage {
                Image(nsImage: img)
                    .resizable()
                    .interpolation(.none)
                    .scaledToFit()
                    .frame(width: 190, height: 190)
                    .padding(8)
                    .background(Color.white)
                    .cornerRadius(8)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color.primary, lineWidth: 1)
                    )
            }

            Text("For an iPhone, use Connect iPhone instead.")
                .font(.caption)
                .foregroundStyle(Color.primary.opacity(0.7))

            Button("Done") {
                showQRCode = false
            }
            .buttonStyle(.borderedProminent)
            .tint(Color.primary)
        }
        .padding()
        .frame(width: 280, height: 330)
    }

    private func openFilePicker() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        if panel.runModal() == .OK {
            appState.selectedFilesDropped(urls: panel.urls)
        }
    }

    private func selectFilesAndSend(to device: Device) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        if panel.runModal() == .OK {
            appState.selectedFilesDropped(urls: panel.urls)
            appState.sendStagedFilesTo(device: device)
        }
    }

    private func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useMB, .useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }
}
