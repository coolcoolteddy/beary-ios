import UIKit

// ===== 日记上锁（2026-12-11 Li 定）=====
// 与暗格不同：上锁的日记依旧留在时间线（标题／正文／图片／位置标签分区域盖
// 剧透泡沫＋时间行小锁，时间／菜单／操作行清晰），
// 点开、编辑、删除、看快照、引用都要先过 Face ID；置顶、收藏不露内容，不用验。
// 验证复用应用锁同款 LAContext（BearyAppLockSettings.evaluate，生物识别或
// 设备密码均可，取消／失败返回 false、无跳过）；每次点开都验，不做会话内免验。
// 锁态以本机日文件为准（BearyEntrySyncStore.loadDay 直读）：时间线／个人页／
// 搜索等各页手里的 Entry 副本在别处切锁后会过期，只信传入的 flag 会漏验。
// 锁标记 faceLocked／faceLockedAt 跟日记一起走同步：CloudKit 映射与
// BearyEntrySyncStore.saveDay 的保值口径照 archived 同款；LAN 走 Entry
// Codable 直编，无需另改；服务端没有这列，saveDay 保值防洗掉。

enum BearyDiaryLock {

    /// 账号桶：登录用户走用户 id，游客走本地桶 -1（SessionManager.localAccountId）。
    static var currentAccountId: Int {
        SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId
    }

    /// 本机是否已上锁：先查日文件（最新锁态），查不到再信传入的 flag。
    static func isLocked(entry: Entry) -> Bool {
        if let stored = isLockedInStore(entry: entry) { return stored }
        return entry.isFaceLocked
    }

    /// 日文件直读锁态：无 id／无 createdAt／读不到日文件／该日文件里没这篇时
    /// 返回 nil，调用方回退到传入的 flag（残差见 SUMMARY）。
    static func isLockedInStore(entry: Entry) -> Bool? {
        guard let id = entry.id, !id.isEmpty,
              let createdAt = entry.createdAt,
              let dayKey = BearyBeijingDay.dayKey(ofMs: createdAt, tzName: entry.tzName) else { return nil }
        guard let dayEntries = BearyEntrySyncStore.loadDay(accountId: currentAccountId, dayKey: dayKey) else { return nil }
        return dayEntries.first(where: { $0.id == id })?.isFaceLocked
    }

    /// 按 id 查本机锁态（引用卡占位用：宿主篇只带 quoteId，没有被引篇的 flag）。
    static func isEntryLocked(id: String) -> Bool {
        guard !id.isEmpty else { return false }
        guard let entries = BearyEntrySyncStore.loadEntries(accountId: currentAccountId, byIds: Set([id])) else { return false }
        return entries.first(where: { $0.id == id })?.isFaceLocked == true
    }

