import AppKit
import LyrisKit
import Observation
import SwiftUI

/// Shared with `IslandView`.
@MainActor
@Observable
final class IslandState {
    var isExpanded = false {
        didSet {
            if !isExpanded, showsQueue {
                showsQueue = false
            }
        }
    }
    var isHovering = false
    /// Temporarily slid up and click-through so covered menu bar icons can be
    /// viewed and clicked without hiding the island permanently.
    var isDodging = false
    /// Inline queue dropdown inside the expanded island.
    var showsQueue = false
    /// Display the island is on. Drives notch geometry in the view.
    var display: DisplayDescriptor?
    /// Width the current lyric lines need; the compact island narrows to
    /// it when that setting is on.
    var lyricWidth: CGFloat?
}

/// Shared with the card and the desktop lyrics.
@MainActor
@Observable
final class HoverState {
    var isHovering = false
    /// The queue list shows under (or above) the card or the bar.
    var showsQueue = false
    /// The panel grew upward for the queue because it sits low on the
    /// screen; the list is then drawn above.
    var queueAbove = false
    /// The card's panel size while one of its edges is being dragged; nil
    /// otherwise, and the size is the saved one.
    var cardSize: CGSize?
    /// Where drags on the card's edges are sent.
    @ObservationIgnored var onResize: ((CardResizeEvent) -> Void)?
    /// The edge or corner of the card under the pointer, or being dragged.
    var resizeEdges: CardResizeEdges?
}

/// Shows the chosen style on every connected display and keeps each one in
/// place when displays, Spaces or settings change.
///
/// Each display gets its own panel. Display changes only move panels; the
/// SwiftUI content of a panel is rebuilt only when its style changes.
@MainActor
final class OverlayController {
    private unowned let model: AppModel
    private var overlays: [UInt32: DisplayOverlay] = [:]
    private var mouseMonitors: [Any] = []
    private let fullScreen = FullScreenWatcher()

    init(model: AppModel) {
        self.model = model
        trackChanges { [weak self] in self?.layout() }
    }

    /// For changes that observation does not see, such as a reset placement.
    func relayout() {
        layout()
    }

    private func layout() {
        let preferences = model.preferences
        let displays = model.displays.displays
        // Nothing shows while hidden by hand or by a watched app.
        let hasTrack = model.player.track != nil && model.hideReason == nil
        let immersive = model.immersiveDisplayID
        // Read here so observation re-runs layout when they change.
        _ = preferences.appearance
        _ = preferences.desktopLyricsWidth
        _ = preferences.desktopLyricsLocked
        _ = preferences.desktopFitsLyrics
        _ = preferences.cardSize
        _ = preferences.islandSize
        _ = preferences.islandBackdrop
        _ = preferences.islandNotchMode
        _ = preferences.islandDodgesMenuBar
        _ = preferences.showsOverFullScreenApps

        var wanted: [UInt32: (DisplayDescriptor, OverlayStyle)] = [:]
        if hasTrack {
            for display in displays {
                let style = DisplayStyleResolver.style(
                    for: display,
                    among: displays,
                    rules: preferences.displayRules,
                    defaultStyle: preferences.defaultStyle
                )
                if style != .hidden, display.id != immersive { wanted[display.id] = (display, style) }
            }
        }

        // With "在全屏应用上方也显示" off, a display that a full-screen app
        // covers gets nothing; the other displays keep theirs. The watcher
        // is set before it is read: switched on, it looks at once.
        fullScreen.setWatching(!preferences.showsOverFullScreenApps && !wanted.isEmpty)
        for id in fullScreen.coveredDisplays {
            wanted[id] = nil
        }

        for (id, overlay) in overlays where wanted[id] == nil {
            overlay.close()
            overlays[id] = nil
        }
        for (id, entry) in wanted {
            let overlay = overlays[id] ?? DisplayOverlay(model: model)
            overlays[id] = overlay
            overlay.show(entry.1, on: entry.0, among: displays)
        }

        let lockedLyrics = preferences.desktopLyricsLocked
            && overlays.values.contains { $0.style == .desktopLyrics }
        if lockedLyrics || overlays.values.contains(where: { $0.style == .island }) {
            installMouseMonitors()
        } else {
            removeMouseMonitors()
        }
    }

    // MARK: Island hover

