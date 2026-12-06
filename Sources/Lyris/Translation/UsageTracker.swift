import Foundation
import LyrisKit
import Observation

/// Counts what API translation costs and how often the archive saved a
/// call. Stored in `usage.json` next to the lyrics.
@MainActor
@Observable
final class UsageTracker {
    private(set) var ledger: UsageLedger

    @ObservationIgnored private let url: URL
    @ObservationIgnored private let preferences: Preferences

    init(directory: URL, preferences: Preferences) {
        url = directory.appendingPathComponent("usage.json")
        self.preferences = preferences
        ledger = UsageLedger.load(from: url)
    }

    func recordTranslation(identity: String, usage: TokenUsage?) {
        let model = TranslationIdentity.model(of: identity) ?? identity
        ledger.record(
            service: TranslationIdentity.serviceName(of: identity),
            model: model,
            usage: usage,
            price: preferences.price(for: model)
        )
        ledger.save(to: url)
    }

    func recordArchiveHit() {
        ledger.recordArchiveHit()
        ledger.save(to: url)
    }

    func reset() {
        ledger = UsageLedger()
        ledger.save(to: url)
    }
}
