import UIKit

// ===== BearyEmotePickerSheet 统一回应 Sheet（B 批卡片合并）=====
// 来源二合一：首页 BearyFeedEmoteSheetViewController ＋个人主页
// BearyProfileEmoteSheetViewController。两边共用同一选择器；可选列表
// 用回应选择器有效集 BearyEmoteKeys.bearMoodKeysActive（附录 A 顺序，32 只）。统一参数一律取
// 首页口径（任务定版）：动态 4 列（宽 - 54）/ 4 × 72、行距 10、槽位 46、
// 按压高亮（surface2 底）。呈现走系统底部 sheet（BearySystemSheet）：
// 原生抓手下滑关闭、点外面收起、面板透明走系统液态玻璃；高度按内容算、
// 480 封顶。个人主页侧收敛点：行距 6→10、槽位 44→46、固定高 480→按内容算、
// 480 封顶、补按压高亮。两页原调用点改为本 Sheet，各自旧实现已删。
// 部署目标 iOS 16.0、Swift 5.0——只用闭包回调，不用 async/await，不用 if-let 简写。

// MARK: - 选择器网格格宽
// 四列宽计算抽出来：列数／左右边距／列间距作参数，最小宽默认 44。
// 行高按名称实测高、sectionInset.bottom 14（见下方 sizeForItemAt 与布局设置）。
// 原定义在已删的 BearyMoodPickerSheet.swift，随该文件删除挪到本文件。
enum BearyPickerGrid {
    static func itemWidth(for availableWidth: CGFloat, columns: CGFloat, sideInset: CGFloat, interitemSpacing: CGFloat, minimumWidth: CGFloat = 44) -> CGFloat {
        let totalSpacing = sideInset * 2 + interitemSpacing * (columns - 1)
        return max(minimumWidth, (availableWidth - totalSpacing) / columns)
    }
}

// MARK: - G21：回应 40 key 共享表（首页与个人主页回应 sheet 共用，改一处即两处）

enum BearyEmoteKeys {
    static let all: [String] = ["agree", "happy", "applause", "candle", "love", "comfort", "confused", "cheer", "determined", "facepalm", "flower", "sleepy", "goodnight", "hug", "cry", "idea", "kiss", "thinking", "letter", "listening", "lonely", "wink", "nope", "paperplane", "shy", "pat", "peek", "surprised", "proud", "shrug", "sorry", "angry", "sprout", "tea", "speechless", "thanks", "umbrella", "zap", "wave", "wish"]
    /// 非熊脸 key（物件／道具，图里没有熊脸；已逐张验过静态图）：
    /// candle 蜡烛、flower 花、letter 信、paperplane 纸飞机、sprout 苗、tea 茶杯、
    /// umbrella 雨伞、wish 星星。其余均为熊脸（含带小配饰的，如 zap 的闪电、wave 的挥手）。
    /// 新增物件 key 时必须同步加进这里，否则会漏进熊脸墙。
    static let nonBearFaceKeys: Set<String> = ["candle", "flower", "letter", "paperplane", "sprout", "tea", "umbrella", "wish"]
    /// 熊脸 key 集 = 全部回应 key 减去非熊脸 key；个人页小熊回应墙只显示这些。
    static let bearFaceKeys: Set<String> = Set(all).subtracting(nonBearFaceKeys)
    /// 选择器用的保序熊脸列表 = all 原顺序去掉非熊脸（32 项）；不要直接用
    /// bearFaceKeys（Set 迭代顺序不定，会打乱选择器原有顺序）。回应选择器
    /// 与墙共用同一口径：只留熊脸。
    static let bearFaces: [String] = all.filter { !nonBearFaceKeys.contains($0) }
    /// 回应选择器有效集（32 只，附录 A 顺序）——规范 v19 §八：
    /// 附录 A 冻结（与 BearyText.bearMoodKeys 前 32 只同序），UI 增减只改
    /// 这里，不改附录；两者不一致时以附录为准做迁移、以 active 为准做渲染。
    /// 不要直接用 bearFaceKeys（Set 迭代顺序不定，会打乱选择器顺序）。
    /// 墙仍用 bearFaceKeys 过滤（只留熊脸），不走 active。
    static let bearMoodKeysActive: [String] = [
        "agree", "happy", "applause", "cheer", "comfort", "confused", "love", "determined",
        "facepalm", "shy", "goodnight", "hug", "wink", "idea", "kiss", "thinking",
        "listening", "lonely", "speechless", "nope", "surprised", "pat", "peek", "sleepy",
        "proud", "shrug", "sorry", "cry", "angry", "thanks", "zap", "wave",
    ]
}

// MARK: - 视觉批 2-2：表情选择器首行“最近使用”
// 本机记忆，不走后端：UserDefaults 里只存一份有序 key 列表，首位即最近一次
// 使用（点选即把该 key 移到首位），最多 8 个；读时过滤掉已不在选择器有效集里的
// 旧 key（如资产调整后），不做时间戳字段——顺序本身就是最近使用时间倒序。
private enum BearyEmoteRecentStore {
    static let defaultsKey = "beary.recentEmoteKeys"
    static let maxCount = 8

    /// 有效集：小熊表情（回应 32 只＋编辑器内置 40 只）与节日表情
    /// （opt-A20：节日表情也进最近使用；自定义图混排待预览，不在此列）。
    static var validKeys: Set<String> {
        Set(BearyEmoteKeys.all).union(bearyEmoteFestivalGroups.flatMap { $0.keys })
    }

    static func load() -> [String] {
        let stored = UserDefaults.standard.stringArray(forKey: defaultsKey) ?? []
        return Array(stored.filter { validKeys.contains($0) }.prefix(maxCount))
    }

    static func record(_ key: String) {
        guard validKeys.contains(key) else { return }
        var list = load().filter { $0 != key }
        list.insert(key, at: 0)
        UserDefaults.standard.set(Array(list.prefix(maxCount)), forKey: defaultsKey)
    }
}

/// 节日组（composer 模式新增节）：16 组×20 款，与 BearyText.festivalMoodKeys 同表。
/// 组名走本地化（emote_picker.festival.<id>），英文为 agent 译法、非 Li 定版。
private struct BearyEmoteFestivalGroup {
    let id: String
    let titleKey: String
    let keys: [String]
    let representativeKey: String
}

private let bearyEmoteFestivalGroups: [BearyEmoteFestivalGroup] = [
    BearyEmoteFestivalGroup(id: "newyear", titleKey: "emote_picker.festival.newyear", keys: BearyText.newyearMoodKeys, representativeKey: "clockstrikesmidnight"),
    BearyEmoteFestivalGroup(id: "eve", titleKey: "emote_picker.festival.eve", keys: BearyText.eveMoodKeys, representativeKey: "evecouplet"),
    BearyEmoteFestivalGroup(id: "spring", titleKey: "emote_picker.festival.spring", keys: BearyText.springMoodKeys, representativeKey: "lantern"),
    BearyEmoteFestivalGroup(id: "lantern", titleKey: "emote_picker.festival.lantern", keys: BearyText.lanternMoodKeys, representativeKey: "yuanxiaoinspoon"),
    BearyEmoteFestivalGroup(id: "easter", titleKey: "emote_picker.festival.easter", keys: BearyText.easterMoodKeys, representativeKey: "easterbasket"),
    BearyEmoteFestivalGroup(id: "children", titleKey: "emote_picker.festival.children", keys: BearyText.childrenMoodKeys, representativeKey: "paperplanebanks"),
    BearyEmoteFestivalGroup(id: "qixi", titleKey: "emote_picker.festival.qixi", keys: BearyText.qixiMoodKeys, representativeKey: "magpiesbuildbridge"),
    BearyEmoteFestivalGroup(id: "midautumn", titleKey: "emote_picker.festival.midautumn", keys: BearyText.midautumnMoodKeys, representativeKey: "moonbehindcloud"),
    BearyEmoteFestivalGroup(id: "halloween", titleKey: "emote_picker.festival.halloween", keys: BearyText.halloweenMoodKeys, representativeKey: "pumpkin"),
    BearyEmoteFestivalGroup(id: "dayofthedead", titleKey: "emote_picker.festival.dayofthedead", keys: BearyText.dayofthedeadMoodKeys, representativeKey: "marigoldbloom"),
    BearyEmoteFestivalGroup(id: "christmas", titleKey: "emote_picker.festival.christmas", keys: BearyText.christmasMoodKeys, representativeKey: "christmastree"),
    BearyEmoteFestivalGroup(id: "qingming", titleKey: "emote_picker.festival.qingming", keys: BearyText.qingmingMoodKeys, representativeKey: "qingmingrainumbrella"),
    BearyEmoteFestivalGroup(id: "dongzhi", titleKey: "emote_picker.festival.dongzhi", keys: BearyText.dongzhiMoodKeys, representativeKey: "dongzhidumplingsvinegar"),
    BearyEmoteFestivalGroup(id: "valentine", titleKey: "emote_picker.festival.valentine", keys: BearyText.valentineMoodKeys, representativeKey: "valentineheartarrow"),
    BearyEmoteFestivalGroup(id: "duanwu", titleKey: "emote_picker.festival.duanwu", keys: BearyText.duanwuMoodKeys, representativeKey: "duanwudragonboat"),
    BearyEmoteFestivalGroup(id: "chongyang", titleKey: "emote_picker.festival.chongyang", keys: BearyText.chongyangMoodKeys, representativeKey: "chongyangmountainview"),
]


