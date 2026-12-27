import XCTest

final class BearyTwilightComparisonTests: XCTestCase {
    private typealias Comparison = BearyTwilightComparison
    private func price(_ value: Decimal, _ currency: String = "USD") -> Comparison.Price {
        .init(amount: value, currency: currency)
    }

    func testRegularDailyDivisorsAndPositiveAnnualDifference() {
        let c = Comparison(monthly: price(60), yearly: price(365), lifetime: price(912.5))
        XCTAssertEqual(c.daily(year: false), 2)
        XCTAssertEqual(c.daily(year: true), 1)
        XCTAssertEqual(c.annualSavings, 355)
        XCTAssertEqual(c.equivalentYears, 2.5)
    }

    func testSameOrHigherAnnualPriceOffersNoSavings() {
        for yearly in [120, 121] {
            let c = Comparison(monthly: price(10), yearly: price(Decimal(yearly)), lifetime: nil)
            XCTAssertNil(c.annualSavings)
            XCTAssertNil(c.equivalentYears)
        }
    }

    func testMissingAndInvalidPricesDoNotProduceClaims() {
        for year in [nil, price(0), price(-1), price(20, "")] {
            let c = Comparison(monthly: price(10), yearly: year, lifetime: price(100))
            XCTAssertNil(c.daily(year: true))
            XCTAssertNil(c.annualSavings)
            XCTAssertNil(c.equivalentYears)
        }
        let c = Comparison(monthly: nil, yearly: price(365), lifetime: nil)
        XCTAssertNil(c.daily(year: false))
        XCTAssertEqual(c.daily(year: true), 1)
        XCTAssertNil(c.annualSavings)
    }

    func testDoNotCompareDifferentStorefrontCurrencies() {
        let c = Comparison(monthly: price(30), yearly: price(100, "EUR"), lifetime: price(500))
        XCTAssertNil(c.annualSavings)
        XCTAssertNil(c.equivalentYears)
        XCTAssertEqual(c.daily(year: false), 1)
    }
}
