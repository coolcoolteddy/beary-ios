import Foundation

// ===== 记账算法（2026-12-17 Li 定：模板+公式一起做）=====
// 只扫…（英文 [Accounting]…[/Accounting]）区间内
// 行首 -（支出）/+（收入）的行，金额须带 ¥/￥ 前缀或 元 后缀；
// 裸数字、日期、合计行、一行多金额、纯占位 ¥____ 一律不计；占位下划线贴着数字时剥掉兼容。
// 金额全程以「分」整数算，展示再除回，浮点误差不进账。
// 纯本地、只读正文副本（全角归一不写回）。测试 target 只编本文件，
// 不碰 UIKit/SessionManager。

struct BearyAccountingSummary: Equatable {
var expenseCents: Int = 0
var incomeCents: Int = 0
var entryCount: Int = 0
var balanceCents: Int { incomeCents - expenseCents}
var hasEntries: Bool { entryCount > 0}
}

enum BearyAccountingParser {

private static let openMarkers = ["\u{3010}\u{8BB0}\u{8D26}\u{3011}", "[Accounting]"]
private static let closeMarkers = ["\u{3010}/\u{8BB0}\u{8D26}\u{3011}", "[/Accounting]"]
/// 汇总写入行前缀：不以 -/+ 开头，解析天然跳过，不二次计入。
static let summaryLinePrefix = "＝\u{8BB0}\u{8D26}\u{6C47}\u{603B}"

/// 全文汇总：多区间累加；未闭合区间算到文末（编辑中删掉闭合
/// 标记时横幅不突然消失，只有合规 -/+ 金额行才计，误伤面小）。
/// 无区间回 nil（普通日记不触发）。
static func summarize(_ body: String) -> BearyAccountingSummary? {
let lines = body.components(separatedBy:.newlines)
var summary = BearyAccountingSummary()
var inSection = false
var sawSection = false
for rawLine in lines {
let line = normalize(rawLine).trimmedWhitespace
if openMarkers.contains(line) {
inSection = true
sawSection = true
continue
}
if closeMarkers.contains(line) {
inSection = false
continue
}
guard inSection, let entry = parseEntry(line) else { continue}
if entry.isIncome {
let (v, overflow) = summary.incomeCents.addingReportingOverflow(entry.cents)
summary.incomeCents = overflow ? Int.max : v
} else {
let (v, overflow) = summary.expenseCents.addingReportingOverflow(entry.cents)
summary.expenseCents = overflow ? Int.max : v
}
summary.entryCount += 1
}
return sawSection ? summary : nil
}

/// 单行解析：行首 -/+ 定性；一行只认一个合规金额，多金额整行跳过；
/// 合计/总计/结余行跳过；金额后紧跟 _/数字/点（占位或残缺）不计。
private static func parseEntry(_ line: String) -> (isIncome: Bool, cents: Int)? {
guard let first = line.first, first == "-" || first == "+" else { return nil}
let rest = String(line.dropFirst())
let trimmedRest = rest.trimmedWhitespace
if trimmedRest.hasPrefix("-") || trimmedRest.hasPrefix("+") { return nil }
// 日期行（-2026-12-17 …）不计：符号后紧跟 4 位年份样式。
if rest.range(of: #"^\s*\d{4}[-/]\d{1,2}[-/]\d{1,2}"#, options: .regularExpression) != nil {
return nil
}
for keyword in ["\u{5408}\u{8BA1}", "\u{603B}\u{8BA1}", "\u{7ED3}\u{4F59}", "\u{6C47}\u{603B}", "Total", "Balance"] where rest.contains(keyword) {
return nil
}
// 模板占位下划线兼容：¥____25 / ¥25____ 都按 ¥25 计，用户填数字不用先删杠；纯占位 ¥____ 剥后无金额仍不计。
let amounts = findAmounts(in: rest.replacingOccurrences(of: "_", with: ""))
guard amounts.count == 1, let cents = amounts.first else { return nil}
return (first == "+", cents)
}

/// 找行内全部合规金额（分）：¥ 前缀或 元 后缀，千分位须严格
/// 分组、小数最多两位、金额内不许负号；非法形态不产出金额，
/// 但 ¥/元 标记出现而金额非法时整行作废（回两个哨兵触发跳过）。
private static func findAmounts(in text: String) -> [Int] {
var results: [Int] = []
let pattern = #"(?:¥\s*(\d{1,3}(?:,\d{3})+|\d+)(?:\.(\d{1,2}))?\s*\u5143?|(\d{1,3}(?:,\d{3})+|\d+)(?:\.(\d{1,2}))?\s*\u5143)(?![\d._\u4E07\u5757\u65E6\u5BB6\u6C14\u8282])"#
guard let regex = try? NSRegularExpression(pattern: pattern) else { return []}
let ns = text as NSString
for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
let intPart = match.range(at: 1).location != NSNotFound
? ns.substring(with: match.range(at: 1))
: ns.substring(with: match.range(at: 3))
let fracRange = match.range(at: 1).location != NSNotFound ? match.range(at: 2) : match.range(at: 4)
let fracPart = fracRange.location != NSNotFound ? ns.substring(with: fracRange) : ""
guard let yuan = Int(intPart.replacingOccurrences(of: ",", with: "")) else { return [0, 0] }
let fen = Int((fracPart + "00").prefix(2)) ?? 0
let (cents, mulOverflow) = yuan.multipliedReportingOverflow(by: 100)
let (total, addOverflow) = cents.addingReportingOverflow(fen)
guard !mulOverflow, !addOverflow else { return [0, 0] }
results.append(total)
}
// 有 ¥/元 标记却没解析出金额（如 ¥____、¥1.234、¥-5）：
// 若同时还有合规金额，说明行内混着残缺金额，整行跳过。
let markerCount = text.filter { $0 == "¥"}.count
if markerCount > results.count,!results.isEmpty {
return [0, 0]
}
return results
}

/// 全角归一（只作用于解析副本）：全角数字/符号/空格转半角，
/// ￥→¥、－/—→-、＋→+、，→,、．→.。
private static func normalize(_ text: String) -> String {
var out = ""
out.reserveCapacity(text.count)
for scalar in text.unicodeScalars {
switch scalar.value {
case 0xFF10...0xFF19: // ０-９
out.unicodeScalars.append(UnicodeScalar(scalar.value - 0xFF10 + 0x30)!)
case 0xFFE5: out.append("¥") // ￥
case 0xFF0D, 0x2014, 0x2212: out.append("-") // － — −
case 0xFF0B: out.append("+") // ＋
case 0xFF0C: out.append(",") // ，
case 0xFF0E: out.append(".") // ．
case 0x3000, 0x00A0: out.append(" ") // 全角空格/不换行空格
default: out.unicodeScalars.append(scalar)
}
}
return out
}

/// 金额展示：整数元不带小数，有分带两位；千分位分组。
static func formatCents(_ cents: Int) -> String {
let sign = cents < 0 ? "-" : ""
let absCents = cents.magnitude
let yuan = absCents / 100
let fen = absCents % 100
// 不走 BearyFormatters：此处写死 groupingSeparator ","，
// 与默认 locale 分组符不等价，保留原样。
let formatter = NumberFormatter()
formatter.numberStyle = .decimal
formatter.groupingSeparator = ","
let yuanText = formatter.string(from: NSNumber(value: yuan)) ?? "\(yuan)"
if fen == 0 {
return "\(sign)¥\(yuanText)"
}
return "\(sign)¥\(yuanText).\(String(format: "%02d", fen))"
}
}
