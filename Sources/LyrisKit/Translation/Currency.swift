import Foundation

/// Currencies the usage stats can be shown in, and that a price can be
/// entered in.
public enum Currency: String, CaseIterable, Codable, Sendable, Identifiable {
    case usd, cny, eur, jpy

    public var id: String { rawValue }

    public var symbol: String {
        switch self {
        case .usd: "$"
        case .cny: "¥"
        case .eur: "€"
        case .jpy: "JP¥"
        }
    }

    public var title: String {
        switch self {
        case .usd: tr("美元", "US dollar")
        case .cny: tr("人民币", "Chinese yuan")
        case .eur: tr("欧元", "Euro")
        case .jpy: tr("日元", "Japanese yen")
        }
    }

    /// The currency of the Mac's region when it is one of ours.
    public static func preferred(for locale: Locale = .current) -> Currency {
        switch locale.currency?.identifier.uppercased() {
        case "CNY": .cny
        case "EUR": .eur
        case "JPY": .jpy
        default: .usd
        }
    }

    /// "$0.0123", "¥0.082", "JP¥12".
    public func format(_ amount: Double) -> String {
        if amount == 0 { return symbol + "0" }
        let magnitude = abs(amount)
        let digits: Int
        if self == .jpy {
            digits = magnitude < 1 ? 2 : 0
        } else if magnitude < 0.01 {
            digits = 4
        } else if magnitude < 1 {
            digits = 3
        } else {
            digits = 2
        }
        return symbol + String(format: "%.\(digits)f", amount)
    }
}

/// How many units of each currency one US dollar buys. Costs are kept in
/// dollars and converted only for display, so changing a rate never
/// changes the record.
public struct ExchangeRates: Codable, Equatable, Sendable {
    public var perDollar: [String: Double]
    /// When the rates were last set, "YYYY-MM-DD".
    public var checkedOn: String

    public init(perDollar: [Currency: Double], checkedOn: String) {
        self.perDollar = Dictionary(uniqueKeysWithValues: perDollar.map { ($0.key.rawValue, $0.value) })
        self.checkedOn = checkedOn
    }

    /// Reference rates of 2026-12-07: USD/CNY 6.6686, EUR/USD 1.08184,
    /// USD/JPY 160.894.
    public static let defaults = ExchangeRates(
        perDollar: [.usd: 1, .cny: 6.6686, .eur: 1 / 1.08184, .jpy: 160.894],
        checkedOn: "2026-12-07"
    )

    public func rate(for currency: Currency) -> Double {
        if currency == .usd { return 1 }
        if let rate = perDollar[currency.rawValue], rate > 0 { return rate }
        return Self.defaults.perDollar[currency.rawValue] ?? 1
    }

    public func fromDollars(_ dollars: Double, to currency: Currency) -> Double {
        dollars * rate(for: currency)
    }

    public func toDollars(_ amount: Double, from currency: Currency) -> Double {
        amount / rate(for: currency)
    }

    public func format(dollars: Double, in currency: Currency) -> String {
        currency.format(fromDollars(dollars, to: currency))
    }
}
