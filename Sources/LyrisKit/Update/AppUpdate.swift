import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

// MARK: - Semantic Version

/// Semantic version parser (`major.minor.patch` with optional `-prerelease`)
/// used by the auto-updater to enforce strict upgrade-only ordering and beta
/// channel filtering.
public struct UpdateVersion: Comparable, Equatable, Hashable, Sendable, CustomStringConvertible, Codable {
    public let major: Int
    public let minor: Int
    public let patch: Int
    public let prerelease: [String]

    public var isPrerelease: Bool { !prerelease.isEmpty }

    public var description: String {
        let core = "\(major).\(minor).\(patch)"
        return prerelease.isEmpty ? core : "\(core)-\(prerelease.joined(separator: "."))"
    }

    public init(major: Int, minor: Int, patch: Int, prerelease: [String] = []) {
        self.major = major
        self.minor = minor
        self.patch = patch
        self.prerelease = prerelease
    }

    public init?(_ raw: String) {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if (text.hasPrefix("v") || text.hasPrefix("V")),
           let second = text.dropFirst().first,
           second.isASCII && second.isNumber {
            text.removeFirst()
        }

        // Strip optional SemVer +build metadata after validating its characters.
        if let plusIndex = text.firstIndex(of: "+") {
            let buildMeta = text[text.index(after: plusIndex)...]
            guard !buildMeta.isEmpty,
                  buildMeta.allSatisfy({ Self.isIdentifierChar($0) || $0 == "." }),
                  !buildMeta.split(separator: ".", omittingEmptySubsequences: false).contains(where: \.isEmpty)
            else {
                return nil
            }
            text = String(text[..<plusIndex])
        }

        let corePart: Substring
        let prereleaseItems: [String]
        if let dashIndex = text.firstIndex(of: "-") {
            corePart = text[..<dashIndex]
            let prePart = text[text.index(after: dashIndex)...]
            guard !prePart.isEmpty else { return nil }
            let splitPre = prePart.split(separator: ".", omittingEmptySubsequences: false)
            guard !splitPre.contains(where: \.isEmpty),
                  splitPre.allSatisfy({ $0.allSatisfy(Self.isIdentifierChar) })
            else {
                return nil
            }
            prereleaseItems = splitPre.map(String.init)
        } else {
            corePart = Substring(text)
            prereleaseItems = []
        }

        let coreTokens = corePart.split(separator: ".", omittingEmptySubsequences: false)
        guard coreTokens.count == 3,
              let major = Self.parseNonNegativeInt(coreTokens[0]),
              let minor = Self.parseNonNegativeInt(coreTokens[1]),
              let patch = Self.parseNonNegativeInt(coreTokens[2])
        else {
            return nil
        }

        self.major = major
        self.minor = minor
        self.patch = patch
        self.prerelease = prereleaseItems
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let parsed = Self(raw) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid semantic version: \(raw)"
            )
        }
        self = parsed
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(description)
    }

    /// Returns `true` only when `self` is strictly newer than `current` and
    /// allowed by the `includeBeta` channel preference.
    public func isEligibleUpgrade(from current: UpdateVersion, includeBeta: Bool = false) -> Bool {
        if isPrerelease && !includeBeta { return false }
        return self > current
    }

    public static func < (lhs: UpdateVersion, rhs: UpdateVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }

        // A normal release has higher precedence than a pre-release with the same core version.
        if lhs.prerelease.isEmpty && rhs.prerelease.isEmpty { return false }
        if lhs.prerelease.isEmpty { return false }
        if rhs.prerelease.isEmpty { return true }

        let limit = min(lhs.prerelease.count, rhs.prerelease.count)
        for index in 0..<limit {
            let left = lhs.prerelease[index]
            let right = rhs.prerelease[index]
            if left == right { continue }
            let leftNum = parseNonNegativeUInt64(left)
            let rightNum = parseNonNegativeUInt64(right)
            switch (leftNum, rightNum) {
            case let (l?, r?):
                return l < r
            case (_?, nil):
                // Numeric pre-release identifiers have lower precedence than non-numeric.
                return true
            case (nil, _?):
                return false
            case (nil, nil):
                return left < right
            }
        }
        return lhs.prerelease.count < rhs.prerelease.count
    }

    private static func isIdentifierChar(_ ch: Character) -> Bool {
        guard ch.isASCII else { return false }
        return ch.isLetter || ch.isNumber || ch == "-"
    }

    private static func parseNonNegativeInt(_ token: Substring) -> Int? {
        guard !token.isEmpty, token.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return Int(token)
    }

    private static func parseNonNegativeUInt64(_ token: String) -> UInt64? {
        guard !token.isEmpty, token.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return UInt64(token)
    }
}

// MARK: - Feed & Release Models

/// Metadata for a single downloadable Lyris release package inside `latest.json`.
public struct UpdateRelease: Codable, Equatable, Sendable {
    public var version: String
    public var publishedAt: String
    public var notesZh: String
    public var notesEn: String
    public var primaryZipURL: String?
    public var githubZipURL: String?
    public var size: Int
    public var sha256: String
    public var ed25519: String?

    public init(
        version: String,
        publishedAt: String = "",
        notesZh: String = "",
        notesEn: String = "",
        primaryZipURL: String? = nil,
        githubZipURL: String? = nil,
        size: Int,
        sha256: String,
        ed25519: String? = nil
    ) {
        self.version = version
        self.publishedAt = publishedAt
        self.notesZh = notesZh
        self.notesEn = notesEn
        self.primaryZipURL = Self.nonEmpty(primaryZipURL)
        self.githubZipURL = Self.nonEmpty(githubZipURL)
        self.size = size
        self.sha256 = sha256.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.ed25519 = Self.nonEmpty(ed25519)
    }