    private func installMouseMonitors() {
        guard mouseMonitors.isEmpty else { return }
        // Events go either to another app (global monitor) or to Lyris
        // (local monitor), so together they see every pointer move.
        // Button up is watched too: the island ignores a pointer that
        // arrives mid-drag, and looks again once the drag ends.
        let globalEvents: NSEvent.EventTypeMask = [
            .mouseMoved, .leftMouseDragged, .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp,
        ]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: globalEvents, handler: { [weak self] event in
            let type = event.type
            MainActor.assumeIsolated { self?.pointerMoved(eventType: type) }
        }) {
            mouseMonitors.append(global)
        }
        let localEvents: NSEvent.EventTypeMask = [
            .mouseMoved, .leftMouseDragged, .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .flagsChanged,
        ]
        if let local = NSEvent.addLocalMonitorForEvents(matching: localEvents, handler: { [weak self] event in
            let type = event.type
            MainActor.assumeIsolated { self?.pointerMoved(eventType: type) }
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
    }

    private func pointerMoved(eventType: NSEvent.EventType? = nil) {
        let location = NSEvent.mouseLocation
        for overlay in overlays.values {
            switch overlay.style {
            case .island: overlay.pointerMoved(to: location, eventType: eventType)
            case .desktopLyrics: overlay.lockedPointerMoved(to: location)
            default: break
            }
        }
    }
}

/// One display's panel.
@MainActor
final class DisplayOverlay: NSObject, NSWindowDelegate {
    private unowned let model: AppModel
    private let panel = OverlayPanel()
    private let island = IslandState()
    private let hover = HoverState()
    private(set) var style: OverlayStyle?
    private var display: DisplayDescriptor?
    private var isApplyingLayout = false
    private var hoverTask: Task<Void, Never>?
    /// Brief settle timer before the island glides back down after dodging.
    private var dodgeReturnTask: Task<Void, Never>?
    /// Menu-bar smart dodge state machine for this display's island.
    private var menuBarDodge = IslandMenuBarDodge()
    /// Re-checks the pointer while the island takes clicks or is dodging, in
    /// case the move that took it away never reached Lyris.
    private var watchTask: Task<Void, Never>?
    /// Locked desktop lyrics taking clicks for a moment because ⌥ is held
    /// over them, so the unlock button can be reached.
    private var isPeeking = false
    /// Scroll left over after whole volume points.
    private var scrollRemainder: CGFloat = 0
    /// Height the panel has grown by for the queue list right now.
    private var appliedQueueExtra: CGFloat = 0
    private var snapTask: Task<Void, Never>?
    /// The card's panel frame, without the queue, when a drag on one of
    /// its edges began.
    private var resizeStart: CGRect?
    /// The size during that drag. Kept here as well as in `hover` (which
    /// the view reads) so that reading it never makes the controller's
    /// layout pass depend on the drag.
    private var liveCardSize: CGSize?

    init(model: AppModel) {
        self.model = model
        super.init()
        panel.delegate = self
        // Registered outside the controller's layout pass, so expanding the
        // island never triggers a full re-layout.
        Task { @MainActor [weak self] in
            trackChanges { [weak self] in self?.applyIslandExpansion() }
            trackChanges { [weak self] in self?.applyQueueExpansion() }
        }
    }

    func show(_ newStyle: OverlayStyle, on newDisplay: DisplayDescriptor, among displays: [DisplayDescriptor]) {
        let preferences = model.preferences
        // Transient, not stationary: a stationary window is left alone by
        // "Show Desktop" (the hot corner, the trackpad spread), so the card
        // and the island stayed on a desktop the user had just cleared. A
        // transient one steps aside with the other windows and is kept out
        // of Mission Control's thumbnails.
        var behavior: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
        if preferences.showsOverFullScreenApps {
            behavior.insert(.fullScreenAuxiliary)
        }
        panel.collectionBehavior = behavior

        let previousStyle = style
        display = newDisplay
        setContent(for: newStyle)
        isApplyingLayout = true
        defer { isApplyingLayout = false }

        switch newStyle {
        case .island:
            if island.display != newDisplay { island.display = newDisplay }
            panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
            panel.hasShadow = false
            panel.isMovable = false
            panel.isMovableByWindowBackground = false
            // The pointer monitor owns this flag while the island shows.
            if previousStyle != .island { panel.ignoresMouseEvents = true }
            panel.setFrame(IslandLayout.panelFrame(on: newDisplay, metrics: preferences.islandSize.metrics), display: true)
        case .card, .desktopLyrics:
            let locked = newStyle == .desktopLyrics && preferences.desktopLyricsLocked
            let placement = FloatingLayout.placement(
                for: newStyle,
                on: newDisplay,
                among: displays,
                in: preferences.placements
            )
            let frame = FloatingLayout.frame(
                size: size(for: newStyle),
                placement: placement,
                on: newDisplay,
                defaultCenter: FloatingLayout.defaultCenter(for: newStyle)
            )
            panel.level = .floating
            // The card and the bar draw their own shadow, outside their
            // shape only: a window shadow shows through see-through glass
            // and greys it, and fitted lyrics change shape every line.
            panel.hasShadow = false
            panel.isMovable = !locked
            panel.isMovableByWindowBackground = !locked
            if !locked { isPeeking = false }
            panel.ignoresMouseEvents = locked && !isPeeking
            if locked && !isPeeking { hover.isHovering = false }
            appliedQueueExtra = queueExtra(for: newStyle)
            // Not under a drag on the card's edge: the saved place is
            // from before the drag.
            if resizeStart == nil {
                panel.setFrame(expanded(frame), display: true)
            }
        case .hidden:
            close()
            return
        }
        panel.orderFrontRegardless()
        panel.invalidateShadow()
    }

