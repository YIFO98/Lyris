import AppKit
import LyrisKit
import Observation
import SwiftUI

/// Shared with `IslandView`.
@MainActor
@Observable
final class IslandState {
    var isExpanded = false
    var isHovering = false
    /// Display the island is on. Drives notch geometry in the view.
    var display: DisplayDescriptor?

    var hasNotch: Bool { display?.notch != nil }
}

/// Shared with `FloatingLyricsView`.
@MainActor
@Observable
final class FloatingState {
    var isHovering = false
}

/// Places the island or the floating lyrics on the right display and keeps
/// them there when displays, Spaces or settings change.
///
/// The panel is created once. Display changes only move it; the SwiftUI
/// content is rebuilt only when switching between island and floating.
@MainActor
final class OverlayController: NSObject, NSWindowDelegate {
    private unowned let model: AppModel
    private let panel = OverlayPanel()
    private let island = IslandState()
    private let floating = FloatingState()
    private var mode: ResolvedPresentation = .hidden
    private var display: DisplayDescriptor?
    private var isApplyingLayout = false
    private var mouseMonitors: [Any] = []
    private var hoverTask: Task<Void, Never>?

    init(model: AppModel) {
        self.model = model
        super.init()
        panel.delegate = self
        trackChanges { [weak self] in self?.layout() }
        trackChanges { [weak self] in self?.applyIslandExpansion() }
    }

    // MARK: Layout

    /// For changes that observation does not see, such as a reset placement.
    func relayout() {
        layout()
    }

    private func layout() {
        let preferences = model.preferences
        let displays = model.displays.displays
        let hasTrack = model.player.track != nil
        let preferred = DisplayResolver.display(for: preferences.displayPreference, among: displays)
        let presentation = DisplayResolver.presentation(for: preferences.presentationStyle, on: preferred)

        var behavior: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        if preferences.showsOverFullScreenApps {
            behavior.insert(.fullScreenAuxiliary)
        }
        panel.collectionBehavior = behavior

        guard hasTrack, presentation != .hidden, let preferred else {
            hide()
            return
        }

        let previousMode = mode
        setContent(for: presentation)
        isApplyingLayout = true
        defer { isApplyingLayout = false }

        switch presentation {
        case .island:
            if display != preferred {
                display = preferred
                island.display = preferred
            }
            panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
            panel.hasShadow = false
            panel.isMovable = false
            panel.isMovableByWindowBackground = false
            // The pointer monitor owns this flag while the island shows.
            if previousMode != .island { panel.ignoresMouseEvents = true }
            panel.setFrame(IslandLayout.panelFrame(on: preferred), display: true)
            installMouseMonitors()
        case .floating:
            let frame = FloatingLayout.frame(
                for: preferences.floatingPlacement,
                displays: displays,
                fallback: preferred,
                preferredWidth: CGFloat(preferences.floatingWidth)
            )
            display = DisplayResolver.display(containing: frame, among: displays) ?? preferred
            panel.level = .floating
            panel.hasShadow = true
            panel.isMovable = !preferences.floatingClickThrough
            panel.isMovableByWindowBackground = !preferences.floatingClickThrough
            panel.ignoresMouseEvents = preferences.floatingClickThrough
            panel.setFrame(frame, display: true)
            removeMouseMonitors()
        case .hidden:
            break
        }
        panel.orderFrontRegardless()
        panel.invalidateShadow()
    }

    private func setContent(for presentation: ResolvedPresentation) {
        guard presentation != mode else { return }
        mode = presentation
        let root: AnyView
        switch presentation {
        case .island:
            root = AnyView(IslandView(model: model, state: island))
        case .floating:
            root = AnyView(FloatingLyricsView(model: model, state: floating))
        case .hidden:
            return
        }
        let hostingView = OverlayHostingView(rootView: root)
        hostingView.onHoverChange = { [weak self] inside in
            guard let self, self.mode == .floating else { return }
            self.floating.isHovering = inside
        }
        panel.contentView = hostingView
    }

    private func hide() {
        removeMouseMonitors()
        island.isExpanded = false
        island.isHovering = false
        floating.isHovering = false
        panel.orderOut(nil)
    }

    // MARK: Island hover

    private func installMouseMonitors() {
        guard mouseMonitors.isEmpty else { return }
        // Events go either to another app (global monitor) or to Lyris
        // (local monitor), so together they see every pointer move.
        let events: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: events, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.pointerMoved() }
        }) {
            mouseMonitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: events, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.pointerMoved() }
            return event
        }) {
            mouseMonitors.append(local)
        }
    }

    private func removeMouseMonitors() {
        for monitor in mouseMonitors {
            NSEvent.removeMonitor(monitor)
        }
        mouseMonitors.removeAll()
        hoverTask?.cancel()
    }

    private func pointerMoved() {
        guard mode == .island, let display else { return }
        let area = IslandLayout.islandRect(on: display, expanded: island.isExpanded)
            .insetBy(dx: -4, dy: -4)
        let inside = area.contains(NSEvent.mouseLocation)
        // Clicks pass through the transparent parts of the panel.
        if panel.ignoresMouseEvents == inside {
            panel.ignoresMouseEvents = !inside
        }
        guard inside != island.isHovering else { return }
        island.isHovering = inside
        hoverTask?.cancel()
        if inside {
            guard !island.isExpanded, model.preferences.islandTrigger == .hover else { return }
            hoverTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 180_000_000)
                guard !Task.isCancelled, let self, self.island.isHovering else { return }
                self.island.isExpanded = true
            }
        } else if island.isExpanded {
            hoverTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 450_000_000)
                guard !Task.isCancelled, let self, !self.island.isHovering else { return }
                self.island.isExpanded = false
            }
        }
    }

    /// The hit area grows with the island; re-check the pointer after the
    /// state flips so a click-expanded island stays open under the cursor.
    private func applyIslandExpansion() {
        _ = island.isExpanded
        Task { [weak self] in self?.pointerMoved() }
    }

    // MARK: NSWindowDelegate

    func windowDidMove(_ notification: Notification) {
        rememberFloatingPlacement()
    }

    func windowDidResize(_ notification: Notification) {
        rememberFloatingPlacement()
    }

    private func rememberFloatingPlacement() {
        guard mode == .floating, !isApplyingLayout,
              let display = DisplayResolver.display(containing: panel.frame, among: model.displays.displays)
        else { return }
        self.display = display
        model.preferences.floatingPlacement = FloatingLayout.placement(for: panel.frame, on: display)
    }
}
