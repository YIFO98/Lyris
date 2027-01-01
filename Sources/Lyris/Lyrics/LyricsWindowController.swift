import AppKit
import LyrisKit
import SwiftUI

/// The full lyrics window. Lyris has no Dock icon until this window opens.
@MainActor
final class LyricsWindowController: NSWindowController, NSWindowDelegate {
    private static let autosaveName = "LyrisLyricsWindow"

    init(model: AppModel) {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 920, height: 600),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.identifier = NSUserInterfaceItemIdentifier("lyris.lyrics")
        window.title = "Lyris"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 680, height: 460)
        window.appearance = NSAppearance(named: .darkAqua)
        window.collectionBehavior = [.fullScreenPrimary]

        let hostingView = NSHostingView(rootView: LyricsWindowView(model: model))
        hostingView.sizingOptions = [.minSize]
        window.contentView = hostingView

        super.init(window: window)
        window.delegate = self
        if !window.setFrameUsingName(Self.autosaveName) {
            window.setContentSize(NSSize(width: 920, height: 600))
            window.center()
        }
        window.setFrameAutosaveName(Self.autosaveName)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    func show() {
        guard let window else { return }
        if !window.isVisible {
            moveOntoVisibleScreenIfNeeded(window)
        }
        NSApp.setActivationPolicy(.regular)
        showWindow(nil)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// The saved frame can belong to a display that is no longer connected.
    /// Then the window opens centered on the display under the pointer.
    private func moveOntoVisibleScreenIfNeeded(_ window: NSWindow) {
        let frame = window.frame
        let isVisible = NSScreen.screens.contains { screen in
            let overlap = screen.visibleFrame.intersection(frame)
            return !overlap.isNull && overlap.width >= 120 && overlap.height >= 80
        }
        guard !isVisible else { return }
        let pointer = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(pointer) } ?? NSScreen.main ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else { return }
        let size = NSSize(
            width: min(frame.width, visible.width - 40),
            height: min(frame.height, visible.height - 40)
        )
        window.setFrame(
            NSRect(
                x: visible.midX - size.width / 2,
                y: visible.midY - size.height / 2,
                width: size.width,
                height: size.height
            ),
            display: false
        )
    }

    func windowWillClose(_ notification: Notification) {
        // The window still counts as visible here.
        Task { @MainActor in
            NSApp.refreshLyrisActivationPolicy()
        }
    }
}

// MARK: - Window content

struct LyricsWindowView: View {
    let model: AppModel

    var body: some View {
        let lyrics = model.lyrics
        HStack(spacing: 0) {
            NowPlayingColumn(model: model)
                .frame(width: 300)
                .padding(.leading, 28)
                .padding(.trailing, 12)
            LyricsColumn(model: model)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.top, 8)
        .padding(.bottom, 24)
        .frame(minWidth: 680, minHeight: 460)
        .background {
            ArtworkBackdrop(artwork: model.player.artwork)
                .ignoresSafeArea()
        }
        .environment(\.colorScheme, .dark)
        // The window is driven by the mouse; a focus ring on the first
        // button only looked like a stuck selection.
        .focusEffectDisabled()
        // Not SwiftUI's `.sheet`: see `WindowSheet`.
        .background {
            WindowSheet(
                isPresented: lyrics.showsManualSearch || (lyrics.showsTiming && lyrics.timingKey != nil),
                onDismiss: {
                    lyrics.showsManualSearch = false
                    lyrics.showsTiming = false
                }
            ) {
                if lyrics.showsManualSearch {
                    ManualLyricsSearchView(model: model)
                } else if let track = lyrics.track, let document = lyrics.document, let key = lyrics.timingKey {
                    let generation = lyrics.trackGeneration
                    LyricAlignmentView(
                        model: model, track: track, generation: generation, document: document,
                        cancel: { lyrics.showsTiming = false }
                    ) { timing in
                        if model.isPlayingTrack(track, generation: generation) {
                            lyrics.setTiming(timing, key: key, generation: generation)
                        }
                        lyrics.showsTiming = false
                    }
                }
            }
        }
        .onChange(of: lyrics.timingKey) { _, _ in lyrics.showsTiming = false }
        .onChange(of: lyrics.trackGeneration) { _, _ in lyrics.showsTiming = false }
    }
}

