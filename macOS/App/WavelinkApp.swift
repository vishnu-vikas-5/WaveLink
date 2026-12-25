import SwiftUI
import UserNotifications
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    static let shared = AppDelegate()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = self
        UNUserNotificationCenter.current().delegate = self
        WLTheme.saved.apply()
    }

    func application(_ sender: NSApplication, openFiles filenames: [String]) {
        let urls = filenames.map { URL(fileURLWithPath: $0) }
        DispatchQueue.main.async {
            AppState.shared.stageFiles(urls)
            NSApp.activate(ignoringOtherApps: true)
        }
        sender.reply(toOpenOrPrint: .success)
    }

    @objc func sendWithWavelinkService(_ pboard: NSPasteboard, userData: String, error: UnsafeMutablePointer<NSString?>) {
        if let urls = pboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL], !urls.isEmpty {
            DispatchQueue.main.async {
                AppState.shared.stageFiles(urls)
                NSApp.activate(ignoringOtherApps: true)
            }
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound, .badge, .list])
    }
}

@main
struct WavelinkApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var appState = AppState.shared

    init() {
        NSApplication.shared.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)

        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, error in
            if granted {
                print("macOS Notification permission granted.")
            }
        }

        // Programmatically update Dock icon at startup to override macOS Dock cache
        let possibleIconPaths = [
            Bundle.main.path(forResource: "AppIcon", ofType: "png"),
            Bundle.main.path(forResource: "AppIcon", ofType: "icns"),
            "/Users/vishnuvikas/Downloads/transfer-app/macOS/Resources/AppIcon.png"
        ]

        for path in possibleIconPaths.compactMap({ $0 }) {
            if FileManager.default.fileExists(atPath: path),
               let iconImg = NSImage(contentsOfFile: path) {
                NSApplication.shared.applicationIconImage = iconImg
                break
            }
        }
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(appState)
                .frame(minWidth: 860, minHeight: 620)
        }

        MenuBarExtra("WaveLink", systemImage: "arrow.triangle.2.circlepath") {
            VStack(alignment: .leading, spacing: 8) {
                Text("WaveLink")
                    .font(.headline)
                Divider()

                Text("Nearby Android Devices:")
                    .font(.caption)
                    .foregroundColor(.secondary)

                if appState.nearbyDevices.isEmpty {
                    Text("Searching for nearby devices...")
                        .font(.caption)
                        .italic()
                } else {
                    ForEach(appState.nearbyDevices) { device in
                        Button(action: {
                            NSApp.activate(ignoringOtherApps: true)
                        }) {
                            HStack {
                                Image(systemName: device.symbolName)
                                Text(device.name)
                            }
                        }
                    }
                }

                Divider()

                Button("Open WaveLink") {
                    NSApp.activate(ignoringOtherApps: true)
                }

                Button("Quit") {
                    NSApplication.shared.terminate(nil)
                }
            }
        }

        Settings {
            SettingsView()
                .environmentObject(appState)
        }
    }
}