/// 小熊回应单贴口径（2026-12-15 Li 定）：一篇只贴一个，点新替换旧、
/// 点已贴的同一个取消；旧数据里多条 mine 只显示一条（首条），
/// 其余数据保留在 entry.emotes 里不删。落盘与服务端切换收口在此，
/// 时间线与详情共用。
enum BearyBearResponse {
    static var validKeys: Set<String> {
        Set(BearyEmoteKeys.all).union(bearyEmoteFestivalGroups.flatMap { $0.keys })
    }

    /// 当前显示的回应 key：mine 里首个有效 key；无 mine 时 nil。
    static func currentKey(entry: Entry) -> String? {
        for item in entry.emotes ?? [] where item.mine == true {
            if let key = item.emote, validKeys.contains(key) { return key }
        }
        return nil
    }

    /// 点选 key 后的新 entry：同 key 取消（清掉全部 mine），
    /// 新 key 替换（清掉全部 mine 后只留新的一条）；非 mine 旧数据原样保留。
    static func applying(key: String, to entry: Entry) -> Entry {
        var updated = entry
        var list = (entry.emotes ?? []).filter { $0.mine != true }
        if key != currentKey(entry: entry) {
            list.append(EmoteCount(emote: key, count: 1, mine: true))
        }
        updated.emotes = list
        return updated
    }

    /// 回应 chip 入场（审计 1215 可补充③）：单 chip 0.14s 淡入＋
    /// 0.92→1 缩放，只动 opacity/transform；减动效或未进窗口直设终值
    /// （不动 alpha，chip 出生即终值）。时间线与详情共用。
    static let chipPopDuration: TimeInterval = 0.14

    static func popIn(_ view: UIView) {
        guard BearyMotion.animated(true), view.window != nil else { return }
        view.alpha = 0
        view.transform = CGAffineTransform(scaleX: 0.92, y: 0.92)
        UIView.animate(withDuration: chipPopDuration, delay: 0,
                       options: [.curveEaseOut, .allowUserInteraction]) {
            view.alpha = 1
            view.transform = .identity
        } completion: { _ in
            // 被复用/打断也不留半透明残留，终值钉死。
            view.alpha = 1
            view.transform = .identity
        }
    }

    // One presenter owns the tap, the verification continuation and the sheet.
    // A dismissal before rename retires the install. After rename it only
    // suppresses stale UI delivery, never a compensating write.
    @MainActor final class Picker {
        private let owner: BearyBookmarkProjection.Owner
        private let clear: BearyLocalClearDurableState.LocalMutationTicket?
        private weak var pending: BearyDiaryLock.ResponseIntent?
        private weak var page: BearyDiaryLock.ResponsePage?
        private weak var sheet: BearyEmotePickerSheetViewController?

        deinit { page?.invalidate() }

        func leave() {
            pending = nil
            page?.invalidate()
            page = nil
        }

        func presenterWillDisappear() {
            if sheet?.isBeingPresented != true { leave() }
        }

        // Only a new corpus load can advance a reused controller's scope.
        func bound(to original: BearyBookmarkProjection.Owner) -> Picker {
            guard original == BearyBookmarkStore.currentOwner() else { return self }
            let ticket = BearyLocalClearDurableState.captureLocalMutation()
            guard owner != original || clear != ticket else { return self }
            // Never upgrade a cell still holding the previous weak picker.
            leave()
            return Picker(owner: original, clear: ticket)
        }

        convenience init() {
            self.init(owner: BearyBookmarkStore.currentOwner(),
                      clear: BearyLocalClearDurableState.captureLocalMutation())
        }

        private init(owner: BearyBookmarkProjection.Owner, clear: BearyLocalClearDurableState.LocalMutationTicket?) {
            self.owner = owner
            self.clear = clear
        }

        func begin(_ entry: Entry, vault: BearyDiaryVaultGate.DetailAccess? = nil) -> BearyDiaryLock.ResponseIntent? {
            guard sheet?.presentingViewController == nil else { return nil }
            leave()
            guard owner == BearyBookmarkStore.currentOwner(),
                  BearyLocalClearDurableState.acceptsLocalMutation(clear),
                  let intent = BearyDiaryLock.ResponseIntent(entry: entry, vault: vault),
                  owner == BearyBookmarkStore.currentOwner(), clear == intent.owner.clear
            else { return nil }
            pending = intent
            return intent
        }

        func present(_ intent: BearyDiaryLock.ResponseIntent, from host: UIViewController,
                     matches: @escaping () -> Bool, apply: @escaping (Entry) -> Void) {
            guard pending === intent else { return }
            pending = nil
            guard host.presentedViewController == nil, host.viewIfLoaded?.window != nil,
                  !host.view.isHidden, !host.isBeingDismissed, !host.isMovingFromParent, matches() else { return }
            guard let page = BearyDiaryLock.ResponsePage(intent) else {
                BearyToast.show(in: host.view, message: BearyRepeatedCopy.operationFailedRetry)
                return
            }
            self.page = page
            let sheet = BearyEmotePickerSheetViewController()
            self.sheet = sheet
            sheet.selectedKey = BearyBearResponse.currentKey(entry: intent.entry)
            sheet.onLeaving = { [weak page] in page?.invalidate() }
            sheet.onPick = { [weak self, weak host, weak sheet] key in
                guard let self, let host, let sheet, !sheet.isBeingDismissed else { return }
                guard self.page === page, page.active, matches(), BearyBearResponse.validKeys.contains(key) else {
                    sheet.dismiss(animated: BearyMotion.animated(true))
                    return
                }
                let proposed = BearyBearResponse.applying(key: key, to: intent.entry)
                page.commit(mine: BearyBearResponse.currentKey(entry: proposed)) { [weak self, weak host, weak sheet] result in
                    guard let self, let sheet, sheet.presentingViewController != nil,
                          !sheet.isBeingDismissed, self.sheet === sheet else { return }
                    defer { sheet.dismiss(animated: BearyMotion.animated(true)) }
                    guard self.page === page, let host, page.active, matches() else { return }
                    guard let saved = result else {
                        BearyToast.show(in: host.view, message: BearyRepeatedCopy.operationFailedRetry)
                        return
                    }
                    BearyEmoteRecentStore.record(key)
                    if sheet.playsPickSound { BearySoundPlayer.play(.emoteChirp) }
                    BearyHaptics.selection()
                    BearyBearResponse.submit(previous: intent.entry, updated: saved, owner: intent.owner) { _ in }
                    apply(saved)
                }
            }
            if !BearySystemSheet.present(sheet, from: host) { leave() }
        }
    }

    /// Server alignment only, never the source of truth: the local
    /// copy is persisted first by the caller and is never rolled
    /// back. Sent only when logged in and the current route allows
    /// the Beary server (allowsBearyServerSync); guests and
    /// non-cloud routes keep the response purely local and are
    /// never asked to log in. Offline or failed sends go to the
    /// offline outbox as the desired mine set and retry on
    /// reconnect. completion always returns nil (no rollback);
    /// the Entry? shape is kept for existing callers.
    /// Serial queue prevents toggle interleaving; confirmedMine
    /// tracks the server-confirmed mine set so toggles are computed
    /// at execution time, not from the optimistic previous.
    private static var submitBusy = false
    private static var submitQueue: [() -> Void] = []
    // Main-thread FIFO: the newest ticket is also the last to finish.
    // Keep its lifetime and the confirmed baseline in one removable slot.
    private final class Ticket {}
    private final class Alignment {
        let owner: BearyDiaryLock.MutationIdentity
        var latest: Ticket
        var confirmed: Set<String>

        init(owner: BearyDiaryLock.MutationIdentity, ticket: Ticket, previous: Entry) {
            self.owner = owner
            latest = ticket
            confirmed = Set((previous.emotes ?? []).filter { $0.mine == true }
                .compactMap { $0.emote }.filter { BearyBearResponse.validKeys.contains($0) })
        }
    }
    private static var alignments: [String: Alignment] = [:]

    /// Queue server alignment for an already-persisted local
    /// response (feed card path): only when logged in and the
    /// route allows the Beary server; otherwise purely local.
    static func queueServerSyncIfAllowed(entry: Entry) {
        guard SessionManager.shared.isLoggedIn,
              BearySyncRouter.allowsBearyServerSync(accountId: BearyDiaryPin.pinAccountId(for: entry)),
              let entryId = entry.id, !entryId.isEmpty else { return }
        let mineKeys = (entry.emotes ?? []).filter { $0.mine == true }.compactMap { $0.emote }.sorted()
        BearyOfflineOutbox.enqueueEmote(entryId: entryId, mineKeys: mineKeys)
    }

    static func submit(previous: Entry, updated: Entry, owner: BearyDiaryLock.MutationIdentity,
                       completion: @escaping (Entry?) -> Void) {
        precondition(Thread.isMainThread)
        let ticket = Ticket()
        let entryId = updated.id ?? ""
        let state: Alignment?
        if entryId.isEmpty || !owner.active {
            state = nil
        } else if let current = alignments[entryId], current.owner.active {
            current.latest = ticket
            state = current
        } else {
            state = Alignment(owner: owner, ticket: ticket, previous: previous)
            alignments[entryId] = state
        }

        let run = {
            submitBusy = true
            submitNow(updated: updated, state: state, ticket: ticket) {
                // Keep busy through client code. A reentrant pick joins the tail
                // and may replace either the ticket or the entire owner slot.
                completion(nil)
                if let state = state, alignments[entryId] === state, state.latest === ticket {
                    alignments.removeValue(forKey: entryId)
                }
                if submitQueue.isEmpty {
                    submitBusy = false
                } else {
                    let next = submitQueue.removeFirst()
                    next()
                }
            }
        }
        if submitBusy { submitQueue.append(run) } else { run() }
    }

