import Foundation

// ===== 设置同步：纯合并逻辑（2026-12-07）=====
// 与服务端 beary_user_settings 同款 per-key last-write-wins（updated_at 毫秒）：
//   - 远端新 → 拉下来应用；本地新 → 推上去；时间戳相等且值不同 → 远端胜（收敛到同一值）；
//   - 本地未打过时间戳（updatedAtMs == 0，从未同步过该键）时远端有值即采用远端——
//     首同步不拿本地默认值去盖别的设备上特意改过的值；远端无值时本地值随上传打上 now；
//   - 白名单之外的键一律不参与合并（服务端同款白名单，双向过滤）。
// 本文件零依赖（只 import Foundation），供 App target 与测试 target 共用。

/// 一条设置：字符串形态的值（bool 存 "true"/"false"，枚举存 rawValue）。
struct BearySettingsSyncEntry: Equatable {
    let key: String
    let value: String
    let updatedAtMs: Int64
}

/// 可同步键注册表——须与服务端 USER_SETTINGS_KEYS 保持一致（服务端是最终白名单）。
/// beary_image_layout：图片排版偏好已在 App 落地（横列／九宫格／轮播三档），
/// BearySettingsSync 的快照与应用里均已接线，改档即记账同步。
/// 本地化批4支18：全部可同步值与记账 meta 按账号分桶（见
/// BearySettingsSync.setAccount）；主题 beary_theme_mode 入分桶、快照、
/// 应用与记账，但服务端白名单未同批——在服务端 diff 部署前列入
/// awaitingServerWhitelist 门控，只分桶记账、不上传不应用，不先行
/// 被服务端过滤。回收站到期提醒 trashExpiry 同款：快照与应用早已
/// 接线、两边白名单却都缺它，本支一并入 awaiting 集，服务端 diff
/// 同批补两键，部署后删 awaiting 两行即开通。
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
        "beary_app_language",
        "beary.localNotifications.dailyReminder",
        "beary.localNotifications.pastDay",
        "beary.localNotifications.pastSelfDelivery",
        "beary_sound_enabled",
        "beary_image_layout",
    ]

    /// 客户端已接线（分桶／快照／应用／记账）、等服务端白名单同批的键：
    /// 服务端 diff 部署前不上传、不应用，避免每轮被服务端过滤拒绝、
    /// 本地时间戳却已推进造成永不收敛。部署后把键挪进 syncable。
    static let awaitingServerWhitelist: Set<String> = [
        themeKey,
        trashExpiryKey,
    ]

    /// 按账号分桶的全部键 = 可同步 + 等服务端白名单。
    static var bucketed: Set<String> { syncable.union(awaitingServerWhitelist) }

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

enum BearySettingsSyncMerge {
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
            } else if remoteEntry.value != localEntry.value {
                // 时间戳相等但值不同：远端胜，全设备收敛到同一值。
                toApply.append(remoteEntry)
            }
        }
        for (key, remoteEntry) in remoteByKey where localByKey[key] == nil {
            toApply.append(remoteEntry)
        }
        return Plan(toUpload: toUpload, toApply: toApply)
    }
}
