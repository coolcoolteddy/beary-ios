import UIKit

// ===== 日记上锁（2026-12-11 Li 定）=====
// 与暗格不同：上锁的日记依旧留在时间线（标题／正文／标签盖重模糊＋时间行小锁），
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

    /// 服务端回包叠加本地锁态与哈希媒体：服务端没有 face_locked 列，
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
            var copy = BearyEntrySyncStore.overlayingLocalHashMedia(entry, local: stored)
            if copy.faceLocked == nil, stored.faceLocked != nil {
                copy.faceLocked = stored.faceLocked
                copy.faceLockedAt = stored.faceLockedAt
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

    /// 看内容前验锁：未上锁直接放行；已上锁弹 Face ID，通过调 completion(true)，
    /// 取消／失败调 completion(false)、不跳页。
    static func requestAccessIfLocked(entry: Entry, completion: @escaping (Bool) -> Void) {
        guard isLocked(entry: entry) else {
            completion(true)
            return
        }
        BearyAppLockSettings.evaluate(
            reason: NSLocalizedString("diary.lock.view_reason", comment: ""),
            completion: completion)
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
    /// 成功返回改后的 Entry，失败（无 id／读不到日文件／写盘失败）返回 nil，
    /// 调用方不改界面、只 toast。
    static func setLocked(entry: Entry, locked: Bool) -> Entry? {
        guard let id = entry.id, !id.isEmpty,
              let createdAt = entry.createdAt,
              let dayKey = BearyBeijingDay.dayKey(ofMs: createdAt, tzName: entry.tzName) else { return nil }
        let accountId = currentAccountId
        guard var dayEntries = BearyEntrySyncStore.loadDay(accountId: accountId, dayKey: dayKey),
              let index = dayEntries.firstIndex(where: { $0.id == id }) else { return nil }
        let now = Date.nowMs
        dayEntries[index].faceLocked = locked ? 1 : 0
        dayEntries[index].faceLockedAt = locked ? now : nil
        dayEntries[index].updatedAt = now
        guard BearyEntrySyncStore.saveDay(accountId: accountId, dayKey: dayKey, entries: dayEntries) else { return nil }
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

// MARK: - 重模糊遮罩

/// 上锁卡片的日记区遮罩：薄系统材质真模糊，内容轮廓隐约可见但读不出。
/// 不再叠底色纱——旧版 systemMaterial 再盖 alpha 0.6 的底色，有效对比度
/// 只剩一成量级，深色下糊成一整块实色方块（2026-12-13 真机）。
/// 薄材质的背板模糊仍远大于 18pt 粗标题／17pt 正文的笔画宽，读不出字；
/// 也不能再薄到 ultraThin，短标题与数字容易被猜出。
/// 圆角裁切的四角必须落在字形外的空白区：调用方约束把遮罩四边外扩到
/// 内容周围的留白里，圆角切掉的只是空白，不露未模糊的笔画尖。
final class BearyDiaryLockBlurView: UIView {

    private let blurView = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterial))

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        layer.cornerRadius = 18 // beary-lint: allow 上锁遮罩专用半径，改 12/20 档属可见改动待预览定版
        layer.cornerCurve = .continuous
        clipsToBounds = true
        blurView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(blurView)
        NSLayoutConstraint.activate([
            blurView.topAnchor.constraint(equalTo: topAnchor),
            blurView.leadingAnchor.constraint(equalTo: leadingAnchor),
            blurView.trailingAnchor.constraint(equalTo: trailingAnchor),
            blurView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        return nil
    }

    // MARK: - 加／去模糊动效（2026-12-13 Li 定）

    /// 上一帧锁态与篇 id：只有同一篇在屏上真切换锁态才动画；
    /// 首配、复用换篇、滚动进屏都直接定终值，不逐格播动画。
    private var lockedState: Bool?
    private var lockedEntryId: String?
    private var blurAnimator: UIViewPropertyAnimator?
    /// 动画代次：复用／反向切换时递增，旧动画完成回调凭代次作废，
    /// 防把新篇的遮罩误藏。
    private var blurGeneration = 0

    /// 同步锁态。加模糊与去模糊都只动画模糊强度（effect nil↔薄材质，
    /// BearyMotion.normal 先快后慢）：不叠 alpha（双重淡入中间会发脏）、不缩放
    /// （遮罩缩放无焦点感、边缘易出毛边）——与 Muse 讨论定版。
    /// 上锁／解锁都刚验过 Face ID、内容本就可见，渐糊不泄漏新信息；
    /// 减动效、未上屏、首配与换篇直接定终值。
    func setLocked(_ locked: Bool, entryId: String?) {
        let sameEntry = lockedEntryId != nil && lockedEntryId == entryId
        let changed = lockedState != nil && lockedState != locked
        lockedState = locked
        lockedEntryId = entryId
        blurGeneration += 1
        let generation = blurGeneration
        blurAnimator?.stopAnimation(true)
        blurAnimator = nil
        guard changed, sameEntry, window != nil,
              !UIAccessibility.isReduceMotionEnabled else {
            applyFinalLocked(locked)
            return
        }
        isHidden = false
        if locked {
            // 加模糊从清晰起步渐糊；去模糊从当前满模糊渐清。
            blurView.effect = nil
        }
        let animator = UIViewPropertyAnimator(duration: BearyMotion.normal, curve: .easeOut) { [weak self] in
            self?.blurView.effect = locked ? UIBlurEffect(style: .systemThinMaterial) : nil
        }
        animator.addCompletion { [weak self] position in
            guard let self, self.blurGeneration == generation, position == .end else { return }
            self.blurAnimator = nil
            if !locked {
                self.isHidden = true
            }
        }
        blurAnimator = animator
        animator.startAnimation()
    }

    /// 复用复位：停动画、清锁态记忆、遮罩藏起回满模糊待命，
    /// 下一篇首配直接定终值、不串动画。
    func resetForReuse() {
        blurGeneration += 1
        blurAnimator?.stopAnimation(true)
        blurAnimator = nil
        lockedState = nil
        lockedEntryId = nil
        UIView.performWithoutAnimation {
            blurView.effect = UIBlurEffect(style: .systemThinMaterial)
            isHidden = true
        }
    }

    private func applyFinalLocked(_ locked: Bool) {
        UIView.performWithoutAnimation {
            blurView.effect = locked ? UIBlurEffect(style: .systemThinMaterial) : nil
            isHidden = !locked
        }
    }
}
