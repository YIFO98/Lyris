import AppKit
import LyrisKit
import SwiftUI
import UniformTypeIdentifiers

/// Settings tab: global shortcuts, hiding while recording, and links for
/// Shortcuts automations.
struct ControlsSettings: View {
    let model: AppModel

    var body: some View {
        @Bindable var preferences = model.preferences
        Form {
            Section {
                Toggle("启用全局快捷键", isOn: $preferences.hotkeysEnabled)
                ForEach(HotkeyAction.allCases) { action in
                    LabeledContent(action.title) {
                        HotkeyRecorder(model: model, action: action)
                    }
                    .disabled(!preferences.hotkeysEnabled)
                }
                HStack {
                    Spacer()
                    Button("恢复默认") { preferences.hotkeys = HotkeyAction.defaults }
                        .disabled(preferences.hotkeys == HotkeyAction.defaults)
                }
            } header: {
                Text("全局快捷键")
            } footer: {
                Text("在任何应用里都能用，不需要辅助功能权限。组合里要有 ⌘ 或 ⌃：从 macOS 15 起，只用 ⌥ 或 ⇧ 的组合不再交给其他应用。默认都是 ⌃⌥⌘ 加一个键。点按钮后按下新组合，按 Esc 取消，按 ⌫ 清除。")
            }

            AutoHideSection(model: model)

            Section {
                ForEach(LinkRow.all, id: \.command.url) { row in
                    LabeledContent(row.title) {
                        HStack(spacing: 6) {
                            Text(row.command.url.absoluteString)
                                .font(.system(.callout, design: .monospaced))
                                .textSelection(.enabled)
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(row.command.url.absoluteString, forType: .string)
                            } label: {
                                Image(systemName: "doc.on.doc")
                            }
                            .buttonStyle(.borderless)
                            .help("拷贝链接")
                        }
                    }
                }
            } header: {
                Text("快捷指令和链接")
            } footer: {
                Text("macOS 不让普通应用直接读专注模式，可以用「快捷指令」的自动化代劳：在「自动化」里按专注模式（比如勿扰模式）打开时，加一个打开 URL 的操作填 lyris://hide；关闭时再建一个填 lyris://show。同样的办法也能按某个 App 打开或关闭来隐藏。终端里可以用 open lyris://toggle。")
            }
        }
        .formStyle(.grouped)
    }
}

private struct LinkRow {
    let title: String
    let command: LyrisCommand

    static let all = [
        LinkRow(title: "隐藏歌词", command: .hide),
        LinkRow(title: "显示歌词", command: .show),
        LinkRow(title: "显示 / 隐藏", command: .toggle),
        LinkRow(title: "沉浸全屏 开 / 关", command: .immersive),
        LinkRow(title: "收藏当前歌", command: .like),
    ]
}

// MARK: - Shortcut recorder

private struct HotkeyRecorder: View {
    let model: AppModel
    let action: HotkeyAction

    @State private var isRecording = false
    @State private var monitor: Any?
    @State private var message: String?

    var body: some View {
        let combo = model.preferences.hotkeys[action]
        let failed = model.preferences.hotkeysEnabled && model.hotkeys.failures.contains(action)
        VStack(alignment: .trailing, spacing: 3) {
            HStack(spacing: 6) {
                Button {
                    isRecording ? stop() : start()
                } label: {
                    Text(isRecording ? "按下新组合…" : combo?.displayString ?? "未设置")
                        .font(.system(.body, design: .rounded))
                        .frame(minWidth: 96)
                }
                .foregroundStyle(isRecording ? AnyShapeStyle(Color.accentColor) : combo == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                if combo != nil, !isRecording {
                    Button {
                        model.preferences.hotkeys[action] = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.borderless)
                    .help("清除这个快捷键")
                }
            }
            if let message {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.orange)
            } else if failed {
                Text("被别的应用占用了，换一个组合")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .onDisappear {
            if isRecording { stop() }
        }
    }

    private func start() {
        message = nil
        isRecording = true
        model.hotkeys.suspend()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated {
                handle(event)
            }
            return nil
        }
    }

    private func stop() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        monitor = nil
        if isRecording {
            isRecording = false
            model.hotkeys.resume()
        }
    }

    private func handle(_ event: NSEvent) {
        let combo = KeyCombo(event: event)
        if combo.modifiers.isEmpty {
            switch event.keyCode {
            case 53: // Esc
                message = nil
                stop()
                return
            case 51, 117: // Delete, Forward Delete
                model.preferences.hotkeys[action] = nil
                message = nil
                stop()
                return
            default:
                break
            }
        }
        guard combo.isAllowed else {
            message = combo.modifiers.contains(.command) || combo.modifiers.contains(.control)
                ? "这个键用不了，换一个"
                : "要包含 ⌘ 或 ⌃"
            return
        }
        if let other = HotkeyAction.conflict(for: combo, assigning: action, in: model.preferences.hotkeys) {
            message = "和「\(other.title)」重复了"
            return
        }
        message = nil
        model.preferences.hotkeys[action] = combo
        stop()
    }
}

// MARK: - Auto hide

private struct AutoHideSection: View {
    let model: AppModel

    var body: some View {
        @Bindable var preferences = model.preferences
        let running = model.autoHide.running
        let available = WatchedApp.suggestions.filter { app in
            !preferences.watchedApps.contains { $0.bundleID == app.bundleID } && AutoHideMonitor.isInstalled(app)
        }
        Section {
            Toggle("这些应用运行时，隐藏屏幕上的歌词", isOn: $preferences.autoHideEnabled)
            ForEach(preferences.watchedApps) { app in
                HStack {
                    Text(app.name)
                    if running.contains(app.bundleID) {
                        Text("运行中")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(.quaternary, in: Capsule())
                    }
                    Spacer()
                    Button {
                        preferences.watchedApps.removeAll { $0.bundleID == app.bundleID }
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .help("不再因为它隐藏")
                }
                .disabled(!preferences.autoHideEnabled)
            }
            HStack {
                Menu("添加应用") {
                    ForEach(available) { app in
                        Button(app.name) { preferences.watchedApps.append(app) }
                    }
                    if !available.isEmpty { Divider() }
                    Button("选择其他应用…") { pickApp() }
                }
                .fixedSize()
                Spacer()
            }
            .disabled(!preferences.autoHideEnabled)
        } header: {
            Text("自动隐藏")
        } footer: {
            Text("只隐藏桌面歌词、卡片和刘海，歌词窗口和沉浸全屏不受影响。macOS 没有公开接口判断「是否正在录屏」，所以按这些应用是否在运行来判断；会议软件常整天开着，加上后不开会时也会隐藏。菜单栏里随时可以点「仍然显示」，直到那个应用退出。")
        }
    }

    private func pickApp() {
        let panel = NSOpenPanel()
        panel.title = "选择运行时要隐藏歌词的应用"
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url,
              let bundleID = Bundle(url: url)?.bundleIdentifier else { return }
        guard !model.preferences.watchedApps.contains(where: { $0.bundleID == bundleID }) else { return }
        var name = FileManager.default.displayName(atPath: url.path)
        if name.hasSuffix(".app") { name.removeLast(4) }
        model.preferences.watchedApps.append(WatchedApp(bundleID: bundleID, name: name))
    }
}
