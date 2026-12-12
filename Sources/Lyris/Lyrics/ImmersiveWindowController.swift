import AppKit
import LyrisKit
import SwiftUI

/// Full-screen lyrics on one display, in its own Space. Esc or the close
/// button leaves; other displays keep working as usual.
@MainActor
final class ImmersiveWindowController: NSWindowController, NSWindowDelegate {
    static let identifier = NSUserInterfaceItemIdentifier("lyris.immersive")

    /// Where to go after leaving full screen, when moving to another display.
    private var pendingScreen: NSScreen?
    /// Reports the display in full screen, or nil after leaving.
    private let onDisplayChange: (UInt32?) -> Void

    init(model: AppModel, onDisplayChange: @escaping (UInt32?) -> Void) {
        self.onDisplayChange = onDisplayChange
        let window = ImmersiveWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1100, height: 700),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.identifier = Self.identifier
        window.title = tr("Lyris 沉浸歌词", "Lyris Immersive Lyrics")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = .black
        window.collectionBehavior = [.fullScreenPrimary, .managed]
        window.minSize = NSSize(width: 640, height: 420)
        super.init(window: window)

        let hostingView = NSHostingView(rootView: ImmersiveLyricsView(model: model) { [weak self] in
            self?.leave()
        })
        hostingView.sizingOptions = []
        window.contentView = hostingView
        window.delegate = self
        window.onPlayPause = { [weak model] in model?.player.togglePlayPause() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    var isShowing: Bool { window?.isVisible == true }

    /// Screen the immersive lyrics are on, when they are showing.
    var screen: NSScreen? { isShowing ? window?.screen : nil }

    func show(on screen: NSScreen) {
        guard let window else { return }
        if window.styleMask.contains(.fullScreen) {
            if window.screen == screen {
                window.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
                return
            }
            // Full-screen windows cannot move between displays: leave, then
            // enter again on the new one.
            pendingScreen = screen
            window.toggleFullScreen(nil)
            return
        }
        enter(on: screen)
    }

    func leave() {
        guard let window else { return }
        pendingScreen = nil
        if window.styleMask.contains(.fullScreen) {
            window.toggleFullScreen(nil)
        } else {
            window.close()
        }
    }

    private func enter(on screen: NSScreen) {
        guard let window else { return }
        let visible = screen.visibleFrame
        window.setFrame(visible.insetBy(dx: visible.width * 0.08, dy: visible.height * 0.08), display: false)
        NSApp.setActivationPolicy(.regular)
        showWindow(nil)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        // Full screen starts from where the window is, so wait until it is
        // on the chosen display.
        Task { @MainActor in
            guard !window.styleMask.contains(.fullScreen) else { return }
            window.toggleFullScreen(nil)
        }
    }

    func windowDidEnterFullScreen(_ notification: Notification) {
        onDisplayChange(window?.screen?.displayID)
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        onDisplayChange(nil)
        if let next = pendingScreen {
            pendingScreen = nil
            enter(on: next)
        } else {
            window?.close()
        }
    }

    func windowWillClose(_ notification: Notification) {
        onDisplayChange(nil)
        NSCursor.setHiddenUntilMouseMoves(false)
        Task { @MainActor in
            NSApp.refreshLyrisActivationPolicy()
        }
    }
}

/// Handles Esc and Space itself, since nothing in the view takes keyboard
/// focus.
final class ImmersiveWindow: NSWindow {
    var onPlayPause: (() -> Void)?

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.modifierFlags.intersection([.command, .control, .option]).isEmpty {
            switch event.keyCode {
            case 53: // Esc
                if styleMask.contains(.fullScreen) {
                    toggleFullScreen(nil)
                } else {
                    close()
                }
                return
            case 49: // Space
                onPlayPause?()
                return
            default:
                break
            }
        }
        super.sendEvent(event)
    }
}

extension NSApplication {
    /// Lyris has a Dock icon, and shows in ⌘Tab, only while one of its
    /// ordinary windows is open: settings, the lyrics window or immersive
    /// mode, including when minimized. Overlays, the menu-bar window and
    /// alerts are panels and do not count.
    @MainActor
    func refreshLyrisActivationPolicy() {
        let open = windows.contains { window in
            (window.isVisible || window.isMiniaturized)
                && window.styleMask.contains(.titled)
                && !(window is NSPanel)
        }
        let policy: NSApplication.ActivationPolicy = open ? .regular : .accessory
        if activationPolicy() != policy {
            setActivationPolicy(policy)
        }
    }
}

// MARK: - Content

struct ImmersiveLyricsView: View {
    let model: AppModel
    let onClose: () -> Void

