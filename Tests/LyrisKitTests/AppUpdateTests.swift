import Foundation
import XCTest
#if canImport(CryptoKit)
import CryptoKit
#endif
@testable import LyrisKit

final class AppUpdateTests: XCTestCase {
    override func tearDown() {
        L10n.language = .chinese
    }

    // MARK: - Semantic Version Parsing & Ordering

    func testSemanticVersionOrderingAndPrereleasePrecedence() throws {
        let v201 = try XCTUnwrap(UpdateVersion("2.0.1"))
        let v200 = try XCTUnwrap(UpdateVersion("2.0.0"))
        let beta10 = try XCTUnwrap(UpdateVersion("2.0.0-beta.10"))
        let beta2 = try XCTUnwrap(UpdateVersion("2.0.0-beta.2"))
        let beta1 = try XCTUnwrap(UpdateVersion("2.0.0-beta.1"))
        let alpha1 = try XCTUnwrap(UpdateVersion("2.0.0-alpha.1"))

        XCTAssertTrue(v201 > v200)
        XCTAssertTrue(v200 > beta10)
        XCTAssertTrue(beta10 > beta2)
        XCTAssertTrue(beta2 > beta1)
        XCTAssertTrue(beta1 > alpha1)

        // Leading "v" and "+build" metadata normalize cleanly.
        XCTAssertEqual(UpdateVersion("v2.0.1"), v201)
        XCTAssertEqual(UpdateVersion("V2.0.0-beta.2+arm64.1"), beta2)
        XCTAssertFalse(v200.isPrerelease)
        XCTAssertTrue(beta1.isPrerelease)
    }

    func testInvalidVersionsReturnNil() {
        for invalid in ["", "dev", "2.0", "2.0.0.1", "2.0.0-", "2.0.0-beta..1", "-1.0.0", "2.a.0"] {
            XCTAssertNil(UpdateVersion(invalid), "Expected nil for invalid version '\(invalid)'")
        }
    }

    func testUpgradeEligibilityRejectsDowngradesEqualsAndFilteredBetas() throws {
        let current = try XCTUnwrap(UpdateVersion("2.0.0"))
        let same = try XCTUnwrap(UpdateVersion("2.0.0"))
        let older = try XCTUnwrap(UpdateVersion("1.9.9"))
        let olderPre = try XCTUnwrap(UpdateVersion("2.0.0-beta.9"))
        let nextBeta = try XCTUnwrap(UpdateVersion("2.0.1-beta.1"))
        let nextStable = try XCTUnwrap(UpdateVersion("2.0.1"))

        XCTAssertFalse(same.isEligibleUpgrade(from: current, includeBeta: true))
        XCTAssertFalse(older.isEligibleUpgrade(from: current, includeBeta: true))
        XCTAssertFalse(olderPre.isEligibleUpgrade(from: current, includeBeta: true))

        // Beta excluded unless includeBeta == true.
        XCTAssertFalse(nextBeta.isEligibleUpgrade(from: current, includeBeta: false))
        XCTAssertTrue(nextBeta.isEligibleUpgrade(from: current, includeBeta: true))
        XCTAssertTrue(nextStable.isEligibleUpgrade(from: current, includeBeta: false))
    }

    // MARK: - Feed Parsing (Dual-Channel + Flat Fallback)

