import Foundation

/// Static, privacy-first community translation bundle (`translations-pack-v2.json`).
///
/// Downloaded in full as a single read-only static JSON file and matched
/// completely offline on the user's Mac by `(fingerprint, targetLanguage)` and
/// `lyricsKey`, so Lyris never queries any server per song and never transmits
/// listening history.
///
/// Format 2 carries no lyric text: each translation is keyed by
/// `SharedLineKey.key(for:)` of its original line, so the pack only works for
/// someone who already has the lyrics. Format 1 keyed translations by the
/// original lines themselves; Lyris still reads it (a local file, an older
/// export) but never writes it.
public struct SharedTranslationPack: Codable, Equatable, Sendable {
    public static let currentFormatVersion = 2
    public static let oldestReadableFormatVersion = 1

    /// False for a pack written by a newer Lyris in a format this one
    /// cannot read.
    public var isReadable: Bool {
        (Self.oldestReadableFormatVersion...Self.currentFormatVersion).contains(formatVersion)
    }

    public struct Entry: Codable, Equatable, Sendable {
        public var lyricsKey: String
        public var targetLanguage: String
        public var fingerprint: String
        public var title: String?
        public var artist: String?
        public var style: String?
        public var translations: [String: String]

        public init(
            lyricsKey: String,
            targetLanguage: String,
            fingerprint: String,
            title: String? = nil,
            artist: String? = nil,
            style: String? = nil,
            translations: [String: String]
        ) {
            self.lyricsKey = lyricsKey
            self.targetLanguage = targetLanguage
            self.fingerprint = fingerprint
            self.title = Self.nonEmpty(title)
            self.artist = Self.nonEmpty(artist)
            self.style = Self.nonEmpty(style)
            self.translations = translations
        }

        private enum CodingKeys: String, CodingKey {
            case lyricsKey
            case targetLanguage
            case fingerprint
            case title
            case artist
            case style
            case translations
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let rawTitle = Self.nonEmpty(try container.decodeIfPresent(String.self, forKey: .title))
            let rawArtist = Self.nonEmpty(try container.decodeIfPresent(String.self, forKey: .artist))
            let decodedKey = try container.decode(String.self, forKey: .lyricsKey)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            self.lyricsKey = decodedKey
            self.targetLanguage = try container.decode(String.self, forKey: .targetLanguage)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            self.fingerprint = try container.decode(String.self, forKey: .fingerprint)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            self.title = rawTitle
            self.artist = rawArtist
            self.style = Self.nonEmpty(try container.decodeIfPresent(String.self, forKey: .style))
            self.translations = try container.decode([String: String].self, forKey: .translations)
        }