    func close() {
        hoverTask?.cancel()
        dodgeReturnTask?.cancel()
        dodgeReturnTask = nil
        menuBarDodge.reset()
        watchTask?.cancel()
        watchTask = nil
        snapTask?.cancel()
        island.isExpanded = false
        island.isHovering = false
        island.isDodging = false
        hover.isHovering = false
        hover.showsQueue = false
        hover.cardSize = nil
        liveCardSize = nil
        resizeStart = nil
        appliedQueueExtra = 0
        panel.orderOut(nil)
    }

    private func size(for style: OverlayStyle) -> CGSize {
        if style == .card { return liveCardSize ?? model.preferences.cardSize }
        let appearance = model.preferences.appearance
        return CGSize(width: model.preferences.desktopLyricsWidth, height: appearance.desktopHeight)
    }

    private func setContent(for newStyle: OverlayStyle) {
        guard newStyle != style else { return }
        if style == .island, newStyle != .island {
            dodgeReturnTask?.cancel()
            dodgeReturnTask = nil
            menuBarDodge.reset()
            island.isDodging = false
        }
        style = newStyle
        hover.showsQueue = false
        let root: AnyView
        let switcher: (OverlayStyle) -> Void = { [weak self] style in self?.switchStyle(to: style) }
        switch newStyle {
        case .island:
            root = AnyView(IslandView(model: model, state: island)
                .overlayMenu(model: model, style: .island, hide: hide, immersive: immersive, switchTo: switcher)
                .environment(\.switchOverlayStyle, switcher)
                .environment(\.overlayImmersive, immersive))
        case .card:
            hover.onResize = { [weak self] event in self?.resizeCard(event) }
            root = AnyView(CardView(model: model, hover: hover)
                .overlayMenu(model: model, style: .card, hide: hide, immersive: immersive, switchTo: switcher)
                .environment(\.switchOverlayStyle, switcher)
                .environment(\.overlayImmersive, immersive))
        case .desktopLyrics:
            root = AnyView(DesktopLyricsView(model: model, hover: hover)
                .overlayMenu(model: model, style: .desktopLyrics, hide: hide, immersive: immersive, switchTo: switcher)
                .environment(\.switchOverlayStyle, switcher)
                .environment(\.overlayImmersive, immersive))
        case .hidden:
            return
        }
        let hostingView = OverlayHostingView(rootView: root)
        hostingView.onHoverChange = { [weak self] inside in
            guard let self, self.style != .island else { return }
            // Locked lyrics only show their bar while ⌥ lets them take
            // clicks; a bar that clicks fall through is worse than none.
            if inside, self.style == .desktopLyrics, self.model.preferences.desktopLyricsLocked, !self.isPeeking { return }
            self.hover.isHovering = inside
        }
        hostingView.onScroll = { [weak self] amount in
            guard let self, self.model.preferences.scrollAdjustsVolume, self.model.player.volume != nil else { return false }
            // Small trackpad deltas add up to whole volume points.
            self.scrollRemainder += amount
            let steps = Int(self.scrollRemainder)
            if steps != 0 {
                self.scrollRemainder -= CGFloat(steps)
                self.model.adjustVolume(by: steps)
            }
            return true
        }
        panel.contentView = hostingView
    }

