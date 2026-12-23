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

// ===== 智能算法（2026-12-22 Li 定）=====
// 不只算钱，符号明确才算：钱按币种分开、算式、单位换算/同维相加、
// 日期差、时长、同类测量统计。靠货币/单位/运算符符号，不靠关键词，
// 多国家多语言照用；歧义不猜，宁漏算不乱算。原文永不改，派生汇总。
// 【记账】区间走既有 BearyAccountingParser，区间内不再扫，防双算。

struct BearySmartCalcItem: Equatable {
    var summary: String
    var details: [String]
}

enum BearySmartCalc {
    static func summarize(_ body: String) -> [BearySmartCalcItem] {
        var items: [BearySmartCalcItem] = []
        let rawLines = body.components(separatedBy: .newlines)
        // 记账区间：既有口径唯一来源，区间行屏蔽通用扫描。
        var inSection = false
        var sectionLines: [String] = []
        var lines: [String] = []
        for raw in rawLines {
            let line = normalize(raw).trimmingCharacters(in: .whitespaces)
            if line == "\u{3010}\u{8BB0}\u{8D26}\u{3011}" || line == "[Accounting]" { inSection = true; continue }
            if line == "\u{3010}/\u{8BB0}\u{8D26}\u{3011}" || line == "[/Accounting]" { inSection = false; continue }
            if inSection { sectionLines.append(line) } else if !line.isEmpty { lines.append(line) }
        }
        if let acc = BearyAccountingParser.summarize(body), acc.hasEntries {
            items.append(BearySmartCalcItem(
                summary: "-\(BearyAccountingParser.formatCents(acc.expenseCents)) +\(BearyAccountingParser.formatCents(acc.incomeCents)) = \(BearyAccountingParser.formatCents(acc.balanceCents))",
                details: sectionLines))
        }
        var money: [String: (total: Double, details: [String])] = [:]
        var moneyOrder: [String] = []
        var measures: [String: [(value: Double, line: String)]] = [:]
        for line in lines {
            if let item = dateDiff(line) ?? duration(line) ?? conversion(line) ?? unitSum(line) ?? expression(line) {
                items.append(item); continue
            }
            if let m = moneyEntry(line) {
                if money[m.token] == nil { moneyOrder.append(m.token) }
                var e = money[m.token] ?? (0, [])
                e.total += m.value; e.details.append(line); money[m.token] = e
                continue
            }
            if let meas = measureEntry(line) {
                measures[meas.unit, default: []].append((meas.value, line))
            }
        }
        for token in moneyOrder {
            guard let e = money[token] else { continue }
            items.append(BearySmartCalcItem(summary: "\(token)\(fmt(e.total))", details: e.details))
        }
        for (unit, vals) in measures.sorted(by: { $0.key < $1.key }) where vals.count >= 3 {
            let vs = vals.map { $0.value }
            let avg = vs.reduce(0, +) / Double(vs.count)
            items.append(BearySmartCalcItem(
                summary: "avg \(fmt(avg))\(unit) · \(fmt(vs.min() ?? 0))–\(fmt(vs.max() ?? 0))\(unit)",
                details: vals.map { $0.line }))
        }
        return items
    }

    // MARK: 数字（多语言格式：1,234.56 / 1.234,56 / 1 234,56）
    static func parseNumber(_ raw: String) -> Double? {
        var s = raw.replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\u{00A0}", with: "")
        guard !s.isEmpty, s.range(of: #"^[+-]?[\d.,]+$"#, options: .regularExpression) != nil else { return nil }
        let hasDot = s.contains("."), hasComma = s.contains(",")
        if hasDot && hasComma {
            if s.lastIndex(of: ".")! > s.lastIndex(of: ",")! {
                s = s.replacingOccurrences(of: ",", with: "")
            } else {
                s = s.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: ".")
            }
        } else if hasComma {
            if s.range(of: #"^[+-]?\d{1,3}(,\d{3})+$"#, options: .regularExpression) != nil {
                s = s.replacingOccurrences(of: ",", with: "")
            } else {
                s = s.replacingOccurrences(of: ",", with: ".")
            }
        }
        guard s.filter({ $0 == "." }).count <= 1 else { return nil }
        return Double(s)
    }

