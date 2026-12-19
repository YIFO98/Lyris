import AppKit
import Foundation
import LyrisKit
import Observation
import UniformTypeIdentifiers

/// Manages strictly opt-in, one-way read-only pulls of the static open-source
/// shared translation pack (`translations-pack-v2.json`) and sanitized contributor
/// JSON exports.
@MainActor
@Observable
final class SharedTranslationController {
    enum Keys {
        static let autoPull = "v2.translation.autoPullSharedPack"
        static let lastSyncSummary = "v2.translation.lastSharedSyncSummary"
        static let lastSyncAt = "v2.translation.lastSharedSyncAt"
        static let stagedPath = "v2.translation.stagedContributionPath"
    }

    static let defaultExportFilename = "lyris-shared-translations.json"
    static let defaultDeltaFilename = "lyris-new-translations-v2.json"
    static let weeklySyncInterval: TimeInterval = 7 * 24 * 60 * 60
    private nonisolated static let requestTimeout: TimeInterval = 12
    private nonisolated static let maxPackBytes = 25 * 1024 * 1024
    private nonisolated static let maxContributionBytes = 1 * 1024 * 1024
    /// Matches the gateway's per-request limit; the rest waits for next time.
    private nonisolated static let maxContributionEntries = 250

    /// Strictly opt-in (`false` by default): Lyris never downloads the shared
    /// translation pack automatically unless the user turns this switch on.
    var autoPullSharedPack: Bool {
        didSet {
            guard !isSyncingDefaults else { return }
            defaults.set(autoPullSharedPack, forKey: Keys.autoPull)
        }
    }

    private(set) var lastSharedSyncSummary: String {
        didSet {
            guard !isSyncingDefaults else { return }
            if lastSharedSyncSummary.isEmpty {
                defaults.removeObject(forKey: Keys.lastSyncSummary)
            } else {
                defaults.set(lastSharedSyncSummary, forKey: Keys.lastSyncSummary)
            }
        }
    }

    private(set) var lastSharedSyncAt: Date? {
        didSet {
            guard !isSyncingDefaults else { return }
            if let lastSharedSyncAt {
                defaults.set(lastSharedSyncAt.timeIntervalSince1970, forKey: Keys.lastSyncAt)
            } else {
                defaults.removeObject(forKey: Keys.lastSyncAt)
            }
        }
    }

    private(set) var isSyncing = false
    private(set) var isExporting = false
    private(set) var isContributing = false
    private(set) var syncError: String?
    private(set) var exportNote: String?
    private(set) var contributeNote: String?
    private(set) var contributeError: String?
    private(set) var contributePRURL: URL?
    private(set) var stagedContributionNotice: String?
    private(set) var stagedContributionURL: URL?

    @ObservationIgnored private let store: LyricsStore
    @ObservationIgnored private let onDidImport: @MainActor () -> Void
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let bundle: Bundle
    @ObservationIgnored private var isSyncingDefaults = false
    @ObservationIgnored private var isPreviewPinned = false
    @ObservationIgnored private var launchSyncScheduled = false
    @ObservationIgnored private var defaultsObserver: NSObjectProtocol?
    @ObservationIgnored private var activeTask: Task<Void, Never>?

