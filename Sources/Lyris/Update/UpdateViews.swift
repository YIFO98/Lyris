import AppKit
import LyrisKit
import SwiftUI

/// Compact update banner displayed near the top of `MenuBarView` only when an
/// unskipped update is available (or actively downloading/installing).
struct MenuBarUpdateBanner: View {
    let updater: UpdateController
    var onOpenAbout: () -> Void
    @Environment(\.dismiss) private var dismiss

    @ViewBuilder
    var body: some View {
        if let release = updater.unskippedAvailableRelease {
            bannerContainer {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(BrandBackdrop.coral)
                    Text(tr("发现新版本 \(release.version)", "New version \(release.version)"))
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button(tr("立即更新", "Update")) {
                        updater.downloadAndInstall()
                    }
                    .buttonStyle(AccentBannerChipStyle())
                    Button(tr("查看", "View")) {
                        onOpenAbout()
                        dismiss()
                    }
                    .buttonStyle(ChipButtonStyle())
                }
            }
        } else if let pending = updater.pendingRelease, !updater.isSkipped(pending) {
            switch updater.state {
            case .downloading(let progress):
                bannerContainer {
                    HStack(spacing: 8) {
                        ProgressView(value: min(1, max(0, progress)))
                            .progressViewStyle(.linear)
                            .tint(BrandBackdrop.coral)
                            .frame(maxWidth: .infinity)
                        Text("\(Int((progress * 100).rounded()))%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.85))
                        Button(tr("查看", "View")) {
                            onOpenAbout()
                            dismiss()
                        }
                        .buttonStyle(ChipButtonStyle())
                    }
                }
            case .installing:
                bannerContainer {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text(tr("正在校验并安装 \(pending.version)…", "Verifying & installing \(pending.version)…"))
                            .font(.caption)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                    }
                }
            default:
                EmptyView()
            }
        }
    }

    private func bannerContainer<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return content()
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .background {
                shape.fill(BrandBackdrop.coral.opacity(0.16))
                shape.strokeBorder(BrandBackdrop.coral.opacity(0.38), lineWidth: 0.75)
            }
    }
}

private struct AccentBannerChipStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Chip(configuration: configuration)
    }

    private struct Chip: View {
        let configuration: Configuration
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    Capsule().fill(
                        BrandBackdrop.coral.opacity(
                            configuration.isPressed ? 0.72 : hovering ? 0.96 : 0.86
                        )
                    )
                )
                .foregroundStyle(.white)
                .contentShape(Capsule())
                .onHover { hovering = $0 }
        }
    }
}

/// Self-contained Software Update card for `AboutSettings`.
struct AboutUpdateCard: View {
    let updater: UpdateController
    @State private var showsAdvanced = false

    var body: some View {
        @Bindable var updater = updater

        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 10) {
                Label(tr("软件更新", "Software Update"), systemImage: "arrow.triangle.2.circlepath")
                    .font(.callout.weight(.semibold))
                Spacer()
                Button(tr("检查更新", "Check for Updates")) {
                    updater.checkNow()
                }
                .controlSize(.small)
                .disabled(updater.isBusy)
            }

            HStack {
                Text(tr("自动检查更新", "Check for updates automatically"))
                    .font(.callout)
                Spacer()
                Toggle(tr("自动检查更新", "Check for updates automatically"), isOn: $updater.autoCheck)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }

            statusView

            Divider()
                .opacity(0.45)

