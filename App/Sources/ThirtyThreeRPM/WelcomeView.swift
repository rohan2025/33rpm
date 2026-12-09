import AppKit
import SwiftUI

/// First-run setup: for YouTube Music, install the Chrome extension and pair it; Spotify needs no setup.
struct WelcomeView: View {
    @ObservedObject var store: NowPlayingStore
    let token: String
    let done: () -> Void
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 56, height: 56)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Welcome to 33rpm").font(.title2.weight(.semibold))
                    Text("A record player on your desktop for whatever's playing in YouTube Music or Spotify.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Text("Using Spotify? Skip to step 3. Allow 33rpm to control Spotify when macOS asks.")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)

            step(1, "Add the Chrome extension (YouTube Music)",
                 "Add 33rpm Bridge from the Chrome Web Store, then pin it from the puzzle-piece menu in Chrome's toolbar.") {
                Button("Open in Chrome Web Store") { WelcomeView.openExtensionListing() }
            }

            step(2, "Pair it with this Mac",
                 "Click the 33rpm Bridge icon in Chrome's toolbar, paste this token and press Save.") {
                Button(copied ? "Copied" : "Copy Pairing Token") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(token, forType: .string)
                    copied = true
                }
            }

            step(3, "Play something on music.youtube.com or in Spotify",
                 "The turntable on your desktop picks it up within a second. Click the turntable to pause, the Up Next card or the crate to change songs.") {
                Label(statusText, systemImage: isReady ? "checkmark.circle.fill" : "circle.dotted")
                    .foregroundStyle(isReady ? .green : .secondary)
            }

            Text("33rpm lives in the menu bar (the disc icon) and draws on your desktop, behind your windows.")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Text("Everything stays on this Mac (127.0.0.1). No accounts, no analytics.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Done", action: done).keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 520)
    }

    private var isReady: Bool { store.connection == .connected || store.track != nil }

    private var statusText: String {
        if store.connection != .connected, let track = store.track { return "Playing · \(track.title)" }
        return switch store.connection {
        case .connected: store.track.map { "Connected · \($0.title)" } ?? "Connected"
        case .failed(let reason): "Problem: \(reason)"
        default: "Waiting for the extension or Spotify…"
        }
    }

    private func step<Actions: View>(_ n: Int, _ title: String, _ detail: String,
                                     @ViewBuilder actions: () -> Actions) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(n)")
                .font(.headline.monospacedDigit())
                .frame(width: 26, height: 26)
                .background(Circle().fill(Color.accentColor.opacity(0.18)))
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack { actions() }.controlSize(.small)
            }
        }
    }

    static let extensionListing = URL(string: "https://chromewebstore.google.com/detail/33rpm-bridge/biiiggaibbnengablmcboeaehlhmffnj")!

    /// Opens the store page in Chrome (the extension only works there), or the default browser if Chrome isn't installed.
    static func openExtensionListing() {
        guard let chrome = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.Chrome") else {
            NSWorkspace.shared.open(extensionListing)
            return
        }
        NSWorkspace.shared.open([extensionListing], withApplicationAt: chrome, configuration: NSWorkspace.OpenConfiguration())
    }
}
