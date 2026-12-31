import Foundation

/// Price per million tokens, in US dollars unless the user entered it in
/// another currency (DeepSeek and the Qwen China site list yuan).
public struct ModelPrice: Equatable, Codable, Sendable {
    public var inputPerMillion: Double
    public var outputPerMillion: Double
    public var currency: Currency = .usd

    public init(inputPerMillion: Double, outputPerMillion: Double, currency: Currency = .usd) {
        self.inputPerMillion = inputPerMillion
        self.outputPerMillion = outputPerMillion
        self.currency = currency
    }

    // Prices saved before round 5 have no currency: they were dollars.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        inputPerMillion = try container.decode(Double.self, forKey: .inputPerMillion)
        outputPerMillion = try container.decode(Double.self, forKey: .outputPerMillion)
        currency = (try? container.decodeIfPresent(Currency.self, forKey: .currency)) ?? .usd
    }

    /// Cost in the price's own currency.
    public func cost(of usage: TokenUsage) -> Double {
        (Double(usage.inputTokens) * inputPerMillion + Double(usage.outputTokens) * outputPerMillion) / 1_000_000
    }

    public func dollars(for usage: TokenUsage, rates: ExchangeRates) -> Double {
        rates.toDollars(cost(of: usage), from: currency)
    }
}

/// List prices of the default models and their common siblings, for a
/// rough cost estimate. Users can override any of them in Settings.
public enum ModelPricing {
    /// When the prices below were read from the services' price pages.
    public static let checkedOn = "2026-12-31"

    /// Official price pages, to check the built-in list against.
    public static let pricePages: [(service: String, url: URL)] = [
        ("DeepSeek", URL(string: "https://api-docs.deepseek.com/quick_start/pricing")!),
        (tr("通义千问", "Qwen"), URL(string: "https://www.alibabacloud.com/help/en/model-studio/model-pricing")!),
        ("Gemini", URL(string: "https://aistudio.google.com/docs/pricing")!),
        ("OpenAI", URL(string: "https://developers.openai.com/api/docs/pricing")!),
        ("Claude", URL(string: "https://platform.claude.com/docs/en/about-claude/pricing")!),
    ]

    private struct Entry {
        var prefix: String
        var price: ModelPrice
        /// The price applies before this date only.
        var until: Date?
    }