    func testDualChannelFeedSelectionAndBetaFiltering() throws {
        let json = """
        {
          "stable": {
            "version": "2.0.1",
            "publishedAt": "2026-12-10T08:00:00Z",
            "notesZh": "正式版修复",
            "notesEn": "Stable fixes",
            "primaryZipURL": "https://mirror.example.com/Lyris-2.0.1.zip",
            "githubZipURL": "https://github.com/YIFO98/Lyris/releases/download/v2.0.1/Lyris-2.0.1.zip",
            "size": 1024,
            "sha256": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
            "ed25519": "c2ln"
          },
          "beta": {
            "version": "2.1.0-beta.1",
            "publishedAt": "2026-12-12T08:00:00Z",
            "notesZh": "测试版新特性",
            "notesEn": "Beta features",
            "githubZipURL": "https://github.com/YIFO98/Lyris/releases/download/v2.1.0-beta.1/Lyris-2.1.0-beta.1.zip",
            "size": 2048,
            "sha256": "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
          }
        }
        """
        let feed = try JSONDecoder().decode(UpdateFeed.self, from: Data(json.utf8))

        let stablePick = try XCTUnwrap(feed.candidateRelease(currentVersion: "2.0.0", includeBeta: false))
        XCTAssertEqual(stablePick.version, "2.0.1")
        XCTAssertEqual(stablePick.localizedNotes, "正式版修复")
        L10n.language = .english
        XCTAssertEqual(stablePick.localizedNotes, "Stable fixes")

        let betaPick = try XCTUnwrap(feed.candidateRelease(currentVersion: "2.0.0", includeBeta: true))
        XCTAssertEqual(betaPick.version, "2.1.0-beta.1")

        // Equal or newer current version yields nil (no downgrade).
        XCTAssertNil(feed.candidateRelease(currentVersion: "2.0.1", includeBeta: false))
        XCTAssertNil(feed.candidateRelease(currentVersion: "2.2.0", includeBeta: true))
    }

    func testFlatSingleReleaseFeedFallbackAndEmptyJSONRejection() throws {
        let flatJSON = """
        {
          "version": "v2.0.2",
          "publishedAt": "2026-12-12T10:00:00Z",
          "notesZh": "直连自动更新",
          "notesEn": "Direct auto-update",
          "primaryZipURL": "https://pages.example.dev/Lyris-2.0.2.zip",
          "githubZipURL": "https://github.com/YIFO98/Lyris/releases/download/v2.0.2/Lyris-2.0.2.zip",
          "size": 4096,
          "sha256": "CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC",
          "ed25519": ""
        }
        """
        let feed = try JSONDecoder().decode(UpdateFeed.self, from: Data(flatJSON.utf8))
        XCTAssertEqual(feed.stable?.version, "2.0.2")
        XCTAssertNil(feed.beta)
        XCTAssertNil(feed.stable?.ed25519)
        XCTAssertEqual(
            feed.stable?.sha256,
            "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
        )

        // Captive portal empty JSON object must fail decoding instead of pretending up-to-date.
        XCTAssertThrowsError(try JSONDecoder().decode(UpdateFeed.self, from: Data("{}".utf8)))
    }

    // MARK: - Multi-Source Fallback Order & URL Security

    func testSourceResolverOrderAndHTTPNonLoopbackRejection() throws {
        // Non-loopback HTTP must be strictly rejected.
        XCTAssertThrowsError(try UpdateSourceResolver.validateBaseURL("http://remote-mirror.example.com")) { error in
            XCTAssertEqual(
                error as? UpdateSourceResolver.URLValidationError,
                .insecureHTTP("http://remote-mirror.example.com")
            )
        }
        XCTAssertThrowsError(try UpdateSourceResolver.validateBaseURL("http://192.168.1.20:8080"))
        XCTAssertThrowsError(try UpdateSourceResolver.validateBaseURL("ftp://files.example.com"))

        // Loopback HTTP is permitted for local QA & testing.
        let local1 = try XCTUnwrap(try UpdateSourceResolver.validateBaseURL("http://127.0.0.1:8765/"))
        XCTAssertEqual(local1.absoluteString, "http://127.0.0.1:8765")
        let local2 = try XCTUnwrap(try UpdateSourceResolver.validateBaseURL("http://localhost:9000/latest.json"))
        XCTAssertEqual(local2.absoluteString, "http://localhost:9000")

        // Ordered 4-tier feed fallback list:
        // 1) User custom -> 2) Info.plist base -> 3) Official GitHub -> 4) ghfast.top & gh-proxy.com
        let feeds = UpdateSourceResolver.feedURLs(
            customBaseURL: "https://custom.example.com/lyris/",
            configuredBaseURL: "https://pages.example.dev"
        )
        XCTAssertEqual(feeds.map(\.absoluteString), [
            "https://custom.example.com/lyris/latest.json",
            "https://pages.example.dev/latest.json",
            "https://github.com/YIFO98/Lyris/releases/latest/download/latest.json",
            "https://ghfast.top/https://github.com/YIFO98/Lyris/releases/latest/download/latest.json",
            "https://gh-proxy.com/https://github.com/YIFO98/Lyris/releases/latest/download/latest.json",
        ])

        let release = UpdateRelease(
            version: "2.0.3",
            primaryZipURL: "https://pages.example.dev/Lyris-2.0.3.zip",
            githubZipURL: "https://github.com/YIFO98/Lyris/releases/download/v2.0.3/Lyris-2.0.3.zip",
            size: 512,
            sha256: String(repeating: "d", count: 64)
        )
        let zips = UpdateSourceResolver.zipURLs(
            for: release,
            customBaseURL: "http://127.0.0.1:8765",
            configuredBaseURL: "https://pages.example.dev"
        )
        XCTAssertEqual(zips.map(\.absoluteString), [
            "http://127.0.0.1:8765/Lyris-2.0.3.zip",
            "https://pages.example.dev/Lyris-2.0.3.zip",
            "https://github.com/YIFO98/Lyris/releases/download/v2.0.3/Lyris-2.0.3.zip",
            "https://ghfast.top/https://github.com/YIFO98/Lyris/releases/download/v2.0.3/Lyris-2.0.3.zip",
            "https://gh-proxy.com/https://github.com/YIFO98/Lyris/releases/download/v2.0.3/Lyris-2.0.3.zip",
        ])
    }