    private static func submitNow(updated: Entry, state: Alignment?, ticket: Ticket,
                                  completion: @escaping () -> Void) {
        guard let state = state, let entryId = updated.id, !entryId.isEmpty,
              alignments[entryId] === state, state.owner.active,
              SessionManager.shared.isLoggedIn,
              BearySyncRouter.allowsBearyServerSync(accountId: BearyDiaryPin.pinAccountId(for: updated)) else {
            completion()
            return
        }
        if BearyConnectivity.isOffline {
            let desired = currentKey(entry: updated).map { [$0] } ?? []
            BearyOfflineOutbox.enqueueEmote(entryId: entryId, mineKeys: desired)
            completion()
            return
        }
        let confirmed = state.confirmed
        let newKey = currentKey(entry: updated)
        let target: Set<String> = newKey.map { [$0] } ?? []
        // 先撤确认态里多余的（含旧数据多条 mine），再贴目标里缺的；
        // 目标已在确认态里（旧数据选了非首条）时不 toggle，防切掉。
        var toggles = confirmed.subtracting(target).sorted()
        toggles.append(contentsOf: target.subtracting(confirmed).sorted())

        func applyConfirmedToggle(_ key: String) {
            var mine = state.confirmed
            if mine.contains(key) { mine.remove(key) } else { mine.insert(key) }
            state.confirmed = mine
        }
        func finishFailure() {
            // Superseded by a newer pick: that request reconciles.
            guard state.latest === ticket else {
                completion()
                return
            }
            // Local copy stands; queue the desired mine set for
            // retry on reconnect instead of rolling back. Partial
            // toggles already applied stay in confirmedMine, and
            // the outbox re-diffs against the server before sending.
            BearyOfflineOutbox.enqueueEmote(entryId: entryId, mineKeys: target.sorted())
            completion()
        }
        func sendNext(_ index: Int) {
            guard index < toggles.count else { completion(); return }
            var delivered = false
            BearyAPI.shared.postEmote(id: entryId, emote: toggles[index]) { result in
                DispatchQueue.main.async {
                    guard !delivered else { return }
                    delivered = true
                    // Older picks still advance the same live baseline, never
                    // a replacement account/session or a cleared diary.
                    guard alignments[entryId] === state, state.owner.active else {
                        completion()
                        return
                    }
                    switch result {
                    case .success:
                        applyConfirmedToggle(toggles[index])
                        sendNext(index + 1)
                    case .failure:
                        finishFailure()
                    }
                }
            }
        }
        sendNext(0)
    }
}

final class BearyEmotePickerSheetViewController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout, BearySystemSheetSizing {

    var onPick: ((String) -> Void)?
    var onLeaving: (() -> Void)?
    private var retired = false

    /// 回应音只在本地主文件回读确认后播放。
    var playsPickSound = true
    /// 已贴的回应 key（打开时由调用方传入）：网格里给它橙圈，
    /// 点它即取消（单贴口径，见 BearyBearResponse）。
    var selectedKey: String?

    /// #722 修红：焦点返回用的原焦点元素（init 时记、消失时还）；#722 原支只写了
    /// 读写两处、漏了声明本身（通知页同款写法：private weak var，见该文件 2654 行）。
    private weak var previousFocusedElement: AnyObject?

