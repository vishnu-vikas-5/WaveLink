import SwiftUI
import AppKit

/// Browser page: an iPhone (or any browser) scans the QR code to download shared files or send files here.
struct V2BrowserShareView: View {
    @ObservedObject private var v2 = V2Controller.shared
    @State private var link: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Scan the code with the iPhone camera. Both devices must be on the same Wi-Fi. The page is not encrypted, so only use it on a network you trust. Keep the iPhone screen on until it finishes.")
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
                    .frame(width: 180, height: 180)
                Text("Works once, for 10 minutes. You will be asked to allow the browser.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if v2.webShared.isEmpty {
                Text("No files shared yet. The browser can still send files to this Mac.").font(.caption).foregroundStyle(.secondary)
            } else {
                ForEach(Array(v2.webShared.enumerated()), id: \.offset) { _, name in
                    Text(name).lineLimit(1).truncationMode(.middle)
                }
            }
        }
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