    public var parsedVersion: UpdateVersion? {
        UpdateVersion(version)
    }

    /// Release notes matching the active Lyris UI language, falling back to the
    /// other language when only one is populated.
    public var localizedNotes: String {
        if L10n.isEnglish {
            return notesEn.isEmpty ? notesZh : notesEn
        }
        return notesZh.isEmpty ? notesEn : notesZh
    }

    private enum CodingKeys: String, CodingKey {
        case version
        case publishedAt
        case notesZh
        case notesEn
        case primaryZipURL
        case githubZipURL
        case size
        case sha256
        case ed25519
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawVersion = try container.decode(String.self, forKey: .version)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.version = UpdateVersion(rawVersion)?.description ?? rawVersion
        self.publishedAt = (try container.decodeIfPresent(String.self, forKey: .publishedAt) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.notesZh = (try container.decodeIfPresent(String.self, forKey: .notesZh) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.notesEn = (try container.decodeIfPresent(String.self, forKey: .notesEn) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.primaryZipURL = Self.nonEmpty(try container.decodeIfPresent(String.self, forKey: .primaryZipURL))
        self.githubZipURL = Self.nonEmpty(try container.decodeIfPresent(String.self, forKey: .githubZipURL))
        self.size = try container.decode(Int.self, forKey: .size)
        self.sha256 = try container.decode(String.self, forKey: .sha256)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        self.ed25519 = Self.nonEmpty(try container.decodeIfPresent(String.self, forKey: .ed25519))
    }

    private static func nonEmpty(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}

/// Decodes `latest.json` in either dual-channel format (`{ "stable": ..., "beta": ... }`)
/// or flat single-release fallback format (`{ "version": ..., "sha256": ..., ... }`).
public struct UpdateFeed: Codable, Equatable, Sendable {
    public var stable: UpdateRelease?
    public var beta: UpdateRelease?

    public init(stable: UpdateRelease? = nil, beta: UpdateRelease? = nil) {
        self.stable = stable
        self.beta = beta
    }

    private enum CodingKeys: String, CodingKey {
        case stable
        case beta
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedStable = try container.decodeIfPresent(UpdateRelease.self, forKey: .stable)
        let decodedBeta = try container.decodeIfPresent(UpdateRelease.self, forKey: .beta)

        if decodedStable != nil || decodedBeta != nil {
            self.stable = decodedStable
            self.beta = decodedBeta
            return
        }

        // Flat single-release fallback.
        let flat = try UpdateRelease(from: decoder)
        if flat.parsedVersion?.isPrerelease == true {
            self.stable = nil
            self.beta = flat
        } else {
            self.stable = flat
            self.beta = nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(stable, forKey: .stable)
        try container.encodeIfPresent(beta, forKey: .beta)
    }

    /// Selects the newest eligible upgrade strictly greater than `currentVersion`.
    public func candidateRelease(currentVersion: String, includeBeta: Bool = false) -> UpdateRelease? {
        guard let current = UpdateVersion(currentVersion) else { return nil }
        return candidateRelease(current: current, includeBeta: includeBeta)
    }

    /// Selects the newest eligible upgrade strictly greater than `current`.
    public func candidateRelease(current: UpdateVersion, includeBeta: Bool = false) -> UpdateRelease? {
        let candidates = [stable, beta].compactMap { $0 }
        var best: (version: UpdateVersion, release: UpdateRelease)?
        for release in candidates {
            guard let version = release.parsedVersion,
                  version.isEligibleUpgrade(from: current, includeBeta: includeBeta)
            else {
                continue
            }
            if let existing = best {
                if version > existing.version {
                    best = (version, release)
                }
            } else {
                best = (version, release)
            }
        }
        return best?.release
    }
}

// MARK: - Multi-Source URL Resolution

/// Builds ordered China-direct and global fallback URLs for `latest.json` and
/// release `.zip` packages, enforcing `https://` everywhere except local loopback.
public enum UpdateSourceResolver {
    public static let defaultGitHubRepo = "YIFO98/Lyris"
    public static let domesticMirrorPrefixes: [String] = [
        "https://ghfast.top/",
        "https://gh-proxy.com/",
    ]

    public enum URLValidationError: Error, Equatable, LocalizedError, Sendable {
        case malformed(String)
        case insecureHTTP(String)
        case unsupportedScheme(String)

        public var errorDescription: String? {
            switch self {
            case .malformed(let raw):
                return tr("更新源地址格式无效：\(raw)", "Invalid update URL: \(raw)")
            case .insecureHTTP:
                return tr(
                    "更新源必须使用 https://（仅本机 127.0.0.1 或 localhost 允许 http://）",
                    "Update URL must use https:// (http:// is only allowed for 127.0.0.1 or localhost)"
                )
            case .unsupportedScheme(let scheme):
                return tr("不支持的更新地址协议：\(scheme)", "Unsupported URL scheme: \(scheme)")
            }
        }
    }

    public static func isLoopbackHost(_ host: String) -> Bool {
        let clean = host
            .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            .lowercased()
        return clean == "127.0.0.1" || clean == "localhost" || clean == "::1"
    }

    /// Validates a base URL (`https://...` or loopback `http://127.0.0.1` / `http://localhost`).
    /// Returns `nil` when `raw` is empty or whitespace-only.
    public static func validateBaseURL(_ raw: String) throws -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard var components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil
        else {
            throw URLValidationError.malformed(trimmed)
        }

        try checkScheme(scheme, host: host, raw: trimmed)

        var path = components.path
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        if path == "/" {
            path = ""
        } else if path.hasSuffix("/latest.json") {
            path.removeLast("/latest.json".count)
        }
        components.path = path

        guard let url = components.url else {
            throw URLValidationError.malformed(trimmed)
        }
        return url
    }

    /// Validates a full file download URL (`https://` or loopback `http://`).
    public static func validateDownloadURL(_ raw: String) throws -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              let url = components.url
        else {
            throw URLValidationError.malformed(trimmed)
        }
        try checkScheme(scheme, host: host, raw: trimmed)
        return url
    }

    public static func officialGitHubFeedURL(repo: String = defaultGitHubRepo) -> URL {
        URL(string: "https://github.com/\(repo)/releases/latest/download/latest.json")!
    }

    public static func officialGitHubReleasesAPIURL(
        repo: String = defaultGitHubRepo,
        perPage: Int = 10
    ) -> URL {
        URL(string: "https://api.github.com/repos/\(repo)/releases?per_page=\(max(1, perPage))")!
    }

    public static func isOfficialGitHubFeedURL(
        _ url: URL,
        repo: String = defaultGitHubRepo
    ) -> Bool {
        url.scheme?.lowercased() == "https"
            && url.host?.lowercased() == "github.com"
            && url.path == "/\(repo)/releases/latest/download/latest.json"
    }

    /// True when `url` belongs to the user-configured `customBase` URL
    /// (matching scheme, host, port, and path prefix when present).
    public static func matchesCustomBase(_ url: URL, customBase: URL?) -> Bool {
        guard let customBase else { return false }
        guard url.scheme?.lowercased() == customBase.scheme?.lowercased(),
              url.host?.lowercased() == customBase.host?.lowercased(),
              url.port == customBase.port
        else {
            return false
        }
        let basePath = customBase.path
        if basePath.isEmpty || basePath == "/" {
            return true
        }
        return url.path == basePath || url.path.hasPrefix(basePath + "/")
    }

    public static func officialGitHubZipURL(version: String, repo: String = defaultGitHubRepo) -> URL {
        let normalized = UpdateVersion(version)?.description
            ?? (version.hasPrefix("v") || version.hasPrefix("V") ? String(version.dropFirst()) : version)
        return URL(string: "https://github.com/\(repo)/releases/download/v\(normalized)/Lyris-\(normalized).zip")!
    }

    /// Wraps an official `https://github.com/...` URL with domestic GitHub acceleration mirrors.
    public static func mirrorURLs(wrapping githubURL: URL) -> [URL] {
        guard githubURL.scheme?.lowercased() == "https",
              githubURL.host?.lowercased() == "github.com"
        else {
            return []
        }
        return domesticMirrorPrefixes.compactMap { prefix in
            URL(string: prefix + githubURL.absoluteString)
        }
    }

    /// Ordered candidate URLs for `latest.json`:
    /// 1) User custom base URL (validated)
    /// 2) `LYRISUpdateBaseURL` from `Info.plist` (Cloudflare Pages China-direct primary source)
    /// 3) Official GitHub Releases `latest.json`
    /// 4) Domestic GitHub acceleration mirrors (`ghfast.top`, `gh-proxy.com`)
    public static func feedURLs(
        customBaseURL: String? = nil,
        configuredBaseURL: String? = nil,
        repo: String = defaultGitHubRepo
    ) -> [URL] {
        var urls: [URL] = []
        if let custom = customBaseURL, let base = try? validateBaseURL(custom) {
            urls.append(appendPath("latest.json", to: base))
        }
        if let configured = configuredBaseURL, let base = try? validateBaseURL(configured) {
            urls.append(appendPath("latest.json", to: base))
        }
        let githubFeed = officialGitHubFeedURL(repo: repo)
        urls.append(githubFeed)
        urls.append(contentsOf: mirrorURLs(wrapping: githubFeed))
        return deduplicated(urls)
    }

    /// Ordered candidate URLs for a release `.zip` archive:
    /// 1) User custom base URL (`{custom}/<zipName>`)
    /// 2) `release.primaryZipURL` (or `{LYRISUpdateBaseURL}/<zipName>` when configured)
    /// 3) Official GitHub Releases (`release.githubZipURL` or standard release asset URL)
    /// 4) Domestic GitHub acceleration mirrors (`ghfast.top`, `gh-proxy.com`) wrapping `githubZipURL`
    public static func zipURLs(
        for release: UpdateRelease,
        customBaseURL: String? = nil,
        configuredBaseURL: String? = nil,
        repo: String = defaultGitHubRepo
    ) -> [URL] {
        var urls: [URL] = []
        let fileName = zipFileName(for: release)

        if let custom = customBaseURL, let customBase = try? validateBaseURL(custom) {
            if let primaryRaw = release.primaryZipURL,
               let primaryURL = try? validateDownloadURL(primaryRaw),
               primaryURL.host?.lowercased() == customBase.host?.lowercased(),
               primaryURL.port == customBase.port {
                urls.append(primaryURL)
            }
            urls.append(appendPath(fileName, to: customBase))
        }

        if let primaryRaw = release.primaryZipURL,
           let primaryURL = try? validateDownloadURL(primaryRaw) {
            urls.append(primaryURL)
        } else if let configured = configuredBaseURL,
                  let configuredBase = try? validateBaseURL(configured) {
            urls.append(appendPath(fileName, to: configuredBase))
        }

        let githubZip: URL
        if let rawGitHub = release.githubZipURL,
           let validatedGitHub = try? validateDownloadURL(rawGitHub) {
            githubZip = validatedGitHub
        } else {
            githubZip = officialGitHubZipURL(version: release.version, repo: repo)
        }
        urls.append(githubZip)
        urls.append(contentsOf: mirrorURLs(wrapping: githubZip))
        return deduplicated(urls)
    }

    private static func zipFileName(for release: UpdateRelease) -> String {
        for candidate in [release.primaryZipURL, release.githubZipURL] {
            if let raw = candidate,
               let url = URL(string: raw),
               !url.lastPathComponent.isEmpty,
               url.lastPathComponent.lowercased().hasSuffix(".zip") {
                return url.lastPathComponent
            }
        }
        let cleanVersion = release.parsedVersion?.description ?? release.version
        return "Lyris-\(cleanVersion).zip"
    }

    private static func appendPath(_ component: String, to base: URL) -> URL {
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
            return base.appendingPathComponent(component)
        }
        let cleanComponent = component.hasPrefix("/") ? String(component.dropFirst()) : component
        if components.path.isEmpty || components.path == "/" {
            components.path = "/" + cleanComponent
        } else if components.path.hasSuffix("/") {
            components.path += cleanComponent
        } else {
            components.path += "/" + cleanComponent
        }
        return components.url ?? base.appendingPathComponent(component)
    }

    private static func checkScheme(_ scheme: String, host: String, raw: String) throws {
        switch scheme {
        case "https":
            return
        case "http":
            guard isLoopbackHost(host) else {
                throw URLValidationError.insecureHTTP(raw)
            }
        default:
            throw URLValidationError.unsupportedScheme(scheme)
        }
    }

    private static func deduplicated(_ urls: [URL]) -> [URL] {
        var seen = Set<String>()
        var result: [URL] = []
        for url in urls where seen.insert(url.absoluteString).inserted {
            result.append(url)
        }
        return result
    }
}

// MARK: - Cryptographic & Integrity Verification

public enum UpdateVerificationError: Error, Equatable, LocalizedError, Sendable {
    case insecureSourceURL(String)
    case untrustedMirrorForUnsignedBuild(String)
    case invalidPublicKey
    case missingSignature
    case invalidSignature
    case invalidExpectedMetadata
    case sizeMismatch(expected: Int, actual: Int)
    case sha256Mismatch(expected: String, actual: String)
    case cryptoUnavailable