    @State private var controlsVisible = true
    @State private var hideTask: Task<Void, Never>?

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let metrics = ImmersiveMetrics(screenWidth: size.width, screenHeight: size.height)
            let wide = size.width > size.height * 1.2
            let cover = min(size.height * 0.42, size.width * 0.26)
            ZStack {
                ArtworkBackdrop(artwork: model.player.artwork)
                Color.black.opacity(0.2)
                HStack(alignment: .center, spacing: size.width * 0.05) {
                    if wide {
                        ImmersiveNowPlaying(model: model, coverSize: cover, metrics: metrics)
                            .frame(width: cover)
                    }
                    ImmersiveLyricsColumn(model: model, metrics: metrics, height: size.height, centered: !wide)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .padding(.horizontal, size.width * 0.07)
                VStack(spacing: 10) {
                    Spacer()
                    LikeNoticeFlash(model: model)
                    ImmersiveControls(model: model, onClose: onClose)
                        .padding(.bottom, max(24, size.height * 0.04))
                }
                .opacity(controlsVisible ? 1 : 0)
                .animation(.easeInOut(duration: 0.35), value: controlsVisible)
            }
            .frame(width: size.width, height: size.height)
        }
        .ignoresSafeArea()
        .environment(\.colorScheme, .dark)
        .focusEffectDisabled()
        .onContinuousHover { phase in
            if case .active = phase { showControlsForAWhile() }
        }
        .onAppear { showControlsForAWhile() }
        .onDisappear { hideTask?.cancel() }
    }

    /// Controls and the pointer fade away after a few still seconds.
    private func showControlsForAWhile() {
        if !controlsVisible { controlsVisible = true }
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            controlsVisible = false
            NSCursor.setHiddenUntilMouseMoves(true)
        }
    }
}

struct ImmersiveNowPlaying: View {
    let model: AppModel
    let coverSize: CGFloat
    let metrics: ImmersiveMetrics

    var body: some View {
        VStack(alignment: .leading, spacing: coverSize * 0.07) {
            ArtworkView(artwork: model.player.artwork, size: coverSize, cornerRadius: coverSize * 0.05)
                .shadow(color: .black.opacity(0.45), radius: coverSize * 0.1, y: coverSize * 0.04)
            VStack(alignment: .leading, spacing: 6) {
                Text(model.player.track?.title ?? tr("没有在播放", "Nothing playing"))
                    .font(.system(size: metrics.title * 0.78, weight: .semibold))
                    .lineLimit(2)
                Text(model.player.track?.artist ?? tr("在 Spotify 或 Apple Music 里播放一首歌", "Play a song in Spotify or Apple Music"))
                    .font(.system(size: metrics.title * 0.55))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if model.player.track != nil {
                PlaybackProgress(player: model.player, interactive: true, showsTimes: true, tint: .white.opacity(0.85))
            }
        }
        .foregroundStyle(.white)
    }
}

private struct ImmersiveLyricsColumn: View {
    let model: AppModel
    let metrics: ImmersiveMetrics
    let height: CGFloat
    let centered: Bool

    var body: some View {
        switch model.lyrics.state {
        case .loaded(let document) where document.kind == .synced:
            ImmersiveSyncedLyrics(model: model, document: document, metrics: metrics, height: height, centered: centered)
        case .loaded(let document) where document.kind == .unsynced:
            ImmersivePlainLyrics(model: model, document: document, metrics: metrics, centered: centered)
        default:
            Text(model.player.track == nil ? tr("在 Spotify 或 Apple Music 里播放一首歌", "Play a song in Spotify or Apple Music") : model.statusLine())
                .font(.system(size: metrics.line * 0.7, weight: .bold))
                .foregroundStyle(.white.opacity(0.85))
                .multilineTextAlignment(centered ? .center : .leading)
                .frame(maxWidth: .infinity, alignment: centered ? .center : .leading)
        }
    }
}

private struct ImmersiveSyncedLyrics: View {
    let model: AppModel
    let document: LyricsDocument
    let metrics: ImmersiveMetrics
    let height: CGFloat
    let centered: Bool

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                TimelineView(.periodic(from: .now, by: 0.1)) { _ in
                    let active = document.activeLineIndex(at: model.lyricPosition())
                    VStack(alignment: centered ? .center : .leading, spacing: CGFloat(metrics.spacing)) {
                        ForEach(Array(document.lines.enumerated()), id: \.element.id) { index, line in
                            ImmersiveLine(
                                line: line,
                                distance: active.map { abs(index - $0) },
                                metrics: metrics,
                                showsTranslation: model.preferences.showsTranslation,
                                centered: centered,
                                sweep: index == active && model.preferences.sweepLyrics
                                    ? { model.sweep(for: line, in: document) }
                                    : nil,
                                isPlaying: model.player.isPlaying,
                                fontName: model.preferences.lyricFontName
                            )
                            .onTapGesture { model.seek(to: line) }
                            .id(line.id)
                        }
                    }
                    .padding(.vertical, height / 2)
                    .frame(maxWidth: .infinity, alignment: centered ? .center : .leading)
                    .onChange(of: active, initial: true) { _, newValue in
                        guard let newValue else { return }
                        withAnimation(.spring(response: 0.7, dampingFraction: 0.9)) {
                            proxy.scrollTo(document.lines[newValue].id, anchor: .center)
                        }
                    }
                }
            }
            .scrollIndicators(.never)
            .mask {
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .black, location: 0.2),
                        .init(color: .black, location: 0.8),
                        .init(color: .clear, location: 1),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
        }
    }
}