    /// 服务端回包叠加本地锁态、哈希媒体与本地已编辑版（MCP 止血）：
    /// MCP 篇只在服务端库、时间线直读，本地编辑置 localOrigin
    /// 不发 PUT——同 id 合并按版本指纹基线判定（见
    /// BearyEntrySyncStore.mergeDecision），本地改过显本地版、
    /// 服务端改过显服务端版、真双改新者胜且输家存冲突快照
    /// （指纹去重），不恒以服务端旧版盖本地编辑。裁决结果顺手
    /// 落盘收敛（补记／推进基线、刷新没改过的本地副本），写盘
    /// 走 runDiaryDiskWrite 与同步收尾同队互斥、落盘前复核盘上
    /// 指纹未变，防盖掉合并后新发生的本地编辑。不发 PUT、
    /// 不删服务器。服务端没有 face_locked 列，
    /// 列表回包的 faceLocked 恒为 nil——只信回包 flag 的卡片（时间线／
    /// 标签／个人页照片墙与模块／地图）刷新后遮罩就消失、内容裸奔
    /// （点开仍有 requestAccessIfLocked 兜底验锁，但标题正文已露）。
    /// 媒体同理（140 照片全加载失败止血）：服务端回包仍引用服务端
    /// 旧 key（副本可能已被历史迁移删掉），本机日文件里已是哈希版
    /// 时，读侧（时间线／九宫格等全部 fetchEntries 回包）须叠本地
    /// 哈希引用，否则照片加载失败。此处按 id 从本机日文件取回锁态
    /// 与媒体叠到回包副本上；只叠本人篇（authorId 缺失或等于当前
    /// 账号）；锁态只补 nil（显式 0/1 以回包为准，与 saveDay 保值
    /// 同口径），媒体口径见 overlayingLocalHashMedia。同步读盘，
    /// 调用方须在后台队列调（API 回包线程即可）。
    static func overlayLocalLockState(_ entries: [Entry]) -> [Entry] {
        guard let accountId = SessionManager.shared.currentUser?.id else { return entries }
        let ids = Set(entries.compactMap { entry -> String? in
            guard entry.authorId == nil || entry.authorId == accountId,
                  let id = entry.id, !id.isEmpty else { return nil }
            return id
        })
        guard !ids.isEmpty,
              let local = BearyEntrySyncStore.loadEntries(accountId: accountId, byIds: ids)
                ?? BearyEntrySyncStore.loadReadableEntries(accountId: accountId, byIds: ids)
        else { return entries }
        var localById: [String: Entry] = [:]
        for entry in local {
            if let id = entry.id {
                localById[id] = entry
            }
        }
        return entries.map { entry in
            guard entry.authorId == nil || entry.authorId == accountId,
                  let id = entry.id, let stored = localById[id] else { return entry }
            if stored.isLocalOnlyEntry {
                let decision = BearyEntrySyncStore.mergeDecision(local: stored, server: entry)
                let merged = BearyEntrySyncStore.mergingLocalOnlyEntries(
                    into: [entry], existing: [stored]).first ?? entry
                resolveForkOnDisk(accountId: accountId, stored: stored, server: entry,
                                  decision: decision)
                var copy = BearyEntrySyncStore.overlayingLocalHashMedia(merged, local: stored)
                if copy.faceLocked == nil, stored.faceLocked != nil {
                    copy.faceLocked = stored.faceLocked
                    copy.faceLockedAt = stored.faceLockedAt
                }
                return copy
            }
            var copy = BearyEntrySyncStore.overlayingLocalHashMedia(entry, local: stored)
            if copy.faceLocked == nil, stored.faceLocked != nil {
                copy.faceLocked = stored.faceLocked
                copy.faceLockedAt = stored.faceLockedAt
            }
            // 暗格同款叠加：本地已进暗格且标记不旧于服务端版时，
            // 服务端旧版刷新不把暗格篇露回时间线。
            if stored.isArchived, !copy.isArchived,
               (stored.updatedAt ?? 0) >= (entry.updatedAt ?? 0) {
                copy.archived = stored.archived
                copy.archivedAt = stored.archivedAt
            }
            return copy
        }
    }

    /// EntryList 版叠加（entries 与 recentPublished 同叠）。
    static func overlayLocalLockState(_ list: EntryList) -> EntryList {
        var copy = list
        if let entries = list.entries {
            copy.entries = overlayLocalLockState(entries)
        }
        if let recent = list.recentPublished {
            copy.recentPublished = overlayLocalLockState(recent)
        }
        return copy
    }

    /// MCP 止血裁决落盘收敛：双改先存输家冲突快照（暗格／上锁／
    /// 只留本机不进快照的隐私白名单同同步冲突口径，快照存不下
    /// 就不推进基线、不替换盘上副本，下一轮合并再判，输家不真
    /// 丢）；其余情形把合并结果（补记／推进基线、刷新本地副本）
    /// 写回日文件。盘上副本指纹与裁决时不一致说明期间又有本地
    /// 编辑，放弃本次写回、以下一轮合并为准。
    private static func resolveForkOnDisk(accountId: Int, stored: Entry, server: Entry,
                                          decision: BearyEntrySyncStore.LocalServerMergeDecision) {
        // 只留本机篇整篇本地权威、服务端副本待删，不做基线收敛写盘。
        guard !stored.isDeviceOnly,
              let entryId = stored.id, !entryId.isEmpty,
              let createdAt = stored.createdAt,
              let dayKey = BearyBeijingDay.dayKey(ofMs: createdAt, tzName: stored.tzName)
        else { return }
        let serverFingerprint = BearyEntrySyncStore.contentFingerprint(server)
        let storedFingerprint = BearyEntrySyncStore.contentFingerprint(stored)
        // 已收敛（两版相同、或基线已推进到当前服务端版且本地胜）
        // 不重复写盘，免每轮列表刷新都记写盘代际打断同步收尾。
        if storedFingerprint == serverFingerprint { return }
        if decision == .local, stored.serverBaselineFingerprint == serverFingerprint { return }
        if decision == .conflictLocalWins || decision == .conflictServerWins {
            let loser = decision == .conflictLocalWins ? server : stored
            let snapshotAllowed = !stored.isArchived && !server.isArchived
                && !stored.isFaceLocked && !server.isFaceLocked
                && !stored.isDeviceOnly && !server.isDeviceOnly
            guard snapshotAllowed,
                  BearySyncConflictSnapshotStore.saveConflictSnapshot(
                    accountId: accountId, entryId: entryId,
                    content: loser.content ?? "", title: loser.title)
            else { return }
        }
        let merged = BearyEntrySyncStore.mergingLocalOnlyEntries(
            into: [server], existing: [stored]).first ?? server
        BearyEntrySync.shared.runDiaryDiskWrite(accountId: accountId) {
            guard var dayEntries = BearyEntrySyncStore.loadDay(accountId: accountId, dayKey: dayKey),
                  let index = dayEntries.firstIndex(where: { $0.id == entryId }),
                  BearyEntrySyncStore.contentFingerprint(dayEntries[index]) == storedFingerprint
            else { return }
            var resolved = merged
            // 写回时保住盘上当前元标记（裁决后可能刚上锁／进暗格）。
            if dayEntries[index].isFaceLocked, !resolved.isFaceLocked {
                resolved.faceLocked = dayEntries[index].faceLocked
                resolved.faceLockedAt = dayEntries[index].faceLockedAt
            }
            if dayEntries[index].isArchived, !resolved.isArchived {
                resolved.archived = dayEntries[index].archived
                resolved.archivedAt = dayEntries[index].archivedAt
            }
            dayEntries[index] = resolved
            _ = BearyEntrySyncStore.saveDay(accountId: accountId, dayKey: dayKey, entries: dayEntries)
        }
    }