    public var errorDescription: String? {
        switch self {
        case .insecureSourceURL(let url):
            return tr("已拒绝不安全的更新地址：\(url)", "Rejected insecure update URL: \(url)")
        case .untrustedMirrorForUnsignedBuild:
            return tr(
                "当前构建未内置更新公钥，仅允许从官方 GitHub 仓库下载更新，已拒绝第三方镜像。",
                "This unsigned build has no update public key and only permits official GitHub downloads; mirror rejected."
            )
        case .invalidPublicKey:
            return tr("内置的更新验证公钥无效。", "Configured update public key is invalid.")
        case .missingSignature:
            return tr("更新清单缺少 Ed25519 数字签名，已拒绝安装。", "Update manifest is missing its Ed25519 signature.")
        case .invalidSignature:
            return tr("Ed25519 数字签名校验失败，更新包可能已被篡改。", "Ed25519 signature verification failed; update may have been tampered with.")
        case .invalidExpectedMetadata:
            return tr("更新清单中的文件大小或 SHA-256 校验值格式无效。", "Invalid size or SHA-256 metadata in update manifest.")
        case .sizeMismatch(let expected, let actual):
            return tr(
                "更新包大小不匹配（预期 \(expected) 字节，实际 \(actual) 字节）。",
                "Update archive size mismatch (expected \(expected) bytes, got \(actual) bytes)."
            )
        case .sha256Mismatch:
            return tr(
                "SHA-256 哈希校验失败，下载的更新包已损坏或被篡改。",
                "SHA-256 checksum mismatch; downloaded archive is corrupted or tampered with."
            )
        case .cryptoUnavailable:
            return tr("当前平台不支持 CryptoKit 签名验证。", "CryptoKit signature verification is unavailable on this platform.")
        }
    }
}

/// Verifies update manifests and downloaded `.zip` archives using `CryptoKit`
/// Ed25519 signatures and SHA-256 digests.
public enum UpdateVerifier {
    /// Canonical signed payload:
    /// `"lyris-update-v1\n\(release.version)\n\(release.sha256.lowercased())\n\(release.size)"`
    public static func canonicalPayload(version: String, sha256: String, size: Int) -> String {
        "lyris-update-v1\n\(version)\n\(sha256.lowercased())\n\(size)"
    }

