import Foundation

// ===== 设置同步：纯合并逻辑（2026-12-07）=====
// 与服务端 beary_user_settings 同款 per-key last-write-wins（updated_at 毫秒）：
//   - 远端新 → 拉下来应用；本地新 → 推上去；时间戳相等且值不同 → 内容键字典序大者胜
//     （BearySyncTieBreak，四路统一，见下）；
//   - 本地未打过时间戳（updatedAtMs == 0，从未同步过该键）时远端有值即采用远端——
//     首同步不拿本地默认值去盖别的设备上特意改过的值；远端无值时本地值随上传打上 now；
//   - 白名单之外的键一律不参与合并（服务端同款白名单，双向过滤）。
// 本文件零依赖（只 import Foundation），供 App target 与测试 target 共用。

/// 一条设置：字符串形态的值（bool 存 "true"/"false"，枚举存 rawValue）。
struct BearySettingsSyncEntry: Codable, Equatable {
    let key: String
    let value: String
    let updatedAtMs: Int64
}

/// 可同步键注册表——须与服务端 USER_SETTINGS_KEYS 保持一致（服务端是最终白名单）。
/// beary_image_layout：图片排版偏好已在 App 落地（横列／九宫格／轮播三档），
/// BearySettingsSync 的快照与应用里均已接线，改档即记账同步。
/// 本地化批4支18：全部可同步值与记账 meta 按账号分桶（见
/// BearySettingsSync.setAccount）；主题 beary_theme_mode 与回收站
/// 到期提醒 trashExpiry 入分桶、快照、应用与记账，服务端白名单
/// 已同批补两键并部署，两键已开通上传／应用。
/// 不在此列的键：
//   - 设备绑定：push token、设备 id、通知授权／迁移标记、后台刷新记账、角标水位；
//   - 设备安全：beary_biometric_lock_enabled（生物识别锁）、beary_privacy_mask_enabled（隐私遮罩）；
//   - 本机状态：开发者模式、诊断开关、引导已看、公告已读、缓存／草稿／法律文本、Plus 权益缓存、
//     appconfig（服务端下发）、私信未读提醒开关（私信已随本地版删除）。
enum BearySettingsSyncKeys {
    /// 主题键（beary_theme_mode：system／light／dark）。
    static let themeKey = "beary_theme_mode"
    /// 回收站到期提醒键。
    static let trashExpiryKey = "beary.localNotifications.trashExpiry"

    /// 已与服务端白名单对齐、可真正上传／应用的键。
    static let syncable: Set<String> = [
        "beary_upload_quality",
        "beary_live_photo_autoplay_enabled",
        "beary_auto_fetch_location_enabled",
        "beary_auto_fetch_weather_enabled",
        "beary_app_language",
        "beary.localNotifications.dailyReminder",
        "beary.localNotifications.pastDay",
        "beary_sound_enabled",
        "beary_haptics_enabled",
        "beary_image_layout",
        themeKey,
        trashExpiryKey,
    ]

    /// 按账号分桶的全部键 = 可同步键。
    static var bucketed: Set<String> { syncable }

    static func isSyncable(_ key: String) -> Bool {
        syncable.contains(key)
    }

    static func isBucketed(_ key: String) -> Bool {
        bucketed.contains(key)
    }
}

/// 设置分桶切换判定（纯函数，供单测）：当前全局值归谁、切到目标账号
/// 时怎么载入。owner 为 nil 表示升级前遗留的全局值（无归属记录）。
enum BearySettingsBucketPlan {
    enum Decision: Equatable {
        /// 全局值已是目标账号的，不动。
        case alreadyLoaded
        /// 遗留全局值首次遇到真账号：归该账号所有（不丢现有偏好）。
        case adoptLegacy
        /// 遗留全局值遇到游客（-1）：不归游客、不重置——等真账号
        /// 登录时再归属，免游客先行把真用户偏好吞进 -1 桶后登录重置。
        case stayLegacyGuest
        /// 目标账号有桶：先存当前桶，再载入目标桶。
        case loadBucket
        /// 目标账号无桶（本机首次）：先存当前桶，再重置为默认值，
        /// 不把上一账号的值带给新账号（远端有值时同步会拉回）。
        case resetToDefaults
    }