    private static func day(_ text: String) -> Date {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate]
        return formatter.date(from: text) ?? .distantFuture
    }

    // Longer prefixes first, so "gemini-3.1-flash-lite" is not read as
    // "gemini-3.1-flash".
    private static let entries: [Entry] = [
        // https://api-docs.deepseek.com/quick_start/pricing — peak-hour
        // rates; off-peak hours cost half.
        Entry(prefix: "deepseek-v4-pro", price: .init(inputPerMillion: 1.32, outputPerMillion: 3.96)),
        Entry(prefix: "deepseek-v4-flash", price: .init(inputPerMillion: 0.30, outputPerMillion: 1.20)),
        Entry(prefix: "deepseek-flash", price: .init(inputPerMillion: 0.30, outputPerMillion: 1.20)),
        // https://www.alibabacloud.com/help/en/model-studio/model-pricing
        // Singapore, requests under 256K input tokens.
        Entry(prefix: "qwen-plus", price: .init(inputPerMillion: 0.40, outputPerMillion: 1.20)),
        // https://aistudio.google.com/docs/pricing (checked 2026-12-31)
        // Gemini 4 family (retired Argon routes to Carbon at Carbon rates).
        Entry(prefix: "gemini-4-carbon", price: .init(inputPerMillion: 4.00, outputPerMillion: 20.00)),
        Entry(prefix: "gemini-4-argon", price: .init(inputPerMillion: 4.00, outputPerMillion: 20.00)),
        Entry(prefix: "gemini-4-neon", price: .init(inputPerMillion: 3.00, outputPerMillion: 15.00)),
        Entry(prefix: "gemini-4-helium", price: .init(inputPerMillion: 1.50, outputPerMillion: 7.50)),
        Entry(prefix: "gemini-helium", price: .init(inputPerMillion: 1.50, outputPerMillion: 7.50)),
        Entry(prefix: "gemini-4-hydrogen", price: .init(inputPerMillion: 1.50, outputPerMillion: 7.50)),
        // Gemini 3.8 Flash has an introductory price until the end of 2026.
        Entry(prefix: "gemini-3.8-flash", price: .init(inputPerMillion: 0.75, outputPerMillion: 3.75), until: day("2027-01-01")),
        Entry(prefix: "gemini-3.8-flash", price: .init(inputPerMillion: 1.50, outputPerMillion: 7.50)),
        Entry(prefix: "gemini-3.5-flash", price: .init(inputPerMillion: 1.50, outputPerMillion: 9.00)),
        Entry(prefix: "gemini-3.1-flash-lite", price: .init(inputPerMillion: 0.25, outputPerMillion: 1.50)),
        Entry(prefix: "gemini-2.5-flash-lite", price: .init(inputPerMillion: 0.10, outputPerMillion: 0.40)),
        // https://platform.claude.com/docs/en/about-claude/pricing
        Entry(prefix: "claude-fable-5-2", price: .init(inputPerMillion: 8, outputPerMillion: 40)),
        Entry(prefix: "claude-opus-5-5", price: .init(inputPerMillion: 4, outputPerMillion: 20)),
        Entry(prefix: "claude-sonnet-5-5", price: .init(inputPerMillion: 2, outputPerMillion: 10)),
        // Prompts of 100K tokens or fewer, which covers any song.
        Entry(prefix: "claude-haiku-5-5", price: .init(inputPerMillion: 0.10, outputPerMillion: 0.50)),
        // https://developers.openai.com/api/docs/pricing (checked 2026-12-31)
        Entry(prefix: "gpt-6.3-astra", price: .init(inputPerMillion: 8.00, outputPerMillion: 40.00)),
        Entry(prefix: "gpt-6.2-astra", price: .init(inputPerMillion: 8.00, outputPerMillion: 40.00)),
        Entry(prefix: "gpt-6.2-sol", price: .init(inputPerMillion: 2.00, outputPerMillion: 10.00)),
        Entry(prefix: "gpt-6.1-sol", price: .init(inputPerMillion: 2.00, outputPerMillion: 10.00)),
        Entry(prefix: "gpt-6.1-terra", price: .init(inputPerMillion: 1.00, outputPerMillion: 5.00)),
        Entry(prefix: "gpt-6-sol", price: .init(inputPerMillion: 2.00, outputPerMillion: 10.00)),
        Entry(prefix: "gpt-6-luna", price: .init(inputPerMillion: 0.10, outputPerMillion: 0.50)),
        // https://developers.openai.com/api/docs/models/gpt-5.4-mini (checked 2026-12-19)
        Entry(prefix: "gpt-5.5", price: .init(inputPerMillion: 5.00, outputPerMillion: 30.00)),
        Entry(prefix: "gpt-5.4-mini", price: .init(inputPerMillion: 0.75, outputPerMillion: 4.50)),
    ]

    /// The list price of `model` on `date`, or nil when it is not known.
    public static func builtIn(for model: String, on date: Date = Date()) -> ModelPrice? {
        let name = normalized(model)
        return entries.first { entry in
            name.hasPrefix(entry.prefix) && (entry.until.map { date < $0 } ?? true)
        }?.price
    }

    /// Gemini lists models as "models/gemini-…".
    public static func normalized(_ model: String) -> String {
        var name = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if name.hasPrefix("models/") { name.removeFirst("models/".count) }
        return name
    }
}

/// Resolved display cost for one usage entry or the whole ledger,
/// automatically recalculating from recorded tokens when a newly built-in or
/// user-edited price is available.
public struct UsageCostEstimate: Equatable, Sendable {
    public var dollars: Double
    /// Calls whose cost still could not be estimated (unknown price or zero recorded tokens).
    public var unpricedCalls: Int
    /// True when the estimate was recalculated from stored tokens.
    public var isRecalculated: Bool

    public init(dollars: Double, unpricedCalls: Int, isRecalculated: Bool = false) {
        self.dollars = dollars
        self.unpricedCalls = unpricedCalls
        self.isRecalculated = isRecalculated
    }
}

/// Running totals for one service and model.
public struct UsageEntry: Equatable, Codable, Sendable, Identifiable {
    public var service: String
    public var model: String
    /// Songs translated by this model, not counting stored ones.
    public var songs: Int
    public var inputTokens: Int
    public var outputTokens: Int
    /// Estimated cost of the songs that had a known price, in US dollars.
    public var cost: Double
    /// Calls made while no price was known for the model.
    public var unpricedSongs: Int
    public var firstUsed: Date
    public var lastUsed: Date
    /// Lines explained by this model.
    public var explanations: Int = 0

    public var id: String { service + "|" + model }
    public var totalCalls: Int { songs + explanations }