    public static func canonicalPayload(for release: UpdateRelease) -> String {
        canonicalPayload(version: release.version, sha256: release.sha256, size: release.size)
    }

    /// True when `url` is allowed for an unsigned dev/fork build without an
    /// embedded Ed25519 public key: ONLY official GitHub repo URLs or local
    /// loopback (`127.0.0.1` / `localhost` / `::1`) for tests.
    public static func isTrustedUnsignedSource(
        _ url: URL,
        allowedRepo: String = UpdateSourceResolver.defaultGitHubRepo
    ) -> Bool {
        guard (try? UpdateSourceResolver.validateDownloadURL(url.absoluteString)) != nil,
              let host = url.host
        else {
            return false
        }
        if UpdateSourceResolver.isLoopbackHost(host) {
            return true
        }
        return url.scheme?.lowercased() == "https"
            && host.lowercased() == "github.com"
            && url.path.hasPrefix("/\(allowedRepo)/")
    }

    /// Validates source trust policy, metadata sanity, and Ed25519 manifest
    /// signature (when `publicKeyBase64` is configured).
    public static func verifyManifest(
        release: UpdateRelease,
        sourceURL: URL,
        publicKeyBase64: String?,
        allowedRepo: String = UpdateSourceResolver.defaultGitHubRepo
    ) throws {
        guard (try? UpdateSourceResolver.validateDownloadURL(sourceURL.absoluteString)) != nil else {
            throw UpdateVerificationError.insecureSourceURL(sourceURL.absoluteString)
        }
        guard release.size > 0, isValidSHA256Hex(release.sha256) else {
            throw UpdateVerificationError.invalidExpectedMetadata
        }

        let trimmedKey = publicKeyBase64?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmedKey.isEmpty {
            try verifyEd25519Signature(release: release, publicKeyBase64: trimmedKey)
        } else {
            guard isTrustedUnsignedSource(sourceURL, allowedRepo: allowedRepo) else {
                throw UpdateVerificationError.untrustedMirrorForUnsignedBuild(sourceURL.absoluteString)
            }
        }
    }

