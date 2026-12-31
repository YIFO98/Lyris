import AppKit
import Darwin
import Foundation
import LyrisKit
import Observation

/// Manages multi-source China-direct update checks, CryptoKit verification,
/// bundle validation, and atomic Trash-backed self-replacement.
@MainActor
@Observable
final class UpdateController {
    enum State: Equatable {
        case idle
        case checking
        case upToDate
        case available(UpdateRelease)
        case downloading(Double)
        case installing
        case installedInFinder(URL)
        case failed(String)
    }

    private enum Keys {
        static let autoCheck = "v2.update.autoCheck"
        static let includeBeta = "v2.update.includeBeta"
        static let customBaseURL = "v2.update.customBaseURL"
        static let lastCheckedAt = "v2.update.lastCheckedAt"
        static let skippedVersion = "v2.update.skippedVersion"
        static let qaPublicKey = "v2.update.publicKey"
    }

    private nonisolated static let feedTimeout: TimeInterval = 4
    private static let zipTimeout: TimeInterval = 45
    private static let autoCheckInterval: TimeInterval = 24 * 60 * 60
    private nonisolated static let expectedBundleIdentifier = "com.dyifoo.lyris"

    var autoCheck: Bool {
        didSet {
            guard !isSyncingDefaults else { return }
            defaults.set(autoCheck, forKey: Keys.autoCheck)
            if autoCheck {
                checkQuietlyIfDue()
            }
        }
    }

    var includeBeta: Bool {
        didSet {
            guard !isSyncingDefaults else { return }
            defaults.set(includeBeta, forKey: Keys.includeBeta)
        }
    }

    var customBaseURL: String {
        didSet {
            guard !isSyncingDefaults else { return }
            defaults.set(customBaseURL, forKey: Keys.customBaseURL)
        }
    }

    var lastCheckedAt: Date? {
        didSet {
            guard !isSyncingDefaults else { return }
            if let lastCheckedAt {
                defaults.set(lastCheckedAt.timeIntervalSince1970, forKey: Keys.lastCheckedAt)
            } else {
                defaults.removeObject(forKey: Keys.lastCheckedAt)
            }
        }
    }

    var skippedVersion: String {
        didSet {
            guard !isSyncingDefaults else { return }
            if skippedVersion.isEmpty {
                defaults.removeObject(forKey: Keys.skippedVersion)
            } else {
                defaults.set(skippedVersion, forKey: Keys.skippedVersion)
            }
        }
    }

    private(set) var state: State = .idle
    private(set) var pendingRelease: UpdateRelease?
    private(set) var promptedVersionThisSession: String?
    /// Invoked once per version per app session when a quiet background check
    /// discovers an unskipped update, so the app can present a gentle reminder window.
    @ObservationIgnored var onPromptableRelease: (@MainActor (UpdateRelease) -> Void)?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let bundle: Bundle
    @ObservationIgnored private var isSyncingDefaults = false
    @ObservationIgnored private var launchCheckScheduled = false
    @ObservationIgnored private var defaultsObserver: NSObjectProtocol?
    @ObservationIgnored private var activeTask: Task<Void, Never>?
    @ObservationIgnored private var periodicCheckTask: Task<Void, Never>?

    init(defaults: UserDefaults = .standard, bundle: Bundle = .main) {
        self.defaults = defaults
        self.bundle = bundle
        self.autoCheck = defaults.object(forKey: Keys.autoCheck) == nil
            ? true
            : defaults.bool(forKey: Keys.autoCheck)
        self.includeBeta = defaults.bool(forKey: Keys.includeBeta)
        self.customBaseURL = defaults.string(forKey: Keys.customBaseURL) ?? ""
        self.lastCheckedAt = Self.readDate(from: defaults, key: Keys.lastCheckedAt)
        self.skippedVersion = defaults.string(forKey: Keys.skippedVersion) ?? ""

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
        periodicCheckTask?.cancel()
    }

