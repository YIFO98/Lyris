import AppKit
import LyrisKit
import Observation

/// Watches which of the chosen apps (screen recorders, meeting apps) are
/// running. Uses only app launch and quit notices, which need no permission.
@MainActor
@Observable
final class AutoHideMonitor {
    /// Bundle IDs of watched apps that are running now.
    private(set) var running: Set<String> = []

    /// Bundle IDs to look for. Set by the app model from the settings.
    var watched: Set<String> = [] {
        didSet { if watched != oldValue { refresh() } }
    }

    /// Called with a bundle ID when a watched app quits.
    @ObservationIgnored var onQuit: ((String) -> Void)?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    init() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                let bundleID = app?.bundleIdentifier
                let quit = name == NSWorkspace.didTerminateApplicationNotification
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.refresh()
                    if quit, let bundleID, self.watched.contains(bundleID) {
                        self.onQuit?(bundleID)
                    }
                }
            })
        }
    }

    func refresh() {
        let now = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)).intersection(watched)
        if now != running { running = now }
    }

    /// Apps worth offering in Settings: the suggestions, plus watched apps
    /// the user picked themselves.
    static func isInstalled(_ app: WatchedApp) -> Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundleID) != nil
    }
}