    /// Verifies downloaded `.zip` bytes against `release` metadata, source URL
    /// trust policy, Ed25519 signature, exact byte size, and SHA-256 digest.
    public static func verify(
        data: Data,
        release: UpdateRelease,
        sourceURL: URL,
        publicKeyBase64: String?,
        allowedRepo: String = UpdateSourceResolver.defaultGitHubRepo
    ) throws {
        try verifyManifest(
            release: release,
            sourceURL: sourceURL,
            publicKeyBase64: publicKeyBase64,
            allowedRepo: allowedRepo
        )

        guard data.count == release.size else {
            throw UpdateVerificationError.sizeMismatch(expected: release.size, actual: data.count)
        }

        let actualHash = sha256Hex(of: data)
        let expectedHash = release.sha256.lowercased()
        guard constantTimeEquals(actualHash, expectedHash) else {
            throw UpdateVerificationError.sha256Mismatch(expected: expectedHash, actual: actualHash)
        }
    }

    public static func sha256Hex(of data: Data) -> String {
        #if canImport(CryptoKit)
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
        #else
        return PureSHA256.hex(of: data)
        #endif
    }

    private static func verifyEd25519Signature(release: UpdateRelease, publicKeyBase64: String) throws {
        #if canImport(CryptoKit)
        guard let keyData = Data(base64Encoded: publicKeyBase64),
              let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData)
        else {
            throw UpdateVerificationError.invalidPublicKey
        }
        guard let sigBase64 = release.ed25519, !sigBase64.isEmpty else {
            throw UpdateVerificationError.missingSignature
        }
        guard let sigData = Data(base64Encoded: sigBase64) else {
            throw UpdateVerificationError.invalidSignature
        }
        let payloadData = Data(canonicalPayload(for: release).utf8)
        guard publicKey.isValidSignature(sigData, for: payloadData) else {
            throw UpdateVerificationError.invalidSignature
        }
        #else
        throw UpdateVerificationError.cryptoUnavailable
        #endif
    }

    private static func isValidSHA256Hex(_ hex: String) -> Bool {
        guard hex.utf8.count == 64 else { return false }
        return hex.utf8.allSatisfy { byte in
            (byte >= 0x30 && byte <= 0x39)
                || (byte >= 0x61 && byte <= 0x66)
                || (byte >= 0x41 && byte <= 0x46)
        }
    }

    private static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for index in 0..<a.count {
            diff |= a[index] ^ b[index]
        }
        return diff == 0
    }
}

// MARK: - Transport Errors, GitHub Releases API Fallback & Feed Checker

public enum UpdateTransportError: Error, Equatable, LocalizedError, Sendable {
    case badResponse
    case httpStatus(Int)
    case customFeedNotFound
    case insecureRedirect

    public var errorDescription: String? {
        switch self {
        case .badResponse:
            return tr("更新服务器返回了无效响应。", "Invalid response from update server.")
        case .httpStatus(let code):
            return tr("更新源返回 HTTP \(code)。", "Update server returned HTTP \(code).")
        case .customFeedNotFound:
            return tr(
                "自定义更新源未找到更新清单（latest.json，HTTP 404），请检查地址。",
                "Update manifest (latest.json) was not found at the custom source (HTTP 404). Please check the URL."
            )
        case .insecureRedirect:
            return tr("已拒绝跳转到不安全的 http:// 地址。", "Rejected redirect to insecure http:// URL.")
        }
    }
}

/// Summary of a release entry returned by GitHub's official Releases list API
/// (`https://api.github.com/repos/<owner>/<repo>/releases?per_page=10`).
public struct GitHubReleaseSummary: Codable, Equatable, Sendable {
    public struct Asset: Codable, Equatable, Sendable {
        public var name: String
        public var browserDownloadURL: String?

        public init(name: String, browserDownloadURL: String? = nil) {
            self.name = name
            self.browserDownloadURL = browserDownloadURL
        }