    override init(nibName nibNameOrNil: String?, bundle nibBundleOrNil: Bundle?) {
        super.init(nibName: nibNameOrNil, bundle: nibBundleOrNil)
        // 打开前先记焦点：present 后当前焦点即被 Sheet 夺走，此时再记就晚了。
        // 调用方均为“创建后立即 present”（首页/个人页/详情/盲盒四处），init 时
        // 焦点仍在原入口控件上。
        if #available(iOS 17.0, *) {
            previousFocusedElement = UIAccessibility.focusedElement(using: nil) as? AnyObject
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    #if DEBUG
    // Keep the real title/role/frame. Only the isolated UI probe reads
    // live diagnostic state through its accessibility value.
    private final class SheetModalityProbeTitleLabel: UILabel {
        var readback: (() -> String?)?
        override var accessibilityValue: String? {
            get { readback?() ?? super.accessibilityValue }
            set { super.accessibilityValue = newValue }
        }
        // Some XCTest snapshots omit the value attribute of a static
        // header. Keep the real title as a prefix, with the same read-only
        // diagnostic as a fallback in this probe only.
        override var accessibilityLabel: String? {
            get {
                let title = super.accessibilityLabel ?? text ?? ""
                guard let payload = readback?() else { return title }
                return title + "\n[SheetModality]" + payload
            }
            set { super.accessibilityLabel = newValue }
        }
    }
    #endif
    private let titleLabel: UILabel = {
        #if DEBUG
        if BearyScreenshotSeed.isSheetModalityProbe { return SheetModalityProbeTitleLabel() }
        #endif
        return UILabel()
    }()
    /// 持有 collection 引用：高度按内容算（见 updatePreferredContentSize）。
    private var emoteCollectionView: UICollectionView?
    /// 视觉批 2-2：本次打开时读到的最近使用列表（倒序、最多 8 个）；空时不建
    /// 最近节，collection 退回单节全量网格，不留空行占位。
    private var recentEmoteKeys: [String] = BearyEmoteRecentStore.load()
    /// 底部悬浮胶囊分类条（2026-11-25 Li 定，预览定版；2026-11-27 Li 定合并：
    /// 上面节日组 pill 行并进本条，底下单一一排分类）：分类切换的唯一入口，
    /// 点按切页；不足 2 类（无可切换对象）时不建条。
    private var capsuleBar: BearyEmoteCapsuleBarView?

    #if DEBUG
    private var probePanBegan = 0
    private var probePanChanged = 0
    private var probePanEnded = 0
    private var probePanCancelled = 0
    private var probePanTranslationY: CGFloat = 0

    // Read the actual mounted UICollectionView and hit-test the proposed
    // interior path. This is diagnostic data on the existing title, not an
    // input proxy: no scrolling, gesture injection, or layout mutation here.
    private func sheetModalityProbeReadback() -> String? {
        guard Thread.isMainThread, BearyScreenshotSeed.isSheetModalityProbe,
              let collection = emoteCollectionView, let window = collection.window,
              !collection.bounds.isEmpty else { return nil }
        let bounds = collection.bounds
        let lower = min(bounds.maxY - 20,
            capsuleBar.map { $0.convert($0.bounds, to: collection).minY - 16 } ?? bounds.maxY - 20)
        let upper = bounds.minY + 20
        let height = max(0, lower - upper)
        let start = CGPoint(x: bounds.midX, y: upper + height * 0.78)
        let end = CGPoint(x: bounds.midX, y: upper + height * 0.22)
        func hitAt(_ point: CGPoint) -> UIView? {
            window.hitTest(collection.convert(point, to: window), with: nil)
        }
        func receivesCollectionPan(_ hit: UIView?) -> Bool {
            guard let hit else { return false }
            return hit === collection || hit.isDescendant(of: collection)
        }
        let startHit = hitAt(start)
        let endHit = hitAt(end)
        func screenPoint(_ point: CGPoint) -> [Double] {
            let rect = UIAccessibility.convertToScreenCoordinates(CGRect(origin: point, size: CGSize(width: 1, height: 1)), in: collection)
            return [Double(rect.minX), Double(rect.minY)]
        }
        let card = UIAccessibility.convertToScreenCoordinates(view.bounds, in: view)
        let maxOffset = max(-collection.adjustedContentInset.top,
                            collection.contentSize.height - bounds.height + collection.adjustedContentInset.bottom)
        let snapshot: [String: Any] = [
            "start": screenPoint(start), "end": screenPoint(end),
            "startHitsGrid": receivesCollectionPan(startHit), "endHitsGrid": receivesCollectionPan(endHit),
            "startHitClass": startHit.map { String(describing: type(of: $0)) } ?? "none",
            "endHitClass": endHit.map { String(describing: type(of: $0)) } ?? "none",
            "cardTop": Double(card.minY), "offsetY": Double(collection.contentOffset.y),
            "maxOffsetY": Double(maxOffset), "contentHeight": Double(collection.contentSize.height),
            "viewportHeight": Double(bounds.height), "scrollEnabled": collection.isScrollEnabled,
            "panEnabled": collection.panGestureRecognizer.isEnabled, "panState": collection.panGestureRecognizer.state.rawValue,
            "dragging": collection.isDragging, "decelerating": collection.isDecelerating,
            "began": probePanBegan, "changed": probePanChanged, "ended": probePanEnded,
            "cancelled": probePanCancelled, "translationY": Double(probePanTranslationY)
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: snapshot, options: [.sortedKeys]) else { return nil }
        return String(data: data, encoding: .utf8)
    }
    #endif

    /// 页划分（2026-12-15 Li 定）：平时只有小熊一页（40 只）；节日期间
    /// 底部增加当天适用的节日栏（各组全部表情），过节消失。节日判定复用
    /// 节日飘落的 BearyFestival 表（含开发者「节日期间」开关）。
    private enum Page: Equatable {
        case builtin
        case festivalGroup(Int)
    }
    // Freeze category identities for this sheet, including days with two eligible
    // festivals. A midnight rollover cannot invalidate an active collection index.
    private lazy var pages: [Page] = {
        var result: [Page] = [.builtin]
        for festival in BearyFestival.currentPeriodFestivals() {
            if let index = bearyEmoteFestivalGroups.firstIndex(where: { $0.id == festival.rawValue }) {
                result.append(.festivalGroup(index))
            }
        }
        return result
    }()
    /// 当前页下标；打开默认小熊表情页（composer 第 1 页、回应第 0 页）。
    private var currentPageIndex = 0
    private var hasRecentSection: Bool { !recentEmoteKeys.isEmpty }

    /// 当前页内的节：小熊表情页顶上是最近使用那行（2026-11-27 Li 定：
    /// 最近使用不删，放小熊表情页最上面）；其余页只有主节。
    private enum PageSection { case recent, main }
    private func pageSections() -> [PageSection] {
        if pages[currentPageIndex] == .builtin, hasRecentSection { return [.recent, .main] }
        return [.main]
    }
    private func emoteKeys(forPageSection section: PageSection) -> [String] {
        switch section {
        case .recent: return recentEmoteKeys
        case .main:
            switch pages[currentPageIndex] {
            case .builtin: return BearyEmoteKeys.all
            case .festivalGroup(let index): return bearyEmoteFestivalGroups[index].keys
            }
        }
    }

    /// 底部悬浮胶囊分类条：唯一分类入口（2026-11-27 Li 定合并：节日组 pill 行
    /// 并进本条，上面那排删掉）。一排横向可滑，放下所有分类：自定义／内置／
    /// 节日组（最近使用不进本条，
    /// 它在小熊表情页顶部）；不足 2 类（无可切换对象）时不建条。胶囊项与页
    /// 一一对应，下标即页下标。分类名：custom 复用既有 key；builtin 无既有
    /// key，新加 emote_picker.section.builtin（英文为 agent 译法、非 Li 定版）；
    /// 节日组名复用 emote_picker.festival.<id>。
    private func buildCapsuleBar() {
        var items: [BearyEmoteCapsuleBarView.Item] = []
        // 顺序：小熊在前，节日期间多一栏当天节日；只有小熊一页时
        // 不足 2 类、不建条（底部栏只在节日期间出现）。
        for page in pages {
            switch page {
            case .builtin:
                items.append(BearyEmoteCapsuleBarView.Item(titleKey: pageTitleKey(for: page), iconKey: "happy"))
            case .festivalGroup(let index):
                let group = bearyEmoteFestivalGroups[index]
                items.append(BearyEmoteCapsuleBarView.Item(titleKey: pageTitleKey(for: page), iconKey: group.representativeKey))
            }
        }
        guard items.count >= 2 else { return }
        let bar = BearyEmoteCapsuleBarView()
        bar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bar)
        NSLayoutConstraint.activate([
            bar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: BearySpace.lg),
            bar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -BearySpace.lg),
            bar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -BearyEmoteCapsuleBarView.bottomMargin),
            bar.heightAnchor.constraint(equalToConstant: BearyEmoteCapsuleBarView.capsuleHeight),
        ])
        // 末行预留：网格底 inset＝胶囊高＋底距，末行能滚到胶囊上方、不被盖住。
        emoteCollectionView?.contentInset.bottom = BearyEmoteCapsuleBarView.reservedBottomInset
        bar.configure(items: items, selectedIndex: currentPageIndex) { [weak self] itemIndex in
            self?.capsuleItemTapped(itemIndex)
        }
        capsuleBar = bar
    }

    /// 页分类名 key（胶囊条与切页播报共用）。
    private func pageTitleKey(for page: Page) -> String {
        switch page {
        case .builtin: return "emote_picker.section.builtin"
        case .festivalGroup(let index): return bearyEmoteFestivalGroups[index].titleKey
        }
    }

    /// 切页：点底栏或左右滑翻页（2026-11-27 Li 定：每组单独一页、横向翻页）。
    /// 只重载当前页的网格，回顶；胶囊选中态立即跟上。
    /// polish-p2-26：按方向滑入（下一页自右、上一页自左），减动效直设；
    /// 切页后播报分类名。
    private func showPage(_ index: Int, animated: Bool) {
        guard pages.indices.contains(index), index != currentPageIndex,
              let collection = emoteCollectionView else { return }
        let direction = index > currentPageIndex ? 1 : -1
        currentPageIndex = index
        capsuleBar?.setSelectedItem(index, animated: animated)
        collection.transform = .identity
        let apply: () -> Void = {
            collection.reloadData()
            collection.setContentOffset(.zero, animated: false)
        }
        if animated, BearyMotion.animated(true) {
            let transition = CATransition()
            transition.type = .push
            transition.subtype = direction > 0 ? .fromRight : .fromLeft
            transition.duration = BearyMotion.micro
            transition.timingFunction = CAMediaTimingFunction(name: .easeOut)
            collection.layer.add(transition, forKey: "emotePageFlip")
            apply()
        } else {
            apply()
        }
        updatePreferredContentSize()
        UIAccessibility.post(notification: .announcement,
                             argument: NSLocalizedString(pageTitleKey(for: pages[index]), comment: ""))
    }

    /// 胶囊点按：切到对应页（胶囊项与页一一对应，下标即页下标）。
    private func capsuleItemTapped(_ itemIndex: Int) {
        showPage(itemIndex, animated: true)
    }

    /// 横滑翻页阈值：横向位移 60pt，或横向速度 500pt/s，且横向占主导；
    /// 纵向滚动不触发（见 handleCollectionPan）。
    private static let pageFlipMinTranslation: CGFloat = 60
    private static let pageFlipMinVelocity: CGFloat = 500
    /// 到头跟手阻尼系数（polish-p2-26）。
    private static let pageFollowEdgeResistance: CGFloat = 0.35

    /// 网格左右滑翻页：左滑下一页、右滑上一页；到头不翻。
    /// 根因（2026-12-08 Li 真机报）：UISwipeGestureRecognizer 挂在纵向滚动的
    /// UICollectionView 上从不触发——UIKit 优先 scroll view 自身的
    /// panGestureRecognizer，pan 一起手就把 swipe 判失败；VC 的
    /// shouldRecognizeSimultaneouslyWith 只是一半握手，scroll view 那头不认。
    /// #2733 上线后从未真机验过。改走 collection 自身 pan 的 .ended 判定，
    /// 不新挂手势、不抢纵向滚动。
    @objc private func handleCollectionPan(_ gesture: UIPanGestureRecognizer) {
        guard let collection = emoteCollectionView else { return }
        let translation = gesture.translation(in: collection)
        #if DEBUG
        if BearyScreenshotSeed.isSheetModalityProbe {
            switch gesture.state {
            case .began: probePanBegan += 1
            case .changed: probePanChanged += 1
            case .ended: probePanEnded += 1
            case .cancelled, .failed: probePanCancelled += 1
            default: break
            }
            probePanTranslationY = translation.y
        }
        #endif
        switch gesture.state {
        case .changed:
            // polish-p2-26：横向占主导时网格跟手位移（到头阻尼），
            // 纵向滚动不跟；减动效不做跟手位移。
            guard !UIAccessibility.isReduceMotionEnabled,
                  abs(translation.x) > abs(translation.y) else { return }
            let atEdge = (currentPageIndex == 0 && translation.x > 0)
                || (currentPageIndex == pages.count - 1 && translation.x < 0)
            let followed = atEdge ? translation.x * Self.pageFollowEdgeResistance : translation.x
            collection.transform = CGAffineTransform(translationX: followed, y: 0)
        case .ended:
            let delta = Self.pageFlipDelta(translation: translation, velocity: gesture.velocity(in: collection))
            if delta != 0, pages.indices.contains(currentPageIndex + delta) {
                showPage(currentPageIndex + delta, animated: true)
            } else {
                // 手势收尾带松手初速回弹（性能口径批 23）。
                resetCollectionFollowTransform(
                    collection,
                    velocity: BearySheetDrag.restoreSpringVelocity(
                        velocity: gesture.velocity(in: collection).x,
                        offset: collection.transform.tx))
            }
        case .cancelled, .failed:
            // 取消/失败无有效松手速度，传 0 走 calm 阻尼。
            resetCollectionFollowTransform(collection)
        default:
            break
        }
    }

    /// 跟手位移回位：微弹簧归零，减动效直设。velocity 为松手
    /// 归一化初速，非 0 时手势阻尼带速回弹，为 0 时 calm 不回弹。
    private func resetCollectionFollowTransform(_ collection: UICollectionView, velocity: CGFloat = 0) {
        guard collection.transform != .identity else { return }
        guard !UIAccessibility.isReduceMotionEnabled else {
            collection.transform = .identity
            return
        }
        BearyMotion.springAnimate(duration: BearyMotion.micro, velocity: velocity, options: [.beginFromCurrentState, .allowUserInteraction], animations: {
            collection.transform = .identity
        })
    }

    /// 横滑翻页判定（纯函数）：横向位移过阈值或横向速度过阈值、且横向占主导
    /// 时返回翻页方向（左滑 +1、右滑 -1），否则返回 0（纵向滚动不翻页）。
    private static func pageFlipDelta(translation: CGPoint, velocity: CGPoint) -> Int {
        let horizontalSwipe = abs(translation.x) > pageFlipMinTranslation && abs(translation.x) > abs(translation.y)
        let horizontalFlick = abs(velocity.x) > pageFlipMinVelocity && abs(velocity.x) > abs(velocity.y)
        guard horizontalSwipe || horizontalFlick else { return 0 }
        return translation.x < 0 ? 1 : -1
    }

    /// 自定义组格数（含首格 ＋ 添加格）。
    /// 内容高下限（首帧 collection 内容尺寸为 0 时用）：sectionInset 上下
    /// ＋一行表情格。行高下限 72 与 sizeForItemAt 一致（自定义组恒 72，
    /// 内置格 max(72, …)）；只作下限，不参与真实高度计算。
    private var minimumCollectionContentHeight: CGFloat {
        let inset = (emoteCollectionView?.collectionViewLayout as? UICollectionViewFlowLayout)?.sectionInset ?? .zero
        return inset.top + 72 + inset.bottom
    }
    /// 弹窗高度封顶 480：内容不足 480 时按内容高，超出时封顶、列表内部滚动。
    private let maxSheetHeight: CGFloat = 480
    /// VoiceOver 焦点返回：与通知弹层同口径（BearyNotificationsViewController），
    /// init 时记下 Sheet 外当前焦点元素（通常为触发回应的入口控件）；关闭后
    /// 把焦点还回去。weak 持有：触发控件是列表 cell 内元素，复用/离屏后失效
    /// 即放弃返回，不强留。取焦点 API 以 iOS 17 起可用作守门，旧系统无显式
    /// 返回、走系统默认行为。

    override func viewDidLoad() {
        super.viewDidLoad()
        // 最近使用只留当前能贴的：小熊 40 只＋节日期间当天节日组。
        let allowed = Set(BearyEmoteKeys.all).union(pages.flatMap { page -> [String] in
            if case .festivalGroup(let index) = page { return bearyEmoteFestivalGroups[index].keys }
            return []
        })
        recentEmoteKeys = recentEmoteKeys.filter { allowed.contains($0) }
        // 无障碍模态范围显式声明：VoiceOver 在 Sheet 打开期间不扫读下层。
        view.accessibilityViewIsModal = true
        BearySheetChrome.applyTopCorners(to: view)
        titleLabel.text = NSLocalizedString("emote_picker.sticker_title", comment: "")
        // 审计 D-13：标题跟系统字号（原 15pt 固定）；标题长高时下方列表顶约束同步下移。
        BearySheetChrome.configureTitle(titleLabel)
        #if DEBUG
        if BearyScreenshotSeed.isSheetModalityProbe {
            titleLabel.accessibilityIdentifier = "beary.sheetProbe.title"
            (titleLabel as? SheetModalityProbeTitleLabel)?.readback = { [weak self] in
                self?.sheetModalityProbeReadback()
            }
        }
        #endif
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(titleLabel)
        let layout = UICollectionViewFlowLayout()
        layout.minimumInteritemSpacing = 6
        layout.minimumLineSpacing = 10
        // 底空白统一 24（2026-12-20 高度扫查，原 14＋安全区＝30）：
        // collection 底已贴 safeAreaLayoutGuide 底沿，sectionInset
        // .bottom 8＋有效安全区 16＝24。
        layout.sectionInset = UIEdgeInsets(top: BearySpace.xs, left: BearySpace.lg, bottom: BearySpace.sm, right: BearySpace.lg)
        let collection = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collection.accessibilityIdentifier = "beary.emotePicker.grid"
        collection.translatesAutoresizingMaskIntoConstraints = false
        collection.backgroundColor = .clear
        // 116 后扫查：与广场/个人页同口径——关掉 delaysContentTouches，滚动容器里的点按立即响应，不等滚动判定。
        collection.delaysContentTouches = false
        collection.dataSource = self
        collection.delegate = self
        collection.register(BearyEmotePickerSheetCell.self, forCellWithReuseIdentifier: "bearyEmotePickerSheetCell")
        collection.register(BearyEmotePickerSectionHeaderView.self, forSupplementaryViewOfKind: UICollectionView.elementKindSectionHeader, withReuseIdentifier: "bearyEmotePickerSectionHeader")
        emoteCollectionView = collection
        view.addSubview(collection)
        NSLayoutConstraint.activate([
            // 顶部留白与公告 sheet 同口径（抓手顶 10＋高 4＋标题间距 16）：
            // 系统抓手占顶区，标题位置不动。
            titleLabel.topAnchor.constraint(equalTo: view.topAnchor, constant: BearySheetChrome.titleTopInset),
            titleLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: BearySpace.lg),
            collection.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 12),
            collection.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            collection.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collection.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        // 打开默认小熊表情页；网格左右滑翻页（走 collection 自身 pan，
        // 见 handleCollectionPan，不另挂 swipe 手势）。
        currentPageIndex = pages.firstIndex(of: .builtin) ?? 0
        collection.panGestureRecognizer.addTarget(self, action: #selector(handleCollectionPan(_:)))
        buildCapsuleBar()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // A cancelled drag cannot restore a retired authorization.
        if retired { dismiss(animated: false); return }
        // VoiceOver：Sheet 出现即聚焦标题。下一 runloop 再发，等布局与过渡
        // 落位后再取标题；若期间已关闭（view 已离线）则不发。未开 VoiceOver
        // 时 post 为空操作。
        DispatchQueue.main.async { [weak self] in
            guard let strongSelf = self, strongSelf.view.window != nil else { return }
            UIAccessibility.post(notification: .screenChanged, argument: strongSelf.titleLabel)
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updatePreferredContentSize()
    }

    /// 按当前宽度算内容高，推给系统 sheet 当 detent 高；宽/字号档变化时跟帧补齐。
    /// extraBottomInset 只在进场前（未进窗口、安全区为 0）用调用方的安全区补齐。
    /// 高度按内容算、480 封顶：抓手区（顶 10＋高 4＋间距 16）＋标题行实测高
    /// ＋列表顶距 12＋列表内容实测高＋底安全区；内容超 480 时封顶、列表内部滚动。
    /// 首帧内容高为 0 时按静态结构写下限高（至少一行表情格），不回退 44% 屏高。
    /// 旧 70% 屏高上限不再单算：系统 detent 本身按 88% 容器高封顶。
    func updatePreferredContentSize(extraBottomInset: CGFloat = 0) {
        guard let collection = emoteCollectionView else { return }
        collection.layoutIfNeeded()
        // 内容高为 0 时不直接 return：首帧 collection 还没量出内容尺寸
        // （自定义组等异步库）就走 detent 的 44% 回退、上下留空；先按
        // 静态结构写一个下限高，数据回来后 viewDidLayoutSubviews 重算
        // 真实高度。内置节恒有内容，下限只是首帧占位。
        let contentHeight = max(collection.collectionViewLayout.collectionViewContentSize.height, minimumCollectionContentHeight)
        let headerHeight: CGFloat = BearySheetChrome.titleTopInset + titleLabel.intrinsicContentSize.height + BearySpace.md
        // 胶囊在时预留胶囊高＋底距（内容不足时胶囊落在内容之下、不盖末行）；
        // 内容超高封顶时由底 contentInset 兜底（末行可滚到胶囊上方）。
        let capsuleSpace: CGFloat = capsuleBar == nil ? 0 : BearyEmoteCapsuleBarView.reservedBottomInset
        BearySystemSheet.applyComposedContentSize(
            for: self,
            fittingHeights: [headerHeight + contentHeight + capsuleSpace],
            extraBottomInset: extraBottomInset,
            maximumHeight: maxSheetHeight
        )
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        // 审计 D-13：系统字号档变化时行高需重算（sizeForItemAt 按实际文字高度计），
        // 只刷布局，不重建 cell、不改列数与顺序。
        if previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            emoteCollectionView?.collectionViewLayout.invalidateLayout()
        }
    }

    /// VoiceOver 双指 scrub（无障碍退出手势）：系统 sheet 下滑关闭同口径。
    override func viewWillDisappear(_ animated: Bool) {
        retired = true
        onLeaving?()
        super.viewWillDisappear(animated)
    }

    override func accessibilityPerformEscape() -> Bool {
        onLeaving?()
        dismiss(animated: BearyMotion.animated(true))
        return true
    }

    func numberOfSections(in collectionView: UICollectionView) -> Int {
        return pageSections().count
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        return emoteKeys(forPageSection: pageSections()[section]).count
    }

    /// 页内标题：小熊表情页顶的最近使用行＋自定义页；内置与节日网格不带标题，
    /// 与旧全量网格同款。回应模式只出最近使用标题（在小熊表情页顶部）。
    func collectionView(_ collectionView: UICollectionView, viewForSupplementaryElementOfKind kind: String, at indexPath: IndexPath) -> UICollectionReusableView {
        guard kind == UICollectionView.elementKindSectionHeader else { return UICollectionReusableView() }
        guard let header = collectionView.dequeueReusableSupplementaryView(ofKind: kind, withReuseIdentifier: "bearyEmotePickerSectionHeader", for: indexPath) as? BearyEmotePickerSectionHeaderView else {
            return UICollectionReusableView()
        }
        switch pageSections()[indexPath.section] {
        case .recent:
            header.configure(title: NSLocalizedString("emote_picker.section.recent", comment: ""))
        case .main:
            return UICollectionReusableView()
        }
        return header
    }

    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout, referenceSizeForHeaderInSection section: Int) -> CGSize {
        switch pageSections()[section] {
        case .recent:
            guard hasRecentSection else { return .zero }
            // UI 审查二轮第 19 项：节头最小 28，按标题实测高长（上下各留 6）；
            // 默认字号实测 + 12 不超过 28，视觉不变。字号档变化已有 invalidateLayout。
            let title = NSLocalizedString("emote_picker.section.recent", comment: "")
            let font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 13, weight: .semibold)) // beary-lint: allow（与节头 label 同款 13 semibold 定档走 scaledFont）
            let textHeight = (title as NSString).boundingRect(
                with: CGSize(width: max(collectionView.bounds.width - BearySpace.lg * 2, 0), height: CGFloat.greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [NSAttributedString.Key.font: font],
                context: nil
            ).height.rounded(.up)
            return CGSize(width: collectionView.bounds.width, height: max(28, textHeight + 12))
        case .main:
            return .zero
        }
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        guard let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "bearyEmotePickerSheetCell", for: indexPath) as? BearyEmotePickerSheetCell else {
            return UICollectionViewCell()
        }
        let key = emoteKeys(forPageSection: pageSections()[indexPath.section])[indexPath.item]
        cell.configure(key: key, isRecent: pageSections()[indexPath.section] == .recent, isSelected: key == selectedKey)
        #if DEBUG
        if BearyScreenshotSeed.isSheetModalityProbe {
            cell.accessibilityIdentifier = "beary.sheetProbe.item.\(indexPath.section).\(indexPath.item)"
        }
        #endif
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> CGSize {
        let width = BearyPickerGrid.itemWidth(for: collectionView.bounds.width, columns: 4, sideInset: BearySpace.lg, interitemSpacing: 6)
        // 审计 D-13：行高按实际文字高度计——名称用与 cell 一致的缩放 11pt 字、
        // 格宽减左右各 2 内边距量取，允许多行；默认字号下 46 + 4 + 单行高 + 8
        // 仍为 72，与原固定高一致；放大后名称换行，行高随之长高，不裁字。
        // 列数（4 列）与排列顺序不动；字号档变化时 traitCollectionDidChange 刷布局重算。
        let key = emoteKeys(forPageSection: pageSections()[indexPath.section])[indexPath.item]
        let name = BearyText.moodNames[key] ?? key
        let nameFont = BearyDynamicType.tinyCaptionFont()
        let nameWidth = max(width - 4, 0)
        let nameHeight = (name as NSString).boundingRect(
            with: CGSize(width: nameWidth, height: CGFloat.greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [NSAttributedString.Key.font: nameFont],
            context: nil
        ).height.rounded(.up)
        let height = max(72, 46 + 4 + nameHeight + 8)
        return CGSize(width: width, height: height)
    }

    /// 审计 2026-11-02 弹窗组：回应 Sheet 防重复点选——点选后立即禁用选项，
    /// 挡住 0.38s 关闭窗口内的二次点选；关闭完成（视图离线）后恢复，
    /// 本 Sheet 单次呈现单例，恢复仅为防御（调用方 dismiss 后实例即丢弃）。
    /// 内容区超大字号：列表本身就是 collectionView，内容超高时内部滚动，
    /// 行高已按实际文字高度计（D-13），无需另改。
    private var didPickEmote = false

    func collectionView(_ collectionView: UICollectionView, didHighlightItemAt indexPath: IndexPath) {
        guard let cell = collectionView.cellForItem(at: indexPath) else { return }
        BearyIconMotion.rowPressDown(on: cell.contentView)
    }

    func collectionView(_ collectionView: UICollectionView, didUnhighlightItemAt indexPath: IndexPath) {
        guard let cell = collectionView.cellForItem(at: indexPath) else { return }
        BearyIconMotion.rowPressUp(on: cell.contentView)
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        // 单贴：单次点选后禁用，挡住关闭窗口内的二次点选；
        // 点已贴的同一个由调用方按取消处理（BearyBearResponse.applying）。
        guard !didPickEmote else { return }
        didPickEmote = true
        collectionView.isUserInteractionEnabled = false
        let pickedKey = emoteKeys(forPageSection: pageSections()[indexPath.section])[indexPath.item]
        onPick?(pickedKey)
    }

    /// polish-p2-28：网格只播可见格——自定义组 GIF 与内置表情同口径，
    /// willDisplay 起播、didEndDisplaying 停播（此前内置格滚出仍在播，
    /// 只靠 prepareForReuse／离窗停）。胶囊条静态化是可见动效变化，待预览。
    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        (cell as? BearyEmotePickerSheetCell)?.setPlaying(true)
    }

    func collectionView(_ collectionView: UICollectionView, didEndDisplaying cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        (cell as? BearyEmotePickerSheetCell)?.setPlaying(false)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // 关闭完成后再恢复选项（单例防御；正常关闭后实例即丢弃）。
        didPickEmote = false
        emoteCollectionView?.isUserInteractionEnabled = true
        // VoiceOver 焦点返回：仅真正被 dismiss 时还（被上层弹窗盖住时
        // isBeingDismissed 为 false，不抢焦点）。下滑/点外面/退出手势
        // 与点选后调用方关闭四路皆汇到此处，无需各路重复发。
        if isBeingDismissed, let element = previousFocusedElement {
            UIAccessibility.post(notification: .layoutChanged, argument: element)
            previousFocusedElement = nil
        }
    }
}

