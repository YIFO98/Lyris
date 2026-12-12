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
    }

    static let defaultExportFilename = "lyris-shared-translations.json"
    static let weeklySyncInterval: TimeInterval = 7 * 24 * 60 * 60
    private nonisolated static let requestTimeout: TimeInterval = 12
    private nonisolated static let maxPackBytes = 25 * 1024 * 1024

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
    private(set) var syncError: String?
    private(set) var exportNote: String?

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

    var errorDescription: String? {
        switch self {
        case .badResponse:
            return tr("服务器返回了无效响应", "Invalid response from server")
        case .httpStatus(let code):
            return "HTTP \(code)"
        case .payloadTooLarge:
            return tr("词包文件体积超出安全上限", "Translation pack exceeds safe size limit")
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