            DisclosureGroup(
                tr("更新源与测试版设置", "Update Source & Beta Settings"),
                isExpanded: $showsAdvanced
            ) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(tr("接收测试版（Beta）更新", "Receive beta updates"))
                            .font(.callout)
                        Spacer()
                        Toggle(tr("接收测试版（Beta）更新", "Receive beta updates"), isOn: $updater.includeBeta)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .onChange(of: updater.includeBeta) { _, _ in
                                if case .upToDate = updater.state {
                                    updater.checkNow()
                                }
                            }
                    }

                    VStack(alignment: .leading, spacing: 5) {
                        Text(tr("自定义更新源", "Custom update source"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        HStack(spacing: 6) {
                            TextField(
                                tr("自定义更新源", "Custom update source"),
                                text: $updater.customBaseURL,
                                prompt: Text("https://…")
                            )
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .font(.callout)
                            .onSubmit {
                                updater.checkNow()
                            }
                            if !updater.customBaseURL.isEmpty {
                                Button(tr("清除", "Clear")) {
                                    updater.customBaseURL = ""
                                }
                                .controlSize(.small)
                            }
                        }
                        Text(Self.sourceNote(signed: updater.verifiesSignatures, direct: updater.hasDirectSource))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.top, 8)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: 460, alignment: .leading)
        .background {
            let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
            shape.fill(Color.primary.opacity(0.05))
            shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
        }
    }

    @ViewBuilder
    private var statusView: some View {
        switch updater.state {
        case .idle:
            if let last = updater.lastCheckedAt {
                Text(tr("上次检查：\(Self.formatTimestamp(last))", "Last checked: \(Self.formatTimestamp(last))"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text(updater.verifiesSignatures
                    ? tr("支持国内直连更新与 Ed25519 签名校验", "Supports China-direct updates with Ed25519 verification")
                    : tr("从 GitHub 官方仓库检查更新", "Checks the official GitHub repository for updates"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

        case .checking:
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text(tr("正在检查更新…", "Checking for updates…"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

        case .upToDate:
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text(tr(
                        "当前已是最新版本（\(updater.currentVersion)）",
                        "Lyris \(updater.currentVersion) is currently the newest version."
                    ))
                    .font(.callout)
                }
                if let last = updater.lastCheckedAt {
                    Text(tr("上次检查：\(Self.formatTimestamp(last))", "Last checked: \(Self.formatTimestamp(last))"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

        case .available(let release):
            availableReleaseBox(release)

        case .downloading(let progress):
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(tr("正在下载更新包…", "Downloading update…"))
                        .font(.callout)
                    Spacer()
                    Text("\(Int((progress * 100).rounded()))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Button(tr("取消", "Cancel")) {
                        updater.cancelDownload()
                    }
                    .controlSize(.mini)
                }
                ProgressView(value: min(1, max(0, progress)))
                    .progressViewStyle(.linear)
                    .tint(BrandBackdrop.coral)
            }

        case .installing:
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text(updater.verifiesSignatures
                    ? tr("正在校验签名并安装更新，即将自动重启…", "Verifying signature and installing; restarting shortly…")
                    : tr("正在安装更新，即将自动重启…", "Installing; restarting shortly…"))
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }

        case .installedInFinder(let appURL):
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "checkmark.seal.fill")
                        .foregroundStyle(.green)
                    Text(tr(
                        "新版本已通过校验，因当前目录不可直接写入，已在访达中打开，请拖入「应用程序」文件夹替换。",
                        "Update verified. Because the current folder is not writable, it has been revealed in Finder—drag it into Applications."
                    ))
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                }
                Button(tr("在访达中显示", "Show in Finder")) {
                    NSWorkspace.shared.activateFileViewerSelecting([appURL])
                }
                .controlSize(.small)
            }

        case .failed(let message):
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(message)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                HStack(spacing: 8) {
                    if updater.pendingRelease != nil {
                        Button(tr("重试下载", "Retry Download")) {
                            updater.downloadAndInstall()
                        }
                        .controlSize(.small)
                    }
                    Button(tr("重新检查", "Check Again")) {
                        updater.checkNow()
                    }
                    .controlSize(.small)
                }
            }
        }
    }

    private func availableReleaseBox(_ release: UpdateRelease) -> some View {
        let notes = release.localizedNotes
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "arrow.down.circle.fill")
                    .foregroundStyle(BrandBackdrop.coral)
                Text(tr("发现新版本 \(release.version)", "New version \(release.version) available"))
                    .font(.callout.weight(.semibold))
                Spacer()
                if release.size > 0 {
                    Text(ByteCountFormatter.string(fromByteCount: Int64(release.size), countStyle: .file))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if !notes.isEmpty {
                ScrollView(.vertical) {
                    FormattedReleaseNotesText(notes: notes)
                        .font(.caption)
                        .foregroundStyle(.primary.opacity(0.88))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                .frame(maxHeight: 110)
            }

            HStack(spacing: 8) {
                Button(tr("立即更新", "Update Now")) {
                    updater.downloadAndInstall()
                }
                .buttonStyle(.borderedProminent)
                .tint(BrandBackdrop.coral)
                .controlSize(.small)

                if updater.isSkipped(release) {
                    Text(tr("已跳过提醒", "Reminder skipped"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Button(tr("跳过此版本", "Skip This Version")) {
                        updater.skipCurrentRelease()
                    }
                    .controlSize(.small)
                }
                Spacer()
            }
        }
        .padding(10)
        .background {
            shape.fill(BrandBackdrop.coral.opacity(0.09))
            shape.strokeBorder(BrandBackdrop.coral.opacity(0.28), lineWidth: 0.6)
        }
    }

    /// What the sources are and what is checked, for the build at hand: a
    /// build without an update public key checks no signature and uses
    /// GitHub alone, and must not say otherwise. The two outside mirrors
    /// are named, since a request to them shows them the user's address.
    private static func sourceNote(signed: Bool, direct: Bool) -> String {
        guard signed else {
            return tr(
                "这个构建没有内置更新公钥：只从 GitHub 官方仓库检查和下载更新，核对 SHA-256，不接受其他更新源。",
                "This build carries no update public key: it checks and downloads from the official GitHub repository only, verifies SHA-256, and takes no other source."
            )
        }
        if direct {
            return tr(
                "留空时自动优先走国内直连源，失败时回退到 GitHub 官方源，再到第三方加速镜像（ghfast.top、gh-proxy.com）；全程校验 SHA-256 与 Ed25519 数字签名。仅支持 https://（本机测试可用 http://127.0.0.1）。",
                "Leave empty to try the direct mirror first, then official GitHub Releases, then third-party mirrors (ghfast.top, gh-proxy.com)—verified with SHA-256 and Ed25519 signatures. Requires https:// (http://127.0.0.1 allowed for local testing)."
            )
        }
        return tr(
            "留空时先连 GitHub 官方源，连不上再试第三方加速镜像（ghfast.top、gh-proxy.com）；全程校验 SHA-256 与 Ed25519 数字签名。仅支持 https://（本机测试可用 http://127.0.0.1）。",
            "Leave empty to use official GitHub Releases first, then third-party mirrors (ghfast.top, gh-proxy.com)—verified with SHA-256 and Ed25519 signatures. Requires https:// (http://127.0.0.1 allowed for local testing)."
        )
    }

    private static func formatTimestamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
}

/// Standalone proactive update reminder content presented by `UpdatePromptWindowController`.
struct UpdatePromptView: View {
    let model: AppModel
    var onDismiss: () -> Void

    private var activeRelease: UpdateRelease? {
        if case .available(let release) = model.updater.state {
            return release
        }
        return model.updater.pendingRelease
    }

    var body: some View {
        let updater = model.updater
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 56, height: 56)
                VStack(alignment: .leading, spacing: 4) {
                    if let release = activeRelease {
                        Text(tr("发现新版本 Lyris \(release.version)", "Lyris \(release.version) is available"))
                            .font(.title3.weight(.semibold))
                        HStack(spacing: 8) {
                            Text(tr("当前版本 \(updater.currentVersion) → \(release.version)", "Current \(updater.currentVersion) → \(release.version)"))
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.68))
                            if release.size > 0 {
                                Text("·")
                                    .font(.caption)
                                    .foregroundStyle(.white.opacity(0.4))
                                Text(ByteCountFormatter.string(fromByteCount: Int64(release.size), countStyle: .file))
                                    .font(.caption)
                                    .foregroundStyle(.white.opacity(0.68))
                            }
                        }
                    } else {
                        Text(tr("软件更新", "Software Update"))
                            .font(.title3.weight(.semibold))
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.top, 24)

            if let release = activeRelease {
                let notes = release.localizedNotes
                if !notes.isEmpty {
                    let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
                    ScrollView(.vertical) {
                        FormattedReleaseNotesText(notes: notes)
                            .font(.callout)
                            .foregroundStyle(.white.opacity(0.9))
                            .lineSpacing(4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                    }
                    .frame(minHeight: 150, maxHeight: 205)
                    .background {
                        shape.fill(.white.opacity(0.06))
                        shape.strokeBorder(.white.opacity(0.11), lineWidth: 0.6)
                    }
                }
            }

            stateSection(updater)

            Spacer(minLength: 0)

            actionRow(updater)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 18)
        .frame(width: 460, height: 420, alignment: .topLeading)
        .foregroundStyle(.white)
        .ignoresSafeArea(.container, edges: .top)
        .settingsTheme(model: model)
    }

    @ViewBuilder
    private func stateSection(_ updater: UpdateController) -> some View {
        switch updater.state {
        case .downloading(let progress):
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(tr("正在下载更新包…", "Downloading update…"))
                        .font(.callout)
                    Spacer()
                    Text("\(Int((progress * 100).rounded()))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.8))
                }
                ProgressView(value: min(1, max(0, progress)))
                    .progressViewStyle(.linear)
                    .tint(BrandBackdrop.coral)
            }
        case .installing:
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text(updater.verifiesSignatures
                    ? tr("正在校验签名并安装更新，即将自动重启…", "Verifying signature and installing; restarting shortly…")
                    : tr("正在安装更新，即将自动重启…", "Installing; restarting shortly…"))
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .installedInFinder(let appURL):
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "checkmark.seal.fill")
                        .foregroundStyle(.green)
                    Text(tr(
                        "新版本已通过校验，因当前目录不可直接写入，已在访达中打开，请拖入「应用程序」替换。",
                        "Update verified. Because the current folder is not writable, it has been revealed in Finder—drag it into Applications."
                    ))
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
                }
                Button(tr("在访达中显示", "Show in Finder")) {
                    NSWorkspace.shared.activateFileViewerSelecting([appURL])
                }
                .controlSize(.small)
            }
        case .failed(let message):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(message)
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private func actionRow(_ updater: UpdateController) -> some View {
        switch updater.state {
        case .downloading:
            HStack {
                Spacer()
                Button(tr("取消下载", "Cancel")) {
                    updater.cancelDownload()
                }
                .controlSize(.regular)
            }
        case .installing:
            EmptyView()
        case .installedInFinder:
            HStack {
                Spacer()
                Button(tr("关闭", "Close")) {
                    onDismiss()
                }
                .buttonStyle(.borderedProminent)
                .tint(BrandBackdrop.coral)
            }
        default:
            HStack(spacing: 10) {
                Button(tr("跳过此版本", "Skip This Version")) {
                    updater.skipCurrentRelease()
                    onDismiss()
                }
                .buttonStyle(.plain)
                .font(.callout)
                .foregroundStyle(.white.opacity(0.62))

                Spacer()

                Button(tr("稍后提醒", "Remind Me Later")) {
                    onDismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button(tr("立即更新", "Update Now")) {
                    updater.downloadAndInstall()
                }
                .buttonStyle(CoralPrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
            }
        }
    }
}

/// Renders Markdown inline formatting (`**bold**`, `` `code` ``, links) in
/// release notes while preserving line breaks, falling back cleanly to plain text.
private struct FormattedReleaseNotesText: View {
    let notes: String

    var body: some View {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace
        )
        if let attributed = try? AttributedString(markdown: notes, options: options) {
            Text(attributed)
        } else {
            Text(notes)
        }
    }
}

/// Always-vibrant coral primary action button for the update prompt window,
/// keeping its brand accent even before the window becomes key.
private struct CoralPrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        BodyView(configuration: configuration)
    }

    private struct BodyView: View {
        let configuration: Configuration
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.callout.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous).fill(
                        BrandBackdrop.coral.opacity(
                            configuration.isPressed ? 0.78 : hovering ? 1.0 : 0.92
                        )
                    )
                )
                .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .onHover { hovering = $0 }
        }
    }
}
