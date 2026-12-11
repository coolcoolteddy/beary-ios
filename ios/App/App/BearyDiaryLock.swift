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
        return dayEntries[index]
    }
}

// MARK: - 重模糊遮罩

/// 上锁卡片的日记区遮罩：系统材质模糊＋页面底色纱（alpha 0.6），两层都跟随
/// 深浅色切换；标题 18pt 粗体在它下面完全读不出来（轻了等于没锁）。
final class BearyDiaryLockBlurView: UIView {

    private let blurView = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
    private let veilView: UIView = {
        let v = UIView()
        v.backgroundColor = BearyColors.bg
        v.alpha = 0.6
        return v
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        blurView.translatesAutoresizingMaskIntoConstraints = false
        veilView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(blurView)
        addSubview(veilView)
        NSLayoutConstraint.activate([
            blurView.topAnchor.constraint(equalTo: topAnchor),
            blurView.leadingAnchor.constraint(equalTo: leadingAnchor),
            blurView.trailingAnchor.constraint(equalTo: trailingAnchor),
            blurView.bottomAnchor.constraint(equalTo: bottomAnchor),
            veilView.topAnchor.constraint(equalTo: topAnchor),
            veilView.leadingAnchor.constraint(equalTo: leadingAnchor),
            veilView.trailingAnchor.constraint(equalTo: trailingAnchor),
            veilView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        return nil
    }
}
