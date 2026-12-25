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
    @ObservedObject private var v2 = V2Controller.shared

    var body: some View {
        ZStack {
            DottedGridBackgroundView()
                .ignoresSafeArea()

            VStack(spacing: 0) {
                headerBar
                    .padding(.horizontal, 20)
                    .padding(.vertical, 14)
                    .background(Color.primary.opacity(0.04))

                Divider()
                    .overlay(Color.primary.opacity(0.2))

                ScrollView {
                    HStack(alignment: .top, spacing: 20) {
                        // Left Column (Drop zone, Staged files, Transfers)
                        VStack(spacing: 18) {
                            dropZone

                            if !appState.stagedFiles.isEmpty {
                                stagedFilesCard
                            }

                            activeTransfersSection
                        }
                        .frame(maxWidth: .infinity)

                        // Right Column (Radar, Devices, Security)
                        VStack(spacing: 18) {
                            radarCard

                            nearbyDevicesSection

                            securityBadge
                        }
                        .frame(width: 340)
                    }
                    .padding(20)
                }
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
                        Text("Local IP: \(appState.localIP)")
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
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
                        .font(.system(size: 13, weight: .bold))
                }
                .buttonStyle(.borderedProminent)
                .tint(Color.primary)
                .help("Send and receive with an iPhone: it scans a QR code, no app needed")

                Button {
                    let payload = "AETHERLINK:HOST=\(appState.localIP);PORT=52341"
                    self.qrImage = QRCodeGenerator.generateQRCode(from: payload)
                    self.showQRCode = true
                } label: {
                    Label("Pair QR", systemImage: "qrcode")
                        .font(.system(size: 13, weight: .bold))
                }
                .buttonStyle(.bordered)
                .help("QR code for the WaveLink Android app")

                Button {
                    showIPConnect = true
                } label: {
                    Label("Direct IP", systemImage: "network")
                        .font(.system(size: 13, weight: .bold))
                }
                .buttonStyle(.bordered)

                Button {
                    showSettings = true
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 16))
                        .foregroundStyle(Color.primary)
                }
                .buttonStyle(.plain)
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

    private var activeTransfersSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Transfers & History")
                    .font(.system(size: 16, weight: .bold, design: .serif))
                    .foregroundStyle(Color.primary)
                Spacer()

                if !appState.activeTransfers.isEmpty {
                    Button("Clear Completed") {
                        appState.clearAllTransfers()
                    }
                    .font(.caption.weight(.bold))
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.primary.opacity(0.7))
                }
            }

            if appState.activeTransfers.isEmpty {
                VStack(spacing: 8) {
                    Text("No active transfers yet. Drop files above and tap a device to send them.")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color.primary.opacity(0.5))
                        .multilineTextAlignment(.center)
                        .padding(.vertical, 16)
                }
                .frame(maxWidth: .infinity)
                .padding(14)
                .background(Color.primary.opacity(0.02))
                .cornerRadius(12)
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(Color.primary.opacity(0.12), lineWidth: 1)
                )
            } else {
                ForEach(appState.activeTransfers) { item in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(item.fileName)
                                .font(.subheadline.bold())
                            Spacer()
                            Text(String(format: "%.1f%%", item.fractionComplete * 100))
                                .font(.caption.monospacedDigit())
                        }
                        ProgressView(value: item.fractionComplete)
                            .progressViewStyle(.linear)
                            .tint(Color.primary)
                        HStack {
                            Text("\(formatBytes(item.transferredBytes)) / \(formatBytes(item.totalBytes))")
                                .font(.caption2)
                                .foregroundStyle(Color.primary.opacity(0.6))
                            Spacer()
                            Text(String(format: "%.1f MB/s", item.speedBytesPerSec / 1000000.0))
                                .font(.caption2)
                                .foregroundStyle(Color.primary.opacity(0.6))
                        }
                    }
                    .padding(12)
                    .background(Color.primary.opacity(0.04))
                    .cornerRadius(10)
                }
            }
        }
        .padding(16)
        .background(Color.primary.opacity(0.02))
        .cornerRadius(14)
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(Color.primary.opacity(0.15), lineWidth: 1)
        )
    }

    private var radarCard: some View {
        VStack(spacing: 10) {
            HStack {
                Text("Wi-Fi P2P Radar")
                    .font(.system(size: 15, weight: .bold, design: .serif))
                Spacer()
                HStack(spacing: 6) {
                    Circle()
                        .fill(Color.primary)
                        .frame(width: 6, height: 6)
                    Text("Scanning Wi-Fi")
                        .font(.caption.monospaced())
                        .foregroundStyle(Color.primary.opacity(0.7))
                }
            }

            RadarView()
        }
        .padding(16)
        .background(Color.primary.opacity(0.03))
        .cornerRadius(14)
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(Color.primary.opacity(0.18), lineWidth: 1)
        )
    }

    private var nearbyDevicesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Nearby Devices (Wi-Fi)")
                    .font(.system(size: 15, weight: .bold, design: .serif))
                    .foregroundStyle(Color.primary)
                Spacer()
            }

            if appState.nearbyDevices.isEmpty {
                VStack(spacing: 8) {
                    ProgressView()
                        .scaleEffect(0.8)
                    Text("Searching for devices on same Wi-Fi network...")
                        .font(.caption)
                        .foregroundStyle(Color.primary.opacity(0.6))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 20)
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
        .padding(16)
        .background(Color.primary.opacity(0.02))
        .cornerRadius(14)
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(Color.primary.opacity(0.15), lineWidth: 1)
        )
    }

    private var securityBadge: some View {
        HStack(spacing: 12) {
            Text("🛡️")
                .font(.system(size: 20))
            VStack(alignment: .leading, spacing: 2) {
                Text("Encrypted between WaveLink apps")
                    .font(.system(size: 13, weight: .bold, design: .serif))
                    .foregroundStyle(Color.primary)
                Text("TLS 1.3 after a one-time pairing, straight from device to device. Older 1.x apps still connect, but without encryption.")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.primary.opacity(0.65))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .background(Color.primary.opacity(0.04))
        .cornerRadius(14)
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(Color.primary.opacity(0.2), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
        )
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