    // MARK: - 揭示态（2026-12-14 Li 定剧透泡沫）

    /// 已验锁揭示的篇 id（仅内存）：点上锁卡／图片过 Face ID 后泡沫逐行
    /// 消散、卡片原地露出，揭示期内再点进详情／灯箱不再重复验；退后台
    /// 即清（见 ensureRevealResetObserver），下次回前台重新糊上。编辑／
    /// 删除／快照不吃揭示态，仍每次验（requestAccessIfLocked 默认口径）。
    private static var revealedEntryIds: Set<String> = []

    /// 揭示态清除通知：退后台清账后在屏 cell 据此重新糊上，
    /// 不等下次 configure（防回前台内容裸奔、VoiceOver 可读）。
    static let revealClearedNotification = Notification.Name("BearyDiaryLockRevealCleared")
    private static var accessInFlight: [String: [(Bool) -> Void]] = [:]
    private static var revealResetObserverInstalled = false

    static func isRevealed(entry: Entry) -> Bool {
        guard let id = entry.id, !id.isEmpty else { return false }
        return revealedEntryIds.contains(id)
    }

    private static func markRevealed(entry: Entry) {
        guard let id = entry.id, !id.isEmpty else { return }
        revealedEntryIds.insert(id)
        ensureRevealResetObserver()
    }