        private static func nonEmpty(_ text: String?) -> String? {
            guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
                return nil
            }
            return trimmed
        }
    }

    public var formatVersion: Int
    public var generatedOn: String?
    public var count: Int?
    public var entries: [Entry]

    public init(
        formatVersion: Int = Self.currentFormatVersion,
        generatedOn: String? = nil,
        count: Int? = nil,
        entries: [Entry]
    ) {
        self.formatVersion = formatVersion
        self.generatedOn = Self.nonEmpty(generatedOn)
        self.count = count
        self.entries = entries
    }

    private enum CodingKeys: String, CodingKey {
        case formatVersion
        case generatedOn
        case count
        case entries
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.formatVersion = try container.decodeIfPresent(Int.self, forKey: .formatVersion)
            ?? Self.currentFormatVersion
        self.generatedOn = Self.nonEmpty(try container.decodeIfPresent(String.self, forKey: .generatedOn))
        self.count = try container.decodeIfPresent(Int.self, forKey: .count)
        self.entries = try container.decode([Entry].self, forKey: .entries)
    }

    /// Pretty-printed, key-sorted UTF-8 JSON with zero timestamps or player sources.
    public func encodedPrettyJSON() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(self)
        if data.last != UInt8(ascii: "\n") {
            data.append(UInt8(ascii: "\n"))
        }
        return data
    }

    /// Compact, key-sorted UTF-8 JSON for lightweight HTTPS gateway submissions
    /// (minimizes upload size and edge Worker JSON.parse CPU time).
    public func encodedCompactJSON() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    /// Returns a format-2 pack holding only entries whose `(fingerprint, targetLanguage)`
    /// pair is not yet present in `existing`.
    public func delta(excluding existing: SharedTranslationPack?) -> SharedTranslationPack {
        var known = Set<String>()
        for entry in existing?.entries ?? [] {
            let fp = entry.fingerprint.trimmingCharacters(in: .whitespacesAndNewlines)
            let lang = entry.targetLanguage.trimmingCharacters(in: .whitespacesAndNewlines)
            if !fp.isEmpty, !lang.isEmpty {
                known.insert("\(fp)\u{1F}\(lang)")
            }
        }
        let fresh = entries.filter { entry in
            let fp = entry.fingerprint.trimmingCharacters(in: .whitespacesAndNewlines)
            let lang = entry.targetLanguage.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !fp.isEmpty, !lang.isEmpty else { return false }
            return !known.contains("\(fp)\u{1F}\(lang)")
        }
        return SharedTranslationPack(
            formatVersion: Self.currentFormatVersion,
            generatedOn: generatedOn,
            count: fresh.count,
            entries: fresh
        )
    }

    /// Strictly validates a pack before one-click contribution upload:
    /// format 2 only, non-empty bounded entry count, valid fingerprints, and
    /// 100% `h1:` hashed line keys (zero original lyric lines).
    public func validateForContribution(maxEntries: Int = 250) throws {
        guard formatVersion == Self.currentFormatVersion else {
            throw SharedPackContributionValidationError.unsupportedFormatVersion(formatVersion)
        }
        guard !entries.isEmpty else {
            throw SharedPackContributionValidationError.emptyEntries
        }
        guard entries.count <= maxEntries else {
            throw SharedPackContributionValidationError.tooManyEntries(count: entries.count, maximum: maxEntries)
        }
        for (index, entry) in entries.enumerated() {
            let fp = entry.fingerprint.trimmingCharacters(in: .whitespacesAndNewlines)
            let lang = entry.targetLanguage.trimmingCharacters(in: .whitespacesAndNewlines)
            guard fp.count >= 8, fp.count <= 64,
                  fp.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }),
                  !lang.isEmpty, lang.count <= 32 else {
                throw SharedPackContributionValidationError.invalidFingerprint(entryIndex: index)
            }
            if (entry.title?.count ?? 0) > 240
                || (entry.artist?.count ?? 0) > 240
                || entry.lyricsKey.count > 320 {
                throw SharedPackContributionValidationError.fieldTooLong(entryIndex: index)
            }
            guard !entry.translations.isEmpty, entry.translations.count <= 400 else {
                throw SharedPackContributionValidationError.emptyTranslations(entryIndex: index)
            }
            for (key, value) in entry.translations {
                guard SharedLineKey.isHashed(key) else {
                    throw SharedPackContributionValidationError.unhashedLineKey(entryIndex: index)
                }
                let trimmedValue = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmedValue.isEmpty || trimmedValue.count > 600 {
                    throw SharedPackContributionValidationError.fieldTooLong(entryIndex: index)
                }
            }
        }
    }

    private static func nonEmpty(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}

/// Keys of a format-2 pack: a short SHA-256 of the original line instead of
/// the line itself. Lyris hashes the lines of the lyrics it is showing and
/// looks those up, so translations still land on the right lines, while the
/// pack itself does not carry the lyrics.
public enum SharedLineKey {
    public static let prefix = "h1:"
    static let hexLength = 16

    /// The key for one line, exactly as Lyris stores it (already trimmed).
    /// A key that is already hashed is returned unchanged.
    public static func key(for line: String) -> String {
        if isHashed(line) { return line }
        let hex = UpdateVerifier.sha256Hex(of: Data(line.utf8))
        return prefix + String(hex.prefix(hexLength))
    }

    public static func isHashed(_ key: String) -> Bool {
        guard key.hasPrefix(prefix) else { return false }
        let hex = key.dropFirst(prefix.count)
        return hex.count == hexLength && hex.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
    }

    /// `translations` with every key hashed. When a hashed and a plain key
    /// name the same line, the plain one wins.
    public static func hashed(_ translations: [String: String]) -> [String: String] {
        var result: [String: String] = [:]
        for (line, translation) in translations where isHashed(line) {
            result[line] = translation
        }
        for (line, translation) in translations where !isHashed(line) {
            result[key(for: line)] = translation
        }
        return result
    }
}