    // MARK: - Unsigned Build Source Policy & SHA-256

    func testUnsignedBuildPermitsOnlyOfficialGitHubAndLoopbackWithMatchingSHA256() throws {
        let archive = Data("Lyris-unsigned-test-archive-payload".utf8)
        let sha = UpdateVerifier.sha256Hex(of: archive)
        let release = UpdateRelease(
            version: "2.0.4",
            githubZipURL: "https://github.com/YIFO98/Lyris/releases/download/v2.0.4/Lyris-2.0.4.zip",
            size: archive.count,
            sha256: sha,
            ed25519: nil
        )

        // Official GitHub repo & loopback succeed when publicKeyBase64 is empty.
        XCTAssertNoThrow(try UpdateVerifier.verify(
            data: archive,
            release: release,
            sourceURL: URL(string: "https://github.com/YIFO98/Lyris/releases/download/v2.0.4/Lyris-2.0.4.zip")!,
            publicKeyBase64: ""
        ))
        XCTAssertNoThrow(try UpdateVerifier.verify(
            data: archive,
            release: release,
            sourceURL: URL(string: "http://127.0.0.1:8080/Lyris-2.0.4.zip")!,
            publicKeyBase64: nil
        ))

        // Unverified mirrors or other GitHub repos MUST be rejected when publicKeyBase64 is empty.
        let mirrorURL = URL(string: "https://ghfast.top/https://github.com/YIFO98/Lyris/releases/download/v2.0.4/Lyris-2.0.4.zip")!
        XCTAssertThrowsError(try UpdateVerifier.verify(
            data: archive,
            release: release,
            sourceURL: mirrorURL,
            publicKeyBase64: ""
        )) { error in
            XCTAssertEqual(
                error as? UpdateVerificationError,
                .untrustedMirrorForUnsignedBuild(mirrorURL.absoluteString)
            )
        }

        let otherRepoURL = URL(string: "https://github.com/OtherOwner/Lyris/releases/download/v2.0.4/Lyris-2.0.4.zip")!
        XCTAssertThrowsError(try UpdateVerifier.verify(
            data: archive,
            release: release,
            sourceURL: otherRepoURL,
            publicKeyBase64: ""
        )) { error in
            XCTAssertEqual(
                error as? UpdateVerificationError,
                .untrustedMirrorForUnsignedBuild(otherRepoURL.absoluteString)
            )
        }
    }

    // MARK: - CryptoKit Ed25519 + SHA-256 Verification & Tamper Rejection

