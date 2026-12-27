import Foundation

/// Display math only. Inputs must be regular prices, never introductory prices.
struct BearyTwilightComparison {
    struct Price {
        let amount: Decimal
        let currency: String
    }

    let monthly: Price?
    let yearly: Price?
    let lifetime: Price?

    private func positive(_ price: Price?) -> Decimal? {
        guard let price, !price.currency.isEmpty, price.amount > 0 else { return nil }
        return price.amount
    }

    func daily(year: Bool) -> Decimal? {
        guard let value = positive(year ? yearly : monthly) else { return nil }
        let days: Decimal = year ? 365 : 30
        return value / days
    }

    var annualSavings: Decimal? {
        guard let month = positive(monthly), let year = positive(yearly),
              monthly?.currency == yearly?.currency else { return nil }
        let difference = month * 12 - year
        return difference > 0 ? difference : nil
    }

    var equivalentYears: Double? {
        guard let once = positive(lifetime), let year = positive(yearly),
              lifetime?.currency == yearly?.currency else { return nil }
        return (once as NSDecimalNumber).doubleValue / (year as NSDecimalNumber).doubleValue
    }
}