    private var hide: () -> Void {
        { [weak self] in self?.hideOnThisDisplay() }
    }

    private var immersive: () -> Void {
        { [weak self] in
            guard let self else { return }
            self.model.toggleImmersive(on: self.panel.screen)
        }
    }

    /// From the switch button or the right-click menu: replaces this
    /// panel's style (by default on every display).
    private func switchStyle(to newStyle: OverlayStyle) {
        guard let display else { return }
        island.isExpanded = false
        model.switchStyle(newStyle, from: display)
    }

    /// "Hide on this display" in the right-click menu.
    private func hideOnThisDisplay() {
        guard let display else { return }
        model.setStyle(.hidden, for: display)
    }

    // MARK: Island hover

    func pointerMoved(to location: NSPoint, eventType: NSEvent.EventType? = nil) {
        guard style == .island, let display else { return }
        let metrics = model.preferences.islandSize.metrics
        let lyricWidth = model.preferences.islandFitsLyrics ? island.lyricWidth : nil
        let compactRect = IslandLayout.islandRect(
            on: display,
            metrics: metrics,
            expanded: false,
            showsQueue: false,
            lyricWidth: lyricWidth
        )
        let currentRect = island.isExpanded
            ? IslandLayout.islandRect(
                on: display,
                metrics: metrics,
                expanded: true,
                showsQueue: island.showsQueue,
                lyricWidth: lyricWidth
            )
            : compactRect

        let optionHeld = NSEvent.modifierFlags.contains(.option)
        let anyButtonDown = (NSEvent.pressedMouseButtons & 3) != 0
        let didClickDown = eventType == .leftMouseDown || eventType == .rightMouseDown
        let didClickUp = eventType == .leftMouseUp || eventType == .rightMouseUp

        let dodgeDecision = menuBarDodge.update(
            location: location,
            on: display,
            compactRect: compactRect,
            currentRect: currentRect,
            expanded: island.isExpanded,
            autoDodgeEnabled: model.preferences.islandDodgesMenuBar,
            optionHeld: optionHeld,
            buttonDown: anyButtonDown,
            didClickDown: didClickDown,
            didClickUp: didClickUp
        )

        if dodgeDecision.shouldDodge {
            dodgeReturnTask?.cancel()
            dodgeReturnTask = nil
            hoverTask?.cancel()
            if dodgeDecision.shouldCollapse || island.isExpanded {
                island.isExpanded = false
            }
            if island.isHovering {
                island.isHovering = false
            }
            if !island.isDodging {
                island.isDodging = true
            }
            if !panel.ignoresMouseEvents {
                panel.ignoresMouseEvents = true
            }
            watchPointer(while: true)
            return
        }

        if island.isDodging {
            // Keep click-through during the brief return settle window so small
            // cursor jitter near the menu bar edge never causes flicker.
            if !panel.ignoresMouseEvents {
                panel.ignoresMouseEvents = true
            }
            if dodgeReturnTask == nil {
                dodgeReturnTask = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 180_000_000)
                    guard !Task.isCancelled, let self, !self.menuBarDodge.isDodging else { return }
                    self.dodgeReturnTask = nil
                    self.island.isDodging = false
                    self.pointerMoved(to: NSEvent.mouseLocation)
                }
            }
            watchPointer(while: true)
            return
        }

        let area = currentRect.insetBy(dx: -4, dy: -4)
        // A file or a tab dragged past the island must not open it or land
        // on it: the panel is much larger than the island, and a panel that
        // takes clicks swallows the drop.
        let inside = IslandLayout.pointerIsOver(
            inside: area.contains(location),
            buttonDown: NSEvent.pressedMouseButtons & 1 != 0,
            wasOver: !panel.ignoresMouseEvents
        )
        // Clicks pass through the transparent parts of the panel.
        if panel.ignoresMouseEvents == inside {
            panel.ignoresMouseEvents = !inside
        }
        watchPointer(while: inside)
        guard inside != island.isHovering else { return }
        island.isHovering = inside
        hoverTask?.cancel()
        if inside {
            guard !island.isExpanded, model.preferences.islandTrigger == .hover else { return }
            hoverTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 180_000_000)
                guard !Task.isCancelled, let self, self.island.isHovering, !self.island.isDodging else { return }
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