    #if canImport(CryptoKit)
    func testEd25519AndSHA256VerificationAndTamperRejection() throws {
        let privateKey = Curve25519.Signing.PrivateKey()
        let publicKeyB64 = privateKey.publicKey.rawRepresentation.base64EncodedString()

        let zipBytes = Data("PK\u{03}\u{04}-mock-signed-lyris-2.0.5-bundle-bytes".utf8)
        let sha = UpdateVerifier.sha256Hex(of: zipBytes)
        let payload = UpdateVerifier.canonicalPayload(version: "2.0.5", sha256: sha, size: zipBytes.count)
        XCTAssertEqual(payload, "lyris-update-v1\n2.0.5\n\(sha)\n\(zipBytes.count)")

        let signatureB64 = try privateKey.signature(for: Data(payload.utf8)).base64EncodedString()

        let signedRelease = UpdateRelease(
            version: "2.0.5",
            primaryZipURL: "https://pages.example.dev/Lyris-2.0.5.zip",
            githubZipURL: "https://github.com/YIFO98/Lyris/releases/download/v2.0.5/Lyris-2.0.5.zip",
            size: zipBytes.count,
            sha256: sha,
            ed25519: signatureB64
        )

        // Valid signature allows domestic mirror & Cloudflare Pages sources.
        let mirrorSource = URL(string: "https://ghfast.top/https://github.com/YIFO98/Lyris/releases/download/v2.0.5/Lyris-2.0.5.zip")!
        XCTAssertNoThrow(try UpdateVerifier.verify(
            data: zipBytes,
            release: signedRelease,
            sourceURL: mirrorSource,
            publicKeyBase64: publicKeyB64
        ))

        // 1. Tampered archive content (same byte length, 1 byte altered) -> SHA-256 mismatch.
        var corruptedBytes = zipBytes
        corruptedBytes[corruptedBytes.count - 1] ^= 0xFF
        XCTAssertThrowsError(try UpdateVerifier.verify(
            data: corruptedBytes,
            release: signedRelease,
            sourceURL: mirrorSource,
            publicKeyBase64: publicKeyB64
        )) { error in
            guard case .sha256Mismatch = error as? UpdateVerificationError else {
                return XCTFail("Expected sha256Mismatch, got \(error)")
            }
        }

        // 2. Truncated archive -> size mismatch.
        XCTAssertThrowsError(try UpdateVerifier.verify(
            data: zipBytes.dropLast(),
            release: signedRelease,
            sourceURL: mirrorSource,
            publicKeyBase64: publicKeyB64
        )) { error in
            XCTAssertEqual(
                error as? UpdateVerificationError,
                .sizeMismatch(expected: zipBytes.count, actual: zipBytes.count - 1)
            )
        }

        // 3. Tampered manifest version without re-signing -> invalidSignature.
        var tamperedVersionRelease = signedRelease
        tamperedVersionRelease.version = "2.0.6"
        XCTAssertThrowsError(try UpdateVerifier.verify(
            data: zipBytes,
            release: tamperedVersionRelease,
            sourceURL: mirrorSource,
            publicKeyBase64: publicKeyB64
        )) { error in
            XCTAssertEqual(error as? UpdateVerificationError, .invalidSignature)
        }

        // 4. Wrong public key -> invalidSignature.
        let wrongKeyB64 = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString()
        XCTAssertThrowsError(try UpdateVerifier.verify(
            data: zipBytes,
            release: signedRelease,
            sourceURL: mirrorSource,
            publicKeyBase64: wrongKeyB64
        )) { error in
            XCTAssertEqual(error as? UpdateVerificationError, .invalidSignature)
        }

        // 5. Missing signature when public key is configured -> missingSignature.
        var unsignedRelease = signedRelease
        unsignedRelease.ed25519 = nil
        XCTAssertThrowsError(try UpdateVerifier.verify(
            data: zipBytes,
            release: unsignedRelease,
            sourceURL: mirrorSource,
            publicKeyBase64: publicKeyB64
        )) { error in
            XCTAssertEqual(error as? UpdateVerificationError, .missingSignature)
        }
    }
    #endif