        private enum CodingKeys: String, CodingKey {
            case name
            case browserDownloadURL = "browser_download_url"
        }
    }

    public var tagName: String
    public var draft: Bool
    public var prerelease: Bool
    public var assets: [Asset]

    public init(
        tagName: String,
        draft: Bool = false,
        prerelease: Bool = false,
        assets: [Asset] = []
    ) {
        self.tagName = tagName
        self.draft = draft
        self.prerelease = prerelease
        self.assets = assets
    }

    private enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case draft
        case prerelease
        case assets
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.tagName = try container.decode(String.self, forKey: .tagName)
        self.draft = try container.decodeIfPresent(Bool.self, forKey: .draft) ?? false
        self.prerelease = try container.decodeIfPresent(Bool.self, forKey: .prerelease) ?? false
        self.assets = try container.decodeIfPresent([Asset].self, forKey: .assets) ?? []
    }
}

/// Evaluates GitHub's official Releases list API when built-in `latest.json`
/// endpoints return HTTP 404 (e.g. before any `latest.json` asset has been
/// published, or when only a beta pre-release carries `latest.json`).
public enum GitHubReleasesFallback {
    public enum Resolution: Equatable, Sendable {
        /// Every published matching release has `version <= current` (or the
        /// list is empty, or `latest.json` has not been uploaded to any newer
        /// matching release yet).
        case upToDate
        /// A newer eligible release already carries a `latest.json` asset on
        /// official GitHub Releases.
        case newerManifestURL(URL)
    }

    public static func evaluate(
        releasesData: Data,
        current: UpdateVersion,
        includeBeta: Bool,
        repo: String = UpdateSourceResolver.defaultGitHubRepo
    ) throws -> Resolution {
        let releases = try JSONDecoder().decode([GitHubReleaseSummary].self, from: releasesData)
        return evaluate(releases: releases, current: current, includeBeta: includeBeta, repo: repo)
    }

    public static func evaluate(
        releases: [GitHubReleaseSummary],
        current: UpdateVersion,
        includeBeta: Bool,
        repo: String = UpdateSourceResolver.defaultGitHubRepo
    ) -> Resolution {
        var bestManifest: (version: UpdateVersion, url: URL)?

        for release in releases where !release.draft {
            if release.prerelease && !includeBeta {
                continue
            }
            guard let version = UpdateVersion(release.tagName),
                  version.isEligibleUpgrade(from: current, includeBeta: includeBeta)
            else {
                continue
            }
            guard let manifestAsset = release.assets.first(where: { $0.name == "latest.json" }),
                  let rawURL = manifestAsset.browserDownloadURL,
                  let validatedURL = try? UpdateSourceResolver.validateDownloadURL(rawURL),
                  validatedURL.scheme?.lowercased() == "https",
                  validatedURL.host?.lowercased() == "github.com",
                  validatedURL.path.hasPrefix("/\(repo)/")
            else {
                continue
            }
            if let existing = bestManifest {
                if version > existing.version {
                    bestManifest = (version, validatedURL)
                }
            } else {
                bestManifest = (version, validatedURL)
            }
        }

        if let bestManifest {
            return .newerManifestURL(bestManifest.url)
        }
        return .upToDate
    }
}

/// Platform-neutral update feed check coordinator shared by `UpdateController`
/// and `AppUpdateTests`. Distinguishes user-entered `customBaseURL` 404s from
/// built-in `latest.json` 404s when no manifest release has been published yet.
public enum UpdateFeedChecker {
    public enum Outcome: Equatable, Sendable {
        case available(UpdateRelease)
        case upToDate
        case failed(String)
    }

    public struct Preflight: Equatable, Sendable {
        public let trimmedCustomBaseURL: String
        public let validatedCustomBase: URL?
        public let publicKeyBase64: String
        public let candidateFeedURLs: [URL]
    }

    /// Validates URL configuration and source trust policy synchronously before
    /// any network spinner or request starts.
    public static func preflight(
        customBaseURL: String,
        configuredBaseURL: String?,
        publicKeyBase64: String,
        repo: String = UpdateSourceResolver.defaultGitHubRepo
    ) -> Result<Preflight, UpdatePreflightFailure> {
        let trimmedCustom = customBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let validatedCustomBase: URL?
        do {
            validatedCustomBase = try UpdateSourceResolver.validateBaseURL(trimmedCustom)
        } catch {
            return .failure(UpdatePreflightFailure(message: error.localizedDescription))
        }

        let trimmedKey = publicKeyBase64.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedKey.isEmpty,
           let customBase = validatedCustomBase,
           !UpdateVerifier.isTrustedUnsignedSource(customBase, allowedRepo: repo) {
            return .failure(UpdatePreflightFailure(
                message: UpdateVerificationError
                    .untrustedMirrorForUnsignedBuild(customBase.absoluteString)
                    .localizedDescription
            ))
        }

        let candidates = UpdateSourceResolver.feedURLs(
            customBaseURL: trimmedCustom,
            configuredBaseURL: configuredBaseURL,
            repo: repo
        ).filter { url in
            !trimmedKey.isEmpty || UpdateVerifier.isTrustedUnsignedSource(url, allowedRepo: repo)
        }

        guard !candidates.isEmpty else {
            return .failure(UpdatePreflightFailure(
                message: tr("没有可用的安全更新源。", "No trusted update source is available.")
            ))
        }

        return .success(Preflight(
            trimmedCustomBaseURL: trimmedCustom,
            validatedCustomBase: validatedCustomBase,
            publicKeyBase64: trimmedKey,
            candidateFeedURLs: candidates
        ))
    }