    static func fmt(_ v: Double) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.maximumFractionDigits = 4
        f.minimumFractionDigits = 0
        return f.string(from: NSNumber(value: v)) ?? "\(v)"
    }

    private static func normalize(_ text: String) -> String {
        var out = ""
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0xFF10...0xFF19: out.unicodeScalars.append(UnicodeScalar(scalar.value - 0xFF10 + 0x30)!)
            case 0xFFE5: out.append("¥")
            case 0xFF0D, 0x2212: out.append("-")
            case 0xFF0B: out.append("+")
            case 0xFF0C: out.append(",")
            case 0xFF0E: out.append(".")
            case 0x3000, 0x00A0: out.append(" ")
            case 0x00D7: out.append("*")
            case 0x00F7: out.append("/")
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    // MARK: 算式（整行算式才算，递归下降，% 后置）
    private static func expression(_ line: String) -> BearySmartCalcItem? {
        var s = line.replacingOccurrences(of: " ", with: "")
        if s.hasSuffix("=") { s = String(s.dropLast()) }
        // Overlong input degrades to "not calculated", same as a parse failure.
        guard s.count <= ExprParser.maxLength,
              s.range(of: #"^\d{4}-\d{1,2}-\d{1,2}$"#, options: .regularExpression) == nil,
              s.range(of: #"^[\d.,+\-*/()%]+$"#, options: .regularExpression) != nil,
              s.contains(where: { "+-*/".contains($0) }),
              s.contains(where: { $0.isNumber }) else { return nil }
        var parser = ExprParser(chars: Array(s))
        guard let value = parser.parseExpr(), parser.atEnd, value.isFinite else { return nil }
        return BearySmartCalcItem(summary: "\(line) = \(fmt(value))", details: [line])
    }

    // MARK: 钱（符号/ISO 明确才算，按币种分开不换汇）
    private static let currencyTokens = ["$", "€", "£", "¥", "₹", "₽", "₩",
        "USD", "EUR", "GBP", "JPY", "CNY", "HKD", "TWD", "KRW", "INR", "RUB", "CHF", "CAD", "AUD", "NZD", "SGD"]
    private static func moneyEntry(_ line: String) -> (token: String, value: Double)? {
        for token in currencyTokens {
            // token 在金额前或后；一行只认一个金额，两个同 token 金额整行跳过防误算。
            let escaped = NSRegularExpression.escapedPattern(for: token)
            let num = #"([+-]?[\d][\d .,]*)"#
            for pattern in ["\(escaped)\\s*\(num)", "\(num)\\s*\(escaped)"] {
                guard let re = try? NSRegularExpression(pattern: pattern) else { continue }
                let ns = line as NSString
                let matches = re.matches(in: line, range: NSRange(location: 0, length: ns.length))
                guard matches.count == 1, let m = matches.first else {
                    if matches.count > 1 { return nil }
                    continue
                }
                let raw = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces)
                // 金额后紧跟字母/数字残缺不算（如 $5abc、型号）。
                let after = m.range.location + m.range.length
                if after < ns.length {
                    let ch = ns.substring(with: NSRange(location: after, length: 1))
                    if ch.range(of: #"[A-Za-z0-9]"#, options: .regularExpression) != nil { return nil }
                }
                guard let value = parseNumber(raw), value != 0 else { return nil }
                return (token, value)
            }
        }
        return nil
    }

    // MARK: 单位（同维才换算/相加；只收明确单位。m 只在明确数量
    // 语境出现——整行数字+单位、单位相加、箭头换算——语境已消歧，
    // 按米收，分钟仍写 min）
    private static let units: [String: (dim: String, factor: Double)] = [
        "km": ("len", 1000), "m": ("len", 1), "cm": ("len", 0.01), "mm": ("len", 0.001),
        "mi": ("len", 1609.344), "yd": ("len", 0.9144), "ft": ("len", 0.3048), "in": ("len", 0.0254),
        "kg": ("mass", 1000), "g": ("mass", 1), "lb": ("mass", 453.592), "oz": ("mass", 28.3495),
        "l": ("vol", 1000), "ml": ("vol", 1), "gal": ("vol", 3785.41),
        "h": ("time", 3600), "min": ("time", 60), "s": ("time", 1),
    ]
    private static func quantity(_ s: String) -> (value: Double, unit: String)? {
        let t = s.trimmingCharacters(in: .whitespaces)
        guard let re = try? NSRegularExpression(pattern: #"^([+-]?[\d][\d .,]*)\s*(°[CFK]|[A-Za-z]+)$"#),
              let m = re.firstMatch(in: t, range: NSRange(location: 0, length: (t as NSString).length)) else { return nil }
        let ns = t as NSString
        guard let v = parseNumber(ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces)) else { return nil }
        return (v, ns.substring(with: m.range(at: 2)))
    }
    private static func convert(_ v: Double, from: String, to: String) -> Double? {
        // °K 是常见误写，归一到 K 再判（quantity 侧认 °K）。
        let fromUnit = from == "°K" ? "K" : from
        let toUnit = to == "°K" ? "K" : to
        if fromUnit == toUnit { return v }
        if ["°C", "°F", "K"].contains(fromUnit) && ["°C", "°F", "K"].contains(toUnit) {
            let c = fromUnit == "°C" ? v : (fromUnit == "°F" ? (v - 32) * 5 / 9 : v - 273.15)
            return toUnit == "°C" ? c : (toUnit == "°F" ? c * 9 / 5 + 32 : c + 273.15)
        }
        guard let a = units[fromUnit.lowercased()], let b = units[toUnit.lowercased()], a.dim == b.dim else { return nil }
        return v * a.factor / b.factor
    }
    private static func conversion(_ line: String) -> BearySmartCalcItem? {
        for sep in ["→", "->", "=>"] where line.contains(sep) {
            let parts = line.components(separatedBy: sep)
            guard parts.count == 2, let q = quantity(parts[0]) else { return nil }
            let target = parts[1].trimmingCharacters(in: .whitespaces)
                .replacingOccurrences(of: "?", with: "").trimmingCharacters(in: .whitespaces)
            guard target.range(of: #"^(°[CFK]|[A-Za-z]+)$"#, options: .regularExpression) != nil,
                  let r = convert(q.value, from: q.unit, to: target) else { return nil }
            return BearySmartCalcItem(summary: "\(fmt(q.value))\(q.unit) = \(fmt(r))\(target)", details: [line])
        }
        return nil
    }
    private static func unitSum(_ line: String) -> BearySmartCalcItem? {
        let parts = line.components(separatedBy: "+")
        guard parts.count >= 2, let first = quantity(parts[0]) else { return nil }
        var total = first.value
        for part in parts.dropFirst() {
            guard let q = quantity(part), let r = convert(q.value, from: q.unit, to: first.unit) else { return nil }
            total += r
        }
        return BearySmartCalcItem(summary: "\(line) = \(fmt(total))\(first.unit)", details: [line])
    }
    private static func measureEntry(_ line: String) -> (value: Double, unit: String)? {
        // 纯“数字+单位”整行才进统计（带标签不猜）；钱已先行处理。
        guard let q = quantity(line), units[q.unit.lowercased()] != nil
                || ["°C", "°F", "K", "bpm"].contains(q.unit) else { return nil }
        return q
    }

    // MARK: 日期差（ISO 无歧义才算）/ 时长（时钟→时钟）
    private static func dateDiff(_ line: String) -> BearySmartCalcItem? {
        guard let re = try? NSRegularExpression(pattern: #"(\d{4})-(\d{2})-(\d{2})\s*(?:→|->|~)\s*(\d{4})-(\d{2})-(\d{2})"#),
              let m = re.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) else { return nil }
        let ns = line as NSString
        func date(_ o: Int) -> Date? {
            var c = DateComponents()
            c.year = Int(ns.substring(with: m.range(at: o)))
            c.month = Int(ns.substring(with: m.range(at: o + 1)))
            c.day = Int(ns.substring(with: m.range(at: o + 2)))
            c.timeZone = TimeZone(secondsFromGMT: 0)
            var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(secondsFromGMT: 0)!
            guard let d = cal.date(from: c) else { return nil }
            let back = cal.dateComponents([.year, .month, .day], from: d)
            guard back.year == c.year, back.month == c.month, back.day == c.day else { return nil }
            return d
        }
        guard let a = date(1), let b = date(4) else { return nil }
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let days = cal.dateComponents([.day], from: a, to: b).day ?? 0
        return BearySmartCalcItem(summary: "\(days)d", details: [line])
    }
    private static func duration(_ line: String) -> BearySmartCalcItem? {
        guard let re = try? NSRegularExpression(pattern: #"^(\d{1,2}):(\d{2})\s*(?:→|->|~)\s*(\d{1,2}):(\d{2})$"#),
              let m = re.firstMatch(in: line.trimmingCharacters(in: .whitespaces),
                                     range: NSRange(location: 0, length: (line.trimmingCharacters(in: .whitespaces) as NSString).length)) else { return nil }
        let ns = line.trimmingCharacters(in: .whitespaces) as NSString
        let a = (Int(ns.substring(with: m.range(at: 1))) ?? 0) * 60 + (Int(ns.substring(with: m.range(at: 2))) ?? 0)
        let b = (Int(ns.substring(with: m.range(at: 3))) ?? 0) * 60 + (Int(ns.substring(with: m.range(at: 4))) ?? 0)
        guard a < 1440, b < 1440 else { return nil }
        var diff = b - a; if diff < 0 { diff += 1440 }
        return BearySmartCalcItem(summary: "\(diff / 60)h\(diff % 60)m", details: [line])
    }
}

private struct ExprParser {
    // Caps keep pathological nesting off the main-thread stack; exceeding
    // either cap fails the parse, so the line is simply not calculated.
    static let maxLength = 512
    static let maxDepth = 64
    var chars: [Character]
    var pos = 0
    var depth = 0
    var atEnd: Bool { pos >= chars.count }
    mutating func parseExpr() -> Double? {
        guard var v = parseTerm() else { return nil }
        while pos < chars.count, chars[pos] == "+" || chars[pos] == "-" {
            let op = chars[pos]; pos += 1
            guard let r = parseTerm() else { return nil }
            v = op == "+" ? v + r : v - r
        }
        return v
    }
    mutating func parseTerm() -> Double? {
        guard var v = parseFactor() else { return nil }
        while pos < chars.count, chars[pos] == "*" || chars[pos] == "/" {
            let op = chars[pos]; pos += 1
            guard let r = parseFactor(), op == "*" || r != 0 else { return nil }
            v = op == "*" ? v * r : v / r
        }
        return v
    }
    mutating func parseFactor() -> Double? {
        guard pos < chars.count else { return nil }
        var sign = 1.0
        if chars[pos] == "-" { sign = -1; pos += 1 }
        else if chars[pos] == "+" { pos += 1 }
        guard pos < chars.count else { return nil }
        var v: Double
        if chars[pos] == "(" {
            depth += 1
            guard depth <= Self.maxDepth else { return nil }
            pos += 1
            guard let inner = parseExpr(), pos < chars.count, chars[pos] == ")" else { return nil }
            depth -= 1
            pos += 1; v = inner
        } else {
            var num = ""
            while pos < chars.count, chars[pos].isNumber || chars[pos] == "." || chars[pos] == "," {
                num.append(chars[pos]); pos += 1
            }
            guard let parsed = BearySmartCalc.parseNumber(num) else { return nil }
            v = parsed
        }
        if pos < chars.count, chars[pos] == "%" { pos += 1; v /= 100 }
        return sign * v
    }
}
