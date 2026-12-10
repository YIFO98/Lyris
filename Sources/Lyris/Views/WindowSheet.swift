import AppKit
import SwiftUI

/// A sheet on the window that holds this view, put up by AppKit with a
/// hosting view of its own.
///
/// Used in place of SwiftUI's `.sheet` where the content swaps a branch
/// after it is up (searching, then results). On macOS 27 that leaves the
/// sheet's accessibility tree in an AttributeGraph cycle: the next
/// assistive client that reads the window (VoiceOver, a window manager)
/// hangs the main thread for good. Content with its own hosting view
/// does not; `scripts/ax-check.sh` keeps watch over both.
///
/// The content gets no environment from the presenting view. Put this in
/// a `.background`, and read `isPresented` in the caller's `body` so a
/// change comes back here.
struct WindowSheet<SheetContent: View>: NSViewRepresentable {
    let isPresented: Bool
    let onDismiss: () -> Void
    @ViewBuilder let content: () -> SheetContent

    func makeCoordinator() -> WindowSheetCoordinator { WindowSheetCoordinator() }

    func makeNSView(context: Context) -> NSView {
        let anchor = WindowSheetAnchor(frame: .zero)
        let coordinator = context.coordinator
        coordinator.anchor = anchor
        anchor.onWindowChange = { [weak coordinator] in coordinator?.sync() }
        return anchor
    }

    func updateNSView(_ view: NSView, context: Context) {
        let coordinator = context.coordinator
        let content = content
        coordinator.isWanted = isPresented
        coordinator.onDismiss = onDismiss
        coordinator.makeController = { NSHostingController(rootView: content()) }
        coordinator.sync()
    }

    static func dismantleNSView(_ view: NSView, coordinator: WindowSheetCoordinator) {
        coordinator.isWanted = false
        coordinator.sync()
    }
}

/// Tells the coordinator when the view lands in a window: a sheet asked
/// for before that has nothing to attach to yet.
private final class WindowSheetAnchor: NSView {
    var onWindowChange: (() -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onWindowChange?()
    }
}

@MainActor
final class WindowSheetCoordinator {
    weak var anchor: NSView?
    var isWanted = false
    var onDismiss: (() -> Void)?
    var makeController: (() -> NSViewController)?
    private var sheet: NSWindow?

    private var isScheduled = false

    /// Puts the sheet up or takes it down on the next turn of the run
    /// loop: not inside a SwiftUI update or while the view is being moved
    /// into its window.
    func sync() {
        guard !isScheduled else { return }
        isScheduled = true
        Task { @MainActor [weak self] in
            self?.isScheduled = false
            self?.apply()
        }
    }

    private func apply() {
        if isWanted {
            guard sheet == nil, let parent = anchor?.window, let makeController else { return }
            let controller = makeController()
            let window = NSWindow(contentViewController: controller)
            window.styleMask = [.titled]
            window.appearance = parent.appearance
            window.setContentSize(controller.view.fittingSize)
            sheet = window
            parent.beginSheet(window) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.sheet = nil
                    if self.isWanted {
                        // Ended some other way than through `isPresented`.
                        self.isWanted = false
                        self.onDismiss?()
                    }
                }
            }
        } else if let sheet {
            sheet.sheetParent?.endSheet(sheet)
        }
    }
}