    // MARK: - HTTP 404 Distinction & GitHub Releases Tag Fallback

    func testGitHubReleasesFallbackEvaluatesEmptyLegacyDraftBetaAndManifestAssets() throws {
        let current = try XCTUnwrap(UpdateVersion("2.0.0"))

        // 1. Empty release list -> upToDate.
        XCTAssertEqual(
            try GitHubReleasesFallback.evaluate(
                releasesData: Data("[]".utf8),
                current: current,
                includeBeta: true
            ),
            .upToDate
        )

        // 2. Existing repo state: v2.0.0 + v2.0.0-beta.2 + v1.0.0 without latest.json -> upToDate.
        let legacyReleasesJSON = """
        [
          {
            "tag_name": "v2.0.0",
            "draft": false,
            "prerelease": false,
            "assets": [
              {
                "name": "Lyris-2.0.0.zip",
                "browser_download_url": "https://github.com/YIFO98/Lyris/releases/download/v2.0.0/Lyris-2.0.0.zip"
              }
            ]
          },
          {
            "tag_name": "v2.0.0-beta.2",
            "draft": false,
            "prerelease": true,
            "assets": []
          },
          {
            "tag_name": "v1.0.0",
            "draft": false,
            "prerelease": false
          }
        ]
        """
        XCTAssertEqual(
            try GitHubReleasesFallback.evaluate(
                releasesData: Data(legacyReleasesJSON.utf8),
                current: current,
                includeBeta: true
            ),
            .upToDate
        )

        // 3. Draft v2.1.0 (even with latest.json) or newer v2.0.1 tag whose latest.json
        //    asset has not been uploaded yet -> upToDate.
        let pendingUploadOrDraftJSON = """
        [
          {
            "tag_name": "v2.1.0",
            "draft": true,
            "prerelease": false,
            "assets": [
              {
                "name": "latest.json",
                "browser_download_url": "https://github.com/YIFO98/Lyris/releases/download/v2.1.0/latest.json"
              }
            ]
          },
          {
            "tag_name": "v2.0.1",
            "draft": false,
            "prerelease": false,
            "assets": [
              {
                "name": "Lyris-2.0.1.zip",
                "browser_download_url": "https://github.com/YIFO98/Lyris/releases/download/v2.0.1/Lyris-2.0.1.zip"
              }
            ]
          }
        ]
        """
        XCTAssertEqual(
            try GitHubReleasesFallback.evaluate(
                releasesData: Data(pendingUploadOrDraftJSON.utf8),
                current: current,
                includeBeta: false
            ),
            .upToDate
        )

        // 4. Newer beta release carrying latest.json on official GitHub:
        //    ignored when includeBeta == false, resolved when includeBeta == true.
        let betaWithManifestJSON = """
        [
          {
            "tag_name": "v2.1.0-beta.1",
            "draft": false,
            "prerelease": true,
            "assets": [
              {
                "name": "latest.json",
                "browser_download_url": "https://github.com/YIFO98/Lyris/releases/download/v2.1.0-beta.1/latest.json"
              }
            ]
          }
        ]
        """
        XCTAssertEqual(
            try GitHubReleasesFallback.evaluate(
                releasesData: Data(betaWithManifestJSON.utf8),
                current: current,
                includeBeta: false
            ),
            .upToDate
        )
        XCTAssertEqual(
            try GitHubReleasesFallback.evaluate(
                releasesData: Data(betaWithManifestJSON.utf8),
                current: current,
                includeBeta: true
            ),
            .newerManifestURL(
                URL(string: "https://github.com/YIFO98/Lyris/releases/download/v2.1.0-beta.1/latest.json")!
            )
        )

        // 5. Asset URL pointing outside official github.com/<repo>/ is rejected.
        let untrustedAssetHost = [
            GitHubReleaseSummary(
                tagName: "v2.2.0",
                draft: false,
                prerelease: false,
                assets: [
                    .init(
                        name: "latest.json",
                        browserDownloadURL: "https://evil.example.com/YIFO98/Lyris/latest.json"
                    ),
                ]
            ),
        ]
        XCTAssertEqual(
            GitHubReleasesFallback.evaluate(
                releases: untrustedAssetHost,
                current: current,
                includeBeta: false
            ),
            .upToDate
        )
    }

