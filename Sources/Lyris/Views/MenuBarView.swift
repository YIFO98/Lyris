import AppKit
import LyrisKit
import SwiftUI

/// The status-item icon. It is always alive, so it also hands the SwiftUI
/// settings action to AppKit code.
struct MenuBarLabel: View {
    let model: AppModel
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Image(systemName: "music.quarternote.3")
            .accessibilityLabel("Lyris")
            .onAppear {
                model.openSettingsAction = { openSettings() }
            }
    }
}

/// Window shown from the menu-bar icon.
struct MenuBarView: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PlayerStatusView(model: model)
            Divider()
            PresentationControls(model: model)
            HideAndImmersiveRow(model: model)
            Divider()
            footer
        }
        .padding(16)
        .frame(width: 340)
    }

    private var footer: some View {
        HStack(spacing: 4) {
            Button {
                model.openLyricsWindow()
            } label: {
                Label("歌词窗口", systemImage: "quote.bubble")
            }
            Spacer()
            Button {
                model.openSettings()
            } label: {
                Label("设置", systemImage: "gearshape")
            }
            .keyboardShortcut(",", modifiers: .command)
            Button {
                NSApp.terminate(nil)
            } label: {
                Label("退出", systemImage: "power")
            }
            .keyboardShortcut("q", modifiers: .command)
        }
        .buttonStyle(.borderless)
        .labelStyle(.titleAndIcon)
        .font(.callout)
    }
}

private struct PlayerStatusView: View {
    let model: AppModel

    var body: some View {
        switch model.player.status {
        case .starting:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在连接 Spotify…").foregroundStyle(.secondary)
            }
        case .notInstalled:
            Notice(
                symbol: "exclamationmark.triangle",
                title: "没有找到 Spotify",
                detail: "Lyris 读取 Spotify 桌面版的播放信息，请先安装 Spotify。"
            ) {
                Link("下载 Spotify", destination: URL(string: "https://www.spotify.com/download/mac/")!)
            }
        case .notRunning:
            Notice(symbol: "moon.zzz", title: "Spotify 没有在运行", detail: "打开 Spotify 播放音乐，歌词会自动出现。") {
                Button("打开 Spotify") { model.player.openSpotify() }
            }
        case .needsPermission:
            Notice(
                symbol: "lock.shield",
                title: "需要允许 Lyris 控制 Spotify",
                detail: "在「系统设置 › 隐私与安全性 › 自动化」里，打开 Lyris 下面的 Spotify 开关。"
            ) {
                HStack {
                    Button("打开系统设置") { SystemSettings.openAutomation() }
                    Button("重新检查") { model.player.refresh() }
                }
            }
        case .failed(let message):
            Notice(symbol: "exclamationmark.triangle", title: "读取 Spotify 出错", detail: message) {
                Button("重试") { model.player.refresh() }
            }
        case .ready:
            if model.player.track != nil {
                NowPlayingSection(model: model)
            } else {
                Notice(symbol: "pause.circle", title: "Spotify 没有在播放", detail: "开始播放后，这里会显示歌曲和歌词。") {
                    EmptyView()
                }
            }
        }
    }
}

private struct NowPlayingSection: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                ArtworkView(artwork: model.player.artwork, size: 60, cornerRadius: 10)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.player.track?.title ?? "")
                        .font(.headline)
                        .lineLimit(2)
                    Text(model.player.track?.artist ?? "")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Text(model.player.track?.album ?? "")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
            MenuLyricPreview(model: model)
            PlaybackProgress(player: model.player, interactive: true, showsTimes: true, tint: .accentColor)
            ZStack {
                TransportControls(player: model.player, size: 16, spacing: 30)
                HStack {
                    Spacer()
                    LikeButton(model: model, size: 15)
                }
            }
            .frame(maxWidth: .infinity)
        }
    }
}