    public struct UpdatePreflightFailure: Error, Equatable, Sendable {
        public let message: String
    }

    public static func check(
        preflight: Preflight,
        currentVersion: String,
        includeBeta: Bool,
        repo: String = UpdateSourceResolver.defaultGitHubRepo,
        fetchFeed: @Sendable (URL) async throws -> Data,
        fetchReleasesAPI: @Sendable (URL) async throws -> Data
    ) async throws -> Outcome {
        let currentParsed = UpdateVersion(currentVersion) ?? UpdateVersion(major: 0, minor: 0, patch: 0)
        var firstVerificationError: Error?
        var customSourceError: Error?
        var lastNetworkError: Error?
        var builtInFeedReturned404 = false
        var officialGitHubFeedReturned404 = false

        for feedURL in preflight.candidateFeedURLs {
            try Task.checkCancellation()
            let isCustomSource = UpdateSourceResolver.matchesCustomBase(
                feedURL,
                customBase: preflight.validatedCustomBase
            )
            let isOfficialGitHub = UpdateSourceResolver.isOfficialGitHubFeedURL(feedURL, repo: repo)

            do {
                let data = try await fetchFeed(feedURL)
                return try decodeAndVerifyFeed(
                    data: data,
                    sourceURL: feedURL,
                    currentParsed: currentParsed,
                    includeBeta: includeBeta,
                    publicKeyBase64: preflight.publicKeyBase64,
                    repo: repo
                )
            } catch is CancellationError {
                throw CancellationError()
            } catch let verifyErr as UpdateVerificationError {
                if firstVerificationError == nil {
                    firstVerificationError = verifyErr
                }
                if isCustomSource {
                    break
                }
            } catch UpdateTransportError.httpStatus(404) {
                if isCustomSource {
                    customSourceError = UpdateTransportError.customFeedNotFound
                    break
                }
                builtInFeedReturned404 = true
                lastNetworkError = UpdateTransportError.httpStatus(404)
                if isOfficialGitHub {
                    officialGitHubFeedReturned404 = true
                    break
                }
            } catch {
                if isCustomSource {
                    customSourceError = error
                } else {
                    lastNetworkError = error
                }
            }
        }

        try Task.checkCancellation()

        // When no user customBaseURL was configured and built-in sources returned
        // HTTP 404 for `latest.json` (e.g. before any `latest.json` release asset
        // has been published on GitHub), inspect GitHub's official Releases list API.
        if preflight.validatedCustomBase == nil,
           firstVerificationError == nil,
           builtInFeedReturned404 {
            let apiURL = UpdateSourceResolver.officialGitHubReleasesAPIURL(repo: repo, perPage: 10)
            do {
                let releasesData = try await fetchReleasesAPI(apiURL)
                let resolution = try GitHubReleasesFallback.evaluate(
                    releasesData: releasesData,
                    current: currentParsed,
                    includeBeta: includeBeta,
                    repo: repo
                )
                switch resolution {
                case .upToDate:
                    return .upToDate
                case .newerManifestURL(let assetFeedURL):
                    guard !preflight.publicKeyBase64.isEmpty
                        || UpdateVerifier.isTrustedUnsignedSource(assetFeedURL, allowedRepo: repo)
                    else {
                        return .upToDate
                    }
                    do {
                        let data = try await fetchFeed(assetFeedURL)
                        return try decodeAndVerifyFeed(
                            data: data,
                            sourceURL: assetFeedURL,
                            currentParsed: currentParsed,
                            includeBeta: includeBeta,
                            publicKeyBase64: preflight.publicKeyBase64,
                            repo: repo
                        )
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch let verifyErr as UpdateVerificationError {
                        firstVerificationError = verifyErr
                    } catch UpdateTransportError.httpStatus(404) {
                        return .upToDate
                    } catch {
                        lastNetworkError = error
                    }
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Even if the secondary GitHub API check is rate-limited or 404,
                // an HTTP 404 directly from `github.com/<repo>/releases/latest/download/latest.json`
                // proves GitHub was reachable over HTTPS and simply has no published
                // `latest.json` release asset yet.
                if officialGitHubFeedReturned404 {
                    return .upToDate
                }
            }
        }

        let surfaced = firstVerificationError ?? customSourceError ?? lastNetworkError
        return .failed(
            surfaced?.localizedDescription
                ?? tr("无法连接更新源，请稍后再试。", "Could not reach any update source. Please try again later.")
        )
    }

    private static func decodeAndVerifyFeed(
        data: Data,
        sourceURL: URL,
        currentParsed: UpdateVersion,
        includeBeta: Bool,
        publicKeyBase64: String,
        repo: String
    ) throws -> Outcome {
        let feed = try JSONDecoder().decode(UpdateFeed.self, from: data)
        if let candidate = feed.candidateRelease(current: currentParsed, includeBeta: includeBeta) {
            try UpdateVerifier.verifyManifest(
                release: candidate,
                sourceURL: sourceURL,
                publicKeyBase64: publicKeyBase64,
                allowedRepo: repo
            )
            return .available(candidate)
        }

        // Validate signature on any present channel entry so tampered manifests
        // cannot masquerade as up-to-date.
        if let present = (includeBeta ? (feed.beta ?? feed.stable) : feed.stable) ?? feed.beta {
            try UpdateVerifier.verifyManifest(
                release: present,
                sourceURL: sourceURL,
                publicKeyBase64: publicKeyBase64,
                allowedRepo: repo
            )
        }
        return .upToDate
    }
}

#if !canImport(CryptoKit)
/// Pure-Swift FIPS 180-4 SHA-256 fallback so `LyrisKit` builds and runs SHA-256
/// verification tests on Linux CI without external dependencies.
private enum PureSHA256 {
    private static let k: [UInt32] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
    ]

    static func hex(of data: Data) -> String {
        var bytes = [UInt8](data)
        let bitLen = UInt64(bytes.count) * 8
        bytes.append(0x80)
        while (bytes.count % 64) != 56 { bytes.append(0x00) }
        for shift in stride(from: 56, through: 0, by: -8) {
            bytes.append(UInt8((bitLen >> UInt64(shift)) & 0xff))
        }

        var h0: UInt32 = 0x6a09e667, h1: UInt32 = 0xbb67ae85
        var h2: UInt32 = 0x3c6ef372, h3: UInt32 = 0xa54ff53a
        var h4: UInt32 = 0x510e527f, h5: UInt32 = 0x9b05688c
        var h6: UInt32 = 0x1f83d9ab, h7: UInt32 = 0x5be0cd19

        var w = [UInt32](repeating: 0, count: 64)
        for chunkStart in stride(from: 0, to: bytes.count, by: 64) {
            for i in 0..<16 {
                let j = chunkStart + i * 4
                w[i] = (UInt32(bytes[j]) << 24)
                    | (UInt32(bytes[j + 1]) << 16)
                    | (UInt32(bytes[j + 2]) << 8)
                    | UInt32(bytes[j + 3])
            }
            for i in 16..<64 {
                let s0 = ror(w[i - 15], 7) ^ ror(w[i - 15], 18) ^ (w[i - 15] >> 3)
                let s1 = ror(w[i - 2], 17) ^ ror(w[i - 2], 19) ^ (w[i - 2] >> 10)
                w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
            }
            var a = h0, b = h1, c = h2, d = h3, e = h4, f = h5, g = h6, h = h7
            for i in 0..<64 {
                let s1 = ror(e, 6) ^ ror(e, 11) ^ ror(e, 25)
                let ch = (e & f) ^ ((~e) & g)
                let temp1 = h &+ s1 &+ ch &+ k[i] &+ w[i]
                let s0 = ror(a, 2) ^ ror(a, 13) ^ ror(a, 22)
                let maj = (a & b) ^ (a & c) ^ (b & c)
                let temp2 = s0 &+ maj
                h = g; g = f; f = e; e = d &+ temp1
                d = c; c = b; b = a; a = temp1 &+ temp2
            }
            h0 &+= a; h1 &+= b; h2 &+= c; h3 &+= d
            h4 &+= e; h5 &+= f; h6 &+= g; h7 &+= h
        }
        return [h0, h1, h2, h3, h4, h5, h6, h7]
            .map { String(format: "%08x", $0) }
            .joined()
    }

    private static func ror(_ x: UInt32, _ n: UInt32) -> UInt32 {
        (x >> n) | (x << (32 - n))
    }
}
#endif

// MARK: - Background Check & Prompt Policy

/// Pure scheduling and de-duplication policy for automatic update checks and
/// proactive "New Version Available" reminder prompts.
public enum UpdatePromptPolicy {
    /// Returns `true` when an automatic check is due given `lastCheckedAt`.
    /// A future `lastCheckedAt` (e.g. from system clock adjustment) is treated
    /// as due once more than `interval` away, preventing permanent lockouts.
    public static func shouldAutoCheck(
        autoCheckEnabled: Bool,
        lastCheckedAt: Date?,
        now: Date,
        interval: TimeInterval
    ) -> Bool {
        guard autoCheckEnabled else { return false }
        guard let lastCheckedAt else { return true }
        let elapsed = now.timeIntervalSince(lastCheckedAt)
        if elapsed < -interval { return true }
        return elapsed >= interval
    }

