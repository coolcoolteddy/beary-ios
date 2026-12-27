import Foundation

/// 选歌目录搜索的纯判定（国别序列与取消识别），供单测直测。
enum BearySongCatalogLogic {
    /// 国别兜底序列：当前地区优先，中文语言兜底 TW/HK，最后 US。
    /// country=CN 的 iTunes 目录恒为空（实测 2026-12-23），地区为
    /// CN 时直接跳过，不白打一发恒空请求。
    static func countries(region: String?, language: String?) -> [String] {
        var countries: [String] = []
        if let region = region, region != "CN" { countries.append(region) }
        if language == "zh" { countries += ["TW", "HK"] }
        countries.append("US")
        var seen = Set<String>()
        return countries.filter { seen.insert($0).inserted }
    }

    /// 取消类错误：任务取消与 URLSession 取消都算，搜索循环遇之
    /// 直接上抛，不再进下一个国别。
    static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        return (error as? URLError)?.code == .cancelled
    }
}
