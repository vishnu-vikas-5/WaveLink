import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .trailing, spacing: 16) {
            HStack {
                Text("Settings")
                    .font(.title2.bold())
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            Form {
                Section("General") {
                    TextField("Device name", text: $appState.deviceName)
                    Toggle("Start at login", isOn: $appState.startAtLogin)
                    Toggle("Run in menu bar", isOn: $appState.runInMenuBar)
                }

                Section("Transfers") {
                    Toggle("Automatically accept transfers from trusted devices",
                           isOn: $appState.autoAcceptFromTrusted)
                }

                Section("Pair a device") {
                    V2PairingView()
                }

                Section("Share with an iPhone or any browser") {
                    V2BrowserShareView()
                }

                Section("Network") {
                    SpeedTestView()
                }
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button("Done") {
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 480, height: 780)
    }
}

#if DEBUG
struct SettingsView_Previews: PreviewProvider {
    static var previews: some View {
        SettingsView().environmentObject(AppState())
    }
}
#endif
