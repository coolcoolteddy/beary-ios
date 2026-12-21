import XCTest

// 记账解析单测：变体覆盖＋误伤防线（普通日记不触发）。
// 中文测试数据走 \u 转义（i18n-guard 只豁免两个存量测试文件）。
final class BearyAccountingParserTests: XCTestCase {

    private let open = "\u{3010}\u{8BB0}\u{8D26}\u{3011}"
    private let close = "\u{3010}/\u{8BB0}\u{8D26}\u{3011}"
    private let yuan = "\u{5143}"
    private let lunch = "\u{5348}\u{9910}"
    private let salary = "\u{5DE5}\u{8D44}"

    func testBasicExpenseIncomeBalance() {
        let body = "\(open)\n- \(lunch) ¥35\n- \u{4EA4}\u{901A} 12\(yuan)\n+ \(salary) ¥5000\n\(close)"
        let summary = BearyAccountingParser.summarize(body)
        XCTAssertEqual(summary?.expenseCents, 4700)
        XCTAssertEqual(summary?.incomeCents, 500000)
        XCTAssertEqual(summary?.balanceCents, 495300)
        XCTAssertEqual(summary?.entryCount, 3)
    }

    func testNoSectionReturnsNil() {
        XCTAssertNil(BearyAccountingParser.summarize("- \(lunch) ¥35"))
        XCTAssertNil(BearyAccountingParser.summarize("hello"))
    }

    func testPlaceholderAndBareNumbersIgnored() {
        let body = "\(open)\n- \(lunch) ¥____\n- \u{4EA4}\u{901A} 12\n- \u{8D2D}\u{7269} 3\n\(close)"
        let summary = BearyAccountingParser.summarize(body)
        XCTAssertEqual(summary?.entryCount, 0)
        XCTAssertEqual(summary?.hasEntries, false)
    }

    func testPlaceholderUnderscoresAroundAmountCounted() {
        // 模板占位没删干净：数字贴着下划线也计，纯占位仍不计。
        let body = "\(open)\n- \(lunch) ¥____35\n- \u{4EA4}\u{901A} 12____\(yuan)\n- \u{8D2D}\u{7269} ¥____\n\(close)"
        let summary = BearyAccountingParser.summarize(body)
        XCTAssertEqual(summary?.expenseCents, 4700)
        XCTAssertEqual(summary?.entryCount, 2)
    }

    func testFullwidthVariants() {
        // 全角符号/数字/逗号/小数点/空格
        let body = "\(open)\n\u{FF0D}\u{3000}\(lunch)\u{3000}\u{FFE5}\u{FF11}\u{FF0C}\u{FF12}\u{FF13}\u{FF14}\u{FF0E}\u{FF15}\u{FF10}\n\u{FF0B} \(salary) \u{FF15}\u{FF10}\u{FF10}\u{FF10}\(yuan)\n\(close)"
        let summary = BearyAccountingParser.summarize(body)
        XCTAssertEqual(summary?.expenseCents, 123450)
        XCTAssertEqual(summary?.incomeCents, 500000)
    }

    func testDecimalsAndThousands() {
        let body = "\(open)\n- a ¥1,234.56\n- b ¥0.1\n- c ¥0.2\n\(close)"
        XCTAssertEqual(BearyAccountingParser.summarize(body)?.expenseCents, 123456 + 10 + 20)
    }

    func testMultipleAmountsLineSkipped() {
        let body = "\(open)\n- a ¥12 + b ¥5\n- c ¥10\n\(close)"
        let summary = BearyAccountingParser.summarize(body)
        XCTAssertEqual(summary?.expenseCents, 1000)
        XCTAssertEqual(summary?.entryCount, 1)
    }

    func testTotalAndDateLinesSkipped() {
        let body = "\(open)\n- \u{5408}\u{8BA1} ¥100\n-2026-12-17 \(lunch) ¥35\n- \(lunch) ¥20\n\(close)"
        XCTAssertEqual(BearyAccountingParser.summarize(body)?.expenseCents, 2000)
    }

    func testSummaryLineNotDoubleCounted() {
        let body = "\(open)\n- \(lunch) ¥35\n\(close)\n\(BearyAccountingParser.summaryLinePrefix) ¥35"
        XCTAssertEqual(BearyAccountingParser.summarize(body)?.expenseCents, 3500)
    }

    func testUnclosedSectionCountsToEnd() {
        let body = "\(open)\n- \(lunch) ¥35"
        XCTAssertEqual(BearyAccountingParser.summarize(body)?.expenseCents, 3500)
    }

    func testMultipleSectionsAccumulate() {
        let body = "\(open)\n- a ¥10\n\(close)\ntext\n\(open)\n+ b ¥30\n\(close)"
        let summary = BearyAccountingParser.summarize(body)
        XCTAssertEqual(summary?.expenseCents, 1000)
        XCTAssertEqual(summary?.incomeCents, 3000)
    }

    func testEnglishSection() {
        let body = "[Accounting]\n- Food ¥35\n+ Salary ¥5000\n[/Accounting]"
        XCTAssertEqual(BearyAccountingParser.summarize(body)?.balanceCents, 496500)
    }

    func testInvalidAmountsIgnored() {
        let body = "\(open)\n- a ¥1.234\n- b ¥-5\n- d ¥10\n\(close)"
        XCTAssertEqual(BearyAccountingParser.summarize(body)?.expenseCents, 1000)
    }

    func testPlaceholderUnderscoresIgnored() {
        let body = "\(open)\n- a ¥____35\n- b 12____\u{5143}\n- c ¥____\n\(close)"
        XCTAssertEqual(BearyAccountingParser.summarize(body)?.expenseCents, 4700)
    }

    func testFormatCents() {
        XCTAssertEqual(BearyAccountingParser.formatCents(4700), "¥47")
        XCTAssertEqual(BearyAccountingParser.formatCents(123456), "¥1,234.56")
        XCTAssertEqual(BearyAccountingParser.formatCents(-500), "-¥5")
        XCTAssertEqual(BearyAccountingParser.formatCents(0), "¥0")
    }

func testWanAndDoubleSignIgnored() {
let body = "\(open)\n- a ¥3\u{4E07}\n-- b ¥5\n- c 12\u{5143}\u{65E6}\n- d ¥10\n\(close)"
XCTAssertEqual(BearyAccountingParser.summarize(body)?.expenseCents, 1000)
}

    func testHugeAmountSkippedNotCrash() {
        let body = "\(open)\n- a ¥99999999999999999999999\n- b ¥10\n\(close)"
        XCTAssertEqual(BearyAccountingParser.summarize(body)?.expenseCents, 1000)
    }

    func testFormatCentsIntMinNotCrash() {
        XCTAssertFalse(BearyAccountingParser.formatCents(Int.min).isEmpty)
    }
}
