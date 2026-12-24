import SwiftUI

/// "Speed test" mode: measures the real network speed to another WaveLink device
/// with generated data (no disk), and says whether 20 GB fits in 20 minutes.
struct SpeedTestView: View {
    @EnvironmentObject private var appState: AppState
    @State private var selectedHost: String = ""
    @State private var running = false
    @State private var liveLine: String = ""
    @State private var resultLines: [String] = []
    @State private var errorText: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Speed test").font(.headline)
            Text("Sends test data (nothing from your disk) to another WaveLink device for 30 seconds. Keep WaveLink open on both devices.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Picker("Device", selection: $selectedHost) {
                Text("Choose a device").tag("")
                ForEach(appState.nearbyDevices.filter { $0.host != nil }) { device in
                    Text(device.name).tag(device.host ?? "")
                }
            }
            .disabled(running)

            HStack {
                Button(running ? "Testing…" : "Run 30-second test") { start() }
                    .disabled(running || selectedHost.isEmpty)
                if running { ProgressView().controlSize(.small) }
            }

            if !liveLine.isEmpty { Text(liveLine).font(.caption.monospacedDigit()) }
            ForEach(resultLines, id: \.self) { line in
                Text(line).font(.callout).textSelection(.enabled)
            }
            if let errorText = errorText {
                Text(errorText).font(.callout).foregroundStyle(.red)
            }
            if let last = appState.lastSpeedTestReceived {
                Divider()
                Text("Last test received by this Mac: " + String(format: "%.1f MB/s. ", last.megabytesPerSecond) + last.verdict)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func start() {
        let host = selectedHost
        running = true
        errorText = nil
        resultLines = []
        liveLine = "Starting…"
        DispatchQueue.global(qos: .userInitiated).async {
            let link = WiFiLinkInfo.current()
            do {
                let result = try SpeedTest.run(host: host, seconds: 30) { elapsed, mbps in
                    DispatchQueue.main.async {
                        liveLine = String(format: "%.0f s: sending at %.1f MB/s", elapsed, mbps)
                    }
                }
                DispatchQueue.main.async {
                    running = false
                    liveLine = ""
                    resultLines = [
                        String(format: "Measured: %.1f MB/s (%.0f Mbps), counted by the receiving device.",
                               result.megabytesPerSecond, result.megabytesPerSecond * 8),
                        result.verdict,
                        result.meets10MinuteGoal ? "10-minute goal: met." : "10-minute goal: not met.",
                        "This Mac: " + link.summary + "."
                    ]
                }
            } catch {
                DispatchQueue.main.async {
                    running = false
                    liveLine = ""
                    errorText = error.localizedDescription
                }
            }
        }
    }
}
