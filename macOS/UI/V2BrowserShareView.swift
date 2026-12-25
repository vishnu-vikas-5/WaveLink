import SwiftUI
import AppKit

/// Browser page: an iPhone (or any browser) scans the QR code to download shared files or send files here.
struct V2BrowserShareView: View {
    @ObservedObject private var v2 = V2Controller.shared
    @State private var link: String?
    /// The home screen's "Connect iPhone" sheet shows a code straight away.
    var showQrAtStart = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Point the iPhone camera at the code. Both devices must be on the same Wi-Fi. The page is not encrypted, so only use it on a network you trust. Keep the iPhone screen on until it finishes.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Button(link == nil ? "Show QR Code" : "New QR Code") { link = v2.newBrowserLink() }
                Button("Add Files…") { pickFiles() }
                Spacer()
                if link != nil || !v2.webShared.isEmpty {
                    Button("Stop Sharing") { v2.stopBrowserSharing(); link = nil }
                }
            }
            if let url = link, let img = QRCodeGenerator.generateQRCode(from: url) {
                Image(nsImage: img)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 200, height: 200)
                    .padding(10)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 14))
                    .frame(maxWidth: .infinity)
                Text("Works once, for 10 minutes. You will be asked to allow the browser.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if v2.webShared.isEmpty {
                Text("No files shared yet. The iPhone can still send files to this Mac.").font(.caption).foregroundStyle(.secondary)
            } else {
                ForEach(Array(v2.webShared.enumerated()), id: \.offset) { _, name in
                    Text(name).lineLimit(1).truncationMode(.middle)
                }
            }
        }
        .onAppear { if showQrAtStart && link == nil { link = v2.newBrowserLink() } }
    }

    private func pickFiles() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Share"
        if panel.runModal() == .OK { v2.shareWithBrowser(panel.urls) }
    }
}
