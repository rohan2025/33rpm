import AppKit

/// Reads and controls the Spotify Mac app over AppleScript. Spotify posts a distributed notification on every
/// track or play/pause change; a slow poll while playing keeps the position right after seeks.
@MainActor
final class SpotifySource {
    static let bundleID = "com.spotify.client"

    /// nil when Spotify is stopped or not running.
    var onUpdate: ((StateUpdate?) -> Void)?

    // NSAppleScript isn't thread-safe; every script runs on this one queue, off the main thread so the
    // first-run Automation prompt doesn't freeze the menu bar.
    private let queue = DispatchQueue(label: "33rpm.spotify")
    private var poll: Timer?

    private nonisolated static let stateSource = """
        tell application "Spotify"
            if player state is stopped then return {}
            set t to current track
            return {player state as string, player position, name of t, artist of t, album of t, artwork url of t, duration of t, id of t}
        end tell
        """

    func start() {
        DistributedNotificationCenter.default().addObserver(forName: .init("com.spotify.client.PlaybackStateChanged"),
                                                            object: nil, queue: .main) { [weak self] note in
            let stopped = note.userInfo?["Player State"] as? String == "Stopped"
            MainActor.assumeIsolated { stopped ? self?.publish(nil) : self?.refresh() }
        }
        refresh()
    }

    func send(_ command: PlayerCommand) {
        let verb: String
        switch command {
        case .playPause: verb = "playpause"
        case .play: verb = "play"
        case .pause: verb = "pause"
        case .next: verb = "next track"
        case .previous: verb = "previous track"
        case .playVideo, .search, .playQueue: return
        }
        run("tell application \"Spotify\" to \(verb)")
    }

    /// Plays a track by its `spotify:track:` URI, opening Spotify if needed.
    func play(uri: String) {
        guard uri.hasPrefix("spotify:"), !uri.contains("\"") else { return }
        // Spotify brings itself to the front on `play track`. Hiding it hands focus back to the previous app;
        // macOS won't let a background app activate another one directly.
        let wasFront = NSWorkspace.shared.frontmostApplication?.bundleIdentifier == Self.bundleID
        run("tell application \"Spotify\" to play track \"\(uri)\"") {
            guard !wasFront else { return }
            NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).first?.hide()
        }
    }

    private func run(_ source: String, then done: (@MainActor () -> Void)? = nil) {
        queue.async {
            _ = NSAppleScript(source: source)?.executeAndReturnError(nil)
            if let done { DispatchQueue.main.async { MainActor.assumeIsolated(done) } }
        }
    }

    private func refresh() {
        // Scripting a closed Spotify would launch it.
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).isEmpty else {
            publish(nil)
            return
        }
        queue.async { [weak self] in
            var error: NSDictionary?
            let result = NSAppleScript(source: Self.stateSource)!.executeAndReturnError(&error)
            let update = error == nil ? Self.parse(result) : nil
            DispatchQueue.main.async { self?.publish(update) }
        }
    }

    private func publish(_ update: StateUpdate?) {
        poll?.invalidate()
        poll = nil
        if update?.isPlaying == true {
            poll = Timer.scheduledTimer(withTimeInterval: 5, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
        }
        onUpdate?(update)
    }

    nonisolated static func parse(_ list: NSAppleEventDescriptor) -> StateUpdate? {
        guard list.numberOfItems == 8 else { return nil }
        func text(_ i: Int) -> String { list.atIndex(i)?.stringValue ?? "" }
        let title = text(3)
        guard !title.isEmpty else { return nil }   // ads have no name
        let track = Track(title: title, artist: text(4), album: text(5),
                          artworkURL: URL(string: text(6)), artworkFallbackURL: nil, spotifyURI: text(8))
        return StateUpdate(track: track,
                           isPlaying: text(1) == "playing",
                           position: list.atIndex(2)?.doubleValue ?? 0,
                           duration: (list.atIndex(7)?.doubleValue ?? 0) / 1000)
    }
}
