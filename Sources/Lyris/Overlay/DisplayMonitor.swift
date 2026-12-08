import AppKit
import LyrisKit
import Observation

/// Connected displays as `DisplayDescriptor`s, refreshed when the display
/// arrangement, resolution or Dock changes.
@MainActor
@Observable
final class DisplayMonitor {
    private(set) var displays: [DisplayDescriptor] = []

    @ObservationIgnored private var observer: NSObjectProtocol?

    init() {
        displays = Self.currentDisplays()
        observer = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
    }

    func reload() {
        let current = Self.currentDisplays()
        if current != displays { displays = current }
    }

    func screen(for display: DisplayDescriptor) -> NSScreen? {
        NSScreen.screens.first { $0.displayID == display.id }
    }

    static func currentDisplays() -> [DisplayDescriptor] {
        NSScreen.screens.enumerated().map { index, screen in
            DisplayDescriptor(
                id: screen.displayID,
                name: screen.localizedName,
                frame: screen.frame,
                visibleFrame: screen.visibleFrame,
                notch: screen.notchSize,
                isBuiltIn: CGDisplayIsBuiltin(screen.displayID) != 0,
                hasMenuBar: index == 0
            )
        }
    }
}

extension NSScreen {
    var displayID: UInt32 {
        let number = deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        return number?.uint32Value ?? 0
    }

    /// Size of the camera housing, measured from the public safe-area APIs.
    var notchSize: CGSize? {
        let height = safeAreaInsets.top
        guard height > 0,
              let left = auxiliaryTopLeftArea,
              let right = auxiliaryTopRightArea else { return nil }
        let width = right.minX - left.maxX
        guard width > 0 else { return nil }
        return CGSize(width: width, height: height)
    }
}