    var currentVersion: String {
        (bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "0.0.0"
    }

    /// Release currently offered to the menu-bar banner (nil when skipped or none).
    var unskippedAvailableRelease: UpdateRelease? {
        if case .available(let release) = state, !isSkipped(release) {
            return release
        }
        return nil
    }

    var isBusy: Bool {
        switch state {
        case .checking, .downloading, .installing:
            return true
        default:
            return false
        }
    }

    /// Whether this build checks Ed25519 signatures, which takes an update
    /// public key. Without one it takes updates from the official GitHub
    /// repository only and checks their SHA-256. The interface says which,
    /// so that it never claims a check that did not happen.
    var verifiesSignatures: Bool { !effectivePublicKeyBase64.isEmpty }

    /// Whether this build was given a download source of its own to try
    /// before GitHub.
    var hasDirectSource: Bool { effectiveConfiguredBaseURL != nil }

    func isSkipped(_ release: UpdateRelease) -> Bool {
        !skippedVersion.isEmpty && skippedVersion == release.version
    }

    /// Starts quiet background update checks: once shortly after launch when
    /// due, and periodically every 24 hours while Lyris stays resident in the
    /// menu bar. Never displays modal alerts or noisy offline errors.
    func scheduleLaunchCheckIfNeeded() {
        guard !launchCheckScheduled else { return }
        launchCheckScheduled = true
        guard ProcessInfo.processInfo.environment["LYRIS_RENDER_PREVIEWS"] == nil else { return }
        periodicCheckTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            while !Task.isCancelled {
                guard let self else { return }
                await self.runQuietCheckIfDue()
                let delay = UpdatePromptPolicy.nextSleepDelay(
                    lastCheckedAt: self.lastCheckedAt,
                    now: Date(),
                    interval: Self.autoCheckInterval
                )
                try? await Task.sleep(for: .seconds(delay))
            }
        }
    }

    /// Triggers a quiet background check right away if `autoCheck` is enabled,
    /// the updater is idle, and the 24-hour check interval has elapsed (e.g.
    /// when opening Settings or the About tab).
    func checkQuietlyIfDue() {
        guard ProcessInfo.processInfo.environment["LYRIS_RENDER_PREVIEWS"] == nil else { return }
        syncFromDefaultsIfNeeded()
        guard canRunQuietCheckNow() else { return }
        guard activeTask == nil else { return }
        activeTask = Task { [weak self] in
            guard let self else { return }
            defer { self.activeTask = nil }
            await self.performCheck(quiet: true)
        }
    }

    /// Marks the currently offered version as already reminded during this
    /// session (e.g. after clicking "稍后提醒" or closing the reminder window).
    func dismissPromptForSession() {
        if case .available(let release) = state {
            promptedVersionThisSession = release.version
        } else if let pendingRelease {
            promptedVersionThisSession = pendingRelease.version
        }
    }

    private func canRunQuietCheckNow() -> Bool {
        let idleOrUpToDate: Bool
        switch state {
        case .idle, .upToDate:
            idleOrUpToDate = true
        default:
            idleOrUpToDate = false
        }
        guard idleOrUpToDate else { return false }
        return UpdatePromptPolicy.shouldAutoCheck(
            autoCheckEnabled: autoCheck,
            lastCheckedAt: lastCheckedAt,
            now: Date(),
            interval: Self.autoCheckInterval
        )
    }

    private func runQuietCheckIfDue() async {
        syncFromDefaultsIfNeeded()
        guard activeTask == nil, canRunQuietCheckNow() else { return }
        await performCheck(quiet: true)
    }

    func checkNow() {
        syncFromDefaultsIfNeeded()
        switch state {
        case .downloading, .installing:
            return
        default:
            break
        }
        activeTask?.cancel()
        activeTask = Task { [weak self] in
            guard let self else { return }
            defer { self.activeTask = nil }
            await self.performCheck(quiet: false)
        }
    }

    func skipCurrentRelease() {
        if case .available(let release) = state {
            skippedVersion = release.version
            promptedVersionThisSession = release.version
        } else if let pendingRelease {
            skippedVersion = pendingRelease.version
            promptedVersionThisSession = pendingRelease.version
        }
    }