    static func decide(owner: Int?, target: Int, targetBucketExists: Bool, guestId: Int) -> Decision {
        if owner == target { return .alreadyLoaded }
        if owner == nil {
            return target == guestId ? .stayLegacyGuest : .adoptLegacy
        }
        return targetBucketExists ? .loadBucket : .resetToDefaults
    }
}

/// 设置全集文件／LAN 交换的线形（WebDAV settings.json 与 LAN
/// opSyncSettings 共用；键名经各路编码器转 snake_case）。
struct BearySettingsSyncList: Codable {
    var settings: [BearySettingsSyncEntry]
}

/// LAN peer 设置交换钩子：快照／应用在 App-only 的
/// BearySettingsSync 里，本文件（双 target）只留注册口，
/// BearySettingsSync.init 注册；未注册时 peer 响亮失败、下轮重试。
enum BearySettingsSyncExchangeHook {
    static var handler: (([BearySettingsSyncEntry], Int) -> [BearySettingsSyncEntry]?)?
}

/// 同毫秒冲突确定性次序（第三轮专家 L2，Li 已批准）：日记／草稿／
/// 日记本／设置四路合并共用同一裁决——时间戳大者胜；同戳墓碑胜
/// 活记录（既有规则保留）；同戳同生死按内容键（内容指纹或字段
/// 数组）逐字段字典序大者胜；内容键相同即同版，不动。裁决只看两版
/// 自身、不看谁是本地／远端，两台设备互换视角必选同一版收敛，
/// 不再同刻双改互换翻转。本文件双 target，helper 放这里供四路
/// 与单测共用，不新开文件免 pbxproj 双登记。
enum BearySyncTieBreak {
    /// candidate 是否胜 existing（严格胜；同版回 false，保留既有）。
    /// 内容键是字段数组、逐字段字典序比：不拼单串——长度前缀拼串
    /// 会让次序先比长度数字（"4:Work" > "11:Work Remote"），
    /// 与内容字典序相反；逐字段比也无分隔符撞车。
    static func candidateWins<Stamp: Comparable>(
        candidateStamp: Stamp, candidateKey: [String], candidateDeleted: Bool = false,
        existingStamp: Stamp, existingKey: [String], existingDeleted: Bool = false
    ) -> Bool {
        if candidateStamp != existingStamp { return candidateStamp > existingStamp }
        if candidateDeleted != existingDeleted { return candidateDeleted }
        for (candidate, existing) in zip(candidateKey, existingKey) where candidate != existing {
            return candidate > existing
        }
        return candidateKey.count > existingKey.count
    }
}

enum BearySettingsSyncMerge {

    /// 全集交换合并（transport 腿用）：per-key LWW，同戳值字典序大者胜，
    /// 未打戳本地默认值不进合并集（首同步不盖对端特意改的值，
    /// 与 CK shouldPushSetting 同口径）；白名单外键双向过滤。
    /// 返回集即 transport 存回远端／回给调用方的全集。
    static func mergedSet(local: [BearySettingsSyncEntry],
                          remote: [BearySettingsSyncEntry]) -> [BearySettingsSyncEntry] {
        var byKey: [String: BearySettingsSyncEntry] = [:]
        for entry in remote where BearySettingsSyncKeys.isSyncable(entry.key) {
            byKey[entry.key] = entry
        }
        for entry in local where BearySettingsSyncKeys.isSyncable(entry.key) {
            guard entry.updatedAtMs > 0 else { continue }
            if let existing = byKey[entry.key],
               !BearySyncTieBreak.candidateWins(
                   candidateStamp: entry.updatedAtMs, candidateKey: [entry.value],
                   existingStamp: existing.updatedAtMs, existingKey: [existing.value]) {
                continue
            }
            byKey[entry.key] = entry
        }
        return byKey.values.sorted { $0.key < $1.key }
    }

    struct Plan {
        /// 本地新于远端（或远端无此键）：推上去。
        let toUpload: [BearySettingsSyncEntry]
        /// 远端新于本地（或本地无此键）：拉下来应用。
        let toApply: [BearySettingsSyncEntry]
    }