    /// Computes how long the resident background loop should sleep before
    /// re-evaluating `shouldAutoCheck`. Capped by `maxSleepStep` so waking
    /// from macOS lid-sleep checks promptly instead of oversleeping.
    public static func nextSleepDelay(
        lastCheckedAt: Date?,
        now: Date,
        interval: TimeInterval,
        minimumDelay: TimeInterval = 60,
        maxSleepStep: TimeInterval = 3600
    ) -> TimeInterval {
        let clampedMin = max(1, minimumDelay)
        let clampedMax = max(clampedMin, maxSleepStep)
        guard let lastCheckedAt else { return clampedMax }
        let remaining = interval - now.timeIntervalSince(lastCheckedAt)
        if remaining <= 0 { return clampedMin }
        return min(clampedMax, max(clampedMin, remaining))
    }

    /// Returns `true` when the app should present the proactive update window
    /// for `release` — never for a skipped version, and at most once per
    /// version during a single app session.
    public static func shouldPresentPrompt(
        release: UpdateRelease,
        skippedVersion: String,
        promptedVersionThisSession: String?
    ) -> Bool {
        let candidate = release.version.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !candidate.isEmpty else { return false }
        if !skippedVersion.isEmpty && skippedVersion == candidate {
            return false
        }
        if let prompted = promptedVersionThisSession, prompted == candidate {
            return false
        }
        return true
    }
}