// MARK: - 视觉批 2-2：最近使用节标题
/// 只在最近节存在时出现（referenceSizeForHeaderInSection 其余情况回 .zero，
/// 故最近行为空时不留占位）。样式沿用搜索页“最近搜索”标题口径：13 半粗
/// scaled、灰字、左 inset 16 与网格 sectionInset 左边对齐；不新增图标与按钮。
final class BearyEmotePickerSectionHeaderView: UICollectionReusableView {

    private let titleLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 13, weight: .semibold))
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = BearyColors.gray
        titleLabel.numberOfLines = 0
        addSubview(titleLabel)
        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: BearySpace.lg),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -BearySpace.lg),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleLabel.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: BearySpace.tightGap),
            titleLabel.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -BearySpace.tightGap),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(title: String) {
        titleLabel.text = title
    }
}

final class BearyEmotePickerSheetCell: UICollectionViewCell {

    private let emoteSlot = UIView()
    private var emoteView: BearyEmoteView?
    private let nameLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        emoteSlot.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(emoteSlot)
        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.textAlignment = .center
        // 审计 D-13：放大后名称允许换行（行高见 sizeForItemAt 的实测计算）。
        nameLabel.numberOfLines = 0
        contentView.addSubview(nameLabel)
        NSLayoutConstraint.activate([
            emoteSlot.topAnchor.constraint(equalTo: contentView.topAnchor),
            emoteSlot.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            emoteSlot.widthAnchor.constraint(equalToConstant: 46),
            emoteSlot.heightAnchor.constraint(equalToConstant: 46),
            nameLabel.topAnchor.constraint(equalTo: emoteSlot.bottomAnchor, constant: 4),
            nameLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 2),
            nameLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -2),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// polish-p2-28：可见才播（willDisplay／didEndDisplaying 调用）。
    func setPlaying(_ playing: Bool) {
        if playing { emoteView?.play() } else { emoteView?.stop() }
    }