    func testCustomSource404SurfacesClearCustomMessageInsteadOfUpToDate() async throws {
        let preflightResult = UpdateFeedChecker.preflight(
            customBaseURL: "http://127.0.0.1:19876",
            configuredBaseURL: nil,
            publicKeyBase64: ""
        )
        guard case .success(let preflight) = preflightResult else {
            return XCTFail("Expected loopback preflight to succeed, got \(preflightResult)")
        }

        L10n.language = .chinese
        let zhOutcome = try await UpdateFeedChecker.check(
            preflight: preflight,
            currentVersion: "2.0.0",
            includeBeta: false,
            fetchFeed: { _ in
                throw UpdateTransportError.httpStatus(404)
            },
            fetchReleasesAPI: { _ in
                XCTFail("Secondary GitHub Releases API must not run when user customBaseURL 404s")
                return Data("[]".utf8)
            }
        )
        XCTAssertEqual(
            zhOutcome,
            .failed("自定义更新源未找到更新清单（latest.json，HTTP 404），请检查地址。")
        )

        L10n.language = .english
        let enOutcome = try await UpdateFeedChecker.check(
            preflight: preflight,
            currentVersion: "2.0.0",
            includeBeta: false,
            fetchFeed: { _ in
                throw UpdateTransportError.httpStatus(404)
            },
            fetchReleasesAPI: { _ in
                XCTFail("Secondary GitHub Releases API must not run when user customBaseURL 404s")
                return Data("[]".utf8)
            }
        )
        XCTAssertEqual(
            enOutcome,
            .failed("Update manifest (latest.json) was not found at the custom source (HTTP 404). Please check the URL.")
        )
    }

    func testBuiltInSource404ResolvesToUpToDateViaGitHubReleasesAPIOrOfficialGitHub404() async throws {
        let preflightResult = UpdateFeedChecker.preflight(
            customBaseURL: "",
            configuredBaseURL: nil,
            publicKeyBase64: ""
        )
        guard case .success(let preflight) = preflightResult else {
            return XCTFail("Expected built-in preflight to succeed, got \(preflightResult)")
        }

        // Case A: Built-in official GitHub latest.json returns 404, and GitHub Releases API
        // confirms only v2.0.0 / v2.0.0-beta.2 exist without latest.json -> .upToDate.
        let apiPayload = Data("""
        [
          { "tag_name": "v2.0.0", "draft": false, "prerelease": false, "assets": [] },
          { "tag_name": "v2.0.0-beta.2", "draft": false, "prerelease": true, "assets": [] }
        ]
        """.utf8)

        let outcomeWithAPI = try await UpdateFeedChecker.check(
            preflight: preflight,
            currentVersion: "2.0.0",
            includeBeta: false,
            fetchFeed: { url in
                XCTAssertEqual(
                    url.absoluteString,
                    "https://github.com/YIFO98/Lyris/releases/latest/download/latest.json"
                )
                throw UpdateTransportError.httpStatus(404)
            },
            fetchReleasesAPI: { apiURL in
                XCTAssertEqual(
                    apiURL.absoluteString,
                    "https://api.github.com/repos/YIFO98/Lyris/releases?per_page=10"
                )
                return apiPayload
            }
        )
        XCTAssertEqual(outcomeWithAPI, .upToDate)

        // Case B: Official GitHub latest.json returns 404 AND secondary GitHub API is
        // rate-limited (HTTP 403) or returns 404 -> still .upToDate (no raw HTTP 404 error).
        let outcomeWhenAPIRateLimited = try await UpdateFeedChecker.check(
            preflight: preflight,
            currentVersion: "2.0.0",
            includeBeta: false,
            fetchFeed: { _ in
                throw UpdateTransportError.httpStatus(404)
            },
            fetchReleasesAPI: { _ in
                throw UpdateTransportError.httpStatus(403)
            }
        )
        XCTAssertEqual(outcomeWhenAPIRateLimited, .upToDate)

        // Case C: Genuine offline / server 503 error (not 404) must still report .failed.
        let offlineOutcome = try await UpdateFeedChecker.check(
            preflight: preflight,
            currentVersion: "2.0.0",
            includeBeta: false,
            fetchFeed: { _ in
                throw UpdateTransportError.httpStatus(503)
            },
            fetchReleasesAPI: { _ in
                XCTFail("Releases API fallback should only run on feed 404")
                return Data("[]".utf8)
            }
        )
        XCTAssertEqual(offlineOutcome, .failed("更新源返回 HTTP 503。"))
    }