    /// Estimates this entry's cost in US dollars.
    ///
    /// When the user overrides the model price (`isCustomPrice == true`), or
    /// when earlier calls were recorded without a price (`unpricedSongs > 0`)
    /// and a price is now known, recalculates across all recorded tokens so
    /// previously "price unknown" entries update automatically.
    public func estimatedCost(
        price: ModelPrice?,
        isCustomPrice: Bool = false,
        rates: ExchangeRates = .defaults
    ) -> UsageCostEstimate {
        let hasTokens = inputTokens > 0 || outputTokens > 0
        if let price, hasTokens, (isCustomPrice || unpricedSongs > 0) {
            let dollars = price.dollars(
                for: TokenUsage(inputTokens: inputTokens, outputTokens: outputTokens),
                rates: rates
            )
            return UsageCostEstimate(dollars: dollars, unpricedCalls: 0, isRecalculated: true)
        }
        return UsageCostEstimate(dollars: cost, unpricedCalls: unpricedSongs, isRecalculated: false)
    }

    init(service: String, model: String, date: Date) {
        self.service = service
        self.model = model
        songs = 0
        inputTokens = 0
        outputTokens = 0
        cost = 0
        unpricedSongs = 0
        firstUsed = date
        lastUsed = date
    }

    // Files from round 3 have no `explanations`.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        service = try container.decode(String.self, forKey: .service)
        model = try container.decode(String.self, forKey: .model)
        songs = try container.decode(Int.self, forKey: .songs)
        inputTokens = try container.decode(Int.self, forKey: .inputTokens)
        outputTokens = try container.decode(Int.self, forKey: .outputTokens)
        cost = try container.decode(Double.self, forKey: .cost)
        unpricedSongs = try container.decode(Int.self, forKey: .unpricedSongs)
        firstUsed = try container.decode(Date.self, forKey: .firstUsed)
        lastUsed = try container.decode(Date.self, forKey: .lastUsed)
        explanations = try container.decodeIfPresent(Int.self, forKey: .explanations) ?? 0
    }
}

/// What API translation has cost so far, and how often the archive saved a
/// call. Kept as a small JSON file.
public struct UsageLedger: Equatable, Codable, Sendable {
    public var entries: [UsageEntry] = []
    /// Songs whose translation came from the archive instead of a new call.
    public var archiveHits = 0
    public var since: Date?

    public init() {}

    public var totalCost: Double { entries.reduce(0) { $0 + $1.cost } }
    public var totalSongs: Int { entries.reduce(0) { $0 + $1.songs } }
    public var totalExplanations: Int { entries.reduce(0) { $0 + $1.explanations } }
    public var totalCalls: Int { entries.reduce(0) { $0 + $1.totalCalls } }

    /// Estimates combined ledger cost, automatically recalculating entries
    /// whose price was newly added or customized by the user.
    public func estimatedTotalCost(
        priceFor: (String) -> (price: ModelPrice?, isCustom: Bool),
        rates: ExchangeRates = .defaults
    ) -> UsageCostEstimate {
        var dollars = 0.0
        var unpriced = 0
        var recalculated = false
        for entry in entries {
            let resolved = priceFor(entry.model)
            let estimate = entry.estimatedCost(
                price: resolved.price,
                isCustomPrice: resolved.isCustom,
                rates: rates
            )
            dollars += estimate.dollars
            unpriced += estimate.unpricedCalls
            recalculated = recalculated || estimate.isRecalculated
        }
        return UsageCostEstimate(dollars: dollars, unpricedCalls: unpriced, isRecalculated: recalculated)
    }

    public enum Kind: Sendable {
        case song
        case explanation
    }

    /// Adds one translated song or explained line. `price` nil means the
    /// cost is unknown.
    public mutating func record(
        service: String,
        model: String,
        usage: TokenUsage?,
        price: ModelPrice?,
        rates: ExchangeRates = .defaults,
        kind: Kind = .song,
        at date: Date = Date()
    ) {
        since = since ?? date
        let index: Int
        if let existing = entries.firstIndex(where: { $0.service == service && $0.model == model }) {
            index = existing
        } else {
            entries.append(UsageEntry(service: service, model: model, date: date))
            index = entries.count - 1
        }
        switch kind {
        case .song: entries[index].songs += 1
        case .explanation: entries[index].explanations += 1
        }
        entries[index].lastUsed = date
        if let usage {
            entries[index].inputTokens += usage.inputTokens
            entries[index].outputTokens += usage.outputTokens
        }
        if let usage, let price {
            entries[index].cost += price.dollars(for: usage, rates: rates)
        } else {
            entries[index].unpricedSongs += 1
        }
        entries.sort { $0.lastUsed > $1.lastUsed }
    }

    public mutating func recordArchiveHit(at date: Date = Date()) {
        since = since ?? date
        archiveHits += 1
    }

    public static func load(from url: URL) -> UsageLedger {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: url),
              let ledger = try? decoder.decode(UsageLedger.self, from: data) else { return UsageLedger() }
        return ledger
    }

    public func save(to url: URL) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(self) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}