    /// While the island takes clicks or is dodging its whole panel needs
    /// periodic pointer + modifier checks in case another app's menu loop or
    /// drag session swallows a global mouse event.
    private func watchPointer(while over: Bool) {
        guard over else {
            watchTask?.cancel()
            watchTask = nil
            return
        }
        guard watchTask == nil else { return }
        watchTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 140_000_000)
                guard !Task.isCancelled, let self else { return }
                guard self.style == .island else {
                    self.watchTask = nil
                    return
                }
                self.pointerMoved(to: NSEvent.mouseLocation)
            }
        }
    }

    // MARK: Locked desktop lyrics

    /// Holding ⌥ with the pointer over locked desktop lyrics makes them
    /// take clicks and shows the bar with the unlock button. They stay that
    /// way, ⌥ or not, until the pointer leaves them, so letting go of ⌥ and
    /// nudging the mouse on the way to the button does not lock them under
    /// it. Reading the modifier keys while the pointer moves needs no extra
    /// permission.
    func lockedPointerMoved(to location: NSPoint) {
        guard style == .desktopLyrics, model.preferences.desktopLyricsLocked else {
            isPeeking = false
            return
        }
        let inside = panel.frame.contains(location)
        let peek = isPeeking ? inside : inside && NSEvent.modifierFlags.contains(.option)
        guard peek != isPeeking else { return }
        isPeeking = peek
        panel.ignoresMouseEvents = !peek
        hover.isHovering = peek
    }

    /// The hit area grows with the island; re-check the pointer after the
    /// state flips so a click-expanded island stays open under the cursor.
    private func applyIslandExpansion() {
        _ = island.isExpanded
        _ = island.showsQueue
        Task { [weak self] in self?.pointerMoved(to: NSEvent.mouseLocation) }
    }

    // MARK: Queue list

    /// Extra height for the queue list under the card or the bar.
    private func queueExtra(for style: OverlayStyle?) -> CGFloat {
        guard hover.showsQueue else { return 0 }
        switch style {
        case .card:
            // A card tall enough has the queue inside it.
            let inside = CardGeometry.showsInlineQueue(forPanel: size(for: .card), queueRequested: true)
            return inside ? 0 : CardLayout.queueHeight
        case .desktopLyrics: return DesktopQueueLayout.height
        default: return 0
        }
    }

    /// The panel without the queue: what placements are stored from.
    private func collapsed(_ frame: CGRect) -> CGRect {
        guard appliedQueueExtra > 0 else { return frame }
        var rect = frame
        rect.size.height -= appliedQueueExtra
        if !hover.queueAbove { rect.origin.y += appliedQueueExtra }
        return rect
    }

    /// `frame` grown by the queue now applied: downward, or upward when
    /// the panel sits in the lower half of the screen.
    private func expanded(_ frame: CGRect) -> CGRect {
        guard appliedQueueExtra > 0 else { return frame }
        var rect = frame
        rect.size.height += appliedQueueExtra
        if !hover.queueAbove { rect.origin.y -= appliedQueueExtra }
        return rect
    }

    private func applyQueueExpansion() {
        let wanted = queueExtra(for: style)
        guard wanted != appliedQueueExtra, let style, style == .card || style == .desktopLyrics, panel.isVisible else { return }
        let base = collapsed(panel.frame)
        if wanted > 0 {
            let visible = panel.screen?.visibleFrame ?? display?.visibleFrame ?? base
            hover.queueAbove = base.midY < visible.midY
        }
        appliedQueueExtra = wanted
        isApplyingLayout = true
        panel.setFrame(expanded(base), display: true)
        isApplyingLayout = false
    }

    // MARK: Card size

    /// A drag on one of the card's edges. The panel follows the pointer;
    /// the size is saved when the button is let go, together with the
    /// place the card ended up in.
    private func resizeCard(_ event: CardResizeEvent) {
        guard style == .card, panel.isVisible else { return }
        switch event {
        case .began:
            snapTask?.cancel()
            resizeStart = collapsed(panel.frame)
        case .changed(let edges, let delta):
            guard let resizeStart else { return }
            // Inside the same margin the layout keeps, so the saved place
            // puts the card exactly where the drag left it.
            let bounds = (panel.screen?.visibleFrame ?? display?.visibleFrame)?
                .insetBy(dx: FloatingLayout.edgeMargin, dy: FloatingLayout.edgeMargin)
            let frame = CardGeometry.resized(resizeStart, edges: edges, by: delta, in: bounds)
            guard frame.size != liveCardSize || frame != collapsed(panel.frame) else { return }
            liveCardSize = frame.size
            hover.cardSize = frame.size
            // The queue moves inside the card, or back beside it, as the
            // height crosses the point where it fits.
            appliedQueueExtra = queueExtra(for: .card)
            isApplyingLayout = true
            panel.setFrame(expanded(frame), display: true)
            isApplyingLayout = false
        case .ended:
            guard resizeStart != nil else { return }
            resizeStart = nil
            guard let size = liveCardSize else { return }
            rememberPlacement()
            model.preferences.cardSize = size
            liveCardSize = nil
            hover.cardSize = nil
        }
    }

    // MARK: NSWindowDelegate

    func windowDidMove(_ notification: Notification) {
        rememberPlacement()
        scheduleSnap()
    }

    private func rememberPlacement() {
        guard let style, style == .card || style == .desktopLyrics, !isApplyingLayout, let display else { return }
        let displays = model.displays.displays
        let placement = FloatingLayout.placement(for: collapsed(panel.frame), style: style, on: display)
        model.preferences.placements = FloatingLayout.storing(placement, among: displays, in: model.preferences.placements)
    }

    // MARK: Snapping

    /// Once a drag ends near an edge of the screen or its center line, the
    /// panel slides the last few points into place.
    private func scheduleSnap() {
        guard model.preferences.snapsToEdges, !isApplyingLayout, style == .card || style == .desktopLyrics else { return }
        snapTask?.cancel()
        snapTask = Task { [weak self] in
            // The drag is over when the button is up.
            while NSEvent.pressedMouseButtons & 1 != 0 {
                try? await Task.sleep(nanoseconds: 40_000_000)
                if Task.isCancelled { return }
            }
            try? await Task.sleep(nanoseconds: 30_000_000)
            guard !Task.isCancelled else { return }
            self?.snap()
        }
    }

    private func snap() {
        guard let visible = panel.screen?.visibleFrame, panel.isVisible else { return }
        let move = EdgeSnap.offset(for: panel.frame, in: visible)
        guard move != .zero else { return }
        let target = panel.frame.offsetBy(dx: move.width, dy: move.height)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(target, display: true)
        }
    }
}