    func cancelDownload() {
        guard case .downloading = state else { return }
        activeTask?.cancel()
        activeTask = nil
        if let pendingRelease {
            state = .available(pendingRelease)
        } else {
            state = .idle
        }
    }

    func downloadAndInstall() {
        syncFromDefaultsIfNeeded()
        switch state {
        case .downloading, .installing:
            return
        default:
            break
        }
        let targetRelease: UpdateRelease?
        if case .available(let release) = state {
            targetRelease = release
        } else {
            targetRelease = pendingRelease
        }
        guard let release = targetRelease else {
            checkNow()
            return
        }
        pendingRelease = release
        activeTask?.cancel()
        activeTask = Task { [weak self] in
            await self?.performDownloadAndInstall(release: release)
        }
    }

    // MARK: - Internal Configuration & Sync

    private var effectiveConfiguredBaseURL: String? {
        if let plistValue = (bundle.object(forInfoDictionaryKey: "LYRISUpdateBaseURL") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !plistValue.isEmpty {
            return plistValue
        }
        if let envValue = ProcessInfo.processInfo.environment["LYRIS_UPDATE_BASE_URL"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !envValue.isEmpty {
            return envValue
        }
        return nil
    }

    /// Production builds bake `LYRISUpdatePublicKey` into `Info.plist` (immutable).
    /// When `Info.plist` has an empty key (local dev/QA builds), environment or
    /// `UserDefaults` can supply a verification key to enforce Ed25519 checks.
    private var effectivePublicKeyBase64: String {
        if let plistKey = (bundle.object(forInfoDictionaryKey: "LYRISUpdatePublicKey") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !plistKey.isEmpty {
            return plistKey
        }
        if let envKey = ProcessInfo.processInfo.environment["LYRIS_UPDATE_PUBLIC_KEY"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !envKey.isEmpty {
            return envKey
        }
        if let qaKey = defaults.string(forKey: Keys.qaPublicKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !qaKey.isEmpty {
            return qaKey
        }
        return ""
    }

    private func syncFromDefaultsIfNeeded() {
        isSyncingDefaults = true
        defer { isSyncingDefaults = false }

        let nextAuto = defaults.object(forKey: Keys.autoCheck) == nil
            ? true
            : defaults.bool(forKey: Keys.autoCheck)
        if autoCheck != nextAuto { autoCheck = nextAuto }

        let nextBeta = defaults.bool(forKey: Keys.includeBeta)
        if includeBeta != nextBeta { includeBeta = nextBeta }

        let nextCustom = defaults.string(forKey: Keys.customBaseURL) ?? ""
        if customBaseURL != nextCustom { customBaseURL = nextCustom }

        let nextLast = Self.readDate(from: defaults, key: Keys.lastCheckedAt)
        if lastCheckedAt != nextLast { lastCheckedAt = nextLast }

        let nextSkipped = defaults.string(forKey: Keys.skippedVersion) ?? ""
        if skippedVersion != nextSkipped { skippedVersion = nextSkipped }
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

    // MARK: - Feed Check

    private func performCheck(quiet: Bool) async {
        let preflightResult = UpdateFeedChecker.preflight(
            customBaseURL: customBaseURL,
            configuredBaseURL: effectiveConfiguredBaseURL,
            publicKeyBase64: effectivePublicKeyBase64
        )
        let preflight: UpdateFeedChecker.Preflight
        switch preflightResult {
        case .success(let value):
            preflight = value
        case .failure(let error):
            if !quiet {
                state = .failed(error.message)
            }
            return
        }

        if !quiet {
            state = .checking
        }

        let version = currentVersion
        let userAgent = "Lyris/\(version)"
        do {
            let outcome = try await UpdateFeedChecker.check(
                preflight: preflight,
                currentVersion: version,
                includeBeta: includeBeta,
                fetchFeed: { url in
                    try await Self.fetchJSONData(
                        from: url,
                        accept: "application/json",
                        userAgent: userAgent
                    )
                },
                fetchReleasesAPI: { url in
                    try await Self.fetchJSONData(
                        from: url,
                        accept: "application/vnd.github+json",
                        userAgent: userAgent
                    )
                }
            )
            guard !Task.isCancelled else { return }
            switch outcome {
            case .available(let candidate):
                lastCheckedAt = Date()
                pendingRelease = candidate
                state = .available(candidate)
                if quiet, UpdatePromptPolicy.shouldPresentPrompt(
                    release: candidate,
                    skippedVersion: skippedVersion,
                    promptedVersionThisSession: promptedVersionThisSession
                ) {
                    promptedVersionThisSession = candidate.version
                    onPromptableRelease?(candidate)
                }
            case .upToDate:
                lastCheckedAt = Date()
                pendingRelease = nil
                state = quiet ? .idle : .upToDate
            case .failed(let message):
                if quiet {
                    if case .checking = state {
                        state = .idle
                    }
                } else {
                    state = .failed(message)
                }
            }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            if quiet {
                if case .checking = state {
                    state = .idle
                }
            } else {
                state = .failed(error.localizedDescription)
            }
        }
    }

    private nonisolated static func fetchJSONData(
        from url: URL,
        accept: String,
        userAgent: String
    ) async throws -> Data {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = feedTimeout
        config.timeoutIntervalForResource = feedTimeout + 1
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpCookieStorage = nil

        let delegate = SecureRedirectDelegate()
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: feedTimeout)
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        if url.host?.lowercased() == "api.github.com" {
            request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        }

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw UpdateTransportError.badResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            throw UpdateTransportError.httpStatus(http.statusCode)
        }
        return data
    }

    // MARK: - Download, Verify, Extract & Install

    private func performDownloadAndInstall(release: UpdateRelease) async {
        let trimmedCustom = customBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let validatedCustomBase: URL?
        do {
            validatedCustomBase = try UpdateSourceResolver.validateBaseURL(trimmedCustom)
        } catch {
            state = .failed(error.localizedDescription)
            return
        }

        let publicKey = effectivePublicKeyBase64
        if publicKey.isEmpty,
           let customBase = validatedCustomBase,
           !UpdateVerifier.isTrustedUnsignedSource(customBase) {
            state = .failed(
                UpdateVerificationError.untrustedMirrorForUnsignedBuild(customBase.absoluteString).localizedDescription
            )
            return
        }

        let candidates = UpdateSourceResolver.zipURLs(
            for: release,
            customBaseURL: trimmedCustom,
            configuredBaseURL: effectiveConfiguredBaseURL
        ).filter { url in
            !publicKey.isEmpty || UpdateVerifier.isTrustedUnsignedSource(url)
        }

        guard !candidates.isEmpty else {
            state = .failed(tr("没有找到可用的安全更新包下载地址。", "No trusted download URL found for this release."))
            return
        }

        state = .downloading(0)
        var verifiedData: Data?
        var firstVerificationError: Error?
        var lastNetworkError: Error?

        for zipURL in candidates {
            if Task.isCancelled { return }
            let isCustomSource = UpdateSourceResolver.matchesCustomBase(zipURL, customBase: validatedCustomBase)
            do {
                let data = try await downloadArchiveData(from: zipURL, expectedSize: release.size) { [weak self] progress in
                    guard let self else { return }
                    if case .downloading(let current) = self.state, abs(progress - current) < 0.01 && progress < 1 {
                        return
                    }
                    self.state = .downloading(progress)
                }
                try UpdateVerifier.verify(
                    data: data,
                    release: release,
                    sourceURL: zipURL,
                    publicKeyBase64: publicKey
                )
                verifiedData = data
                break
            } catch is CancellationError {
                return
            } catch let verifyErr as UpdateVerificationError {
                if firstVerificationError == nil {
                    firstVerificationError = verifyErr
                }
                if isCustomSource {
                    break
                }
            } catch {
                lastNetworkError = error
            }
        }

        guard !Task.isCancelled else { return }
        guard let archiveData = verifiedData else {
            let surfaced = firstVerificationError ?? lastNetworkError
            state = .failed(
                surfaced?.localizedDescription
                    ?? tr("下载更新包失败，请检查网络连接后重试。", "Failed to download the update archive. Check your connection and try again.")
            )
            return
        }

        state = .installing
        let expectedVersion = release.version
        do {
            let staged = try await Task.detached(priority: .userInitiated) {
                try Self.extractAndValidateBundle(archiveData: archiveData, expectedVersion: expectedVersion)
            }.value
            guard !Task.isCancelled else { return }
            try finishInstall(stagedAppURL: staged.appURL, stageDirectory: staged.stageDirectory, newVersion: release.version)
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    private func downloadArchiveData(
        from url: URL,
        expectedSize: Int,
        onProgress: @escaping @MainActor (Double) -> Void
    ) async throws -> Data {
        let downloader = ArchiveDownloadSession(
            timeout: Self.zipTimeout,
            expectedSize: expectedSize,
            userAgent: "Lyris/\(currentVersion)",
            onProgress: onProgress
        )
        return try await downloader.download(from: url)
    }

    private nonisolated static func extractAndValidateBundle(
        archiveData: Data,
        expectedVersion: String
    ) throws -> (appURL: URL, stageDirectory: URL) {
        let fm = FileManager.default
        let stageDir = fm.temporaryDirectory.appendingPathComponent("lyris-update-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: stageDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

        let zipURL = stageDir.appendingPathComponent("Lyris-update.zip")
        try archiveData.write(to: zipURL, options: .atomic)

        let extractDir = stageDir.appendingPathComponent("extracted", isDirectory: true)
        try fm.createDirectory(at: extractDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])

        let ditto = try runProcess(
            executable: "/usr/bin/ditto",
            arguments: ["-x", "-k", zipURL.path, extractDir.path]
        )
        guard ditto.status == 0 else {
            throw UpdateInstallError.extractionFailed(ditto.output)
        }

        let appURL = extractDir.appendingPathComponent("Lyris.app", isDirectory: true)
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: appURL.path, isDirectory: &isDir), isDir.boolValue else {
            throw UpdateInstallError.missingBundle
        }
        let values = try appURL.resourceValues(forKeys: [.isSymbolicLinkKey])
        if values.isSymbolicLink == true {
            throw UpdateInstallError.invalidBundle(tr("更新包中的 Lyris.app 不能是符号链接。", "Lyris.app inside update archive must not be a symbolic link."))
        }

        // Ensure no quarantine attribute is attached to the in-process verified app.
        stripQuarantineIfPresent(at: appURL)

        let infoPlistURL = appURL.appendingPathComponent("Contents/Info.plist")
        guard let info = NSDictionary(contentsOf: infoPlistURL) as? [String: Any] else {
            throw UpdateInstallError.invalidBundle(tr("无法读取更新包中的 Info.plist。", "Could not read Info.plist in extracted Lyris.app."))
        }

        let bundleID = (info["CFBundleIdentifier"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard bundleID == expectedBundleIdentifier else {
            throw UpdateInstallError.bundleIdentifierMismatch(bundleID)
        }

        let rawShortVersion = (info["CFBundleShortVersionString"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let normalizedActual = UpdateVersion(rawShortVersion)?.description ?? rawShortVersion
        let normalizedExpected = UpdateVersion(expectedVersion)?.description ?? expectedVersion
        guard rawShortVersion == expectedVersion || normalizedActual == normalizedExpected else {
            throw UpdateInstallError.bundleVersionMismatch(expected: expectedVersion, actual: rawShortVersion)
        }

        let codesign = try runProcess(
            executable: "/usr/bin/codesign",
            arguments: ["--verify", "--strict", appURL.path]
        )
        guard codesign.status == 0 else {
            throw UpdateInstallError.codesignFailed(codesign.output)
        }

        return (appURL: appURL, stageDirectory: stageDir)
    }

    private nonisolated static func stripQuarantineIfPresent(at rootURL: URL) {
        _ = removexattr(rootURL.path, "com.apple.quarantine", XATTR_NOFOLLOW)
        guard let enumerator = FileManager.default.enumerator(
            at: rootURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return
        }
        for case let fileURL as URL in enumerator {
            _ = removexattr(fileURL.path, "com.apple.quarantine", XATTR_NOFOLLOW)
        }
    }

    private nonisolated static func runProcess(
        executable: String,
        arguments: [String]
    ) throws -> (status: Int32, output: String) {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: executable)
        task.arguments = arguments
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = pipe
        try task.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        let output = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return (task.terminationStatus, output)
    }

    private func finishInstall(stagedAppURL: URL, stageDirectory: URL, newVersion: String) throws {
        let currentAppURL = bundle.bundleURL.standardizedFileURL
        let parentURL = currentAppURL.deletingLastPathComponent()
        let fm = FileManager.default

        let canReplaceInPlace = currentAppURL.pathExtension.lowercased() == "app"
            && !currentAppURL.path.hasPrefix("/Volumes/")
            && fm.isWritableFile(atPath: parentURL.path)

        guard canReplaceInPlace else {
            NSWorkspace.shared.activateFileViewerSelecting([stagedAppURL])
            state = .installedInFinder(stagedAppURL)
            return
        }

        let oldVersionSanitized = currentVersion
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        let timestamp = Self.losAngelesTimestamp()
        let trashDir = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".Trash", isDirectory: true)
        var trashAppURL = trashDir.appendingPathComponent("Lyris-\(oldVersionSanitized)-\(timestamp).app")
        if fm.fileExists(atPath: trashAppURL.path) {
            trashAppURL = trashDir.appendingPathComponent(
                "Lyris-\(oldVersionSanitized)-\(timestamp)-\(Int.random(in: 100...999)).app"
            )
        }

        // Detached replacement script: waits for current PID to exit, moves old
        // app into ~/.Trash (never `rm -rf`), moves verified new app into place,
        // rolls back from Trash if moving the new app fails, and relaunches.
        let script = """
        PID="$1"
        TARGET_APP="$2"
        NEW_APP="$3"
        TRASH_APP="$4"
        STAGE_DIR="$5"
        i=0
        while kill -0 "$PID" 2>/dev/null; do
          i=$((i + 1))
          if [ "$i" -gt 150 ]; then break; fi
          sleep 0.1
        done
        mkdir -p "$(dirname "$TRASH_APP")"
        if [ -e "$TARGET_APP" ]; then
          mv "$TARGET_APP" "$TRASH_APP" || { /usr/bin/open -R "$NEW_APP" 2>/dev/null || true; exit 1; }
        fi
        if mv "$NEW_APP" "$TARGET_APP"; then
          touch "$TARGET_APP" 2>/dev/null || true
          /usr/bin/open "$TARGET_APP"
        else
          if [ -e "$TRASH_APP" ] && [ ! -e "$TARGET_APP" ]; then
            mv "$TRASH_APP" "$TARGET_APP" 2>/dev/null || true
          fi
          /usr/bin/open -R "$NEW_APP" 2>/dev/null || true
          exit 1
        fi
        """

        let pidString = String(ProcessInfo.processInfo.processIdentifier)
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = [
            "-c",
            script,
            "lyris-updater",
            pidString,
            currentAppURL.path,
            stagedAppURL.path,
            trashAppURL.path,
            stageDirectory.path,
        ]
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        try task.run()
        if skippedVersion == newVersion {
            skippedVersion = ""
        }
        NSApp.terminate(nil)
    }

    private static func losAngelesTimestamp() -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "America/Los_Angeles") ?? .current
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: Date())
    }
}

// MARK: - Install Errors

private enum UpdateInstallError: LocalizedError {
    case extractionFailed(String)
    case missingBundle
    case invalidBundle(String)
    case bundleIdentifierMismatch(String)
    case bundleVersionMismatch(expected: String, actual: String)
    case codesignFailed(String)

    var errorDescription: String? {
        switch self {
        case .extractionFailed(let detail):
            return detail.isEmpty
                ? tr("解压更新包失败。", "Failed to extract update archive.")
                : tr("解压更新包失败：\(detail)", "Failed to extract update archive: \(detail)")
        case .missingBundle:
            return tr("更新包中未找到 Lyris.app。", "Lyris.app was not found inside the update archive.")
        case .invalidBundle(let reason):
            return reason
        case .bundleIdentifierMismatch(let actual):
            return tr(
                "更新包的 Bundle ID 不匹配（\(actual)），已拒绝安装。",
                "Bundle identifier mismatch (\(actual)); installation rejected."
            )
        case .bundleVersionMismatch(let expected, let actual):
            return tr(
                "更新包内的版本号（\(actual)）与清单版本（\(expected)）不一致，已拒绝安装。",
                "Extracted app version (\(actual)) does not match manifest (\(expected)); installation rejected."
            )
        case .codesignFailed:
            return tr("更新包的 macOS 代码签名校验未通过，已拒绝安装。", "Code signature verification failed for extracted Lyris.app.")
        }
    }
}

// MARK: - URLSession Delegates (Secure Redirects + Live Download Progress)

private final class SecureRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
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

private final class ArchiveDownloadSession: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let timeout: TimeInterval
    private let expectedSize: Int
    private let userAgent: String
    private let onProgress: @MainActor (Double) -> Void

    private let lock = NSLock()
    private var continuation: CheckedContinuation<Data, Error>?
    private var downloadTask: URLSessionDownloadTask?
    private var session: URLSession?

    init(
        timeout: TimeInterval,
        expectedSize: Int,
        userAgent: String,
        onProgress: @escaping @MainActor (Double) -> Void
    ) {
        self.timeout = timeout
        self.expectedSize = expectedSize
        self.userAgent = userAgent
        self.onProgress = onProgress
    }

    func download(from url: URL) async throws -> Data {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data, Error>) in
                let config = URLSessionConfiguration.ephemeral
                config.timeoutIntervalForRequest = min(20, timeout)
                config.timeoutIntervalForResource = timeout
                config.requestCachePolicy = .reloadIgnoringLocalCacheData
                config.urlCache = nil
                config.httpCookieStorage = nil

                let urlSession = URLSession(configuration: config, delegate: self, delegateQueue: nil)
                var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
                request.setValue(userAgent, forHTTPHeaderField: "User-Agent")

                let task = urlSession.downloadTask(with: request)
                lock.lock()
                self.continuation = cont
                self.session = urlSession
                self.downloadTask = task
                lock.unlock()
                task.resume()
            }
        } onCancel: {
            self.cancel()
        }
    }

