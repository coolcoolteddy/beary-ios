import XCTest

// ===== 多语言地基：String Catalog 完整性测试 =====
// 测试 target 无宿主 App，catalog 不在测试包内，故直接读仓库里的
// ios/App/App/Localizable.xcstrings JSON 断言（不走 bundle 查表）。
// 断言口径：
//  - sourceLanguage 为 zh-Hans（中文当原文）；
//  - 样板模块（BearyAppLock，14 条 key）的 zh 值为中文原文（与期望值表
//    一致）、en 值存在、非空、与中文不同；
//  - 含 %@ 占位符的 key，其中英文值占位符个数与中文一致（防翻译丢占位符，
//    丢了 String(format:) 会崩或错位）。
// key 是语义 key（如 app_lock.unlock），中文只作 source value；改中文文案
// 只改 zh 值、不改 key——key 一旦合入不再改名，改名即丢翻译。
// 真机行为（切系统语言看英文）不在此测，由 Li 真机验，见 docs/i18n-plan.md。

// Both catalog and settings contracts use the same on-disk catalog reader.
private func catalogURL() -> URL {
    URL(fileURLWithPath: #file)
        .deletingLastPathComponent() // BearyI18nCatalogTests.swift
        .deletingLastPathComponent() // BearyCoreTests/ -> ios/App/
        .appendingPathComponent("App")
        .appendingPathComponent("Localizable.xcstrings")
}

private func catalogJSON() throws -> [String: Any] {
    let data = try Data(contentsOf: catalogURL())
    let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
    return try XCTUnwrap(json)
}

final class BearyI18nCatalogTests: XCTestCase {

    /// 样板模块 BearyAppLock 的全部 key → 中文原文期望值
    /// （与 BearyAppLock.swift 里的 NSLocalizedString 调用一一对应；
    /// 新增样板 key 时同步加到这里；中文文案改了只改这里的期望值，不改 key）。
    private static let sampleKeys: [String: String] = [
        "app_lock.grace_note_fifteen": "切到后台超过 15 分钟，返回时需要验证。",
        "app_lock.grace_note_immediate": "切到后台再返回，每次都需要验证。",
        "app_lock.face_id": "面容 ID",
        "app_lock.touch_id": "触控 ID",
        "app_lock.biometrics": "生物识别",
        "app_lock.biometry_not_enrolled": "设备未录入%@，请先在系统设置中录入",
        "app_lock.biometry_not_available": "这台设备不支持生物识别",
        "app_lock.passcode_not_set": "设备未设置密码，请先在系统设置中设置密码",
        "app_lock.biometry_unavailable": "这台设备现在生物识别不可用",
        "app_lock.locked": "Beary 已锁定",
        "app_lock.unlock_with_biometry": "使用%@解锁",
        "app_lock.unlock": "解锁",
        "app_lock.unlock_beary_with_biometry": "使用%@解锁 Beary",
        "app_lock.verification_failed": "验证未通过，请再试一次，也可用设备密码解锁",
    ]

    /// All existing People count keys already contain the approved plural
    /// variants. Check the source and catalog together; rendering compiled
    /// localization resources remains a native app check.
    func testBirthdayReminderCopyIncludesNamePlaceholder() throws {
        let json = try catalogJSON()
        let strings = try XCTUnwrap(json["strings"] as? [String: Any])
        func value(_ key: String, _ language: String) throws -> String {
            let entry = try XCTUnwrap(strings[key] as? [String: Any], key)
            let localizations = try XCTUnwrap(entry["localizations"] as? [String: Any], key)
            let localized = try XCTUnwrap(localizations[language] as? [String: Any], "\(key) \(language)")
            return try XCTUnwrap((localized["stringUnit"] as? [String: Any])?["value"] as? String)
        }
        XCTAssertEqual(try value("people.birthday.reminder_tomorrow", "zh-Hans"), "明天是%@的生日")
        XCTAssertEqual(try value("people.birthday.reminder_tomorrow", "en"), "Tomorrow is %@'s birthday")
        XCTAssertEqual(try value("people.birthday.reminder_body", "zh-Hans"), "今天是%@的生日")
        XCTAssertEqual(
            String(format: try value("people.birthday.reminder_tomorrow", "zh-Hans"), "阿茶"),
            "明天是阿茶的生日"
        )
        XCTAssertEqual(
            String(format: try value("people.birthday.reminder_tomorrow", "en"), "Acha"),
            "Tomorrow is Acha's birthday"
        )
        let peopleSource = try String(
            contentsOf: catalogURL().deletingLastPathComponent().appendingPathComponent("BearyPeople.swift"),
            encoding: .utf8
        ).replacingOccurrences(of: "\\s+", with: "", options: .regularExpression)
        XCTAssertTrue(peopleSource.contains(
            "content.body=Self.birthdayReminderBody(name:person.name,birthdayDay:day)"))
        XCTAssertTrue(peopleSource.contains(
            "birthdayDay>1?\"people.birthday.reminder_tomorrow\":\"people.birthday.reminder_body\""))
        XCTAssertTrue(peopleSource.contains(
            "String(format:NSLocalizedString(key,comment:\"\"),name)"))
        XCTAssertFalse(peopleSource.contains(
            "content.body=NSLocalizedString(\"people.birthday.reminder_body\",comment:\"\")"))
    }

    func testPeopleCountLabelsUseExistingPluralVariants() throws {
        let json = try catalogJSON()
        let strings = try XCTUnwrap(json["strings"] as? [String: Any])
        let expected: [String: (argument: String, one: String, other: String, zh: String)] = [
            "people.mentions_format": ("row.mentionsCount", "Mentioned 1 time", "Mentioned 2 times", "提到 %d 次"),
            "people.unnamed.photos_format": ("group.photos.count", "1 photo", "2 photos", "%d 张照片"),
            "people.detail.photos_format": ("photoRefs.count", "1 photo", "2 photos", "%d 张照片"),
        ]
        let peoplePluralKeys = strings.compactMap { key, raw -> String? in
            guard key.hasPrefix("people."), let entry = raw as? [String: Any],
                  let localizations = entry["localizations"] as? [String: Any],
                  localizations.values.contains(where: {
                      guard let localization = $0 as? [String: Any],
                            let variations = localization["variations"] as? [String: Any] else { return false }
                      return variations["plural"] != nil
                  }) else { return nil }
            return key
        }
        XCTAssertEqual(Set(peoplePluralKeys), Set(expected.keys))
        let peopleSource = try String(contentsOf: catalogURL().deletingLastPathComponent()
            .appendingPathComponent("BearyPeople.swift"), encoding: .utf8)
            .replacingOccurrences(of: "\\s+", with: "", options: .regularExpression)
        for (key, fixture) in expected {
            let entry = try XCTUnwrap(strings[key] as? [String: Any])
            let localizations = try XCTUnwrap(entry["localizations"] as? [String: Any])
            let en = try XCTUnwrap(localizations["en"] as? [String: Any])
            let zh = try XCTUnwrap(localizations["zh-Hans"] as? [String: Any])
            let zhUnit = try XCTUnwrap(zh["stringUnit"] as? [String: Any])
            XCTAssertEqual(zhUnit["value"] as? String, fixture.zh)
            let variations = try XCTUnwrap(en["variations"] as? [String: Any])
            let plural = try XCTUnwrap(variations["plural"] as? [String: Any])
            func value(_ kind: String) throws -> String {
                try XCTUnwrap(((plural[kind] as? [String: Any])?["stringUnit"] as? [String: Any])?["value"] as? String)
            }
            XCTAssertEqual(String(format: try value("one"), 1), fixture.one)
            XCTAssertEqual(String(format: try value("other"), 2), fixture.other)
            XCTAssertTrue(peopleSource.contains("NSString.localizedStringWithFormat(NSLocalizedString(\"\(key)\",comment:\"\")asNSString,\(fixture.argument))asString"))
            XCTAssertFalse(peopleSource.contains("String(format:NSLocalizedString(\"\(key)\""))
        }
        // The list's verified positive count still uses the catalog plural;
        // zero and unverified projections must not invent a subtitle or AX value.
        let listStart = try XCTUnwrap(peopleSource.range(of: "finalclassBearyPeopleListViewController:"))
        let detailStart = try XCTUnwrap(peopleSource.range(of: "finalclassBearyPersonDetailViewController:"))
        let listSource = String(peopleSource[listStart.lowerBound..<detailStart.lowerBound])
        XCTAssertTrue(listSource.contains("letprojected=isCurrent()?rowsByPersonID[person.id]:nil"))
        XCTAssertTrue(listSource.contains("letcountText=projected.map{rowinrow.mentionsCount==0?\"\":NSString.localizedStringWithFormat(NSLocalizedString(\"people.mentions_format\",comment:\"\")asNSString,row.mentionsCount)asString}??\"\""))
        XCTAssertTrue(listSource.contains("row.configure(person:person,countText:countText,photoRefs:refs,"))
        XCTAssertFalse(listSource.contains("people.no_mentions"))
        XCTAssertTrue(peopleSource.contains("countLabel.isHidden=countText.isEmpty"))
        XCTAssertTrue(peopleSource.contains("openButton.accessibilityValue=countText.isEmpty?nil:countText"))
        // A zero count has no timeline row or placeholder, including in detail.
        let detailSource = String(peopleSource[detailStart.lowerBound...])
        XCTAssertTrue(detailSource.contains("case2:returnhasPublishedContent?mentions.count:0"))
        XCTAssertFalse(detailSource.contains("people.no_mentions"))
        XCTAssertTrue(peopleSource.contains("ifphotoRefs.isEmpty{cell.textLabel?.text=NSLocalizedString(\"people.detail.no_photos\",comment:\"\")"))
    }

    /// Two integer counts cannot share a plural variation in a string catalog.
    /// Keep the approved count-first label style for past-year summaries and
    /// verify the actual formatted lines for a one-entry year and a busy day.
    func testPastAnnualReportCountLabelsDoNotUseInvalidPlurals() throws {
        let json = try catalogJSON()
        let strings = try XCTUnwrap(json["strings"] as? [String: Any])
        func format(_ key: String, _ language: String) throws -> String {
            let entry = try XCTUnwrap(strings[key] as? [String: Any])
            let localizations = try XCTUnwrap(entry["localizations"] as? [String: Any])
            let localized = try XCTUnwrap(localizations[language] as? [String: Any])
            XCTAssertNil(localized["variations"], "Multiple numeric arguments must not use a single plural variation")
            return try XCTUnwrap((localized["stringUnit"] as? [String: Any])?["value"] as? String)
        }
        let most = try format("annual_report.trivia_most_day_past", "en")
        let share = try format("annual_report.share_fallback_past", "en")
        XCTAssertEqual(String(format: most, 1, 2025), "Entries that day: 1, the most in 2025")
        XCTAssertEqual(String(format: most, 2, 2025), "Entries that day: 2, the most in 2025")
        XCTAssertEqual(String(format: share, 2025, 1, 1), "My 2025 annual report: entries 1, days written 1.")
        XCTAssertEqual(String(format: share, 2025, 2, 1), "My 2025 annual report: entries 2, days written 1.")
        XCTAssertEqual(String(format: share, 2025, 0, 0), "My 2025 annual report: entries 0, days written 0.")
        XCTAssertEqual(share, try format("annual_report.share_fallback", "en"))
        XCTAssertEqual(try format("annual_report.trivia_most_day_past", "zh-Hans"), "那天写了 %d 篇，是%d年最多产的一天")
        XCTAssertEqual(try format("annual_report.share_fallback_past", "zh-Hans"), "我的 %d 年度报告：这一年写了 %d 篇日记，写了 %d 天。")
    }

    func testUsageDescriptionKeysHaveChineseAndEnglish() throws {
        let appDir = URL(fileURLWithPath: #file)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("App")
        let plistURL = appDir.appendingPathComponent("Info.plist")
        let catalogURL = appDir.appendingPathComponent("InfoPlist.xcstrings")
        let plistData = try Data(contentsOf: plistURL)
        let plist = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: plistData, options: [], format: nil)
                as? [String: Any]
        )
        let usageKeys = plist.keys.filter { $0.hasSuffix("UsageDescription") }.sorted()
        XCTAssertEqual(usageKeys.count, 8, "Info.plist UsageDescription 键数量变化：\(usageKeys)")
        let catalog = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: catalogURL)) as? [String: Any]
        )
        let strings = try XCTUnwrap(catalog["strings"] as? [String: Any])
        for key in usageKeys {
            let plistValue = try XCTUnwrap(plist[key] as? String, "Info.plist 缺文案：\(key)")
            XCTAssertFalse(plistValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, key)
            let entry = try XCTUnwrap(strings[key] as? [String: Any], "InfoPlist.xcstrings 缺键：\(key)")
            let localizations = try XCTUnwrap(entry["localizations"] as? [String: Any], key)
            for language in ["zh-Hans", "en"] {
                let localization = try XCTUnwrap(
                    localizations[language] as? [String: Any], "\(key) 缺 \(language)"
                )
                let unit = try XCTUnwrap(localization["stringUnit"] as? [String: Any], "\(key) \(language)")
                let value = try XCTUnwrap(unit["value"] as? String, "\(key) \(language)")
                XCTAssertFalse(
                    value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                    "\(key) 的 \(language) 为空"
                )
            }
        }
        let appleMusic = try XCTUnwrap(strings["NSAppleMusicUsageDescription"] as? [String: Any])
        let appleLocalizations = try XCTUnwrap(appleMusic["localizations"] as? [String: Any])
        let english = try XCTUnwrap(
            ((appleLocalizations["en"] as? [String: Any])?["stringUnit"] as? [String: Any])?["value"] as? String
        )
        XCTAssertTrue(english.localizedCaseInsensitiveContains("Apple Music"))
    }

    func testCatalogSourceLanguageIsChinese() throws {
        let json = try catalogJSON()
        XCTAssertEqual(json["sourceLanguage"] as? String, "zh-Hans")
        XCTAssertEqual(json["version"] as? String, "1.0")
    }

    func testShareRenderFailureDoesNotDescribePhotoSaving() throws {
        let strings = try XCTUnwrap(try catalogJSON()["strings"] as? [String: Any])
        func value(_ key: String, language: String) throws -> String {
            let entry = try XCTUnwrap(strings[key] as? [String: Any])
            let localizations = try XCTUnwrap(entry["localizations"] as? [String: Any])
            let localization = try XCTUnwrap(localizations[language] as? [String: Any])
            let unit = try XCTUnwrap(localization["stringUnit"] as? [String: Any])
            return try XCTUnwrap(unit["value"] as? String)
        }
        let renderKey = "share_image.generation_failed"
        let saveKey = "timeline.toast.image_save_failed"
        XCTAssertEqual(try value(renderKey, language: "zh-Hans"), "图片生成失败，请重试")
        XCTAssertEqual(try value(renderKey, language: "en"), "Couldn't generate the image. Try again.")
        for language in ["zh-Hans", "en"] {
            XCTAssertNotEqual(try value(renderKey, language: language), try value(saveKey, language: language))
        }
    }

    func testSampleKeysHaveChineseAndEnglish() throws {
        let json = try catalogJSON()
        let strings = try XCTUnwrap(json["strings"] as? [String: Any])
        for (key, zhExpected) in Self.sampleKeys {
            let entry = try XCTUnwrap(strings[key] as? [String: Any], "catalog 缺 key：\(key)")
            let localizations = try XCTUnwrap(entry["localizations"] as? [String: Any])
            let zh = try XCTUnwrap(((localizations["zh-Hans"] as? [String: Any])?["stringUnit"] as? [String: Any])?["value"] as? String)
            let en = try XCTUnwrap(((localizations["en"] as? [String: Any])?["stringUnit"] as? [String: Any])?["value"] as? String)
            XCTAssertEqual(zh, zhExpected, "zh 值与期望的中文原文不一致：\(key)")
            XCTAssertFalse(en.isEmpty, "en 值为空：\(key)")
            XCTAssertNotEqual(en, zh, "en 值与中文相同，未翻译：\(key)")
            XCTAssertEqual(
                en.components(separatedBy: "%@").count - 1,
                zh.components(separatedBy: "%@").count - 1,
                "en 占位符 %@ 个数与中文不一致：\(key)"
            )
        }
    }

    func testCatalogHasNoEmptyEnglishValue() throws {
        let json = try catalogJSON()
        let strings = try XCTUnwrap(json["strings"] as? [String: Any])
        XCTAssertGreaterThanOrEqual(strings.count, Self.sampleKeys.count)
        for (key, entry) in strings {
            guard let entry = entry as? [String: Any],
                  let localizations = entry["localizations"] as? [String: Any],
                  let enLocalization = localizations["en"] as? [String: Any] else {
                XCTFail("缺 en 翻译：\(key)")
                continue
            }
            // 英文计数串可走 plural variation（one/other），无 stringUnit；
            // 两种形态都要求值存在且非空，variation 须 one 与 other 齐全。
            if let enUnit = enLocalization["stringUnit"] as? [String: Any],
               let en = enUnit["value"] as? String {
                XCTAssertFalse(en.isEmpty, "en 值为空：\(key)")
            } else if let plural = (enLocalization["variations"] as? [String: Any])?["plural"] as? [String: Any] {
                for form in ["one", "other"] {
                    let value = ((plural[form] as? [String: Any])?["stringUnit"] as? [String: Any])?["value"] as? String
                    XCTAssertFalse(value?.isEmpty ?? true, "en 复数变体 \(form) 为空：\(key)")
                }
            } else {
                XCTFail("缺 en 翻译：\(key)")
            }
        }
    }

    /// 字面量 key 引用完整性：App 目录 Swift 里 NSLocalizedString("...") /
    /// String(localized: "...") 的字面量 key 必须在 Catalog 里存在，
    /// 缺 key 时界面会直接显示原始 key（2026-12-17 MCP 删除密钥取消按钮
    /// 漏 key 实证）。插值拼接的 key（如 "memory.weather.\\(key)"）跳过，
    /// 由各自模块的 key 表保证。扫不到文件直接失败，防路径失效假绿。
    func testLiteralLocalizedKeysExistInCatalog() throws {
        let json = try catalogJSON()
        let strings = try XCTUnwrap(json["strings"] as? [String: Any])
        let testFile = URL(fileURLWithPath: #file)
        let appDir = testFile
            .deletingLastPathComponent() // BearyI18nCatalogTests.swift
            .deletingLastPathComponent() // BearyCoreTests/ -> ios/App/
            .appendingPathComponent("App")
        let files = try FileManager.default.contentsOfDirectory(at: appDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        XCTAssertGreaterThan(files.count, 100, "扫到的 Swift 文件太少，路径可能失效：\(appDir.path)")
        let pattern = try NSRegularExpression(pattern: #"(?:NSLocalizedString|String\(localized:)\s*\(\s*"([^"\\]+)""#)
        var checked = 0
        var missing: [String] = []
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            let range = NSRange(text.startIndex..., in: text)
            for match in pattern.matches(in: text, range: range) {
                guard let keyRange = Range(match.range(at: 1), in: text) else { continue }
                let key = String(text[keyRange])
                if key.contains("\\(") { continue }
                checked += 1
                if strings[key] == nil { missing.append("\(file.lastPathComponent): \(key)") }
            }
        }
        XCTAssertGreaterThan(checked, 1000, "扫到的字面量 key 太少，正则可能失效")
        XCTAssertTrue(missing.isEmpty, "Catalog 缺 key（界面会显示原始 key）：\(missing.joined(separator: ", "))")
    }

    /// 英文计数单复数规则（2026-12-17 收窄为可检查口径）：
    /// 英文值里第一个占位符是整数、且紧跟可数名词复数形
    /// （如 "%d entries"、"Move %d entries…"）的 key，必须配
    /// plural one/other 变体，且 one 与 other 不同——否则数量为 1
    /// 时会显示 "1 entries"。调用方须走 localizedStringWithFormat
    /// 才会按数量选变体（String(format:) 不处理复数规则）。
    /// 例外（第一个数字不是可数计数、恒不为 1，写明理由）：
    ///  - annual_report.dots_kicker：第一个数字是一年的天数（365/366）；
    ///  - composer.over_limit_toast：第一个数字是字数上限。
    /// 多数字串里排在后面的可数名词（如 "Most in month %d: %d entries"）
    /// 复数变体选不了（变体按第一个数字选），不在本规则内，
    /// 靠改写英文语序或拆串处理，见文案规范。含两个以上数字占位符的
    /// 串也不能配 plural 变体：xcstrings 编译器推断不出按哪个数字选
    /// 变体，会直接编译报错（2026-12-17 #3718 实证）；这类串一律改写
    /// 英文为名词前置（如 "Entries: %d · …"）避开单复数。
    func testEnglishCountableFirstNumberHasPluralVariants() throws {
        let json = try catalogJSON()
        let strings = try XCTUnwrap(json["strings"] as? [String: Any])
        let exceptions: Set<String> = [
            "annual_report.dots_kicker",
            "composer.over_limit_toast",
        ]
        let nouns = "entries|drafts|photos|days|characters|times|pages|tags|attachments|videos|diaries|devices|Devices|items|benefits|grants|calls|bookmarks|places|cities|months|years|minutes|hours|nights|marks|passages|copies|saves|images|Attempts|photo\\(s\\)"
        let pattern = try NSRegularExpression(
            pattern: "^[^%]*%(?:lld|ld|d)\\s+(?:diary\\s+|original\\s+|late\\s+|exclamation\\s+|offline\\s+|deleted\\s+|conflict\\s+|Failed\\s+)?(?:\(nouns))\\b"
        )
        var checked = 0
        var violations: [String] = []
        for (key, entry) in strings {
            if exceptions.contains(key) { continue }
            guard let entry = entry as? [String: Any],
                  let enLocalization = (entry["localizations"] as? [String: Any])?["en"] as? [String: Any]
            else { continue }
            if let plural = (enLocalization["variations"] as? [String: Any])?["plural"] as? [String: Any] {
                let one = ((plural["one"] as? [String: Any])?["stringUnit"] as? [String: Any])?["value"] as? String
                let other = ((plural["other"] as? [String: Any])?["stringUnit"] as? [String: Any])?["value"] as? String
                // 两个以上数字占位符禁止配 plural 变体（编译器报错，
                // 见上）；这类串必须改写语序，不能靠变体。
                if let other {
                    let numerical = try NSRegularExpression(pattern: "%(?:lld|ld|d|\\.\\d+f|f)")
                    if numerical.numberOfMatches(in: other, range: NSRange(other.startIndex..., in: other)) > 1 {
                        violations.append(key)
                    }
                }
                if let other, pattern.firstMatch(in: other, range: NSRange(other.startIndex..., in: other)) != nil {
                    checked += 1
                    if one == nil || one == other { violations.append(key) }
                    // one/other/zh 占位符序列必须一致（类型与顺序），
                    // 否则 localizedStringWithFormat 变参会错位。
                    let specPattern = try NSRegularExpression(pattern: "%(?:lld|ld|d|@|\\.\\d+f|f|%)")
                    func specs(_ value: String) -> [String] {
                        specPattern.matches(in: value, range: NSRange(value.startIndex..., in: value))
                            .compactMap { Range($0.range, in: value).map { String(value[$0]) } }
                    }
                    let zh = ((entry["localizations"] as? [String: Any])?["zh-Hans"] as? [String: Any])
                        .flatMap { ($0["stringUnit"] as? [String: Any])?["value"] as? String }
                    if let one, specs(one) != specs(other) { violations.append(key) }
                    if let zh, specs(zh) != specs(other) { violations.append(key) }
                }
            } else if let en = (enLocalization["stringUnit"] as? [String: Any])?["value"] as? String,
                      pattern.firstMatch(in: en, range: NSRange(en.startIndex..., in: en)) != nil {
                // 两个以上数字占位符配不了 plural 变体（编译器推断
                // 不出按哪个数字选），靠改写语序处理，不在本规则内。
                let numerical = try NSRegularExpression(pattern: "%(?:lld|ld|d|\\.\\d+f|f)")
                let count = numerical.numberOfMatches(in: en, range: NSRange(en.startIndex..., in: en))
                if count <= 1 {
                    checked += 1
                    violations.append(key)
                }
            }
        }
        XCTAssertGreaterThan(checked, 80, "扫到的可数计数 key 太少，正则可能失效")
        XCTAssertTrue(violations.isEmpty, "英文计数缺单复数变体（1 时会显示复数形）：\(violations.sorted().joined(separator: ", "))")
    }

    /// Catalog 原文不得有重复 JSON key（2026-12-20 实证）：
    /// settings.export.partial_message 与
    /// trash.downgrade_prompt.message_format 的 localizations
    /// 各有两份 "en"（旧 plural＋新 stringUnit），
    /// JSONSerialization 与其它解析器对重复 key 取舍不一致，
    /// 上面的单复数测试读到旧 plural 假绿，运行时却可能显示
    /// 新文案的 "1 entries"。JSONSerialization 解析后重复 key
    /// 已塌陷查不出来，故扫原文：逐对象记录 key 集，同一对象
    /// 内 key 重现即违规。字符串值后不会跟冒号，据此认 key。
    func testCatalogHasNoDuplicateJSONKeys() throws {
        let raw = try String(contentsOf: catalogURL(), encoding: .utf8)
        var stack: [Set<String>?] = []
        var duplicates: [String] = []
        var index = raw.startIndex
        while index < raw.endIndex {
            let ch = raw[index]
            if ch == "\"" {
                var cursor = raw.index(after: index)
                var value = ""
                var escaped = false
                while cursor < raw.endIndex {
                    let c = raw[cursor]
                    if escaped {
                        value.append(c)
                        escaped = false
                    } else if c == "\\" {
                        escaped = true
                    } else if c == "\"" {
                        break
                    } else {
                        value.append(c)
                    }
                    cursor = raw.index(after: cursor)
                }
                var look = cursor < raw.endIndex ? raw.index(after: cursor) : cursor
                while look < raw.endIndex, raw[look] == " " || raw[look] == "\n" || raw[look] == "\t" {
                    look = raw.index(after: look)
                }
                if look < raw.endIndex, raw[look] == ":",
                   let top = stack.last, var keys = top {
                    if keys.contains(value) { duplicates.append(value) }
                    keys.insert(value)
                    stack[stack.count - 1] = keys
                }
                index = cursor < raw.endIndex ? raw.index(after: cursor) : cursor
                continue
            } else if ch == "{" {
                stack.append(Set<String>())
            } else if ch == "[" {
                stack.append(nil)
            } else if ch == "}" || ch == "]" {
                if !stack.isEmpty { stack.removeLast() }
            }
            index = raw.index(after: index)
        }
        XCTAssertTrue(stack.isEmpty, "Catalog 原文括号不平衡，扫描失效")
        XCTAssertTrue(duplicates.isEmpty, "Catalog 有重复 JSON key（解析器取舍不一致会假绿）：\(duplicates.joined(separator: ", "))")
    }

    /// 界面去油左移硬检查（2026-12-23）：已删的 42 个死文案键
    /// （旧引导付费残键含硬编码价格、反馈电量/型号、周日键等）
    /// 不得复活；新死键靠审计逐键核后往此表加。
    func testRemovedDeadKeysStayRemoved() throws {
        let json = try catalogJSON()
        let strings = try XCTUnwrap(json["strings"] as? [String: Any])
        let removed: [String] = [
            "feedback.battery_level",
            "feedback.battery_state",
            "feedback.battery_charging",
            "feedback.battery_not_charging",
            "feedback.battery_full",
            "feedback.device_model",
            "feedback.no_email_copied_text_only",
            "timeline.weekday.mon",
            "timeline.weekday.tue",
            "timeline.weekday.wed",
            "timeline.weekday.thu",
            "timeline.weekday.fri",
            "timeline.weekday.sat",
            "timeline.weekday.sun",
            "onboarding.plant.plus_card_title",
            "onboarding.plant.plus_card_detail",
            "onboarding.plant.plus_line",
            "onboarding.plant.free_button",
            "onboarding.plant.free_line",
            "onboarding.plant.trial_button",
            "onboarding.plant.title_fill",
            "onboarding.plant.subtitle_fill",
            "onboarding.plant.chip_today",
            "onboarding.plant.chip_ate",
            "onboarding.plant.chip_tired",
            "onboarding.plant.meta_footnote",
            "onboarding.plant.voice_format",
            "onboarding.plant.page_format",
            "onboarding.import.title",
            "onboarding.import.subtitle",
            "onboarding.import.button",
            "onboarding.import.skip",
            "onboarding.import.footnote",
            "onboarding.import.contact_prefix",
            "date.month_day",
            "common.parallel_separator",
            "composer.draft_box_unavailable_while_editing",
            "composer.empty_prompt.accessibility_hint",
            "profile.stats.this_month",
            "profile.stats.total_characters",
            "template.picker.preset_section",
            "widget.stats.streak",
        ]
        let revived = removed.filter { strings[$0] != nil }
        XCTAssertTrue(revived.isEmpty, "死文案键复活：\(revived.joined(separator: ", "))")
    }
}

// ===== 设置搜索索引防漂移（2026-12-24 专家审计问题 1）=====
// 索引是手写清单、真实行在各设置文件里，两边曾双向漂移：幻影
// 「同步日志」搜得到、首行缩进/智能算法/系统搜索/JSON 真实行
// 搜不到、游客能搜进被藏的登录专属行。测试 target 无宿主 App、
// 引不了设置 VC，故照本文件既有口径读仓库源码对账：
//  - 索引每条 titleKey 必须在 App 源码里有真实行引用
//    （NSLocalizedString("key")，索引自身的 titleKey: 不算）；
//  - 设置各文件里 title: NSLocalizedString("key") 的行标题必须
//    在索引里，或在下面显式豁免名单里（组名/副标题/弹层动作/
//    空态等不是可搜设置行）；新加设置行不补索引即红；
//  - 登录专属行必须标 availability，游客过滤不许被删。
// 豁免名单过期（不再是行标题或已进索引）同样红，防名单烂掉。

final class BearySettingsSearchIndexTests: XCTestCase {

    /// 不是可搜设置行的 title: 字面量（组名、副标题、弹层/确认
    /// 动作、空态、选项行）；新行若确属此类，加到这里并写明类别。
    private static let rowTitleExemptions: Set<String> = [
        // 组名/页名（索引 groupKey 已覆盖，不单独成条）
        "settings.data_sync_group", "settings.account_privacy_group",
        "settings.personalize.title", "settings.general_group",
        "settings.help_feedback.title", "settings.privacy.peek_group",
        "settings.privacy.collect_group", "drawer.settings",
        // 副标题（随主行一起搜，关键词已带）
        "settings.backup.subtitle", "settings.markdown_export.subtitle",
        "settings.json_export.subtitle", "settings.import.subtitle",
        "settings.upload_quality.original_subtitle",
        "settings.upload_quality.compressed_subtitle",
        // 选项/动作/空态（点主行进去才出现，不是设置行本身）
        "settings.upload_quality.original", "settings.upload_quality.compressed",
        "settings.image_layout.row", "settings.image_layout.grid",
        "settings.image_layout.carousel", "settings.restore_defaults.action",
        "settings.devices.empty", "settings.devices.logout_action",
        "settings.devices.logout_others", "settings.repair.confirm_action",
        "settings.security.passkey_add", "settings.security.passkey_delete",
        "settings.security.passkey_delete_confirm_title",
        "settings.privacy.location_permission_title",
        "settings.privacy.open_system_settings",
        "local_notifications.permission_off_title",
        "common.cancel", "common.clear", "common.load_failed",
        "common.login_action",
        // PDF 范围说明仅为弹层副标题，行扫描也会匹配 subtitle:。
        "pdf.r62.ordinary",
        // 导入/导出二级选择：四个格式已收口到同一个可搜索导出入口；
        // 本组弹层动作由下方 testTransferMenuSearchRoutes 单独对账。
        "settings.backup.title", "settings.markdown_export.title",
        "pdf.r62.title", "settings.json_export.title", "settings.import.confirm", "topbar.back",
    ]

    /// 游客藏行、索引须标 availability 的登录专属行。
    private static let loginOnlyTitleKeys: Set<String> = [
        "settings.security.mcp_title", "settings.privacy.transcript_title",
        "settings.devices.title", "settings.security.passkey_title",
        "editprofile.title", "settings.account.delete_account",
    ]

    private func appDir() -> URL {
        URL(fileURLWithPath: #file)
            .deletingLastPathComponent() // BearyI18nCatalogTests.swift
            .deletingLastPathComponent() // BearyCoreTests/ -> ios/App/
            .appendingPathComponent("App")
    }

    private func source(_ name: String) throws -> String {
        try String(contentsOf: appDir().appendingPathComponent(name), encoding: .utf8)
    }

    private func captures(_ pattern: String, in text: String) throws -> [String] {
        let regex = try NSRegularExpression(pattern: pattern)
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).compactMap {
            Range($0.range(at: 1), in: text).map { String(text[$0]) }
        }
    }

    /// 已删功能的词不许留在用户可见文案里（2026-12-25 专家 C 组：
    /// E2E 去掉后 FAQ 仍叫用户别粘贴恢复码）。devmode.* 是旧密文迁移
    /// 诊断的内部面，豁免；其余键中英值（含复数变体）都查。
    func testRemovedFeatureWordsStayOutOfUserCopy() throws {
        let banned = ["恢复码", "端到端", "e2e", "recovery code"]
        for (key, language, value) in try catalogValues() where !key.hasPrefix("devmode.") {
            let lowered = value.lowercased()
            for word in banned {
                XCTAssertFalse(lowered.contains(word),
                               "用户文案残留已删功能词「\(word)」：\(key) [\(language)]")
            }
        }
    }

    /// 中文值不许出现「汉字 空格 汉字」的英文式词间空格（2026-12-25
    /// 专家 C 组：MCP 设置 8 键中招）。搜索关键词键靠空格分隔，豁免。
    func testChineseValuesHaveNoSpuriousSpaces() throws {
        let pattern = try NSRegularExpression(pattern: "[\\u4E00-\\u9FFF] [\\u4E00-\\u9FFF]")
        for (key, language, value) in try catalogValues()
        where language == "zh-Hans" && !key.hasPrefix("settings.search.keywords.") {
            let range = NSRange(value.startIndex..., in: value)
            XCTAssertNil(pattern.firstMatch(in: value, range: range),
                         "中文值有多余空格：\(key) = \(value)")
        }
    }

    /// 备份/导出当前不含暗格（excludes 含 vault），分享与验证文案就
    /// 不许说「全部日记/完整恢复」，且须明说不含暗格（2026-12-25
    /// 专家 C 组）。导出定版改为完整包含暗格落地时，本测试与文案
    /// 须同步翻面。删除数据等其他「全部日记」不在此列，故只查这四键。
    func testBackupExportCopyDoesNotClaimAllDiaries() throws {
        let keys = [
            "settings.backup.unencrypted_notice",
            "settings.backup.verify_reason",
            "settings.export.verify_reason",
            "settings.markdown_export.scope_note",
        ]
        let values = try catalogValues()
        for key in keys {
            let zh = try XCTUnwrap(values.first { $0.key == key && $0.language == "zh-Hans" }?.value, key)
            let en = try XCTUnwrap(values.first { $0.key == key && $0.language == "en" }?.value, key)
            XCTAssertFalse(zh.contains("全部日记"), "备份/导出文案不许说全部日记：\(key)")
            XCTAssertFalse(zh.contains("完整恢复"), "备份/导出文案不许说完整恢复：\(key)")
            XCTAssertTrue(zh.contains("不含暗格"), "备份/导出文案须明说不含暗格：\(key)")
            let lowered = en.lowercased()
            XCTAssertFalse(lowered.contains("all diaries"), "backup/export copy must not claim all diaries: \(key)")
            XCTAssertFalse(lowered.contains("restore everything"), "backup/export copy must not claim full restore: \(key)")
        }
    }

    /// 目录全部 (key, 语言, 值)，含复数变体，供词表/排版契约测试共用。
    private func catalogValues() throws -> [(key: String, language: String, value: String)] {
        let strings = try XCTUnwrap(try catalogJSON()["strings"] as? [String: Any])
        var result: [(key: String, language: String, value: String)] = []
        for (key, entry) in strings {
            guard let localizations = (entry as? [String: Any])?["localizations"] as? [String: Any] else { continue }
            for (language, localization) in localizations {
                guard let localization = localization as? [String: Any] else { continue }
                if let value = (localization["stringUnit"] as? [String: Any])?["value"] as? String {
                    result.append((key, language, value))
                }
                if let plural = (localization["variations"] as? [String: Any])?["plural"] as? [String: Any] {
                    for form in plural.values {
                        if let value = ((form as? [String: Any])?["stringUnit"] as? [String: Any])?["value"] as? String {
                            result.append((key, language, value))
                        }
                    }
                }
            }
        }
        XCTAssertGreaterThan(result.count, 4000, "目录值太少，解析可能失效")
        return result
    }

    func testTransferMenuSearchRoutes() throws {
        let layout = try source("BearySettingsViewControllerLayout.swift")
        let lines = layout.components(separatedBy: "\n")
        let exportRows = lines.filter { $0.contains("titleKey: \"settings.import_export.export\"") }
        XCTAssertEqual(exportRows.count, 1, "保留唯一统一导出搜索入口")
        let exportRow = try XCTUnwrap(exportRows.first)
        XCTAssertTrue(exportRow.contains("action: #selector(openExportFormats)"),
                      "搜索格式应打开选择器，不直接导出")

        let formatKeys = ["settings.backup.title", "settings.markdown_export.title",
                          "pdf.r62.title", "settings.json_export.title"]
        XCTAssertTrue(layout.contains(#"title: NSLocalizedString("pdf.r62.title", comment: ""), subtitle: NSLocalizedString("pdf.r62.ordinary""#))
        XCTAssertFalse(exportRow.contains("pdf.r62.ordinary"))
        let keywordList = try XCTUnwrap(captures(#"keywordKeys: \[([^\]]*)\]"#, in: exportRow).first)
        let aliases = Set(try captures(#""([^"]+)""#, in: keywordList))
        for key in formatKeys {
            XCTAssertTrue(aliases.contains(key), "统一导出入口漏格式搜索别名：\(key)")
        }
        let indexKeys = Set(try captures(#"titleKey: "([^"]+)""#, in: layout))
        for key in formatKeys + ["settings.import.confirm", "topbar.back"] {
            XCTAssertFalse(indexKeys.contains(key), "弹层选项不应变成独立搜索入口：\(key)")
        }
        let importRows = lines.filter { $0.contains("titleKey: \"settings.import.title\"") }
        XCTAssertEqual(importRows.count, 1)
        XCTAssertTrue(try XCTUnwrap(importRows.first).contains("action: #selector(openImportPickerFromSearch)"))
        for selector in ["backupButtonTapped", "exportMarkdownButtonTapped", "exportButtonTapped"] {
            XCTAssertFalse(lines.contains { $0.contains("titleKey:") && $0.contains("#selector(\(selector))") },
                           "设置搜索不能直接执行导出：\(selector)")
        }
        let menu = try XCTUnwrap(layout.range(of: "private func showImportExportChoices("))
        let formats = try XCTUnwrap(layout.range(of: "private func showExportFormats("))
        let end = try XCTUnwrap(layout.range(of: "@objc func openStorageSettingsPage()"))
        let actionPattern = #"BearyConfirmSheet.Action\(title: NSLocalizedString\("([^"]+)""#
        XCTAssertEqual(try captures(actionPattern, in: String(layout[menu.lowerBound..<formats.lowerBound])),
                       ["settings.import.confirm", "settings.import_export.export"])
        XCTAssertEqual(try captures(actionPattern, in: String(layout[formats.lowerBound..<end.lowerBound])),
                       formatKeys + ["topbar.back"])
    }

    func testSearchIndexMatchesRealSettingsRows() throws {
        let layout = try source("BearySettingsViewControllerLayout.swift")
        let indexKeys = try captures(#"titleKey: "([^"]+)""#, in: layout)
        XCTAssertGreaterThan(indexKeys.count, 50, "索引条目太少，解析可能失效")
        XCTAssertEqual(Set(indexKeys).count, indexKeys.count, "索引有重复 titleKey")
        let indexSet = Set(indexKeys)
        XCTAssertFalse(indexSet.contains("settings.sync_prefs.log_title"),
                       "幻影「同步日志」不许回索引")

        // 索引 → 真实行：每条 titleKey 须有真实行引用。
        let files = try FileManager.default.contentsOfDirectory(
            at: appDir(), includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        XCTAssertGreaterThan(files.count, 100, "扫到的 Swift 文件太少，路径可能失效")
        var allSource = ""
        for file in files {
            allSource += (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        }
        for key in indexSet {
            XCTAssertTrue(allSource.contains("NSLocalizedString(\"\(key)\""),
                          "索引条目无真实行引用（幻影条目）：\(key)")
        }

        // 真实行 → 索引：设置各文件的行标题须在索引或豁免名单。
        let rowFiles = [
            "BearySettingsViewControllerLayout.swift",
            "BearySettingsViewControllerGeneral.swift",
            "BearySettingsViewControllerFeedback.swift",
            "BearySettingsViewControllerAccount.swift",
            "BearySettingsSubpages.swift",
            "BearySettingsSubpages2.swift",
            "BearySyncSettingsViewController.swift",
        ]
        var rowKeys = Set<String>()
        for name in rowFiles {
            rowKeys.formUnion(try captures(
                #"title:\s*NSLocalizedString\("([^"]+)""#, in: source(name)))
        }
        XCTAssertGreaterThan(rowKeys.count, 50, "行标题太少，解析可能失效")
        let unindexed = rowKeys.subtracting(indexSet)
            .subtracting(Self.rowTitleExemptions).sorted()
        XCTAssertTrue(unindexed.isEmpty,
                      "真实设置行未进搜索索引（补索引或写明豁免）：\(unindexed)")
        let staleExemptions = Self.rowTitleExemptions
            .intersection(indexSet).union(
                Self.rowTitleExemptions.subtracting(rowKeys)).sorted()
        XCTAssertTrue(staleExemptions.isEmpty,
                      "豁免名单过期（已进索引或已不是行标题）：\(staleExemptions)")

        // 登录专属行须标 availability，且游客过滤还在。
        for key in Self.loginOnlyTitleKeys {
            XCTAssertTrue(indexSet.contains(key), "登录专属行不在索引：\(key)")
            let line = layout.components(separatedBy: "\n")
                .first { $0.contains("titleKey: \"\(key)\"") } ?? ""
            XCTAssertTrue(line.hasSuffix(", availability: .account),") && !line.contains("#selector(openMCPSettingsPage, availability:"),
                          "登录专属行未标 availability：\(key)")
        }
        XCTAssertFalse(layout.range(of: #"#selector\([^)]*,\s*availability:"#, options: .regularExpression) != nil, "availability belongs to the index entry, not a selector")
        XCTAssertTrue(layout.contains("case .account: return SessionManager.shared.currentUser?.id != nil"),
                      "游客过滤被删，登录专属行会漏给游客搜")
    }

    /// 专家 F16-3：五个 AppShortcut 语音短语的抽取键在 catalog
    /// 都有 zh-Hans 译文且含 ${applicationName} 占位，中文 Siri
    /// 才喊得醒；短语源串在 SceneDelegate，键形如抽取格式。
    func testAppShortcutPhrasesHaveChineseLocalization() throws {
        let json = try catalogJSON()
        let strings = try XCTUnwrap(json["strings"] as? [String: Any])
        let phraseKeys = [
            "Write a diary in ${applicationName}",
            "Write an entry with ${applicationName}",
            "Capture a note in ${applicationName}",
            "Voice capture in ${applicationName}",
            "Photo capture in ${applicationName}",
        ]
        for key in phraseKeys {
            let entry = try XCTUnwrap(strings[key] as? [String: Any],
                                      "missing shortcut phrase key: \(key)")
            let localizations = try XCTUnwrap(entry["localizations"] as? [String: Any], key)
            let zh = try XCTUnwrap(localizations["zh-Hans"] as? [String: Any],
                                   "missing zh-Hans for shortcut phrase: \(key)")
            let value = try XCTUnwrap((zh["stringUnit"] as? [String: Any])?["value"] as? String)
            XCTAssertTrue(value.contains("${applicationName}"),
                          "zh phrase must keep applicationName placeholder: \(key)")
            XCTAssertTrue(value.unicodeScalars.contains { $0.value >= 0x4E00 && $0.value <= 0x9FFF },
                          "zh phrase must contain Chinese: \(key)")
        }
    }
}