    /// 深橙描边是动态色转 CGColor，深浅切换时按当前 trait 重解析
    /// （2026-12-17 Muse 复核：只在 configure 赋值会停在旧色）。
    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle {
            emoteSlot.layer.borderColor = BearyColors.deepOrangeText.resolvedColor(with: traitCollection).cgColor
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        emoteView?.stop()
        isAccessibilityElement = false
        accessibilityLabel = nil
        accessibilityTraits = []
    }

    /// G21：dark 死参数已从签名去掉（深浅由播放器内部处理）。
    func configure(key: String, isRecent: Bool = false, isSelected: Bool = false) {
        let name = BearyText.moodNames[key] ?? key
        if let current = emoteView, current.emoteKey == key {
            current.play()
        } else {
            emoteView?.stop()
            emoteView?.removeFromSuperview()
            let next = BearyEmoteView(key: key, animated: true)
            next.translatesAutoresizingMaskIntoConstraints = false
            emoteSlot.addSubview(next)
            NSLayoutConstraint.activate([
                next.topAnchor.constraint(equalTo: emoteSlot.topAnchor),
                next.bottomAnchor.constraint(equalTo: emoteSlot.bottomAnchor),
                next.leadingAnchor.constraint(equalTo: emoteSlot.leadingAnchor),
                next.trailingAnchor.constraint(equalTo: emoteSlot.trailingAnchor),
            ])
            emoteView = next
        }
        // 审计 D-13：名称跟系统字号（原 11pt 固定），与 sizeForItemAt 量取用同一缩放字。
        // 已贴的那个给深橙圈（点它取消，浅色小面积描边走 deepOrangeText）；圈在表情槽上，不占布局。
        emoteSlot.layer.cornerRadius = 999
        emoteSlot.layer.borderWidth = isSelected ? 2 : 0
        emoteSlot.layer.borderColor = BearyColors.deepOrangeText.resolvedColor(with: traitCollection).cgColor
        nameLabel.font = BearyDynamicType.tinyCaptionFont()
        nameLabel.adjustsFontForContentSizeCategory = true
        nameLabel.textColor = BearyColors.gray
        nameLabel.text = name
        isAccessibilityElement = true
        accessibilityTraits = [.button]
        accessibilityLabel = isRecent
            ? String(format: NSLocalizedString("emote_picker.recent_accessibility_label", comment: ""), name)
            : name
        nameLabel.isAccessibilityElement = false
        emoteSlot.isAccessibilityElement = false
        emoteView?.isAccessibilityElement = false
    }
}