/// Colors from the cover blended into a soft mesh, with fine grain on top
/// so the gradient does not band. Replaces a blurred copy of the cover,
/// which turned muddy grey on busy covers.
struct ArtworkBackdrop: View {
    let artwork: Artwork?
    /// Extra darkening for small surfaces with white text over light covers.
    var shade: Double = 0

    var body: some View {
        let colors = Self.colors(for: artwork)
        ZStack {
            mesh(colors)
            if let grain = Self.grain {
                Image(decorative: grain, scale: 2)
                    .resizable(resizingMode: .tile)
                    .blendMode(.overlay)
                    .opacity(0.2)
            }
            LinearGradient(
                colors: [.black.opacity(0.08 + shade), .black.opacity(0.32 + shade)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .clipped()
        .animation(.easeInOut(duration: 0.9), value: colors)
    }

    @ViewBuilder
    private func mesh(_ colors: [Color]) -> some View {
        if #available(macOS 15.0, *) {
            MeshGradient(
                width: 3,
                height: 3,
                points: [
                    [0, 0], [0.5, 0], [1, 0],
                    [0, 0.5], [0.55, 0.45], [1, 0.5],
                    [0, 1], [0.5, 1], [1, 1],
                ],
                colors: colors,
                smoothsColors: true
            )
        } else {
            ZStack {
                LinearGradient(colors: [colors[0], colors[8]], startPoint: .topLeading, endPoint: .bottomTrailing)
                RadialGradient(colors: [colors[2], colors[2].opacity(0)], center: .topTrailing, startRadius: 0, endRadius: 520)
                RadialGradient(colors: [colors[6], colors[6].opacity(0)], center: .bottomLeading, startRadius: 0, endRadius: 520)
                RadialGradient(colors: [colors[4].opacity(0.8), colors[4].opacity(0)], center: .center, startRadius: 0, endRadius: 360)
            }
        }
    }

    private static func colors(for artwork: Artwork?) -> [Color] {
        guard let palette = artwork?.palette, palette.count == 9 else {
            return Array(repeating: Color(white: 0.13), count: 9)
        }
        return palette.map { Color(nsColor: $0) }
    }

    /// 256×256 random grey pixels, made once.
    static let grain: CGImage? = {
        let side = 256
        var generator = SystemRandomNumberGenerator()
        let bytes = (0..<(side * side)).map { _ in UInt8.random(in: 0...255, using: &generator) }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(
            width: side,
            height: side,
            bitsPerComponent: 8,
            bitsPerPixel: 8,
            bytesPerRow: side,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }()
}

// MARK: - Now playing

private struct NowPlayingColumn: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Spacer(minLength: 0)
            // The queue takes the cover's place, like Spotify's mini player.
            if model.lyricsWindowShowsQueue {
                UpNextList(model: model, rowHeight: 26, fontSize: 13)
                    .padding(14)
                    .frame(width: 260, height: 260)
                    .background {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(.black.opacity(0.28))
                    }
                    .transition(.opacity)
            } else {
                ArtworkView(artwork: model.player.artwork, size: 260, cornerRadius: 14)
                    .overlay(alignment: .bottom) {
                        OnlineArtworkHint(model: model)
                            .padding(.bottom, 14)
                    }
                    .shadow(color: .black.opacity(0.45), radius: 24, y: 12)
                    .transition(.opacity)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(model.player.track?.title ?? tr("没有在播放", "Nothing playing"))
                    .font(.title2.weight(.semibold))
                    .lineLimit(2)
                Text(model.player.track?.artist ?? tr("在 Spotify 或 Apple Music 里播放一首歌", "Play a song in Spotify or Apple Music"))
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if let album = model.player.track?.album, !album.isEmpty {
                    Text(album)
                        .font(.callout)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
            .frame(width: 260, alignment: .leading)
            if model.player.track != nil {
                PlaybackProgress(player: model.player, interactive: true, showsTimes: true, tint: .white)
                    .frame(width: 260)
                ZStack {
                    TransportControls(player: model.player, size: 22, spacing: 40)
                    HStack {
                        PlaylistMenu(model: model, size: 16)
                        Spacer()
                        LikeButton(model: model, size: 17)
                    }
                }
                .frame(width: 260)
                HStack(spacing: 14) {
                    ShuffleButton(model: model, size: 13)
                    RepeatButton(model: model, size: 13)
                    Spacer()
                    VolumeBar(model: model, width: 84, size: 12, tint: .white)
                    QueueButton(isOn: Binding(get: { model.lyricsWindowShowsQueue }, set: { model.lyricsWindowShowsQueue = $0 }), size: 13)
                    DevicesMenu(model: model, size: 13)
                    PlaybackMenu(model: model, size: 14)
                }
                .frame(width: 260)
                LikeNoticeFlash(model: model, compact: true)
                    .frame(width: 260, alignment: .leading)
            }
            Spacer(minLength: 0)
            LyricsToolbar(model: model)
                .frame(width: 260, alignment: .leading)
        }
        .frame(maxHeight: .infinity)
        .animation(.easeOut(duration: 0.2), value: model.lyricsWindowShowsQueue)
    }
}

/// Source line and the lyrics actions menu.
private struct LyricsToolbar: View {
    let model: AppModel

    var body: some View {
        let lyrics = model.lyrics
        let preferences = model.preferences
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                if let source = lyrics.document?.source {
                    Text(tr("歌词来源：\(source)", "Lyrics source: \(L10n.service(source))"))
                }
                if lyrics.timing != .original {
                    Text(tr("本曲：\(lyrics.timing.label)", "This song: \(lyrics.timing.label)"))
                }
                if preferences.lyricOffset != 0 {
                    Text(tr("全局：\(OffsetFormatter.string(preferences.lyricOffset))", "Global: \(OffsetFormatter.string(preferences.lyricOffset))"))
                }
                if let status = LyricsToolbarStatus.text(lyrics.translation) {
                    Text(status)
                        .lineLimit(2)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            Spacer()
            if lyrics.timingKey != nil {
                Button { lyrics.showsTiming = true } label: {
                    Image(systemName: "waveform").font(.system(size: 15))
                }
                .buttonStyle(.plain)
                .help(tr("本曲对齐 · 听歌或点一句", "Align this song by listening or tapping a line"))
            }
            ScreenStyleMenu(model: model, size: 15)
            Menu {
                Button(tr("重新搜索歌词", "Search for lyrics again")) { lyrics.retry() }
                    .disabled(lyrics.track == nil)
                Button(tr("手动搜索歌词…", "Search Lyrics by Hand…")) { lyrics.showsManualSearch = true }
                    .disabled(lyrics.track == nil)
                Divider()
                Button(tr("导入 LRC 文件…", "Import LRC File…")) { lyrics.importLRC() }
                    .disabled(lyrics.track == nil)
                Button(tr("导出 LRC 文件…", "Export LRC File…")) { lyrics.exportLRC() }
                    .disabled(lyrics.document == nil)
                if let current = lyrics.track, let selected = lyrics.document, lyrics.isShowingImportedLyrics {
                    Button(tr("移除本曲导入稿（保留备份）", "Remove This Song’s Import (Keep Backup)")) {
                        lyrics.removeImportedLyrics(for: current, displaying: selected)
                    }
                } else if lyrics.document?.source == LyricsDocument.manualSource {
                    Text(tr("此稿仅供显示，可为本曲另行导入", "Read-only lyrics. Import a copy for this song."))
                }
                Divider()
                if lyrics.canTranslateAnyway {
                    Button(tr("翻译这首（不管语言设置）", "Translate this song (ignore language rules)")) { lyrics.translateAnyway() }
                } else if lyrics.isTranslationForced {
                    Button(tr("这首恢复按语言设置", "Follow language rules for this song again")) { lyrics.stopTranslatingAnyway() }
                }
                Button(tr("重新翻译", "Translate again")) { lyrics.retranslate() }
                    .disabled(lyrics.document == nil || lyrics.canTranslateAnyway)
                Divider()
                Menu(tr("屏幕上显示", "Show on screen")) {
                    ScreenStyleMenuItems(model: model)
                }
                ImmersiveMenuItems(model: model)
                Divider()
                Button(tr("本曲对齐…", "Align This Song…"), systemImage: "waveform") { lyrics.showsTiming = true }
                    .disabled(lyrics.timingKey == nil)
                Button(tr("全部歌曲提前 0.5 秒", "All songs 0.5 s earlier")) { preferences.lyricOffset -= 0.5 }
                Button(tr("全部歌曲推后 0.5 秒", "All songs 0.5 s later")) { preferences.lyricOffset += 0.5 }
                Button(tr("全局时间校准归零", "Reset global timing")) { preferences.lyricOffset = 0 }
                    .disabled(preferences.lyricOffset == 0)
                Divider()
                Button(tr("听歌足迹与统计…", "Listening History & Stats…")) { model.openHistorySettings() }
                Button(tr("打开设置…", "Open Settings…")) { model.openSettings() }
                    .keyboardShortcut(",", modifiers: .command)
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 17))
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(tr("歌词选项", "Lyrics options"))
        }
    }
}

enum LyricsToolbarStatus {
    static func text(_ status: LyricsController.TranslationStatus) -> String? {
        switch status {
        case .idle, .notNeeded(.sameLanguage): nil
        case .notNeeded(.otherChineseScript(let script)):
            tr("\(script == .traditional ? "繁体" : "简体")中文，按设置没翻（「…」里可翻这首）", "\(script == .traditional ? "Traditional" : "Simplified") Chinese, skipped by your settings (translate it from the “…” menu)")
        case .notNeeded(.language(let code)):
            tr("\(TranslationLanguageChoice.name(for: code))，按设置没翻（「…」里可翻这首）", "\(TranslationLanguageChoice.name(for: code)), skipped by your settings (translate it from the “…” menu)")
        case .off: tr("自动翻译已关，这首歌还没有存档", "Auto-translate is off, and this song has no archive yet")
        case .builtIn: tr("翻译：歌词自带", "Translation: included with the lyrics")
        case .translating(let engine): tr("正在用\(engine)翻译…", "Translating with \(engine)…")
        case .archived(let engine): tr("本地存档（0 消耗）· \(engine)", "Local archive (no cost) · \(engine)")
        case .translated(let engine, nil): tr("新翻译 · \(engine)", "New translation · \(engine)")
        case .translated(let engine, let note?): "\(engine)（\(note)）"
        case .polishing(let shown, let engine): tr("\(shown)，\(engine) 润色中…", "\(shown), \(engine) polishing…")
        case .failed(let message): tr("翻译失败：\(message)", "Translation failed: \(message)")
        }
    }
}

enum OffsetFormatter {
    static func string(_ offset: Double) -> String {
        let value = String(format: "%.1f", abs(offset))
        if offset > 0 { return tr("推后 \(value) 秒", "\(value) s later") }
        if offset < 0 { return tr("提前 \(value) 秒", "\(value) s earlier") }
        return tr("无", "None")
    }
}

// MARK: - Lyrics

private struct LyricsColumn: View {
    let model: AppModel