public enum SharedPackContributionValidationError: Error, Equatable, Sendable {
    case unsupportedFormatVersion(Int)
    case emptyEntries
    case tooManyEntries(count: Int, maximum: Int)
    case invalidFingerprint(entryIndex: Int)
    case emptyTranslations(entryIndex: Int)
    case unhashedLineKey(entryIndex: Int)
    case fieldTooLong(entryIndex: Int)
}

public struct SharedPackContributionResponse: Codable, Equatable, Sendable {
    public var ok: Bool
    public var status: String?
    public var addedCount: Int?
    public var prURL: String?
    public var portalURL: String?
    public var message: String?

    public init(
        ok: Bool,
        status: String? = nil,
        addedCount: Int? = nil,
        prURL: String? = nil,
        portalURL: String? = nil,
        message: String? = nil
    ) {
        self.ok = ok
        self.status = status
        self.addedCount = addedCount
        self.prURL = prURL
        self.portalURL = portalURL
        self.message = message
    }
}

/// Builds a concise, safe diagnostic string for unexpected non-JSON HTTP errors
/// returned by the contribution gateway or an intermediate edge/proxy.
public enum SharedPackTransportDiagnostic {
    public static func describeUnexpectedHTTP(
        statusCode: Int,
        cfRay: String?,
        body: Data
    ) -> String {
        var details: [String] = []
        if let ray = cfRay?.trimmingCharacters(in: .whitespacesAndNewlines), !ray.isEmpty {
            let shortRay = String(ray.prefix(32))
            details.append("ray: \(shortRay)")
        }
        if let snippet = safeBodySnippet(from: body), !snippet.isEmpty {
            details.append(snippet)
        }
        guard !details.isEmpty else {
            return "HTTP \(statusCode)"
        }
        return "HTTP \(statusCode)（\(details.joined(separator: " · "))）"
    }

    private static func safeBodySnippet(from data: Data) -> String? {
        guard !data.isEmpty else { return nil }
        let slice = data.prefix(2048)
        guard var text = String(data: slice, encoding: .utf8) else { return nil }

        // If Cloudflare/proxy returned an HTML error page, prefer its <title>
        // so the user sees "Error 1102" or "502 Bad Gateway" instead of markup.
        if let titleRange = text.range(of: "<title>", options: .caseInsensitive),
           let endRange = text.range(of: "</title>", options: .caseInsensitive, range: titleRange.upperBound..<text.endIndex) {
            text = String(text[titleRange.upperBound..<endRange.lowerBound])
        } else {
            // Strip any HTML tags safely.
            text = text.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        }

        // Collapse whitespace and strip anything that resembles a secret token.
        text = text.replacingOccurrences(
            of: "(?:gh[pou]_|github_pat_|Bearer\\s+)[A-Za-z0-9._-]+",
            with: "[redacted]",
            options: [.regularExpression, .caseInsensitive]
        )
        let compact = text
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !compact.isEmpty else { return nil }
        if compact.count <= 96 {
            return compact
        }
        return String(compact.prefix(96)) + "…"
    }
}

/// Ordered China-direct and global one-way `GET` URLs for the shared pack.
public enum SharedTranslationSourceResolver {
    public static let defaultGitHubRepo = "YIFO98/Lyris-Translations"
    public static let defaultBranch = "main"
    public static let defaultOfficialSiteBaseURL = "https://lyris.duyifo.com"
    /// Format 2. Lyris 2.1.0 reads `translations-pack.json` and does not
    /// understand hashed keys, so the new format lives under a new name and
    /// the old file is no longer published: 2.1.0 then reports that the
    /// pack is not available instead of importing songs it cannot show.
    public static let packFileName = "translations-pack-v2.json"
    public static let domesticMirrorPrefixes: [String] = [
        "https://ghfast.top/",
        "https://gh-proxy.com/",
    ]

    public static var repositoryWebURL: URL {
        URL(string: "https://github.com/\(defaultGitHubRepo)")!
    }

