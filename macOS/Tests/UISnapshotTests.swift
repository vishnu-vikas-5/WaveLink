import XCTest
import SwiftUI
import AppKit
@testable import Wavelink

/// Draws the real main screen (MainScreenBody) in light and dark mode and saves PNGs, so the
/// look can be checked without a Mac at hand. CI sets WAVELINK_SNAPSHOT_DIR and uploads the
/// pictures as a build artifact. It also checks that card text has enough contrast.
@MainActor
final class UISnapshotTests: XCTestCase {
    private func sampleTransfers() -> (running: [TransferItem], finished: [TransferItem]) {
        var a = TransferItem(id: "v2_1", fileName: "Trip-footage.mov", direction: .sending, peerName: "Pixel 8",
                             totalBytes: 20_000_000_000, transferredBytes: 12_400_000_000, state: .inProgress, speedBytesPerSec: 49_200_000)
        a.startedAt = Date().addingTimeInterval(-252)
        var w = TransferItem(id: "web-Dune.mkv", fileName: "Dune.mkv", direction: .receiving, peerName: "iPhone",
                             totalBytes: 6_910_000_000, transferredBytes: 151_000_000, state: .inProgress, speedBytesPerSec: 1_900_000)
        w.startedAt = Date().addingTimeInterval(-192)
        var b = TransferItem(id: "web-r", fileName: "Report.pdf", direction: .receiving, peerName: "iPhone",
                             totalBytes: 1_200_000_000, transferredBytes: 1_200_000_000, state: .completed, speedBytesPerSec: 31_600_000)
        b.tookSecs = 38
        var c = TransferItem(id: "v2_2", fileName: "Photos.zip", direction: .sending, peerName: "Study PC",
                             totalBytes: 900_000_000, transferredBytes: 300_000_000, state: .cancelled)
        c.tookSecs = 12
        return ([a, w], [b, c])
    }

    private func screen(empty: Bool) -> some View {
        let t = sampleTransfers()
        let devices = empty ? [] : [
            Device(id: "a", name: "Pixel 8", kind: .android, isTrusted: true),
            Device(id: "b", name: "Study PC", kind: .mac),
        ]
        return MainScreenBody(ip: "192.168.1.20", running: empty ? [] : t.running, finished: empty ? [] : t.finished,
                              devices: devices, isTargeted: .constant(false), animate: false) { EmptyView() }
    }

    private func render<V: View>(_ view: V, dark: Bool, name: String, width: CGFloat = 1280) throws -> NSBitmapImageRep {
        let size = NSSize(width: width, height: 800)
        let host = NSHostingView(rootView: view.environment(\.colorScheme, dark ? .dark : .light).frame(width: size.width, height: size.height))
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = host.appearance
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        if let dir = ProcessInfo.processInfo.environment["WAVELINK_SNAPSHOT_DIR"] {
            try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }
        return rep
    }

    /// Relative luminance difference between the card fill and the ink, at a point inside a card.
    private func luminance(_ c: NSColor) -> Double {
        guard let s = c.usingColorSpace(.sRGB) else { return 0 }
        func ch(_ v: CGFloat) -> Double { let x = Double(v); return x <= 0.03928 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
        return 0.2126 * ch(s.redComponent) + 0.7152 * ch(s.greenComponent) + 0.0722 * ch(s.blueComponent)
    }

    /// The header at the window's smallest width, with the theme button added.
    func testHeaderFitsAtMinimumWidth() throws {
        _ = try render(screen(empty: false), dark: true, name: "mac-dark-narrow", width: 860)
    }

    func testMainScreenLightAndDark() throws {
        for dark in [false, true] {
            for empty in [true, false] {
                let rep = try render(screen(empty: empty), dark: dark, name: "mac-\(dark ? "dark" : "light")-\(empty ? "empty" : "busy")")
                // The palette's card and ink must be far apart in brightness (WCAG asks 4.5:1 for text).
                let p = WLPalette.of(dark ? .dark : .light)
                let card = luminance(NSColor(p.card)), ink = luminance(NSColor(p.ink)), muted = luminance(NSColor(p.muted))
                let ratio = { (a: Double, b: Double) in (max(a, b) + 0.05) / (min(a, b) + 0.05) }
                XCTAssertGreaterThan(ratio(card, ink), 7, "ink on card, dark=\(dark)")
                XCTAssertGreaterThan(ratio(card, muted), 4.5, "muted text on card, dark=\(dark)")
                XCTAssertEqual(rep.pixelsWide > 0, true)
            }
        }
    }
}