// MARK: - 表情选择器底部悬浮胶囊分类条

/// 底部悬浮胶囊分类条（2026-11-25 Li 定，预览定版；2026-11-27 Li 定合并：
/// 节日组 pill 行并进本条，底下单一一排分类）：圆角胶囊钉在 sheet 底部，
/// 分类图标一排横向可滑（内置／当天节日；最近使用不进本条，
/// 它在小熊表情页顶部），选中图标上抬 14pt
/// ＋下方小圆点；点按切到对应页；条常驻底部，网格在条下滚动，末行由底
/// contentInset 顶到条上方。项少放得下时按可用宽均分，放不下时每项 60pt
/// 横向可滑。
final class BearyEmoteCapsuleBarView: UIView, UIGestureRecognizerDelegate {

    /// 胶囊高 64；圆角取高一半（height/2，不写字面量）；底距安全区 12。
    static let capsuleHeight: CGFloat = 64
    static let bottomMargin: CGFloat = BearySpace.md
    /// 网格底 contentInset 预留＝胶囊高＋底距（76），让末行能滚到胶囊上方；
    /// sheet 高度同样加这段（内容不足时胶囊落在内容之下、不盖末行）。
    static let reservedBottomInset: CGFloat = capsuleHeight + bottomMargin
    /// 选中图标上抬与图标尺寸、圆点直径（上抬 14 与旧 pill 头同值）。
    static let selectedRaise: CGFloat = 14
    static let iconSize: CGFloat = 36
    static let dotDiameter: CGFloat = 6

    struct Item {
        let titleKey: String
        /// 表情 key（BearyEmoteView 渲染）；走官方图标时为空。
        let iconKey: String?
        /// 官方手绘图标包名（如 icon_plus）；有值时用 UIImageView 渲染，不用表情。
        let iconImageName: String?
        // 显式 init：成员逐项构造器遇带默认值的属性时编译器只认
        // init(titleKey:)（v2 simulator 红实证），故不用合成构造器。
        init(titleKey: String, iconKey: String? = nil, iconImageName: String? = nil) {
            self.titleKey = titleKey
            self.iconKey = iconKey
            self.iconImageName = iconImageName
        }
    }

    /// 横向滚动容器＋横向栈：项少时均分、项多时横滑（见 layoutSubviews）。
    private let itemScrollView = UIScrollView()
    private let stackView = UIStackView()
    private var itemButtons: [UIButton] = []
    private var itemWidthConstraints: [NSLayoutConstraint] = []
    /// 内容栈显式宽度约束（项宽×项数，layoutSubviews 同步）：只靠栈钉
    /// contentLayoutGuide＋每项宽度约束，contentSize 没有可靠地超过视口宽
    /// （2026-12-13 Li 真机报底栏不能左右滑动），后半分类裁在视口外又滚不过去。
    private var stackWidthConstraint: NSLayoutConstraint?
    private var iconSlots: [UIView] = []
    private var dots: [UIView] = []
    private var selectedIndex = 0
    private var onSelect: ((Int) -> Void)?
    /// 初始选中项待滚动：configure 在 viewDidLoad 里调，那时条还没布局、
    /// 滚不到位；首次布局完成后再把选中项滚进视野。
    private var pendingScrollToSelected = false
    /// 自带横向 pan（2026-12-13 二次真机报仍不能滑）：scrollView 自身 pan
    /// 在系统 sheet 里被 sheet 下滑 pan 抢占、起不来（#3383 只补 contentSize
    /// 没治手势），改由本条自己的 pan 直接驱动 contentOffset，scrollView
    /// 只作容器（isScrollEnabled=false，程序化偏移照常）。纵向拖不接
    /// （shouldBegin 只认横向占主导），sheet 下滑关闭不受影响。
    private let barPan = UIPanGestureRecognizer()
    private var panStartOffsetX: CGFloat = 0
    private var lastPanEndTime: TimeInterval = 0
    /// 放得下时均分、放不下时横滑的分界项宽（与旧 pill 项同宽）。
    private static let minItemWidth: CGFloat = 60

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = BearyColors.surface2
        layer.cornerRadius = Self.capsuleHeight / 2
        layer.masksToBounds = false
        // 底部悬浮胶囊条走 L1 三层暖灰影（2026-12-14 统一口径，旧
        // raised 单层作废）；影形圆角取胶囊半高。
        BearyShadow.applyL1(to: self, cornerRadius: Self.capsuleHeight / 2)
        itemScrollView.translatesAutoresizingMaskIntoConstraints = false
        itemScrollView.showsHorizontalScrollIndicator = false
        itemScrollView.showsVerticalScrollIndicator = false
        // 点按立即反馈不等滚动判定；拖动起手后滚动视图取消按钮触摸，
        // 横滑不误触切页（与热力图横滑同口径）。方向锁定防斜滑被
        // sheet 下滑手势带走。
        itemScrollView.delaysContentTouches = false
        itemScrollView.canCancelContentTouches = true
        itemScrollView.isDirectionalLockEnabled = true
        // 横滑由 barPan 驱动（见 barPan 注释），scrollView 自身 pan 关掉，
        // 防两套手势双重驱动偏移。
        itemScrollView.isScrollEnabled = false
        itemScrollView.contentInsetAdjustmentBehavior = .never
        // 滚动区扩到胶囊全宽，左右视觉边距改走 contentInset：整条胶囊
        // 都能起手横滑，不再只有中间一段（边距区起手原先落到胶囊本体上）。
        itemScrollView.contentInset = UIEdgeInsets(top: 0, left: BearySpace.lg, bottom: 0, right: BearySpace.lg)
        addSubview(itemScrollView)
        stackView.translatesAutoresizingMaskIntoConstraints = false
        stackView.axis = .horizontal
        stackView.distribution = .fill
        stackView.alignment = .fill
        stackView.spacing = 0
        itemScrollView.addSubview(stackView)
        NSLayoutConstraint.activate([
            itemScrollView.topAnchor.constraint(equalTo: topAnchor),
            itemScrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
            itemScrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            itemScrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            stackView.topAnchor.constraint(equalTo: itemScrollView.contentLayoutGuide.topAnchor),
            stackView.bottomAnchor.constraint(equalTo: itemScrollView.contentLayoutGuide.bottomAnchor),
            stackView.leadingAnchor.constraint(equalTo: itemScrollView.contentLayoutGuide.leadingAnchor),
            stackView.trailingAnchor.constraint(equalTo: itemScrollView.contentLayoutGuide.trailingAnchor),
            stackView.heightAnchor.constraint(equalTo: itemScrollView.frameLayoutGuide.heightAnchor),
        ])
        let stackWidth = stackView.widthAnchor.constraint(equalToConstant: 0)
        stackWidth.isActive = true
        stackWidthConstraint = stackWidth
        barPan.addTarget(self, action: #selector(handleBarPan(_:)))
        barPan.delegate = self
        barPan.cancelsTouchesInView = true
        addGestureRecognizer(barPan)
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
            BearyShadow.applyL1(to: self, cornerRadius: Self.capsuleHeight / 2)
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else { return }
        // 祖先（sheet 容器）的 pan 等本条横向 pan 失败再识别：横拖归底栏，
        // 纵向拖 barPan 在 shouldBegin 自行失败、sheet 下滑照常。
        var ancestor = superview
        while let view = ancestor {
            for recognizer in view.gestureRecognizers ?? [] where recognizer is UIPanGestureRecognizer {
                recognizer.require(toFail: barPan)
            }
            ancestor = view.superview
        }
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === barPan else { return true }
        let velocity = barPan.velocity(in: self)
        let translation = barPan.translation(in: self)
        return abs(velocity.x) > abs(velocity.y) || abs(translation.x) > abs(translation.y)
    }