    var body: some View {
        let lyrics = model.lyrics
        Group {
            if model.player.track == nil {
                ContentUnavailableView(
                    tr("没有在播放", "Nothing playing"),
                    systemImage: "music.note",
                    description: Text(tr("在 Spotify 或 Apple Music 里播放一首歌，歌词会显示在这里。", "Play a song in Spotify or Apple Music and its lyrics will show here."))
                )
            } else {
                switch lyrics.state {
                case .idle, .loading:
                    ProgressView(tr("正在找歌词…", "Looking for lyrics…"))
                        .controlSize(.large)
                case .notFound:
                    ContentUnavailableView {
                        Label(tr("没有找到歌词", "No lyrics found"), systemImage: "text.magnifyingglass")
                    } description: {
                        Text(tr("自动没找到。可以换个写法手动搜索歌词，或导入自己的 LRC 文件，以后播放会自动使用。", "The automatic search found nothing. Search for lyrics by hand with another spelling, or import your own LRC file; it will be used whenever the song plays."))
                    } actions: {
                        Button(tr("手动搜索…", "Search by Hand…")) { lyrics.showsManualSearch = true }
                        Button(tr("导入 LRC 文件…", "Import LRC File…")) { lyrics.importLRC() }
                        Button(tr("重新搜索", "Search again")) { lyrics.retry() }
                    }
                case .failed(let message):
                    ContentUnavailableView {
                        Label(tr("歌词加载失败", "Could not load lyrics"), systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(message)
                    } actions: {
                        Button(tr("重试", "Retry")) { lyrics.retry() }
                    }
                case .loaded(let document):
                    switch document.kind {
                    case .synced:
                        SyncedLyricsList(model: model, document: document)
                    case .unsynced:
                        PlainLyricsList(model: model, document: document)
                    case .instrumental:
                        ContentUnavailableView(
                            tr("纯音乐", "Instrumental"),
                            systemImage: "music.note",
                            description: Text(tr("这首歌没有歌词，请欣赏。", "This song has no lyrics. Enjoy."))
                        )
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottom) {
            if let explanation = lyrics.explanation {
                ExplanationCard(explanation: explanation) {
                    lyrics.dismissExplanation()
                }
                .padding(.horizontal, 28)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.86), value: lyrics.explanation)
    }
}

/// What the API model said about a line, under the lyrics.
struct ExplanationCard: View {
    let explanation: LyricsController.LineExplanation
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "sparkles")
                    .foregroundStyle(.secondary)
                Text("“\(explanation.line)”")
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(2)
                Spacer(minLength: 8)
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .frame(width: 22, height: 22)
                        .background(.white.opacity(0.1), in: Circle())
                }
                .buttonStyle(.plain)
                .noKeyboardFocus()
                .help(tr("收起解释", "Close explanation"))
            }
            switch explanation.phase {
            case .loading(let text):
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(text).foregroundStyle(.secondary)
                }
                .font(.system(size: 14))
            case .done(let text, let source):
                // Two to five sentences: plain text, no scroll view, so the
                // card is as tall as the answer.
                Text(text)
                    .font(.system(size: 15))
                    .lineSpacing(4)
                    .lineLimit(12)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                Text(source)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(maxWidth: 560, alignment: .leading)
        .background {
            let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
            shape.fill(.ultraThinMaterial)
            shape.fill(.black.opacity(0.25))
            shape.strokeBorder(.white.opacity(0.12), lineWidth: 0.5)
        }
        .shadow(color: .black.opacity(0.3), radius: 18, y: 8)
    }
}

/// Right-click menu shared by synced and plain lyric lines.
private struct LyricLineMenu: View {
    let model: AppModel
    let line: LyricLine
    var canSeek = true