    #if canImport(CryptoKit)
    func testThirdPartyMirror404RequiresOfficialConfirmationAndBetaManifestUpgrades() async throws {
        let privateKey = Curve25519.Signing.PrivateKey()
        let publicKeyB64 = privateKey.publicKey.rawRepresentation.base64EncodedString()

        let preflightResult = UpdateFeedChecker.preflight(
            customBaseURL: "",
            configuredBaseURL: nil,
            publicKeyBase64: publicKeyB64
        )
        guard case .success(let preflight) = preflightResult else {
            return XCTFail("Expected signed preflight to succeed")
        }

        // 1. Official GitHub times out (HTTP 504 / network error), third-party mirror returns 404,
        //    AND official api.github.com ALSO fails -> must NOT trust unauthenticated mirror 404 alone.
        let unconfirmedMirror404 = try await UpdateFeedChecker.check(
            preflight: preflight,
            currentVersion: "2.0.0",
            includeBeta: false,
            fetchFeed: { url in
                if url.host == "github.com" {
                    throw URLError(.timedOut)
                }
                throw UpdateTransportError.httpStatus(404)
            },
            fetchReleasesAPI: { _ in
                throw URLError(.timedOut)
            }
        )
        if case .failed = unconfirmedMirror404 {
            // Expected: unauthenticated mirror 404 without official GitHub/API confirmation fails closed.
        } else {
            XCTFail("Expected .failed when only third-party mirrors returned 404, got \(unconfirmedMirror404)")
        }

        // 2. Stable /releases/latest/download/latest.json returns 404, but api.github.com reveals
        //    a newer signed beta release with latest.json when includeBeta == true -> .available.
        let zipBytes = Data("signed-beta-2.1.0-beta.1".utf8)
        let sha = UpdateVerifier.sha256Hex(of: zipBytes)
        let payload = UpdateVerifier.canonicalPayload(version: "2.1.0-beta.1", sha256: sha, size: zipBytes.count)
        let sig = try privateKey.signature(for: Data(payload.utf8)).base64EncodedString()
        let betaManifestURL = "https://github.com/YIFO98/Lyris/releases/download/v2.1.0-beta.1/latest.json"
        let betaFeedJSON = Data("""
        {
          "beta": {
            "version": "2.1.0-beta.1",
            "githubZipURL": "https://github.com/YIFO98/Lyris/releases/download/v2.1.0-beta.1/Lyris-2.1.0-beta.1.zip",
            "size": \(zipBytes.count),
            "sha256": "\(sha)",
            "ed25519": "\(sig)"
          }
        }
        """.utf8)
        let releasesAPIJSON = Data("""
        [
          {
            "tag_name": "v2.1.0-beta.1",
            "draft": false,
            "prerelease": true,
            "assets": [
              { "name": "latest.json", "browser_download_url": "\(betaManifestURL)" }
            ]
          }
        ]
        """.utf8)

        let betaOutcome = try await UpdateFeedChecker.check(
            preflight: preflight,
            currentVersion: "2.0.0",
            includeBeta: true,
            fetchFeed: { url in
                if url.absoluteString == betaManifestURL {
                    return betaFeedJSON
                }
                throw UpdateTransportError.httpStatus(404)
            },
            fetchReleasesAPI: { _ in
                releasesAPIJSON
            }
        )
        guard case .available(let found) = betaOutcome else {
            return XCTFail("Expected .available for signed beta manifest, got \(betaOutcome)")
        }
        XCTAssertEqual(found.version, "2.1.0-beta.1")
    }
    #endif

