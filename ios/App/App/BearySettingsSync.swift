import Foundation

// ===== 设置同步（2026-12-07）：跨设备偏好同步 =====
// 触发点：登录／切号（SceneDelegate onUserChanged）、回前台（sceneWillEnterForeground）、
// 设置改动后（各偏好 setter 调 noteLocalChange，2 秒防抖批量上传，不逐字同步）。
// 合并：per-key last-write-wins，见 BearySettingsSyncMerge；服务端同款白名单、
// 同款 LWW，POST 回全量当前值、一趟闭环。失败静默（只记日志），下次 kick 重试，
// 不弹 toast、不挡用户。
// 账号隔离：UserDefaults 本身不分账号，同步以当前账号为准；切号即按新号拉取并应用；
// 在途回包与应用前复核账号 id，旧号回包直接丢弃。游客态（无账号）不跑同步。
// 本地时间戳记在 UserDefaults 的 beary_settings_sync_meta 里（key → 毫秒），
// 只单调递增写——用户在同步途中又改了同一项时，远端旧戳不得盖掉本地新戳。

final class BearySettingsSync {
    static let shared = BearySettingsSync()

    /// 本地改动后批量上传的防抖间隔。
    private static let changeDebounceInterval: TimeInterval = 2
    /// 各键本地写入毫秒时间戳的 UserDefaults 键（同步记账用，不参与同步本身）。
    private static let metaDefaultsKey = "beary_settings_sync_meta"

    private let queue = DispatchQueue(label: "com.beary.settingsSync")
    private var inFlight = false
    private var pendingKick = false
    private var debounceWorkItem: DispatchWorkItem?
    /// 远端应用期间 setter 不重复记本地改动（只在主线程读写：setter 与应用都在主线程）。
    private var suppressLocalChangeNotes = false

    private init() {}

    // MARK: - 触发

    /// 偏好 setter 在写档后调：只记时间戳＋防抖排队，不立即发请求。
    /// 白名单外的键直接忽略。
    func noteLocalChange(key: String) {
        guard BearySettingsSyncKeys.isSyncable(key) else { return }
        if Thread.isMainThread && suppressLocalChangeNotes { return }
        stampMeta(key: key, updatedAtMs: Self.nowMs())
        queue.async { [weak self] in
            guard let self = self else { return }
            self.debounceWorkItem?.cancel()
            let workItem = DispatchWorkItem { [weak self] in self?.kickForCurrentUser() }
            self.debounceWorkItem = workItem
            self.queue.asyncAfter(deadline: .now() + Self.changeDebounceInterval, execute: workItem)
        }
    }

    /// 回前台触发：按当前账号跑一轮（无账号时静默跳过）。
    func kickForCurrentUser() {
        guard let userId = SessionManager.shared.currentUser?.id else { return }
        kick(userId: userId)
    }

    /// 登录／切号触发：onUserChanged 直接给 id，不依赖 SessionManager 的更新时序。
    func kickIfNeeded(userId: Int) {
        kick(userId: userId)
    }

    /// 退出登录：丢弃待跑的 kick，在途回包由账号复核挡下。
    func noteLoggedOut() {
        queue.async { [weak self] in
            guard let self = self else { return }
            self.pendingKick = false
            self.debounceWorkItem?.cancel()
            self.debounceWorkItem = nil
        }
    }

    // MARK: - 同步

    private func kick(userId: Int) {
        queue.async { [weak self] in
            guard let self = self else { return }
            guard !self.inFlight else {
                self.pendingKick = true
                return
            }
            self.inFlight = true
            self.runSync(userId: userId)
        }
    }

