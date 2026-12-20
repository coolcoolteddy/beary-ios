import XCTest

/// 渠道判定 fail-closed（专家审计 12 主要 2＋22 N1，
/// 合并 TF 收据判定）：显式 beta 为测试版，appstore 看
/// 收据分 TF／商店版，缺失／拼错／未展开一律商店版，
/// 开发者模式与 Plus 本机解锁不进漏注入的商店包。
final class BearyDistributionChannelTests: XCTestCase {
    func testExplicitBetaIsTestFlight() {
        XCTAssertTrue(BearyDistributionChannel.isTestFlight(channel: "beta", receiptFileName: nil))
    }

    func testAppStoreChannelSplitsByReceipt() {
        // 同一 appstore 构建先 TF 后商店：sandboxReceipt 是
        // TF，receipt／无收据是商店版。
        XCTAssertTrue(BearyDistributionChannel.isTestFlight(
            channel: "appstore", receiptFileName: "sandboxReceipt"))
        XCTAssertFalse(BearyDistributionChannel.isTestFlight(
            channel: "appstore", receiptFileName: "receipt"))
        XCTAssertFalse(BearyDistributionChannel.isTestFlight(
            channel: "appstore", receiptFileName: nil))
    }

    func testMissingChannelFailsClosed() {
        XCTAssertFalse(BearyDistributionChannel.isTestFlight(channel: nil, receiptFileName: "sandboxReceipt"))
        XCTAssertFalse(BearyDistributionChannel.isTestFlight(channel: "", receiptFileName: "sandboxReceipt"))
    }

    func testUnknownOrUnexpandedChannelFailsClosed() {
        XCTAssertFalse(BearyDistributionChannel.isTestFlight(channel: "Beta", receiptFileName: "sandboxReceipt"))
        XCTAssertFalse(BearyDistributionChannel.isTestFlight(channel: " beta", receiptFileName: "sandboxReceipt"))
        XCTAssertFalse(BearyDistributionChannel.isTestFlight(channel: "testflight", receiptFileName: "sandboxReceipt"))
        XCTAssertFalse(BearyDistributionChannel.isTestFlight(channel: "$(BEARY_DISTRIBUTION_CHANNEL)", receiptFileName: "sandboxReceipt"))
    }
}