    /// per-key last-write-wins；白名单外键双向忽略。重复键取后者（服务端主键唯一，
    /// 这里只防脏数据把合并打崩，不依赖唯一性）。
    static func plan(local: [BearySettingsSyncEntry], remote: [BearySettingsSyncEntry]) -> Plan {
        var localByKey: [String: BearySettingsSyncEntry] = [:]
        for entry in local where BearySettingsSyncKeys.isSyncable(entry.key) { localByKey[entry.key] = entry }
        var remoteByKey: [String: BearySettingsSyncEntry] = [:]
        for entry in remote where BearySettingsSyncKeys.isSyncable(entry.key) { remoteByKey[entry.key] = entry }
        var toUpload: [BearySettingsSyncEntry] = []
        var toApply: [BearySettingsSyncEntry] = []
        for (key, localEntry) in localByKey {
            guard let remoteEntry = remoteByKey[key] else {
                toUpload.append(localEntry)
                continue
            }
            if remoteEntry.updatedAtMs > localEntry.updatedAtMs {
                toApply.append(remoteEntry)
            } else if localEntry.updatedAtMs > remoteEntry.updatedAtMs {
                toUpload.append(localEntry)
            } else if remoteEntry.value > localEntry.value {
                // 时间戳相等但值不同：值字典序大者胜（四路统一
                // tie-break），全设备不看视角收敛到同一值。
                toApply.append(remoteEntry)
            } else if localEntry.value > remoteEntry.value {
                toUpload.append(localEntry)
            }
        }
        for (key, remoteEntry) in remoteByKey where localByKey[key] == nil {
            toApply.append(remoteEntry)
        }
        return Plan(toUpload: toUpload, toApply: toApply)
    }
}

/// Restore first validates the incoming versions with winners. Ordinary
/// preferences then use last-write-wins, keeping the local value on a tie.
enum BearySettingsBackupMerge {
    /// Resolve the whole key before invoking any setter. An undated row
    /// cannot safely lose to a dated row. Conflicts below the newest
    /// version do not invalidate a later, unambiguous value.
    static func winners(
        _ entries: [(key: String, value: String, updatedAtMs: Int64?)],
        exportedAtMs: Int64?, latestAllowedMs: Int64 = .max
    ) -> [BearySettingsSyncEntry] {
        var order: [String] = []
        var newest: [String: BearySettingsSyncEntry] = [:]
        var ambiguous = Set<String>()
        var undated = Set<String>()
        for entry in entries {
            let key = entry.key
            // The existing metadata store represents millisecond stamps as Double.
            guard let stamp = entry.updatedAtMs ?? exportedAtMs,
                  stamp > 0, stamp <= latestAllowedMs, stamp < (1 << 53) else {
                undated.insert(key)
                continue
            }
            if let prior = newest[key] {
                if prior.updatedAtMs == stamp && prior.value != entry.value { ambiguous.insert(key) }
                guard stamp > prior.updatedAtMs else { continue }
            } else {
                order.append(key)
            }
            ambiguous.remove(key)
            newest[key] = BearySettingsSyncEntry(key: key, value: entry.value, updatedAtMs: stamp)
        }
        return order.compactMap { ambiguous.contains($0) || undated.contains($0) ? nil : newest[$0] }
    }

    static func stampToApply(localUpdatedAtMs: Int64,
                             entryUpdatedAtMs: Int64?,
                             exportedAtMs: Int64?) -> Int64? {
        let effective = entryUpdatedAtMs ?? exportedAtMs ?? 0
        if effective > localUpdatedAtMs { return effective }
        if effective == 0, localUpdatedAtMs == 0 { return 0 }
        return nil
    }

    /// 清单 exportedAt（ISO8601）转毫秒；解析不出回 nil，
    /// 调用方按无上界处理，不猜时间。
    static func exportedAtMs(fromISO8601 raw: String) -> Int64? {
        // ISO8601DateFormatter accepts trailing junk and can roll a bad
        // calendar day into the next month. Neither is a usable receipt.
        let shape = #"^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(?:[.][0-9]+)?(?:Z|[+-][0-9]{2}:?[0-9]{2})\z"#
        guard raw.range(of: shape, options: .regularExpression) != nil else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.isLenient = false
        formatter.dateFormat = raw.contains(".") ? "yyyy-MM-dd'T'HH:mm:ss.SSSXXXXX" : "yyyy-MM-dd'T'HH:mm:ssXXXXX"
        guard let date = formatter.date(from: raw) else { return nil }
        return Int64((date.timeIntervalSince1970 * 1000).rounded())
    }
}