/// Right-click menu of the island, the card and the desktop lyrics. Hiding
/// lives here instead of a close button that is easy to hit by mistake.
private struct OverlayMenu: ViewModifier {
    let model: AppModel
    let style: OverlayStyle
    let hide: () -> Void
    let immersive: () -> Void
    let switchTo: (OverlayStyle) -> Void

    func body(content: Content) -> some View {
        content.contextMenu {
            ForEach([OverlayStyle.island, .card, .desktopLyrics].filter { $0 != style }, id: \.self) { other in
                Button {
                    switchTo(other)
                } label: {
                    Label(tr("换成\(other.title)", "Switch to \(other.title)"), systemImage: other.symbol)
                }
            }
            Divider()
            Button(tr("打开歌词窗口", "Open lyrics window")) { model.openLyricsWindow() }
            Button(tr("手动搜索歌词…", "Search for Lyrics by Hand…")) { model.searchLyricsByHand() }
                .disabled(model.player.track == nil)
            Button(tr("在这块屏幕上沉浸全屏", "Immersive full screen on this display"), action: immersive)
            if style == .desktopLyrics {
                Button(tr("锁定（鼠标穿透）", "Lock (click-through)")) { model.preferences.desktopLyricsLocked = true }
            }
            if style == .card, model.preferences.cardSize != CardGeometry.defaultPanelSize {
                Button(tr("恢复默认大小", "Reset size")) { model.preferences.cardSize = CardGeometry.defaultPanelSize }
            }
            Button(tr("听歌足迹与统计…", "Listening History & Stats…")) { model.openHistorySettings() }
            Button(tr("打开设置…", "Open Settings…")) { model.openSettings(for: style) }
            Divider()
            Button(tr("暂时隐藏歌词", "Hide lyrics for now")) { model.lyricsHiddenManually = true }
            Button(tr("在这块屏幕上隐藏", "Hide on this display"), action: hide)
        }
    }
}

extension View {
    fileprivate func overlayMenu(
        model: AppModel,
        style: OverlayStyle,
        hide: @escaping () -> Void,
        immersive: @escaping () -> Void,
        switchTo: @escaping (OverlayStyle) -> Void
    ) -> some View {
        modifier(OverlayMenu(model: model, style: style, hide: hide, immersive: immersive, switchTo: switchTo))
    }
}