    func testUpdatePromptPolicyAutoCheckTimingAndSleepDelay() {
        let interval: TimeInterval = 24 * 60 * 60
        let base = Date(timeIntervalSince1970: 1_800_000_000)

        // Never checked before -> due when autoCheck is enabled, not due when disabled.
        XCTAssertTrue(UpdatePromptPolicy.shouldAutoCheck(autoCheckEnabled: true, lastCheckedAt: nil, now: base, interval: interval))
        XCTAssertFalse(UpdatePromptPolicy.shouldAutoCheck(autoCheckEnabled: false, lastCheckedAt: nil, now: base, interval: interval))

        // Within 24h -> not due; at or after 24h -> due.
        let twelveHoursAgo = base.addingTimeInterval(-12 * 3600)
        XCTAssertFalse(UpdatePromptPolicy.shouldAutoCheck(autoCheckEnabled: true, lastCheckedAt: twelveHoursAgo, now: base, interval: interval))
        let twentyFourHoursAgo = base.addingTimeInterval(-interval)
        XCTAssertTrue(UpdatePromptPolicy.shouldAutoCheck(autoCheckEnabled: true, lastCheckedAt: twentyFourHoursAgo, now: base, interval: interval))

        // Far-future clock skew (> interval ahead) must not permanently lock out auto-checks.
        let twoDaysInFuture = base.addingTimeInterval(2 * interval)
        XCTAssertTrue(UpdatePromptPolicy.shouldAutoCheck(autoCheckEnabled: true, lastCheckedAt: twoDaysInFuture, now: base, interval: interval))

        // Sleep step caps at maxSleepStep (1h) so waking from lid sleep catches up promptly.
        XCTAssertEqual(
            UpdatePromptPolicy.nextSleepDelay(lastCheckedAt: twelveHoursAgo, now: base, interval: interval, minimumDelay: 60, maxSleepStep: 3600),
            3600
        )
        // Near due time: sleeps the exact remaining time (down to minimumDelay).
        let almostDue = base.addingTimeInterval(-(interval - 300))
        XCTAssertEqual(
            UpdatePromptPolicy.nextSleepDelay(lastCheckedAt: almostDue, now: base, interval: interval, minimumDelay: 60, maxSleepStep: 3600),
            300
        )
        // Already overdue: clamps to minimumDelay.
        XCTAssertEqual(
            UpdatePromptPolicy.nextSleepDelay(lastCheckedAt: twentyFourHoursAgo, now: base, interval: interval, minimumDelay: 60, maxSleepStep: 3600),
            60
        )
    }

    func testUpdatePromptPolicyDeduplicatesSessionAndRespectsSkip() {
        let v231 = UpdateRelease(version: "2.3.1", size: 100, sha256: String(repeating: "a", count: 64))
        let v232 = UpdateRelease(version: "2.3.2", size: 100, sha256: String(repeating: "b", count: 64))

        // First sighting of an unskipped version -> present reminder window.
        XCTAssertTrue(UpdatePromptPolicy.shouldPresentPrompt(release: v231, skippedVersion: "", promptedVersionThisSession: nil))

        // Same version already prompted or dismissed this session -> do not nag again.
        XCTAssertFalse(UpdatePromptPolicy.shouldPresentPrompt(release: v231, skippedVersion: "", promptedVersionThisSession: "2.3.1"))

        // A newer release arrives while the app is still running -> prompt for the new version.
        XCTAssertTrue(UpdatePromptPolicy.shouldPresentPrompt(release: v232, skippedVersion: "", promptedVersionThisSession: "2.3.1"))

        // Explicitly skipped version -> never prompt.
        XCTAssertFalse(UpdatePromptPolicy.shouldPresentPrompt(release: v231, skippedVersion: "2.3.1", promptedVersionThisSession: nil))
        XCTAssertTrue(UpdatePromptPolicy.shouldPresentPrompt(release: v232, skippedVersion: "2.3.1", promptedVersionThisSession: nil))
    }
}