struct ImmersiveLine: View {
    let line: LyricLine
    /// Lines away from the playing line, or nil before the first line.
    let distance: Int?
    let metrics: ImmersiveMetrics
    let showsTranslation: Bool
    let centered: Bool
    /// Sweep progress of the playing line, nil for other lines.
    var sweep: (() -> Double?)?
    var isPlaying = true
    var fontName = ""

    private var isActive: Bool { distance == 0 }

    private var opacity: Double {
        guard let distance else { return 0.3 }
        switch distance {
        case 0: return 1
        case 1: return 0.42
        case 2: return 0.3
        default: return 0.2
        }
    }

    private var blur: Double {
        guard let distance, distance > 1 else { return 0 }
        return min(Double(distance - 1) * 1.2, 4)
    }

    var body: some View {
        VStack(alignment: centered ? .center : .leading, spacing: CGFloat(metrics.line * 0.18)) {
            Group {
                if isActive, let sweep, !line.isInterlude {
                    LiveSweepLine(text: line.text, paused: !isPlaying, progress: sweep)
                } else {
                    Text(line.isInterlude ? "♪" : line.text)
                }
            }
            .font(LyricFont.font(family: fontName, size: metrics.line, weight: .bold))
            if showsTranslation, let translation = line.translation, !translation.isEmpty {
                Text(translation)
                    .font(LyricFont.font(family: fontName, size: metrics.translation, weight: .semibold))
                    .opacity(0.75)
            }
        }
        .foregroundStyle(.white)
        .multilineTextAlignment(centered ? .center : .leading)
        .fixedSize(horizontal: false, vertical: true)
        .opacity(opacity)
        .blur(radius: CGFloat(blur))
        .scaleEffect(isActive ? 1 : 0.96, anchor: centered ? .center : .leading)
        .shadow(color: .black.opacity(isActive ? 0.25 : 0), radius: 12, y: 2)
        .contentShape(Rectangle())
        .animation(.easeOut(duration: 0.45), value: distance)
    }
}

private struct ImmersivePlainLyrics: View {
    let model: AppModel
    let document: LyricsDocument
    let metrics: ImmersiveMetrics
    let centered: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: centered ? .center : .leading, spacing: CGFloat(metrics.spacing * 0.6)) {
                ForEach(document.lines) { line in
                    ImmersiveLine(
                        line: line,
                        distance: 0,
                        metrics: metrics,
                        showsTranslation: model.preferences.showsTranslation,
                        centered: centered,
                        fontName: model.preferences.lyricFontName
                    )
                }
            }
            .padding(.vertical, 80)
            .frame(maxWidth: .infinity, alignment: centered ? .center : .leading)
        }
        .scrollIndicators(.never)
    }
}

private struct ImmersiveControls: View {
    let model: AppModel
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 22) {
            TransportControls(player: model.player, size: 18, spacing: 30)
            LikeButton(model: model, size: 16)
            PlaylistMenu(model: model, size: 16)
            PlaybackMenu(model: model, size: 16)
            VolumeButton(model: model, size: 16)
            Divider().frame(height: 20)
            Button {
                model.preferences.showsTranslation.toggle()
            } label: {
                Label(model.preferences.showsTranslation ? tr("隐藏翻译", "Hide translation") : tr("显示翻译", "Show translation"), systemImage: "character.bubble")
                    .labelStyle(.iconOnly)
                    .font(.system(size: 16, weight: .semibold))
                    .opacity(model.preferences.showsTranslation ? 1 : 0.5)
            }
            .buttonStyle(.plain)
            .noKeyboardFocus()
            .help(model.preferences.showsTranslation ? tr("隐藏翻译", "Hide translation") : tr("显示翻译", "Show translation"))
            Button(action: onClose) {
                Label(tr("退出沉浸歌词", "Exit immersive lyrics"), systemImage: "arrow.down.right.and.arrow.up.left")
                    .labelStyle(.iconOnly)
                    .font(.system(size: 16, weight: .semibold))
            }
            .buttonStyle(.plain)
            .noKeyboardFocus()
            .help(tr("退出沉浸歌词（Esc）", "Exit immersive lyrics (Esc)"))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 26)
        .padding(.vertical, 14)
        .background {
            Capsule().fill(.ultraThinMaterial)
            Capsule().fill(.black.opacity(0.25))
            Capsule().strokeBorder(.white.opacity(0.12), lineWidth: 0.5)
        }
    }
}

/// "Full-screen lyrics" for menus: one item, or one per display.
struct ImmersiveMenuItems: View {
    let model: AppModel

    var body: some View {
        let displays = model.displays.displays
        let shortcut = model.preferences.hotkeysEnabled
            ? model.preferences.hotkeys[.immersive].map { "（\($0.displayString)）" } ?? ""
            : ""
        if displays.count > 1 {
            Menu(tr("沉浸全屏歌词", "Immersive full-screen lyrics") + shortcut) {
                ForEach(displays, id: \.id) { display in
                    Button(display.name) {
                        model.toggleImmersive(on: model.displays.screen(for: display))
                    }
                }
            }
        } else {
            Button(tr("沉浸全屏歌词", "Immersive full-screen lyrics") + shortcut) { model.toggleImmersive() }
        }
    }
}