    init(
        store: LyricsStore,
        defaults: UserDefaults = .standard,
        bundle: Bundle = .main,
        onDidImport: @escaping @MainActor () -> Void = {}
    ) {
        self.store = store
        self.defaults = defaults
        self.bundle = bundle
        self.onDidImport = onDidImport
        self.autoPullSharedPack = defaults.object(forKey: Keys.autoPull) as? Bool ?? false
        self.lastSharedSyncSummary = defaults.string(forKey: Keys.lastSyncSummary) ?? ""
        self.lastSharedSyncAt = Self.readDate(from: defaults, key: Keys.lastSyncAt)

        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: defaults,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.syncFromDefaultsIfNeeded()
            }
        }
    }

    deinit {
        if let defaultsObserver {
            NotificationCenter.default.removeObserver(defaultsObserver)
        }
        activeTask?.cancel()
    }

    /// Runs a quiet background pull at most once every 7 days ONLY when the
    /// user explicitly opted in (`autoPullSharedPack == true`).
    func scheduleLaunchSyncIfNeeded() {
        guard !launchSyncScheduled else { return }
        launchSyncScheduled = true
        guard ProcessInfo.processInfo.environment["LYRIS_RENDER_PREVIEWS"] == nil else { return }
        syncFromDefaultsIfNeeded()
        guard autoPullSharedPack else { return }
        if let lastSharedSyncAt, Date().timeIntervalSince(lastSharedSyncAt) < Self.weeklySyncInterval {
            return
        }
        activeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, let self else { return }
            self.syncFromDefaultsIfNeeded()
            guard self.autoPullSharedPack, !self.isSyncing else { return }
            await self.performSync(quiet: true)
        }
    }

    /// Manually downloads and merges the shared pack from the ordered
    /// China-direct / GitHub / mirror sources.
    func syncNow(onComplete: (@MainActor () async -> Void)? = nil) {
        guard !isSyncing else { return }
        syncFromDefaultsIfNeeded()
        activeTask?.cancel()
        activeTask = Task { [weak self] in
            guard let self else { return }
            await self.performSync(quiet: false)
            if let onComplete {
                await onComplete()
            }
        }
    }

    /// Sets sample sync state in memory for headless UI preview renders without
    /// writing to `UserDefaults`.
    func showPreview(summary: String, syncedAt: Date? = Date()) {
        isPreviewPinned = true
        isSyncingDefaults = true
        defer { isSyncingDefaults = false }
        syncError = nil
        lastSharedSyncSummary = summary
        lastSharedSyncAt = syncedAt
    }

    /// Exports non-system local translations to a pretty-printed, sorted JSON
    /// file with zero timestamps (`storedAt`) and zero player `source` tags.
    func exportSanitizedTranslations() {
        guard !isExporting else { return }
        let panel = NSSavePanel()
        panel.title = tr("导出脱敏译文贡献包", "Export Sanitized Translation Pack")
        panel.prompt = tr("导出", "Export")
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = Self.defaultExportFilename
        panel.canCreateDirectories = true
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let destination = panel.url else { return }

        isExporting = true
        exportNote = nil
        let store = store
        let dateStamp = Self.losAngelesDateString()
        Task { [weak self] in
            do {
                let pack = await store.exportSanitizedPack(generatedOn: dateStamp)
                let data = try pack.encodedPrettyJSON()
                try data.write(to: destination, options: .atomic)
                guard let self else { return }
                self.isExporting = false
                if pack.entries.isEmpty {
                    self.exportNote = tr(
                        "已导出空词包到「\(destination.lastPathComponent)」（当前本地存档暂无非系统译文；系统翻译不会纳入贡献包）。",
                        "Exported an empty pack to “\(destination.lastPathComponent)” (no non-system translations in local archive yet; system translations are excluded)."
                    )
                } else {
                    self.exportNote = tr(
                        "已导出 \(pack.entries.count) 首脱敏译文到「\(destination.lastPathComponent)」（歌词原句只留哈希，已剔除全部时间戳与播放器来源）。",
                        "Exported \(pack.entries.count) sanitized translations to “\(destination.lastPathComponent)” (lyric lines kept only as hashes; all timestamps and player sources stripped)."
                    )
                }
            } catch {
                guard let self else { return }
                self.isExporting = false
                self.exportNote = tr(
                    "导出失败：\(error.localizedDescription)",
                    "Export failed: \(error.localizedDescription)"
                )
            }
        }
    }

    /// Computes the local delta against the current online shared pack, shows a
    /// song-by-song confirmation alert, and submits the format-2 hashed delta
    /// in one click (falling back to the Turnstile web portal if human verification
    /// is requested by the edge endpoint).
    func contributeNewTranslations() {
        guard !isContributing else { return }
        isContributing = true
        contributeNote = nil
        contributeError = nil
        contributePRURL = nil
        stagedContributionNotice = nil
        stagedContributionURL = nil

        let store = store
        let bundle = bundle
        let dateStamp = Self.losAngelesDateString()

        Task { [weak self] in
            guard let self else { return }
            let localPack = await store.exportSanitizedPack(generatedOn: dateStamp)
            if localPack.entries.isEmpty {
                self.isContributing = false
                self.contributeNote = tr(
                    "当前本地存档暂无可投稿的 AI／自定义接口译文（系统免费翻译不纳入共享词库）。",
                    "No non-system AI translations in your local archive yet (system translations are excluded)."
                )
                return
            }

            let configuredBase = SharedTranslationSourceResolver.configuredBaseURL(bundle: bundle)
            let version = (bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? "dev"
            let userAgent = "Lyris/\(version)"
            let onlinePack = await Self.fetchCurrentOnlinePack(
                candidateURLs: SharedTranslationSourceResolver.packURLs(configuredBaseURL: configuredBase),
                userAgent: userAgent
            )
            var deltaPack = localPack.delta(excluding: onlinePack)
            let heldBack = max(0, deltaPack.entries.count - Self.maxContributionEntries)
            if heldBack > 0 {
                let first = Array(deltaPack.entries.prefix(Self.maxContributionEntries))
                deltaPack = SharedTranslationPack(generatedOn: deltaPack.generatedOn, count: first.count, entries: first)
            }

            if deltaPack.entries.isEmpty {
                self.isContributing = false
                self.contributeNote = tr(
                    "你本地的 \(localPack.entries.count) 首非系统译文已全部收录在当前共享词库中，无需重复投稿。",
                    "All \(localPack.entries.count) of your non-system translations are already in the shared pack—nothing new to submit."
                )
                return
            }

            do {
                try deltaPack.validateForContribution()
            } catch {
                self.isContributing = false
                self.contributeError = tr(
                    "投稿前本地脱敏自检未通过（\(error)），已中止上传。",
                    "Local sanitization check failed before upload (\(error)). Upload aborted."
                )
                return
            }

            let choice = self.confirmContributionAlert(
                delta: deltaPack,
                totalLocalCount: localPack.entries.count,
                heldBack: heldBack
            )
            switch choice {
            case .cancel:
                self.isContributing = false
                return
            case .directSubmit:
                break
            }

            do {
                let payload = try deltaPack.encodedCompactJSON()
                guard payload.count <= Self.maxContributionBytes else {
                    throw SharedPackTransportError.payloadTooLarge
                }
                let endpoint = SharedTranslationSourceResolver.contributeAPIURL(configuredBaseURL: configuredBase)
                let outcome = try await Self.postContribution(payload, to: endpoint, userAgent: userAgent)
                self.isContributing = false

                switch outcome {
                case .accepted(let response):
                    let trashedPrior = self.cleanupStagedContributionFiles()
                    let cleanupSuffix = trashedPrior
                        ? tr("（此前暂存的脱敏文件已移入废纸篓。）", " (Previously staged sanitized file moved to Trash.)")
                        : ""
                    if response.status == "already_up_to_date" || (response.addedCount ?? deltaPack.entries.count) == 0 {
                        self.contributeNote = tr(
                            "服务端核对完成：这批译文已在最新共享词库中，无需重复建单。",
                            "Server check complete: these translations are already in the latest shared pack."
                        ) + cleanupSuffix
                    } else {
                        let count = response.addedCount ?? deltaPack.entries.count
                        self.contributeNote = tr(
                            "已一键提交 \(count) 首脱敏新译文到开源待审队列，审核合并后大家即可同步使用！",
                            "Submitted \(count) sanitized new translations to the open-source review queue!"
                        ) + cleanupSuffix
                    }
                    if let pr = response.prURL, let url = URL(string: pr), url.scheme == "https" {
                        self.contributePRURL = url
                    }
                case .turnstileRequired(let portal):
                    await self.openPortalWithStagedDelta(
                        deltaPack,
                        configuredBase: configuredBase,
                        portalOverride: portal,
                        reason: tr(
                            "尚未上传（服务端要求人机验证）：已将这 \(deltaPack.entries.count) 首脱敏新译文保存到「下载/\(Self.defaultDeltaFilename)」并打开网页投稿页，拖入完成验证即可提交。",
                            "Not uploaded yet (human verification required): saved your \(deltaPack.entries.count)-song sanitized delta to Downloads/\(Self.defaultDeltaFilename) and opened the web portal—drop it in to finish."
                        )
                    )
                case .endpointUnavailable(let statusCode):
                    await self.openPortalWithStagedDelta(
                        deltaPack,
                        configuredBase: configuredBase,
                        portalOverride: SharedTranslationSourceResolver.repositoryWebURL,
                        reason: tr(
                            "尚未上传（直连一键投稿网关暂未开启，HTTP \(statusCode)）：已将这 \(deltaPack.entries.count) 首脱敏新译文保存到「下载/\(Self.defaultDeltaFilename)」，待网关开启后直接重按投稿，或手动提交到开源仓库。",
                            "Not uploaded yet (one-click gateway not enabled, HTTP \(statusCode)): saved your \(deltaPack.entries.count)-song sanitized delta to Downloads/\(Self.defaultDeltaFilename). Click contribute again once enabled, or submit it manually."
                        )
                    )
                }
            } catch {
                self.isContributing = false
                self.contributeError = tr(
                    "一键投稿失败：\(error.localizedDescription)",
                    "One-click contribution failed: \(error.localizedDescription)"
                )
            }
        }
    }

    private enum ContributionChoice {
        case directSubmit
        case cancel
    }

    private func confirmContributionAlert(
        delta: SharedTranslationPack,
        totalLocalCount: Int,
        heldBack: Int
    ) -> ContributionChoice {
        let alreadyShared = max(0, totalLocalCount - delta.entries.count - heldBack)
        let previewLimit = 10
        let lines = delta.entries.prefix(previewLimit).map { entry in
            let artist = entry.artist ?? tr("未知歌手", "Unknown Artist")
            let title = entry.title ?? entry.lyricsKey
            return "• \(artist) — \(title)（\(entry.translations.count) 句）"
        }
        var previewText = lines.joined(separator: "\n")
        if delta.entries.count > previewLimit {
            previewText += "\n" + tr(
                "…等共 \(delta.entries.count) 首新译文（本地其余 \(alreadyShared) 首已在共享词库中，自动跳过）",
                "…and \(delta.entries.count - previewLimit) more new songs (\(alreadyShared) existing songs skipped automatically)"
            )
        }

        if heldBack > 0 {
            previewText += "\n" + tr(
                "另有 \(heldBack) 首超过单次 \(Self.maxContributionEntries) 首的上限，这次先不寄；这一批审核合并进词库后再点一次即可。",
                "\(heldBack) more songs are over the \(Self.maxContributionEntries)-song limit for one submission; once this batch is merged, click again to send them."
            )
        }

        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = tr(
            "确认一键投稿 \(delta.entries.count) 首脱敏新译文？",
            "Contribute \(delta.entries.count) sanitized new translations?"
        )
        alert.informativeText = tr(
            "所有投稿默认自动脱敏，仅寄出共享词库尚未收录的新歌，歌词原句全部转为 h1: 单向哈希（0 句歌词原文、0 账号信息、0 时间戳与播放器来源），纯内存直传不留本地文件，提交后进入开源词库待审 PR：\n\n\(previewText)",
            "All contributions are automatically sanitized and sent straight from memory (no local files left behind). Sends only songs not yet in the shared pack, with every lyric line replaced by an h1: hash (zero original lyrics, zero account data, zero timestamps or player sources) into a review PR:\n\n\(previewText)"
        )
        alert.addButton(withTitle: tr("确认一键投稿", "Submit Now"))
        alert.addButton(withTitle: tr("取消", "Cancel"))
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn ? .directSubmit : .cancel
    }

    /// Moves any previously staged fallback contribution file written by Lyris
    /// to the macOS Trash once a direct contribution succeeds.
    @discardableResult
    private func cleanupStagedContributionFiles() -> Bool {
        let fm = FileManager.default
        var candidates: [URL] = []
        if let current = stagedContributionURL {
            candidates.append(current)
        }
        if let savedPath = defaults.string(forKey: Keys.stagedPath), !savedPath.isEmpty {
            candidates.append(URL(fileURLWithPath: savedPath))
        }
        let legacyDir = fm.temporaryDirectory.appendingPathComponent("LyrisContributions", isDirectory: true)
        let legacyFile = legacyDir.appendingPathComponent(Self.defaultDeltaFilename)
        candidates.append(legacyFile)

        var seen = Set<String>()
        var trashedAny = false
        for url in candidates {
            let key = url.standardizedFileURL.path
            guard seen.insert(key).inserted, fm.fileExists(atPath: key) else { continue }
            if (try? fm.trashItem(at: url, resultingItemURL: nil)) != nil {
                trashedAny = true
            }
        }
        if let contents = try? fm.contentsOfDirectory(atPath: legacyDir.path), contents.isEmpty {
            try? fm.trashItem(at: legacyDir, resultingItemURL: nil)
        }
        stagedContributionURL = nil
        stagedContributionNotice = nil
        defaults.removeObject(forKey: Keys.stagedPath)
        return trashedAny
    }

    func revealStagedContribution() {
        guard let url = stagedContributionURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func openPortalWithStagedDelta(
        _ delta: SharedTranslationPack,
        configuredBase: String?,
        portalOverride: URL? = nil,
        reason: String?
    ) async {
        do {
            let data = try delta.encodedPrettyJSON()
            let folder: URL
            if let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first {
                folder = downloads
            } else {
                folder = FileManager.default.temporaryDirectory
                    .appendingPathComponent("LyrisContributions", isDirectory: true)
            }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let fileURL = folder.appendingPathComponent(Self.defaultDeltaFilename)
            try data.write(to: fileURL, options: .atomic)
            stagedContributionURL = fileURL
            defaults.set(fileURL.path, forKey: Keys.stagedPath)
            NSWorkspace.shared.activateFileViewerSelecting([fileURL])
            let targetURL = portalOverride ?? SharedTranslationSourceResolver.contributePortalURL(configuredBaseURL: configuredBase)
            NSWorkspace.shared.open(targetURL)
            stagedContributionNotice = reason ?? tr(
                "尚未上传：已将 \(delta.entries.count) 首脱敏新译文保存到「\(folder.lastPathComponent)/\(Self.defaultDeltaFilename)」并打开网页投稿页。",
                "Not uploaded yet: saved your \(delta.entries.count)-song sanitized delta to \(folder.lastPathComponent)/\(Self.defaultDeltaFilename) and opened the web portal."
            )
        } catch {
            contributeError = tr(
                "生成增量脱敏包失败：\(error.localizedDescription)",
                "Could not write sanitized delta file: \(error.localizedDescription)"
            )
        }
    }

    // MARK: - Internal Sync

    private func performSync(quiet: Bool) async {
        isSyncing = true
        if !quiet {
            syncError = nil
        }
        defer { isSyncing = false }

        let configuredBase = SharedTranslationSourceResolver.configuredBaseURL(bundle: bundle)
        let candidateURLs = SharedTranslationSourceResolver.packURLs(configuredBaseURL: configuredBase)
        let version = (bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "dev"
        let userAgent = "Lyris/\(version)"

        var decodedPack: SharedTranslationPack?
        var sawNotFound = false
        var sawNewerFormat = false
        var lastError: Error?

        for url in candidateURLs {
            if Task.isCancelled { return }
            do {
                let data = try await Self.fetchPackData(from: url, userAgent: userAgent)
                let pack = try JSONDecoder().decode(SharedTranslationPack.self, from: data)
                guard pack.isReadable else {
                    sawNewerFormat = true
                    continue
                }
                decodedPack = pack
                break
            } catch is CancellationError {
                return
            } catch let transport as SharedPackTransportError {
                if case .httpStatus(404) = transport {
                    sawNotFound = true
                }
                lastError = transport
            } catch {
                lastError = error
            }
        }

        guard !Task.isCancelled else { return }
        guard let pack = decodedPack else {
            guard !quiet else { return }
            let fileName = SharedTranslationSourceResolver.packFileName
            if sawNewerFormat {
                syncError = tr(
                    "共享词库换了新格式，这个版本读不了。更新 Lyris 后再同步。",
                    "The shared pack uses a newer format than this version can read. Update Lyris, then sync again."
                )
            } else if sawNotFound {
                syncError = tr(
                    "开源共享词库暂未发布词包文件（\(fileName)，HTTP 404），欢迎点击下方按钮导出并提交第一份贡献。",
                    "The open-source shared translation pack has not been published yet (\(fileName), HTTP 404). Feel free to export and submit the first contribution below."
                )
            } else {
                let detail = lastError?.localizedDescription ?? tr("网络连接不可用", "Network unavailable")
                syncError = tr(
                    "同步共享译文库失败：\(detail)",
                    "Could not sync shared translations: \(detail)"
                )
            }
            return
        }

        let result = await store.importSharedPack(pack)
        guard !Task.isCancelled else { return }

        let total = max(pack.entries.count, result.imported + result.skippedExisting)
        let summary = Self.formatSummary(total: total, imported: result.imported)
        syncError = nil
        lastSharedSyncAt = Date()
        lastSharedSyncSummary = summary
        if result.imported > 0 {
            onDidImport()
        }
    }

    static func formatSummary(total: Int, imported: Int) -> String {
        tr(
            "已同步共享词库：共 \(total) 首，本地新增 \(imported) 首（本地已有译文保持优先）",
            "Synced shared pack: \(total) songs total, \(imported) added locally (existing local translations kept)"
        )
    }

    private nonisolated static func fetchPackData(from url: URL, userAgent: String) async throws -> Data {
        _ = try UpdateSourceResolver.validateDownloadURL(url.absoluteString)

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = requestTimeout
        config.timeoutIntervalForResource = requestTimeout + 4
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpCookieStorage = nil

        let delegate = PackRedirectGuardDelegate()
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: requestTimeout)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw SharedPackTransportError.badResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            throw SharedPackTransportError.httpStatus(http.statusCode)
        }
        guard data.count <= maxPackBytes else {
            throw SharedPackTransportError.payloadTooLarge
        }
        return data
    }

    private enum ContributionPostOutcome: Sendable {
        case accepted(SharedPackContributionResponse)
        case turnstileRequired(URL?)
        case endpointUnavailable(Int)
    }

    private nonisolated static func fetchCurrentOnlinePack(
        candidateURLs: [URL],
        userAgent: String
    ) async -> SharedTranslationPack? {
        for url in candidateURLs {
            if Task.isCancelled { return nil }
            if let data = try? await fetchPackData(from: url, userAgent: userAgent),
               let pack = try? JSONDecoder().decode(SharedTranslationPack.self, from: data),
               pack.isReadable {
                return pack
            }
        }
        return nil
    }

    private nonisolated static func postContribution(
        _ payload: Data,
        to url: URL,
        userAgent: String
    ) async throws -> ContributionPostOutcome {
        _ = try UpdateSourceResolver.validateDownloadURL(url.absoluteString)

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = requestTimeout + 4
        config.timeoutIntervalForResource = requestTimeout + 8
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpCookieStorage = nil

        let delegate = PackRedirectGuardDelegate()
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: requestTimeout + 4)
        request.httpMethod = "POST"
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.httpBody = payload

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw SharedPackTransportError.badResponse
        }
        let decoded = try? JSONDecoder().decode(SharedPackContributionResponse.self, from: data)
        if (200..<300).contains(http.statusCode), let decoded, decoded.ok {
            return .accepted(decoded)
        }
        if http.statusCode == 428 || decoded?.status == "turnstile_required" {
            let portal = decoded?.portalURL.flatMap(URL.init(string:)).flatMap { $0.scheme == "https" ? $0 : nil }
            return .turnstileRequired(portal)
        }
        if http.statusCode == 404 || http.statusCode == 405 || http.statusCode == 501 {
            return .endpointUnavailable(http.statusCode)
        }
        if let message = decoded?.message, !message.isEmpty {
            throw SharedPackTransportError.serverMessage(message)
        }
        let diagnostic = SharedPackTransportDiagnostic.describeUnexpectedHTTP(
            statusCode: http.statusCode,
            cfRay: http.value(forHTTPHeaderField: "cf-ray"),
            body: data
        )
        throw SharedPackTransportError.serverMessage(diagnostic)
    }

    private func syncFromDefaultsIfNeeded() {
        guard !isPreviewPinned else { return }
        isSyncingDefaults = true
        defer { isSyncingDefaults = false }

        let nextAuto = defaults.object(forKey: Keys.autoPull) as? Bool ?? false
        if autoPullSharedPack != nextAuto { autoPullSharedPack = nextAuto }

        let nextSummary = defaults.string(forKey: Keys.lastSyncSummary) ?? ""
        if lastSharedSyncSummary != nextSummary { lastSharedSyncSummary = nextSummary }

        let nextAt = Self.readDate(from: defaults, key: Keys.lastSyncAt)
        if lastSharedSyncAt != nextAt { lastSharedSyncAt = nextAt }
    }

    private static func readDate(from defaults: UserDefaults, key: String) -> Date? {
        if let date = defaults.object(forKey: key) as? Date {
            return date
        }
        if let timestamp = defaults.object(forKey: key) as? Double, timestamp > 0 {
            return Date(timeIntervalSince1970: timestamp)
        }
        return nil
    }

    private static func losAngelesDateString() -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "America/Los_Angeles") ?? .current
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: Date())
    }
}

private enum SharedPackTransportError: LocalizedError {
    case badResponse
    case httpStatus(Int)
    case payloadTooLarge
    case serverMessage(String)

    var errorDescription: String? {
        switch self {
        case .badResponse:
            return tr("服务器返回了无效响应", "Invalid response from server")
        case .httpStatus(let code):
            return "HTTP \(code)"
        case .payloadTooLarge:
            return tr("词包文件体积超出安全上限", "Translation pack exceeds safe size limit")
        case .serverMessage(let message):
            return message
        }
    }
}

private final class PackRedirectGuardDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let target = request.url,
              (try? UpdateSourceResolver.validateDownloadURL(target.absoluteString)) != nil
        else {
            task.cancel()
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}