    /// 横向 pan 直接驱动 contentOffset：1:1 跟手、两端钳住；松手按速度
    /// 投影一小段惯性落位。拖过后短时间内抑制按钮点按，防松手误触切页。
    @objc private func handleBarPan(_ gesture: UIPanGestureRecognizer) {
        let minOffset = -itemScrollView.contentInset.left
        let maxOffset = max(minOffset,
                            itemScrollView.contentSize.width + itemScrollView.contentInset.right - itemScrollView.bounds.width)
        switch gesture.state {
        case .began:
            panStartOffsetX = itemScrollView.contentOffset.x
        case .changed:
            let target = min(max(panStartOffsetX - gesture.translation(in: self).x, minOffset), maxOffset)
            itemScrollView.contentOffset = CGPoint(x: target, y: 0)
        case .ended, .cancelled:
            lastPanEndTime = CACurrentMediaTime()
            let projected = itemScrollView.contentOffset.x - gesture.velocity(in: self).x * 0.12
            let target = min(max(projected, minOffset), maxOffset)
            itemScrollView.setContentOffset(CGPoint(x: target, y: 0), animated: true)
        default:
            break
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        BearyShadow.updateLayeredShadow(on: self)
        // sheet pan 可能晚于 didMoveToWindow 才挂上，布局时再补一次
        // require（重复 require 无害），保证横拖不被 sheet 抢。
        if window != nil {
            var ancestor = superview
            while let view = ancestor {
                for recognizer in view.gestureRecognizers ?? [] where recognizer is UIPanGestureRecognizer {
                    recognizer.require(toFail: barPan)
                }
                ancestor = view.superview
            }
        }
        // 放得下时均分（项少时与旧 fillEqually 同款外观），放不下时每项 60pt 横滑。
        // 可用宽扣掉左右 contentInset（视觉边距），与滚动区扩全宽前同口径。
        let available = itemScrollView.bounds.width - itemScrollView.contentInset.left - itemScrollView.contentInset.right
        guard available > 0, !itemWidthConstraints.isEmpty else { return }
        let width = max(Self.minItemWidth, available / CGFloat(itemWidthConstraints.count))
        for constraint in itemWidthConstraints where constraint.constant != width {
            constraint.constant = width
        }
        // 内容栈显式宽＝项宽×项数，保证 contentSize 真正超过视口、可横滑；
        // 均分模式下正好等于可用宽，不产生多余滚动。
        let stackWidth = width * CGFloat(itemWidthConstraints.count)
        if let stackWidthConstraint = stackWidthConstraint, stackWidthConstraint.constant != stackWidth {
            stackWidthConstraint.constant = stackWidth
        }
        if pendingScrollToSelected {
            pendingScrollToSelected = false
            scrollSelectedIntoView(animated: false)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// 项在 init 时一次建好（分类是静态表），这里只同步选中态与回调。
    func configure(items: [Item], selectedIndex: Int, onSelect: @escaping (Int) -> Void) {
        self.onSelect = onSelect
        self.selectedIndex = selectedIndex
        for button in itemButtons {
            stackView.removeArrangedSubview(button)
            button.removeFromSuperview()
        }
        itemButtons = []
        itemWidthConstraints = []
        iconSlots = []
        dots = []
        // 先按最小项宽给内容栈一个不冲突的宽，layoutSubviews 再按可用宽校准。
        stackWidthConstraint?.constant = Self.minItemWidth * CGFloat(items.count)
        for (index, item) in items.enumerated() {
            let button = UIButton(type: .custom)
            button.translatesAutoresizingMaskIntoConstraints = false
            button.accessibilityLabel = NSLocalizedString(item.titleKey, comment: "")
            button.accessibilityTraits = [.button]
            button.addTarget(self, action: #selector(itemTapped(_:)), for: .touchUpInside)
            button.bearyAddPressFeedback()
            button.tag = index
            stackView.addArrangedSubview(button)
            itemButtons.append(button)
            let widthConstraint = button.widthAnchor.constraint(equalToConstant: Self.minItemWidth)
            widthConstraint.isActive = true
            itemWidthConstraints.append(widthConstraint)
            let iconSlot = UIView()
            iconSlot.translatesAutoresizingMaskIntoConstraints = false
            iconSlot.isUserInteractionEnabled = false
            button.addSubview(iconSlot)
            iconSlots.append(iconSlot)
            if let imageName = item.iconImageName,
               let iconImage = BearyIconImages.image(named: imageName, pointSize: Self.iconSize) {
                // 官方手绘图标（模板图，跟随 tint）：自定义项用 plus 加号，
                // 与小熊表情的熊脸一眼区分。
                let iconImageView = UIImageView(image: iconImage)
                iconImageView.translatesAutoresizingMaskIntoConstraints = false
                iconImageView.tintColor = BearyColors.ink
                iconImageView.contentMode = .scaleAspectFit
                iconImageView.isUserInteractionEnabled = false
                iconSlot.addSubview(iconImageView)
                NSLayoutConstraint.activate([
                    iconImageView.topAnchor.constraint(equalTo: iconSlot.topAnchor),
                    iconImageView.bottomAnchor.constraint(equalTo: iconSlot.bottomAnchor),
                    iconImageView.leadingAnchor.constraint(equalTo: iconSlot.leadingAnchor),
                    iconImageView.trailingAnchor.constraint(equalTo: iconSlot.trailingAnchor),
                ])
            } else if let emoteKey = item.iconKey {
                let emoteView = BearyEmoteView(key: emoteKey, animated: true)
                emoteView.translatesAutoresizingMaskIntoConstraints = false
                emoteView.isUserInteractionEnabled = false
                iconSlot.addSubview(emoteView)
                NSLayoutConstraint.activate([
                    emoteView.topAnchor.constraint(equalTo: iconSlot.topAnchor),
                    emoteView.bottomAnchor.constraint(equalTo: iconSlot.bottomAnchor),
                    emoteView.leadingAnchor.constraint(equalTo: iconSlot.leadingAnchor),
                    emoteView.trailingAnchor.constraint(equalTo: iconSlot.trailingAnchor),
                ])
            }
            let dot = UIView()
            dot.translatesAutoresizingMaskIntoConstraints = false
            dot.backgroundColor = BearyColors.ink
            dot.layer.cornerRadius = Self.dotDiameter / 2
            dot.alpha = 0
            dot.isUserInteractionEnabled = false
            button.addSubview(dot)
            dots.append(dot)
            NSLayoutConstraint.activate([
                iconSlot.centerXAnchor.constraint(equalTo: button.centerXAnchor),
                iconSlot.centerYAnchor.constraint(equalTo: button.centerYAnchor),
                iconSlot.widthAnchor.constraint(equalToConstant: Self.iconSize),
                iconSlot.heightAnchor.constraint(equalToConstant: Self.iconSize),
                dot.centerXAnchor.constraint(equalTo: button.centerXAnchor),
                dot.bottomAnchor.constraint(equalTo: button.bottomAnchor, constant: -BearySpace.sm),
                dot.widthAnchor.constraint(equalToConstant: Self.dotDiameter),
                dot.heightAnchor.constraint(equalToConstant: Self.dotDiameter),
            ])
        }
        setSelectedItem(selectedIndex, animated: false)
    }

    func setSelectedItem(_ index: Int, animated: Bool) {
        guard itemButtons.indices.contains(index) else { return }
        selectedIndex = index
        refreshSelection(animated: animated)
        scrollSelectedIntoView(animated: animated)
    }

    /// 选中项滚进视野（放得下时整排可见，不用滚；放不下时把选中项滚到可见区）。
    /// 条还没布局（宽为 0）时先记待滚动，首次布局完成后再滚。
    private func scrollSelectedIntoView(animated: Bool) {
        guard itemButtons.indices.contains(selectedIndex) else { return }
        guard itemScrollView.bounds.width > 0 else {
            pendingScrollToSelected = true
            return
        }
        itemScrollView.layoutIfNeeded()
        // isScrollEnabled=false 时 scrollRectToVisible 不保证动，手动算偏移：
        // 选中项已全可见不动，否则钳进可见区。
        let frame = itemButtons[selectedIndex].frame.insetBy(dx: -8, dy: 0)
        let visibleMin = itemScrollView.contentOffset.x + itemScrollView.contentInset.left
        let visibleMax = itemScrollView.contentOffset.x + itemScrollView.bounds.width - itemScrollView.contentInset.right
        var target = itemScrollView.contentOffset.x
        if frame.minX < visibleMin {
            target = frame.minX - itemScrollView.contentInset.left
        } else if frame.maxX > visibleMax {
            target = frame.maxX - itemScrollView.bounds.width + itemScrollView.contentInset.right
        }
        let minOffset = -itemScrollView.contentInset.left
        let maxOffset = max(minOffset,
                            itemScrollView.contentSize.width + itemScrollView.contentInset.right - itemScrollView.bounds.width)
        target = min(max(target, minOffset), maxOffset)
        if target != itemScrollView.contentOffset.x {
            itemScrollView.setContentOffset(CGPoint(x: target, y: 0), animated: animated)
        }
    }

    /// 选中态：选中图标上抬（只动 transform）＋下方小圆点显现（只动 opacity）；
    /// 未选中图标回落、圆点隐藏。减动效时瞬时切换。
    private func refreshSelection(animated: Bool) {
        let apply = { [weak self] in
            guard let self = self else { return }
            for (index, slot) in self.iconSlots.enumerated() {
                let selected = index == self.selectedIndex
                slot.transform = selected ? CGAffineTransform(translationX: 0, y: -Self.selectedRaise) : .identity
                self.dots[index].alpha = selected ? 1 : 0
            }
            for (index, button) in self.itemButtons.enumerated() {
                button.accessibilityTraits = index == self.selectedIndex ? [.button, .selected] : [.button]
            }
        }
        if animated, UIAccessibility.isReduceMotionEnabled == false {
            UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut], animations: apply)
        } else {
            apply()
        }
    }

    @objc private func itemTapped(_ sender: UIButton) {
        // 横拖松手后紧跟的 touchUpInside 不算点选，防滑完误触切页。
        if CACurrentMediaTime() - lastPanEndTime < 0.3 { return }
        onSelect?(sender.tag)
    }
}
