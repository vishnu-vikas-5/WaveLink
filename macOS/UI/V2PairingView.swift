import SwiftUI

/// Pairing for protocol v2: shows this Mac's PIN and the trusted devices.
struct V2PairingView: View {
    @ObservedObject private var v2 = V2Controller.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Encrypted transfers need a one-time pairing. On the other device, choose this Mac and type this PIN, then check that both screens show the same code.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Text(V2SAS.display(v2.pin))
                    .font(.system(size: 26, weight: .semibold, design: .monospaced))
                    .textSelection(.enabled)
                Spacer()
                Button("New PIN") { v2.newPairingPin() }
            }
            if !v2.ready {
                Text("The secure receiver is not running; only the older, unencrypted mode works.").font(.caption).foregroundStyle(.red)
            }
            ForEach(v2.trusted, id: \.fingerprint) { d in
                HStack {
                    Text(d.deviceName)
                    Spacer()
                    Button("Forget") { v2.forget(d) }
                }
            }
            if let n = v2.notice {
                Text(n).font(.caption).foregroundStyle(.orange)
                Button("Dismiss") { v2.notice = nil }
            }
        }
    }
}
