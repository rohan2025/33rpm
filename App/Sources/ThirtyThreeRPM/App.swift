import AppKit
import SwiftUI

@main
struct ThirtyThreeRPMApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        Snapshot.runIfRequested()
    }

    var body: some Scene {
        MenuBarExtra {
            MenuBarContent(store: appDelegate.store,
                           settings: appDelegate.settings,
                           displays: appDelegate.displays,
                           loginItem: appDelegate.loginItem,
                           copyToken: appDelegate.copyToken,
                           showDebugWindow: appDelegate.showDebugWindow,
                           showSettings: appDelegate.showSettings,
                           showWelcome: appDelegate.showWelcome)
        } label: {
            Image(systemName: "opticaldisc")
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let store = NowPlayingStore()
    let settings = AppSettings()
    let displays = DisplayCatalog()
    let loginItem = LoginItem()
    lazy var sceneRuntime = SceneRuntime(settings: settings)
    let history = HistoryStore()
    let token = PairingToken.loadOrCreate()

    private var server: NowPlayingServer?
    private let spotify = SpotifySource()

    /// Where music can come from. The one that most recently started playing drives the turntable.
    private enum Source { case browser, spotify }
    private var active: Source?
    private var latest: [Source: StateUpdate] = [:]
    private var queues: [Source: [QueueItem]] = [:]
    private var desktopWindow: DesktopWindowController?
    private var debugWindow: NSWindow?
    private var settingsWindow: NSWindow?
    private var welcomeWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Menu bar only, no Dock icon. The bundle sets LSUIElement; this covers `swift run`.
        NSApp.setActivationPolicy(.accessory)

        // Opening a second copy (say, another 33rpm.app found by Spotlight) hands over to the one already running.
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
            .filter { $0 != NSRunningApplication.current }
        if !others.isEmpty {
            DistributedNotificationCenter.default().postNotificationName(Self.showRequest, object: nil,
                                                                         deliverImmediately: true)
            NSApp.terminate(nil)
            return
        }
        DistributedNotificationCenter.default().addObserver(forName: Self.showRequest, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.showYourself() }
        }

        let server = NowPlayingServer(token: token)
        server.onEvent = { [weak self] event in self?.handle(event) }
        store.commandSink = { [weak self] command, extra in
            guard let self else { return }
            switch self.active {
            case .spotify: self.spotify.send(command)
            case .browser, nil: self.server?.send(command: command, extra: extra)
            }
        }
        server.start()
        self.server = server
        spotify.onUpdate = { [weak self] update in self?.receive(update, from: .spotify) }
        spotify.start()
        history.record(from: store)

        if !UserDefaults.standard.bool(forKey: "didShowWelcome") {
            UserDefaults.standard.set(true, forKey: "didShowWelcome")
            showWelcome()
        }

        let desktop = DesktopWindowController(store: store, settings: settings, runtime: sceneRuntime, history: history)
        desktop.playSpotify = { [weak self] uri in self?.spotify.play(uri: uri) }
        desktop.update()
        desktopWindow = desktop
    }

    private static let showRequest = Notification.Name("com.rohanverma.33rpm.show")

    /// Opening 33rpm again (Spotlight, Finder, Launchpad) brings the turntable back if it was hidden and opens
    /// the Setup Guide, since a menu bar app has no window of its own to show.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showYourself()
        return false
    }

    func showYourself() {
        settings.isVisible = true
        showWelcome()
    }

    func copyToken() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(token, forType: .string)
    }

    func showWelcome() {
        if welcomeWindow == nil {
            let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable],
                                  backing: .buffered, defer: false)
            window.title = "Set up 33rpm"
            window.isReleasedWhenClosed = false
            // Show up on whatever Space is active, even over a full-screen app, instead of behind it.
            window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            window.contentView = NSHostingView(rootView: WelcomeView(store: store, token: token) { [weak window] in
                window?.close()
            })
            if let size = window.contentView?.fittingSize { window.setContentSize(size) }
            window.center()
            welcomeWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        welcomeWindow?.makeKeyAndOrderFront(nil)
        welcomeWindow?.orderFrontRegardless()
    }

    func showSettings() {
        if settingsWindow == nil {
            let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable],
                                  backing: .buffered, defer: false)
            window.title = "33rpm Settings"
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: SettingsView(settings: settings, loginItem: loginItem))
            window.center()
            settingsWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    func showDebugWindow() {
        if debugWindow == nil {
            let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .miniaturizable],
                                  backing: .buffered, defer: false)
            window.title = "33rpm"
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: DebugNowPlayingView(store: store, token: token))
            window.center()
            debugWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        debugWindow?.makeKeyAndOrderFront(nil)
    }

    private func handle(_ event: NowPlayingServer.Event) {
        switch event {
        case .listening:
            if store.connection != .connected { store.connection = .waiting }
        case .failed(let reason):
            store.connection = .failed(reason)
        case .connected:
            store.connection = .connected
        case .disconnected:
            store.connection = .waiting
            receive(nil, from: .browser)
        case .state(let update):
            receive(update, from: .browser)
        case .queue(let items):
            queues[.browser] = items
            if active == .browser { store.setQueue(items) }
        case .idle:
            receive(nil, from: .browser)
        }
    }

    private func receive(_ update: StateUpdate?, from source: Source) {
        latest[source] = update
        if update == nil { queues[source] = nil }
        if update?.isPlaying == true || active == nil {
            active = update == nil ? nil : source
        } else if active == source && update == nil {
            let playing = latest.first { $0.value.isPlaying }
            active = (playing ?? latest.first).map { $0.0 }
        }
        guard let active, let current = latest[active] else {
            store.setIdle()
            return
        }
        store.apply(current)
        store.setQueue(queues[active] ?? [])
    }
}
