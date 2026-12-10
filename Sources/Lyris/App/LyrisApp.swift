import AppKit
import LyrisKit
import SwiftUI

@main
struct LyrisApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        // Before anything builds a string.
        AppLanguage.applyAtLaunch()
    }

    var body: some Scene {
        MenuBarExtra {
            MenuBarView(model: AppModel.shared)
        } label: {
            MenuBarLabel(model: AppModel.shared)
        }
        .menuBarExtraStyle(.window)
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button(tr("设置…", "Settings…")) {
                    AppModel.shared.openSettings()
                }
                .keyboardShortcut(",", modifiers: .command)
            }
        }
    }
}

enum AppRelauncher {
    /// Quits and opens Lyris again once this process is gone, so the new
    /// one never competes with the old for hotkeys or the menu bar.
    @MainActor
    static func relaunch() {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = [
            "-c",
            "while kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do sleep 0.1; done; open \"$0\"",
            Bundle.main.bundlePath,
        ]
        do {
            try task.run()
            NSApp.terminate(nil)
        } catch {
            NSSound.beep()
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// The app in front before a `lyris://` link brought Lyris forward.
    private var previousApp: NSRunningApplication?
    private var activationObserver: NSObjectProtocol?
    private var windowObservers: [NSObjectProtocol] = []

    func applicationWillFinishLaunching(_ notification: Notification) {
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard let app, app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
            MainActor.assumeIsolated {
                self?.previousApp = app
            }
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Menu-bar app: no Dock icon until a window such as settings or
        // the lyrics window opens.
        NSApp.setActivationPolicy(.accessory)
        if let folder = PreviewRenderer.outputFolder {
            if PreviewRenderer.startsAfterLaunch {
                // The menu-bar icon is only there once launching is over.
                RunLoop.main.perform {
                    MainActor.assumeIsolated {
                        PreviewRenderer.render(to: folder)
                        exit(0)
                    }
                }
                return
            }
            PreviewRenderer.render(to: folder)
            exit(0)
        }
        watchWindows()
        AppModel.shared.start()
    }

    /// Shows the Dock icon while settings or another ordinary window is
    /// open, so it can be found again with ⌘Tab or the Dock after
    /// switching away, and hides it when the last one closes.
    private func watchWindows() {
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            NSWindow.didBecomeKeyNotification,
            NSWindow.didBecomeMainNotification,
            NSWindow.willCloseNotification,
            NSWindow.didMiniaturizeNotification,
            NSWindow.didDeminiaturizeNotification,
        ]
        windowObservers = names.map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { _ in
                // A closing window still counts as visible until this
                // notification returns.
                Task { @MainActor in NSApp.refreshLyrisActivationPolicy() }
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// `lyris://hide`, `lyris://show`, `lyris://toggle`, `lyris://immersive`
    /// and `lyris://like`, for Shortcuts automations and scripts.
    func application(_ application: NSApplication, open urls: [URL]) {
        AppModel.shared.start()
        let commands = urls.compactMap(LyrisCommand.init(url:))
        for command in commands {
            AppModel.shared.perform(command)
        }
        // Opening a link brings Lyris forward. Unless it opened a window,
        // hand the keyboard back to the app that was in front.
        guard !commands.contains(.immersive), NSApp.activationPolicy() == .accessory else { return }
        let previous = previousApp
        Task { @MainActor in
            previous?.activate()
        }
    }
}