    var body: some View {
        if canSeek {
            Button(tr("从这一句开始播放", "Play from this line"), systemImage: "play") { model.seek(to: line) }
        }
        let reason = model.lyrics.explanationUnavailableReason
        Button(tr("解释这一句", "Explain this line"), systemImage: "sparkles") { model.lyrics.explain(line) }
            .disabled(line.isInterlude)
        if let reason {
            Text(reason)
        }
        Divider()
        Button(tr("复制这一句", "Copy this line"), systemImage: "doc.on.doc") {
            let text = [line.text, line.translation].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
    }
}

/// Synced lyrics that follow playback. Clicking a line seeks to it.
private struct SyncedLyricsList: View {
    let model: AppModel
    let document: LyricsDocument

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                TimelineView(.periodic(from: .now, by: 0.1)) { _ in
                    let active = document.activeLineIndex(at: model.lyricPosition())
                    VStack(alignment: .leading, spacing: 22) {
                        ForEach(Array(document.lines.enumerated()), id: \.element.id) { index, line in
                            SyncedLyricRow(
                                line: line,
                                distance: active.map { abs(index - $0) },
                                showsTranslation: model.preferences.showsTranslation,
                                isExplained: model.lyrics.explanation?.lineID == line.id,
                                sweep: index == active && model.preferences.sweepLyrics
                                    ? { model.sweep(for: line, in: document) }
                                    : nil,
                                isPlaying: model.player.isPlaying,
                                fontName: model.preferences.lyricFontName
                            ) {
                                model.seek(to: line)
                            }
                            .contextMenu { LyricLineMenu(model: model, line: line) }
                            .id(line.id)
                        }
                    }
                    .padding(.horizontal, 36)
                    .padding(.vertical, 220)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onChange(of: active, initial: true) { _, newValue in
                        guard let newValue else { return }
                        withAnimation(.spring(response: 0.55, dampingFraction: 0.88)) {
                            proxy.scrollTo(document.lines[newValue].id, anchor: UnitPoint(x: 0, y: 0.38))
                        }
                    }
                }
            }
            .scrollIndicators(.never)
            .mask {
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .black, location: 0.12),
                        .init(color: .black, location: 0.85),
                        .init(color: .clear, location: 1),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
        }
    }
}

