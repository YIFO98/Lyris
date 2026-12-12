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
}