    private func cancel() {
        lock.lock()
        let task = downloadTask
        let sess = session
        let cont = continuation
        continuation = nil
        downloadTask = nil
        session = nil
        lock.unlock()

        task?.cancel()
        sess?.invalidateAndCancel()
        cont?.resume(throwing: CancellationError())
    }

    private func finish(_ result: Result<Data, Error>) {
        lock.lock()
        let cont = continuation
        let sess = session
        continuation = nil
        downloadTask = nil
        session = nil
        lock.unlock()

        sess?.finishTasksAndInvalidate()
        switch result {
        case .success(let data):
            cont?.resume(returning: data)
        case .failure(let error):
            cont?.resume(throwing: error)
        }
    }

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
            finish(.failure(UpdateTransportError.insecureRedirect))
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let denominator: Double
        if totalBytesExpectedToWrite > 0 {
            denominator = Double(totalBytesExpectedToWrite)
        } else if expectedSize > 0 {
            denominator = Double(expectedSize)
        } else {
            return
        }
        let fraction = min(1, max(0, Double(totalBytesWritten) / denominator))
        let callback = onProgress
        Task { @MainActor in
            callback(fraction)
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        if let http = downloadTask.response as? HTTPURLResponse,
           !(200..<300).contains(http.statusCode) {
            finish(.failure(UpdateTransportError.httpStatus(http.statusCode)))
            return
        }
        do {
            let data = try Data(contentsOf: location)
            let callback = onProgress
            Task { @MainActor in
                callback(1.0)
            }
            finish(.success(data))
        } catch {
            finish(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            if (error as NSError).code == NSURLErrorCancelled {
                finish(.failure(CancellationError()))
            } else {
                finish(.failure(error))
            }
        }
    }
}