    private static func ensureRevealResetObserver() {
        guard !revealResetObserverInstalled else { return }
        revealResetObserverInstalled = true
        NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil, queue: .main) { _ in
            guard !revealedEntryIds.isEmpty else { return }
            revealedEntryIds.removeAll()
            NotificationCenter.default.post(name: revealClearedNotification, object: nil)
        }
    }

    /// 看内容前验锁：未上锁直接放行；已上锁弹 Face ID，通过调 completion(true)，
    /// 取消／失败调 completion(false)、不跳页。allowRevealed=true 的看内容入口
    /// （进详情／灯箱／分享图）在揭示期内免验；编辑／删除／快照传默认 false，
    /// 揭示了也照样每次验。验通过即记揭示态（泡沫消散由调用方接
    /// dissolveFoamIfVisible 播）。
    static func requestAccessIfLocked(entry: Entry, allowRevealed: Bool = false,
                                      completion: @escaping (Bool) -> Void) {
        guard isLocked(entry: entry) else {
            completion(true)
            return
        }
        if allowRevealed, isRevealed(entry: entry) {
            completion(true)
            return
        }
        // 防连点双弹 Face ID：同篇验锁在途时后到的 completion 排队等同一结论。
        if let id = entry.id, !id.isEmpty, accessInFlight[id] != nil {
            accessInFlight[id]?.append(completion)
            return
        }
        if let id = entry.id, !id.isEmpty {
            accessInFlight[id] = []
        }
        BearyAppLockSettings.evaluate(
            reason: NSLocalizedString("diary.lock.view_reason", comment: "")) { granted in
            if granted { markRevealed(entry: entry) }
            completion(granted)
            if let id = entry.id, let queued = accessInFlight.removeValue(forKey: id) {
                queued.forEach { $0(granted) }
            }
        }
    }

    // MARK: - 泡沫消散注册表

    /// 在屏泡沫遮罩弱注册表（entryId → 遮罩）：验锁通过后按 id 找到可见
    /// 那张卡播逐行消散；同篇多卡同屏（时间线＋个人页）取在 window 里的
    /// 一张播，其余靠揭示态在下次 configure 时直接露。复用／离屏即注销，
    /// 防串篇。
    private static var foamViewsByEntryId: [String: WeakFoamBox] = [:]

    private final class WeakFoamBox {
        weak var view: BearyDiaryLockBlurView?
        init(_ view: BearyDiaryLockBlurView) { self.view = view }
    }

    static func registerFoamView(_ view: BearyDiaryLockBlurView, entryId: String?) {
        guard let entryId, !entryId.isEmpty else { return }
        foamViewsByEntryId[entryId] = WeakFoamBox(view)
    }

    static func unregisterFoamView(_ view: BearyDiaryLockBlurView, entryId: String?) {
        guard let entryId, foamViewsByEntryId[entryId]?.view === view else { return }
        foamViewsByEntryId.removeValue(forKey: entryId)
    }

    /// 验锁通过后播泡沫逐行消散，播完调 completion（调用方再进详情／
    /// 灯箱）；找不到在屏遮罩（深链／搜索直达）或减动效时立即 completion，
    /// 不拖慢导航。
    static func dissolveFoamIfVisible(entry: Entry, completion: @escaping () -> Void) {
        guard let id = entry.id, let view = foamViewsByEntryId[id]?.view,
              view.window != nil, !view.isHidden else {
            completion()
            return
        }
        view.playDissolve(completion: completion)
    }

    /// 改锁态前验锁：上锁与取消上锁都要验（应用锁开关同款：防别人在已解锁
    /// 的手机上改状态），通过调 completion(true)，取消／失败调 completion(false)。
    static func requestAccessToChange(entry: Entry, completion: @escaping (Bool) -> Void) {
        BearyAppLockSettings.evaluate(
            reason: NSLocalizedString("diary.lock.change_reason", comment: ""),
            completion: completion)
    }

    /// 写锁态：日文件就地改 faceLocked／faceLockedAt，并把 updatedAt bump 到
    /// 同一毫秒——CloudKit pushThenPull 只认 updatedAt 变大才推，锁态靠它出境。
    /// MCP 止血：上锁强制先落本地——篇只在服务端库、本地无副本时
    /// 先把显示版落成本地副本（localOrigin＋基线）再上锁，不再因
    /// 本地没有这篇而上锁失败；取消上锁不落副本（无副本即无锁）。
    /// 成功返回改后的 Entry，失败（无 id／落本地失败／写盘失败）
    /// 返回 nil，调用方不改界面、只 toast。
    static func setLocked(entry: Entry, locked: Bool) -> Entry? {
        guard let id = entry.id, !id.isEmpty,
              let createdAt = entry.createdAt,
              let dayKey = BearyBeijingDay.dayKey(ofMs: createdAt, tzName: entry.tzName) else { return nil }
        let accountId = currentAccountId
        if locked {
            guard BearyEntrySyncStore.seedLocalCopyIfAbsent(accountId: accountId, entry: entry)
            else { return nil }
        }
        guard var dayEntries = BearyEntrySyncStore.loadDay(accountId: accountId, dayKey: dayKey),
              let index = dayEntries.firstIndex(where: { $0.id == id }) else { return nil }
        let now = Date.nowMs
        dayEntries[index].faceLocked = locked ? 1 : 0
        dayEntries[index].faceLockedAt = locked ? now : nil
        dayEntries[index].updatedAt = now
        guard BearyEntrySyncStore.saveDay(accountId: accountId, dayKey: dayKey, entries: dayEntries) else { return nil }
        // 锁态变更即清揭示态：刚上锁的篇不得凭旧揭示继续露，取消上锁同理清账。
        revealedEntryIds.remove(id)
        // 开关变更即时重算小组件快照：刚上锁的今天篇摘要不得残留在
        // 主屏／锁屏等下次回前台才撤。同步踢一轮让锁态尽快传播。
        BearyWidgetSnapshotWriter.refresh()
        DispatchQueue.main.async {
            BearyEntrySync.shared.kickForCurrentUser(force: true)
        }
        return dayEntries[index]
    }

    /// 磁盘快照叠加当前隐私态：快照存的是旧副本，存下之后才上锁／进
    /// 暗格的篇，旧副本的 faceLocked／archived 仍是 nil／0，首帧直接
    /// 渲染就露内容。此处按 id 从本机日文件取当前标记叠回副本；只叠
    /// 「已上锁／已进暗格」这一侧（fail-closed：快照已标的绝不摘，
    /// 解锁／移出暗格等新鲜回包纠正）。同步读盘，调用方须在后台队列调。
    static func overlayLocalPrivacyState(_ entries: [Entry], accountId: Int) -> [Entry] {
        let ids = Set(entries.compactMap { entry -> String? in
            guard let id = entry.id, !id.isEmpty else { return nil }
            return id
        })
        guard !ids.isEmpty,
              let local = BearyEntrySyncStore.loadEntries(accountId: accountId, byIds: ids)
                ?? BearyEntrySyncStore.loadReadableEntries(accountId: accountId, byIds: ids)
        else { return entries }
        var localById: [String: Entry] = [:]
        for entry in local {
            if let id = entry.id { localById[id] = entry }
        }
        return entries.map { entry in
            guard let id = entry.id, let stored = localById[id] else { return entry }
            // 媒体同口径：快照副本还引用服务端旧 key、本机已是哈希版
            // 时叠哈希引用（140 照片全加载失败止血，读侧同款）。
            var copy = BearyEntrySyncStore.overlayingLocalHashMedia(entry, local: stored)
            if stored.isFaceLocked {
                copy.faceLocked = 1
                copy.faceLockedAt = stored.faceLockedAt
            }
            if stored.isArchived {
                copy.archived = 1
                copy.archivedAt = stored.archivedAt
            }
            return copy
        }
    }
}

