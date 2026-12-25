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
            WLPaperBackground()
                .ignoresSafeArea()

            if loaded {
                MainScreenBody(
                    ip: appState.localIP,
                    running: runningTransfers,
                    finished: finishedTransfers,
                    devices: appState.nearbyDevices,
                    isTargeted: $isTargeted,
                    onRefresh: { appState.refreshNetwork() },
                    onIPhone: { showIPhone = true },
                    onPairQR: {
                        let payload = "AETHERLINK:HOST=\(appState.localIP);PORT=52341"
                        qrImage = QRCodeGenerator.generateQRCode(from: payload)
                        showQRCode = true
                    },
                    onDirectIP: { showIPConnect = true },
                    onSettings: { showSettings = true },
                    onDrop: { appState.selectedFilesDropped(urls: $0) },
                    onChooseFiles: { openFilePicker() },
                    onSend: { device in
                        if !appState.stagedFiles.isEmpty {
                            appState.sendStagedFilesTo(device: device)
                        } else {
                            selectFilesAndSend(to: device)
                        }
                    },
                    onCancel: { MacTransferManager.shared.cancel(id: $0) },
                    onClear: { appState.clearAllTransfers() }
                ) {
                    if !appState.stagedFiles.isEmpty { stagedFilesCard }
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

}