    /// Endpoint for opt-in, user-confirmed one-click sanitized pack contributions.
    /// Accepts `LYRIS_CONTRIBUTE_URL` in the environment (including `http://127.0.0.1`
    /// for local loopback tests) or `{configuredBaseURL ?? defaultOfficialSiteBaseURL}/api/contribute`.
    public static func contributeAPIURL(
        configuredBaseURL: String? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        if let override = environment["LYRIS_CONTRIBUTE_URL"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !override.isEmpty,
           let validated = try? UpdateSourceResolver.validateDownloadURL(override) {
            return validated
        }
        let baseRaw = configuredBaseURL?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let baseRaw, !baseRaw.isEmpty, let base = try? validatePackBaseURL(baseRaw) {
            return appendPath("api/contribute", to: base)
        }
        return URL(string: "\(defaultOfficialSiteBaseURL)/api/contribute")!
    }

    /// Web contribution page (with optional Cloudflare Turnstile verification)
    /// used when the edge API requests human verification.
    public static func contributePortalURL(configuredBaseURL: String? = nil) -> URL {
        let baseRaw = configuredBaseURL?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let baseRaw, !baseRaw.isEmpty, let base = try? validatePackBaseURL(baseRaw) {
            return appendPath("contribute.html", to: base)
        }
        return URL(string: "\(defaultOfficialSiteBaseURL)/contribute.html")!
    }

    public static func officialGitHubRawURL(
        repo: String = defaultGitHubRepo,
        branch: String = defaultBranch
    ) -> URL {
        URL(string: "https://raw.githubusercontent.com/\(repo)/\(branch)/\(packFileName)")!
    }

    /// Wraps an official `https://raw.githubusercontent.com/...` URL with
    /// domestic GitHub acceleration mirrors (`ghfast.top`, `gh-proxy.com`).
    public static func mirrorURLs(wrapping rawGitHubURL: URL) -> [URL] {
        guard rawGitHubURL.scheme?.lowercased() == "https",
              rawGitHubURL.host?.lowercased() == "raw.githubusercontent.com"
        else {
            return []
        }
        return domesticMirrorPrefixes.compactMap { prefix in
            URL(string: prefix + rawGitHubURL.absoluteString)
        }
    }

    /// Reads `LYRISUpdateBaseURL` from `Info.plist` or `LYRIS_UPDATE_BASE_URL`
    /// from the process environment when non-empty.
    public static func configuredBaseURL(
        bundle: Bundle = .main,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String? {
        if let plistValue = (bundle.object(forInfoDictionaryKey: "LYRISUpdateBaseURL") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !plistValue.isEmpty {
            return plistValue
        }
        if let envValue = environment["LYRIS_UPDATE_BASE_URL"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !envValue.isEmpty {
            return envValue
        }
        return nil
    }

    /// Ordered one-way `GET` candidate URLs for `packFileName`:
    /// 1) `{configuredBaseURL}/translations-pack-v2.json` (the project's own download site)
    /// 2) `https://raw.githubusercontent.com/YIFO98/Lyris-Translations/main/translations-pack-v2.json`
    /// 3) and 4) the same raw URL behind `ghfast.top` and `gh-proxy.com`
    public static func packURLs(
        configuredBaseURL: String? = nil,
        repo: String = defaultGitHubRepo,
        branch: String = defaultBranch
    ) -> [URL] {
        var urls: [URL] = []
        if let configured = configuredBaseURL,
           let base = try? validatePackBaseURL(configured) {
            urls.append(appendPath(packFileName, to: base))
        }
        let rawURL = officialGitHubRawURL(repo: repo, branch: branch)
        urls.append(rawURL)
        urls.append(contentsOf: mirrorURLs(wrapping: rawURL))
        return deduplicated(urls)
    }

    private static func validatePackBaseURL(_ raw: String) throws -> URL? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        for name in [packFileName, "translations-pack.json"] where trimmed.hasSuffix("/" + name) {
            trimmed.removeLast(("/" + name).count)
            break
        }
        return try UpdateSourceResolver.validateBaseURL(trimmed)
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

    private static func deduplicated(_ urls: [URL]) -> [URL] {
        var seen = Set<String>()
        var result: [URL] = []
        for url in urls where seen.insert(url.absoluteString).inserted {
            result.append(url)
        }
        return result
    }
}