private struct SyncedLyricRow: View {
    let line: LyricLine
    /// Lines away from the active line, or nil before the first line.
    let distance: Int?
    let showsTranslation: Bool
    var isExplained = false
    /// Sweep progress of the playing line, nil for other lines.
    var sweep: (() -> Double?)?
    var isPlaying = true
    var fontName = ""
    let onSelect: () -> Void

    @State private var isHovering = false

    private var isActive: Bool { distance == 0 }

    private var opacity: Double {
        guard let distance else { return 0.4 }
        switch distance {
        case 0: return 1
        case 1: return 0.5
        default: return 0.32
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Group {
                if isActive, let sweep, !line.isInterlude {
                    LiveSweepLine(text: line.text, paused: !isPlaying, progress: sweep)
                } else {
                    Text(line.isInterlude ? "♪" : line.text)
                }
            }
            .font(LyricFont.font(family: fontName, size: 28, weight: .bold))
            if showsTranslation, let translation = line.translation, !translation.isEmpty {
                Text(translation)
                    .font(LyricFont.font(family: fontName, size: 18, weight: .medium))
                    .opacity(0.8)
            }
        }
        .foregroundStyle(.white.opacity(isHovering && !isActive ? max(opacity, 0.7) : opacity))
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
        .scaleEffect(isActive ? 1 : 0.97, anchor: .leading)
        .padding(.vertical, 4)
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(.white.opacity(isExplained ? 0.1 : isHovering ? 0.07 : 0))
        }
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .onTapGesture(perform: onSelect)
        .help(tr("点一下从这一句开始播放，右键可以让 AI 解释这一句", "Click to play from this line; right-click to have AI explain it"))
        .animation(.easeOut(duration: 0.3), value: distance)
        .animation(.easeOut(duration: 0.15), value: isHovering)
    }
}

/// Lyrics without timestamps: plain, selectable text.
private struct PlainLyricsList: View {
    let model: AppModel
    let document: LyricsDocument

    var body: some View {
        let showsTranslation = model.preferences.showsTranslation
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Label(tr("这份歌词没有时间轴，不会跟着播放滚动。", "These lyrics have no timing and will not scroll with playback."), systemImage: "info.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 8)
                ForEach(document.lines) { line in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(line.text)
                            .font(LyricFont.font(family: model.preferences.lyricFontName, size: 20, weight: .semibold))
                        if showsTranslation, let translation = line.translation, !translation.isEmpty {
                            Text(translation)
                                .font(LyricFont.font(family: model.preferences.lyricFontName, size: 15, weight: .regular))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .contextMenu { LyricLineMenu(model: model, line: line, canSeek: false) }
                }
            }
            .textSelection(.enabled)
            .padding(36)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.never)
    }
}
