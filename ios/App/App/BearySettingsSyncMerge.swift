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
/// beary_image_layout 是预留键：图片排版偏好尚未在 App 落地，服务端先接受；
/// App 落地偏好后在 BearySettingsSync 的快照与应用里各补一行即自动同步。
/// 不在此列的键：
//   - 已在别处同步：beary_location_precision（日记 Worker 的 location-precision 端点）；
//   - 设备绑定：push token、设备 id、通知授权／迁移标记、后台刷新记账、角标水位；
//   - 设备安全：beary_biometric_lock_enabled（生物识别锁）、beary_privacy_mask_enabled（隐私遮罩）；
//   - 本机状态：开发者模式、诊断开关、引导已看、公告已读、缓存／草稿／法律文本、Plus 权益缓存、
//     appconfig（服务端下发）、私信未读提醒开关（私信已随本地版删除）。
enum BearySettingsSyncKeys {
    static let syncable: Set<String> = [
        "beary_data_saver_enabled",
        "beary_hires_image_policy",
        "beary_upload_quality",
        "beary_live_photo_autoplay_enabled",
        "beary_auto_fetch_location_enabled",
        "beary_auto_fetch_weather_enabled",
        "beary_app_language",
        "beary.localNotifications.dailyReminder",
        "beary.localNotifications.pastDay",
        "beary.localNotifications.pastSelfDelivery",
        "beary_sound_enabled",
        "beary_image_layout",
        "beary_search_archived_enabled",
    ]

    static func isSyncable(_ key: String) -> Bool {
        syncable.contains(key)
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