    private func runSync(userId: Int) {
        let local = Self.localSnapshot()
        BearyAPI.shared.fetchSettings { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .failure(let error):
                BearyLog.debug(tag: "BearySettingsSync", "fetch failed error=%@", error.localizedDescription)
                self.finishSync()
            case .success(let response):
                let remote = (response.settings ?? []).compactMap { dto -> BearySettingsSyncEntry? in
                    guard let key = dto.key, let value = dto.value, let updatedAt = dto.updatedAt else { return nil }
                    return BearySettingsSyncEntry(key: key, value: value, updatedAtMs: updatedAt)
                }
                self.applyPlan(local: local, remote: remote, userId: userId)
            }
        }
    }

    /// 一轮合并：先应用远端新值，再推本地新值；POST 回的全量再做一次只应用的合并
    ///（覆盖 GET 与 POST 之间别的设备又写了的竞态；本地在同步途中被改过时，
    /// 防抖 kick 会再跑一轮补推，这里不重复推）。
    private func applyPlan(local: [BearySettingsSyncEntry], remote: [BearySettingsSyncEntry], userId: Int) {
        let plan = BearySettingsSyncMerge.plan(local: local, remote: remote)
        applyRemote(plan.toApply, userId: userId)
        let now = Self.nowMs()
        let uploadEntries = plan.toUpload.map { entry in
            entry.updatedAtMs == 0
                ? BearySettingsSyncEntry(key: entry.key, value: entry.value, updatedAtMs: now)
                : entry
        }
        guard !uploadEntries.isEmpty else {
            finishSync()
            return
        }
        BearyAPI.shared.upsertSettings(uploadEntries) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .failure(let error):
                BearyLog.debug(tag: "BearySettingsSync", "upsert failed error=%@", error.localizedDescription)
            case .success(let response):
                for entry in uploadEntries {
                    self.stampMeta(key: entry.key, updatedAtMs: entry.updatedAtMs)
                }
                let returned = (response.settings ?? []).compactMap { dto -> BearySettingsSyncEntry? in
                    guard let key = dto.key, let value = dto.value, let updatedAt = dto.updatedAt else { return nil }
                    return BearySettingsSyncEntry(key: key, value: value, updatedAtMs: updatedAt)
                }
                let freshLocal = Self.localSnapshot()
                let secondPlan = BearySettingsSyncMerge.plan(local: freshLocal, remote: returned)
                self.applyRemote(secondPlan.toApply, userId: userId)
            }
            self.finishSync()
        }
    }

    private func finishSync() {
        queue.async { [weak self] in
            guard let self = self else { return }
            self.inFlight = false
            guard self.pendingKick else { return }
            self.pendingKick = false
            guard let currentId = SessionManager.shared.currentUser?.id else { return }
            // 待跑的 kick 按最新账号跑；若账号已变，旧号那轮不再补跑。
            self.inFlight = true
            self.runSync(userId: currentId)
        }
    }

    // MARK: - 远端应用

    /// 远端值应用到本地：走各偏好的 setter（副作用如语言重建、提醒重排照常触发），
    /// 只在主线程跑；应用前复核账号，切号后旧号回包直接丢弃。
    private func applyRemote(_ entries: [BearySettingsSyncEntry], userId: Int) {
        guard !entries.isEmpty else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            guard SessionManager.shared.currentUser?.id == userId else { return }
            self.suppressLocalChangeNotes = true
            defer { self.suppressLocalChangeNotes = false }
            for entry in entries where Self.applyLocal(entry) {
                self.stampMeta(key: entry.key, updatedAtMs: entry.updatedAtMs)
            }
        }
    }

    @discardableResult
    private static func applyLocal(_ entry: BearySettingsSyncEntry) -> Bool {
        switch entry.key {
        case "beary_data_saver_enabled":
            guard let enabled = boolValue(entry.value) else { return false }
            BearyDataSaver.setEnabled(enabled)
            return true
        case "beary_hires_image_policy":
            guard let value = BearyHiResImagePolicy(rawValue: entry.value) else { return false }
            BearyHiResImagePolicy.setCurrent(value)
            return true
        case "beary_upload_quality":
            guard let value = BearyUploadQuality(rawValue: entry.value) else { return false }
            BearyUploadQuality.setCurrent(value)
            return true
        case "beary_live_photo_autoplay_enabled":
            guard let enabled = boolValue(entry.value) else { return false }
            BearyLivePhotoAutoplay.setEnabled(enabled)
            return true
        case "beary_auto_fetch_location_enabled":
            guard let enabled = boolValue(entry.value) else { return false }
            BearyAutoFetch.setLocationEnabled(enabled)
            return true
        case "beary_auto_fetch_weather_enabled":
            guard let enabled = boolValue(entry.value) else { return false }
            BearyAutoFetch.setWeatherEnabled(enabled)
            return true
        case "beary_app_language":
            guard let mode = BearyAppLanguage.Mode(rawValue: entry.value) else { return false }
            BearyAppLanguage.setMode(mode)
            return true
        case "beary.localNotifications.dailyReminder":
            return applyNotification(entry, kind: .dailyReminder)
        case "beary.localNotifications.pastDay":
            return applyNotification(entry, kind: .pastDay)
        case "beary.localNotifications.pastSelfDelivery":
            return applyNotification(entry, kind: .pastSelfDelivery)
        case "beary.localNotifications.trashExpiry":
            return applyNotification(entry, kind: .trashExpiry)
        case "beary_sound_enabled":
            guard let enabled = boolValue(entry.value) else { return false }
            BearySoundPlayer.setEnabled(enabled)
            return true
        case "beary_search_archived_enabled":
            guard let enabled = boolValue(entry.value) else { return false }
            BearySearchArchived.setEnabled(enabled)
            return true
        case "beary_image_layout":
            guard let value = BearyImageLayout(rawValue: entry.value) else { return false }
            BearyImageLayout.setCurrent(value)
            return true
        default:
            // 未知键（服务端白名单先行、App 尚未落地）：不应用。
            return false
        }
    }

    private static func applyNotification(_ entry: BearySettingsSyncEntry, kind: BearyLocalNotifications.Kind) -> Bool {
        guard let enabled = boolValue(entry.value) else { return false }
        // 值相同不重复调 setter（setEnabled 每次都重排提醒，免一次无谓重算）。
        guard BearyLocalNotifications.shared.isEnabled(kind) != enabled else { return true }
        BearyLocalNotifications.shared.setEnabled(enabled, for: kind)
        return true
    }

    private static func boolValue(_ value: String) -> Bool? {
        if value == "true" { return true }
        if value == "false" { return false }
        return nil
    }

    // MARK: - 本地快照与记账

    /// 全部可同步键的当前本地值（字符串形态）。
    private static func localSnapshot() -> [BearySettingsSyncEntry] {
        let meta = UserDefaults.standard.dictionary(forKey: metaDefaultsKey) as? [String: Double] ?? [:]
        let values: [(key: String, value: String)] = [
            ("beary_data_saver_enabled", BearyDataSaver.isEnabled ? "true" : "false"),
            ("beary_hires_image_policy", BearyHiResImagePolicy.current.rawValue),
            ("beary_upload_quality", BearyUploadQuality.current.rawValue),
            ("beary_live_photo_autoplay_enabled", BearyLivePhotoAutoplay.isEnabled ? "true" : "false"),
            ("beary_auto_fetch_location_enabled", BearyAutoFetch.isLocationEnabled ? "true" : "false"),
            ("beary_auto_fetch_weather_enabled", BearyAutoFetch.isWeatherEnabled ? "true" : "false"),
            ("beary_app_language", BearyAppLanguage.mode.rawValue),
            ("beary.localNotifications.dailyReminder", BearyLocalNotifications.shared.isEnabled(.dailyReminder) ? "true" : "false"),
            ("beary.localNotifications.pastDay", BearyLocalNotifications.shared.isEnabled(.pastDay) ? "true" : "false"),
            ("beary.localNotifications.pastSelfDelivery", BearyLocalNotifications.shared.isEnabled(.pastSelfDelivery) ? "true" : "false"),
            ("beary.localNotifications.trashExpiry", BearyLocalNotifications.shared.isEnabled(.trashExpiry) ? "true" : "false"),
            ("beary_sound_enabled", BearySoundPlayer.isEnabled ? "true" : "false"),
            ("beary_search_archived_enabled", BearySearchArchived.isEnabled ? "true" : "false"),
            ("beary_image_layout", BearyImageLayout.current.rawValue),
        ]
        return values.map { BearySettingsSyncEntry(key: $0.key, value: $0.value, updatedAtMs: Int64(meta[$0.key] ?? 0)) }
    }

    /// 记账只单调递增写：远端旧戳不得盖掉用户刚改过的新戳。
    private func stampMeta(key: String, updatedAtMs: Int64) {
        queue.async {
            var meta = UserDefaults.standard.dictionary(forKey: Self.metaDefaultsKey) as? [String: Double] ?? [:]
            let existing = meta[key] ?? 0
            guard Double(updatedAtMs) > existing else { return }
            meta[key] = Double(updatedAtMs)
            UserDefaults.standard.set(meta, forKey: Self.metaDefaultsKey)
        }
    }

    private static func nowMs() -> Int64 {
        Int64(Date().timeIntervalSince1970 * 1000)
    }
}