// MARK: - 剧透泡沫遮罩（2026-12-14 Li 定）

/// 上锁卡片的剧透泡沫遮罩：分区域贴合（文字块／图片区／位置标签小片
/// 各一层，区域间留白清晰，时间／菜单／操作行不糊），每层 =
/// systemThinMaterial 真模糊兜底（现行已验读不出笔画）＋一层半透明纱
/// 再降对比＋预渲染泡沫纹理平铺做质感。泡沫只是质感、不可读靠模糊＋纱，
/// 不靠粒子密度硬遮。纹理代码生成、环绕绘制无接缝；静息时泡沫层缓慢漂移＋呼吸微动
/// （2026-12-14 Li 定），只在可见卡跑，离屏／退后台／低电量／减动效停；
/// 区域数 ≤4（通常 2–3），backdrop blur 次数随区域数走，真机滚动帧率待验。
/// 圆角裁切的四角必须落在字形外的空白区：cell 传区域 rect 时四边外扩到
/// 内容周围的留白里，圆角切掉的只是空白，不露未模糊的笔画尖。
/// 减透明度时纱换实体色垫满，保证不可读；减动效不播消散、直接露出。
final class BearyDiaryLockBlurView: UIView {

    /// 单个泡沫区域：外层承接消散 mask，内层 clipView 做圆角裁切，
    /// 两者分层避免 mask 与 masksToBounds 互相干扰（Muse 核对指出须分开）。
    private final class RegionView: UIView {
        let clipView = UIView()
        let blurView = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterial))
        let veilView = UIView()
        let foamView = UIView()

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            clipView.frame = bounds
            clipView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            clipView.layer.cornerRadius = 18 // beary-lint: allow 上锁遮罩专用半径，改 12/20 档属可见改动待预览定版
            clipView.layer.cornerCurve = .continuous
            clipView.clipsToBounds = true
            addSubview(clipView)
            for sub in [blurView, veilView] {
                sub.frame = clipView.bounds
                sub.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                sub.isUserInteractionEnabled = false
                clipView.addSubview(sub)
            }
            foamView.isUserInteractionEnabled = false
            clipView.addSubview(foamView)
        }

        /// 静息微动：泡沫缓慢漂移＋透明度呼吸，极 subtle，
        /// Threads 剧透同款质感。phase 错开各区域相位，避免整卡同频。
        /// 帧率压到 15fps 档：位移约 2pt/s，低帧率足够且省电
        /// （Muse 核对指出无限 CA 动画会持续唤醒渲染服务）。
        func startDrift(phase: TimeInterval) {
            guard foamView.layer.animation(forKey: "foamDrift") == nil else { return }
            let drift = CABasicAnimation(keyPath: "transform")
            drift.fromValue = CATransform3DMakeTranslation(-9, -5, 0)
            drift.toValue = CATransform3DMakeTranslation(9, 5, 0)
            drift.duration = 9
            drift.autoreverses = true
            drift.repeatCount = .infinity
            drift.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            drift.timeOffset = phase
            drift.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: 30, preferred: 15)
            let breathe = CABasicAnimation(keyPath: "opacity")
            breathe.fromValue = 0.85
            breathe.toValue = 1
            breathe.duration = 5.5
            breathe.autoreverses = true
            breathe.repeatCount = .infinity
            breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            breathe.timeOffset = phase
            breathe.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: 30, preferred: 15)
            foamView.layer.add(drift, forKey: "foamDrift")
            foamView.layer.add(breathe, forKey: "foamBreathe")
        }

        func stopDrift() {
            foamView.layer.removeAnimation(forKey: "foamDrift")
            foamView.layer.removeAnimation(forKey: "foamBreathe")
        }

        required init?(coder: NSCoder) { return nil }

        override func layoutSubviews() {
            super.layoutSubviews()
            clipView.frame = bounds
            blurView.frame = clipView.bounds
            veilView.frame = clipView.bounds
            // 泡沫层四边扩出漂移余量（±9/±5pt），微动时不露边；
            // 纹理平铺，扩边只是多画一圈砖。
            foamView.frame = clipView.bounds.insetBy(dx: -12, dy: -8)
        }

        func applyAppearance(dark: Bool) {
            if UIAccessibility.isReduceTransparencyEnabled {
                // 减透明度：实体垫满，泡沫纹理仍在上层保留质感。
                veilView.backgroundColor = dark
                    ? UIColor(red: 0.09, green: 0.09, blue: 0.11, alpha: 1)
                    : UIColor(red: 0.95, green: 0.95, blue: 0.96, alpha: 1)
            } else {
                // 半透明纱：把薄材质再压一档对比，短标题／数字更难猜；
                // 不压满，避免深色糊成实色方块（2026-12-13 真机教训）。
                veilView.backgroundColor = dark
                    ? UIColor.black.withAlphaComponent(0.32)
                    : UIColor.white.withAlphaComponent(0.36)
            }
            foamView.backgroundColor = UIColor(patternImage: BearyDiaryLockBlurView.foamTexture(dark: dark))
        }
    }

    private var regionViews: [RegionView] = []
    private var regionRects: [CGRect] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        clipsToBounds = false
        // 微动守卫：退后台／低电量／减动效变化时统一重判启停。
        let center = NotificationCenter.default
        for name in [UIApplication.didBecomeActiveNotification,
                     UIApplication.willResignActiveNotification,
                     Notification.Name("NSProcessInfoPowerStateDidChangeNotification"),
                     UIAccessibility.reduceMotionStatusDidChangeNotification] {
            center.addObserver(self, selector: #selector(driftGuardChanged),
                               name: name, object: nil)
        }
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func driftGuardChanged() {
        refreshDrift()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // 离屏 cell 被移出层级 window 变 nil，微动随之停；
        // 滚回屏上 window 恢复再起。只在可见卡上跑。
        refreshDrift()
    }

    /// 微动启停总闸：上屏＋上锁可见＋非减动效＋非低电量
    /// ＋App 在前台，五条全过才跑；任一不过全停回静态纹理。
    private func refreshDrift() {
        let shouldDrift = window != nil && !isHidden && lockedState == true
            && !UIAccessibility.isReduceMotionEnabled
            && !ProcessInfo.processInfo.isLowPowerModeEnabled
            && UIApplication.shared.applicationState == .active
        for (index, region) in regionViews.enumerated() {
            if shouldDrift && !region.isHidden {
                region.startDrift(phase: TimeInterval(index) * 2.7)
            } else {
                region.stopDrift()
            }
        }
    }

    required init?(coder: NSCoder) {
        return nil
    }

    // MARK: - 泡沫纹理（预渲染平铺）

    private static var foamTextureCache: [Bool: UIImage] = [:]

    /// 144pt 方砖泡沫纹理：确定性伪随机泡（大小／透明度不一）＋高光点，
    /// 每颗泡按 ±砖宽环绕重绘，平铺无接缝。浅色白泡、深色灰泡。
    static func foamTexture(dark: Bool) -> UIImage {
        if let cached = foamTextureCache[dark] { return cached }
        let tile: CGFloat = 144
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.opaque = false
        let image = UIGraphicsImageRenderer(size: CGSize(width: tile, height: tile), format: format).image { ctx in
            var seed: UInt64 = dark ? 0x9E3779B97F4A7C15 : 0x2545F4914F6CDD1D
            func rand() -> CGFloat {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                return CGFloat((seed >> 33) % 10000) / 10000
            }
            let cg = ctx.cgContext
            for _ in 0..<110 {
                let cx = rand() * tile
                let cy = rand() * tile
                let r = 3 + rand() * 9
                let alpha = dark ? 0.10 + rand() * 0.20 : 0.16 + rand() * 0.30
                for dx in [-tile, 0, tile] {
                    for dy in [-tile, 0, tile] {
                        let rect = CGRect(x: cx + dx - r, y: cy + dy - r, width: r * 2, height: r * 2)
                        cg.setFillColor(UIColor.white.withAlphaComponent(alpha).cgColor)
                        cg.fillEllipse(in: rect)
                        cg.setStrokeColor(UIColor.white.withAlphaComponent(alpha + 0.14).cgColor)
                        cg.setLineWidth(0.8)
                        cg.strokeEllipse(in: rect.insetBy(dx: 0.4, dy: 0.4))
                        // 高光点：泡左上小亮点，泡沫感主要靠它。
                        let hr = max(1, r * 0.22)
                        cg.setFillColor(UIColor.white.withAlphaComponent(min(0.85, alpha + 0.4)).cgColor)
                        cg.fillEllipse(in: CGRect(x: cx + dx - r * 0.45, y: cy + dy - r * 0.55,
                                                  width: hr * 2, height: hr * 2))
                    }
                }
            }
        }
        foamTextureCache[dark] = image
        return image
    }

    // MARK: - 区域布局

    /// cell 在 layoutSubviews 传区域 rect（本视图坐标系）：文字／图片／
    /// 位置标签。rect 未变不重摆；区域子视图按需增减复用。
    func setRegions(_ rects: [CGRect]) {
        // 消散中不重摆区域（layout 触发会打断 mask 分带动画）。
        guard !dissolving else { return }
        let cleaned = rects.filter { $0.width > 1 && $0.height > 1 }
        guard cleaned != regionRects else { return }
        regionRects = cleaned
        while regionViews.count < cleaned.count {
            let region = RegionView()
            region.applyAppearance(dark: traitCollection.userInterfaceStyle == .dark)
            addSubview(region)
            regionViews.append(region)
        }
        for (index, region) in regionViews.enumerated() {
            if index < cleaned.count {
                region.frame = cleaned[index]
                region.isHidden = false
            } else {
                region.isHidden = true
            }
        }
        refreshDrift()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        // 深浅切换／减透明度变化：泡沫纹理与纱色不随 trait 自动跟随，手动刷。
        let dark = traitCollection.userInterfaceStyle == .dark
        for region in regionViews {
            region.applyAppearance(dark: dark)
        }
    }

    // MARK: - 加／去泡沫动效

    /// 上一帧锁态与篇 id：只有同一篇在屏上真切换锁态才动画；
    /// 首配、复用换篇、滚动进屏都直接定终值，不逐格播动画。
    private var lockedState: Bool?
    private var lockedEntryId: String?
    private var blurAnimator: UIViewPropertyAnimator?
    /// 动画代次：复用／反向切换／消散时递增，旧动画完成回调凭代次作废，
    /// 防把新篇的遮罩误藏或误推导航。
    private var blurGeneration = 0
    private var dissolving = false
    /// 消散完成回调队列：复用／反向切换打断消散时也要逐个调到，
    /// 否则调用方（进详情／开灯箱）悬挂不跳转（Muse 核对指出）。
    private var dissolveCompletions: [() -> Void] = []

    private func flushDissolveCompletions() {
        let pending = dissolveCompletions
        dissolveCompletions = []
        pending.forEach { $0() }
    }

    /// 同步锁态。加泡沫淡入、去泡沫（取消上锁）淡出，BearyMotion.normal；
    /// 上锁／解锁都刚验过 Face ID、内容本就可见，渐糊不泄漏新信息；
    /// 减动效、未上屏、首配与换篇直接定终值。验锁揭示的逐行消散走
    /// playDissolve，不走这里（揭示后 configure 以 locked=false 同步终值）。
    func setLocked(_ locked: Bool, entryId: String?) {
        let sameEntry = lockedEntryId != nil && lockedEntryId == entryId
        let changed = lockedState != nil && lockedState != locked
        if !sameEntry {
            BearyDiaryLock.unregisterFoamView(self, entryId: lockedEntryId)
        }
        lockedState = locked
        lockedEntryId = entryId
        if locked {
            BearyDiaryLock.registerFoamView(self, entryId: entryId)
        }
        blurGeneration += 1
        let generation = blurGeneration
        blurAnimator?.stopAnimation(true)
        blurAnimator = nil
        dissolving = false
        clearDissolveMask()
        flushDissolveCompletions()
        guard changed, sameEntry, window != nil,
              !UIAccessibility.isReduceMotionEnabled else {
            applyFinalLocked(locked)
            refreshDrift()
            return
        }
        isHidden = false
        alpha = locked ? 0 : 1
        let animator = UIViewPropertyAnimator(duration: BearyMotion.normal, curve: .easeOut) { [weak self] in
            self?.alpha = locked ? 1 : 0
        }
        animator.addCompletion { [weak self] position in
            guard let self, self.blurGeneration == generation, position == .end else { return }
            self.blurAnimator = nil
            self.applyFinalLocked(locked)
        }
        blurAnimator = animator
        animator.startAnimation()
        refreshDrift()
    }

    /// 验锁通过后逐行消散：每区域 mask 分带（约 24pt 一带），自上而下
    /// 依次淡掉，整卡约 0.75 秒扫完；播完遮罩藏起、调 completion。
    /// 减动效／无区域／已在消散时直接 completion，不拖慢导航。
    /// 消散只露这一张卡，锁态本身不变；揭示态由 BearyDiaryLock 记账，
    /// 退后台清账后下次 configure 重新糊上。
    func playDissolve(completion: @escaping () -> Void) {
        let visibleRegions = regionViews.filter { !$0.isHidden }
        guard !visibleRegions.isEmpty, window != nil,
              !UIAccessibility.isReduceMotionEnabled else {
            applyFinalLocked(false)
            completion()
            return
        }
        // 已在消散：completion 入队等同一轮播完，不重复起动画、不双跳转。
        dissolveCompletions.append(completion)
        guard !dissolving else { return }
        dissolving = true
        // 微动不提前停：remove 动画会让泡沫瞬间弹回原位，
        // 消散播完 applyFinalLocked 藏起时一并停。
        blurGeneration += 1
        let generation = blurGeneration
        blurAnimator?.stopAnimation(true)
        blurAnimator = nil
        isHidden = false
        alpha = 1
        let bandHeight: CGFloat = 24
        let totalDuration: TimeInterval = 0.75
        // 全卡统一时间轴：按区域在卡内的纵向位置算每带延迟，
        // 文字带先散、图片带后散，一行一行往下扫。
        let cardTop = visibleRegions.map { $0.frame.minY }.min() ?? 0
        let cardBottom = visibleRegions.map { $0.frame.maxY }.max() ?? 1
        let span = max(1, cardBottom - cardTop)
        var maxEnd: TimeInterval = 0
        CATransaction.begin()
        for region in visibleRegions {
            let mask = CALayer()
            mask.frame = region.bounds
            let bandCount = max(1, Int(ceil(region.bounds.height / bandHeight)))
            for band in 0..<bandCount {
                let bandLayer = CALayer()
                let y = CGFloat(band) * bandHeight
                bandLayer.frame = CGRect(x: 0, y: y, width: region.bounds.width,
                                         height: min(bandHeight, region.bounds.height - y))
                bandLayer.backgroundColor = UIColor.white.cgColor
                mask.addSublayer(bandLayer)
                let bandTopInCard = region.frame.minY + y - cardTop
                let delay = totalDuration * 0.62 * Double(bandTopInCard / span)
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = 1
                fade.toValue = 0
                fade.duration = totalDuration * 0.38
                fade.beginTime = CACurrentMediaTime() + delay
                fade.fillMode = .both
                fade.isRemovedOnCompletion = false
                fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                bandLayer.add(fade, forKey: "dissolve")
                maxEnd = max(maxEnd, delay + fade.duration)
            }
            region.layer.mask = mask
        }
        CATransaction.commit()
        DispatchQueue.main.asyncAfter(deadline: .now() + maxEnd) { [weak self] in
            guard let self, self.blurGeneration == generation else { return }
            self.dissolving = false
            self.clearDissolveMask()
            self.applyFinalLocked(false)
            self.flushDissolveCompletions()
        }
    }

    private func clearDissolveMask() {
        for region in regionViews {
            region.layer.mask = nil
        }
    }

    /// 复用复位：停动画、清 mask 与锁态记忆、注销注册表、遮罩藏起，
    /// 下一篇首配直接定终值、不串动画不串篇。
    func resetForReuse() {
        for region in regionViews { region.stopDrift() }
        blurGeneration += 1
        blurAnimator?.stopAnimation(true)
        blurAnimator = nil
        dissolving = false
        clearDissolveMask()
        flushDissolveCompletions()
        BearyDiaryLock.unregisterFoamView(self, entryId: lockedEntryId)
        lockedState = nil
        lockedEntryId = nil
        regionRects = []
        UIView.performWithoutAnimation {
            alpha = 1
            isHidden = true
        }
    }

    private func applyFinalLocked(_ locked: Bool) {
        UIView.performWithoutAnimation {
            alpha = 1
            isHidden = !locked
        }
        refreshDrift()
    }
}