private struct MenuLyricPreview: View {
    let model: AppModel

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.1)) { _ in
            let moment = model.moment()
            VStack(alignment: .leading, spacing: 6) {
                if moment.current != nil || moment.next != nil {
                    line(moment.current, style: .current)
                    if model.preferences.showsTranslation,
                       let translation = moment.current?.translation, !translation.isEmpty {
                        Text(translation)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    line(moment.next, style: .upcoming)
                } else {
                    Text(statusText)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            .lineLimit(2)
            .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
            .padding(12)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .animation(.easeOut(duration: 0.25), value: moment.index)
        }
    }

    private enum LineStyle { case current, upcoming }

    @ViewBuilder
    private func line(_ line: LyricLine?, style: LineStyle) -> some View {
        if let line {
            Text(line.isInterlude ? "♪" : line.text)
                .font(style == .current ? .body.weight(.semibold) : .callout)
                .foregroundStyle(style == .current ? .primary : .tertiary)
                .id(line.id)
                .transition(.opacity)
        }
    }

    private var statusText: String {
        switch model.lyrics.state {
        case .idle: return ""
        case .loading: return "正在找歌词…"
        case .notFound: return "没有找到这首歌的歌词。可以在歌词窗口里导入 LRC 文件。"
        case .failed(let message): return message
        case .loaded(let document):
            switch document.kind {
            case .instrumental: return "纯音乐，请欣赏"
            case .unsynced: return "这份歌词没有时间轴，可以在歌词窗口里阅读全文。"
            case .synced: return "前奏中…"
            }
        }
    }
}

private struct PresentationControls: View {
    let model: AppModel

    var body: some View {
        @Bindable var preferences = model.preferences
        let displays = model.displays.displays
        VStack(alignment: .leading, spacing: 8) {
            Text(displays.count > 1 ? "每块屏幕上显示" : "屏幕上显示")
                .font(.caption)
                .foregroundStyle(.secondary)
            if displays.count > 1 {
                ForEach(displays, id: \.id) { display in
                    HStack {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(display.name)
                                .lineLimit(1)
                            Text(DisplayLabel.tags(for: display))
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                        Spacer(minLength: 8)
                        Picker(display.name, selection: styleBinding(for: display)) {
                            ForEach(OverlayStyle.allCases) { style in
                                Text(style.title).tag(style)
                            }
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                    .font(.callout)
                }
            } else {
                Picker("屏幕上显示", selection: everywhereBinding) {
                    ForEach(OverlayStyle.allCases) { style in
                        Text(style.title).tag(style)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            if preferences.desktopLyricsLocked {
                Toggle("锁定桌面歌词（鼠标穿透）", isOn: $preferences.desktopLyricsLocked)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(.callout)
            }
        }
    }

    private func styleBinding(for display: DisplayDescriptor) -> Binding<OverlayStyle> {
        Binding {
            model.style(for: display)
        } set: { style in
            model.setStyle(style, for: display)
        }
    }

    /// With one display, the picker sets the default so a display plugged
    /// in later gets the same style.
    private var everywhereBinding: Binding<OverlayStyle> {
        Binding {
            model.displays.displays.first.map { model.style(for: $0) } ?? model.preferences.defaultStyle
        } set: { style in
            model.setStyleEverywhere(style)
        }
    }
}

/// Hidden state with a way back, and full-screen lyrics.
private struct HideAndImmersiveRow: View {
    let model: AppModel

    var body: some View {
        HStack(spacing: 8) {
            if let reason = model.hideReason {
                Label(Self.text(for: reason), systemImage: "eye.slash")
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Spacer(minLength: 8)
                Button("仍然显示") { model.showLyricsAnyway() }
                    .controlSize(.small)
            } else {
                Button {
                    model.lyricsHiddenManually = true
                } label: {
                    Label("暂时隐藏", systemImage: "eye.slash")
                }
                .help(hint(for: .toggleLyrics, fallback: "隐藏屏幕上的歌词，歌词窗口不受影响"))
                Spacer(minLength: 8)
                immersiveButton
            }
        }
        .buttonStyle(.borderless)
        .font(.callout)
    }

    @ViewBuilder
    private var immersiveButton: some View {
        let displays = model.displays.displays
        if displays.count > 1 {
            Menu {
                ForEach(displays, id: \.id) { display in
                    Button(display.name) {
                        model.toggleImmersive(on: model.displays.screen(for: display))
                    }
                }
            } label: {
                Label("沉浸全屏", systemImage: "arrow.up.left.and.arrow.down.right")
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(hint(for: .immersive, fallback: "选一块屏幕铺满大字歌词"))
        } else {
            Button {
                model.toggleImmersive()
            } label: {
                Label("沉浸全屏", systemImage: "arrow.up.left.and.arrow.down.right")
            }
            .help(hint(for: .immersive, fallback: "铺满屏幕的大字歌词"))
        }
    }

    private func hint(for action: HotkeyAction, fallback: String) -> String {
        guard model.preferences.hotkeysEnabled, let combo = model.preferences.hotkeys[action] else { return fallback }
        return "\(fallback)（\(combo.displayString)）"
    }

    static func text(for reason: AutoHide.Reason) -> String {
        switch reason {
        case .manual: "歌词已隐藏"
        case .app(let name): "\(name) 正在运行，歌词已隐藏"
        }
    }
}

private struct Notice<Actions: View>: View {
    let symbol: String
    let title: String
    let detail: String
    @ViewBuilder let actions: Actions

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 22))
                .foregroundStyle(.secondary)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline)
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                actions
                    .controlSize(.small)
            }
        }
    }
}

enum SystemSettings {
    static func openAutomation() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
            NSWorkspace.shared.open(url)
        }
    }
}
