// A window that goes through the states `scripts/fullscreen-check.sh`
// wants Lyris to tell apart, printing "PHASE <name>" as each begins:
//
//   zoomed      fills the screen under the menu bar: not full screen
//   fullscreen  a full-screen Space of its own
//   windowed    back out of it
//   borderless  a plain window over the whole screen, menu bar included,
//               the way some players and games fill the screen themselves
//   closed      nothing left
import AppKit

func say(_ text: String) {
    FileHandle.standardOutput.write(Data((text + "\n").utf8))
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)

guard let screen = NSScreen.main else {
    say("PHASE no-screen")
    exit(2)
}

let window = NSWindow(
    contentRect: screen.visibleFrame,
    styleMask: [.titled, .closable, .resizable],
    backing: .buffered,
    defer: false
)
window.title = "Lyris full-screen check"
window.isReleasedWhenClosed = false
window.collectionBehavior = [.fullScreenPrimary]
window.backgroundColor = .systemTeal
window.setFrame(screen.visibleFrame, display: true)
window.makeKeyAndOrderFront(nil)
app.activate(ignoringOtherApps: true)

var cover: NSWindow?
let steps: [(TimeInterval, String, () -> Void)] = [
    (0.5, "zoomed", {}),
    (6, "fullscreen", { window.toggleFullScreen(nil) }),
    (14, "windowed", { window.toggleFullScreen(nil) }),
    (22, "borderless", {
        let plain = NSWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        plain.isReleasedWhenClosed = false
        plain.backgroundColor = .systemIndigo
        plain.setFrame(screen.frame, display: true)
        plain.orderFrontRegardless()
        cover = plain
    }),
    (28, "closed", {
        cover?.orderOut(nil)
        window.orderOut(nil)
    }),
    (33, "end", { exit(0) }),
]
for (delay, name, action) in steps {
    DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
        say("PHASE \(name)")
        action()
    }
}
app.run()
