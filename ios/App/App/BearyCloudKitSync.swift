import CloudKit
import Darwin
import CryptoKit
import Foundation
import ObjectiveC

// ===== Beary iCloud 同步引擎 P1：日记腿 =====
//
// Li 2026-12-09 定：iCloud 是 1.0 默认同步路（iPhone／iPad 之间默认走
// iCloud；安卓互通只走局域网；服务器同步不出）。
//
// P1 只做日记腿：文字＋压缩图＋压缩视频＋Live Photo，走 CKSyncEngine＋
// 自定义 zone BearySync，recordName 确定性（entry-<id>，见
// BearyCloudKitMapping）。原图视频 1.0 不同步，只留 originalPending=1
// 标记；回收站／草稿／日记本／设置同步是 P2；详情页 iCloud 节／
// 静默推送不在 P1。CKError 分类（限流／空间满／附件缺失／
// 部分失败／断网）见错误段 syncFailure(from:) 与
// BearySyncFailure 统一分类层。
//
// 读路径：不直接 CKQuery——读走引擎＋内存镜像（mirror）。fetchEntries
// 先推后拉（见 pushThenPull）：本机有、云上没有或本机更新的日记先推上
// 云，再拉全量进镜像、按页从镜像出。只拉不推会在 finishDiaryRun 把
// 没推过的本机日记当已删处理（见 BearyEntrySync.finishDiaryRun 的
// “拉取集合即全集”语义），所以推是必需的、不是优化。
//
// 引擎状态＋镜像落盘增量（2026-12-21 Li 定：没新内容只轻探）：
// .stateUpdate 的 stateSerialization 与 server-confirmed 镜像归档
// 分两文件落盘（BearyCloudKitCheckpointStore），先写镜像、再写
// token——崩在中间是新镜像＋旧 token，下次增量重拉幂等；反序
// 会永久漏拉。冷启动按账号指纹＋zone 校验后恢复两者建引擎，
// fetchChanges 只拉增量；指纹对不上／zone 被删／token 过期／
// 文件损坏一律丢弃旧检查点全量重建。附件／封面字节没落到
// 本机存储或暂存区前不推进检查点（见 secureMirrorAssets）。
// 待发改动仍登记持久 outbox 脏表（BearySyncOutbox）：
// enqueueSave／enqueueDelete 同步落盘，引擎新建时按表恢复
// 待发集（save 从本地条目重建 record、delete 直接入队），
// 发送成功摘表、失败记 attempts 与退避时刻；推阶段的现场
// 重算保留作播种兜底。序列化里残留的 pending 在建引擎时
// 清掉、靠 outbox 与各腿重算重派生，不靠它恢复。
//
// 媒体内容寻址：Application Support/icloud-media/<sha256>（持久目录，
// 旧 Caches 存量校验迁入，见媒体存储段），图片／实况视频／视频／
// 海报一律按字节 SHA-256 存取；record 上只挂 asset，keys 恒在（见
// BearyCloudKitMapping）。下载先查本地缓存去重；旧服务端 key 的图
// 没有本地字节，keys 照走、显示走服务端 CDN。
//
// 解码失败（毒丸保活，见 BearySyncDecodeQuarantine）：镜像里任一条
// 记录翻不出 Entry／id 与 recordName 对不上，绝不 compactMap 静默
// 丢弃——残缺集合进收尾会把本机那条当已删清掉。前 3 轮整轮失败
// 不收尾（失败态可见）；第 4 轮起隔离该 id：本机副本作保留篇并入
// 返回集合、其余照常同步，坏记录不删不覆盖，每轮复检、修好自动
// 解除。收藏／profile-assets 腿同款（失败只卡本腿，不卡日记腿）。
// 回收站腿在本路不存在（fetchTrash 恒失败，见下），无逐条解码面。
//
// 暗格照常上云（Li 2026-12-09 20:55 定，20:48 的“不上云”作废）：
// 已归档（isArchived）的日记与普通日记一样推拉，archived 标记随
// mapping 同步，别的设备拉回后同样归档。暗格不进通知引用／全文索引／
// 快照／留灯抽取是别的面的白名单规则，不归同步管。
//
// 测试进程无 iCloud entitlement：任何 CloudKit API 调用都会杀掉
// xctest host（见 icloud-p1/STATUS.md）。所以 init 不碰 CloudKit；
// 引擎创建与 accountStatus 探针都只在 ubiquityIdentityToken 非空时
// 走；测试里 token 为 nil，refreshAvailability 在探针前即返回。
// SecTask* 在 iOS target 下编译不过，绝不用；CKContainer.default()
// 测试里是 nil，一律显式 identifier。
//
// 账号指纹门（D22，Li 2026-12-20 批准）：记当前 iCloud 账号指纹
// （userRecordID 的 SHA-256，不存原文）。换 Apple ID 后指纹对不上、
// 或之前同步过的 zone 被删（系统设置里删 iCloud 数据），一律停同步
// 弹确认（继续同步到新账号／仅本地／清空本地再拉），确认前不推不拉、
// 不重建 zone——旧日记（含暗格）不无确认进新账号，删掉的云端数据
// 不被本机推回。门控判定在 BearyICloudAccountGate，探针与
// ensureEngine 双路把关（探针管可用性与弹窗，ensureEngine 是硬门，
// 直达调用也绕不过）。

/// iCloud 账号指纹门（D22）：纯判定＋持久标记＋待确认态。
/// 指纹与 zone 标记只存 UserDefaults（本机偏好，不漫游、不上云）；
/// 待确认态只活内存——没确认就杀进程，下次启动探针凭指纹对不上／
/// zone 仍缺失重新检出，不靠落盘记「弹过没」。
enum BearyICloudAccountGate {

    enum Reason: Equatable {
        /// 从未记过指纹而本机已有日记（升级首跑／首次开启同步）：
        /// 无法证明当前账号就是之前同步的账号，先确认再记基线，
        /// 不把旧日记默默推入可能已换掉的账号。
        case firstSync
        /// 换了 Apple ID：本机数据还没进新账号。
        case accountChanged
        /// 之前同步过的 zone 不在了（删 iCloud 数据），或本机有
        /// 日记而当前账号里没有同步区（首次同步同口径确认）。
        case zoneDeleted
    }

    enum Decision: Equatable {
        /// 从未记过指纹（新装／升级首跑）：以当前账号为基线，不弹。
        case baseline
        case matched
        case changed
    }

    private static let fingerprintKey = "beary.icloudSync.accountFingerprint"
    private static let zoneKnownKey = "beary.icloudSync.zoneKnown"
    private static let zoneRecreateApprovedKey = "beary.icloudSync.zoneRecreateApproved"

    /// userRecordName 只进哈希、不落盘原文：指纹对得上即可，
    /// 本机不留可关联到 Apple ID 的标识。
    static func fingerprint(userRecordName: String) -> String {
        SHA256.hash(data: Data(userRecordName.utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    static func decision(stored: String?, current: String) -> Decision {
        guard let stored, !stored.isEmpty else { return .baseline }
        return stored == current ? .matched : .changed
    }

    static var storedFingerprint: String? {
        UserDefaults.standard.string(forKey: fingerprintKey)
    }

    /// zone 曾经存在过（建过／拉到过）：之后 zone 缺失即判定
    /// 被删，不自动重建。用户确认继续后清掉，待重建成功再记。
    static var zoneKnown: Bool {
        get { UserDefaults.standard.bool(forKey: zoneKnownKey) }
        set { UserDefaults.standard.set(newValue, forKey: zoneKnownKey) }
    }

    /// 用户已确认把本机数据同步到当前账号、允许建 zone 的一次性
    /// 许可：确认后杀进程、还没建区，下次启动不重复弹。zone
    /// 就绪即清（noteZoneReady）。
    static var zoneRecreateApproved: Bool {
        get { UserDefaults.standard.bool(forKey: zoneRecreateApprovedKey) }
        set { UserDefaults.standard.set(newValue, forKey: zoneRecreateApprovedKey) }
    }

    /// zone 缺失是否要停同步确认：曾经有区被删、或本机已有日记
    /// 而当前账号无区（首次上传含暗格，先确认），都要弹；本机
    /// 无日记的新装直接建区，不打扰。已确认重建的不再弹。
    static func zoneMissingNeedsGate(localHasEntries: Bool) -> Bool {
        !zoneRecreateApproved && (zoneKnown || localHasEntries)
    }

    static func noteZoneReady() {
        zoneKnown = true
        zoneRecreateApproved = false
    }

    // MARK: - 待确认态（内存）

    private static let lock = NSLock()
    private static var pending: (reason: Reason, currentFingerprint: String?)?

    /// 弹窗钩子：SceneDelegate 注册（本文件在测试 target 里，
    /// 不能直引用 App target 的确认 sheet）。主线程回调。
    static var onGateNeeded: ((Reason) -> Void)?

    static var pendingReason: Reason? {
        lock.withLock { pending?.reason }
    }

    static var isPending: Bool { pendingReason != nil }

    static func withConfirmedAccountPhotoCommit(_ commit: () -> Bool) -> Bool {
        guard lock.try() else { return false }
        defer { lock.unlock() }
        guard pending == nil, !hasPendingCloudDeleteCheckpoint else { return false }
        return commit()
    }

    /// 记待确认并通知弹窗层。重复检出也照常通知：弹窗层自己
    /// 防重弹（已弹出／本次前台已划掉不弹），关开关再重开时
    /// 靠这次通知把弹窗递回来，不等下次回前台。
    static func notePending(reason: Reason, currentFingerprint: String?) {
        // 换账号／删区：旧检查点（镜像＋token）属于旧账号／旧区，
        // 立刻清掉——用户选仅本地后日后重开也不许拿旧镜像冒充
        // 当前账号全集。首次同步无旧指纹，检查点按指纹校验自清。
        // Revoke media publication immediately, before checkpoint I/O.
        lock.withLock { pending = (reason, currentFingerprint) }
        if reason == .accountChanged || reason == .zoneDeleted {
            BearyCloudKitCheckpointStore.clear()
        }
        let hook = onGateNeeded
        DispatchQueue.main.async { hook?(reason) }
    }

    /// 用户确认继续同步到当前账号（或清空本地后拉当前账号）：
    /// 指纹更新为当前账号，允许建 zone，待确认清除。
    static func acceptCurrentAccount() {
        let current = lock.withLock { () -> String? in
            let current = pending?.currentFingerprint
            pending = nil
            return current
        }
        if let current, !current.isEmpty {
            UserDefaults.standard.set(current, forKey: fingerprintKey)
        }
        // 确认继续／清空本地再拉都从全量重建：旧镜像不进新账号、
        // 被删的区不靠旧 token 续拉。
        BearyCloudKitCheckpointStore.clear()
        zoneKnown = false
        zoneRecreateApproved = true
    }

    /// 用户在 App 内主动删除云端数据（同步设置「删除云端数据」）
    /// 成功后：旧检查点（镜像＋token）属于已删的区，清掉；指纹
    /// 不动（还是同一个 iCloud 账号）；zone 标记清掉并给一次性
    /// 重建许可——下次同步当新容器建区，不被当成外部删区再弹
    /// 确认。待确认态一并清（删区正是用户刚确认过的动作）。
    // A durable receipt is set only after CloudKit has acknowledged deletion.
    // While it exists, no transport may reuse or rebuild the deleted zone.
    private static let cloudDeleteCheckpointPendingKey = "beary.icloudSync.cloudDeleteCheckpointPending"

    static var hasPendingCloudDeleteCheckpoint: Bool {
        UserDefaults.standard.bool(forKey: cloudDeleteCheckpointPendingKey)
    }

    @discardableResult
    static func noteCloudDataDeleted(
        allowRecreate: Bool = true,
        clearCheckpoint: () -> Bool = { BearyCloudKitCheckpointStore.clear() }
    ) -> Bool {
        UserDefaults.standard.set(true, forKey: cloudDeleteCheckpointPendingKey)
        // Preserve the existing account/zone gate during partial completion.
        zoneRecreateApproved = false
        zoneKnown = true
        guard clearCheckpoint() else { return false }
        lock.withLock { pending = nil }
        zoneKnown = !allowRecreate
        zoneRecreateApproved = allowRecreate
        UserDefaults.standard.removeObject(forKey: cloudDeleteCheckpointPendingKey)
        return true
    }

    /// Retry after a confirmed remote deletion: never contact the cloud or
    /// delete local diaries. Require the usual account/zone gate for any later
    /// recreation, because the original authorization may now be stale.
    @discardableResult
    static func finishPendingCloudDeleteCheckpoint(
        clearCheckpoint: () -> Bool = { BearyCloudKitCheckpointStore.clear() }
    ) -> Bool {
        guard hasPendingCloudDeleteCheckpoint else { return true }
        guard clearCheckpoint() else { return false }
        zoneRecreateApproved = false
        zoneKnown = true
        UserDefaults.standard.removeObject(forKey: cloudDeleteCheckpointPendingKey)
        return true
    }

    /// 用户选仅本地：只清待确认态，指纹与 zone 标记原样保留——
    /// 日后重新打开 iCloud 开关，探针重新检出、再弹确认。
    static func dismissPending() {
        lock.withLock { pending = nil }
    }

    /// 首次记基线（新装／升级首跑）：当前账号即同步账号。
    static func recordBaseline(_ fingerprint: String) {
        UserDefaults.standard.set(fingerprint, forKey: fingerprintKey)
    }

    /// 单测清理：指纹／zone 标记／待确认态全清。
    static func resetForTests() {
        BearyCloudKitCheckpointStore.clear()
        BearyICloudSyncActivity.reset()
        UserDefaults.standard.removeObject(forKey: fingerprintKey)
        UserDefaults.standard.removeObject(forKey: zoneKnownKey)
        UserDefaults.standard.removeObject(forKey: zoneRecreateApprovedKey)
        UserDefaults.standard.removeObject(forKey: cloudDeleteCheckpointPendingKey)
        lock.withLock { pending = nil }
    }
}


/// 引擎检查点落盘（2026-12-21 增量同步）：镜像与 token 分两文件，
/// 先镜像后 token。镜像文件存 server-confirmed 记录归档
/// （kind -> recordName -> NSKeyedArchiver 数据），token 文件存
/// CKSyncEngine.State.Serialization 的 JSON。两文件都带账号指纹
/// 与 zone 名，校验对不上即整份丢弃全量重建，绝不拿旧账号／
/// 旧区的镜像当当前全集（各腿把镜像当全集，不完整会清本机）。
/// 代次：token 记它对应的镜像代次；镜像代次 >= token 代次才
/// 合法（崩在两写之间镜像更新、token 旧，重拉幂等），镜像比
/// token 旧说明写序被破坏，整份丢弃。文件不进备份：换机恢复
/// 备份后全量拉，不拿旧设备 token 续拉。纯本地文件读写，
/// 不碰 CloudKit API，测试进程可直测。
enum BearyCloudKitCheckpointStore {

    struct MirrorEnvelope: Codable, Equatable {
        var version: Int
        var fingerprint: String
        var zoneName: String
        var generation: Int64
        var recordsByKind: [String: [String: Data]]
        var savedAtMs: Int
    }

    struct StateEnvelope: Codable, Equatable {
        var version: Int
        var fingerprint: String
        var zoneName: String
        var mirrorGeneration: Int64
        var stateData: Data
        var savedAtMs: Int
    }

    // A v1 checkpoint can have advanced past unknown library records.
    // Rebuild mirror and change token together on reader capability change.
    static let currentVersion = DiaryStamp.enabled ? 2 : 1
    private static let mirrorFileName = "icloud-engine-mirror.json"
    private static let stateFileName = "icloud-engine-state.json"
    private static let lock = NSLock()
    /// 清除代次：clear 时递增，在途提交凭旧代次写不回来——
    /// 换账号／删区清掉检查点后，旧轮次的 commit 不许把
    /// 旧镜像＋token 写回盘上。
    private static var clearEpoch = 0

    static var currentClearEpoch: Int {
        lock.withLock { clearEpoch }
    }

    private static func directory(_ override: URL?) -> URL? {
        override ?? BearyPaths.appSupport
    }

    private static func write<T: Encodable>(
        _ value: T, fileName: String, directory override: URL?
    ) -> Bool {
        guard let dir = directory(override) else { return false }
        let url = dir.appendingPathComponent(fileName)
        guard let data = try? JSONEncoder().encode(value) else { return false }
        do {
            try FileManager.ensureDirectory(at: dir)
            try data.writeAtomically(to: url)
            var mutableURL = url
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? mutableURL.setResourceValues(values)
            return true
        } catch {
            return false
        }
    }

    @discardableResult
    static func saveMirror(
        _ envelope: MirrorEnvelope, directory override: URL? = nil,
        clearEpoch expectedEpoch: Int? = nil
    ) -> Bool {
        lock.withLock {
            if let expectedEpoch, expectedEpoch != clearEpoch { return false }
            return write(envelope, fileName: mirrorFileName, directory: override)
        }
    }

    @discardableResult
    static func saveState(
        _ envelope: StateEnvelope, directory override: URL? = nil,
        clearEpoch expectedEpoch: Int? = nil
    ) -> Bool {
        lock.withLock {
            if let expectedEpoch, expectedEpoch != clearEpoch { return false }
            return write(envelope, fileName: stateFileName, directory: override)
        }
    }

    /// 读检查点对：任一文件缺失／损坏／版本不对／指纹或 zone
    /// 对不上／镜像代次落后于 token，一律清掉两文件回 nil，
    /// 调用方全量重建，不崩、不半恢复。
    static func load(
        fingerprint: String, zoneName: String, directory override: URL? = nil
    ) -> (mirror: MirrorEnvelope, state: StateEnvelope)? {
        lock.withLock {
            guard let dir = directory(override) else { return nil }
            let mirrorURL = dir.appendingPathComponent(mirrorFileName)
            let stateURL = dir.appendingPathComponent(stateFileName)
            func discard() -> (mirror: MirrorEnvelope, state: StateEnvelope)? {
                try? FileManager.default.removeItem(at: mirrorURL)
                try? FileManager.default.removeItem(at: stateURL)
                return nil
            }
            guard let mirrorData = try? Data(contentsOf: mirrorURL),
                  let stateData = try? Data(contentsOf: stateURL),
                  let mirror = try? JSONDecoder().decode(
                      MirrorEnvelope.self, from: mirrorData),
                  let state = try? JSONDecoder().decode(
                      StateEnvelope.self, from: stateData),
                  mirror.version == currentVersion,
                  state.version == currentVersion,
                  mirror.fingerprint == fingerprint,
                  state.fingerprint == fingerprint,
                  mirror.zoneName == zoneName,
                  state.zoneName == zoneName,
                  !state.stateData.isEmpty,
                  mirror.generation >= state.mirrorGeneration
            else {
                // 两文件都不在是首次同步的常态，不算损坏要清；
                // 在了一个却配不齐才清，免得残文件下次再误读。
                if FileManager.default.fileExists(atPath: mirrorURL.path)
                    || FileManager.default.fileExists(atPath: stateURL.path) {
                    return discard()
                }
                return nil
            }
            return (mirror, state)
        }
    }

    /// 文件不存在只认确切的 Cocoa/ENOENT，不把权限、I/O 或未知读错
    /// 当成已清。检查点固定为两个普通文件，异常路径类型不递归删除。
    private static func checkpointFileMissing(_ error: Error) -> Bool {
        let error = error as NSError
        return (error.domain == NSCocoaErrorDomain
                && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code))
            || (error.domain == NSPOSIXErrorDomain && error.code == Int(POSIXErrorCode.ENOENT.rawValue))
    }

    private static func removeCheckpointFileVerified(
        at url: URL, remove: (URL) throws -> Void,
        attributes: (URL) throws -> [FileAttributeKey: Any]
    ) -> Bool {
        guard url.isFileURL else { return false }
        do {
            let original = try attributes(url)
            guard original[.type] as? FileAttributeType == .typeRegular else { return false }
        } catch {
            return checkpointFileMissing(error)
        }
        do {
            try remove(url)
        } catch {
            guard checkpointFileMissing(error) else { return false }
        }
        do {
            _ = try attributes(url)
            // 返回成功却仍存在，或被其他写入补回：不可宣称清除。
            return false
        } catch {
            return checkpointFileMissing(error)
        }
    }

    /// 既有清除路径；先推进代次拒绝旧提交，再逐一验两文件确实不存在。
    /// 注入闭包仅供隔离临时目录测试，生产使用本地 FileManager。
    /// 其他既有调用方可忽略返回值；本机显式清除必须计入失败。
    @discardableResult
    static func clear(directory override: URL? = nil,
                      remove: (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) },
                      attributes: (URL) throws -> [FileAttributeKey: Any] = {
                          try FileManager.default.attributesOfItem(atPath: $0.path)
                      }) -> Bool {
        lock.withLock {
            BearyPeoplePublicationFence.shared.retirePreparedRow()
            clearEpoch += 1
            guard let dir = directory(override) else { return false }
            // 两个独立回执都要结算，不因第一项失败短路第二项。
            let mirrorCleared = removeCheckpointFileVerified(at: dir.appendingPathComponent(mirrorFileName),
                                                               remove: remove, attributes: attributes)
            let stateCleared = removeCheckpointFileVerified(at: dir.appendingPathComponent(stateFileName),
                                                              remove: remove, attributes: attributes)
            return mirrorCleared && stateCleared
        }
    }

    /// 单桶清除时清检查点（与 outbox 同口径：只有 -1 单桶才清，
    /// 清某个登录账号不清单桶的同步检查点）。
    static func purge(accountId: Int) {
        guard accountId == -1 else { return }
        clear()
    }
}

/// iCloud 本轮是否真有变化（同步条轻探不转圈，2026-12-21）：
/// 增量拉取无修改／删除、也没有待发时，组合态不发布「正在
/// 同步」；一旦拉到变化、入队待发或发出去，立刻记活动并
/// 触发组合态重发布，同步条照常显。手动同步不走这道抑制
/// （见 publishCombinedSyncState 的 manual 判定），失败态
/// 永远照常发布。纯内存标志，进程死即丢、下一轮重探。
enum BearyICloudSyncActivity {
    private static let lock = NSLock()
    private static var observedChanges = false

    static var hasObservedChanges: Bool {
        lock.withLock { observedChanges }
    }

    static func reset() {
        lock.withLock { observedChanges = false }
    }

    static func noteChanges(accountId: Int) {
        let transitioned = lock.withLock { () -> Bool in
            if observedChanges { return false }
            observedChanges = true
            return true
        }
        guard transitioned else { return }
        BearyEntrySync.shared.queue.async {
            BearyEntrySync.shared.publishCombinedSyncState(for: accountId)
        }
    }
}

final class BearyCloudKitSync: BearySyncTransport, @unchecked Sendable {

    // MARK: - 常量

    static let containerIdentifier = "iCloud.com.teddyhn.beary"
    static let zoneName = BearyCloudKitRecord.zoneName
    static let mediaCacheFolder = "icloud-media"

    /// iCloud 同步总开关（UserDefaults）。Li 2026-12-09 定 iCloud 是
    /// 1.0 默认路：无存值时默认开；关掉即本地路（路由层不再建 transport）。
    private static let enabledDefaultsKey = "beary.icloudSync.enabled"

    // Process only. An inconclusive launch must not opt into the legacy
    // implicit default or mutate a stored choice. Retry on the next boot.
    private static let installLock = NSLock()
    private static var installDefaultSuspended = false

    static func suspendImplicitDefault(_ suspended: Bool) {
        installLock.withLock { installDefaultSuspended = suspended }
    }

    static var hasExplicitSyncPreference: Bool {
        UserDefaults.standard.object(forKey: enabledDefaultsKey) != nil
    }

    static var isEnabled: Bool {
        get {
            guard hasExplicitSyncPreference else {
                return installLock.withLock { return !installDefaultSuspended }
            }
            return UserDefaults.standard.bool(forKey: enabledDefaultsKey)
        }
        set {
            let changed = BearySyncRouter.withICloudEnabledMutation {
                let previous = isEnabled
                UserDefaults.standard.set(newValue, forKey: enabledDefaultsKey)
                return previous != newValue
            }
            if changed, !newValue { BearySyncRouter.dropAllICloudTransports() }
        }
    }

    /// 仅同步页使用。缺少文档身份令牌时仍不访问 CloudKit，
    /// 但无法据此判断是否登录。回调恒在主线程，不影响传输选路。
    static func probeAccountAvailability(completion: @escaping (CKAccountStatus, CKError.Code?) -> Void) {
        guard let token = FileManager.default.ubiquityIdentityToken else {
            DispatchQueue.main.async {
                guard FileManager.default.ubiquityIdentityToken == nil else { return }
                completion(.couldNotDetermine, nil)
            }
            return
        }
        CKContainer(identifier: containerIdentifier).accountStatus { status, error in
            DispatchQueue.main.async {
                guard token.isEqual(FileManager.default.ubiquityIdentityToken) else { return }
                completion(error == nil ? status : .couldNotDetermine, (error as? CKError)?.code)
            }
        }
    }

    // MARK: - 删除云端数据

    /// 删除云端数据失败原因：这台设备没开 iCloud（无 token／账号
    /// 不可用）时单独一类，界面说清没有可删的，不冒充网络失败。
    enum CloudDataDeleteError: Error {
        case iCloudUnavailable
        case checkpointCleanupRequired
        case iCloudAuthorityChanged
        case alreadyDeleting
    }

    /// The opaque identity captured by the user's selected delete scope.
    /// The token is only compared, never persisted or exposed.
    struct CloudDeleteAuthority {
        typealias Token = any NSCoding & NSCopying & NSObjectProtocol
        private let token: Token

        init(token: Token) { self.token = token }

        static func capture() -> Self? {
            FileManager.default.ubiquityIdentityToken.map { Self(token: $0) }
        }

        func matches(_ candidate: Token?) -> Bool {
            guard let candidate else { return false }
            return token.isEqual(candidate)
        }

        var isCurrent: Bool { matches(FileManager.default.ubiquityIdentityToken) }

        /// Cleanup only while the original receipt still owns this identity.
        /// The caller keeps the cloud lane closed until this settles.
        func clearCheckpointIfCurrent(
            currentToken: () -> Token? = { FileManager.default.ubiquityIdentityToken },
            clear: () -> Bool = { BearyCloudKitCheckpointStore.clear() }
        ) -> Bool {
            guard matches(currentToken()) else { return false }
            return clear() && matches(currentToken())
        }
    }

    /// 删区进行中标记：删除期间本路整路停用（isAvailable／探针／
    /// ensureEngine 三处把关），不许新轮次在删到一半时把 zone
    /// 重建推回。调用方删前先停引擎丢 transport（同步设置页做，
    /// 本文件在测试 target 里不直引用路由层）。
    private static let deletingLock = NSLock()
    private static var deletingCloudData = false

    static var isDeletingCloudData: Bool {
        deletingLock.withLock { deletingCloudData } || BearyICloudAccountGate.hasPendingCloudDeleteCheckpoint
    }

    /// 删除 iCloud 云端全部数据：删整个 BearySync zone（日记／
    /// 媒体／设置／墓碑都在区内，一并消失）。本机数据不动，同步
    /// 开关不动；成功后重置本机同步状态（检查点镜像＋token 清、
    /// 指纹门给重建许可、已删功能待删名清），下次同步当新容器。
    /// 区本就不存在算成功（已删干净）。失败抛错、状态不重置，
    /// 调用方给反馈可重试。
    static func deleteCloudData(authority: CloudDeleteAuthority) async throws {
        guard authority.isCurrent else {
            throw CloudDataDeleteError.iCloudAuthorityChanged
        }
        guard !BearyICloudAccountGate.hasPendingCloudDeleteCheckpoint else {
            throw CloudDataDeleteError.checkpointCleanupRequired
        }
        guard deletingLock.withLock({
            if deletingCloudData { return false }
            deletingCloudData = true
            return true
        }) else { throw CloudDataDeleteError.alreadyDeleting }
        defer { deletingLock.withLock { deletingCloudData = false } }
        // Recheck within the exclusive lane and after suspension.
        guard !BearyICloudAccountGate.hasPendingCloudDeleteCheckpoint else {
            throw CloudDataDeleteError.checkpointCleanupRequired
        }
        guard authority.isCurrent else { throw CloudDataDeleteError.iCloudAuthorityChanged }
        let container = CKContainer(identifier: containerIdentifier)
        guard (try? await container.accountStatus()) == .available else {
            throw CloudDataDeleteError.iCloudUnavailable
        }
        guard authority.isCurrent else {
            throw CloudDataDeleteError.iCloudAuthorityChanged
        }
        do {
            _ = try await container.privateCloudDatabase.deleteRecordZone(
                withID: BearyCloudKitRecord.zoneID())
        } catch {
            // 区已不存在即已删干净，不算失败；其余错误原样抛。
            guard isZoneMissing(error) else { throw error }
        }
        // The remote receipt is definitive. If the selected identity changed
        // meanwhile, record only the pending local cleanup: do not clean the
        // replacement account's checkpoint or grant a rebuild.
        let checkpointCleaned = BearyICloudAccountGate.noteCloudDataDeleted(allowRecreate: authority.isCurrent) {
            authority.clearCheckpointIfCurrent()
        }
        if authority.isCurrent {
            UserDefaults.standard.removeObject(forKey: legacyPurgeNamesKey)
        }
        BearyICloudSyncActivity.reset()
        guard checkpointCleaned else { throw CloudDataDeleteError.checkpointCleanupRequired }
        guard authority.isCurrent else {
            // The receipt was from the original account; never start another
            // deletion or automatically continue a local-delete choice.
            BearyICloudAccountGate.zoneRecreateApproved = false
            BearyICloudAccountGate.zoneKnown = true
            throw CloudDataDeleteError.iCloudAuthorityChanged
        }
    }

    /// Retry only the confirmed deletion's local checkpoint cleanup in the
    /// same exclusive lane as cloud deletion. Never issue another cloud call.
    static func retryCloudDeleteCheckpointCleanup() -> Bool {
        guard deletingLock.withLock({
            if deletingCloudData { return false }
            deletingCloudData = true
            return true
        }) else { return false }
        defer { deletingLock.withLock { deletingCloudData = false } }
        return BearyICloudAccountGate.finishPendingCloudDeleteCheckpoint()
    }

    // MARK: - BearySyncTransport

    let accountId: Int

    var transportKind: BearySyncTransportKind { .iCloud }
    private let transportLifetime = BearyTransportLifetime()
    var lifecycle: BearyTransportLifetime? { transportLifetime }
    var isLifecycleActive: Bool {
        transportLifetime.isActive && Self.isEnabled && !Self.isDeletingCloudData
            && !BearyICloudAccountGate.isPending
    }

    private func requireLifecycle() throws {
        guard isLifecycleActive else { throw Self.accountGateError() }
    }

    private func requireEngine(_ expected: CKSyncEngine) throws {
        try requireLifecycle()
        guard stateLock.withLock({ engine === expected }) else { throw Self.accountGateError() }
    }


    /// 路由层挂的回调：探针由不可用变可用时触发一次 kick。
    var onAvailabilityChanged: ((Bool) -> Void)?

    /// 路由层挂的回调：Apple ID 变更时触发，路由层据此丢弃本 transport
    /// 并让下一轮 kick 重建（beary 登出不触发——iCloud 不依赖 beary 登录）。
    var onAccountChange: (() -> Void)?

    var isAvailable: Bool {
        // 指纹门待确认时整路不可用：选路走 LAN／本地，不推不拉。
        isLifecycleActive && accountUsable && !BearyICloudAccountGate.isPending
            && !Self.isDeletingCloudData
    }

    init(accountId: Int) {
        self.accountId = accountId
    }

    // MARK: - 可用性探针（token 门控，CI 安全）

    private let stateLock = NSLock()
    private var _accountUsable = false

    private var accountUsable: Bool {
        get { stateLock.withLock { _accountUsable } }
        set { stateLock.withLock { _accountUsable = newValue } }
    }

    /// 探针节流：在途一支、20 秒内不重复探（选路每轮 kick 都可能
    /// 来问不可用原因，探针是三次 CloudKit 往返，不许连发）。
    private var probeInFlight = false
    private var lastProbeStartedAt: Date?

    /// 探针：无 iCloud 账号（ubiquityIdentityToken 为 nil）即不可用，
    /// 不调任何 CloudKit API；有 token 才依次问 accountStatus、
    /// 账号指纹（userRecordID）与 zone 是否还在（D22 指纹门）。
    /// 指纹对不上／zone 被删即停同步弹确认（notePending），探针
    /// 不把本路标可用。只在变不可用 -> 可用时回调一次
    /// onAvailabilityChanged。探针失败（离线等）标不可用，下一轮
    /// kick 经路由层重探（节流内跳过）。
    func refreshAvailability() {
        // 删区进行中不探：探到 zone 缺失会误记删区待确认弹窗。
        guard isLifecycleActive else { return }
        guard FileManager.default.ubiquityIdentityToken != nil else {
            accountUsable = false
            return
        }
        let shouldProbe = stateLock.withLock { () -> Bool in
            if probeInFlight { return false }
            if let last = lastProbeStartedAt,
               Date().timeIntervalSince(last) < 20 { return false }
            probeInFlight = true
            lastProbeStartedAt = Date()
            return true
        }
        guard shouldProbe else { return }
        Task { [weak self] in
            guard let self else { return }
            let usable = await self.probeAccountGate()
            guard self.isLifecycleActive else { return }
            let was = self.accountUsable
            self.stateLock.withLock { self.probeInFlight = false }
            self.accountUsable = usable
            if usable && !was {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.isLifecycleActive else { return }
                    self.onAvailabilityChanged?(true)
                }
            }
        }
    }

    /// 探针主体（D22）：账号可用、指纹对得上、zone 还在（或本机
    /// 无日记可直接建区）才算本路可用。检出换账号／删区时记
    /// 待确认并回 false——弹窗由 notePending 钩子触发。
    private func probeAccountGate() async -> Bool {
        guard isLifecycleActive else { return false }
        let container = CKContainer(identifier: Self.containerIdentifier)
        guard (try? await container.accountStatus()) == .available,
              let userRecordID = try? await container.userRecordID() else {
            return false
        }
        guard isLifecycleActive else { return false }
        let current = BearyICloudAccountGate.fingerprint(
            userRecordName: userRecordID.recordName)
        switch BearyICloudAccountGate.decision(
            stored: BearyICloudAccountGate.storedFingerprint, current: current) {
        case .changed:
            BearyICloudAccountGate.notePending(
                reason: .accountChanged, currentFingerprint: current)
            return false
        case .baseline:
            // 本机已有日记而从未记指纹（升级首跑／首次开启）：
            // 先确认当前账号再记基线，不默默把旧日记推入可能
            // 已换掉的账号；本机为空才静默记基线。
            if localHasEntries() {
                BearyICloudAccountGate.notePending(
                    reason: .firstSync, currentFingerprint: current)
                return false
            }
            BearyICloudAccountGate.recordBaseline(current)
        case .matched:
            break
        }
        do {
            _ = try await container.privateCloudDatabase.recordZone(
                for: BearyCloudKitRecord.zoneID())
            guard isLifecycleActive else { return false }
            BearyICloudAccountGate.noteZoneReady()
            return true
        } catch {
            guard isLifecycleActive, Self.isZoneMissingOnFetch(error) else { return false }
            if BearyICloudAccountGate.zoneMissingNeedsGate(
                localHasEntries: localHasEntries()) {
                BearyICloudAccountGate.notePending(
                    reason: .zoneDeleted, currentFingerprint: current)
                return false
            }
            // 本机无日记、当前账号无区：新装首同步，ensureEngine 建区。
            return true
        }
    }

    /// 本机是否有日记（指纹门判定用）：读失败按有处理——宁可
    /// 多弹一次确认，不把读不出的本机数据当空桶放行上传。
    private func localHasEntries() -> Bool {
        guard let entries = BearyEntrySyncStore.loadReadableEntries(
            accountId: accountId) else { return true }
        return !entries.isEmpty
    }

    /// zone 不存在类错误（被删／从未建）：与网络失败分开判，
    /// 只有这类才进指纹门的删区分支。
    private static func isZoneMissing(_ error: Error) -> Bool {
        guard let code = (error as? CKError)?.code else { return false }
        return code == .zoneNotFound || code == .userDeletedZone
    }

    /// 按 ID 读 zone 时区不存在的错误码与 fetch／send 不同，
    /// 可能报 unknownItem；只在 recordZone 读路径放宽认这一码，
    /// 其余路径 unknownItem 仍按普通失败走，不误判删区。
    private static func isZoneMissingOnFetch(_ error: Error) -> Bool {
        if isZoneMissing(error) { return true }
        return (error as? CKError)?.code == .unknownItem
    }

    /// 指纹门待确认错误：轮次按失败收尾、不删本地数据；弹窗已由
    /// notePending 触发，这里只负责把本轮挡下。分类 paused，
    /// 同步条文案说暂停等确认，不冒充断网、不记 outbox 退避。
    private static func accountGateError() -> APIError {
        .syncFailure(BearySyncFailure(kind: .paused))
    }

    /// 停掉引擎、清空镜像与待发集。Apple ID 变更与路由层丢弃时调用；
    /// beary 登出不调（iCloud 轮次不依赖 beary 登录，见路由层）。
    func stop() {
        // Permanent revocation is synchronous, before clearing the current
        // engine. All holders of this transport lose authorization.
        transportLifetime.revoke()
        resetEngine()
    }

    /// Same authorized transport may rebuild an expired change token.
    /// Unlike stop(), this is not a permission change.
    private func resetEngine() {
        let stopped = stateLock.withLock { () -> (CKSyncEngine?, Task<Void, Error>?) in
            let engine = self.engine
            let pull = self.pullTask
            self.engine = nil
            self.engineZoneReady = false
            self.mirror = [:]
            self.bookmarkMirror = [:]
            self.settingMirror = [:]
            self.draftMirror = [:]
            self.bookMirror = [:]
            self.assignmentMirror = [:]
            self.trashMirror = [:]
            self.purgeMirror = [:]
            self.attachmentMirror = [:]
            self.templateMirror = [:]
            self.profileAssetsMirror = nil
            self.withdrawnSaves.removeAll()
            self.songFlights.removeAll()
            self.songBatch.removeAll()
            self.songReceipts.removeAll()
            self.deferredCommentOwners.removeAll()
            self.pendingSaves = [:]
            self.pendingDeletes = []
            self.diaryBuilds = .init()
            self.pendingDraftAssetRepairs = [:]
            self.providedDraftSaves = [:]
            self.draftSendCycle = nil
            self.lastSendErrors = [:]
            self.lastSendOutboxPersisted = nil
            self.lastSendOutboxRetryAtMs = nil
            self.outboxRestoredForEngine = false
            self.didPullOnce = false
            self.assetScannedTags = [:]
            self.photoScanHintsLock.withLock { self.photoScanHints = PhotoScanHints() }
            self.photoRecoveryBudget = PhotoRecoveryBudget()
            self.profileAssetScannedTag = nil
            self.securedAssetTags = [:]
            self.pendingStateSerialization = nil
            self.lastCommittedStateData = nil
            self.checkpointFingerprint = nil
            self.checkpointMirrorData = [:]
            self.checkpointMirrorBroken = false
            self.mirrorComplete = false
            self.assetsSecured = false
            self.checkpointMirrorDirty = false
            self.checkpointStateDirty = false
            self.committedMirrorGeneration = nil
            self.pullTask = nil
            self.pullGeneration += 1
            return (engine, pull)
        }
        if !transportLifetime.isActive { stopped.1?.cancel() }
        if let engine = stopped.0 {
            // stop() 会在 CKSyncEngine delegate 回调里被调（账号变更／
            // 删区事件）；普通 Task 继承回调的串行执行器，
            // cancelOperations 仍算递归、触发 CloudKit 断言闪退
            // （151 真机日志）。detached 切断继承，取消在回调外跑。
            Task.detached { await engine.cancelOperations() }
        }
    }

    // MARK: - 媒体存储（内容寻址，持久目录）

    /// 内容哈希判定：64 位十六进制即 iCloud 内容寻址 key；服务端 key
    /// （beary/... 路径）一律不是。
    static func isContentHash(_ key: String) -> Bool {
        guard key.count == 64 else { return false }
        return key.allSatisfy { $0.isHexDigit }
    }

    /// 媒体字节的持久目录：Application Support/icloud-media。
    /// 本地唯一媒体字节（发布后草稿原文件即删、条目只剩哈希引用）
    /// 绝不能只躺在 Caches——系统随时回收、设置页清缓存也会清，
    /// 清掉即原图真丢（本地优先 P0-1）。旧版 Caches/icloud-media
    /// 与保全区 media-rescue 的存量由 migrateLegacyMedia 校验后
    /// 迁入本目录，迁完才清旧文件；迁移失败的旧文件双读兜底。
    static func mediaCacheDirectory() -> URL {
        let base = BearyPaths.appSupport
            ?? BearyPaths.temporary
        let dir = base.appendingPathComponent(mediaCacheFolder, isDirectory: true)
        try? FileManager.ensureDirectory(at: dir)
        return dir
    }

    /// 旧版媒体目录（Caches/icloud-media）：只读迁移源，不再写入。
    static func legacyMediaCacheDirectory() -> URL {
        let base = BearyPaths.caches
            ?? BearyPaths.temporary
        return base.appendingPathComponent(mediaCacheFolder, isDirectory: true)
    }

    /// 旧版局域网媒体目录（Caches/lan-media）：组装完成的哈希文件
    /// 同样是本地唯一字节，迁移源之一；会话分片目录不动。
    static func legacyLANMediaDirectory() -> URL {
        let base = BearyPaths.caches
            ?? BearyPaths.temporary
        return base.appendingPathComponent("lan-media", isDirectory: true)
    }

    /// 孤儿字节保全区（142 旧图找回）：旧版迁移扫把 Caches 哈希
    /// 文件复制到这里防回收。现为迁移源之一，校验迁入持久目录
    /// 后清掉保全副本；迁移失败时仍双读兜底。
    static func mediaRescueDirectory() -> URL {
        let base = BearyPaths.appSupport
            ?? BearyPaths.temporary
        let dir = base.appendingPathComponent("media-rescue", isDirectory: true)
        try? FileManager.ensureDirectory(at: dir)
        return dir
    }

    /// 媒体文件落盘互斥：只串行最后的替换／删旧／整清，复制与
    /// 哈希校验都在锁外做——大视频的整文件哈希若占着锁，发布
    /// 上传会在锁后排队到超时（2026-12-14 main CI 实证）。
    /// 读路径不取锁。
    private static let mediaFileLock = NSLock()

    /// 注销整清代次：整清在锁内递增。迁移／装入在锁外复制校验
    /// 前记下代次、锁内提交前复核，代次变了即放弃提交，防迁移
    /// 把已清目录的字节又拷回来。须持 mediaFileLock 读写。
    private static var mediaPurgeGeneration = 0

    private static func currentMediaPurgeGeneration() -> Int {
        mediaFileLock.withLock { mediaPurgeGeneration }
    }

    /// 锁内把已校验的临时文件换到目标位（目标存在走原子替换，
    /// 读路径不见缺文件窗口）。调用方须持 mediaFileLock。
    private static func replaceMediaFile(at dest: URL, with temp: URL) throws {
        try FileManager.replaceItemOrMove(at: temp, to: dest)
    }

    private static func mediaFileSize(of url: URL) -> Int64? {
        FileManager.default.fileSize(at: url)
    }

    /// 流式 SHA-256（大视频不进内存）；读失败回 nil。
    private static func mediaFileHash(of url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        do {
            while let chunk = try handle.read(upToCount: 1 * 1024 * 1024), !chunk.isEmpty {
                hasher.update(data: chunk)
            }
        } catch {
            return nil
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// 文件字节与期望哈希是否一致（大小先行、再流式哈希）。
    /// 哈希即文件名，校验通过才允许删旧副本／草稿原文件。
    static func verifyMediaFile(at url: URL, expectedHash: String, expectedSize: Int64? = nil) -> Bool {
        guard isContentHash(expectedHash),
              let size = mediaFileSize(of: url),
              expectedSize == nil || size == expectedSize else { return false }
        return mediaFileHash(of: url) == expectedHash.lowercased()
    }

    /// 锁外准备装入：目标已校验通过回 .alreadyGood；否则源文件
    /// 校验后复制到同目录临时文件再校验，回 .temp 待锁内提交。
    /// 任一步失败回 nil，目标不留坏文件、源文件不动。
    private enum MediaInstallPreparation {
        case alreadyGood
        case temp(URL)
    }

    private static func prepareMediaInstall(
        from source: URL, hash: String, to destination: URL? = nil,
        destinationAlreadyChecked: Bool = false
    ) -> MediaInstallPreparation? {
        let destDir = destination ?? mediaCacheDirectory()
        try? FileManager.ensureDirectory(at: destDir)
        let dest = destDir.appendingPathComponent(hash)
        if !destinationAlreadyChecked, verifyMediaFile(at: dest, expectedHash: hash) { return .alreadyGood }
        guard let sourceSize = mediaFileSize(of: source),
              verifyMediaFile(at: source, expectedHash: hash, expectedSize: sourceSize) else {
            return nil
        }
        let temp = destDir.appendingPathComponent(UUID().uuidString + ".tmp")
        do {
            try FileManager.default.copyItem(at: source, to: temp)
        } catch {
            try? FileManager.default.removeItem(at: temp)
            return nil
        }
        guard verifyMediaFile(at: temp, expectedHash: hash, expectedSize: sourceSize) else {
            try? FileManager.default.removeItem(at: temp)
            return nil
        }
        return .temp(temp)
    }

    /// 锁内提交准备好的装入：整清代次变了放弃（临时文件清掉、
    /// 源文件保留，下次启动再迁）；提交只做替换，不再哈希。
    /// 调用方须持 mediaFileLock。
    private static func commitMediaInstall(
        _ preparation: MediaInstallPreparation, hash: String,
        to destination: URL? = nil, generation: Int
    ) -> Bool {
        guard generation == mediaPurgeGeneration else {
            if case .temp(let temp) = preparation {
                try? FileManager.default.removeItem(at: temp)
            }
            return false
        }
        switch preparation {
        case .alreadyGood:
            return true
        case .temp(let temp):
            let dest = (destination ?? mediaCacheDirectory()).appendingPathComponent(hash)
            do {
                try replaceMediaFile(at: dest, with: temp)
                return true
            } catch {
                try? FileManager.default.removeItem(at: temp)
                return false
            }
        }
    }

    /// 单个旧文件迁入持久目录：持久副本校验通过后才删旧文件；
    /// 源文件哈希对不上（已损坏）或任一步失败都保留旧文件双读。
    /// 返回 true = 持久副本已就绪（旧文件已清或本就不存在）。
    @discardableResult
    static func migrateLegacyMediaFile(at source: URL, to destination: URL? = nil,
                                       shouldContinue: () -> Bool = { true }) -> Bool {
        guard shouldContinue() else { return false }
        let hash = source.lastPathComponent
        guard isContentHash(hash) else { return false }
        let dest = (destination ?? mediaCacheDirectory()).appendingPathComponent(hash)
        if source.path == dest.path { return verifyMediaFile(at: dest, expectedHash: hash) }
        guard FileManager.default.fileExists(atPath: source.path) else {
            return verifyMediaFile(at: dest, expectedHash: hash)
        }
        let generation = currentMediaPurgeGeneration()
        guard let sourceStamp = recoveryDestinationStamp(at: source),
              let destStamp = recoveryDestinationStamp(at: dest),
              verifyMediaFile(at: source, expectedHash: hash) else { return false }
        guard shouldContinue(), let preparation = prepareMediaInstall(from: source, hash: hash, to: destination) else { return false }
        let rescueDir = destination?.appendingPathComponent("rescue", isDirectory: true) ?? mediaRescueDirectory()
        let rescue = rescueDir.appendingPathComponent(hash)
        // Use the recovery-preservation primitive for this older migration
        // path too; it may run before the CloudKit photo recovery scan.
        if case .temp = preparation {
            guard shouldContinue() else {
                if case .temp(let temp) = preparation { try? FileManager.default.removeItem(at: temp) }
                return false
            }
            do { try FileManager.ensureDirectory(at: rescueDir) }
            catch {
                if case .temp(let temp) = preparation { try? FileManager.default.removeItem(at: temp) }
                return false
            }
        }
        let migrated = mediaFileLock.withLock { () -> Bool in
            guard shouldContinue(), generation == mediaPurgeGeneration,
                  recoveryDestinationStamp(at: dest) == destStamp else { return false }
            if case .temp = preparation,
               !preserveRecoveryDestination(at: dest, rescue: rescue) { return false }
            guard shouldContinue(), commitMediaInstall(preparation, hash: hash, to: destination, generation: generation) else { return false }
            // Delete only the same old, hash-verified inode; if it changed
            // during staging, keep it even though the persistent image is good.
            if shouldContinue(), recoveryDestinationStamp(at: source) == sourceStamp {
                try? FileManager.default.removeItem(at: source)
            }
            return true
        }
        if !migrated, case .temp(let temp) = preparation { try? FileManager.default.removeItem(at: temp) }
        return migrated
    }

    /// 存量迁移：旧 Caches 两目录＋保全区的哈希文件逐个校验迁入
    /// 持久目录，迁好才清旧；失败的留原地双读、下次启动重试。
    /// 非哈希文件名（临时文件、LAN 会话目录）不动。同步执行，
    /// 调用方须在后台队列调。返回 (迁好数, 保留旧文件数)。
    @discardableResult
    static func migrateLegacyMedia(
        from sources: [URL]? = nil, to destination: URL? = nil,
        shouldContinue: () -> Bool = { true }
    ) -> (migrated: Int, kept: Int) {
        let sourceDirs = sources ?? [
            legacyMediaCacheDirectory(), legacyLANMediaDirectory(), mediaRescueDirectory(),
        ]
        var migrated = 0
        var kept = 0
        // 崩溃残留的落盘临时文件顺手清（只清一天前的，在途写入
        // 的临时文件 mtime 随写更新，不会被误删）。
        if destination == nil {
            let mediaDir = mediaCacheDirectory()
            let cutoff = Date().addingTimeInterval(-24 * 3600)
            for name in FileManager.default.fileNames(in: mediaDir)
            where name.hasSuffix(".tmp") {
                guard shouldContinue() else { return (migrated, kept) }
                let temp = mediaDir.appendingPathComponent(name)
                if let modified = FileManager.default.modificationDate(at: temp),
                   modified < cutoff {
                    try? FileManager.default.removeItem(at: temp)
                }
            }
        }
        for dir in sourceDirs {
            guard shouldContinue() else { return (migrated, kept) }
            let names = FileManager.default.fileNames(in: dir)
            for name in names where isContentHash(name) {
                guard shouldContinue() else { return (migrated, kept) }
                let source = dir.appendingPathComponent(name)
                var isDirectory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: source.path, isDirectory: &isDirectory),
                      !isDirectory.boolValue else { continue }
                guard shouldContinue() else { return (migrated, kept) }
                let ok = migrateLegacyMediaFile(at: source, to: destination, shouldContinue: shouldContinue)
                if ok { migrated += 1 } else { kept += 1 }
            }
        }
        return (migrated, kept)
    }

    /// 启动时后台迁存量（不分登录／游客，游客本地桶字节同覆盖）：
    /// 每进程一次，失败的旧文件双读兜底、下次启动再迁。
    private static var legacyMigrationStarted = false

    static func migrateLegacyMediaInBackground() {
        let shouldRun = mediaFileLock.withLock { () -> Bool in
            if legacyMigrationStarted { return false }
            legacyMigrationStarted = true
            return true
        }
        guard shouldRun else { return }
        DispatchQueue.global(qos: .utility).async {
            let result = migrateLegacyMedia()
            if result.migrated > 0 || result.kept > 0 {
                BearyLog.debug(
                    tag: "BearyCloudKitSync",
                    "legacy media migration migrated=%d kept=%d",
                    result.migrated, result.kept)
            }
        }
    }

    /// 哈希引用是否已有校验通过的持久副本；只有旧目录副本时
    /// 同步迁入再判。发布删草稿原文件前、条目落盘前用本判定
    /// 把关：false 即整单失败保留草稿，绝不先删原文件。
    static func ensurePersistentMedia(forKey key: String) -> Bool {
        guard isContentHash(key) else { return false }
        let dest = mediaCacheDirectory().appendingPathComponent(key)
        if verifyMediaFile(at: dest, expectedHash: key) { return true }
        for dir in [legacyMediaCacheDirectory(), legacyLANMediaDirectory(), mediaRescueDirectory()] {
            let source = dir.appendingPathComponent(key)
            if FileManager.default.fileExists(atPath: source.path),
               migrateLegacyMediaFile(at: source) {
                return true
            }
        }
        return verifyMediaFile(at: dest, expectedHash: key)
    }

    /// 外部文件（iCloud asset／LAN 组装）校验装入持久目录：
    /// 期望哈希对不上不装、源文件不动。返回是否已就绪。
    @discardableResult
    static func installDAVMedia(from source:URL,hash:String,admit:(_ commit:() -> Bool) -> Bool) -> Bool {
        guard isContentHash(hash),BearyPaths.appSupport != nil,
              verifyMediaFile(at:source,expectedHash:hash) else { return false }
        let generation = currentMediaPurgeGeneration(),dest = mediaCacheDirectory().appendingPathComponent(hash)
        let existing = verifyMediaFile(at:dest,expectedHash:hash)
        let committed = admit {
            mediaFileLock.withLock {
                guard generation == mediaPurgeGeneration else { return false }
                if existing { return true }
                // APFS clone is exclusive; no independent cleartext copy temp.
                return source.path.withCString { src in dest.path.withCString { dst in
                    clonefile(src,dst,UInt32(CLONE_NOFOLLOW)) == 0
                } }
            }
        }
        return committed && verifyMediaFile(at:dest,expectedHash:hash) && DAVRestoreJournal.syncFile(dest)
    }

    static func installMediaFile(from source: URL, expectedHash: String) -> Bool {
        guard isContentHash(expectedHash) else { return false }
        let generation = currentMediaPurgeGeneration()
        guard let preparation = prepareMediaInstall(from: source, hash: expectedHash) else {
            return false
        }
        return mediaFileLock.withLock {
            commitMediaInstall(preparation, hash: expectedHash, generation: generation)
        }
    }

    /// 内容 key 对应的本地媒体文件（不存在即 nil；只认内容哈希）。
    /// 持久目录优先；只有旧目录／保全区副本时先回旧 URL 双读、
    /// 后台迁入持久目录（读路径不阻塞做大文件复制校验）；
    /// 最后回落小资产持久目录（头像等 profile-assets 字节）。
    static func localMediaFileURL(forKey key: String) -> URL? {
        guard isContentHash(key) else { return nil }
        let url = mediaCacheDirectory().appendingPathComponent(key)
        if FileManager.default.fileExists(atPath: url.path) {
            for dir in [legacyMediaCacheDirectory(), legacyLANMediaDirectory(), mediaRescueDirectory()] {
                let legacy = dir.appendingPathComponent(key)
                if FileManager.default.fileExists(atPath: legacy.path) {
                    scheduleLegacyMediaMigration(at: legacy)
                    break
                }
            }
            return url
        }
        for dir in [legacyMediaCacheDirectory(), legacyLANMediaDirectory(), mediaRescueDirectory()] {
            let legacy = dir.appendingPathComponent(key)
            if FileManager.default.fileExists(atPath: legacy.path) {
                scheduleLegacyMediaMigration(at: legacy)
                return legacy
            }
        }
        return BearyProfileAssetsStore.persistentFileURL(forHash: key)
    }

    private static let migrationAttemptLock = NSLock()
    private static let migrationAttemptTimes = NSCache<NSString, NSDate>()
    private static func scheduleLegacyMediaMigration(at source: URL) {
        let attemptKey = source.path as NSString
        let shouldSchedule = migrationAttemptLock.withLock { () -> Bool in
            migrationAttemptTimes.countLimit = 512
            if let recent = migrationAttemptTimes.object(forKey: attemptKey),
               Date().timeIntervalSince(recent as Date) < 60 { return false }
            migrationAttemptTimes.setObject(Date() as NSDate, forKey: attemptKey)
            return true
        }
        guard shouldSchedule else { return }
        DispatchQueue.global(qos: .utility).async {
            _ = migrateLegacyMediaFile(at: source)
        }
    }

    private final class PhotoReadyStamp {
        let token = UUID()
        let mediaGeneration: Int
        let authEpoch: Int
        let iCloudEpoch: Int
        init(mediaGeneration: Int, authEpoch: Int, iCloudEpoch: Int) {
            self.mediaGeneration = mediaGeneration
            self.authEpoch = authEpoch
            self.iCloudEpoch = iCloudEpoch
        }
    }
    private static let photoReadyStamps = NSCache<NSString, PhotoReadyStamp>()

    private static func recordPhotoReady(key: String, generation: Int, authEpoch: Int, iCloudEpoch: Int) {
        photoReadyStamps.countLimit = 1024
        photoReadyStamps.setObject(PhotoReadyStamp(mediaGeneration: generation,
            authEpoch: authEpoch, iCloudEpoch: iCloudEpoch), forKey: key as NSString)
    }

    /// Only consumed by existing sync-complete UI refresh; not an access
    /// grant, fetch trigger or a guarantee that this slot still owns the hash.
    static func isRecoveredPhotoReady(key: String) -> Bool {
        recoveredMediaInstallToken(key: key) != nil
    }

    /// An exact verified installation event, not a new scan or permission.
    static func recoveredMediaInstallToken(key: String) -> UUID? {
        guard let stamp = photoReadyStamps.object(forKey: key as NSString), mediaFileLock.try() else { return nil }
        let generation = mediaPurgeGeneration
        mediaFileLock.unlock()
        guard stamp.mediaGeneration == generation && stamp.authEpoch == BearyAPI.shared.authEpoch
            && stamp.iCloudEpoch == BearySyncRouter.iCloudEpoch else { return nil }
        return stamp.token
    }

    /// No new sync trigger. Feed a missed hash only to already existing
    /// transports; a fresh transport scans records without any saved tags.
    static func notePhotoCacheMiss(key: String) {
        guard isContentHash(key) else { return }
        BearySyncRouter.notePhotoCacheMiss(key: key)
    }

    /// Candidate order is not a readiness proof. An old encrypted or
    /// damaged persistent file must not hide a good legacy/rescue copy.
    static func localMediaCandidates(forKey key: String, createDirectories: Bool = true) -> [URL] {
        guard isContentHash(key) else { return [] }
        if !createDirectories {
            return readOnlyMediaCandidates(forKey: key, support: BearyPaths.appSupport ?? BearyPaths.temporary,
                                           caches: BearyPaths.caches ?? BearyPaths.temporary)
        }
        var urls = [mediaCacheDirectory(), legacyMediaCacheDirectory(),
                    legacyLANMediaDirectory(), mediaRescueDirectory()]
            .map { $0.appendingPathComponent(key) }
        if let asset = BearyProfileAssetsStore.persistentFileURL(forHash: key) {
            urls.append(asset)
        }
        return urls
    }

    // Path construction only, including missing directories. No registry or
    // filesystem setup. The roots are explicit for isolated native tests.
    static func readOnlyMediaCandidates(forKey key: String, support: URL, caches: URL) -> [URL] {
        guard isContentHash(key) else { return [] }
        return [support.appendingPathComponent(mediaCacheFolder, isDirectory: true),
                caches.appendingPathComponent(mediaCacheFolder, isDirectory: true),
                caches.appendingPathComponent("lan-media", isDirectory: true),
                support.appendingPathComponent("media-rescue", isDirectory: true),
                support.appendingPathComponent("profile-assets", isDirectory: true)]
            .map { $0.appendingPathComponent(key) }
    }

    // Private report identity is the original raw lowercase ASCII SHA-256
    // key, never a parsed URL, a suffixed thumbnail, or a legacy alias.
    static func isCanonicalPrivateMediaHash(_ key: String) -> Bool {
        key.utf8.count == 64 && key.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    // An injectable path-only resolver keeps the real verification routine
    // testable on synthetic roots. Neither path accepts a URL as identity.
    static func readCanonicalPrivateMedia(rawHash: String, candidates: () -> [URL], admit: () -> Bool) -> Data? {
        guard isCanonicalPrivateMediaHash(rawHash), admit() else { return nil }
        let paths = candidates()
        guard admit() else { return nil }
        return firstVerifiedMediaData(candidates: paths, expectedHash: rawHash, admit: admit)
    }

    static func privateVerifiedLocalMediaData(rawHash: String, admit: () -> Bool) -> Data? {
        guard admit(), isCanonicalPrivateMediaHash(rawHash) else { return nil }
        let generation = currentMediaPurgeGeneration()
        let bytes = readCanonicalPrivateMedia(rawHash: rawHash, candidates: {
            localMediaCandidates(forKey: rawHash, createDirectories: false)
        }, admit: admit)
        return admit() && generation == currentMediaPurgeGeneration() ? bytes : nil
    }

    /// Read-only, background verification; never quarantine or remove a
    /// candidate whose bytes cannot yet be recovered. Testable with isolated
    /// directories, rather than the diary media store.
    static func firstVerifiedMediaData(candidates: [URL], expectedHash: String,
                                       admit: () -> Bool = { true }) -> Data? {
        guard isContentHash(expectedHash) else { return nil }
        for candidate in candidates {
            guard admit() else { return nil }
            if let data = try? Data(contentsOf: candidate), admit(),
               BearyCrypto.sha256Hex(data) == expectedHash.lowercased() {
                return admit() ? data : nil
            }
        }
        return nil
    }

    static func verifiedLocalMediaData(forImageURL url: URL) -> Data? {
        guard let key = contentHashKey(forImageURL: url) else { return nil }
        let generation = currentMediaPurgeGeneration()
        let data = firstVerifiedMediaData(candidates: localMediaCandidates(forKey: key), expectedHash: key)
        return generation == currentMediaPurgeGeneration() ? data : nil
    }

    private enum RecoveryDestinationStamp: Equatable {
        case absent
        case file(device: UInt64, inode: UInt64, bytes: Int64, modified: Date)
    }

    private static func recoveryDestinationStamp(at url: URL) -> RecoveryDestinationStamp? {
        do {
            let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
            guard attrs[.type] as? FileAttributeType == .typeRegular,
                  let device = attrs[.systemNumber] as? NSNumber,
                  let inode = attrs[.systemFileNumber] as? NSNumber,
                  let size = attrs[.size] as? NSNumber,
                  let modified = attrs[.modificationDate] as? Date else { return nil }
            return .file(device: device.uint64Value, inode: inode.uint64Value,
                         bytes: size.int64Value, modified: modified)
        } catch let error as NSError {
            guard error.domain == NSCocoaErrorDomain,
                  error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError else { return nil }
            return .absent
        }
    }

    /// Existing recovery-rescue namespace is already covered by the same
    /// hash's purge. A same-volume hard link preserves the exact old inode
    /// before replacing it, without copying large bytes while holding locks.
    /// If this slot contains a different historical file, retain both by
    /// refusing the replacement rather than deleting or inventing an orphan.
    private static func preserveRecoveryDestination(at target: URL, rescue: URL) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: target.path) else { return true }
        guard target != rescue else { return false }
        func sameInode() -> Bool {
            guard let a = try? fm.attributesOfItem(atPath: target.path),
                  let b = try? fm.attributesOfItem(atPath: rescue.path),
                  let ai = a[.systemFileNumber] as? NSNumber,
                  let bi = b[.systemFileNumber] as? NSNumber,
                  let av = a[.systemNumber] as? NSNumber,
                  let bv = b[.systemNumber] as? NSNumber else { return false }
            return ai == bi && av == bv
        }
        if fm.fileExists(atPath: rescue.path) { return sameInode() }
        do { try fm.linkItem(at: target, to: rescue) }
        catch { return false }
        return sameInode()
    }

    /// Use the existing authenticated legacy container path only when a
    /// real CloudKit record supplies its exact logical path and plain hash.
    /// Both local and remote sources are retained on failure. The caller's
    /// media generation is captured before decryption, not after it.
    static func recoverMediaAsset(key: String, logicalPath: String,
                                  remoteURL: URL?, generation: Int? = nil, authEpoch: Int? = nil,
                                  candidates suppliedCandidates: [URL]? = nil, destination: URL? = nil,
                                  rescueDirectory suppliedRescueDirectory: URL? = nil,
                                  authorized: () -> Bool,
                                  commitAuthorized: (_ commit: () -> Bool) -> Bool = { $0() },
                                  onInstalled: () -> Void = {}) -> Bool {
        let generation = generation ?? currentMediaPurgeGeneration()
        let authEpoch = authEpoch ?? BearyAPI.shared.authEpoch
        guard isContentHash(key), authorized(), authEpoch == BearyAPI.shared.authEpoch,
              generation == currentMediaPurgeGeneration() else { return false }
        let candidates = suppliedCandidates ?? localMediaCandidates(forKey: key)
        let persistent = (destination ?? mediaCacheDirectory()).appendingPathComponent(key)
        // Test calls with an isolated destination also get an isolated rescue
        // directory; production uses the existing media-rescue namespace.
        let rescueDir = suppliedRescueDirectory ?? destination?.appendingPathComponent("rescue", isDirectory: true)
            ?? mediaRescueDirectory()
        let rescue = rescueDir.appendingPathComponent(key)
        guard let destinationStamp = recoveryDestinationStamp(at: persistent) else { return false }
        if verifyMediaFile(at: persistent, expectedHash: key) {
            guard authorized() else { return false }
            let accepted = mediaFileLock.withLock {
                guard generation == mediaPurgeGeneration, authEpoch == BearyAPI.shared.authEpoch else { return false }
                return commitAuthorized {
                    recoveryDestinationStamp(at: persistent) == destinationStamp
                }
            }
            return accepted
        }
        func installVerifiedSource(_ source: URL) -> Bool {
            guard let preparation = prepareMediaInstall(from: source, hash: key, to: destination,
                    destinationAlreadyChecked: true) else { return false }
            do { try FileManager.ensureDirectory(at: rescueDir) }
            catch {
                if case .temp(let temp) = preparation { try? FileManager.default.removeItem(at: temp) }
                return false
            }
            guard authorized() else {
                if case .temp(let temp) = preparation { try? FileManager.default.removeItem(at: temp) }
                return false
            }
            let installed = mediaFileLock.withLock { () -> Bool in
                guard authEpoch == BearyAPI.shared.authEpoch else {
                    if case .temp(let temp) = preparation { try? FileManager.default.removeItem(at: temp) }
                    return false
                }
                guard generation == mediaPurgeGeneration else { return false }
                return commitAuthorized {
                    // Do not replace a destination that another correct
                    // writer changed while the large SHA/copy was in flight.
                    guard recoveryDestinationStamp(at: persistent) == destinationStamp else { return false }
                    if case .temp = preparation,
                       !preserveRecoveryDestination(at: persistent, rescue: rescue) { return false }
                    return commitMediaInstall(preparation, hash: key, to: destination, generation: generation)
                }
            }
            if !installed, case .temp(let temp) = preparation { try? FileManager.default.removeItem(at: temp) }
            if installed, case .temp = preparation { onInstalled() }
            return installed
        }
        let sources = candidates + (remoteURL.map { [$0] } ?? [])
        var encryptedSources: [URL] = []
        for source in sources where FileManager.default.fileExists(atPath: source.path) {
            guard authorized(), authEpoch == BearyAPI.shared.authEpoch,
                  generation == currentMediaPurgeGeneration() else { return false }
            if BearySyncEncryption.isEncryptedFile(at: source) {
                encryptedSources.append(source)
            } else if installVerifiedSource(source) {
                // A validated cache/rescue copy now lives persistently too;
                // retain the original rather than delete during recovery.
                return true
            }
        }
        for source in encryptedSources {
            guard authorized(), authEpoch == BearyAPI.shared.authEpoch,
                  generation == currentMediaPurgeGeneration() else { return false }
            let plain = BearyPaths.temporary.appendingPathComponent("beary-enc-" + UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: plain) }
            guard (try? BearySyncEncryption.decryptFileIfEncrypted(at: source, to: plain,
                        logicalPath: logicalPath)) != nil else { continue }
            if installVerifiedSource(plain) { return true }
        }
        return false
    }

    static func localMediaData(forKey key: String) -> Data? {
        guard let url = localMediaFileURL(forKey: key) else { return nil }
        if let data = try? Data(contentsOf: url) { return data }
        // 旧目录 URL 与后台迁移删旧竞态：读失败重解析一次，
        // 此时持久副本已就绪，改读持久目录不假报缺字节。
        guard let retryURL = localMediaFileURL(forKey: key), retryURL != url else { return nil }
        return try? Data(contentsOf: retryURL)
    }

    /// 图片 URL 里的内容哈希 key：teddyhn.com/beary/api/images/<64-hex>
    /// （缩略图 key 带 _t 后缀，先剥掉）；非本站 URL、非内容哈希一律 nil。
    /// 媒体迁移片6：内容哈希即本地引用，读图只认本机字节——加载器凭
    /// 本判定区分「未同步」与历史服务端 key，后者才允许走网络取回。
    static func contentHashKey(forImageURL url: URL) -> String? {
        guard let host = url.host?.lowercased(),
              host == "teddyhn.com" || host.hasSuffix(".teddyhn.com") else { return nil }
        let parts = url.pathComponents
        guard parts.count >= 5, parts[1] == "beary", parts[2] == "api", parts[3] == "images" else { return nil }
        var key = parts[4]
        if key.hasSuffix("_t") { key = String(key.dropLast(2)) }
        return isContentHash(key) ? key : nil
    }

    /// 图片加载器的本地缓存命中：内容哈希 URL 只查本机媒体缓存。
    static func localMediaData(forImageURL url: URL) -> Data? {
        guard let key = contentHashKey(forImageURL: url) else { return nil }
        return localMediaData(forKey: key)
    }

    // Created before the first fetch. Never acquire mediaFileLock from current()
    // or install(): the final cache rename already holds that lock.
    struct HistoricalMediaScope {
        let accountId: Int
        let ticket: BearyLocalClearDurableState.LocalMutationTicket
        private let authorized: () -> Bool
        fileprivate let purge: Int
        private let retirement: UInt64

        init(accountId: Int, ticket: BearyLocalClearDurableState.LocalMutationTicket,
             retirement: UInt64 = BearyEntrySyncStore.RowSnapshot.exportRetirement,
             authorized: @escaping () -> Bool) {
            self.retirement = retirement
            self.accountId = accountId
            self.ticket = ticket
            self.authorized = authorized
            purge = BearyCloudKitSync.currentMediaPurgeGeneration()
        }

        func current() -> Bool {
            accountId > 0 && BearyLocalClearDurableState.acceptsLocalMutation(ticket) &&
                BearyEntrySyncStore.RowSnapshot.exportRetirement == retirement && authorized()
        }

        func fetch<T>(_ load: () -> T?, discard: (T) -> Void = { _ in }) -> T? {
            guard current(), let value = load() else { return nil }
            guard current() else { discard(value); return nil }
            return value
        }

        func install(staged: URL, destination: URL) -> Bool {
            BearyLocalClearDurableState.withLocalMutation(ticket) {
                guard current() else { return false }
                do { try FileManager.ensureDirectory(at: destination.deletingLastPathComponent()) }
                catch { return false }
                guard current() else { return false }
                return BearyPeoplePublicationFence.shared.installHistoricalMedia(
                    staged: staged, destination: destination, expectedRetirement: retirement)
            } == true
        }
    }

    /// 字节写入持久媒体目录（已存在且校验通过即去重），返回内容
    /// 哈希 key。写后回读校验大小＋哈希；失败删掉目标坏文件，
    /// 调用方凭 localMediaFileURL／ensurePersistentMedia 存在性
    /// 判定把关、保留草稿原文件，不假成功。
    @discardableResult
    static func cacheMediaData(_ data: Data,
                               editorClearTicket: BearyLocalClearDurableState.LocalMutationTicket? = nil,
                               historical: HistoricalMediaScope? = nil) -> String {
        let editorClearTicket = historical?.ticket ?? editorClearTicket
        let generation = historical?.purge ?? currentMediaPurgeGeneration()
        let hash = BearyCrypto.sha256Hex(data)
        let scoped = editorClearTicket != nil
        if scoped, !BearyLocalClearDurableState.acceptsLocalMutation(editorClearTicket) { return hash }
        let url = scoped ? localMediaCandidates(forKey: hash, createDirectories: false)[0]
            : mediaCacheDirectory().appendingPathComponent(hash)
        if verifyMediaFile(at: url, expectedHash: hash, expectedSize: Int64(data.count)) {
            return hash
        }
        // 写临时文件＋回读校验在锁外，锁内只替换：同哈希并发写
        // 字节相同，串行替换不丢；注销整清与替换同锁，不交错。
        let staging = scoped ? BearyPaths.temporary : url.deletingLastPathComponent()
        let temp = staging.appendingPathComponent(UUID().uuidString + ".tmp")
        do {
            try data.writeAtomically(to: temp)
        } catch {
            try? FileManager.default.removeItem(at: temp)
            return hash
        }
        guard verifyMediaFile(at: temp, expectedHash: hash, expectedSize: Int64(data.count)) else {
            try? FileManager.default.removeItem(at: temp)
            return hash
        }
        mediaFileLock.withLock {
            // 整清跨过本次写入即放弃提交，不把已清字节写回来；
            // 调用方 ensurePersistentMedia 校验不过、保留草稿。
            if generation == mediaPurgeGeneration {
                let install: () -> Void = {
                    try? FileManager.ensureDirectory(at: url.deletingLastPathComponent())
                    try? replaceMediaFile(at: url, with: temp)
                }
                if let historical { _ = historical.install(staged: temp, destination: url) }
                else if scoped { _ = BearyLocalClearDurableState.withLocalMutation(editorClearTicket, install) }
                else { install() }
            }
            try? FileManager.default.removeItem(at: temp)
        }
        return hash
    }

    /// 文件流式进持久媒体目录：边读边算 SHA-256、边写临时文件，
    /// 哈希出来后按哈希落盘；目标已存在先校验大小＋哈希，好文件
    /// 去重、坏文件用临时文件替换；落盘后复验大小。整文件永不
    /// 进内存。取消／校验失败即删临时文件并抛错，调用方保留
    /// 草稿原文件。
    static func cacheMediaFile(
        at url: URL,
        totalBytes: Int64,
        progress: ((Int64, Int64) -> Void)?,
        isCancelled: () -> Bool,
        editorClearTicket: BearyLocalClearDurableState.LocalMutationTicket? = nil,
        expectedEditorHash: String? = nil,
        historical: HistoricalMediaScope? = nil
    ) throws -> String {
        let editorClearTicket = historical?.ticket ?? editorClearTicket
        let generation = historical?.purge ?? currentMediaPurgeGeneration()
        let scoped = editorClearTicket != nil
        if scoped, !BearyLocalClearDurableState.acceptsLocalMutation(editorClearTicket) { throw APIError.cancelled }
        var recoveryTargetStamp: RecoveryDestinationStamp?
        if let expectedEditorHash {
            guard scoped, let dest = localMediaCandidates(forKey: expectedEditorHash, createDirectories: false).first,
                  let stamp = recoveryDestinationStamp(at: dest) else { throw APIError.cancelled }
            recoveryTargetStamp = stamp
        }
        let staging = scoped ? BearyPaths.temporary : mediaCacheDirectory()
        let tempURL = staging.appendingPathComponent(UUID().uuidString + ".tmp")
        defer { try? FileManager.default.removeItem(at: tempURL) }
        FileManager.default.createFile(atPath: tempURL.path, contents: nil)
        let readHandle = try FileHandle(forReadingFrom: url)
        defer { try? readHandle.close() }
        let writeHandle = try FileHandle(forWritingTo: tempURL)
        defer { try? writeHandle.close() }
        var hasher = SHA256()
        var read: Int64 = 0
        while true {
            if isCancelled() || (scoped && !BearyLocalClearDurableState.acceptsLocalMutation(editorClearTicket)) {
                try? FileManager.default.removeItem(at: tempURL)
                throw APIError.cancelled
            }
            guard let chunk = try readHandle.read(upToCount: 1 * 1024 * 1024), !chunk.isEmpty else { break }
            hasher.update(data: chunk)
            try writeHandle.write(contentsOf: chunk)
            read += Int64(chunk.count)
            progress?(read, totalBytes)
        }
        try? writeHandle.close()
        let hash = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        if let expectedEditorHash, expectedEditorHash.lowercased() != hash { throw APIError.cancelled }
        let destinationKey = expectedEditorHash ?? hash
        let dest = scoped ? localMediaCandidates(forKey: destinationKey, createDirectories: false)[0]
            : staging.appendingPathComponent(hash)
        // 临时文件大小须与读入字节一致（短写／截断在此拦下）。
        guard mediaFileSize(of: tempURL) == read else {
            try? FileManager.default.removeItem(at: tempURL)
            throw NSError(domain: "BearyMediaStore", code: 1, userInfo: [NSLocalizedDescriptionKey: "media verification failed"])
        }
        // 落盘替换与迁移／注销整清同锁（流式复制在锁外）。临时
        // 文件字节即流式哈希的字节、大小已核，锁内只替换不复验
        // ——目标已有同哈希好文件时换上同字节无损，坏文件被换掉；
        // 整文件哈希占锁会让并发上传排队超时。落盘后调用方
        // ensurePersistentMedia 再校验把关。
        return try mediaFileLock.withLock {
            guard generation == mediaPurgeGeneration else {
                try? FileManager.default.removeItem(at: tempURL)
                throw NSError(domain: "BearyMediaStore", code: 1, userInfo: [NSLocalizedDescriptionKey: "media verification failed"])
            }
            do {
                if let historical {
                    guard expectedEditorHash == nil, !isCancelled(),
                          historical.install(staged: tempURL, destination: dest) else { throw APIError.cancelled }
                } else if scoped {
                    guard !isCancelled() else { throw APIError.cancelled }
                    // Keep expensive file streaming and hashing outside this final claim.
                    guard BearyLocalClearDurableState.withLocalMutation(editorClearTicket, {
                        do {
                            if let recoveryTargetStamp {
                                guard recoveryDestinationStamp(at: dest) == recoveryTargetStamp else { return false }
                                if recoveryTargetStamp != .absent {
                                    let rescue = localMediaCandidates(forKey: destinationKey, createDirectories: false)[3]
                                    try FileManager.ensureDirectory(at: rescue.deletingLastPathComponent())
                                    guard preserveRecoveryDestination(at: dest, rescue: rescue) else { return false }
                                }
                            }
                            try FileManager.ensureDirectory(at: dest.deletingLastPathComponent())
                            try replaceMediaFile(at: dest, with: tempURL)
                            return true
                        } catch { return false }
                    }) == true else { throw APIError.cancelled }
                } else {
                    try replaceMediaFile(at: dest, with: tempURL)
                }
            } catch {
                try? FileManager.default.removeItem(at: tempURL)
                throw error
            }
            return destinationKey
        }
    }

    /// Editor-only lookup: no directory creation or migration request.
    static func editorLocalMediaURL(forKey key: String, clearTicket: BearyLocalClearDurableState.LocalMutationTicket?) -> URL? {
        guard BearyLocalClearDurableState.acceptsLocalMutation(clearTicket) else { return nil }
        return localMediaCandidates(forKey: key, createDirectories: false).first {
            FileManager.default.fileExists(atPath: $0.path)
        }
    }

    static func editorEnsurePersistentMedia(forKey key: String, clearTicket: BearyLocalClearDurableState.LocalMutationTicket?) -> Bool {
        guard let clearTicket, BearyLocalClearDurableState.acceptsLocalMutation(clearTicket),
              let dest = localMediaCandidates(forKey: key, createDirectories: false).first else { return false }
        if verifyMediaFile(at: dest, expectedHash: key) { return true }
        // A known regular bad destination can only be repaired if its exact
        // inode survives in the existing rescue namespace. Unknown/nonregular
        // destinations or a conflicting rescue slot remain untouched.
        guard recoveryDestinationStamp(at: dest) != nil else { return false }
        // Copy a verified legacy/rescue source under the original ticket. Do
        // not delete that source or schedule unscoped migration from this editor.
        for source in localMediaCandidates(forKey: key, createDirectories: false).dropFirst().prefix(3) {
            guard BearyLocalClearDurableState.acceptsLocalMutation(clearTicket),
                  let size = mediaFileSize(of: source) else { continue }
            if (try? cacheMediaFile(at: source, totalBytes: size, progress: nil,
                    isCancelled: { !BearyLocalClearDurableState.acceptsLocalMutation(clearTicket) },
                    editorClearTicket: clearTicket, expectedEditorHash: key)) == key,
               verifyMediaFile(at: dest, expectedHash: key) { return true }
        }
        return BearyLocalClearDurableState.acceptsLocalMutation(clearTicket)
            && verifyMediaFile(at: dest, expectedHash: key)
    }

    /// 注销清共享媒体（本地化批4支14）：媒体目录内容寻址、无账号
    /// 维度，整清会误伤游客桶与本机其他账号桶仍引用的原图（本地
    /// 唯一字节，删了真丢）。改按归属选择性清：只删注销账号引用、
    /// 且其他桶不再引用的哈希文件（四目录同删）；无人引用的孤儿
    /// 字节保留（归属不明，不误伤优先）。与迁移逐文件互斥、代次
    /// 递增防在途装入把已清字节写回来；目录本身不删。
    static func purgeMediaFiles(hashes: Set<String>) {
        let targets = hashes.filter { isContentHash($0) }
        guard !targets.isEmpty else { return }
        mediaFileLock.withLock {
            mediaPurgeGeneration += 1
            for dir in [
                legacyMediaCacheDirectory(), legacyLANMediaDirectory(),
                mediaCacheDirectory(), mediaRescueDirectory(),
            ] {
                for hash in targets {
                    try? FileManager.default.removeItem(at: dir.appendingPathComponent(hash))
                }
            }
        }
    }

    // MARK: - dataUrl 解码（uploadImage 的云端 base64 契约）

    private static func dataFromDataURL(_ url: String) -> Data? {
        guard let comma = url.firstIndex(of: ",") else { return nil }
        return Data(base64Encoded: String(url[url.index(after: comma)...]), options: .ignoreUnknownCharacters)
    }

    private static func mimeTypeFromDataURL(_ url: String) -> String? {
        guard url.hasPrefix("data:") else { return nil }
        let header = url.dropFirst(5).prefix(while: { $0 != "," && $0 != ";" })
        return header.isEmpty ? nil : String(header)
    }

    // MARK: - 引擎与镜像

    private var engine: CKSyncEngine?
    private var engineZoneReady = false

    /// 镜像：entry id -> 最新 zone 记录。冷启动从检查点恢复
    /// （与 token 同一检查点），fetchChanges 只拉增量补齐；
    /// 无检查点时为空，第一次拉取全量建起。
    private var mirror: [String: CKRecord] = [:]

    /// 收藏镜像：entry id -> 最新 zone 收藏记录，与 mirror 同生命周期。
    private var bookmarkMirror: [String: CKRecord] = [:]
    /// 仅保留旧加密协议标记，不保存 App 偏好。
    private var settingMirror: [String: CKRecord] = [:]
    /// 草稿镜像：draft id -> 最新 zone 草稿记录（含墓碑），与 mirror 同生命周期。
    private var draftMirror: [String: CKRecord] = [:]
    /// 日记本镜像：book id -> 最新 zone 本记录（含墓碑）。
    private var bookMirror: [String: CKRecord] = [:]
    /// 归属镜像：entry id -> 最新 zone 归属记录（含解绑墓碑）。
    private var assignmentMirror: [String: CKRecord] = [:]
    /// 回收站镜像：entry id -> 最新 zone 回收站记录（批3 D）。
    private var trashMirror: [String: CKRecord] = [:]
    /// purge 墓碑镜像：entry id -> 最新 zone 墓碑记录
    /// （2026-12-20 严重2，恒胜离线编辑、永不清理）。
    private var purgeMirror: [String: CKRecord] = [:]
    /// 附件镜像：attachment id -> 最新 zone 附件记录
    /// （2026-12-20 严重3，含墓碑）。
    private var attachmentMirror: [String: CKRecord] = [:]
    /// 模板镜像：template id -> 最新 zone 模板记录（含删除墓碑）。
    private var templateMirror: [String: CKRecord] = [:]
    /// profile-assets 镜像：zone 里那条单例记录，与 mirror 同生命周期。
    private var profileAssetsMirror: CKRecord?
    private var withdrawnSaves = Set<CKRecord.ID>()
    private var songBatch: [CKRecord.ID: CKRecord] = [:]
    // Only the final engine handoff grants a receipt. Never classify by the
    // queued ID alone: a normal edit may have replaced that object.
    private struct SongFlight {
        let cycle: UUID
        let outgoing: CKRecord
        let version: BearyDiarySongSync
    }
    private var songFlights: [CKRecord.ID: SongFlight] = [:]
    private var songReceipts = Set<CKRecord.ID>()

    private func settleSongLocked(_ record: CKRecord, error: Error?, engine sender: CKSyncEngine) -> Bool {
        let key = record.recordID
        guard let flight = songFlights[key], draftSendCycle?.token == flight.cycle,
              songBatch[key] === flight.outgoing else { return false }
        songFlights.removeValue(forKey: key)
        if pendingSaves[key] === flight.outgoing {
            pendingSaves.removeValue(forKey: key)
        } else if pendingSaves[key] != nil && !pendingDeletes.contains(key) {
            sender.state.add(pendingRecordZoneChanges: [.saveRecord(key)])
        }
        if let error {
            // Failures can carry a fresh CKRecord wrapper. Only trust the
            // failed operation when both the base tag and version match.
            if record === flight.outgoing ||
                (record.recordChangeTag == flight.outgoing.recordChangeTag &&
                 (record["songMetadata"] as? Data) == (flight.outgoing["songMetadata"] as? Data)) {
                lastSendErrors[key] = error
            } else {
                lastSendErrors[key] = URLError(.badServerResponse)
            }
        } else if let id = entryId(from: key),
                  case .valid(let actual) = BearyCloudKitRecord.songVersion(record),
                  actual == flight.version,
                  let parent = BearyCloudKitRecord.entry(from: record), parent.id == id,
                  parent.createdAt == BearyCloudKitRecord.entry(from: flight.outgoing)?.createdAt {
            setMirrorRecordLocked(kind: "entry", id: id, record: record)
            noteCheckpointRecordLocked(record)
            songReceipts.insert(key)
        } else {
            lastSendErrors[key] = URLError(.badServerResponse)
        }
        return true
    }
    // Recomputed from durable mirrors + local store at every explicit exchange.
    private var deferredCommentOwners = Set<String>()
    var hasDeferredProfileComments: Bool { stateLock.withLock { !deferredCommentOwners.isEmpty } }
    private var pendingSaves: [CKRecord.ID: CKRecord] = [:]

    // Pending and SDK-provided records have different lifetimes. Keep each
    // delivered asset alive until that engine's send cycle actually finishes.
    private final class AttachmentPermit {
        let inventory: BearyDiaryAttachmentStore.TransportInventory
        let row: BearyAttachmentSyncRecord
        let staged: BearyEditorPreparedFile?
        init(_ inventory: BearyDiaryAttachmentStore.TransportInventory,
             _ row: BearyAttachmentSyncRecord, _ staged: BearyEditorPreparedFile?) {
            self.inventory = inventory
            self.row = row
            self.staged = staged
        }
        func accepts(_ record: CKRecord) -> Bool {
            guard inventory.current, BearyCloudKitRecord.attachment(from: record) == row,
                  inventory.proof.permits(.attachment, row.entryId) else { return false }
            if row.deleted != 0 { return record["asset"] == nil }
            guard let staged, let path = staged.temporary,
                  (record["asset"] as? CKAsset)?.fileURL == path else { return false }
            return staged.hash == row.contentHash && staged.isUnchanged()
        }
    }
    private static let attachmentKey = NSObject()
    private static var attachmentContext: UnsafeRawPointer {
        UnsafeRawPointer(Unmanaged.passUnretained(attachmentKey).toOpaque())
    }
    private var sentAttachmentRecords: [UUID: [CKRecord]] = [:]
    private var pendingDeletes: Set<CKRecord.ID> = []
    // Protected by stateLock alongside pendingSaves and pendingDeletes.
    private var diaryBuilds = BearyCloudBatchBoundary.DiaryBuilds<CKRecord.ID>()

    // Draft provider leases are immutable record identities, not timestamps.
    // A later save for the same recordID must not be settled by an older ACK.
    private struct DraftAssetRepairExpectation {
        let outgoing: CKRecord
        let original: CKRecord
        let mediaGeneration: Int
    }
    private struct DraftSendLease {
        let outgoing: CKRecord
        let baseline: CKRecord?
        let draftId: String
        let repair: DraftAssetRepairExpectation?
        let engineID: ObjectIdentifier
        let cycle: UUID
        let batch: UUID
    }
    private var draftSendCycle: BearyDraftSendCycle?
    private var pendingDraftAssetRepairs: [CKRecord.ID: DraftAssetRepairExpectation] = [:]
    private var providedDraftSaves: [CKRecord.ID: DraftSendLease] = [:]
    /// 本引擎是否已按 outbox 恢复过待发集（引擎新建后只恢复
    /// 一次；stop 后复位，下个引擎重新恢复）。stateLock 保护。
    private var outboxRestoredForEngine = false
    /// 本进程引擎是否已成功拉过一次（镜像完整）：分页后续页据此
    /// 只切镜像、不再整轮先推后拉。stop 清镜像时同步复位。
    private var didPullOnce = false
    /// 在途拉取（四条腿同轮并发 pullLatest 时合流成一次
    /// fetchChanges，免得同一引擎被并发拉取拖住整轮）。
    private var pullTask: Task<Void, Error>?
    private var pullGeneration = 0
    /// 已扫资产的记录指纹（entry id -> recordChangeTag）：一轮同步
    /// 十余次 pullLatest，每次全量遍历镜像解码＋逐资产 stat 是固定
    /// 税（18 新主要 1）。指纹未变且上次资产齐全的记录跳过扫描；
    /// 资产装入失败不记指纹，下轮 pull 重试。stateLock 保护。
    private var assetScannedTags: [String: String] = [:]
    private let photoScanHintsLock = NSLock()
    private var photoScanHints = PhotoScanHints()

    /// Small per-slot index, bounded by the live mirror. A miss marks only
    /// records containing that exact hash. Pending misses coalesce in sets,
    /// never evict an unresolved known record, and don't schedule any I/O.
    struct PhotoScanHints {
        private var hashesByEntry: [String: Set<String>] = [:]
        private var entriesByHash: [String: Set<String>] = [:]
        private var dirtyByEntry: [String: Set<String>] = [:]

        mutating func replace(entryId: String, hashes: Set<String>) {
            let old = hashesByEntry[entryId] ?? []
            for hash in old.subtracting(hashes) {
                entriesByHash[hash]?.remove(entryId)
                if entriesByHash[hash]?.isEmpty == true { entriesByHash.removeValue(forKey: hash) }
            }
            for hash in hashes.subtracting(old) { entriesByHash[hash, default: []].insert(entryId) }
            hashesByEntry[entryId] = hashes
            dirtyByEntry[entryId]?.formIntersection(hashes)
        }
        mutating func remove(entryId: String) {
            replace(entryId: entryId, hashes: [])
            hashesByEntry.removeValue(forKey: entryId)
            dirtyByEntry.removeValue(forKey: entryId)
        }
        mutating func markMiss(hash: String) {
            for entryId in entriesByHash[hash] ?? [] { dirtyByEntry[entryId, default: []].insert(hash) }
        }
        mutating func takeDirty(entryId: String) -> Set<String> {
            dirtyByEntry.removeValue(forKey: entryId) ?? []
        }
        mutating func retainFailed(entryId: String, hashes: Set<String>) {
            let known = hashesByEntry[entryId] ?? []
            dirtyByEntry[entryId, default: []].formUnion(hashes.intersection(known))
        }
    }

    func noteScannedPhotoMiss(key: String) {
        photoScanHintsLock.withLock { photoScanHints.markMiss(hash: key) }
    }
    private var photoRecoveryBudget = PhotoRecoveryBudget()

    struct PhotoRecoveryBudget {
        private struct Version: Hashable { let recordName: String; let tag: String }
        private var attempts: [Version: Date] = [:]
        private var lastAttemptedRecord: String?

        func orderedRecordNames(_ names: [String]) -> [String] {
            let sorted = names.sorted()
            guard let lastAttemptedRecord else { return sorted }
            return sorted.filter { $0 > lastAttemptedRecord } + sorted.filter { $0 <= lastAttemptedRecord }
        }

        mutating func reserve(recordName: String, tag: String, now: Date) -> Bool {
            // Backoff only for the exact prior scanned version. Bound the
            // table and never evict an unexpired failure to retry it sooner.
            attempts = attempts.filter { now.timeIntervalSince($0.value) < 60 }
            let key = Version(recordName: recordName, tag: tag)
            guard attempts[key] == nil, attempts.count < 512 else { return false }
            attempts[key] = now
            lastAttemptedRecord = recordName
            return true
        }
    }

    static func permitsPhotoRecovery(expectedRecord: String, expectedTag: String,
                                     actualRecord: String, actualTag: String?, authorized: Bool) -> Bool {
        authorized && !expectedTag.isEmpty && expectedRecord == actualRecord && expectedTag == actualTag
    }

    enum PhotoRetryDisposition: Equatable { case discard, deferUntilVisible, deliver }

    /// A temporary visibility/revision miss retains the original request;
    /// reuse, revocation or a different owner must never recreate it.
    static func photoRetryDisposition(sameRequest: Bool, tokenCurrent: Bool,
                                      ownerCurrent: Bool, eligible: Bool) -> PhotoRetryDisposition {
        guard sameRequest, tokenCurrent, ownerCurrent else { return .discard }
        return eligible ? .deliver : .deferUntilVisible
    }

    private struct PhotoRecoveryRequest {
        let entryId: String
        let recordID: CKRecord.ID
        let expectedRecord: CKRecord
        let tag: String
        let fields: [String: String] // exact image asset field -> expected plain hash
    }
    private var profileAssetScannedTag: String?
    /// 附件／封面已落本机或暂存区的记录指纹（recordName ->
    /// recordChangeTag）：与 assetScannedTags 同口径，免得每轮
    /// pullLatest 都对全部附件 stat。stateLock 保护。
    private var securedAssetTags: [String: String] = [:]
    // MARK: - 检查点运行态（增量同步）
    /// .stateUpdate 缓冲的最新引擎状态：不立刻落盘，等镜像
    /// 与资产都落稳后由 commitCheckpointIfReady 先镜像后
    /// token 一起推进。stateLock 保护。
    private var pendingStateSerialization: CKSyncEngine.State.Serialization?
    /// 已落盘 token 的编码数据（Serialization 不 Equatable，
    /// 无变化判定靠编码比对）。stateLock 保护。
    private var lastCommittedStateData: Data?
    private var checkpointFingerprint: String?
    /// server-confirmed 镜像归档（kind -> recordName -> 数据）：
    /// 只在 fetched／sent 事件更新，各腿改镜像记录对象不污染
    /// 它——没发出去的本地版不许进检查点冒充云端全集。
    private var checkpointMirrorData: [String: [String: Data]] = [:]
    /// 任一记录归档失败：检查点本进程不再推进（旧检查点对
    /// 仍合法，下次冷启动增量重拉），不写残缺镜像配新 token。
    private var checkpointMirrorBroken = false
    /// 镜像是否已知完整（恢复检查点或本引擎成功拉过一次）：
    /// 不完整时绝不写检查点，残缺镜像＋token 会清本机数据。
    private var mirrorComplete = false
    /// 镜像里 asset 字节是否都已落本机存储或暂存区：没落稳
    /// 不推进检查点，token 先走、字节随后拉不回来即永久缺失。
    private var assetsSecured = false
    private var checkpointMirrorDirty = false
    private var checkpointStateDirty = false
    private var committedMirrorGeneration: Int64?
    /// 检查点提交串行锁：pull 与 send 并发提交时新旧快照
    /// 不倒序写盘。
    private let checkpointCommitLock = NSLock()
    /// 建引擎时捕获的清除代次：之后检查点被清（换账号／
    /// 删区）时本引擎的提交一律写不回去。stateLock 保护。
    private var checkpointClearEpoch = 0
    private var lastSendErrors: [CKRecord.ID: Error] = [:]
    private var lastSendOutboxPersisted: Bool?
    private var lastSendOutboxRetryAtMs: Int?
    /// sendPending 串行队列：各腿并发调用时后到者排队等前一轮
    /// 发完，再查待发集决定是否再发（不合流到在途发送——后入队
    /// 的记录可能没被那轮带走，合流会假报已发）。
    private let sendQueue = BearyAsyncSerialQueue()

    /// uploadMedia / uploadMediaFile 记下的图宽高（key -> [w, h]）：
    /// 发布流里图先传后发，publishEntry 拿到的 Entry 本身不带 imgDims，
    /// 建 record 前用这张表补上；进程内有效，丢了只缺 dims、不缺图。
    private var mediaDimsByHash: [String: [Int]] = [:]

    private func nowMs() -> Int {
        Date.nowMs
    }

    private func recordID(for entryId: String) -> CKRecord.ID {
        CKRecord.ID(recordName: BearyCloudKitRecord.entryRecordName(entryId: entryId),
                    zoneID: BearyCloudKitRecord.zoneID())
    }

    private func entryId(from recordID: CKRecord.ID) -> String? {
        let name = recordID.recordName
        guard name.hasPrefix("entry-") else { return nil }
        return String(name.dropFirst("entry-".count))
    }

    private func bookmarkId(from recordID: CKRecord.ID) -> String? {
        let name = recordID.recordName
        guard name.hasPrefix("bookmark-") else { return nil }
        return String(name.dropFirst("bookmark-".count))
    }

    private func settingKey(from recordID: CKRecord.ID) -> String? {
        let name = recordID.recordName
        guard name.hasPrefix("setting-"), !Self.isDevicePreference(name) else { return nil }
        return String(name.dropFirst("setting-".count))
    }

    private func draftId(from recordID: CKRecord.ID) -> String? {
        let name = recordID.recordName
        guard name.hasPrefix("draft-") else { return nil }
        return String(name.dropFirst("draft-".count))
    }

    private func bookId(from recordID: CKRecord.ID) -> String? {
        let name = recordID.recordName
        guard name.hasPrefix("book-") else { return nil }
        return String(name.dropFirst("book-".count))
    }

    private func assignmentEntryId(from recordID: CKRecord.ID) -> String? {
        let name = recordID.recordName
        guard name.hasPrefix("assign-") else { return nil }
        return String(name.dropFirst("assign-".count))
    }

    private func trashId(from recordID: CKRecord.ID) -> String? {
        let name = recordID.recordName
        guard name.hasPrefix("trash-") else { return nil }
        return String(name.dropFirst("trash-".count))
    }

    private func purgeId(from recordID: CKRecord.ID) -> String? {
        let name = recordID.recordName
        guard name.hasPrefix("purge-") else { return nil }
        return String(name.dropFirst("purge-".count))
    }

    private func attachmentId(from recordID: CKRecord.ID) -> String? {
        let name = recordID.recordName
        let prefix = BearyCloudKitRecord.shelfNamespace
        if name.hasPrefix(prefix) {
            let id = String(name.dropFirst(prefix.count))
            guard DiaryStamp.enabled, id.hasPrefix(BearyDiaryAttachmentStore.shelfPrefix),
                  BearyDiaryAttachmentStore.isValidSyncId(id) else { return nil }
            return id
        }
        guard name.hasPrefix("attach-") else { return nil }
        let id = String(name.dropFirst("attach-".count))
        return id.hasPrefix(BearyDiaryAttachmentStore.shelfPrefix) ? nil : id
    }

    // MARK: - 已删功能 iCloud 存量清理（永久保留）
    // 只认 recordName、不解 payload：旧设备仍可能把存量记录推回，
    // 每次拉到即登记删除，永不进镜像／检查点。待删名只存 id 集
    // （无正文），删确认后摘除；失败保留下轮重试，检查点推进
    // 不会让云端正文失去删除机会。Production schema 类型删不掉，
    // 停写停读＋删光记录，类型退役保留。
    private static let legacyPurgeNamesKey =
        "beary.pastSelf.purgeRecordNames.v1"
    // Zone changes can still contain preferences from older clients.
    // Only the historical encryption marker is protocol state.
    static func isDevicePreference(_ name: String) -> Bool {
        name == BearyCloudKitRecord.avatarRecordName || name.hasPrefix("setting-") && name != BearyCloudKitRecord.settingRecordName(
            key: BearyCloudKitRecord.encryptionMarkerKey)
    }

    private static func isLegacyPurgeRecordName(_ name: String) -> Bool {
        name.hasPrefix("pastself-")
    }

    private static func noteLegacyPurgeRecordNames(_ names: Set<String>) {
        let legacy = names.filter(isLegacyPurgeRecordName)
        guard !legacy.isEmpty else { return }
        var stored = Set(UserDefaults.standard.stringArray(
            forKey: legacyPurgeNamesKey) ?? [])
        stored.formUnion(legacy)
        UserDefaults.standard.set(
            stored.sorted(), forKey: legacyPurgeNamesKey)
    }

    private static func clearLegacyPurgeRecordNames(_ names: Set<String>) {
        var stored = Set(UserDefaults.standard.stringArray(
            forKey: legacyPurgeNamesKey) ?? [])
        let before = stored.count
        stored.subtract(names)
        guard stored.count != before else { return }
        if stored.isEmpty {
            UserDefaults.standard.removeObject(forKey: legacyPurgeNamesKey)
        } else {
            UserDefaults.standard.set(
                stored.sorted(), forKey: legacyPurgeNamesKey)
        }
    }

    /// 拉取后、加密对账与检查点提交前发删除；失败只记日志，
    /// 待删名保留，下轮拉取重试。
    private func purgeLegacyRecordsIfNeeded() async {
        guard isLifecycleActive else { return }
        let names = UserDefaults.standard.stringArray(
            forKey: Self.legacyPurgeNamesKey)?.filter(Self.isLegacyPurgeRecordName) ?? []
        guard !names.isEmpty else { return }
        let ids = names.map {
            CKRecord.ID(recordName: $0, zoneID: BearyCloudKitRecord.zoneID())
        }
        stateLock.withLock {
            for id in ids {
                if entryId(from: id) != nil { diaryBuilds.replaced(id) }
                pendingSaves.removeValue(forKey: id)
                pendingDeletes.insert(id)
            }
            engine?.state.add(pendingRecordZoneChanges:
                ids.map { .deleteRecord($0) })
        }
        do {
            try await sendPending()
        } catch {
            BearyLog.debug(tag: "BearyCloudKitSync", message: "legacy record purge failed, will retry")
        }
    }

    private func templateId(from recordID: CKRecord.ID) -> String? {
        let name = recordID.recordName
        guard name.hasPrefix("template-") else { return nil }
        return String(name.dropFirst("template-".count))
    }

    private func isProfileAssetsRecord(_ recordID: CKRecord.ID) -> Bool {
        recordID.recordName == BearyCloudKitRecord.profileAssetsRecordName
    }

    /// 引擎就绪（懒建、token 门控）：无 iCloud 账号时抛 .network，调用方
    /// 按失败走（轮次放弃，不删本地数据）。建引擎前先过指纹门
    /// （verifyAccountGate，D22）：换账号／删区未确认时抛错挡下，
    /// 不建引擎、不重建 zone——直达调用（远端副本删除等）同样
    /// 绕不过。zone 只在指纹门放行后建（新装／用户已确认）。
    private func ensureEngine() async throws {
        try requireLifecycle()
        // 删区进行中直达调用也挡下（暂停口径），不重建 zone。
        if Self.isDeletingCloudData {
            throw Self.accountGateError()
        }
        if stateLock.withLock({ engine }) != nil {
            // 引擎已建但指纹门后来挂起（删区事件等）：照样挡下，
            // 不许借已建引擎继续推拉。
            if BearyICloudAccountGate.isPending {
                throw Self.accountGateError()
            }
            return
        }
        guard FileManager.default.ubiquityIdentityToken != nil else {
            throw APIError.authFailure(reason: "icloud",
                                       message: Self.noICloudError().localizedDescription)
        }
        let container = CKContainer(identifier: Self.containerIdentifier)
        let cloudOwner = try await verifyAccountGate(container: container)
        // A token advanced while filtering B cannot bootstrap B after A signs out.
        let fingerprint = DiaryStamp.enabled
            ? BearyCrypto.sha256Hex(Data("\(cloudOwner):library-v1:\(accountId)".utf8))
            : cloudOwner
        try requireLifecycle()
        let database = container.privateCloudDatabase
        // 检查点恢复：指纹＋zone 对得上、镜像归档全解得开才
        // 恢复 token 与镜像一起建引擎（增量拉取）；任一环坏
        // 整份丢弃、nil 状态全量重建，不半恢复。
        var restoredState: CKSyncEngine.State.Serialization?
        var restoredStateData: Data?
        var restoredMirrors: [String: [String: CKRecord]]?
        var restoredMirrorData: [String: [String: Data]] = [:]
        var restoredMirrorDataDirty = false
        var restoredGeneration: Int64?
        if let checkpoint = BearyCloudKitCheckpointStore.load(
            fingerprint: fingerprint, zoneName: Self.zoneName) {
            if let state = try? JSONDecoder().decode(
                    CKSyncEngine.State.Serialization.self,
                    from: checkpoint.state.stateData),
               let mirrors = decodeCheckpointMirrors(
                    checkpoint.mirror.recordsByKind) {
                restoredState = state
                restoredStateData = checkpoint.state.stateData
                restoredMirrors = mirrors
                restoredMirrorData = checkpoint.mirror.recordsByKind
                // 旧检查点镜像文件里的已删功能 payload 摘掉，
                // 标脏让下次提交重写文件，不留副本。
                let strippedPastSelf =
                    restoredMirrorData.removeValue(forKey: "pastSelf") != nil
                let oldCount = restoredMirrorData["setting"]?.count
                if let settings = restoredMirrorData["setting"] {
                    restoredMirrorData["setting"] = settings.filter { !Self.isDevicePreference($0.key) }
                }
                if strippedPastSelf || oldCount != restoredMirrorData["setting"]?.count {
                    restoredMirrorDataDirty = true
                }
                restoredGeneration = checkpoint.mirror.generation
            } else {
                try requireLifecycle()
                BearyCloudKitCheckpointStore.clear()
                BearyLog.debug(tag: "BearyCloudKitSync", message: "checkpoint undecodable, full resync")
            }
        }
        try requireLifecycle()
        let created = CKSyncEngine(CKSyncEngine.Configuration(database: database, stateSerialization: restoredState, delegate: self))
        // 序列化残留的 pending 清掉：待发集靠 outbox 与各腿
        // 现场重算重派生（与无落盘时同口径），不让引擎拿着
        // 本机 pendingSaves 里没有的 save 自动发送、回调拿不
        // 到 record 把改动吞掉。
        let restoredPending = created.state.pendingRecordZoneChanges
        if !restoredPending.isEmpty {
            created.state.remove(pendingRecordZoneChanges: restoredPending)
        }
        let installed = transportLifetime.performIfActive {
            guard isLifecycleActive else { return false }
            return stateLock.withLock { () -> Bool in
                guard engine == nil else { return false }
                engine = created
                engineZoneReady = true
                checkpointFingerprint = fingerprint
                checkpointClearEpoch =
                    BearyCloudKitCheckpointStore.currentClearEpoch
                if let restoredMirrors {
                    mirror = restoredMirrors["entry"] ?? [:]
                    bookmarkMirror = restoredMirrors["bookmark"] ?? [:]
                    settingMirror = restoredMirrors["setting"] ?? [:]
                    draftMirror = restoredMirrors["draft"] ?? [:]
                    bookMirror = restoredMirrors["book"] ?? [:]
                    assignmentMirror = restoredMirrors["assignment"] ?? [:]
                    trashMirror = restoredMirrors["trash"] ?? [:]
                    purgeMirror = restoredMirrors["purge"] ?? [:]
                    attachmentMirror = restoredMirrors["attachment"] ?? [:]
                    templateMirror = restoredMirrors["template"] ?? [:]
                    profileAssetsMirror = restoredMirrors["profileAssets"]?[BearyCloudKitRecord.profileAssetsRecordName]
                    checkpointMirrorData = restoredMirrorData
                    if restoredMirrorDataDirty { checkpointMirrorDirty = true }
                    committedMirrorGeneration = restoredGeneration
                    lastCommittedStateData = restoredStateData
                    mirrorComplete = true
                    // 检查点推进前资产已落稳（secureMirrorAssets
                    // 把关），恢复的镜像同口径算已落稳；增量拉到
                    // 新修改时 delegate 会重新置假。
                    assetsSecured = true
                }
                reannouncePendingLocked()
                return true
            }
        } ?? false
        if !installed {
            await created.cancelOperations()
            try requireLifecycle()
            guard stateLock.withLock({ engine != nil }) else { throw Self.accountGateError() }
            return
        }
        try requireLifecycle()

        restorePendingFromOutbox()
    }

    /// 指纹门硬校验（D22，ensureEngine 建引擎前必过）：指纹对不上
    /// 抛错并记待确认；zone 缺失时只有本机无日记或用户已确认
    /// 重建才建区，其余记待确认抛错——删掉的 iCloud 数据不被
    /// 自动重建推回，旧日记不无确认进新账号。探针已检出的
    /// 待确认在这里同样挡下（不重复弹）。
    private func verifyAccountGate(container: CKContainer) async throws -> String {
        try requireLifecycle()
        if BearyICloudAccountGate.isPending {
            throw Self.accountGateError()
        }
        let userRecordID = try await container.userRecordID()
        try requireLifecycle()
        let current = BearyICloudAccountGate.fingerprint(
            userRecordName: userRecordID.recordName)
        switch BearyICloudAccountGate.decision(
            stored: BearyICloudAccountGate.storedFingerprint, current: current) {
        case .changed:
            BearyICloudAccountGate.notePending(
                reason: .accountChanged, currentFingerprint: current)
            throw Self.accountGateError()
        case .baseline:
            if localHasEntries() {
                BearyICloudAccountGate.notePending(
                    reason: .firstSync, currentFingerprint: current)
                throw Self.accountGateError()
            }
            BearyICloudAccountGate.recordBaseline(current)
        case .matched:
            break
        }
        let database = container.privateCloudDatabase
        do {
            _ = try await database.recordZone(for: BearyCloudKitRecord.zoneID())
            try requireLifecycle()
            BearyICloudAccountGate.noteZoneReady()
        } catch {
            try requireLifecycle()
            guard Self.isZoneMissingOnFetch(error) else { throw error }
            guard !BearyICloudAccountGate.zoneMissingNeedsGate(
                localHasEntries: localHasEntries()) else {
                BearyICloudAccountGate.notePending(
                    reason: .zoneDeleted, currentFingerprint: current)
                throw Self.accountGateError()
            }
            // 新建区：旧检查点的 token 指向已不存在的区，
            // 先清再建，全量重建不续拉旧区。
            BearyCloudKitCheckpointStore.clear()
            try requireLifecycle()
            _ = try await database.save(CKRecordZone(zoneName: Self.zoneName))
            try requireLifecycle()
            BearyICloudAccountGate.noteZoneReady()
        }
        return current
    }

    /// 引擎运行中 zone 被删（fetch／send 报 zoneNotFound／
    /// userDeletedZone）：记待确认、停引擎，下一轮探针／
    /// ensureEngine 不自动重建，等用户在确认弹窗里选。
    private func noteZoneDeletedWhileRunning() {
        BearyCloudKitCheckpointStore.clear()
        stop()
        // 先核指纹再定原因：换号后新账号无区也会报 zone 缺失，
        // 那是换账号不是删区，文案与后续确认不能记错。取不到
        // 当前指纹时按删区记（accept 存的是旧指纹，随后探针
        // 对不上会再按换账号弹一次，安全不漏）。
        let gateEpoch = BearySyncRouter.iCloudEpoch
        Task {
            guard Self.isEnabled, gateEpoch == BearySyncRouter.iCloudEpoch else { return }
            let container = CKContainer(identifier: Self.containerIdentifier)
            if let userRecordID = try? await container.userRecordID() {
                guard Self.isEnabled, gateEpoch == BearySyncRouter.iCloudEpoch else { return }
                let current = BearyICloudAccountGate.fingerprint(
                    userRecordName: userRecordID.recordName)
                if BearyICloudAccountGate.decision(
                    stored: BearyICloudAccountGate.storedFingerprint,
                    current: current) == .changed {
                    BearyICloudAccountGate.notePending(
                        reason: .accountChanged, currentFingerprint: current)
                    return
                }
                BearyICloudAccountGate.notePending(
                    reason: .zoneDeleted, currentFingerprint: current)
            } else {
                guard Self.isEnabled, gateEpoch == BearySyncRouter.iCloudEpoch else { return }
                BearyICloudAccountGate.notePending(
                    reason: .zoneDeleted,
                    currentFingerprint: BearyICloudAccountGate.storedFingerprint)
            }
        }
    }

    /// 按持久 outbox 恢复待发集（本地化批2支5，重启恢复）：
    /// delete 项直接入待删集；save 项从本地条目重建 record 入
    /// 待发集（条目已转只留本机则改记 delete、条目已不在本地
    /// 且不在回收站则摘表——无物可推，残留登记只会空转退避）。
    /// 每引擎只跑一次；恢复走 enqueueSave／enqueueDelete 同路，
    /// 登记的 attempts／退避时刻不被恢复动作清掉。
    private func restorePendingFromOutbox() {
        guard isLifecycleActive else { return }
        let shouldRestore = stateLock.withLock { () -> Bool in
            if outboxRestoredForEngine { return false }
            outboxRestoredForEngine = true
            return true
        }
        guard shouldRestore else { return }
        let items = BearySyncOutbox.load(accountId: accountId)
        guard !items.isEmpty else { return }
        let saveIds = Set(items.filter { $0.op == .save }.map { $0.entryId })
        // 读失败（nil）不等于条目不存在：两边都读成功才准凭
        // 「不在本地也不在回收站」摘表，读失败时保留登记下轮再判，
        // 不把待推新版当残留清掉。
        let readable = BearyEntrySyncStore.loadReadableEntries(accountId: accountId, byIds: saveIds)
        let localById = Dictionary(
            (readable ?? [])
                .compactMap { entry in entry.id.map { ($0, entry) } },
            uniquingKeysWith: { first, _ in first })
        let trash = BearyTrashSyncStore.loadAll(accountId: accountId)
        let trashIds = Set((trash ?? []).map { $0.id })
        for item in items {
            guard isLifecycleActive else { return }
            switch item.op {
            case .delete:
                if maySendDiaryDeletion(entryId: item.entryId, trashRecord: false) {
                    enqueueDelete(entryId: item.entryId)
                }
            case .save:
                if let entry = localById[item.entryId], let record = recordForPublish(entry: entry) {
                    enqueueSave(record)
                } else if localById[item.entryId] != nil || trashIds.contains(item.entryId) {
                    // 已转只留本机（recordForPublish 拦推）或已进
                    // 回收站：意图已变删除，对端副本待删。
                    if maySendDiaryDeletion(entryId: item.entryId, trashRecord: false) {
                        enqueueDelete(entryId: item.entryId)
                    }
                } else if readable != nil, trash != nil {
                    _ = BearySyncOutbox.clear(accountId: accountId, entryIds: [item.entryId], op: .save)
                }
            }
        }
    }

    /// 待发集重报给新引擎（恢复的序列化 pending 已清，
    /// 待发集以本机 pendingSaves／pendingDeletes 为准重报）。
    /// 只在 stateLock 内调用。
    private func reannouncePendingLocked() {
        guard let engine else { return }
        var changes: [CKSyncEngine.PendingRecordZoneChange] = []
        for id in pendingSaves.keys where !withdrawnSaves.contains(id) { changes.append(.saveRecord(id)) }
        for id in pendingDeletes { changes.append(.deleteRecord(id)) }
        if !changes.isEmpty {
            engine.state.add(pendingRecordZoneChanges: changes)
        }
    }


    // MARK: - 检查点提交与镜像归档

    /// recordName 前缀 -> 镜像 kind 与 id（与 delegate 分发同序）。
    private func mirrorKind(
        for recordID: CKRecord.ID
    ) -> (kind: String, id: String)? {
        if let id = entryId(from: recordID) { return ("entry", id) }
        if let id = bookmarkId(from: recordID) { return ("bookmark", id) }
        if let id = settingKey(from: recordID) { return ("setting", id) }
        if let id = draftId(from: recordID) { return ("draft", id) }
        if let id = bookId(from: recordID) { return ("book", id) }
        if let id = assignmentEntryId(from: recordID) { return ("assignment", id) }
        if let id = trashId(from: recordID) { return ("trash", id) }
        if let id = purgeId(from: recordID) { return ("purge", id) }
        if let id = attachmentId(from: recordID) { return ("attachment", id) }
        if let id = templateId(from: recordID) { return ("template", id) }
        if isProfileAssetsRecord(recordID) {
            return ("profileAssets", recordID.recordName)
        }
        return nil
    }

    /// 只在 stateLock 内调用。
    private func setMirrorRecordLocked(kind: String, id: String, record: CKRecord) {
        switch kind {
        case "entry": mirror[id] = record
        case "bookmark": bookmarkMirror[id] = record
        case "setting": settingMirror[id] = record
        case "draft": draftMirror[id] = record
        case "book": bookMirror[id] = record
        case "assignment": assignmentMirror[id] = record
        case "trash": trashMirror[id] = record
        case "purge": purgeMirror[id] = record
        case "attachment": attachmentMirror[id] = record
        case "template": templateMirror[id] = record
        case "profileAssets":
            if id == BearyCloudKitRecord.profileAssetsRecordName { profileAssetsMirror = record }
        default: break
        }
    }

    /// 只在 stateLock 内调用。
    private func removeMirrorRecordLocked(kind: String, id: String) {
        switch kind {
        case "entry":
            mirror.removeValue(forKey: id)
            assetScannedTags.removeValue(forKey: id)
            photoScanHintsLock.withLock { photoScanHints.remove(entryId: id) }
        case "bookmark": bookmarkMirror.removeValue(forKey: id)
        case "setting": settingMirror.removeValue(forKey: id)
        case "draft": draftMirror.removeValue(forKey: id)
        case "book": bookMirror.removeValue(forKey: id)
        case "assignment": assignmentMirror.removeValue(forKey: id)
        case "trash": trashMirror.removeValue(forKey: id)
        case "purge": purgeMirror.removeValue(forKey: id)
        case "attachment": attachmentMirror.removeValue(forKey: id)
        case "template": templateMirror.removeValue(forKey: id)
        case "profileAssets":
            if id == BearyCloudKitRecord.profileAssetsRecordName { profileAssetsMirror = nil }
        default: break
        }
    }

    private static func archiveRecord(_ record: CKRecord) -> Data? {
        try? NSKeyedArchiver.archivedData(
            withRootObject: record, requiringSecureCoding: true)
    }

    /// server-confirmed 记录进检查点镜像（fetched／sent 事件
    /// 调用，stateLock 内）：归档失败标记 broken，本进程不再
    /// 推进检查点，不写残缺镜像配新 token。
    private func noteCheckpointRecordLocked(_ record: CKRecord) {
        guard let (kind, _) = mirrorKind(for: record.recordID) else { return }
        if let data = Self.archiveRecord(record) {
            checkpointMirrorData[kind, default: [:]][record.recordID.recordName] = data
        } else {
            checkpointMirrorBroken = true
            BearyLog.debug(tag: "BearyCloudKitSync", message: "checkpoint archive failed, checkpoint paused")
        }
        checkpointMirrorDirty = true
    }

    /// 只在 stateLock 内调用。
    private func noteCheckpointDeletionLocked(_ recordID: CKRecord.ID) {
        guard let (kind, _) = mirrorKind(for: recordID) else { return }
        checkpointMirrorData[kind]?.removeValue(forKey: recordID.recordName)
        checkpointMirrorDirty = true
    }

    /// 检查点镜像归档解回各腿镜像：任一条解不开／zone 对不
    /// 上／id 与 recordName 对不上／重复 id，整份回 nil，
    /// 调用方丢弃检查点全量重建，不半恢复残缺全集。
    private func decodeCheckpointMirrors(
        _ recordsByKind: [String: [String: Data]]
    ) -> [String: [String: CKRecord]]? {
        var result: [String: [String: CKRecord]] = [:]
        var legacyNames: Set<String> = []
        for (kind, records) in recordsByKind {
            if kind == "pastSelf" {
                // 旧检查点含已删功能镜像：只收 recordName 待删，
                // payload 丢弃，不解码、不恢复。
                legacyNames.formUnion(records.keys)
                continue
            }
            var byId: [String: CKRecord] = [:]
            for (recordName, data) in records {
                if Self.isDevicePreference(recordName) { continue }
                if Self.isLegacyPurgeRecordName(recordName) {
                    legacyNames.insert(recordName)
                    continue
                }
                guard let record = try? NSKeyedUnarchiver.unarchivedObject(
                        ofClass: CKRecord.self, from: data),
                      record.recordID.recordName == recordName,
                      record.recordID.zoneID.zoneName == Self.zoneName,
                      let mapped = mirrorKind(for: record.recordID),
                      mapped.kind == kind,
                      byId[mapped.id] == nil
                else {
                    Self.noteLegacyPurgeRecordNames(legacyNames)
                    return nil
                }
                byId[mapped.id] = record
            }
            result[kind] = byId
        }
        Self.noteLegacyPurgeRecordNames(legacyNames)
        return result
    }

    /// 推进检查点：先写镜像文件、再写 token 文件（崩在中间
    /// 新镜像＋旧 token 重拉幂等，反序永久漏拉）。镜像不完整／
    /// 资产没落稳／归档坏过／没有待推进的 token 时不写；
    /// 无变化轻探两脏标志皆假、零写盘。写失败保留脏标志，
    /// 下一轮 pull／send 重试，不抛错拖垮本轮同步。
    private func commitCheckpointIfReady() {
        _ = transportLifetime.performIfActive {
            guard isLifecycleActive else { return }
            commitAuthorizedCheckpoint()
        }
    }

    private func commitAuthorizedCheckpoint() {
        checkpointCommitLock.lock()
        defer { checkpointCommitLock.unlock() }
        let clearEpoch = stateLock.withLock { checkpointClearEpoch }
        let snapshot = stateLock.withLock {
            () -> (fingerprint: String,
                   state: CKSyncEngine.State.Serialization,
                   mirrorData: [String: [String: Data]],
                   mirrorDirty: Bool,
                   committedGeneration: Int64?)? in
            guard mirrorComplete, assetsSecured, !checkpointMirrorBroken,
                  let fingerprint = checkpointFingerprint,
                  let state = pendingStateSerialization,
                  checkpointMirrorDirty || checkpointStateDirty
                      || committedMirrorGeneration == nil
            else { return nil }
            return (fingerprint, state, checkpointMirrorData,
                    checkpointMirrorDirty || committedMirrorGeneration == nil,
                    committedMirrorGeneration)
        }
        guard let snapshot else { return }
        var generation = snapshot.committedGeneration
        if snapshot.mirrorDirty {
            let next = max(Int64(nowMs()), (generation ?? 0) + 1)
            let envelope = BearyCloudKitCheckpointStore.MirrorEnvelope(
                version: BearyCloudKitCheckpointStore.currentVersion,
                fingerprint: snapshot.fingerprint,
                zoneName: Self.zoneName,
                generation: next,
                recordsByKind: snapshot.mirrorData,
                savedAtMs: nowMs())
            guard BearyCloudKitCheckpointStore.saveMirror(
                envelope, clearEpoch: clearEpoch) else {
                BearyLog.debug(tag: "BearyCloudKitSync", message: "checkpoint mirror write failed, will retry")
                return
            }
            generation = next
            stateLock.withLock {
                committedMirrorGeneration = next
                // 快照后又有新修改时脏标志已被事件重新置真，
                // 这里只清与快照一致的那份：事件在锁内改
                // checkpointMirrorData，与快照比对即可判定。
                if checkpointMirrorData == snapshot.mirrorData {
                    checkpointMirrorDirty = false
                }
            }
        }
        guard let generation,
              let stateData = try? JSONEncoder().encode(snapshot.state)
        else { return }
        let stateEnvelope = BearyCloudKitCheckpointStore.StateEnvelope(
            version: BearyCloudKitCheckpointStore.currentVersion,
            fingerprint: snapshot.fingerprint,
            zoneName: Self.zoneName,
            mirrorGeneration: generation,
            stateData: stateData,
            savedAtMs: nowMs())
        guard BearyCloudKitCheckpointStore.saveState(
            stateEnvelope, clearEpoch: clearEpoch) else {
            BearyLog.debug(tag: "BearyCloudKitSync", message: "checkpoint state write failed, will retry")
            return
        }
        stateLock.withLock {
            lastCommittedStateData = stateData
            if let pendingStateSerialization,
               (try? JSONEncoder().encode(pendingStateSerialization))
                   == stateData {
                checkpointStateDirty = false
            }
        }
        pruneCloudKitAssetStaging()
    }

    /// 清 CloudKit 的 CKAsset 暂存区（Caches/CloudKit）：fetch／
    /// send 时框架把 asset 字节放进暂存，App 装入持久目录是
    /// 复制、暂存原件一直留着，系统回收不及时——2026-12-21
    /// 存储页「其他 8.7GB」即此（媒体只有 15.6MB，暂存里大
    /// 部分是重复拉取的副本与已删篇残留，清缓存后同步一跑
    /// 又长回来）。检查点推进成功（资产已落稳）后清：镜像
    /// 记录仍引用的暂存文件保留，未引用且超过一天的删掉；
    /// 一天内的不动，防撞在途 fetch／send 的暂存。后台跑，
    /// 失败只落日志不拖垮同步。
    private func pruneCloudKitAssetStaging() {
        guard let caches = BearyPaths.caches else { return }
        let staging = caches.appendingPathComponent(
            "CloudKit", isDirectory: true)
        guard FileManager.default.fileExists(atPath: staging.path)
        else { return }
        var referenced: Set<String> = []
        for record in allMirrorRecords() {
            for key in record.allKeys() {
                if let asset = record[key] as? CKAsset,
                   let fileURL = asset.fileURL {
                    referenced.insert(fileURL.standardizedFileURL.path)
                }
            }
        }
        DispatchQueue.global(qos: .utility).async {
            let fileManager = FileManager.default
            let cutoff = Date().addingTimeInterval(-24 * 3600)
            let keys: [URLResourceKey] = [
                .isRegularFileKey, .contentModificationDateKey,
                .totalFileAllocatedSizeKey, .fileSizeKey,
            ]
            guard let enumerator = fileManager.enumerator(
                at: staging, includingPropertiesForKeys: keys,
                options: [.skipsHiddenFiles]) else { return }
            var removed = 0
            var freed: Int64 = 0
            var failed = 0
            for case let fileURL as URL in enumerator {
                guard let values = try? fileURL.resourceValues(
                        forKeys: Set(keys)),
                      values.isRegularFile == true,
                      let modified = values.contentModificationDate,
                      modified < cutoff,
                      !referenced.contains(
                        fileURL.standardizedFileURL.path)
                else { continue }
                do {
                    try fileManager.removeItem(at: fileURL)
                    removed += 1
                    freed += Int64(values.totalFileAllocatedSize
                        ?? values.fileSize ?? 0)
                } catch {
                    failed += 1
                }
            }
            if removed > 0 || failed > 0 {
                BearyLog.debug(tag: "BearyCloudKitSync", message: "asset staging pruned \(removed) files, freed \(freed) bytes, failed \(failed)")
            }
        }
    }

    /// token 过期判定：与 zone 缺失分开——过期是丢弃检查点
    /// 全量重建，不进指纹门确认（账号没换、区还在）。
    private static func isChangeTokenExpired(_ error: Error) -> Bool {
        (error as? CKError)?.code == .changeTokenExpired
    }

    /// 丢弃检查点并停引擎：下一轮 ensureEngine 以 nil 状态
    /// 全量拉取重建镜像。待发集随 stop 清掉，靠 outbox 与
    /// 各腿现场重算重派生（与冷启动同口径）。
    private func discardCheckpointAndResetEngine() {
        guard isLifecycleActive else { return }
        BearyCloudKitCheckpointStore.clear()
        resetEngine()
        BearyLog.debug(tag: "BearyCloudKitSync", message: "checkpoint discarded, full resync")
    }

    // MARK: - 附件／封面字节暂存（检查点推进前落稳）

    /// 附件／封面 asset 暂存目录：这两类字节的正式落盘在
    /// 各自腿里（附件装入附件目录、封面随本合并落盘），
    /// pullLatest 先把字节暂存到持久目录，检查点才准推进；
    /// 冷启动恢复镜像后 asset 临时文件已死，各腿改读暂存。
    /// 日记／profile 字节在 pullLatest 直接进内容缓存，不暂存。
    static func mirrorAssetStagingDirectory() -> URL {
        let base = BearyPaths.appSupport ?? BearyPaths.temporary
        let dir = base.appendingPathComponent(
            "icloud-mirror-assets", isDirectory: true)
        try? FileManager.ensureDirectory(at: dir)
        return dir
    }

    static func stagingKind(_ row: BearyAttachmentSyncRecord, account: Int) -> String {
        row.attachmentId.hasPrefix(BearyDiaryAttachmentStore.shelfPrefix) ? "library-\(account)" : "attach"
    }

    static func stagedMirrorAssetURL(kind: String, hash: String) -> URL {
        mirrorAssetStagingDirectory()
            .appendingPathComponent("\(kind)-\(hash)")
    }

    /// asset 文件暂存：优先硬链接（大附件不占双份空间），
    /// 跨卷／文件系统不支持时拷贝。已暂存直接算落稳。
    private func stageMirrorAsset(from source: URL, to dest: URL) -> Bool {
        if FileManager.default.fileExists(atPath: dest.path) { return true }
        guard FileManager.default.fileExists(atPath: source.path) else {
            return false
        }
        do {
            try FileManager.default.linkItem(at: source, to: dest)
            return true
        } catch {
            do {
                try FileManager.default.copyItem(at: source, to: dest)
                return true
            } catch {
                return FileManager.default.fileExists(atPath: dest.path)
            }
        }
    }

    private func enqueueSave(_ record: CKRecord) {
        guard record.recordType != BearyCloudKitRecord.RecordType.setting, !Self.isDevicePreference(record.recordID.recordName) else { return }
        _ = transportLifetime.performIfActive {
            guard isLifecycleActive else { return }
            stateLock.withLock {
                // 与 enqueueDelete 对称：先删后恢复重存时摘掉待删，
                // 同一 id 不让保存与删除同时待发。
                diaryBuilds.replaced(record.recordID)
                withdrawnSaves.remove(record.recordID)
                pendingDeletes.remove(record.recordID)
                pendingDraftAssetRepairs.removeValue(forKey: record.recordID)
                pendingSaves[record.recordID] = record
                engine?.state.add(pendingRecordZoneChanges: [.saveRecord(record.recordID)])
            }
            // outbox 登记（本地化批2支5）：只登记日记条目，收藏／
            // profile-assets 记录不进脏表（各自腿整批重算）。登记在
            // stateLock 外做，锁序不与 outbox 锁嵌套。
            if let entryId = entryId(from: record.recordID) {
                BearySyncOutbox.upsert(accountId: accountId, entryId: entryId, op: .save,
                                       nowMs: Date.nowMs)
            }
        }
    }

    private func enqueueDelete(entryId: String) {
        _ = transportLifetime.performIfActive {
            guard isLifecycleActive else { return }
            let id = recordID(for: entryId)
            stateLock.withLock {
                diaryBuilds.replaced(id)
                pendingSaves.removeValue(forKey: id)
                pendingDeletes.insert(id)
                engine?.state.add(pendingRecordZoneChanges: [.deleteRecord(id)])
            }
            BearySyncOutbox.upsert(accountId: accountId, entryId: entryId, op: .delete,
                                   nowMs: Date.nowMs)
        }
    }

    private func hasPendingChanges() -> Bool {
        stateLock.withLock { !pendingSaves.isEmpty || !pendingDeletes.isEmpty }
    }


    /// 记录是否还带旧密文（encPayload 或 asset 字节）：迁移
    /// 对账判定。asset 只查文件头魔数，不读全文件。
    private func recordHasEncryptedContent(_ record: CKRecord) -> Bool {
        if BearyCloudKitRecord.isEncryptionMarker(record) { return false }
        if BearyCloudKitRecord.hasEncryptedPayload(record) { return true }
        for key in record.allKeys() {
            if let asset = record[key] as? CKAsset {
                if let url = asset.fileURL,
                   BearySyncEncryption.isEncryptedFile(at: url) { return true }
            } else if let assets = record[key] as? [CKAsset] {
                for asset in assets {
                    if let url = asset.fileURL,
                       BearySyncEncryption.isEncryptedFile(at: url) { return true }
                }
            }
        }
        return false
    }

    /// 发掉待发集；发完检查本批的失败记录，有失败即抛（调用方按失败走）。
    /// 串行化（2026-12-19 真机假成功根因之一）：日记／回收站／收藏／
    /// profile 等腿并发调用时，此前各自清 lastSendErrors 并发
    /// engine.sendChanges()，失败集互相覆盖竞态；现经 sendQueue
    /// 一轮一轮发，后到者在轮到自己时重查 hasPendingChanges，
    /// 待发已被前一轮带走即直接返回、还有（含前一轮期间新入队
    /// 的）再发一轮。lastSendErrors 只在实际发送内清。
    /// Re-check stored queued deletes on explicit sync, and at engine send.
    /// This also recognizes old outbox/checkpoint records that predate the gate.
    private func maySubmitExistingDelete(_ recordID: CKRecord.ID, purged: Set<String>,
                                         privateProofs: inout [String: Bool]) -> Bool {
        let name = recordID.recordName
        if Self.isDevicePreference(name) { return false }
        if Self.isLegacyPurgeRecordName(name) { return true }
        if let entryId = entryId(from: recordID) {
            return maySendDiaryDeletion(entryId: entryId, trashRecord: false)
        }
        if name.hasPrefix("trash-") {
            return maySendDiaryDeletion(entryId: String(name.dropFirst("trash-".count)), trashRecord: true)
        }
        if name.hasPrefix(BearyCloudKitRecord.shelfNamespace), attachmentId(from: recordID) == nil { return false }
        if let attachmentId = attachmentId(from: recordID) {
            guard let record = stateLock.withLock({ attachmentMirror[attachmentId] }),
                  let item = BearyCloudKitRecord.attachment(from: record),
                  BearyCloudKitRecord.acceptsLibraryRow(item, account: accountId) else { return false }
            let verified: Bool
            if let cached = privateProofs[item.entryId] { verified = cached }
            else {
                verified = BearyEntrySync.accountMatchesCurrentUser(accountId)
                    && BearyPrivateReplicaSafety.localStatus(entryId: item.entryId, accountId: accountId) == .ready
                privateProofs[item.entryId] = verified
            }
            return mayRemoveAttachmentReplica(item, purged: purged, verifiedPrivate: verified)
        }
        return true
    }

    private func sendPending() async throws {
        try await sendPending(songs: [:], songOwner: nil)
    }

    // Scoped to one serialized send. A conflict is reported via lastSendErrors;
    // the next diary pass pulls a fresh server change tag before comparing again.
    private func sendPending(songs: [CKRecord.ID: CKRecord], songOwner: DiaryBatchOwner?) async throws {
        try await sendQueue.run { [self] in
            try await ensureEngine()
            guard let engine = stateLock.withLock({ engine }) else { throw Self.accountGateError() }
            try requireEngine(engine)
            if !songs.isEmpty {
                guard songOwner?.current(self) == true, stateLock.withLock({
                    guard self.engine === engine, draftSendCycle == nil, songs.keys.allSatisfy({
                        pendingSaves[$0] == nil && !pendingDeletes.contains($0)
                    }) else { return false }
                    songReceipts.removeAll()
                    songBatch = songs
                    for (key, record) in songs {
                        diaryBuilds.replaced(key)
                        withdrawnSaves.remove(key)
                        pendingSaves[key] = record
                        engine.state.add(pendingRecordZoneChanges: [.saveRecord(key)])
                    }
                    return true
                }) else { throw URLError(.cancelled) }
            }
            defer {
                if !songs.isEmpty {
                    stateLock.withLock {
                        songFlights.removeAll()
                        songBatch.removeAll()
                        songReceipts.removeAll()
                        for (key, record) in songs {
                            guard pendingSaves[key] === record else {
                                if self.engine === engine, pendingSaves[key] != nil && !pendingDeletes.contains(key) {
                                    engine.state.add(pendingRecordZoneChanges: [.saveRecord(key)])
                                }
                                continue
                            }
                            diaryBuilds.replaced(key)
                            pendingSaves.removeValue(forKey: key)
                            if self.engine === engine {
                                engine.state.remove(pendingRecordZoneChanges: [.saveRecord(key)])
                            }
                        }
                    }
                }
            }
            guard hasPendingChanges() else { return }
            let queued = stateLock.withLock { Array(pendingDeletes) }
            let purged = BearyTombstoneStore.ids(.purge, accountId: accountId)
            var privateProofs: [String: Bool] = [:]
            let ready = queued.filter { maySubmitExistingDelete($0, purged: purged, privateProofs: &privateProofs) }
            let blocked = Set(queued).subtracting(ready)
            if !blocked.isEmpty {
                engine.state.remove(pendingRecordZoneChanges: blocked.map { .deleteRecord($0) })
            }
            if !ready.isEmpty {
                // Explicit sync reannounces a deferred request once proof is ready.
                engine.state.add(pendingRecordZoneChanges: ready.map { .deleteRecord($0) })
            }
            let saves = stateLock.withLock { pendingSaves }
            let proof = BearyEntrySync.diaryAdmission(accountId: accountId)
            let eligible = saves.filter { admitsQueuedSave($0.value, proof: proof) }
            let active = stateLock.withLock { () -> Set<CKRecord.ID> in
                guard self.engine === engine else { return [] }
                var active = Set<CKRecord.ID>()
                for (id, record) in saves where pendingSaves[id] === record {
                    if eligible[id] == nil {
                        withdrawnSaves.insert(id)
                        engine.state.remove(pendingRecordZoneChanges: [.saveRecord(id)])
                    } else if withdrawnSaves.contains(id) {
                        // Profile snapshots must be rebuilt against the latest remote mirror.
                        guard !isProfileAssetsRecord(id) else { continue }
                        withdrawnSaves.remove(id)
                        engine.state.add(pendingRecordZoneChanges: [.saveRecord(id)])
                        active.insert(id)
                    } else { active.insert(id) }
                }
                return active
            }
            if !songs.isEmpty && active.isEmpty { throw URLError(.cancelled) }
            guard !ready.isEmpty || !active.isEmpty else { return }
            let pendingDrafts = stateLock.withLock {
                pendingSaves.keys.filter { draftId(from: $0) != nil && !pendingDeletes.contains($0) }
            }
            if !pendingDrafts.isEmpty {
                engine.state.add(pendingRecordZoneChanges: pendingDrafts.map { .saveRecord($0) })
            }
            // 有待发即真有变化：同步条照常显正在同步。
            BearyICloudSyncActivity.noteChanges(accountId: accountId)
            // 真实进度分母：发送前枚举待发记录集合登记；
            // 多腿多次 sendPending 登记同一集合按 id 去重，
            // 新入队记录登记进来分母变大、比例如实回退。
            let pendingIds = Set(active.map { $0.recordName }).union(ready.map { $0.recordName })
            BearyEntrySync.shared.noteSyncWork(accountId: accountId) {
                $0.registerUpload(ids: pendingIds)
            }
            // 本轮失败集先清：delegate 在 sendChanges 期间写入，返回后只读本轮的。
            stateLock.withLock {
                lastSendErrors = [:]
                lastSendOutboxPersisted = nil
                lastSendOutboxRetryAtMs = nil
            }
            do {
                try requireEngine(engine)
                try await engine.sendChanges()
                try requireEngine(engine)
            } catch {
                try requireEngine(engine)
                if Self.isZoneMissing(error) {
                    noteZoneDeletedWhileRunning()
                } else if Self.isChangeTokenExpired(error) {
                    discardCheckpointAndResetEngine()
                }
                throw error
            }
            let (sendErrors, outboxPersisted, outboxRetryAtMs) = stateLock.withLock {
                (lastSendErrors, lastSendOutboxPersisted, lastSendOutboxRetryAtMs)
            }
            if !sendErrors.isEmpty {
                // 分类失败按优先级抛（空间满 > 限流 > 附件
                // 缺失 > 部分失败），逐条 id 带齐、delegate
                // 已记账标记带上，收尾层不再全表重复记。
                // 其余错误（冲突／unknownItem／鉴权／断网）
                // 抛原错误，调用方原有专门处理不变。
                let classified: [(recordName: String, failure: BearySyncFailure, error: Error)] =
                    sendErrors.compactMap { recordID, error in
                        guard let ckError = error as? CKError,
                              let failure = Self.syncFailure(from: ckError),
                              [.storageFull, .throttled, .assetMissing, .partial]
                                .contains(failure.kind) else { return nil }
                        return (recordID.recordName, failure, error)
                    }
                func priority(_ kind: BearySyncFailureKind) -> Int {
                    switch kind {
                    case .storageFull: return 0
                    case .throttled: return 1
                    case .assetMissing: return 2
                    case .partial: return 3
                    case .unreachable, .paused: return 4
                    }
                }
                if let best = classified.sorted(by: {
                    priority($0.failure.kind) != priority($1.failure.kind)
                        ? priority($0.failure.kind) < priority($1.failure.kind)
                        : $0.recordName < $1.recordName
                }).first {
                    var failure = best.failure
                    var ids = Set(failure.failedEntryIds)
                    for item in classified where item.failure.kind == best.failure.kind {
                        ids.formUnion(item.failure.failedEntryIds)
                        if let entryId = Self.entryId(fromRecordName: item.recordName) {
                            ids.insert(entryId)
                        }
                    }
                    failure.failedEntryIds = ids.sorted()
                    failure.alreadyRecordedInOutbox = outboxPersisted == true
                    failure.delegateOutboxHandled = outboxPersisted != nil
                    failure.delegateRetryAtMs = outboxRetryAtMs
                    if failure.kind == .throttled {
                        failure.retryAfterSeconds = classified
                            .filter { $0.failure.kind == .throttled }
                            .compactMap { $0.failure.retryAfterSeconds }.max()
                            ?? failure.retryAfterSeconds
                    }
                    throw APIError.syncFailure(failure, underlying: best.error)
                }
                throw sendErrors.values.first!
            }
            if !songs.isEmpty && !stateLock.withLock({ Set(songs.keys) == songReceipts }) {
                throw URLError(.badServerResponse)
            }
            // 发送确认的镜像＋新 token 推进检查点（资产没落稳
            // 时 commit 内部挡下，等 pullLatest 落稳再推）。
            commitCheckpointIfReady()
        }
    }

    /// Called only with the media lock already held. Try all existing
    /// authority locks (never wait on a reversed order) and publish just the
    /// prepared atomic rename. No decode, copy, network or callbacks here.
    /// Entry/draft mirror records are immutable after insertion; writers
    /// build separate outgoing copies, and delegate replacement takes stateLock.
    private struct PhotoRecoveryCommitScope {
        let engine: CKSyncEngine
        let iCloudEpoch: Int
        let authEpoch: Int
        let authAccount: Int?
    }

    private func withPhotoRecoveryCommit(record: CKRecord, scope: PhotoRecoveryCommitScope,
                                         commit: () -> Bool) -> Bool {
        transportLifetime.tryPerformIfActive {
            BearySyncRouter.withPhotoRecoveryEpoch(scope.iCloudEpoch) {
                guard Self.isEnabled, stateLock.try() else { return false }
                defer { stateLock.unlock() }
                guard self.engine === scope.engine, _accountUsable,
                      !pendingDeletes.contains(record.recordID), pendingSaves[record.recordID] == nil,
                      let (kind, id) = mirrorKind(for: record.recordID) else { return false }
                switch kind {
                case "entry": guard mirror[id] === record else { return false }
                case "draft": guard draftMirror[id] === record else { return false }
                default: return false
                }
                return BearyICloudAccountGate.withConfirmedAccountPhotoCommit {
                    guard Self.deletingLock.try() else { return false }
                    defer { Self.deletingLock.unlock() }
                    guard !Self.deletingCloudData else { return false }
                    // authStateQueue is held exclusively for its tiny state
                    // getters/setters; they do not acquire media/state/epoch locks.
                    // No auth getter can be called recursively inside commit.
                    return BearyAPI.shared.authStateQueue.sync {
                        guard BearyAPI.shared._authEpoch == scope.authEpoch,
                              BearyAPI.shared._authAccountId == scope.authAccount else { return false }
                        return commit()
                    }
                }
            }
        } ?? false
    }

    /// 拉一次（增量；首次为全量），镜像随 delegate 的
    /// .fetchedRecordZoneChanges 事件重建；返回时镜像即完整。
    /// 拉完把新到的 asset 文件拷进内容缓存（已存在即跳过）。
    private func pullLatest() async throws {
        try requireLifecycle()
        // 原子登记：并发调用只建一个任务，其余合流等同一结果；
        // 任务完成前自清登记，后续顺序调用照常发新拉取，
        // 不会合流到已完成任务拿到旧镜像。
        let task: Task<Void, Error> = stateLock.withLock {
            if let inFlight = pullTask { return inFlight }
            pullGeneration += 1
            let generation = pullGeneration
            let created = Task { [weak self] in
                guard let self else { return }
                do {
                    try await self.pullLatestOnce()
                } catch {
                    self.stateLock.withLock {
                        if self.pullGeneration == generation { self.pullTask = nil }
                    }
                    throw error
                }
                self.stateLock.withLock {
                    if self.pullGeneration == generation { self.pullTask = nil }
                }
            }
            pullTask = created
            return created
        }
        try await task.value
        try requireLifecycle()
    }

    private func pullLatestOnce(retriedAfterTokenExpiry: Bool = false) async throws {
        let interval = BearyPerf.begin(BearyPerf.Name.syncPull)
        defer { BearyPerf.end(interval) }
        try await ensureEngine()
        guard let engine = stateLock.withLock({ engine }) else { throw Self.accountGateError() }
        let recoveryGeneration = Self.currentMediaPurgeGeneration()
        let (recoveryAuthEpoch, recoveryAuthAccount) = BearyAPI.shared.authStateQueue.sync {
            (BearyAPI.shared._authEpoch, BearyAPI.shared._authAccountId)
        }
        let recoveryICloudEpoch = BearySyncRouter.iCloudEpoch
        do {
            try requireEngine(engine)
            try await engine.fetchChanges()
            try requireEngine(engine)
        } catch {
            try requireEngine(engine)
            if Self.isZoneMissing(error) {
                noteZoneDeletedWhileRunning()
                throw error
            }
            // token 过期：丢弃旧检查点、nil 状态全量重拉一次，
            // 不把过期错误抛给各腿整轮失败（账号没换、区还在，
            // 用户无须确认）。重拉再过期才抛，防死循环。
            if Self.isChangeTokenExpired(error), !retriedAfterTokenExpiry {
                discardCheckpointAndResetEngine()
                try await pullLatestOnce(retriedAfterTokenExpiry: true)
                return
            }
            throw error
        }
        stateLock.withLock {
            didPullOnce = true
            mirrorComplete = true
        }
        try requireEngine(engine)
        await purgeLegacyRecordsIfNeeded()
        try requireEngine(engine)
        // 旧密文迁移：镜像建好后先把云端旧密文解密重写为
        // 明文、删启用标记，再让各腿推拉；对账失败不拖垮本轮
        // 拉取（下轮重试）。
        await reconcileLegacyEncryptionAfterPull()
        try requireEngine(engine)
        // 资产落稳才推进检查点：日记／profile 字节进内容
        // 缓存，附件／封面字节进暂存区；任一没落稳本轮不推
        // token，下轮 pull 重试（镜像在内存照常可用）。
        let recoveryAuthorized = {
            self.isAvailable && self.stateLock.withLock { self.engine === engine }
                && recoveryAuthEpoch == BearyAPI.shared.authEpoch
                && recoveryICloudEpoch == BearySyncRouter.iCloudEpoch
                && recoveryGeneration == Self.currentMediaPurgeGeneration()
        }
        let commitScope = PhotoRecoveryCommitScope(engine: engine, iCloudEpoch: recoveryICloudEpoch,
                                                   authEpoch: recoveryAuthEpoch, authAccount: recoveryAuthAccount)
        guard recoveryAuthorized() else { throw CancellationError() }
        var recoveries: [PhotoRecoveryRequest] = []
        func secureAuthorizedAssets() -> Bool {
            transportLifetime.performIfActive {
                guard recoveryAuthorized() else { return false }
                return secureMirrorAssets(generation: recoveryGeneration, authEpoch: recoveryAuthEpoch, iCloudEpoch: recoveryICloudEpoch,
                                          authorized: recoveryAuthorized, commitScope: commitScope, photoRecoveries: &recoveries)
            } ?? false
        }
        var secured = secureAuthorizedAssets()
        try requireEngine(engine)
        if !secured, recoveryAuthorized(), !recoveries.isEmpty,
           await recoverExpiredPhotoAssets(recoveries, generation: recoveryGeneration,
                                             authEpoch: recoveryAuthEpoch, iCloudEpoch: recoveryICloudEpoch,
                                             authorized: recoveryAuthorized, commitScope: commitScope) {
            // Re-evaluate the original snapshot with verified local bytes;
            // no metadata or engine/token replacement by a targeted fetch.
            recoveries.removeAll()
            try requireEngine(engine)
            secured = secureAuthorizedAssets()
        }
        try requireEngine(engine)
        if secured, recoveryAuthorized() {
            stateLock.withLock { assetsSecured = true }
            commitCheckpointIfReady()
        } else {
            stateLock.withLock { assetsSecured = false }
            BearyLog.debug(tag: "BearyCloudKitSync", message: "mirror assets not secured, checkpoint held")
        }
    }

    /// 镜像 asset 字节落稳判定＋落盘：回 true 才准推进检查点。
    /// 日记／profile 走既有内容缓存（指纹未变跳过）；附件／
    /// 封面正式落盘在各自腿，这里先暂存字节防 token 先走后
    /// 临时文件被系统回收、字节永久拉不回来。记录上根本没有
    /// asset 字段的算落稳（云端无字节可丢，缺字节靠回填腿
    /// 从有字节的设备补推新版）；asset 在但文件读不到、或
    /// 记录解不出（毒丸）算没落稳，检查点停在旧处全量兜底。
    private func secureMirrorAssets(generation: Int, authEpoch: Int, iCloudEpoch: Int,
                                    authorized: () -> Bool,
                                    commitScope: PhotoRecoveryCommitScope,
                                    photoRecoveries: inout [PhotoRecoveryRequest]) -> Bool {
        let commentClearTicket = BearyLocalClearDurableState.captureLocalMutation()
        var complete = true
        let records = stateLock.withLock { Array(mirror.values) }
        for record in records {
            guard authorized() else { return false }
            let tag = record.recordChangeTag ?? ""
            guard let entryId = entryId(from: record.recordID) else { complete = false; continue }
            let claimed = stateLock.withLock { () -> (String?, Set<String>)? in
                guard mirror[entryId] === record else { return nil }
                return (assetScannedTags[entryId], photoScanHintsLock.withLock {
                    photoScanHints.takeDirty(entryId: entryId)
                })
            }
            guard let (priorTag, dirty) = claimed else { complete = false; continue }
            let onlyPhotos: Set<String>? = priorTag == tag && !tag.isEmpty ? dirty : nil
            if onlyPhotos?.isEmpty == true { continue }
            guard let entry = BearyCloudKitRecord.entry(from: record) else {
                photoScanHintsLock.withLock { photoScanHints.retainFailed(entryId: entryId, hashes: dirty) }
                complete = false
                continue
            }
            let hashes = Set((entry.images ?? []).prefix(12).filter(Self.isContentHash))
            let indexed = stateLock.withLock { () -> Bool in
                guard mirror[entryId] === record else {
                    if mirror[entryId]?.recordChangeTag == tag {
                        photoScanHintsLock.withLock { photoScanHints.retainFailed(entryId: entryId, hashes: dirty) }
                    }
                    return false
                }
                photoScanHintsLock.withLock { photoScanHints.replace(entryId: entryId, hashes: hashes) }
                return true
            }
            guard indexed else { complete = false; continue }
            var missingPhotoFields: [String: String] = [:]
            var otherMediaComplete = true
            let cached = cacheAssets(for: entry, record: record, generation: generation,
                                     authEpoch: authEpoch, iCloudEpoch: iCloudEpoch, authorized: authorized,
                                     commitAuthorized: { self.withPhotoRecoveryCommit(record: record, scope: commitScope, commit: $0) },
                                     onlyPhotoHashes: onlyPhotos, missingPhotoFields: &missingPhotoFields,
                                     otherMediaComplete: &otherMediaComplete)
            let accepted = stateLock.withLock { () -> Bool in
                guard mirror[entryId] === record else {
                    if mirror[entryId]?.recordChangeTag == tag {
                        photoScanHintsLock.withLock {
                            photoScanHints.retainFailed(entryId: entryId, hashes: dirty.union(missingPhotoFields.values))
                        }
                    }
                    return false
                }
                // Keep the successfully scanned non-photo assets. Only
                // unresolved photo slots retry on the next ordinary pull.
                if otherMediaComplete, !tag.isEmpty { assetScannedTags[entryId] = tag }
                else { assetScannedTags.removeValue(forKey: entryId) }
                photoScanHintsLock.withLock {
                    photoScanHints.retainFailed(entryId: entryId, hashes: Set(missingPhotoFields.values))
                }
                return true
            }
            guard accepted else { complete = false; continue }
            if !cached {
                complete = false
                if !tag.isEmpty, !missingPhotoFields.isEmpty {
                    photoRecoveries.append(PhotoRecoveryRequest(entryId: entryId,
                        recordID: record.recordID, expectedRecord: record, tag: tag, fields: missingPhotoFields))
                }
            }
        }
        if let profileRecord = stateLock.withLock({ profileAssetsMirror }),
           stateLock.withLock({ profileAssetScannedTag })
               != (profileRecord.recordChangeTag ?? "") {
            if cacheProfileAssetsAssets(record: profileRecord, clearTicket: commentClearTicket, authorized: authorized) {
                stateLock.withLock {
                    profileAssetScannedTag = profileRecord.recordChangeTag ?? ""
                }
            } else {
                complete = false
            }
        }
        // 草稿媒体（摆设审计第 4 条）：mediaHashes/mediaAssets
        // 平行列表逐份进内容寻址媒体缓存（旧密文先解密，
        // 逻辑路径与挂接同口径）；哈希对不上不落盘。记录上
        // 无 asset 列表算落稳（云端无字节可丢，有字节设备
        // 下轮补挂）；asset 在但文件死/解不开不推进检查点。
        for record in stateLock.withLock({ Array(draftMirror.values) }) {
            guard let hashes = BearyCloudKitRecord.stringArray(
                    record, "mediaHashes"), !hashes.isEmpty else { continue }
            guard let assets = record["mediaAssets"] as? [CKAsset] else {
                continue
            }
            guard hashes.count == assets.count else {
                complete = false
                continue
            }
            let tag = record.recordChangeTag ?? ""
            if stateLock.withLock({ securedAssetTags[record.recordID.recordName] }) == tag {
                continue
            }
            guard let source = BearyCloudKitRecord.draftRecord(from: record) else {
                complete = false
                continue
            }
            guard source.deleted == 0 else { continue }
            let ownedHashes = Set(BearyDraftSync.mediaHashes(inPayload: source.payload,
                                                            cloudLegacyReferences: true))
            var recordComplete = true
            for (hash, asset) in zip(hashes, assets) {
                guard ownedHashes.contains(hash) else { continue }
                guard Self.isContentHash(hash) else {
                    recordComplete = false
                    continue
                }
                let logicalPath = "icloud/\(record.recordID.recordName)/mediaAssets/\(hash)"
                if !Self.recoverMediaAsset(key: hash, logicalPath: logicalPath,
                    remoteURL: asset.fileURL, generation: generation, authEpoch: authEpoch,
                    authorized: authorized, commitAuthorized: { self.withPhotoRecoveryCommit(record: record, scope: commitScope, commit: $0) }) {
                    recordComplete = false
                }
            }
            if recordComplete {
                stateLock.withLock {
                    securedAssetTags[record.recordID.recordName] = tag
                }
            } else {
                complete = false
            }
        }
        // 附件：只留本机／本地独有／已 purge 篇的字节不暂存
        // （与附件腿同排除口径）；排除集算不出时不推进检查点，
        // 不把排除篇字节落进暂存区。
        let excluded = BearyEntrySync.syncExcludedEntryIds(
            accountId: accountId)
        if excluded == nil { complete = false }
        var referencedStaged: Set<String> = []
        for record in stateLock.withLock({ Array(attachmentMirror.values) }) {
            let decoded: BearyAttachmentSyncRecord
            do {
                guard let current = try BearyCloudKitRecord.scopedAttachment(record, account: accountId)
                else { continue }
                decoded = current
            } catch {
                complete = false
                continue
            }
            guard decoded.deleted == 0,
                  !(excluded?.contains(decoded.entryId) ?? true)
            else { continue }
            let staged = Self.stagedMirrorAssetURL(
                kind: Self.stagingKind(decoded, account: accountId), hash: decoded.contentHash)
            referencedStaged.insert(staged.lastPathComponent)
            let tag = record.recordChangeTag ?? ""
            if stateLock.withLock({ securedAssetTags[record.recordID.recordName] }) == tag {
                continue
            }
            if BearyDiaryAttachmentStore.attachmentFileURL(
                decoded, accountId: accountId) != nil {
                // 字节已正式落盘，暂存副本清掉不占双份。
                try? FileManager.default.removeItem(at: staged)
                referencedStaged.remove(staged.lastPathComponent)
                stateLock.withLock {
                    securedAssetTags[record.recordID.recordName] = tag
                }
                continue
            }
            guard let asset = record["asset"] as? CKAsset else {
                // 云端无字节：没什么可丢，算落稳。
                stateLock.withLock {
                    securedAssetTags[record.recordID.recordName] = tag
                }
                continue
            }
            if let fileURL = asset.fileURL,
               stageMirrorAsset(from: fileURL, to: staged) {
                stateLock.withLock {
                    securedAssetTags[record.recordID.recordName] = tag
                }
            } else if FileManager.default.fileExists(atPath: staged.path) {
                stateLock.withLock {
                    securedAssetTags[record.recordID.recordName] = tag
                }
            } else {
                complete = false
            }
        }
        // 封面：字节小，暂存到封面腿合并落盘为止；本记录
        // 解不出同毒丸口径不推进。
        for record in stateLock.withLock({ Array(bookMirror.values) }) {
            guard let book = BearyCloudKitRecord.bookRecord(from: record)
            else {
                complete = false
                continue
            }
            guard book.deleted == 0, let coverHash = book.coverHash
            else { continue }
            let staged = Self.stagedMirrorAssetURL(
                kind: "cover", hash: coverHash)
            referencedStaged.insert(staged.lastPathComponent)
            let tag = record.recordChangeTag ?? ""
            if stateLock.withLock({ securedAssetTags[record.recordID.recordName] }) == tag {
                continue
            }
            guard let asset = record["coverAsset"] as? CKAsset else {
                stateLock.withLock {
                    securedAssetTags[record.recordID.recordName] = tag
                }
                continue
            }
            if let fileURL = asset.fileURL,
               stageMirrorAsset(from: fileURL, to: staged) {
                stateLock.withLock {
                    securedAssetTags[record.recordID.recordName] = tag
                }
            } else if FileManager.default.fileExists(atPath: staged.path) {
                stateLock.withLock {
                    securedAssetTags[record.recordID.recordName] = tag
                }
            } else {
                complete = false
            }
        }
        if !complete {
            // 落稳失败整轮不推进检查点、下一轮重拉全部变更，
            // 是暂存重复累积的放大器；落日志可查是否反复发生。
            BearyLog.debug(tag: "BearyCloudKitSync", message: "mirror assets not secured, checkpoint held (excludedNil=\(excluded == nil))")
        }
        // 暂存区清理：镜像已不引用的暂存字节删掉，不无限涨。
        // 排除集算不出时 referenced 不完整，跳过清理防误删。
        if excluded != nil {
            let dir = Self.mirrorAssetStagingDirectory()
            let names = (try? FileManager.default.contentsOfDirectory(
                atPath: dir.path)) ?? []
            for name in names where !referencedStaged.contains(name) {
                if name.hasPrefix("library-") && (!DiaryStamp.enabled || !name.hasPrefix("library-\(accountId)-")) { continue }
                try? FileManager.default.removeItem(
                    at: dir.appendingPathComponent(name))
            }
        }
        return complete
    }

    /// 全部镜像记录快照（D21 对账扫描用）。
    private func allMirrorRecords() -> [CKRecord] {
        let snapshot = stateLock.withLock {
            var records: [CKRecord] = []
            records += mirror.values
            records += bookmarkMirror.values
            records += settingMirror.values
            records += draftMirror.values
            records += bookMirror.values
            records += assignmentMirror.values
            records += trashMirror.values
            records += purgeMirror.values
            records += attachmentMirror.values
            // 模板同入 D21 对账集。
            records += templateMirror.values
            if let profileAssetsMirror { records.append(profileAssetsMirror) }
            return records
        }
        return snapshot.filter { record in
            guard record.recordID.recordName.hasPrefix(BearyCloudKitRecord.shelfNamespace) else { return true }
            return (try? BearyCloudKitRecord.scopedAttachment(record, account: accountId)) != nil
        }
    }

    /// 旧密文迁移对账（每次拉取后跑，幂等；2026-12-23 云端
    /// 加密去掉）：云端还有启用标记或任一密文记录时，把密文
    /// 记录解密重写为明文（字段整包解密＋asset 字节解密，副本
    /// 入队，发送失败镜像保持密文原样下轮重试），并删启用
    /// 标记。本机没密钥／密钥对不上时解不开的记录原样保留、
    /// 不覆盖，等有密钥的设备迁；新写入恒明文，不受影响。
    /// 全部迁完（或本机从没开启且云端无密文）后清旧记账键。
    private func reconcileLegacyEncryptionAfterPull() async {
        guard isLifecycleActive else { return }
        let marker = stateLock.withLock {
            settingMirror[BearyCloudKitRecord.encryptionMarkerKey]
        }
        let encrypted = allMirrorRecords().filter {
            recordHasEncryptedContent($0)
        }
        guard marker != nil || !encrypted.isEmpty
                || BearySyncEncryption.legacyWasEnabled else { return }
        var enqueued = false
        if let marker {
            let id = marker.recordID
            stateLock.withLock {
                pendingSaves.removeValue(forKey: id)
                pendingDeletes.insert(id)
                engine?.state.add(pendingRecordZoneChanges: [.deleteRecord(id)])
            }
            enqueued = true
        }
        for record in encrypted {
            guard let copy = record.copy() as? CKRecord,
                  decryptRecordAssetsInPlace(copy),
                  BearyCloudKitRecord.decryptRecordInPlace(copy),
                  !recordHasEncryptedContent(copy) else { continue }
            enqueueSave(copy)
            enqueued = true
        }
        if enqueued {
            do {
                try await sendPending()
            } catch {
                BearyLog.debug(tag: "BearyCloudKitSync", message: "legacy encryption migration send failed, will retry")
            }
        }
        // 以发送后的镜像 recount：迁完才清旧记账；还有密文
        // （多半是本机没密钥）就留着，下轮拉取再试。
        let remaining = allMirrorRecords()
            .filter { recordHasEncryptedContent($0) }.count
        if remaining == 0 {
            BearySyncEncryption.clearLegacyEncryptionState()
        } else {
            BearyLog.debug(tag: "BearyCloudKitSync", message: "legacy encrypted records remain: \(remaining)")
        }
    }

    /// 存量记录的 asset 字节就地解密（副本上操作）：单 asset
    /// 路径与 attachAssets／cacheAssets 同口径；平行列表
    /// （commentAssets 等）按同序哈希字段拼路径，与读侧一致。
    /// 任一 asset 缺文件／哈希对不上／解不开回 false，整条
    /// 留待下轮，绝不半解密发出。
    private func decryptRecordAssetsInPlace(_ record: CKRecord) -> Bool {
        for key in record.allKeys() {
            if let asset = record[key] as? CKAsset {
                guard let url = asset.fileURL else { return false }
                if !BearySyncEncryption.isEncryptedFile(at: url) { continue }
                guard let plainURL = decryptedAssetURL(
                    encryptedAt: url,
                    logicalPath: "icloud/\(record.recordID.recordName)/\(key)")
                else { return false }
                record[key] = CKAsset(fileURL: plainURL)
            } else if let assets = record[key] as? [CKAsset] {
                let hashesKey = key.hasSuffix("Assets")
                    ? String(key.dropLast("Assets".count)) + "Hashes" : nil
                guard let hashesKey,
                      let hashes = BearyCloudKitRecord.stringArray(record, hashesKey),
                      hashes.count == assets.count else { return false }
                var decrypted: [CKAsset] = []
                for (hash, asset) in zip(hashes, assets) {
                    guard let url = asset.fileURL else { return false }
                    if !BearySyncEncryption.isEncryptedFile(at: url) {
                        decrypted.append(asset)
                        continue
                    }
                    guard let plainURL = decryptedAssetURL(
                        encryptedAt: url,
                        logicalPath: "icloud/\(record.recordID.recordName)/\(key)/\(hash)")
                    else { return false }
                    decrypted.append(CKAsset(fileURL: plainURL))
                }
                record[key] = decrypted as CKRecordValue
            }
        }
        return true
    }

    /// 旧密文 asset 解密落盘：明文字节写持久临时目录再挂
    /// CKAsset（文件须活到发送完成，不用系统临时目录）；
    /// 解不开回 nil，整条记录留待下轮。
    private func decryptedAssetURL(encryptedAt fileURL: URL,
                                   logicalPath: String) -> URL? {
        let base = BearyPaths.appSupport ?? BearyPaths.temporary
        let dir = base.appendingPathComponent("icloud-plain-assets", isDirectory: true)
        try? FileManager.ensureDirectory(at: dir)
        let dest = dir.appendingPathComponent(
            BearyCrypto.sha256Hex(logicalPath + "|" + fileURL.lastPathComponent) + ".plain")
        do {
            try BearySyncEncryption.decryptFileIfEncrypted(
                at: fileURL, to: dest, logicalPath: logicalPath)
            return dest
        } catch {
            BearyLog.debug(tag: "BearyCloudKitSync", "legacy asset decrypt failed: %@", logicalPath)
            return nil
        }
    }

    /// profile-assets 记录上的 asset 落盘：头像单份＋评论图
    /// 平行列表（hashes 与 assets 同序同长）逐份进小资产持久
    /// 目录（＋媒体缓存镜像），哈希对不上即丢弃该份。已有字节时
    /// 跳过（内容寻址，同哈希同字节）。
    /// 回资产是否齐全（齐全才记扫描指纹，缺的下轮 pull 重试）。
    @discardableResult
    private func cacheProfileAssetsAssets(record: CKRecord,
                                          clearTicket: BearyLocalClearDurableState.LocalMutationTicket?,
                                          authorized: () -> Bool) -> Bool {
        cacheProfileAssetList(record: record, hashesField: "commentHashes", assetsField: "commentAssets",
                              clearTicket: clearTicket, authorized: authorized)
    }

    private func cacheProfileAssetList(record: CKRecord, hashesField: String, assetsField: String,
                                       clearTicket: BearyLocalClearDurableState.LocalMutationTicket?,
                                       authorized: () -> Bool) -> Bool {
        func admitted() -> Bool {
            authorized() && BearyLocalClearDurableState.acceptsLocalMutation(clearTicket)
        }
        guard admitted() else { return false }
        guard let hashes = BearyCloudKitRecord.stringArray(record, hashesField) else {
            return true
        }
        // 无 asset 列表字段：云端无字节可丢，算齐全（同日记腿）。
        guard let assets = record[assetsField] as? [CKAsset] else {
            return true
        }
        guard hashes.count == assets.count else { return hashes.isEmpty }
        var complete = true
        for (hash, asset) in zip(hashes, assets) {
            guard admitted() else { return false }
            guard BearyProfileAssetsStore.commentAssetData(forHash: hash, admit: admitted) == nil else { continue }
            if let fileURL = asset.fileURL,
               let raw = try? Data(contentsOf: fileURL),
               let data = try? BearySyncEncryption.decryptIfEncrypted(
                   raw, logicalPath: "icloud/\(record.recordID.recordName)/\(assetsField)/\(hash)"),
               admitted() {
                _ = BearyProfileAssetsStore.storeCommentAssetData(data, expectedHash: hash, clearTicket: clearTicket)
            }
            if BearyProfileAssetsStore.commentAssetData(forHash: hash, admit: admitted) == nil {
                complete = false
            }
        }
        return complete && admitted()
    }

    /// A checkpoint's archived CKAsset URL can expire even though its
    /// record/tag has not changed. Fetch only the failed known photo slots
    /// through the already authorized private CloudKit route. This is not a
    /// metadata pull, and never advances or resets the sync token.
    private func recoverExpiredPhotoAssets(_ requests: [PhotoRecoveryRequest],
                                           generation: Int, authEpoch: Int, iCloudEpoch: Int,
                                           authorized: () -> Bool,
                                           commitScope: PhotoRecoveryCommitScope) async -> Bool {
        var recoveredAny = false
        var remaining = 4
        let byName = Dictionary(requests.map { ($0.recordID.recordName, $0) },
                                uniquingKeysWith: { first, _ in first })
        let order = stateLock.withLock { photoRecoveryBudget.orderedRecordNames(Array(byName.keys)) }
        for name in order {
            guard remaining > 0, authorized() else { break }
            guard let request = byName[name] else { continue }
            func currentRecordStillMatches() -> Bool {
                guard authorized(),
                      let current = stateLock.withLock({ mirror[request.entryId] }),
                      current === request.expectedRecord,
                      current.recordID == request.recordID,
                      current.recordChangeTag == request.tag,
                      let entry = BearyCloudKitRecord.entry(from: current),
                      let images = entry.images else { return false }
                return request.fields.allSatisfy { field, hash in
                    guard let index = Int(field.dropFirst("image".count)),
                          field.hasPrefix("image"), images.indices.contains(index) else { return false }
                    return images[index] == hash
                }
            }
            guard currentRecordStillMatches(), stateLock.withLock({
                photoRecoveryBudget.reserve(recordName: request.recordID.recordName, tag: request.tag, now: Date())
            }) else { continue }
            remaining -= 1
            guard currentRecordStillMatches() else { break }
            do {
                let database = CKContainer(identifier: Self.containerIdentifier).privateCloudDatabase
                let result = try await database.records(for: [request.recordID], desiredKeys: Array(request.fields.keys))
                guard currentRecordStillMatches(),
                      let returned = try result[request.recordID]?.get(),
                      returned.recordID == request.recordID,
                      Self.permitsPhotoRecovery(expectedRecord: request.recordID.recordName, expectedTag: request.tag,
                        actualRecord: returned.recordID.recordName, actualTag: returned.recordChangeTag,
                        authorized: authorized()) else { continue }
                for (field, hash) in request.fields {
                    guard currentRecordStillMatches(), let asset = returned[field] as? CKAsset,
                          let url = asset.fileURL else { continue }
                    if Self.recoverMediaAsset(key: hash,
                        logicalPath: "icloud/\(request.recordID.recordName)/\(field)",
                        remoteURL: url, generation: generation, authEpoch: authEpoch,
                        authorized: currentRecordStillMatches,
                        commitAuthorized: { self.withPhotoRecoveryCommit(record: request.expectedRecord, scope: commitScope, commit: $0) }) {
                        Self.recordPhotoReady(key: hash, generation: generation, authEpoch: authEpoch, iCloudEpoch: iCloudEpoch)
                        recoveredAny = true
                    }
                }
            } catch {
                // Keep the exact failed version in the backoff table, and
                // keep all original local candidates. Normal sync retries.
                continue
            }
        }
        return recoveredAny
    }

    /// 镜像里的 asset 文件拷进内容缓存：字段名与 key 的对应见 attachAssets
    ///（image<i>/live<i> 按 images 位置对齐，video0/poster0 走 video 字段）。
    /// 回资产是否齐全（齐全才记扫描指纹，缺的下轮 pull 重试；
    /// 记录上根本没有 asset 字段的算齐全，asset 出现必随记录变更）。
    @discardableResult
    private func cacheAssets(for entry: Entry, record: CKRecord, generation: Int,
                             authEpoch: Int, iCloudEpoch: Int, authorized: () -> Bool,
                             commitAuthorized: (_ commit: () -> Bool) -> Bool,
                             onlyPhotoHashes: Set<String>?, missingPhotoFields: inout [String: String],
                             otherMediaComplete: inout Bool) -> Bool {
        var complete = true
        func store(assetField: String, key: String?) {
            guard let key, Self.isContentHash(key) else { return }
            if let onlyPhotoHashes,
               !assetField.hasPrefix("image") || !onlyPhotoHashes.contains(key) { return }
            let asset = record[assetField] as? CKAsset
            let logicalPath = "icloud/\(record.recordID.recordName)/\(assetField)"
            let recovered = Self.recoverMediaAsset(key: key, logicalPath: logicalPath,
                remoteURL: asset?.fileURL, generation: generation, authEpoch: authEpoch,
                authorized: authorized, commitAuthorized: commitAuthorized, onInstalled: {
                    if assetField.hasPrefix("image") || assetField.hasPrefix("live") {
                        Self.recordPhotoReady(key: key, generation: generation, authEpoch: authEpoch, iCloudEpoch: iCloudEpoch)
                    }
                })
            if recovered, assetField.hasPrefix("image"), onlyPhotoHashes?.contains(key) == true {
                Self.recordPhotoReady(key: key, generation: generation, authEpoch: authEpoch, iCloudEpoch: iCloudEpoch)
            }
            // A present asset whose bytes cannot be verified must not mark
            // the record scanned. A genuinely absent slot retains the
            // existing backfill policy; no new request or deletion is made.
            if !recovered, asset != nil {
                complete = false
                if assetField.hasPrefix("image") { missingPhotoFields[assetField] = key }
                else { otherMediaComplete = false }
            }
        }
        if let images = entry.images {
            // 生产 schema 的 asset 槽位只有 image0–11/live0–11（2026-12-18 部署），
            // 读侧与 attachAssets 同范围；第 13 张起走 EntryAttachment
            // 溢出独立记录（附件腿装入媒体缓存），本地原图不动。
            for (index, key) in images.prefix(12).enumerated() {
                store(assetField: "image\(index)", key: key)
                if let liveKey = entry.liveVideos?[key] {
                    store(assetField: "live\(index)", key: liveKey)
                }
            }
        }
        store(assetField: "video0", key: entry.videoKey)
        store(assetField: "poster0", key: entry.videoPosterKey)
        store(assetField: "voice0", key: entry.voiceKey)
        return complete
    }

    private func mirrorEntries(admitting: Bool = false, onInvalidSong: () -> Void = {}) throws -> [Entry] {
        let records = stateLock.withLock { Array(mirror.values) }
        var localById: [String: Entry] = [:]
        for entry in BearyEntrySyncStore.loadReadableEntries(accountId: accountId) ?? [] {
            if let id = entry.id { localById[id] = entry }
        }
        var entries = try Self.validatedEntries(records: records, localById: localById,
                                         accountId: accountId, admitting: admitting)
        if admitting && BearyCloudKitRecord.songSchemaVerified {
            let excluded = stateLock.withLock { Set(trashMirror.keys).union(purgeMirror.keys) }
            let byID = Dictionary(grouping: records, by: { $0.recordID.recordName })
            let candidates = Set(records.compactMap { record -> String? in
                guard record["songMetadata"] != nil else { return nil }
                return entryId(from: record.recordID)
            })
            guard let physical = BearyEntrySyncStore.cloudSongParents(accountId: accountId, ids: candidates)
            else { throw URLError(.cannotOpenFile) }
            let parents = Dictionary(grouping: physical, by: { $0.id ?? "" })
            for i in entries.indices {
                entries[i].songMetadata = nil
                let row = entries[i]
                guard let id = row.id, candidates.contains(id), !excluded.contains(id),
                      BearyDiarySongSync.admits(row, accountId: accountId),
                      let matches = byID[BearyCloudKitRecord.entryRecordName(entryId: id)],
                      matches.count == 1, let record = matches.first,
                      record.recordID == recordID(for: id), !BearyCloudKitRecord.hasEncryptedPayload(record),
                      let decoded = BearyCloudKitRecord.entry(from: record),
                      decoded.id == id, decoded.createdAt == row.createdAt else { continue }
                if let local = parents[id] {
                    guard local.count == 1, BearyDiarySongSync.admits(local[0], accountId: accountId),
                          local[0].createdAt == row.createdAt else { continue }
                }
                switch BearyCloudKitRecord.songVersion(record) {
                case .valid(let version): entries[i].songMetadata = version
                case .invalid: onInvalidSong()
                case .absent: break
                }
            }
        }
        // purge 恒胜纵深防御：墓碑在册的篇不进拉回集
        // （zone 旧副本删掉前也不复活）。
        let purgedIds = BearyTombstoneStore.ids(.purge, accountId: accountId)
        guard !purgedIds.isEmpty else { return entries }
        return entries.filter { entry in
            guard let id = entry.id else { return true }
            return !purgedIds.contains(id)
        }
    }

    /// 镜像记录逐条校验：翻不出／id 与 recordName 对不上即坏条目。
    /// 前 3 轮抛解码错整轮失败（不进收尾、本机不动）；第 4 轮起
    /// 隔离——本机副本（如有）作保留篇并入，其余照常返回。坏记录
    /// 不删不覆盖，指纹取 recordChangeTag，每轮复检。
    static func validatedEntries(records: [CKRecord], localById: [String: Entry],
                                 accountId: Int, admitting: Bool = false) throws -> [Entry] {
        let sortedRecords = records.sorted { $0.recordID.recordName < $1.recordID.recordName }
        func expectedId(of record: CKRecord) -> String {
            let name = record.recordID.recordName
            return name.hasPrefix("entry-") ? String(name.dropFirst("entry-".count)) : name
        }
        BearySyncDecodeQuarantine.prune(accountId: accountId, road: "icloud", leg: "diary",
                                        liveIds: Set(sortedRecords.map { expectedId(of: $0) }))
        var entries: [Entry] = []
        for record in sortedRecords {
            let id = expectedId(of: record)
            guard let entry = BearyCloudKitRecord.entry(from: record), entry.id == id else {
                let quarantined = BearySyncDecodeQuarantine.recordFailure(
                    accountId: accountId, road: "icloud", leg: "diary",
                    id: id, fingerprint: record.recordChangeTag ?? "")
                guard quarantined else {
                    throw BearySyncDecodeQuarantine.decodingError(
                        road: "icloud", leg: "diary", id: id)
                }
                BearyLog.debug(tag: "BearyCloudKitSync", "diary item %@ undecodable, quarantined; local copy preserved", id)
                if let local = localById[id] {
                    entries.append(local)
                }
                continue
            }
            BearySyncDecodeQuarantine.clear(accountId: accountId, road: "icloud",
                                            leg: "diary", id: id)
            entries.append(admitting ? try BearyEntrySyncStore.admittedReplica(entry, account: accountId) : entry)
        }
        return entries.sorted {
            let leftCreated = $0.createdAt ?? 0
            let rightCreated = $1.createdAt ?? 0
            if leftCreated != rightCreated { return leftCreated > rightCreated }
            return ($0.id ?? "") > ($1.id ?? "")
        }
    }

    /// 收藏镜像逐条校验：同日记腿口径。残缺收藏集虽不删本机收藏
    /// （合并是并集），但坏掉的取消收藏墓碑被丢弃会让收藏复活，
    /// 故同样整轮失败／隔离保留本机记录，不静默丢弃。
    static func validatedBookmarks(records: [CKRecord],
                                   localById: [String: BearyBookmarkSyncRecord],
                                   accountId: Int) throws -> [BearyBookmarkSyncRecord] {
        let sortedRecords = records.sorted { $0.recordID.recordName < $1.recordID.recordName }
        func expectedId(of record: CKRecord) -> String {
            let name = record.recordID.recordName
            return name.hasPrefix("bookmark-") ? String(name.dropFirst("bookmark-".count)) : name
        }
        BearySyncDecodeQuarantine.prune(accountId: accountId, road: "icloud", leg: "bookmark",
                                        liveIds: Set(sortedRecords.map { expectedId(of: $0) }))
        var bookmarks: [BearyBookmarkSyncRecord] = []
        for record in sortedRecords {
            let id = expectedId(of: record)
            guard let bookmark = BearyCloudKitRecord.bookmark(from: record),
                  bookmark.entryId == id else {
                let quarantined = BearySyncDecodeQuarantine.recordFailure(
                    accountId: accountId, road: "icloud", leg: "bookmark",
                    id: id, fingerprint: record.recordChangeTag ?? "")
                guard quarantined else {
                    throw BearySyncDecodeQuarantine.decodingError(
                        road: "icloud", leg: "bookmark", id: id)
                }
                BearyLog.debug(tag: "BearyCloudKitSync", "bookmark item %@ undecodable, quarantined; local copy preserved", id)
                if let local = localById[id] {
                    bookmarks.append(local)
                }
                continue
            }
            BearySyncDecodeQuarantine.clear(accountId: accountId, road: "icloud",
                                            leg: "bookmark", id: id)
            bookmarks.append(bookmark)
        }
        return bookmarks
    }

    // Historical wire fixtures only. No transport invokes these merge helpers.
    /// 设置镜像逐条校验：同收藏腿口径。白名单外的键（新版 App
    /// 先写的键、或本机安全键被误写上云）直接跳过不应用、不隔离
    /// ——它不是坏记录，隔离只会把整腿卡死；key 字段与 recordName
    /// 对不上／字段缺失才是坏记录，前 3 轮整腿失败、第 4 轮隔离
    /// 保留本机值，不静默丢弃（丢弃会让对端新值永远到不了本机，
    /// 且本机旧值可能反推覆盖）。
    static func validatedSettings(records: [CKRecord],
                                  localByKey: [String: BearySettingsSyncEntry],
                                  accountId: Int) throws -> [BearySettingsSyncEntry] {
        let sortedRecords = records.sorted { $0.recordID.recordName < $1.recordID.recordName }
        func expectedKey(of record: CKRecord) -> String {
            let name = record.recordID.recordName
            return name.hasPrefix("setting-") ? String(name.dropFirst("setting-".count)) : name
        }
        BearySyncDecodeQuarantine.prune(accountId: accountId, road: "icloud", leg: "settings",
                                        liveIds: Set(sortedRecords.map { expectedKey(of: $0) }))
        var settings: [BearySettingsSyncEntry] = []
        for record in sortedRecords {
            let key = expectedKey(of: record)
            guard BearySettingsSyncKeys.isSyncable(key) else { continue }
            guard let setting = BearyCloudKitRecord.setting(from: record),
                  setting.key == key else {
                let quarantined = BearySyncDecodeQuarantine.recordFailure(
                    accountId: accountId, road: "icloud", leg: "settings",
                    id: key, fingerprint: record.recordChangeTag ?? "")
                guard quarantined else {
                    throw BearySyncDecodeQuarantine.decodingError(
                        road: "icloud", leg: "settings", id: key)
                }
                BearyLog.debug(tag: "BearyCloudKitSync", "setting item %@ undecodable, quarantined; local copy preserved", key)
                if let local = localByKey[key] {
                    settings.append(local)
                }
                continue
            }
            BearySyncDecodeQuarantine.clear(accountId: accountId, road: "icloud",
                                            leg: "settings", id: key)
            settings.append(setting)
        }
        return settings
    }

    /// 设置推判定（纯函数，供单测）：本地打过戳（updatedAtMs > 0）
    /// 且比镜像新才推；镜像没有且本地打过戳才推。未打戳的本地
    /// 默认值永不推——首同步不拿默认值盖别的设备特意改过的值，
    /// 与 BearySettingsSyncMerge 的首同步口径一致。时间戳相等
    /// 不推（值不同时远端胜、调用方应用远端，全设备收敛）。
    static func shouldPushSetting(local: BearySettingsSyncEntry,
                                  remote: BearySettingsSyncEntry?) -> Bool {
        guard BearySettingsSyncKeys.isSyncable(local.key), local.updatedAtMs > 0 else { return false }
        guard let remote = remote else { return true }
        return local.updatedAtMs > remote.updatedAtMs
    }

    /// 墓碑推判定（纯函数，供单测）：本地 purgedAt 比镜像
    /// 新才就地更新推上去；镜像更新或相等时保留镜像版
    /// （合并取早，本地旧墓碑绝不盖掉远端新墓碑），镜像
    /// 解不出（remote 为 nil）时推本地版修复记录。zone
    /// 里 entry／trash 旧副本的删除不走此判定，无条件入队。
    static func shouldPushPurge(local: BearyPurgeSyncRecord,
                                remote: BearyPurgeSyncRecord?) -> Bool {
        guard let remote else { return true }
        return local.purgedAt > remote.purgedAt
    }

    /// 草稿镜像逐条校验：同收藏腿口径（坏记录前 3 轮整腿失败、
    /// 第 4 轮隔离保留本机记录，不静默丢弃——丢墓碑会复活已删草稿）。
    /// Shared mirror admission for push arbitration and remote confirmation.
    /// A malformed flag/payload or untagged record must stay quarantined,
    /// never be treated as a replaceable remote winner.
    static func verifiedDraftMirrorRecord(_ record: CKRecord, expectedId: String) -> BearyDraftSyncRecord? {
        guard !expectedId.isEmpty,
              record.recordID.recordName == BearyCloudKitRecord.draftRecordName(draftId: expectedId),
              let tag = record.recordChangeTag, !tag.isEmpty,
              let flag = record["deleted"] as? NSNumber,
              flag.doubleValue == 0 || flag.doubleValue == 1,
              let draft = BearyCloudKitRecord.draftRecord(from: record),
              draft.draftId == expectedId, draft.deleted == flag.intValue,
              draft.deleted == 1 || (draft.deleted == 0 && BearyDraftSync.draft(from: draft) != nil) else { return nil }
        return draft
    }

    static func validatedDrafts(records: [CKRecord],
                                localById: [String: BearyDraftSyncRecord],
                                accountId: Int) throws -> BearyDraftExchangeReceipt {
        let sortedRecords = records.sorted { $0.recordID.recordName < $1.recordID.recordName }
        func expectedId(of record: CKRecord) -> String {
            let name = record.recordID.recordName
            return name.hasPrefix("draft-") ? String(name.dropFirst("draft-".count)) : name
        }
        BearySyncDecodeQuarantine.prune(accountId: accountId, road: "icloud", leg: "draft",
                                        liveIds: Set(sortedRecords.map { expectedId(of: $0) }))
        var drafts: [BearyDraftSyncRecord] = []
        var confirmedRemote: [BearyDraftSyncRecord] = []
        for record in sortedRecords {
            let id = expectedId(of: record)
            guard let draft = verifiedDraftMirrorRecord(record, expectedId: id) else {
                let quarantined = BearySyncDecodeQuarantine.recordFailure(
                    accountId: accountId, road: "icloud", leg: "draft",
                    id: id, fingerprint: record.recordChangeTag ?? "")
                guard quarantined else {
                    throw BearySyncDecodeQuarantine.decodingError(
                        road: "icloud", leg: "draft", id: id)
                }
                BearyLog.debug(tag: "BearyCloudKitSync", "draft item %@ undecodable, quarantined; local copy preserved", id)
                if let local = localById[id] {
                    drafts.append(local)
                }
                continue
            }
            BearySyncDecodeQuarantine.clear(accountId: accountId, road: "icloud",
                                            leg: "draft", id: id)
            drafts.append(draft)
            // Only the fetched/saved SDK record (or its checkpoint mirror)
            // may confirm; a quarantine's local echo above may never do so.
            confirmedRemote.append(draft)
        }
        return BearyDraftExchangeReceipt(records: drafts, confirmedRemoteRecords: confirmedRemote)
    }

    /// 模板镜像逐条校验：同草稿腿隔离口径（坏记录前 3 轮
    /// 整腿失败、第 4 轮隔离不回显本地副本）。
    static func validatedTemplates(records: [CKRecord],
                                   accountId: Int) throws -> BearyTemplateSyncExchange {
        let sortedRecords = records.sorted { $0.recordID.recordName < $1.recordID.recordName }
        func expectedId(of record: CKRecord) -> String {
            let name = record.recordID.recordName
            return name.hasPrefix("template-") ? String(name.dropFirst("template-".count)) : name
        }
        BearySyncDecodeQuarantine.prune(accountId: accountId, road: "icloud", leg: "template",
                                        liveIds: Set(sortedRecords.map { expectedId(of: $0) }))
        var templates: [BearyTemplateSyncRecord] = []
        var complete = true
        for record in sortedRecords {
            let id = expectedId(of: record)
            guard let template = BearyCloudKitRecord.templateRecord(from: record),
                  template.templateId == id,
                  BearyTemplateSync.template(from: template) != nil else {
                let quarantined = BearySyncDecodeQuarantine.recordFailure(
                    accountId: accountId, road: "icloud", leg: "template",
                    id: id, fingerprint: record.recordChangeTag ?? "")
                guard quarantined else {
                    throw BearySyncDecodeQuarantine.decodingError(
                        road: "icloud", leg: "template", id: id)
                }
                BearyLog.debug(tag: "BearyCloudKitSync", "template item %@ undecodable, quarantined", id)
                complete = false
                continue
            }
            BearySyncDecodeQuarantine.clear(accountId: accountId, road: "icloud",
                                            leg: "template", id: id)
            templates.append(template)
        }
        return BearyTemplateSyncExchange(records: templates, isComplete: complete)
    }

    private func mirrorRecord(for entryId: String) -> CKRecord? {
        stateLock.withLock { mirror[entryId] }
    }

    // MARK: - 错误

    private static func noICloudError() -> NSError {
        NSError(domain: "BearyCloudKitSync", code: 0,
                userInfo: [NSLocalizedDescriptionKey: "iCloud account is not available"])
    }

    private static func isServerRecordChanged(_ error: Error) -> Bool {
        (error as? CKError)?.code == .serverRecordChanged
    }

    private static func isUnknownItem(_ error: Error) -> Bool {
        (error as? CKError)?.code == .unknownItem
    }

    /// CKError 统一分类：限流／空间满／附件缺失／部分失败／
    /// 断网各归各类（见 BearySyncFailure）；未登录、删区、
    /// serverRecordChanged、unknownItem 沿原有专门处理，
    /// 这里回 nil 不抢。partialFailure 逐条看子错误：子错误
    /// 里有空间满／限流／附件缺失时按更具体的类报（退避与
    /// 文案认真原因），failedEntryIds 恒带逐条失败的日记 id。
    static func syncFailure(from ckError: CKError) -> BearySyncFailure? {
        switch ckError.code {
        case .requestRateLimited, .serviceUnavailable, .zoneBusy:
            return BearySyncFailure(kind: .throttled,
                                    retryAfterSeconds: retryAfterSeconds(from: ckError))
        case .quotaExceeded:
            return BearySyncFailure(kind: .storageFull)
        case .assetFileNotFound, .assetFileModified:
            return BearySyncFailure(kind: .assetMissing)
        case .networkUnavailable, .networkFailure:
            return BearySyncFailure(kind: .unreachable)
        case .partialFailure:
            let partial = partialFailures(from: ckError)
            let entryIds = partial.compactMap { entryId(fromRecordName: $0.recordName) }
            // 子错误优先级：空间满停重试 > 限流退避 > 附件
            // 单条 > 纯部分失败。逐条 id 不丢，记账只记这几条。
            if partial.contains(where: { $0.error.code == .quotaExceeded }) {
                return BearySyncFailure(kind: .storageFull, failedEntryIds: entryIds)
            }
            let throttled = partial.filter {
                [.requestRateLimited, .serviceUnavailable, .zoneBusy].contains($0.error.code)
            }
            if !throttled.isEmpty {
                return BearySyncFailure(
                    kind: .throttled,
                    retryAfterSeconds: throttled.compactMap {
                        retryAfterSeconds(from: $0.error)
                    }.max() ?? retryAfterSeconds(from: ckError),
                    failedEntryIds: entryIds)
            }
            if partial.contains(where: {
                $0.error.code == .assetFileNotFound || $0.error.code == .assetFileModified
            }) {
                return BearySyncFailure(kind: .assetMissing, failedEntryIds: entryIds)
            }
            return BearySyncFailure(kind: .partial, failedEntryIds: entryIds)
        default:
            return nil
        }
    }

    /// 对端给的最小等待秒数（CKErrorRetryAfterKey）；无则 nil，
    /// 退避走本地指数口径。负值／非数当无。
    private static func retryAfterSeconds(from ckError: CKError) -> Double? {
        guard let seconds = (ckError.userInfo[CKErrorRetryAfterKey] as? NSNumber)?.doubleValue,
              seconds > 0 else { return nil }
        return seconds
    }

    /// partialFailure 的逐条子错误：键可能是 CKRecord.ID 或
    /// zone ID，只取 recordName 与 CKError 本身；形状对不上
    /// 的子项跳过，不编造 id。
    private static func partialFailures(
        from ckError: CKError
    ) -> [(recordName: String, error: CKError)] {
        guard let partial = ckError.partialErrorsByItemID else { return [] }
        return partial.compactMap { key, value in
            guard let subError = value as? CKError else { return nil }
            if let recordID = key.base as? CKRecord.ID {
                return (recordID.recordName, subError)
            }
            // zone 级子错误没有逐条 id：recordName 留空，
            // 分类仍认子错误种类（空间满／限流），记账
            // 不落全表。
            if key.base is CKRecordZone.ID {
                return ("", subError)
            }
            return nil
        }
    }

    /// recordName 还原日记 id（entry-<id>）；非日记记录回 nil。
    private static func entryId(fromRecordName recordName: String) -> String? {
        guard recordName.hasPrefix("entry-") else { return nil }
        let id = String(recordName.dropFirst("entry-".count))
        return id.isEmpty ? nil : id
    }

    private static func apiError(from error: Error) -> APIError {
        if let apiError = error as? APIError { return apiError }
        if let ckError = error as? CKError {
            switch ckError.code {
            case .notAuthenticated, .permissionFailure:
                return .authFailure(reason: "icloud", message: ckError.localizedDescription)
            default:
                if let failure = syncFailure(from: ckError) {
                    return .syncFailure(failure, underlying: ckError)
                }
                return .network(ckError)
            }
        }
        return .network(error)
    }
}


// MARK: - BearySyncTransport: 读

extension BearyCloudKitSync {

    func fetchEntries(
        scope: BearyAPI.Scope, limit: Int, before: Int?, beforeId: String?,
        since: Int?, sinceId: String?, vis: String?, forceRefresh: Bool,
        completion: @escaping (Result<EntryList, APIError>) -> Void
    ) {
        // scope / since / vis / forceRefresh 在 iCloud 路无意义（zone 里
        // 只有本人的日记；since 的增量由引擎的 fetchChanges 承担），
        // 与 LAN 忽略 since/vis/forceRefresh 同口径。
        let admission = DiaryBatchOwner(self)
        Task {
            do {
                // 分页后续页只切已拉完整的镜像：此前每页都整轮
                // 先推后拉（两次 fetchChanges＋一次 sendChanges），
                // 篇数一多一轮同步要跑几十次引擎往返，缝线长
                // 时间停在「正在同步」。续跑游标首拉时镜像未建
                // （didPullOnce 为假）仍走整轮，不回空页截断。
                var incomplete = false
                if before == nil || !stateLock.withLock({ didPullOnce }) {
                    try await pushThenPull()
                    if BearyCloudKitRecord.songSchemaVerified {
                        do { try await publishSongs() }
                        catch {
                            guard admission.current(self), !Task.isCancelled else { throw error }
                            incomplete = true
                        }
                    }
                }
                guard admission.current(self) else { throw URLError(.cancelled) }
                let all = try mirrorEntries(admitting: true) { incomplete = true }
                let clamped = max(1, min(BearySyncTransportDefaults.pageLimit, limit))
                let page: [Entry]
                if let before, let beforeId {
                    page = Array(all.filter { entry in
                        let created = entry.createdAt ?? 0
                        return created < before || (created == before && (entry.id ?? "") < beforeId)
                    }.prefix(clamped))
                } else {
                    page = Array(all.prefix(clamped))
                }
                guard admission.current(self) else { throw URLError(.cancelled) }
                completion(.success(EntryList(entries: page, mailboxCount: nil, trashCount: nil,
                                             tlCounts: nil, deliveredTotal: nil, recentPublished: nil,
                                             cloudSongIncomplete: incomplete)))
            } catch {
                completion(.failure(Self.apiError(from: error)))
            }
        }
    }

    func fetchEntry(id: String, completion: @escaping (Result<Entry, APIError>) -> Void) {
        let admission = DiaryBatchOwner(self)
        Task {
            do {
                try await pullLatest()
                guard let record = mirrorRecord(for: id) else {
                    completion(.failure(.notFound))
                    return
                }
                // 记录在却翻不出：报解码错，不冒充不存在（调用方会当已删）。
                guard let entry = BearyCloudKitRecord.entry(from: record), entry.id == id else {
                    completion(.failure(BearySyncDecodeQuarantine.decodingError(
                        road: "icloud", leg: "diary", id: id)))
                    return
                }
                guard admission.current(self) else { throw URLError(.cancelled) }
                completion(.success(try BearyEntrySyncStore.admittedReplica(entry, account: accountId)))
            } catch {
                completion(.failure(Self.apiError(from: error)))
            }
        }
    }

    func fetchTrash(before: String?, beforeId: String?, completion: @escaping (Result<TrashPage, APIError>) -> Void) {
        // iCloud 回收站腿（本地化批3 D）：先推后拉同收藏腿——
        // 本地回收站先推 TrashEntry 记录、彻底删除墓碑与已恢复
        // 篇的旧回收站记录删掉，再拉镜像回全集分页。任一步失败
        // 整轮失败，绝不回不完整集合（finishTrashRun 以拉取
        // 全集为准写盘，不完整会清本机回收站）。
        let admission = DiaryBatchOwner(self)
        Task {
            do {
                let items: [TrashItem]
                if before == nil || !stateLock.withLock({ didPullOnce }) {
                    items = try await pushThenPullTrash()
                } else {
                    // 后续页同日记腿：只切镜像，不再整轮先推后拉。
                    let purgeIds = BearyTombstoneStore.ids(.purge, accountId: accountId)
                    let records = stateLock.withLock { Array(trashMirror.values) }
                    var mirrored: [TrashItem] = []
                    for record in records {
                        guard let item = BearyCloudKitRecord.trashItem(from: record, verifyingIdentity: true) else {
                            throw APIError.network(NSError(
                                domain: "BearyCloudKitSync", code: 2,
                                userInfo: [NSLocalizedDescriptionKey: "trash record undecodable"]))
                        }
                        if !purgeIds.contains(item.id) { mirrored.append(item) }
                    }
                    items = mirrored
                }
                let sorted = items.sorted {
                    ($0.deletedAt ?? 0, $0.id) > ($1.deletedAt ?? 0, $1.id)
                }
                var page = sorted
                if let before, let beforeMs = Int(before), let beforeId {
                    page = sorted.filter {
                        ($0.deletedAt ?? 0, $0.id) < (beforeMs, beforeId)
                    }
                }
                guard admission.current(self),
                      let locals = BearyTrashSyncStore.rawPurgeItems(accountId: accountId) else { throw URLError(.cancelled) }
                let localByID = Dictionary(locals.map { ($0.id, BearyClockClamp.trashItem($0)) },
                                           uniquingKeysWith: { first, _ in first })
                let quoteProof = BearyEntrySync.diaryAdmission(accountId: accountId)
                let delivered = try page.prefix(50).map { incoming -> TrashItem in
                    var row = try BearyEntrySyncStore.admittedTrash(incoming, account: accountId)
                    if let local = localByID[incoming.id],
                       local.entrySnapshot?.quote != nil || local.entrySnapshot?.quoteId != nil,
                       incoming.entrySnapshot?.quote == nil {
                        // A failed proof cannot distinguish an echo from a
                        // replacement. Defer rather than erase local references.
                        guard let quoteProof, quoteProof.current else { throw URLError(.cancelled) }
                        if BearyCloudKitRecord.isTrashProjectionEcho(incoming, local: local, proof: quoteProof) {
                            row.projectedLegacySnapshot = true // existing local-only merge hint
                        }
                    }
                    return row
                }
                guard admission.current(self) else { throw URLError(.cancelled) }
                completion(.success(TrashPage(items: delivered, hasMore: page.count > 50)))
            } catch {
                completion(.failure(Self.apiError(from: error)))
            }
        }
    }

    private func pushThenPullTrash() async throws -> [TrashItem] {
        try await ensureEngine()
        try await pullLatest()
        try applyAndEnqueuePurges()
        let localTrash = BearyTrashSyncStore.loadAll(accountId: accountId) ?? []
        let localIds = Set(localTrash.map { $0.id })
        let quoteProof = BearyEntrySync.diaryAdmission(accountId: accountId)
        // 本地回收站推上云：仅只留本机不推；待同步篇同样可能
        // 已有远端副本，必须发回收站记录，与日记删除对账。
        for rawItem in localTrash where rawItem.isSyncable {
            // D24：本机存量未来条目推云前钳，不把未来值写回云端。
            let item = BearyClockClamp.trashItem(rawItem)
            if let existing = stateLock.withLock({ trashMirror[item.id] }) {
                // D24：比对用与解码一致的粘性钳后值，未来云端值
                // 不再挡住本机版推上去。
                let remoteDeletedAt = BearyClockClamp.clampMs(
                    (existing["deletedAt"] as? NSNumber)?.int64Value ?? 0,
                    kind: "trash", id: item.id, field: "deletedAt")
                if Int64(item.deletedAt ?? 0) >= remoteDeletedAt {
                    guard BearyCloudKitRecord.update(existing, withTrash: item, quoteProof: quoteProof) else {
                        throw URLError(.cannotDecodeContentData)
                    }
                    enqueueSave(existing)
                }
            } else if let record = BearyCloudKitRecord.record(forTrash: item, quoteProof: quoteProof) {
                enqueueSave(record)
            }
        }
        // 云上回收站记录本地已无：彻底删除墓碑或篇已恢复（本地
        // 日记在位）才删云记录；两者皆非（他端刚删、本机还没
        // 拉到）保留，拉回进本机回收站。
        let purgeIds = BearyTombstoneStore.ids(.purge, accountId: accountId)
        let localEntryIds = Set((BearyEntrySyncStore.loadReadableEntries(accountId: accountId) ?? [])
            .compactMap { $0.id })
        let mirrorIds = stateLock.withLock { Array(trashMirror.keys) }
        for entryId in mirrorIds where !localIds.contains(entryId) {
            if (purgeIds.contains(entryId) || localEntryIds.contains(entryId))
                && maySendDiaryDeletion(entryId: entryId, trashRecord: true) {
                enqueueDeleteTrash(entryId: entryId)
            }
        }
        try await sendPending()
        try await pullLatest()
        let records = stateLock.withLock { Array(trashMirror.values) }
        var items: [TrashItem] = []
        for record in records {
            guard let item = BearyCloudKitRecord.trashItem(from: record, verifyingIdentity: true) else {
                // 坏记录整轮失败，不回不完整集合清本机回收站。
                throw APIError.network(NSError(
                    domain: "BearyCloudKitSync", code: 2,
                    userInfo: [NSLocalizedDescriptionKey: "trash record undecodable"]))
            }
            if !purgeIds.contains(item.id) { items.append(item) }
        }
        // 本地刚推的若镜像还没回（发送成功 delegate 已更新
        // 镜像，正常在内），缺失时以本地版补齐，不回缺集。
        let returnedIds = Set(items.map { $0.id })
        for item in localTrash where item.isSyncable
        && !returnedIds.contains(item.id) && !purgeIds.contains(item.id) {
            items.append(item)
        }
        return items
    }

    private func enqueueDeleteTrash(entryId: String) {
        guard isLifecycleActive else { return }
        let id = CKRecord.ID(recordName: BearyCloudKitRecord.trashRecordName(entryId: entryId),
                             zoneID: BearyCloudKitRecord.zoneID())
        stateLock.withLock {
            pendingSaves.removeValue(forKey: id)
            pendingDeletes.insert(id)
            engine?.state.add(pendingRecordZoneChanges: [.deleteRecord(id)])
        }
    }

    /// 云端附件孤儿清理（专家审计 09 主要2）：篇已 purge／转
    /// 只留本机后，zone 里该篇的 EntryAttachment 记录（含
    /// CKAsset 字节）此前无人删，永久留在 iCloud。只删镜像
    /// 里确实存在的记录（从未上传的只留本机篇不发删除请求、
    /// 不泄露存在），待发保存一并摘掉。只入队不发送，发送
    /// 归调用方 sendPending。
    /// Existing whole-diary delete/restore intent and explicit purge stay
    /// separate from privacy revocation. An upload exclusion alone is never
    /// authority to remove an existing replica.
    // Internal so CoreTests can verify the real authorization decision without
    // creating an engine or making CloudKit calls.
    func maySendDiaryDeletion(entryId: String, trashRecord: Bool) -> Bool {
        if BearyTombstoneStore.ids(.purge, accountId: accountId).contains(entryId) { return true }
        guard let live = BearyEntrySyncStore.loadEntries(accountId: accountId, byIds: [entryId]),
              let trash = BearyTrashSyncStore.completeExportItems(accountId: accountId) else { return false }
        if let candidate = live.first(where: { $0.id == entryId }) {
            guard let committed = BearyEntrySyncStore.readCommittedEntry(accountId: accountId, candidate: candidate)
            else { return false }
            if committed.isDeviceOnly {
                return BearyEntrySync.accountMatchesCurrentUser(accountId)
                    && BearyPrivateReplicaSafety.localStatus(entryId: entryId, accountId: accountId) == .ready
            }
            // Ordinary live diary is not a deletion target; its stale trash
            // record may be removed only when the active copy exists.
            return committed.isSample || (trashRecord && !trash.contains { $0.id == entryId })
        }
        guard let item = trash.first(where: { $0.id == entryId }) else { return false }
        if item.isDeviceOnly {
            return BearyEntrySync.accountMatchesCurrentUser(accountId)
                && BearyPrivateReplicaSafety.localStatus(entryId: entryId, accountId: accountId) == .ready
        }
        // Moving a normal diary to trash preserves its snapshot and removes
        // only the live remote record; the trash record itself stays.
        return !trashRecord
    }

    private func mayRemoveAttachmentReplica(_ record: BearyAttachmentSyncRecord,
                                            purged: Set<String>, verifiedPrivate: Bool) -> Bool {
        if purged.contains(record.entryId) { return true }
        guard verifiedPrivate else { return false }
        if record.deleted != 0 { return true }
        // Unknown/newer peer attachment bytes are not proven by diary metadata.
        let local = BearyDiaryAttachmentStore.presentByteURL(record, accountId: accountId)
        return BearyPrivateReplicaSafety.verifiedFile(local, expectedHash: record.contentHash)
    }

    private func enqueueDeleteAttachments(entryIds: Set<String>) {
        guard isLifecycleActive else { return }
        guard !entryIds.isEmpty else { return }
        let purged = BearyTombstoneStore.ids(.purge, accountId: accountId)
        let verified = Set(entryIds.filter {
            !purged.contains($0) && BearyEntrySync.accountMatchesCurrentUser(accountId)
                && BearyPrivateReplicaSafety.localStatus(entryId: $0, accountId: accountId) == .ready
        })
        let records = stateLock.withLock { Array(attachmentMirror.values) }
        var ids: [CKRecord.ID] = []
        for record in records {
            guard let decoded = BearyCloudKitRecord.attachment(from: record),
                  BearyCloudKitRecord.acceptsLibraryRow(decoded, account: accountId),
                  entryIds.contains(decoded.entryId),
                  mayRemoveAttachmentReplica(decoded, purged: purged,
                                             verifiedPrivate: verified.contains(decoded.entryId)) else { continue }
            ids.append(record.recordID)
        }
        guard !ids.isEmpty else { return }
        stateLock.withLock {
            for id in ids {
                pendingSaves.removeValue(forKey: id)
                pendingDeletes.insert(id)
            }
            engine?.state.add(pendingRecordZoneChanges: ids.map { .deleteRecord($0) })
        }
    }

    /// 镜像墓碑全集。字段坏的记录由 purge(from:) 用
    /// recordName 兜底构造，不丢 id（丢墓碑＝副本复活）。
    private func mirrorPurges() -> [BearyPurgeSyncRecord] {
        stateLock.withLock { Array(purgeMirror.values) }
            .compactMap { BearyCloudKitRecord.purge(from: $0) }
    }

    /// 推前先拉墓碑（2026-12-20 严重2）：镜像墓碑先落本机
    /// （记墓碑删本地活篇/回收站/附件，恒胜离线编辑），
    /// 本机墓碑再推 EntryPurge 记录并删 zone 里的 entry/
    /// trash 旧副本。调用方已 pullLatest 建镜像；本方法只
    /// 入队不发送，发送归调用方的 sendPending。
    private func commitPeerPurges(_ records: [BearyPurgeSyncRecord]) throws {
        guard !records.isEmpty else { return }
        let admission = BearyTombstonePropagation.CleanupAdmission.capture(accountId, scope: .transport)
        let owner = DiaryBatchOwner(self)
        let ok = BearyEntrySync.shared.runDiaryDiskWriteSync(accountId: accountId) {
            BearyLocalClearDurableState.withLocalMutation(owner.mutation) {
                owner.current(self) && BearyTombstonePropagation.applyRemotePurgesConfirmed(records, accountId: accountId, admission: admission, current: { owner.current(self) }) != nil
            } ?? false
        }
        guard ok else { throw URLError(.cannotWriteToFile) }
    }

    private func applyAndEnqueuePurges() throws {
        try commitPeerPurges(mirrorPurges())
        for purge in BearyTombstoneStore.purgeRecords(accountId: accountId) {
            if let existing = stateLock.withLock({ purgeMirror[purge.entryId] }) {
                // 只本地更新（或镜像解不出）才更新推上去；
                // 镜像更新／相等保留镜像版，不拿本地旧墓碑
                // 盖远端。旧副本删除在下面无条件入队，不被
                // 这里的判定跳过。
                if Self.shouldPushPurge(
                    local: purge,
                    remote: BearyCloudKitRecord.purge(from: existing)) {
                    BearyCloudKitRecord.update(existing, withPurge: purge)
                    enqueueSave(existing)
                }
            } else if let record = BearyCloudKitRecord.record(forPurge: purge) {
                enqueueSave(record)
            }
            if mirrorRecord(for: purge.entryId) != nil {
                enqueueDelete(entryId: purge.entryId)
            }
            if stateLock.withLock({ trashMirror[purge.entryId] }) != nil {
                enqueueDeleteTrash(entryId: purge.entryId)
            }
        }
        // purge 篇的云端附件记录一并删（09 主要2），不留孤儿字节。
        enqueueDeleteAttachments(entryIds: Set(
            BearyTombstoneStore.purgeRecords(accountId: accountId)
                .map { $0.entryId }))
    }

    func syncPurges(_ local: [BearyPurgeSyncRecord],
                    completion: @escaping (Result<[BearyPurgeSyncRecord], APIError>) -> Void) {
        Task {
            do {
                try await ensureEngine()
                try await pullLatest()
                // 入参可能是局域网对端墓碑全集：走传播版，
                // 记墓碑的同时删本地活篇／回收站／附件，
                // 只记不删会留副本日后推回复活。
                try commitPeerPurges(local)
                try applyAndEnqueuePurges()
                try await sendPending()
                try await pullLatest()
                completion(.success(BearyPurgeSyncRecord.merge(
                    local: BearyTombstoneStore.purgeRecords(accountId: accountId),
                    remote: mirrorPurges())))
            } catch {
                completion(.failure(Self.apiError(from: error)))
            }
        }
    }

    /// 附件交换（2026-12-20 严重3）：先拉镜像并落缺失
    /// 字节（asset 解密/验哈希装入附件目录），合并集算出
    /// 后推本地胜出项（字节挂 asset，旧密文同媒体腿），
    /// 再拉回合并集。墓碑不挂 asset。整轮在附件腿在途
    /// 期间组合态停同步中，大附件只同步条显进度。
    func syncAttachments(_ inventory: BearyDiaryAttachmentStore.TransportInventory,
                         completion: @escaping (Result<[BearyAttachmentSyncRecord], APIError>) -> Void) {
        let publishable = BearyDiaryAttachmentStore.transportRows(inventory.records,
            format: DiaryStamp.enabled ? BearyDiaryAttachmentStore.shelfFormat : nil)
        Task {
            do {
                guard inventory.account == accountId, inventory.current else { throw URLError(.cancelled) }
                let local = inventory.records
                try await ensureEngine()
                try await pullLatest()
                guard inventory.current else { throw URLError(.cancelled) }
                let remote = try stateLock.withLock { Array(attachmentMirror.values) }
                    .compactMap { try BearyCloudKitRecord.scopedAttachment($0, account: accountId) }
                guard (publishable + remote).allSatisfy({ BearyCloudKitRecord.acceptsLibraryRow($0, account: accountId) })
                else { throw URLError(.cannotOpenFile) }
                // 拉完现算排除集：kick 后改只留本机的篇不装
                // 字节、不推记录；算不出失败关闭整腿。
                guard let excluded = BearyEntrySync
                    .syncExcludedEntryIds(accountId: accountId)
                else {
                    throw URLError(.cannotWriteToFile)
                }
                let merged = BearyAttachmentSyncRecord.merge(
                    local: publishable.filter {
                        !excluded.contains($0.entryId)
                    },
                    remote: remote.filter {
                        !excluded.contains($0.entryId)
                    })
                // 排除集（只留本机／本地独有／已 purge）篇的云端
                // 附件记录删掉（09 主要2）：此前只过滤不删，字节
                // 永久留在 zone。只删镜像已有记录。
                enqueueDeleteAttachments(entryIds: excluded)
                // 落远端字节：合并后仍活、本机缺字节的项。
                let missing = BearyDiaryAttachmentStore.missingByteRecords(
                    merged, accountId: accountId)
                for record in missing {
                    let gate = BearyPaths.restoreAdmission
                    guard gate.beginAttachmentRead(matching: inventory.revision) != nil else {
                        throw URLError(.cancelled)
                    }
                    defer { gate.endAttachmentRead() }
                    guard inventory.current else { throw URLError(.cancelled) }
                    guard let ckRecord = stateLock.withLock(
                            { attachmentMirror[record.attachmentId] })
                    else { continue }
                    // 冷启动恢复镜像的 asset 临时文件已死时读
                    // pullLatest 暂存的字节（检查点推进前落稳）。
                    let stagedURL = Self.stagedMirrorAssetURL(
                        kind: Self.stagingKind(record, account: accountId), hash: record.contentHash)
                    guard let fileURL = (ckRecord["asset"] as? CKAsset)?
                            .fileURL.flatMap({
                                FileManager.default.fileExists(
                                    atPath: $0.path) ? $0 : nil
                            })
                        ?? (FileManager.default.fileExists(
                                atPath: stagedURL.path) ? stagedURL : nil)
                    else { continue }
                    if BearySyncEncryption.isEncryptedFile(at: fileURL) {
                        let plainURL = BearyPaths.temporary
                            .appendingPathComponent(
                                "beary-enc-\(UUID().uuidString)")
                        defer { try? FileManager.default.removeItem(at: plainURL) }
                        let logicalPath = "icloud/\(ckRecord.recordID.recordName)/asset"
                        guard (try? BearySyncEncryption.decryptFileIfEncrypted(
                            at: fileURL, to: plainURL,
                            logicalPath: logicalPath)) != nil else { continue }
                        _ = BearyDiaryAttachmentStore.installAttachmentFile(
                            from: plainURL, record: record,
                            accountId: accountId)
                    } else {
                        _ = BearyDiaryAttachmentStore.installAttachmentFile(
                            from: fileURL, record: record,
                            accountId: accountId)
                    }
                }
                // 推本地胜出项：镜像没有、或本地更新、或镜像
                // 缺 asset 而本机有字节。
                let remoteById = Dictionary(
                    remote.map { ($0.attachmentId, $0) },
                    uniquingKeysWith: { first, _ in first })
                // 先组包后入队：任一 live 项本机有字节却挂不上
                // asset（加密失败）整轮失败，一条都不入队、不报
                // 成功，免得 metadata 先上云、字节永远补不回。
                var toSave: [CKRecord] = []
                for record in merged {
                    let remoteRecord = remoteById[record.attachmentId]
                    // 合并胜出与镜像不一致即推（含同毫秒
                    // tie-break 胜出：只比 updatedAt 会让
                    // 胜出版永远推不上去、云端不收敛）。
                    let localWins = record != remoteRecord
                    let existing = stateLock.withLock(
                        { attachmentMirror[record.attachmentId] })
                    // 回填只限与远端同版本（合并胜出即远端本身：
                    // 同 updatedAt/同哈希/未删）：远端更新或墓碑
                    // 时绝不借 needsAsset 把本地旧字段写回复活，
                    // 回填也只补 asset、不改任何字段（见下）。
                    let needsAsset = record.deleted == 0 && local.contains(record)
                        && remoteRecord == record
                        && (existing?["asset"] as? CKAsset) == nil
                    // 墓碑仍挂旧 asset（存量坏记录）也要入队
                    // 清掉，墓碑不挂字节。
                    let needsAssetClear = record.deleted != 0
                        && (existing?["asset"] as? CKAsset) != nil
                    guard localWins || needsAsset || needsAssetClear
                    else { continue }
                    let ckRecord: CKRecord
                    if let existing,
                       let copy = existing.copy() as? CKRecord {
                        // 改拷贝不改镜像引用：保存失败镜像
                        // 不脏，下轮仍按远端真值判定重推；
                        // 镜像只在远端确认后由事件更新。
                        // 非本地胜出（纯回填 asset／清墓碑
                        // asset）不重写字段，只动 asset。
                        if localWins {
                            BearyCloudKitRecord.update(
                                copy, withAttachment: record)
                        }
                        ckRecord = copy
                    } else if let created = BearyCloudKitRecord.record(
                        forAttachment: record) {
                        ckRecord = created
                    } else {
                        continue
                    }
                    if record.deleted != 0 {
                        ckRecord["asset"] = nil
                    }
                    let staged: BearyEditorPreparedFile?
                    if record.deleted == 0 {
                        guard let copy = inventory.stage(record, authorized: { self.isLifecycleActive }),
                              let uploadURL = copy.temporary else { throw URLError(.cannotWriteToFile) }
                        staged = copy
                        ckRecord["asset"] = CKAsset(fileURL: uploadURL)
                    } else {
                        staged = nil
                    }
                    let permit = AttachmentPermit(inventory, record, staged)
                    guard permit.accepts(ckRecord) else { throw URLError(.cancelled) }
                    objc_setAssociatedObject(ckRecord, Self.attachmentContext, permit, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
                    toSave.append(ckRecord)
                }
                guard inventory.current else { throw URLError(.cancelled) }
                for ckRecord in toSave { enqueueSave(ckRecord) }
                // 发送前最后现算排除集：组包/加密飞行期改
                // 只留本机的篇摘掉待发，字节与记录都不出；
                // 算不出失败关闭（待发保留，下轮重算）。
                guard let excludedBeforeSend = BearyEntrySync
                    .syncExcludedEntryIds(accountId: accountId)
                else {
                    throw URLError(.cannotWriteToFile)
                }
                let droppedIds = merged.filter {
                    excludedBeforeSend.contains($0.entryId)
                }.map {
                    CKRecord.ID(
                        recordName: BearyCloudKitRecord
                            .attachmentRecordName(
                                attachmentId: $0.attachmentId),
                        zoneID: BearyCloudKitRecord.zoneID())
                }
                if !droppedIds.isEmpty {
                    stateLock.withLock {
                        for id in droppedIds {
                            pendingSaves.removeValue(forKey: id)
                        }
                        engine?.state.remove(
                            pendingRecordZoneChanges:
                                droppedIds.map { .saveRecord($0) })
                    }
                }
                // 发送前新排除的篇同样删云端附件记录（飞行期转
                // 只留本机），与上面摘待发同批发送。
                enqueueDeleteAttachments(entryIds: excludedBeforeSend)
                guard inventory.current else { throw URLError(.cancelled) }
                try await sendPending()
                try await pullLatest()
                let finalRemote = try stateLock.withLock {
                    Array(attachmentMirror.values)
                }.compactMap { try BearyCloudKitRecord.scopedAttachment($0, account: accountId) }
                    .filter { !excludedBeforeSend.contains($0.entryId) }
                guard finalRemote.allSatisfy({ BearyCloudKitRecord.acceptsLibraryRow($0, account: accountId) })
                else { throw URLError(.cannotOpenFile) }
                let finalMerged = BearyAttachmentSyncRecord.merge(
                    local: merged.filter {
                        !excludedBeforeSend.contains($0.entryId)
                    }, remote: finalRemote)
                // 假成功堵漏（09 主要5）：装字节失败（asset 缺失/
                // 解密失败/哈希不符）此前吞掉照常 success，调用方
                // 记本启动已同步、附件永久缺字节还显已同步。终态
                // 复算缺字节，仍缺即整腿失败，下轮 kick 重试。
                let stillMissing = BearyDiaryAttachmentStore
                    .missingByteRecords(finalMerged, accountId: accountId)
                guard inventory.current, stillMissing.isEmpty,
                      toSave.allSatisfy({ outgoing in
                          guard let row = BearyCloudKitRecord.attachment(from: outgoing) else { return false }
                          return finalRemote.contains(row) && stateLock.withLock {
                              pendingSaves[outgoing.recordID] == nil &&
                              (row.deleted != 0 || attachmentMirror[row.attachmentId]?["asset"] as? CKAsset != nil)
                          }
                      }) else {
                    throw URLError(.cannotWriteToFile)
                }
                completion(.success(finalMerged))
            } catch {
                completion(.failure(Self.apiError(from: error)))
            }
        }
    }

    /// 先推后拉（本方法的核心不变量）：
    /// ① 拉一次建镜像（首次全量）；② 本机有、云上没有或本机更新的篇入队；
    /// ③ 本机回收站里的 id 若还在镜像里，入队删 zone 记录（删篇的传播）；
    /// ④ 发掉——失败即整轮失败，不进 finalize（本地数据不动）；
    /// ⑤ 再拉一次，拿发完后的最新态。
    /// 只拉不推会在 finishDiaryRun 把没推过的本机日记当已删处理，所以
    /// 推是必需的。
    private func pushThenPull() async throws {
        try await ensureEngine()
        try await pullLatest()
        // 推前先拉墓碑：离线编辑遇墓碑先删本地，不进待推集。
        try applyAndEnqueuePurges()
        // 推阶段读可读快照不用全量完整性口径（140 止血）：待同步篇
        // 使总数与标记对不上时 loadAllEntries 恒 nil，推阶段失明、
        // 本机新版（历史迁移哈希版）推不出去，随后拉回旧版盖回。
        // 本文件其余读本地处同口径（子集只少推／少删，不误删）。
        let local = BearyEntrySyncStore.loadReadableEntries(accountId: accountId) ?? []
        for rawEntry in local {
            // D24：本机存量未来篇推云前钳，不把未来值写回云端。
            let entry = BearyClockClamp.entry(rawEntry)
            guard let entryId = entry.id, !entryId.isEmpty else { continue }
            if let remote = mirrorRecord(for: entryId) {
                // D24：比对用与解码一致的粘性钳后值。
                let remoteUpdated = BearyClockClamp.clampMs(
                    (remote["updatedAt"] as? NSNumber)?.int64Value ?? 0,
                    kind: "entry", id: entryId, field: "updatedAt")
                let localUpdated = Int64(entry.updatedAt ?? entry.createdAt ?? 0)
                if localUpdated > remoteUpdated {
                    guard let record = recordForPublish(entry: entry) else { continue }
                    enqueueSave(record)
                } else if localUpdated == remoteUpdated,
                          let remoteEntry = BearyCloudKitRecord.entry(from: remote) {
                    // 同戳真差异（同步字段指纹不同且本地 tie-break
                    // 胜）：不重推则 mergeDayPage 恒保留本地、
                    // localOrigin 永不清，待同步死锁。bump 1ms
                    // 推一次，拉回后远端严格更新、标记清除；
                    // 指纹已只算同步字段，落稳后同指纹不再重推，
                    // 不乒乓。远端胜时不推，拉回版收敛。
                    let localFingerprint = BearyEntrySyncStore.contentFingerprint(entry)
                    let remoteFingerprint = BearyEntrySyncStore.contentFingerprint(remoteEntry)
                    if localFingerprint > remoteFingerprint {
                        var bumped = entry
                        bumped.updatedAt = Int(remoteUpdated) + 1
                        guard let record = recordForPublish(entry: bumped) else { continue }
                        enqueueSave(record)
                    }
                }
            } else {
                guard let record = recordForPublish(entry: entry) else { continue }
                enqueueSave(record)
            }
        }
        let trash = BearyTrashSyncStore.loadAll(accountId: accountId) ?? []
        for item in trash where mirrorRecord(for: item.id) != nil {
            guard maySendDiaryDeletion(entryId: item.id, trashRecord: false) else { continue }
            enqueueDelete(entryId: item.id)
        }
        // 彻底删除墓碑：回收站条目已删，靠 purge 记录继续删 zone
        // 旧副本（每轮推阶段重试，删掉为止；记录本身不清）。
        for entryId in BearyTombstoneStore.ids(.purge, accountId: accountId)
        where mirrorRecord(for: entryId) != nil {
            enqueueDelete(entryId: entryId)
        }
        // 只留本机篇的 zone 副本待删：转换时没删掉的（离线等），同步
        // 轮次在这里兜底删。recordForPublish 只拦不推，旧记录不删就
        // 一直留在 iCloud、其他设备照常可见。
        for entry in local where entry.isDeviceOnly {
            if let entryId = entry.id, mirrorRecord(for: entryId) != nil,
               maySendDiaryDeletion(entryId: entryId, trashRecord: false) {
                enqueueDelete(entryId: entryId)
            }
        }
        // 只留本机篇的云端附件记录同批删（09 主要2）。
        enqueueDeleteAttachments(entryIds: Set(
            local.filter { $0.isDeviceOnly }.compactMap { $0.id }))
        // 示例篇已推上云的存量副本同批删 zone 记录（08 R2），
        // 不再扩散到其他设备；本机示例篇本身保留展示。
        for entry in local where entry.isSample {
            if let entryId = entry.id, mirrorRecord(for: entryId) != nil {
                enqueueDelete(entryId: entryId)
            }
        }
        try await sendPending()
        try await pullLatest()
    }

    // The sidecar is durable. Never put a song-only change in the body
    // outbox: replaying it from a stale local day could overwrite newer text.
    private func cloudSongs() throws -> [String: Entry] {
        guard let ids = BearyPublishedSongStore.syncRecordIDs(),
              let local = BearyEntrySyncStore.cloudSongParents(accountId: accountId, ids: ids),
              let rows = BearyEntrySyncStore.songSyncRows(local, accountId: accountId,
                                                         forCloudPage: true) else {
            throw URLError(.cannotOpenFile)
        }
        var result: [String: Entry] = [:]
        for row in rows where row.songMetadata != nil {
            if let id = row.id { result[id] = row }
        }
        return result
    }

    private func publishSongs() async throws {
        let owner = DiaryBatchOwner(self)
        guard owner.current(self) else { throw URLError(.cancelled) }
        var changes: [CKRecord.ID: CKRecord] = [:]
        var incomplete = false
        for (id, row) in try cloudSongs() {
            // A deliberate privacy or deletion exclusion isn't a failed upload.
            if stateLock.withLock({ trashMirror[id] != nil || purgeMirror[id] != nil }) { continue }
            guard let value = row.songMetadata, value.isValid,
                  let remote = mirrorRecord(for: id), remote.recordID == recordID(for: id),
                  remote.recordChangeTag != nil, !BearyCloudKitRecord.hasEncryptedPayload(remote),
                  let parent = BearyCloudKitRecord.entry(from: remote), parent.id == id else {
                incomplete = true
                continue
            }
            guard parent.isContentExposable else { continue }
            guard parent.createdAt == row.createdAt else {
                incomplete = true
                continue
            }
            switch BearyCloudKitRecord.songVersion(remote) {
            case .absent: break
            case .invalid: incomplete = true; continue
            case .valid(let other):
                if value.counter == other.counter && value.operation == other.operation && value != other {
                    incomplete = true
                }
                guard value.outranks(other) else { continue }
            }
            guard let copy = remote.copy() as? CKRecord else { throw URLError(.cannotCreateFile) }
            copy["songMetadata"] = try JSONEncoder().encode(value) as CKRecordValue
            changes[copy.recordID] = copy
        }
        guard !changes.isEmpty else {
            if incomplete { throw URLError(.badServerResponse) }
            return
        }
        guard owner.current(self) else { throw URLError(.cancelled) }
        do {
            try await sendPending(songs: changes, songOwner: owner)
        } catch {
            // Do not install an unverified serverRecord or replay this copy.
            if Self.isServerRecordChanged(error), owner.current(self) {
                try await pullLatest()
            }
            throw error
        }
        try await pullLatest()
        guard owner.current(self) else { throw URLError(.cancelled) }
        for (key, sent) in changes {
            guard let id = entryId(from: key), let current = mirrorRecord(for: id),
                  case .valid(let expected) = BearyCloudKitRecord.songVersion(sent)
            else { throw URLError(.badServerResponse) }
            guard case .valid(let actual) = BearyCloudKitRecord.songVersion(current),
                  actual == expected || actual.outranks(expected) else {
                incomplete = true
                continue
            }
        }
        if incomplete { throw URLError(.badServerResponse) }
    }

    private func songsCurrent(_ records: [CKRecord.ID: CKRecord]) -> Bool {
        guard !records.isEmpty else { return true }
        guard BearyCloudKitRecord.songSchemaVerified, let rows = try? cloudSongs() else { return false }
        return records.allSatisfy { key, record in
            guard let id = entryId(from: key), let row = rows[id],
                  case .valid(let value) = BearyCloudKitRecord.songVersion(record),
                  value == row.songMetadata,
                  let parent = BearyCloudKitRecord.entry(from: record),
                  parent.id == id, parent.createdAt == row.createdAt else { return false }
            return stateLock.withLock {
                pendingSaves[key] === record && !pendingDeletes.contains(key) &&
                    mirror[id]?.recordChangeTag == record.recordChangeTag &&
                    trashMirror[id] == nil && purgeMirror[id] == nil
            }
        }
    }
}

// MARK: - BearySyncTransport: 收藏

extension BearyCloudKitSync {

    func syncBookmarks(_ local: [BearyBookmarkSyncRecord], completion: @escaping (Result<[BearyBookmarkSyncRecord], APIError>) -> Void) {
        Task {
            do {
                try await pushThenPullBookmarks(local)
                let records = stateLock.withLock { Array(bookmarkMirror.values) }
                var localById: [String: BearyBookmarkSyncRecord] = [:]
                for record in local { localById[record.entryId] = record }
                let remote = try Self.validatedBookmarks(records: records,
                                                         localById: localById,
                                                         accountId: accountId)
                completion(.success(remote))
            } catch {
                completion(.failure(Self.apiError(from: error)))
            }
        }
    }

    /// 收藏版先推后拉：本地记录逐条与镜像比对——镜像没有、或本地更新
    /// （bookmarkedAt 更大）时入队；相等即已同步，不重复发。
    private func pushThenPullBookmarks(_ local: [BearyBookmarkSyncRecord]) async throws {
        try await ensureEngine()
        try await pullLatest()
        for bookmark in local {
            guard let ckRecord = bookmarkRecord(for: bookmark) else { continue }
            enqueueSave(ckRecord)
        }
        try await sendPending()
        try await pullLatest()
    }

    /// 建待发收藏记录：镜像里有就地改（带 server change token），
    /// 没有才新建；本地不比镜像新时返回 nil（不用发）。
    private func bookmarkRecord(for bookmark: BearyBookmarkSyncRecord) -> CKRecord? {
        if let existing = stateLock.withLock({ bookmarkMirror[bookmark.entryId] }) {
            // 经 mapping 解码比对：加密开启时 bookmarkedAt/deleted
            // 在 encPayload 里，直读明文字段恒缺失。解不出（无密钥/
            // 坏记录）不推覆盖，等 validatedBookmarks 整腿报错。
            guard let remote = BearyCloudKitRecord.bookmark(from: existing) else { return nil }
            if bookmark.bookmarkedAt < remote.bookmarkedAt { return nil }
            if bookmark.bookmarkedAt == remote.bookmarkedAt && bookmark.deleted == remote.deleted { return nil }
            BearyCloudKitRecord.update(existing, with: bookmark)
            return existing
        }
        return BearyCloudKitRecord.record(forBookmark: bookmark)
    }
}

// MARK: - BearySyncTransport: 草稿

extension BearyCloudKitSync {

    func syncDrafts(_ local: [BearyDraftSyncRecord], completion: @escaping (Result<[BearyDraftSyncRecord], APIError>) -> Void) {
        syncDraftsWithReceipt(local) { result in completion(result.map { $0.records }) }
    }

    func syncDraftsWithReceipt(_ local: [BearyDraftSyncRecord], completion: @escaping (Result<BearyDraftExchangeReceipt, APIError>) -> Void) {
        Task {
            do {
                try await pushThenPullDrafts(local)
                let records = stateLock.withLock { Array(draftMirror.values) }
                var localById: [String: BearyDraftSyncRecord] = [:]
                for record in local { localById[record.draftId] = record }
                let remote = try Self.validatedDrafts(records: records,
                                                      localById: localById,
                                                      accountId: accountId)
                completion(.success(remote))
            } catch {
                completion(.failure(Self.apiError(from: error)))
            }
        }
    }

    /// 草稿版先拉后推再拉：先拉镜像合并判定——本地比镜像新
    /// （或同毫秒墓碑胜）才入队，镜像记录解不出不推覆盖；
    /// 发完再拉一次拿最新态。绝不未合并先推盖远端新版。
    private func pushThenPullDrafts(_ local: [BearyDraftSyncRecord]) async throws {
        try await ensureEngine()
        try await pullLatest()
        guard let expectedEngine = stateLock.withLock({ engine }) else { throw APIError.cancelled }
        for draft in local {
            let existing = stateLock.withLock { draftMirror[draft.draftId] }
            let remote = existing.flatMap { Self.verifiedDraftMirrorRecord($0, expectedId: draft.draftId) }
            if existing != nil && remote == nil { continue }
            let localHashes = draft.deleted != 0 ? []
                : BearyDraftSync.mediaHashes(inPayload: draft.payload)
            if let remote {
                guard remote.draftId == draft.draftId else { continue }
                let remoteHashes = remote.deleted != 0 ? []
                    : BearyDraftSync.mediaHashes(inPayload: remote.payload, cloudLegacyReferences: true)
                let mirrorHashes = existing.flatMap {
                    BearyCloudKitRecord.stringArray($0, "mediaHashes")
                } ?? []
                switch BearyDraftAssetPushPlan.decide(local: draft, remote: remote,
                    localHashes: localHashes, remoteHashes: remoteHashes, mirrorHashes: mirrorHashes) {
                case .skip:
                    continue
                case .repairAssets(let missing):
                    // Preserve the remote document, version, tombstone, and
                    // existing assets; a missing byte is not a new draft.
                    let mediaGeneration = Self.currentMediaPurgeGeneration()
                    guard let existing, existing.recordChangeTag != nil,
                          let copy = existing.copy() as? CKRecord,
                          appendMissingDraftMediaAssets(to: copy, hashes: missing,
                                                        remoteOwned: Set(remoteHashes)),
                          mediaGeneration == Self.currentMediaPurgeGeneration() else { continue }
                    enqueueDraftAssetRepair(copy, matching: existing, draftId: draft.draftId,
                                            mediaGeneration: mediaGeneration)
                    continue
                case .replace:
                    break
                }
            }
            if let existing {
                guard let copy = existing.copy() as? CKRecord else { continue }
                let previousHashes = copy["mediaHashes"]
                BearyCloudKitRecord.update(copy, withDraftRecord: draft)
                if draft.deleted == 0 {
                    copy["mediaHashes"] = previousHashes
                }
                attachDraftMediaAssets(to: copy, hashes: localHashes)
                enqueueSave(copy)
            } else {
                let record = BearyCloudKitRecord.record(forDraftRecord: draft)
                attachDraftMediaAssets(to: record, hashes: localHashes)
                enqueueSave(record)
            }
        }
        try await sendPending()
        // No synthetic success if an ambiguous/cancelled SDK lifecycle held
        // a draft save back. The caller must not settle durable tombstones
        // from the returned live mirror when this send has not completed.
        let requested = Set(local.map { $0.draftId })
        let unresolved = stateLock.withLock {
            guard engine === expectedEngine else { return true }
            return pendingSaves.keys.contains { id in
                guard let draftId = draftId(from: id) else { return false }
                return requested.contains(draftId)
            }
        }
        guard !unresolved else { throw APIError.cancelled }
        try await pullLatest()
        try requireEngine(expectedEngine)
    }
}

extension BearyCloudKitSync {

    /// A downloaded CKAsset URL may expire while its checkpoint tag
    /// remains current. Reattach every old hash from verified local bytes,
    /// never from an archived URL; if any old hash is not readable, preserve
    /// the complete remote array and defer this optional repair.
    private func appendMissingDraftMediaAssets(to record: CKRecord, hashes: [String],
                                               remoteOwned: Set<String>) -> Bool {
        let rawHashes = record["mediaHashes"]
        let rawAssets = record["mediaAssets"]
        let existingHashes = BearyCloudKitRecord.stringArray(record, "mediaHashes") ?? []
        let existingAssets = rawAssets as? [CKAsset] ?? []
        guard (rawHashes == nil || BearyCloudKitRecord.stringArray(record, "mediaHashes") != nil),
              (rawAssets == nil || rawAssets is [CKAsset]),
              existingHashes.count == existingAssets.count,
              let pairs = BearyDraftAssetReattachment.build(
                existing: existingHashes, requested: hashes, remoteOwned: remoteOwned,
                verifiedURL: { hash in
                    Self.verifiedCanonicalDraftRepairURL(hash: hash)
                }) else { return false }
        record["mediaHashes"] = pairs.map { $0.0 } as CKRecordValue
        record["mediaAssets"] = pairs.map { CKAsset(fileURL: $0.1) } as CKRecordValue
        return true
    }

    /// Lease only the canonical Application Support path, never a legacy
    /// migration source or the temporary fallback. Explicit media deletion
    /// invalidates the generation and must not be defeated by a copied lease.
    private static func canonicalDraftRepairURL(hash: String) -> URL? {
        guard isContentHash(hash), let base = BearyPaths.appSupport else { return nil }
        return base.appendingPathComponent(mediaCacheFolder, isDirectory: true)
            .appendingPathComponent(hash)
    }

    private static func verifiedCanonicalDraftRepairURL(hash: String) -> URL? {
        guard let url = canonicalDraftRepairURL(hash: hash),
              isVerifiedDraftRepairFile(url, hash: hash) else { return nil }
        return url
    }

    static func isVerifiedDraftRepairFile(_ url: URL, hash: String) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isRegularFile == true, values.isSymbolicLink != true,
              let bytes = values.fileSize, bytes > 0 else { return false }
        return verifyMediaFile(at: url, expectedHash: hash, expectedSize: Int64(bytes))
    }

    /// A newer mirror or pending operation invalidates an asset-only repair.
    /// CKRecord.copy retains its server change tag for conflict detection.
    private func enqueueDraftAssetRepair(_ copy: CKRecord, matching original: CKRecord,
                                         draftId: String, mediaGeneration: Int) {
        _ = transportLifetime.performIfActive {
            guard isLifecycleActive else { return }
            stateLock.withLock {
                guard draftMirror[draftId] === original,
                      copy.recordChangeTag == original.recordChangeTag,
                      !pendingDeletes.contains(copy.recordID),
                      pendingSaves[copy.recordID] == nil else { return }
                pendingSaves[copy.recordID] = copy
                pendingDraftAssetRepairs[copy.recordID] = DraftAssetRepairExpectation(
                    outgoing: copy, original: original, mediaGeneration: mediaGeneration)
                engine?.state.add(pendingRecordZoneChanges: [.saveRecord(copy.recordID)])
            }
        }
    }

    /// 挂草稿媒体 asset 平行列表：本机有字节才挂新份；本机
    /// 没有字节的哈希保留镜像已有 asset 对（不因本机未同步
    /// 到冲掉云端字节）；清单为空清两字段。旧加密时字节加密
    /// 容器逻辑路径 icloud/<record>/mediaAssets/<hash>，
    /// 与读侧/存量重写同口径。
    private func attachDraftMediaAssets(to record: CKRecord, hashes: [String]) {
        var assetByHash: [String: CKAsset] = [:]
        if let existingHashes = BearyCloudKitRecord.stringArray(
                record, "mediaHashes"),
           let assets = record["mediaAssets"] as? [CKAsset],
           existingHashes.count == assets.count {
            for (hash, asset) in zip(existingHashes, assets) {
                assetByHash[hash] = asset
            }
        }
        var keptHashes: [String] = []
        var keptAssets: [CKAsset] = []
        for hash in hashes {
            if let fileURL = Self.localMediaFileURL(forKey: hash),
               let uploadURL = assetUploadURL(
                   plaintextAt: fileURL,
                   logicalPath: "icloud/\(record.recordID.recordName)/mediaAssets/\(hash)") {
                keptHashes.append(hash)
                keptAssets.append(CKAsset(fileURL: uploadURL))
            } else if let existing = assetByHash[hash] {
                keptHashes.append(hash)
                keptAssets.append(existing)
            }
        }
        if keptHashes.isEmpty {
            record["mediaHashes"] = nil
            record["mediaAssets"] = nil
        } else {
            record["mediaHashes"] = keptHashes as CKRecordValue
            record["mediaAssets"] = keptAssets as CKRecordValue
        }
    }
}

// MARK: - BearySyncTransport: 自定义模板（摆设审计第 9 条）

extension BearyCloudKitSync {

    func syncTemplates(_ local: [BearyTemplateSyncRecord], completion: @escaping (Result<BearyTemplateSyncExchange, APIError>) -> Void) {
        Task {
            do {
                let pushComplete = try await pushThenPullTemplates(local)
                let records = stateLock.withLock { Array(templateMirror.values) }
                let remote = try Self.validatedTemplates(records: records,
                                                         accountId: accountId)
                completion(.success(BearyTemplateSyncExchange(records: remote.records,
                    isComplete: pushComplete && remote.isComplete)))
            } catch {
                completion(.failure(Self.apiError(from: error)))
            }
        }
    }

    /// 模板版先拉后推再拉：同草稿腿判定。schema 未部署时
    /// 保存被拒、整腿失败，本地模板不丢，下轮重试。
    private func pushThenPullTemplates(_ local: [BearyTemplateSyncRecord]) async throws -> Bool {
        try await ensureEngine()
        try await pullLatest()
        var complete = true
        for template in local {
            guard BearyTemplateSync.template(from: template) != nil else {
                throw BearySyncDecodeQuarantine.decodingError(road: "icloud", leg: "template", id: template.templateId)
            }
            let existing = stateLock.withLock { templateMirror[template.templateId] }
            let remote = existing.flatMap { BearyCloudKitRecord.templateRecord(from: $0) }
            if existing != nil && remote == nil { complete = false; continue }
            if let remote {
                guard template != remote,
                      BearyTemplateSync.mergedSet(local: [template], remote: [remote]).first == template
                else { continue }
            }
            if let existing {
                guard let copy = existing.copy() as? CKRecord else {
                    throw BearySyncDecodeQuarantine.decodingError(road: "icloud", leg: "template", id: template.templateId)
                }
                BearyCloudKitRecord.update(copy, withTemplateRecord: template)
                enqueueSave(copy)
            } else {
                enqueueSave(BearyCloudKitRecord.record(forTemplateRecord: template))
            }
        }
        try await sendPending()
        try await pullLatest()
        return complete
    }
}

// MARK: - BearySyncTransport: 日记本

extension BearyCloudKitSync {

    func syncBooks(_ local: BearyBookSyncSet, completion: @escaping (Result<BearyBookSyncSet, APIError>) -> Void) {
        Task {
            do {
                let merged = try await pushThenPullBooks(local)
                completion(.success(merged))
            } catch {
                completion(.failure(Self.apiError(from: error)))
            }
        }
    }

    /// 日记本版先拉后推再拉：镜像本/归属逐条合并判定，本地新
    /// （或同毫秒墓碑胜、或封面 asset 缺失本机有字节）才入队；
    /// 镜像记录解不出不推覆盖、整腿按隔离口径失败。封面字节
    /// 挂 coverAsset（加密开启时先加密，同 profile-assets）。
    private func pushThenPullBooks(_ local: BearyBookSyncSet) async throws -> BearyBookSyncSet {
        try await ensureEngine()
        try await pullLatest()
        guard let expectedEngine = stateLock.withLock({ engine }) else { throw APIError.cancelled }
        for book in local.books {
            let existing = stateLock.withLock { bookMirror[book.bookId] }
            let remote = existing.flatMap { BearyCloudKitRecord.verifiedBookMirrorRecord($0, expectedId: book.bookId) }
            if existing != nil && remote == nil {
                throw BearySyncDecodeQuarantine.decodingError(
                    road: "icloud", leg: "book", id: book.bookId)
            }
            let localWins = remote == nil
                || book.updatedAt > (remote?.updatedAt ?? 0)
                || (book.updatedAt == remote?.updatedAt
                    && book.deleted != 0 && remote?.deleted == 0)
            let needsCoverAsset = book.coverHash != nil
                && local.coverDataByHash[book.coverHash ?? ""] != nil
                && (existing?["coverAsset"] as? CKAsset) == nil
            guard localWins || needsCoverAsset else { continue }
            let record: CKRecord
            if let existing {
                // Never mutate the authoritative mirror before SDK save
                // completion; a local echo cannot prove the remote version.
                guard let copy = existing.copy() as? CKRecord else { throw APIError.cancelled }
                if localWins { BearyCloudKitRecord.update(copy, withBookRecord: book) }
                record = copy
            } else {
                record = BearyCloudKitRecord.record(forBookRecord: book)
            }
            attachCoverAsset(to: record, book: book, coverData: local.coverDataByHash)
            enqueueSave(record)
        }
        for assignment in local.assignments {
            let existing = stateLock.withLock { assignmentMirror[assignment.entryId] }
            let remote = existing.flatMap { BearyCloudKitRecord.assignmentRecord(from: $0) }
            if existing != nil && remote == nil {
                throw BearySyncDecodeQuarantine.decodingError(
                    road: "icloud", leg: "book-assignment", id: assignment.entryId)
            }
            let localWins = remote == nil
                || assignment.updatedAt > (remote?.updatedAt ?? 0)
                || (assignment.updatedAt == remote?.updatedAt
                    && assignment.deleted != 0 && remote?.deleted == 0)
            guard localWins else { continue }
            if let existing {
                BearyCloudKitRecord.update(existing, withAssignmentRecord: assignment)
                enqueueSave(existing)
            } else {
                enqueueSave(BearyCloudKitRecord.record(forAssignmentRecord: assignment))
            }
        }
        try await sendPending()
        let requested = Set(local.books.map(\.bookId))
        let unresolved = stateLock.withLock {
            guard engine === expectedEngine else { return true }
            return pendingSaves.keys.contains { id in
                guard let key = bookId(from: id) else { return false }
                return requested.contains(key)
            }
        }
        guard !unresolved else { throw APIError.cancelled }
        try await pullLatest()
        try requireEngine(expectedEngine)
        var books: [BearyBookSyncRecord] = []
        var coverData: [String: Data] = [:]
        var confirmedDeleteStamps: [String: Int64] = [:]
        var confirmedLiveStamps: [String: Int64] = [:]
        for record in stateLock.withLock({ Array(bookMirror.values) }) {
            guard let id = bookId(from: record.recordID),
                  let book = BearyCloudKitRecord.verifiedBookMirrorRecord(record, expectedId: id) else {
                throw BearySyncDecodeQuarantine.decodingError(
                    road: "icloud", leg: "book", id: record.recordID.recordName)
            }
            books.append(book)
            if let stamp = BearyCloudKitRecord.verifiedBookVersionStamp(record, book: book) {
                if book.deleted == 1 { confirmedDeleteStamps[book.bookId] = stamp }
                else { confirmedLiveStamps[book.bookId] = stamp }
            }
            if let hash = book.coverHash, book.deleted == 0 {
                if let data = local.coverDataByHash[hash] {
                    coverData[hash] = data
                } else if let fileURL = (record["coverAsset"] as? CKAsset)?
                            .fileURL.flatMap({
                                FileManager.default.fileExists(
                                    atPath: $0.path) ? $0 : nil
                            })
                        ?? (FileManager.default.fileExists(
                                atPath: Self.stagedMirrorAssetURL(
                                    kind: "cover", hash: hash).path)
                            ? Self.stagedMirrorAssetURL(
                                kind: "cover", hash: hash) : nil),
                          let raw = try? Data(contentsOf: fileURL),
                          let data = try? BearySyncEncryption.decryptIfEncrypted(
                            raw, logicalPath: "icloud/\(record.recordID.recordName)/coverAsset"),
                          BearyCrypto.sha256Hex(data) == hash {
                    coverData[hash] = data
                }
            }
        }
        var assignments: [BearyBookAssignmentRecord] = []
        for record in stateLock.withLock({ Array(assignmentMirror.values) }) {
            guard let assignment = BearyCloudKitRecord.assignmentRecord(from: record) else {
                throw BearySyncDecodeQuarantine.decodingError(
                    road: "icloud", leg: "book-assignment", id: record.recordID.recordName)
            }
            assignments.append(assignment)
        }
        // 本地刚推的若镜像还没回，以本地版补齐不回缺集。
        let returnedBookIds = Set(books.map { $0.bookId })
        books += local.books.filter { !returnedBookIds.contains($0.bookId) }
        let returnedAssignmentIds = Set(assignments.map { $0.entryId })
        assignments += local.assignments.filter { !returnedAssignmentIds.contains($0.entryId) }
        for (hash, data) in local.coverDataByHash where coverData[hash] == nil {
            coverData[hash] = data
        }
        // The local missing-record fallback above is presentation only;
        // it never enters the separately verified remote receipt map.
        return BearyBookSyncSet(books: books, assignments: assignments, coverDataByHash: coverData,
                                confirmedDeleteStamps: confirmedDeleteStamps,
                                confirmedLiveStamps: confirmedLiveStamps)
    }

    /// 挂封面 asset：本机有字节才挂新份；没有字节保留镜像已有
    /// asset（不因本机未同步到冲掉云端字节）；无 coverHash 清旧。
    private func attachCoverAsset(to record: CKRecord, book: BearyBookSyncRecord,
                                  coverData: [String: Data]) {
        guard let hash = book.coverHash, book.deleted == 0 else {
            record["coverAsset"] = nil
            return
        }
        guard let data = coverData[hash] else { return }
        // 暂存走 applicationSupport：CKAsset 文件须活到发送完成，不用系统临时目录（与 icloud-enc-assets 同口径）；目录名避开 beary-*，资产检查把该形字面量当资产集名。
        let base = BearyPaths.appSupport
            ?? BearyPaths.temporary
        let dir = base.appendingPathComponent("icloud-cover-assets", isDirectory: true)
        try? FileManager.ensureDirectory(at: dir)
        let fileURL = dir.appendingPathComponent(hash + ".jpg")
        guard (try? data.writeAtomically(to: fileURL)) != nil,
              let uploadURL = assetUploadURL(
                plaintextAt: fileURL,
                logicalPath: "icloud/\(record.recordID.recordName)/coverAsset") else { return }
        record["coverAsset"] = CKAsset(fileURL: uploadURL)
    }
}

// MARK: - BearySyncTransport: profile-assets

extension BearyCloudKitSync {

    func syncProfileAssets(_ local: BearyProfileAssetsSet, completion: @escaping (Result<BearyProfileAssetsSet, APIError>) -> Void) {
        Task {
            do {
                let merged = try await pushThenPullProfileAssets(local.diaryOnly)
                completion(.success(merged))
            } catch {
                completion(.failure(Self.apiError(from: error)))
            }
        }
    }

    private func pushThenPullProfileAssets(_ local: BearyProfileAssetsSet) async throws -> BearyProfileAssetsSet {
        let owner = DiaryBatchOwner(self)
        guard owner.current(self) else { throw APIError.cancelled }
        try await ensureEngine()
        try await pullLatest()
        guard owner.current(self), !Task.isCancelled else { throw APIError.cancelled }
        // 镜像记录在却解不出：不能当空集继续——合并后会把本机集
        // 推上去覆盖坏记录（对端数据被冲掉）。前 3 轮整腿失败；
        // 第 4 轮起隔离：只回本机集、不推不覆盖，其余腿不受影响，
        // 每轮复检、记录修好自动解除。
        let mirrorRecord = stateLock.withLock { profileAssetsMirror }
        if let mirrorRecord,
           BearyCloudKitRecord.profileAssets(from: mirrorRecord) == nil {
            let quarantined = BearySyncDecodeQuarantine.recordFailure(
                accountId: accountId, road: "icloud", leg: "profile-assets",
                id: BearyCloudKitRecord.profileAssetsRecordName,
                fingerprint: mirrorRecord.recordChangeTag ?? "")
            guard quarantined else {
                throw BearySyncDecodeQuarantine.decodingError(
                    road: "icloud", leg: "profile-assets",
                    id: BearyCloudKitRecord.profileAssetsRecordName)
            }
            BearyLog.debug(tag: "BearyCloudKitSync", message: "profile-assets record undecodable, quarantined; local set preserved, not pushed")
            return local
        }
        BearySyncDecodeQuarantine.clear(accountId: accountId, road: "icloud",
                                        leg: "profile-assets",
                                        id: BearyCloudKitRecord.profileAssetsRecordName)
        let legacy = mirrorRecord.flatMap { BearyCloudKitRecord.profileAssets(from: $0) } ?? .empty
        let resolved = legacy.diaryOnly
        guard let revision = BearyProfileAssetsStore.cardRevision(),
              let source = BearyProfileAssetsStore.setStrict(accountId: accountId),
              revision == BearyProfileAssetsStore.cardRevision(),
              let proof = BearyEntrySync.diaryAdmission(accountId: accountId) else { throw APIError.cancelled }
        let plan = source.diaryOnly.legacyExchange(remote: resolved, proof: proof)
        guard proof.current else { throw APIError.cancelled }
        stateLock.withLock { deferredCommentOwners = plan.deferred }
        guard let merged = plan.outgoing else { return resolved }
        // 评论图同理：镜像哈希列表缺本机有字节的活条目时补推一轮；
        // 镜像还挂着已删自定义表情的旧字段时也推一轮清掉。
        let mirrorCommentHashes = mirrorRecord
            .flatMap { BearyCloudKitRecord.stringArray($0, "commentHashes") } ?? []
        let needsCommentAssets = merged.liveCommentImageHashes.contains { hash in
            !mirrorCommentHashes.contains(hash)
                && BearyProfileAssetsStore.hasCommentAssetData(forHash: hash)
        }
        let needsLegacyEmojiCleanup = mirrorRecord.map {
            BearyCloudKitRecord.stringArray($0, "emojiHashes")?.isEmpty == false
                || $0["emojiAssets"] != nil
        } ?? false
        if merged != resolved || needsCommentAssets || needsLegacyEmojiCleanup {
            guard owner.current(self), proof.current, revision == BearyProfileAssetsStore.cardRevision(),
                  !Task.isCancelled else { throw APIError.cancelled }
            if let mirrorRecord {
                guard let existing = mirrorRecord.copy() as? CKRecord else { throw APIError.cancelled }
                guard BearyCloudKitRecord.replaceComments(in: existing, with: merged),
                      BearyCloudKitRecord.profileAssets(from: existing)?.diaryOnly == merged else { throw APIError.cancelled }
                attachProfileAssetsAssets(to: existing, set: merged)
                enqueueSave(existing)
            } else if let record = BearyCloudKitRecord.record(forProfileAssets: merged) {
                attachProfileAssetsAssets(to: record, set: merged)
                enqueueSave(record)
            }
            try await sendPending()
            try await pullLatest()
        }
        let final = stateLock.withLock { profileAssetsMirror }
            .flatMap { BearyCloudKitRecord.profileAssets(from: $0)?.diaryOnly }
        guard let final, BearyProfileAssetsSet.merge(local: merged, remote: final) == final else {
            if legacy == .empty && merged == .empty { return .empty }
            throw APIError.cancelled
        }
        guard owner.current(self), !Task.isCancelled else { throw APIError.cancelled }
        return final
    }

    private func attachProfileAssetsAssets(to record: CKRecord, set: BearyProfileAssetsSet) {
        // 已删自定义表情的旧云端字段清掉。
        record["emojiHashes"] = nil
        record["emojiAssets"] = nil
        attachProfileAssetList(
            to: record, hashes: set.liveCommentImageHashes,
            hashesField: "commentHashes", assetsField: "commentAssets")
    }

    private func attachProfileAssetList(
        to record: CKRecord, hashes: [String], hashesField: String, assetsField: String
    ) {
        var assetByHash: [String: CKAsset] = [:]
        if let existingHashes = BearyCloudKitRecord.stringArray(record, hashesField),
           let assets = record[assetsField] as? [CKAsset],
           existingHashes.count == assets.count {
            for (hash, asset) in zip(existingHashes, assets) { assetByHash[hash] = asset }
        }
        var keptHashes: [String] = []
        var keptAssets: [CKAsset] = []
        for hash in hashes {
            if let fileURL = BearyProfileAssetsStore.persistentFileURL(forHash: hash)
                ?? Self.localMediaFileURL(forKey: hash),
               let uploadURL = assetUploadURL(
                   plaintextAt: fileURL,
                   logicalPath: "icloud/\(record.recordID.recordName)/\(assetsField)/\(hash)") {
                keptHashes.append(hash)
                keptAssets.append(CKAsset(fileURL: uploadURL))
            } else if let existing = assetByHash[hash] {
                keptHashes.append(hash)
                keptAssets.append(existing)
            }
        }
        if keptHashes.isEmpty {
            record[hashesField] = nil
            record[assetsField] = nil
        } else {
            record[hashesField] = keptHashes as CKRecordValue
            record[assetsField] = keptAssets as CKRecordValue
        }
    }
}

// MARK: - BearySyncTransport: 写

extension BearyCloudKitSync {

    func publishEntry(
        content: String, images: [String], weather: String?, quoteId: String?,
        published: Int?, mentionedUserId: Int?, title: String?, clientReq: String,
        locationName: String?, locationDistrict: String?,
        locationLatitude: Double?, locationLongitude: Double?,
        locationCountry: String?, locationRegion: String?, locationCity: String?,
        locationStreet: String?, temperature: Int?,
        liveVideos: [String: String]?, imgDims: [String: [Int]]?, visibility: String?, tags: [String]?,
        date: String?, timeZoneName: String?, video: EntryVideo?, publishQuote: Bool,
        uploadProgress: ((Int64, Int64) -> Void)?,
        completion: @escaping (Result<BearyPublishResult, APIError>) -> Void
    ) {
        // visibility：iCloud 只存本人的私密日记，无公开档，忽略；
        // publishQuote：被引篇是自己的、会作为独立记录同步，忽略本旗标；
        // uploadProgress：图片在 publishEntry 之前已传完（uploadMedia），
        // 入 zone 本身无进度可报，忽略。
        Task {
            do {
                // D21：先拉对账加密态（同 updateEntry）——新机还没
                // 拉到云端标记时直接发布会把明文写上云。拉失败
                // 不拦发布：离线时发送同样失败、记录留待发集，
                // 发送前明文门与拉取对账会拦住旧明文记录。
                try? await pullLatest()
                guard !clientReq.isEmpty else {
                    completion(.failure(.decoding(DecodingError.dataCorrupted(
                        DecodingError.Context(codingPath: [], debugDescription: "publishEntry clientReq is empty")))))
                    return
                }
                let createdAt = Self.createdAtMs(date: date, timeZoneName: timeZoneName)
                guard let entry = Self.entryFromPublishParams(
                    content: content, images: images, weather: weather, quoteId: quoteId,
                    mentionedUserId: mentionedUserId, title: title, clientReq: clientReq,
                    locationName: locationName, locationDistrict: locationDistrict,
                    locationLatitude: locationLatitude, locationLongitude: locationLongitude,
                    locationCountry: locationCountry, locationRegion: locationRegion,
                    locationCity: locationCity, locationStreet: locationStreet,
                    temperature: temperature, liveVideos: liveVideos, imgDims: imgDims, tags: tags,
                    timeZoneName: timeZoneName, video: video, createdAt: createdAt
                ), let record = recordForPublish(entry: entry) else {
                    completion(.failure(.decoding(DecodingError.dataCorrupted(
                        DecodingError.Context(codingPath: [], debugDescription: "publishEntry entry does not map")))))
                    return
                }
                enqueueSave(record)
                do {
                    try await sendPending()
                } catch {
                    if Self.isServerRecordChanged(error) {
                        // 幂等：同一 clientReq 的记录已在云上（重发／回包丢失
                        // 后的重试），视为成功、deduped=true。
                        completion(.success(BearyPublishResult(id: clientReq, publishAt: createdAt,
                                                               editDeadline: nil, deduped: true)))
                        return
                    }
                    throw error
                }
                completion(.success(BearyPublishResult(id: clientReq, publishAt: createdAt,
                                                       editDeadline: nil, deduped: false)))
            } catch {
                completion(.failure(Self.apiError(from: error)))
            }
        }
    }

    func updateEntry(
        id: String, content: String, images: [String], weather: String?,
        quoteId: String?, title: String?, mentionedUserId: Int?,
        clearMentioned: Bool, locationName: String?, locationDistrict: String?,
        clearLocationName: Bool, clearLocationDistrict: Bool,
        locationLatitude: Double?, locationLongitude: Double?,
        clearLocationCoords: Bool, locationCountry: String?, locationRegion: String?,
        locationCity: String?, locationStreet: String?, clearLocationDetail: Bool,
        temperature: Int?, liveVideos: [String: String]?, tags: [String]?,
        baselineUpdatedAt: Int?, force: Bool, silentImageSwap: Bool,
        video: EntryVideo?, clearVideo: Bool,
        completion: @escaping (Result<Void, APIError>) -> Void
    ) {
        Task {
            do {
                // 先拉：拿到当前 server change token，后面的就地改才不会
                // 报 serverRecordChanged。
                try await pullLatest()
                // purge 恒胜：先落镜像墓碑删本地副本，离线编辑
                // 遇墓碑直接 notFound，不推回。
                try applyAndEnqueuePurges()
                guard !BearyTombstoneStore.ids(.purge, accountId: accountId).contains(id) else {
                    completion(.failure(.notFound))
                    return
                }
                guard var entry = try (BearyEntrySyncStore.loadReadableEntries(accountId: accountId)?
                    .first(where: { $0.id == id })
                    ?? mirrorEntries().first(where: { $0.id == id })) else {
                    completion(.failure(.notFound))
                    return
                }
                // baseline 乐观锁（服务端同款；force 绕过）：本地 store
                // 已被别的编辑改过即认输，调用方下一轮重读再试。
                if let baseline = baselineUpdatedAt, !force, entry.updatedAt != baseline {
                    completion(.failure(.server("entry changed since read", nil)))
                    return
                }
                entry.content = content
                entry.images = images
                entry.weather = weather
                entry.quoteId = quoteId
                entry.title = title
                if let mentioned = mentionedUserId {
                    entry.mentionedUserId = mentioned
                } else if clearMentioned {
                    entry.mentionedUserId = nil
                }
                entry.locationName = clearLocationName ? nil : (locationName ?? entry.locationName)
                entry.locationDistrict = clearLocationDistrict ? nil : (locationDistrict ?? entry.locationDistrict)
                if let latitude = locationLatitude { entry.locationLatitude = latitude }
                if let longitude = locationLongitude { entry.locationLongitude = longitude }
                if clearLocationCoords {
                    entry.locationLatitude = nil
                    entry.locationLongitude = nil
                }
                entry.locationCountry = clearLocationDetail ? nil : (locationCountry ?? entry.locationCountry)
                entry.locationRegion = clearLocationDetail ? nil : (locationRegion ?? entry.locationRegion)
                entry.locationCity = clearLocationDetail ? nil : (locationCity ?? entry.locationCity)
                entry.locationStreet = clearLocationDetail ? nil : (locationStreet ?? entry.locationStreet)
                if let temperature { entry.temperatureC = temperature }
                if let liveVideos { entry.liveVideos = liveVideos }
                if let tags { entry.tags = tags }
                if let video {
                    entry.videoKey = video.key
                    entry.videoPosterKey = video.posterKey
                    entry.videoDuration = video.duration
                } else if clearVideo {
                    entry.videoKey = nil
                    entry.videoPosterKey = nil
                    entry.videoDuration = nil
                }
                // 真编辑盖更新时间（与服务端落库时盖 updated_at 同义）；
                // 静默换图（silentImageSwap）不盖——换图不算一次编辑。
                if !silentImageSwap {
                    entry.updatedAt = nowMs()
                }
                guard let record = recordForPublish(entry: entry) else {
                    completion(.failure(.notFound))
                    return
                }
                enqueueSave(record)
                do {
                    try await sendPending()
                } catch {
                    if Self.isServerRecordChanged(error) {
                        // 别的设备同时改了同一篇：本次编辑先认输（本地
                        // store 仍是新内容，下一轮推阶段以更新的
                        // updatedAt 重新推，不丢编辑）。
                        completion(.failure(Self.apiError(from: error)))
                        return
                    }
                    throw error
                }
                completion(.success(()))
            } catch {
                completion(.failure(Self.apiError(from: error)))
            }
        }
    }

    func deleteEntry(id: String, completion: @escaping (Result<Void, APIError>) -> Void) {
        Task {
            do {
                try await deleteZoneRecord(entryId: id)
                completion(.success(()))
            } catch {
                if Self.isUnknownItem(error) {
                    // 删一个不存在的记录是幂等的：目标态已达成，算成功。
                    completion(.success(()))
                    return
                }
                completion(.failure(Self.apiError(from: error)))
            }
        }
    }

    func purgeTrash(id: String, completion: @escaping (Result<Void, APIError>) -> Void) {
        // 彻底删除：DiaryEntry 与 TrashEntry 两条 zone 记录都删
        // （批3 D）；回收站记录删除失败不挡日记记录删除，
        // 下轮回收站腿凭 purge 墓碑重试删。
        Task {
            do {
                try await ensureEngine()
                guard maySendDiaryDeletion(entryId: id, trashRecord: true) else {
                    completion(.failure(.network(URLError(.cannotWriteToFile))))
                    return
                }
                enqueueDeleteTrash(entryId: id)
                try await sendPending()
                let trashID = CKRecord.ID(recordName: BearyCloudKitRecord.trashRecordName(entryId: id),
                                          zoneID: BearyCloudKitRecord.zoneID())
                guard !stateLock.withLock({ pendingDeletes.contains(trashID) }) else {
                    completion(.failure(.network(URLError(.cannotWriteToFile))))
                    return
                }
            } catch {
                guard Self.isUnknownItem(error) else {
                    completion(.failure(Self.apiError(from: error)))
                    return
                }
            }
            deleteEntry(id: id, completion: completion)
        }
    }

    /// 删 zone 记录：镜像里没有即 zone 里（几乎）没有，先拉一次确认，
    /// 确认没有即直接成功，不发删请求。
    private func deleteZoneRecord(entryId: String) async throws {
        if mirrorRecord(for: entryId) == nil {
            try await pullLatest()
            if mirrorRecord(for: entryId) == nil { return }
        }
        guard maySendDiaryDeletion(entryId: entryId, trashRecord: false) else {
            throw URLError(.cannotWriteToFile)
        }
        enqueueDelete(entryId: entryId)
        do {
            try await sendPending()
        } catch {
            if Self.isUnknownItem(error) { return }
            throw error
        }
        guard !stateLock.withLock({ pendingDeletes.contains(recordID(for: entryId)) }) else {
            throw URLError(.cannotWriteToFile)
        }
    }
}

// MARK: - BearySyncTransport: 媒体

extension BearyCloudKitSync {

    @discardableResult
    func uploadImage(
        dataUrl: String, width: Int, height: Int, thumbDataUrl: String?,
        videoDataUrl: String?, fingerprint: String?,
        uploadProgress: ((Int64, Int64) -> Void)?,
        completion: @escaping (Result<BearyUploadResult, APIError>) -> Void
    ) -> URLSessionDataTask? {
        // 云端契约是 base64 dataUrl；iCloud 解回字节、按内容哈希进缓存。
        // fingerprint 是 LAN 的去重键，内容哈希本身即指纹，忽略。
        guard let data = Self.dataFromDataURL(dataUrl) else {
            completion(.failure(.decoding(DecodingError.dataCorrupted(
                DecodingError.Context(codingPath: [], debugDescription: "uploadImage dataUrl is not a base64 data URL")))))
            return nil
        }
        let liveVideoData = videoDataUrl.flatMap(Self.dataFromDataURL)
        uploadMedia(
            data: data, mimeType: Self.mimeTypeFromDataURL(dataUrl) ?? "image/jpeg",
            width: width, height: height, thumbData: thumbDataUrl.flatMap(Self.dataFromDataURL),
            liveVideoData: liveVideoData, fingerprint: fingerprint,
            progress: uploadProgress, completion: completion
        )
        return nil
    }

    func uploadMedia(
        data: Data, mimeType: String, width: Int, height: Int,
        thumbData: Data?, liveVideoData: Data?, fingerprint: String?,
        progress: ((Int64, Int64) -> Void)?,
        completion: @escaping (Result<BearyUploadResult, APIError>) -> Void
    ) {
        // 同步写缓存（内容寻址，重复上传直接去重）；progress 立即报完成——
        // 字节此刻已持久进缓存，入 zone 发生在 publishEntry／推阶段。
        // thumb 不单独存：显示时按 key+'_t' 取同一份字节（见
        // localMediaData(forImageURL:)）。
        _ = thumbData
        _ = mimeType
        _ = fingerprint
        let key = Self.cacheMediaData(data)
        var liveKey: String?
        if let liveVideoData {
            liveKey = Self.cacheMediaData(liveVideoData)
        }
        // 落盘校验后才报成功：字节没进持久目录就 success，发布
        // 终态会删草稿原文件、条目只剩指向缺字节的哈希引用。
        guard Self.ensurePersistentMedia(forKey: key),
              liveKey.map({ Self.ensurePersistentMedia(forKey: $0) }) ?? true else {
            completion(.failure(.network(NSError(
                domain: "BearyMediaStore", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "media verification failed"]))))
            return
        }
        stateLock.withLock { mediaDimsByHash[key] = [width, height] }
        progress?(Int64(data.count), Int64(data.count))
        completion(.success(BearyUploadResult(key: key, liveKey: liveKey, libraryFull: nil, duplicate: nil)))
    }

    func uploadMediaFile(
        fileURL: URL, mimeType: String, duration: Int, width: Int, height: Int,
        fileSize: Int, posterData: Data, resume: BearyMediaResumeState,
        progress: @escaping (_ sentBytes: Int64, _ totalBytes: Int64) -> Void,
        onResumeState: @escaping (_ state: BearyMediaResumeState) -> Void,
        isCancelled: @escaping () -> Bool,
        completion: @escaping (Result<BearyMediaUploadSuccess, APIError>) -> Void
    ) {
        // P1 单段：流式读一次（哈希＋落盘），整文件永不进内存。
        // resume 接受但忽略——内容寻址下重跑即去重，杀掉重传不丢进度。
        _ = mimeType
        _ = duration
        _ = resume
        // 发布流在等这个回调，属用户发起的活，不走 utility——
        // utility 在 CI／忙碌真机上会被后台迁移饿到超时。
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            do {
                if isCancelled() {
                    completion(.failure(.cancelled))
                    return
                }
                let key = try Self.cacheMediaFile(at: fileURL, totalBytes: Int64(fileSize),
                                                  progress: progress, isCancelled: isCancelled)
                let posterKey = Self.cacheMediaData(posterData)
                guard Self.ensurePersistentMedia(forKey: key),
                      Self.ensurePersistentMedia(forKey: posterKey) else {
                    throw NSError(domain: "BearyMediaStore", code: 1,
                                  userInfo: [NSLocalizedDescriptionKey: "media verification failed"])
                }
                self.stateLock.withLock { self.mediaDimsByHash[key] = [width, height] }
                onResumeState(BearyMediaResumeState(uploadId: key, partSize: fileSize,
                                                     totalParts: 1, nextPartIndex: 1, etags: [1: key]))
                completion(.success(BearyMediaUploadSuccess(key: key, posterKey: posterKey)))
            } catch {
                completion(.failure(Self.apiError(from: error)))
            }
        }
    }
}

// MARK: - 记录组装

extension BearyCloudKitSync {

    /// publishEntry 参数 -> Entry（id = clientReq，确定性、重发去重）。
    /// createdAt 由调用方算好传入（date 指定日取中午、否则现在；
    /// published 是可见性旗标不是时间戳，见 createdAtMs）。
    private static func entryFromPublishParams(
        content: String, images: [String], weather: String?, quoteId: String?,
        mentionedUserId: Int?, title: String?, clientReq: String,
        locationName: String?, locationDistrict: String?,
        locationLatitude: Double?, locationLongitude: Double?,
        locationCountry: String?, locationRegion: String?, locationCity: String?,
        locationStreet: String?, temperature: Int?,
        liveVideos: [String: String]?, imgDims: [String: [Int]]?, tags: [String]?,
        timeZoneName: String?, video: EntryVideo?, createdAt: Int
    ) -> Entry? {
        var dict: [String: Any] = [
            "id": clientReq, "content": content, "images": images,
            "createdAt": createdAt, "updatedAt": createdAt,
        ]
        if let title { dict["title"] = title }
        if let weather { dict["weather"] = weather }
        // 气温只随天气走（与 LAN publish body 同口径：无天气不带气温）。
        if weather != nil, let temperature { dict["temperatureC"] = temperature }
        if let locationName { dict["locationName"] = locationName }
        if let locationDistrict { dict["locationDistrict"] = locationDistrict }
        if let locationLatitude { dict["locationLatitude"] = locationLatitude }
        if let locationLongitude { dict["locationLongitude"] = locationLongitude }
        if let locationCountry { dict["locationCountry"] = locationCountry }
        if let locationRegion { dict["locationRegion"] = locationRegion }
        if let locationCity { dict["locationCity"] = locationCity }
        if let locationStreet { dict["locationStreet"] = locationStreet }
        if let quoteId { dict["quoteId"] = quoteId }
        if let mentionedUserId { dict["mentionedUserId"] = mentionedUserId }
        if let tags, !tags.isEmpty { dict["tags"] = tags }
        if let liveVideos, !liveVideos.isEmpty { dict["liveVideos"] = liveVideos }
        // 入库 dims（补修组C）：只留本篇 images 内的有效尺寸，
        // 首帧定宽凭它，不再等图到后纠宽。
        if let imgDims {
            let dims = imgDims.filter { images.contains($0.key) && $0.value.count >= 2 && $0.value[0] > 0 && $0.value[1] > 0 }
            if !dims.isEmpty { dict["imgDims"] = dims }
        }
        if let timeZoneName { dict["tzName"] = timeZoneName }
        if let video {
            dict["videoKey"] = video.key
            dict["videoPosterKey"] = video.posterKey
            dict["videoDuration"] = video.duration
        }
        guard let data = try? JSONSerialization.data(withJSONObject: dict),
              let entry = try? JSONDecoder().decode(Entry.self, from: data) else { return nil }
        return entry
    }

    /// 创建时间：date 指定日取当天中午，否则现在。
    /// published 是可见性旗标（0 私密／1 公开），不是时间戳——
    /// 旧版误拿它当毫秒时间，新篇 createdAt 落成 0／1 沉到
    /// 1970 年，时间线里发完即消失（2026-12-17 纯图片篇实证）。
    private static func createdAtMs(date: String?, timeZoneName: String?) -> Int {
        if let date, let noon = noonMs(of: date, timeZoneName: timeZoneName) { return noon }
        return Date.nowMs
    }

    private static func noonMs(of date: String, timeZoneName: String?) -> Int? {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = BearyBeijingDay.timeZone(tzName: timeZoneName)
        guard let day = formatter.date(from: date) else { return nil }
        return Int(day.timeIntervalSince1970 * 1000) + 12 * 60 * 60 * 1000
    }

    /// 只留本机不上云：deviceOnly 是纯本地标记（Entry 模型有字段，
    /// CKRecord 映射里没有这列，也不该有）。三条写路（pushThenPull／
    /// publishEntry／updateEntry）都经 recordForPublish 组装记录，
    /// 这道门一处拦、处处拦。归档（archived）的篇照常同步，标记随
    /// mapping 走（见 BearyCloudKitMapping）；LAN 同款口径（见
    /// BearyLANSync serveFetchEntries 的 filter）。
    static func shouldPushEntry(_ entry: Entry) -> Bool {
        // 示例篇不外发（08 R2）：此前只拦只留本机，示例篇照常
        // 推上 iCloud、其他设备出现假日记。
        entry.isSyncable && !entry.isSample
    }

    /// 建待发记录：镜像里已有（编辑／重推）就地改——带 server change
    /// token，否则每次编辑都报 serverRecordChanged；没有才建新的。
    /// 返回 nil 仅当 entry 无 id／createdAt（无身份的篇不同步）或
    /// entry 只留本机（deviceOnly 不同步）。
    private func recordForPublish(entry: Entry) -> CKRecord? {
        guard Self.shouldPushEntry(entry), let entryId = entry.id, !entryId.isEmpty, entry.createdAt != nil else { return nil }
        var mutable = entry
        if let images = mutable.images {
            var dims = mutable.imgDims ?? [:]
            var changed = false
            let known = stateLock.withLock { mediaDimsByHash }
            for key in images where dims[key] == nil {
                if let size = known[key] {
                    dims[key] = size
                    changed = true
                }
            }
            if changed { mutable.imgDims = dims }
        }
        if let existing = mirrorRecord(for: entryId) {
            guard let copy = existing.copy() as? CKRecord else { return nil }
            BearyCloudKitRecord.update(copy, with: mutable)
            attachAssets(to: copy, entry: mutable)
            return copy
        }
        guard let record = BearyCloudKitRecord.record(for: mutable) else { return nil }
        attachAssets(to: record, entry: mutable)
        return record
    }

    /// asset 上传文件：恒明文原样（2026-12-23 云端加密去掉，
    /// 旧密文 asset 由迁移对账解密重写）。
    private func assetUploadURL(plaintextAt fileURL: URL, logicalPath: String) -> URL? {
        fileURL
    }

    /// 挂 asset：只在本地有字节时挂（内容哈希 key＋缓存文件在）。
    /// 旧服务端 key 的图没有本地字节，keys 照走、显示走服务端 CDN。
    /// image<i>/live<i> 按 images 位置对齐；video0/poster0 走 video 字段。
    /// 先清旧 asset 字段：图变少时高位旧 asset 不残留。
    /// 生产 schema 槽位只有 image0–11/live0–11：编辑器上限 9 张，但导入/
    /// 存量篇可超 12，前 12 张挂槽位兼容旧包，第 13 张起走
    /// EntryAttachment 溢出独立记录（见 BearyDiaryAttachmentStore
    /// 溢出节，iCloud/LAN 同附件腿、旧版描述符进 encPayload），
    /// 本地原图不动，避免 image12+ 字段不存在整篇保存被生产拒。
    private func attachAssets(to record: CKRecord, entry: Entry) {
        for index in 0..<12 {
            record["image\(index)"] = nil
            record["live\(index)"] = nil
        }
        record["video0"] = nil
        record["poster0"] = nil
        record["voice0"] = nil
        let recordName = record.recordID.recordName
        func attach(field: String, key: String?) {
            guard let key, let fileURL = Self.localMediaFileURL(forKey: key),
                  let uploadURL = self.assetUploadURL(
                      plaintextAt: fileURL,
                      logicalPath: "icloud/\(recordName)/\(field)") else { return }
            record[field] = CKAsset(fileURL: uploadURL)
        }
        if let images = entry.images {
            for (index, key) in images.prefix(12).enumerated() {
                attach(field: "image\(index)", key: key)
            }
            for (index, key) in images.prefix(12).enumerated() {
                attach(field: "live\(index)", key: entry.liveVideos?[key])
            }
        }
        attach(field: "video0", key: entry.videoKey)
        attach(field: "poster0", key: entry.videoPosterKey)
        attach(field: "voice0", key: entry.voiceKey)
    }
}


extension BearyCloudKitSync {

    /// 附件缺失后查本地源重传：失败记录挂过的每个 asset
    /// 槽位，本地媒体源都还在才重建记录重新入队；任一源
    /// 不在就不重建——重建会把 asset 字段清掉发出无图版，
    /// 宁可单条失败留待处理。重建失败恢复镜像原 asset
    /// 字段，不让镜像被半成品污染。
    func requeueEntryAfterAssetMissing(entryId: String,
                                       failedRecord: CKRecord) -> Bool {
        let assetFields = failedRecord.allKeys().filter {
            failedRecord[$0] is CKAsset
        }
        guard let entry = BearyEntrySyncStore.loadReadableEntries(
            accountId: accountId, byIds: [entryId])?.first else { return false }
        for field in assetFields {
            guard let key = Self.mediaKey(forAssetField: field, entry: entry),
                  Self.localMediaFileURL(forKey: key) != nil else { return false }
        }
        let mirror = mirrorRecord(for: entryId)
        let savedAssets: [(String, CKAsset)] = assetFields.compactMap { field in
            (mirror?[field] as? CKAsset).map { (field, $0) }
        }
        guard let record = recordForPublish(entry: entry) else { return false }
        for field in assetFields {
            guard let asset = record[field] as? CKAsset,
                  let fileURL = asset.fileURL,
                  FileManager.default.fileExists(atPath: fileURL.path) else {
                for (savedField, savedAsset) in savedAssets {
                    mirror?[savedField] = savedAsset
                }
                return false
            }
        }
        enqueueSave(record)
        return true
    }

    /// asset 槽位对应的媒体 key（与 attachAssets 同口径）。
    private static func mediaKey(forAssetField field: String,
                                 entry: Entry) -> String? {
        if field == "video0" { return entry.videoKey }
        if field == "poster0" { return entry.videoPosterKey }
        if field == "voice0" { return entry.voiceKey }
        if field.hasPrefix("image"), let index = Int(field.dropFirst("image".count)),
           let images = entry.images, images.indices.contains(index) {
            return images[index]
        }
        if field.hasPrefix("live"), let index = Int(field.dropFirst("live".count)),
           let images = entry.images, images.indices.contains(index) {
            return entry.liveVideos?[images[index]]
        }
        return nil
    }
}

// MARK: - CKSyncEngineDelegate

extension BearyCloudKitSync: CKSyncEngineDelegate {

    func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        _ = transportLifetime.performIfActive {
            guard isLifecycleActive, stateLock.withLock({ engine === syncEngine }) else { return }
            handleAuthorizedEvent(event, syncEngine: syncEngine)
        }
    }

    private func handleAuthorizedEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) {
        switch event {
        case .fetchedRecordZoneChanges(let changes):
            // 真实进度计数：本批已落镜像的记录数（下载总数
            // 引擎不报，只数已处理，不编百分比）。
            // Decode before taking stateLock. Keep malformed rows for the strict
            // hydration failure, but never mirror a verified foreign library.
            let incoming = changes.modifications.filter { change in
                guard !Self.isDevicePreference(change.record.recordID.recordName),
                      change.record.recordType != BearyCloudKitRecord.RecordType.setting
                        || BearyCloudKitRecord.isEncryptionMarker(change.record) else { return false }
                guard change.record.recordID.recordName.hasPrefix(BearyCloudKitRecord.shelfNamespace)
                else { return true }
                guard DiaryStamp.enabled else { return false }
                do { return try BearyCloudKitRecord.scopedAttachment(change.record, account: accountId) != nil }
                catch { return true }
            }
            let downloadedIds = Set(incoming.map { $0.record.recordID.recordName })
                .union(changes.deletions.map { $0.recordID.recordName }
                    .filter { !Self.isDevicePreference($0) && !$0.hasPrefix(BearyCloudKitRecord.shelfNamespace) })
            if !downloadedIds.isEmpty {
                BearyEntrySync.shared.noteSyncWork(accountId: accountId) {
                    $0.noteDownloaded(ids: downloadedIds)
                }
            }
            stateLock.withLock {
                guard engine === syncEngine else { return }
                for modification in incoming {
                    if Self.isLegacyPurgeRecordName(
                        modification.record.recordID.recordName) {
                        Self.noteLegacyPurgeRecordNames(
                            [modification.record.recordID.recordName])
                        continue
                    }
                    guard let (kind, id) = mirrorKind(
                        for: modification.record.recordID) else { continue }
                    setMirrorRecordLocked(
                        kind: kind, id: id, record: modification.record)
                    noteCheckpointRecordLocked(modification.record)
                }
                for deletion in changes.deletions {
                    if Self.isLegacyPurgeRecordName(
                        deletion.recordID.recordName) {
                        Self.clearLegacyPurgeRecordNames(
                            [deletion.recordID.recordName])
                        continue
                    }
                    guard let (kind, id) = mirrorKind(
                        for: deletion.recordID) else { continue }
                    removeMirrorRecordLocked(kind: kind, id: id)
                    noteCheckpointDeletionLocked(deletion.recordID)
                }
                if !changes.modifications.isEmpty
                    || !changes.deletions.isEmpty {
                    // 新到的 asset 字节还没落稳，检查点先停住，
                    // pullLatest 落稳后才推进。
                    assetsSecured = false
                }
            }
            if !changes.modifications.isEmpty || !changes.deletions.isEmpty {
                BearyICloudSyncActivity.noteChanges(accountId: accountId)
            }
        case .sentRecordZoneChanges(let sent):
            // outbox 结算集（本地化批2支5）：锁内只收集 id，锁外
            // 再摘表／记失败，锁序不嵌套。
            var settledSaveIds = Set<String>()
            var settledDeleteIds = Set<String>()
            var failedByEntryId: [String: Error] = [:]
            var assetMissingRecords: [CKRecord] = []
            let accepted = stateLock.withLock { () -> Bool in
                guard engine === syncEngine else { return false }
                for record in sent.savedRecords {
                    if settleSongLocked(record, error: nil, engine: syncEngine) { continue }
                    if Self.isLegacyPurgeRecordName(
                        record.recordID.recordName) {
                        Self.noteLegacyPurgeRecordNames(
                            [record.recordID.recordName])
                    } else if draftId(from: record.recordID) != nil {
                        settleDraftSave(record, succeeded: true, syncEngine: syncEngine)
                    } else if let (kind, id) = mirrorKind(for: record.recordID) {
                        setMirrorRecordLocked(kind: kind, id: id, record: record)
                        noteCheckpointRecordLocked(record)
                    }
                    if draftId(from: record.recordID) == nil {
                        pendingSaves.removeValue(forKey: record.recordID)
                    }
                    if let entryId = entryId(from: record.recordID) { settledSaveIds.insert(entryId) }
                }
                for recordID in sent.deletedRecordIDs {
                    if Self.isLegacyPurgeRecordName(recordID.recordName) {
                        Self.clearLegacyPurgeRecordNames(
                            [recordID.recordName])
                    } else if let (kind, id) = mirrorKind(for: recordID) {
                        removeMirrorRecordLocked(kind: kind, id: id)
                        noteCheckpointDeletionLocked(recordID)
                    }
                    pendingDeletes.remove(recordID)
                    if let entryId = entryId(from: recordID) { settledDeleteIds.insert(entryId) }
                }
                for failed in sent.failedRecordSaves {
                    if settleSongLocked(failed.record, error: failed.error, engine: syncEngine) { continue }
                    if draftId(from: failed.record.recordID) != nil {
                        settleDraftSave(failed.record, succeeded: false, syncEngine: syncEngine)
                    } else {
                        pendingSaves.removeValue(forKey: failed.record.recordID)
                    }
                    lastSendErrors[failed.record.recordID] = failed.error
                    if let entryId = entryId(from: failed.record.recordID),
                       failedByEntryId[entryId] == nil {
                        failedByEntryId[entryId] = failed.error
                    }
                    if (failed.error as? CKError).flatMap({ Self.syncFailure(from: $0) })?.kind
                        == .assetMissing {
                        assetMissingRecords.append(failed.record)
                    }
                }
                // failedRecordDeletes 是 [CKRecord.ID: CKError] 字典，不是结构体数组。
                for (recordID, error) in sent.failedRecordDeletes {
                    if Self.isLegacyPurgeRecordName(recordID.recordName),
                       (error as? CKError)?.code == .unknownItem {
                        Self.clearLegacyPurgeRecordNames(
                            [recordID.recordName])
                    }
                    pendingDeletes.remove(recordID)
                    lastSendErrors[recordID] = error
                    if let entryId = entryId(from: recordID),
                       failedByEntryId[entryId] == nil {
                        failedByEntryId[entryId] = error
                    }
                }
                return true
            }
            guard accepted else { return }
            // 发送成功摘表、失败记 attempts＋退避（重启后按表
            // 恢复待发集并继续退避，不再只靠内存 pending）。
            // 真实进度分子：服务端已确认 saved／deleted 的记录；
            // 失败不计完成，比例停在真完成率。
            let confirmedIds = stateLock.withLock {
                Set(sent.savedRecords.compactMap { record -> String? in
                    let key = record.recordID
                    return songBatch[key] == nil || songReceipts.contains(key) ? key.recordName : nil
                })
            }
                .union(sent.deletedRecordIDs.map { $0.recordName })
            if !confirmedIds.isEmpty {
                BearyEntrySync.shared.noteSyncWork(accountId: accountId) {
                    $0.completeUpload(ids: confirmedIds)
                }
            }
            _ = BearySyncOutbox.clear(accountId: accountId, entryIds: settledSaveIds, op: .save)
            _ = BearySyncOutbox.clear(accountId: accountId, entryIds: settledDeleteIds, op: .delete)
            if !sent.savedRecords.isEmpty || !sent.deletedRecordIDs.isEmpty {
                BearyICloudSyncActivity.noteChanges(accountId: accountId)
            }
            // 附件缺失单条处置：查本地源，源还在就重建记录
            // 重新入队重传（本轮仍按失败报，文案说附件问题，
            // 不当断网）；源也不在只标这一条失败，其余条目
            // 照常。非日记记录（头像／封面／附件腿）各腿
            // 下一轮按本地源重建，这里不代劳。
            for record in assetMissingRecords {
                if let entryId = entryId(from: record.recordID) {
                    _ = requeueEntryAfterAssetMissing(entryId: entryId,
                                                      failedRecord: record)
                }
            }
            // 逐条分类记账：空间满只停这几条（blocked 带路
            // 后缀）、限流按 retryAfter 下限、部分失败只记
            // 子错误点名的 id、其余走原退避。不再一锅烩
            // 全表 attempts+1。
            var blockedIds = Set<String>()
            var throttledIds = Set<String>()
            var throttledRetryAfter: Double?
            var plainIds = Set<String>()
            for (entryId, error) in failedByEntryId {
                let failure = (error as? CKError).flatMap { Self.syncFailure(from: $0) }
                switch failure?.kind {
                case .storageFull:
                    blockedIds.insert(entryId)
                    if let failure { blockedIds.formUnion(failure.failedEntryIds) }
                case .throttled:
                    throttledIds.insert(entryId)
                    if let retryAfter = failure?.retryAfterSeconds {
                        throttledRetryAfter = max(throttledRetryAfter ?? retryAfter, retryAfter)
                    }
                case .assetMissing, .partial:
                    if let failure, !failure.failedEntryIds.isEmpty {
                        plainIds.formUnion(failure.failedEntryIds)
                    } else {
                        plainIds.insert(entryId)
                    }
                default:
                    plainIds.insert(entryId)
                }
            }
            // 同一条被多类点名时只记一次：停重试 > 限流 > 普通。
            throttledIds.subtract(blockedIds)
            plainIds.subtract(blockedIds)
            plainIds.subtract(throttledIds)
            let nowMs = Date.nowMs
            var receipts: [(Set<String>, BearySyncOutbox.FailureReceipt)] = []
            if !blockedIds.isEmpty {
                let receipt = BearySyncOutbox.recordFailure(
                    accountId: accountId, entryIds: blockedIds,
                    error: "icloud storage full", nowMs: nowMs,
                    jitterUnit: Double.random(in: 0...1),
                    blockedReason: "storageFull:icloud")
                receipts.append((blockedIds, receipt))
            }
            if !throttledIds.isEmpty {
                let receipt = BearySyncOutbox.recordFailure(
                    accountId: accountId, entryIds: throttledIds,
                    error: "icloud throttled", nowMs: nowMs,
                    jitterUnit: Double.random(in: 0...1),
                    minimumDelaySeconds: throttledRetryAfter)
                receipts.append((throttledIds, receipt))
            }
            if !plainIds.isEmpty {
                let receipt = BearySyncOutbox.recordFailure(
                    accountId: accountId, entryIds: plainIds,
                    error: "icloud send failed", nowMs: nowMs,
                    jitterUnit: Double.random(in: 0...1))
                receipts.append((plainIds, receipt))
            }
            if !receipts.isEmpty {
                let persisted = receipts.allSatisfy { ids, receipt in
                    receipt.persisted && receipt.matchedIDs == ids
                }
                let retry = receipts.compactMap { $0.1.automaticRetryAtMs }.min()
                stateLock.withLock {
                    guard engine === syncEngine else { return }
                    lastSendOutboxPersisted = (lastSendOutboxPersisted ?? true) && persisted
                    if let retry {
                        lastSendOutboxRetryAtMs = min(lastSendOutboxRetryAtMs ?? retry, retry)
                    }
                }
            }
        case .accountChange:
            // Apple ID 变了：本 transport 的引擎与镜像全部作废；路由层丢弃
            // 本 transport、让下一轮 kick 重建（新账号的全量拉起）。
            // 注意：这里不碰 beary 登录态——iCloud 不依赖 beary 登录。
            // 旧账号检查点一并清掉，不留给新账号误恢复。
            BearyCloudKitCheckpointStore.clear()
            stop()
            let hook = onAccountChange
            DispatchQueue.main.async { hook?() }
        case .fetchedDatabaseChanges(let changes):
            // D22：同步区被删（系统设置删 iCloud 数据）即停同步
            // 弹确认，不等下一轮 fetch 报错、更不自动重建推回。
            if changes.deletions.contains(where: {
                $0.zoneID.zoneName == Self.zoneName
            }) {
                noteZoneDeletedWhileRunning()
            }
        case .stateUpdate(let update):
            // 只缓冲不立刻落盘：等镜像与资产落稳后先镜像后
            // token 一起推进（commitCheckpointIfReady）。
            // 与已落盘的相同则不记脏，无变化轻探零写盘。
            stateLock.withLock {
                guard engine === syncEngine else { return }
                pendingStateSerialization = update.stateSerialization
                checkpointStateDirty =
                    (try? JSONEncoder().encode(update.stateSerialization))
                        != lastCommittedStateData
            }
        case .willSendChanges:
            stateLock.withLock {
                guard engine === syncEngine else { return }
                if var active = draftSendCycle {
                    guard active.engineID == ObjectIdentifier(syncEngine) else { return }
                    active.overlap()
                    draftSendCycle = active
                } else {
                    draftSendCycle = BearyDraftSendCycle(engine: syncEngine)
                }
            }
        case .didSendChanges:
            stateLock.withLock {
                guard engine === syncEngine, var active = draftSendCycle,
                      active.engineID == ObjectIdentifier(syncEngine) else { return }
                if active.finish(engine: syncEngine) {
                    sentAttachmentRecords.removeValue(forKey: active.token)
                    songFlights = songFlights.filter { $0.value.cycle != active.token }
                    // Release only this engine/cycle's unfinished leases, never
                    // the pending records. Overlapping unidentified cycles
                    // do not settle; explicit sync can retry.
                    let unfinished = providedDraftSaves.filter {
                        $0.value.engineID == active.engineID && $0.value.cycle == active.token
                    }
                    for (id, lease) in unfinished {
                        providedDraftSaves.removeValue(forKey: id)
                        if pendingSaves[id] != nil && pendingSaves[id] !== lease.outgoing
                            && !pendingDeletes.contains(id) {
                            syncEngine.state.add(pendingRecordZoneChanges: [.saveRecord(id)])
                        }
                    }
                    draftSendCycle = nil
                } else {
                    draftSendCycle = active
                }
            }
        case .sentDatabaseChanges,
             .willFetchChanges, .didFetchChanges,
             .willFetchRecordZoneChanges, .didFetchRecordZoneChanges:
            // 单 zone，其余数据库级变化无要处理。
            break
        }
    }

    /// A delete has no record-provider callback; re-read current local proof and
    /// pending ownership after building the async batch, before SDK submission.
    private func revalidateBatchDeletionProof(_ requested: Set<CKRecord.ID>, batch: UUID,
                                              syncEngine: CKSyncEngine) -> Bool {
        guard isLifecycleActive, stateLock.withLock({ engine === syncEngine }) else { return false }
        let pending = stateLock.withLock { pendingDeletes }
        let purged = BearyTombstoneStore.ids(.purge, accountId: accountId)
        // The initial batch-selection memo cannot authorize this later boundary.
        var freshProofs: [String: Bool] = [:]
        let rejected = BearyCloudBatchBoundary.rejected(
            requested: requested, pending: pending,
            maySubmit: { maySubmitExistingDelete($0, purged: purged, privateProofs: &freshProofs) })
        let samePurgeSet = BearyTombstoneStore.ids(.purge, accountId: accountId) == purged
        return transportLifetime.performIfActive {
            guard isLifecycleActive else { return false }
            return stateLock.withLock {
                guard engine === syncEngine, diaryBuilds.unchanged(batch, ids: requested) else { return false }
                // A save/restoration may have superseded a pending delete while
                // the batch or the byte proof suspended/ran. Never recreate it.
                let noLongerPending = requested.filter {
                    !pendingDeletes.contains($0) || pendingSaves[$0] != nil
                }
                let invalid = rejected.union(noLongerPending)
                if !invalid.isEmpty {
                    syncEngine.state.remove(pendingRecordZoneChanges: invalid.map { .deleteRecord($0) })
                }
                // Own pending and durable outbox are deliberately untouched.
                // The next explicit sync may reannounce still-authorized work.
                return invalid.isEmpty && samePurgeSet
            }
        } ?? false
    }

    /// Supply only one immutable draft per recordID until its send event
    /// settles. In particular do not hand a stale asset repair to the SDK
    /// after replacement of its original mirror or local byte generation.
    private func provideDraftSave(_ recordID: CKRecord.ID, draftId: String,
                                  syncEngine: CKSyncEngine, cycle: UUID, batch: UUID) -> CKRecord? {
        guard let snapshot = stateLock.withLock({ () -> (CKRecord, DraftAssetRepairExpectation?)? in
            guard engine === syncEngine, draftSendCycle?.permits(engine: syncEngine, token: cycle) == true,
                  !pendingDeletes.contains(recordID), providedDraftSaves[recordID] == nil,
                  let outgoing = pendingSaves[recordID] else { return nil }
            return (outgoing, pendingDraftAssetRepairs[recordID])
        }) else { return nil }
        let (outgoing, repair) = snapshot
        var bytesStillValid = true
        if let repair {
            if let hashes = BearyCloudKitRecord.stringArray(outgoing, "mediaHashes"),
               let assets = outgoing["mediaAssets"] as? [CKAsset], hashes.count == assets.count {
                bytesStillValid = zip(hashes, assets).allSatisfy { hash, asset in
                    guard let url = asset.fileURL,
                          let canonical = Self.canonicalDraftRepairURL(hash: hash),
                          url.standardizedFileURL == canonical.standardizedFileURL else { return false }
                    return Self.isVerifiedDraftRepairFile(url, hash: hash)
                } && repair.mediaGeneration == Self.currentMediaPurgeGeneration()
            } else {
                bytesStillValid = false
            }
        }
        return transportLifetime.performIfActive { () -> CKRecord? in
            guard isLifecycleActive else { return nil }
            return stateLock.withLock { () -> CKRecord? in
                guard engine === syncEngine,
                      draftSendCycle?.permits(engine: syncEngine, token: cycle) == true,
                      providedDraftSaves[recordID] == nil,
                      !pendingDeletes.contains(recordID),
                      pendingSaves[recordID] === outgoing else { return nil }
                if let repair {
                    guard bytesStillValid, repair.outgoing === outgoing,
                          pendingDraftAssetRepairs[recordID]?.outgoing === outgoing,
                          draftMirror[draftId] === repair.original,
                          outgoing.recordChangeTag == repair.original.recordChangeTag else {
                        // This exact optional repair is obsolete; never discard
                        // a replacement save/tombstone that arrived meanwhile.
                        pendingSaves.removeValue(forKey: recordID)
                        pendingDraftAssetRepairs.removeValue(forKey: recordID)
                        syncEngine.state.remove(pendingRecordZoneChanges: [.saveRecord(recordID)])
                        return nil
                    }
                }
                providedDraftSaves[recordID] = DraftSendLease(
                    outgoing: outgoing, baseline: draftMirror[draftId], draftId: draftId, repair: repair,
                    engineID: ObjectIdentifier(syncEngine), cycle: cycle, batch: batch)
                return outgoing
            }
        } ?? nil
    }

    /// The SDK batch construction is asynchronous even after its provider
    /// has returned a record. Recheck an optional repair at this last
    /// local submission boundary, without touching a newer pending save.
    private func revalidateDraftRepairBatch(_ requested: Set<CKRecord.ID>,
                                            syncEngine: CKSyncEngine, cycle: UUID?, batch: UUID) -> Bool {
        let generation = Self.currentMediaPurgeGeneration()
        return transportLifetime.performIfActive {
            guard isLifecycleActive else { return false }
            return stateLock.withLock {
                guard engine === syncEngine else { return false }
                if !requested.isEmpty {
                    guard let cycle, draftSendCycle?.permits(engine: syncEngine, token: cycle) == true else { return false }
                }
                for id in requested {
                    guard let lease = providedDraftSaves[id], lease.batch == batch,
                          lease.engineID == ObjectIdentifier(syncEngine), lease.cycle == cycle,
                          let repair = lease.repair else { continue }
                    guard pendingSaves[id] === lease.outgoing,
                          !pendingDeletes.contains(id),
                          draftMirror[lease.draftId] === repair.original,
                          lease.outgoing.recordChangeTag == repair.original.recordChangeTag,
                          generation == repair.mediaGeneration else { return false }
                }
                return true
            }
        } ?? false
    }

    private func releaseRejectedDraftBatch(syncEngine: CKSyncEngine, cycle: UUID?, batch: UUID) {
        stateLock.withLock {
            guard engine === syncEngine, let cycle,
                  draftSendCycle?.token == cycle else { return }
            for (id, lease) in providedDraftSaves.filter({
                $0.value.engineID == ObjectIdentifier(syncEngine) && $0.value.cycle == cycle && $0.value.batch == batch
            }) {
                // This batch never left the process; pending records remain.
                if providedDraftSaves[id]?.outgoing === lease.outgoing {
                    providedDraftSaves.removeValue(forKey: id)
                }
            }
        }
    }

    /// Only the provider's lease may settle a draft save. Called under
    /// stateLock, after a real SDK save/failure event for the same recordID.
    /// A subsequent local pending save remains scheduled; a subsequent
    /// mirror fetch must not be rolled back by an older acknowledgement.
    private func settleDraftSave(_ record: CKRecord, succeeded: Bool, syncEngine: CKSyncEngine) {
        let id = record.recordID
        guard engine === syncEngine, let active = draftSendCycle,
              active.permits(engine: syncEngine, token: active.token),
              let lease = providedDraftSaves[id],
              lease.engineID == ObjectIdentifier(syncEngine), lease.cycle == active.token,
              let expected = BearyCloudKitRecord.draftRecord(from: lease.outgoing),
              let actual = BearyCloudKitRecord.draftRecord(from: record), actual == expected,
              BearyCloudKitRecord.stringArray(record, "mediaHashes") ==
                BearyCloudKitRecord.stringArray(lease.outgoing, "mediaHashes") else { return }
        providedDraftSaves.removeValue(forKey: id)
        if succeeded,
           BearyDraftSendOwnership.sameIdentity(current: draftMirror[lease.draftId], sent: lease.baseline) {
            setMirrorRecordLocked(kind: "draft", id: lease.draftId, record: record)
            noteCheckpointRecordLocked(record)
        }
        if BearyDraftSendOwnership.sameIdentity(current: pendingSaves[id], sent: lease.outgoing) {
            pendingSaves.removeValue(forKey: id)
            pendingDraftAssetRepairs.removeValue(forKey: id)
        } else if pendingSaves[id] != nil, !pendingDeletes.contains(id) {
            engine?.state.add(pendingRecordZoneChanges: [.saveRecord(id)])
        }
    }

    // Use the transport's existing identity, including a resolved local-only
    // account. The post-publish refetch gate requires a signed-in user.
    private struct DiaryBatchOwner {
        let identity: BearyTransportCommitIdentity
        let session = SessionManager.shared.currentSessionGeneration
        let owner = BearyPeoplePublicationFence.shared.rowOwnerGeneration
        let mutation = BearyLocalClearDurableState.captureLocalMutation()
        let clear = BearyCloudKitCheckpointStore.currentClearEpoch
        let bucket = BearyEntrySync.shared.purgeGeneration(forAccountId: BearyEntrySyncStore.localBucketAccountId)
        let admitted: Bool

        init(_ transport: BearyCloudKitSync) {
            let ticket = BearyTransportCommitIdentity(accountId: transport.accountId, transport: transport)
            identity = ticket
            admitted = ticket.isCurrent(transport: transport)
                && BearyCloudBatchBoundary.matchesDiaryAccount(transport.accountId, auth: BearyAPI.shared.authAccountId)
                && !BearyLocalClearDurableState.hasUnresolved
        }

        func current(_ transport: BearyCloudKitSync) -> Bool {
            admitted && identity.isCurrent(transport: transport)
                && BearyCloudBatchBoundary.matchesDiaryAccount(transport.accountId, auth: BearyAPI.shared.authAccountId)
                && SessionManager.shared.currentSessionGeneration == session
                && BearyPeoplePublicationFence.shared.rowOwnerGeneration == owner
                && BearyLocalClearDurableState.acceptsLocalMutation(mutation)
                && !BearyLocalClearDurableState.hasUnresolved
                && BearyCloudKitCheckpointStore.currentClearEpoch == clear
                && BearyEntrySync.shared.purgeGeneration(forAccountId: BearyEntrySyncStore.localBucketAccountId) == bucket
        }

        func commit(_ source: BearyEntrySyncStore.RowSnapshot, on transport: BearyCloudKitSync,
                    install: () -> Bool) -> Bool {
            BearyLocalClearDurableState.withLocalMutation(mutation) {
                BearyPeoplePublicationFence.shared.installRefetch(source: source, authorized: { current(transport) }) {
                    BearySyncRouter.withPhotoRecoveryEpoch(identity.routeEpoch, commit: install)
                }
            } ?? false
        }
    }

    // Only the final in-memory handoff runs under the existing publication
    // fence. Neither the transport nor engine lock may wait here. A missed
    // handoff leaves both pending collections available for the next build.
    private func acceptsDiaryHandoff(_ batch: UUID, syncEngine: CKSyncEngine, cycle: UUID?,
                                     owner: DiaryBatchOwner,
                                     source: BearyEntrySyncStore.RowSnapshot?,
                                     saves: Set<CKRecord.ID>, deletes: Set<CKRecord.ID>) -> Bool {
        guard isLifecycleActive, let cycle, let source else { return false }
        return owner.commit(source, on: self) {
            transportLifetime.tryPerformIfActive {
                guard stateLock.try() else { return false }
                defer { stateLock.unlock() }
                guard engine === syncEngine,
                      draftSendCycle?.permits(engine: syncEngine, token: cycle) == true else { return false }
                guard diaryBuilds.accepts(batch, saves: saves, deletes: deletes,
                                          pendingSaves: pendingSaves, pendingDeletes: pendingDeletes,
                                          recordID: { $0.recordID }) else { return false }
                return BearyICloudAccountGate.withConfirmedAccountPhotoCommit {
                    guard Self.deletingLock.try() else { return false }
                    defer { Self.deletingLock.unlock() }
                    guard !Self.deletingCloudData else { return false }
                    diaryBuilds.end(batch)
                    return true
                }
            } ?? false
        }
    }

    // Called outside stateLock. Re-evaluate queued saves on automatic retries too.
    // A new record type needs an explicit ownership classification.
    private func admitsQueuedSave(_ record: CKRecord, proof: BearyEntrySync.DiaryAdmission?) -> Bool {
        typealias Kind = BearyCloudKitRecord.RecordType
        guard record.recordType != Kind.setting, !Self.isDevicePreference(record.recordID.recordName) else { return false }
        switch record.recordType {
        case Kind.bookmark:
            guard let row = BearyCloudKitRecord.bookmark(from: record) else { return false }
            return proof?.permits(.bookmark, row.entryId) == true
        case Kind.assignment:
            guard let row = BearyCloudKitRecord.assignmentRecord(from: record) else { return false }
            return proof?.permits(.assignment, row.entryId) == true
        case Kind.attachment:
            guard let row = BearyCloudKitRecord.attachment(from: record) else { return false }
            guard proof?.permits(.attachment, row.entryId) == true,
                  let permit = objc_getAssociatedObject(record, Self.attachmentContext) as? AttachmentPermit
            else { return false }
            return permit.inventory.account == accountId && permit.accepts(record)
        case Kind.profileAssets:
            guard isProfileAssetsRecord(record.recordID), let proof, proof.current,
                  let set = BearyCloudKitRecord.profileAssets(from: record) else { return false }
            if let mirror = stateLock.withLock({ profileAssetsMirror }) {
                guard mirror.recordChangeTag == record.recordChangeTag,
                      let remote = BearyCloudKitRecord.profileAssets(from: mirror),
                      set.avatar == remote.avatar,
                      set.diaryOnly.legacyExchange(remote: remote.diaryOnly, proof: proof).outgoing == set.diaryOnly else { return false }
            } else if record.recordChangeTag != nil || set.avatar != .empty { return false }
            let hashes = BearyCloudKitRecord.stringArray(record, "commentHashes") ?? []
            let assets = record["commentAssets"] as? [CKAsset] ?? []
            guard hashes.count == assets.count,
                  Set(hashes).isSubset(of: Set(set.liveCommentImageHashes)) else { return false }
            return set.comments.allSatisfy { proof.permits(.comment, $0.entryId) } && proof.current
        case Kind.trash:
            return BearyCloudKitRecord.admitsTrashPayload(record, proof: proof)
        case Kind.entry, Kind.draft, Kind.book, Kind.purge, Kind.template:
            return true // existing diary, draft and causal deletion owners below
        default: return false
        }
    }

    func nextRecordZoneChangeBatch(
        _ context: CKSyncEngine.SendChangesContext,
        syncEngine: CKSyncEngine
    ) async -> CKSyncEngine.RecordZoneChangeBatch? {
        // 只回本回调 scope 内的改动（scope 之外的会报 invalidArguments）。
        // 本引擎只管 BearySync 一个 zone，但 scope 可能被引擎收窄；
        // zoneIDs 在当前 SDK 上不在 SendChangesOptions 上，在 scope 上。
        // D22：指纹门待确认时待发集一律不交出（引擎自动同步也
        // 不许把旧日记推进新账号／重建被删的区）。
        guard isLifecycleActive, stateLock.withLock({ engine === syncEngine }),
              !BearyICloudAccountGate.isPending else { return nil }
        let batch = UUID()
        let owner = DiaryBatchOwner(self)
        let source = BearyEntrySyncStore.RowSnapshot.capture()
        let snapshot = stateLock.withLock { () -> ([CKSyncEngine.PendingRecordZoneChange], UUID?)? in
            guard engine === syncEngine else { return nil }
            let cycle = draftSendCycle.flatMap {
                $0.permits(engine: syncEngine, token: $0.token) ? $0.token : nil
            }
            var list: [CKSyncEngine.PendingRecordZoneChange] = []
            for id in pendingSaves.keys where !withdrawnSaves.contains(id) && (draftId(from: id) == nil || cycle != nil) {
                list.append(.saveRecord(id))
            }
            for id in pendingDeletes { list.append(.deleteRecord(id)) }
            if !songBatch.isEmpty {
                // Reserve this send for exact song objects. Replacements remain
                // in pendingSaves and the body outbox for their own send.
                list = list.filter { change in
                    guard case .saveRecord(let id) = change, let row = songBatch[id] else { return false }
                    return pendingSaves[id] === row && songFlights[id] == nil
                }
            }
            diaryBuilds.begin(batch)
            return (list, cycle)
        }
        guard let (pending, cycle) = snapshot else { return nil }
        var handedOff = false
        defer {
            if !handedOff { stateLock.withLock { diaryBuilds.end(batch) } }
        }
        let purged = BearyTombstoneStore.ids(.purge, accountId: accountId)
        var privateProofs: [String: Bool] = [:]
        var blocked: [CKSyncEngine.PendingRecordZoneChange] = []
        let admission = BearyEntrySync.diaryAdmission(accountId: accountId)
        let inScope = pending.filter { change in
            guard context.options.scope.contains(change) else { return false }
            if case .saveRecord(let id) = change {
                guard let record = stateLock.withLock({ pendingSaves[id] }) else { return false }
                guard admitsQueuedSave(record, proof: admission) else {
                    blocked.append(change)
                    return false
                }
                return true
            }
            guard case .deleteRecord(let recordID) = change else { return true }
            guard maySubmitExistingDelete(recordID, purged: purged, privateProofs: &privateProofs) else {
                blocked.append(change)
                return false
            }
            return true
        }
        // Leave durable outbox and own pending set intact, but withdraw the
        // automatic engine delegate's ineligible requests to avoid hot retries.
        if !blocked.isEmpty {
            let blockedIDs = Set(blocked.compactMap { change -> CKRecord.ID? in
                switch change {
                case .saveRecord(let id), .deleteRecord(let id): return id
                @unknown default: return nil
                }
            })
            // A stale rejection must not withdraw a replacement delete.
            if blockedIDs.contains(where: { entryId(from: $0) != nil }) {
                guard owner.current(self), source?.current() == true else { return nil }
            }
            guard stateLock.withLock({
                guard engine === syncEngine, diaryBuilds.unchanged(batch, ids: blockedIDs) else { return false }
                for change in blocked {
                    if case .saveRecord(let id) = change { withdrawnSaves.insert(id) }
                }
                syncEngine.state.remove(pendingRecordZoneChanges: blocked)
                return true
            }) else { return nil }
        }
        guard !inScope.isEmpty else { return nil }
        let attachments = stateLock.withLock {
            inScope.compactMap { change -> CKRecord? in
                guard case .saveRecord(let id) = change, let row = pendingSaves[id],
                      row.recordType == BearyCloudKitRecord.RecordType.attachment else { return nil }
                return row
            }
        }
        @Sendable func attachmentCurrent() -> Bool {
            guard !attachments.isEmpty else { return true }
            guard let cycle, owner.current(self), admission?.current == true,
                  attachments.allSatisfy({ self.admitsQueuedSave($0, proof: admission) }) else { return false }
            return self.stateLock.withLock {
                self.engine === syncEngine &&
                    self.draftSendCycle?.permits(engine: syncEngine, token: cycle) == true &&
                    attachments.allSatisfy { self.pendingSaves[$0.recordID] === $0 }
            }
        }
        let dependentSaves = inScope.contains { change in
            guard case .saveRecord(let id) = change,
                  let record = stateLock.withLock({ pendingSaves[id] }) else { return false }
            return !admitsQueuedSave(record, proof: nil)
        }
        let deletionIDs = Set(inScope.compactMap { change -> CKRecord.ID? in
            guard case .deleteRecord(let recordID) = change else { return nil }
            return recordID
        })
        let diarySaves = Set(inScope.compactMap { change -> CKRecord.ID? in
            guard case .saveRecord(let id) = change, entryId(from: id) != nil else { return nil }
            return id
        })
        let diaryDeletes = deletionIDs.filter { entryId(from: $0) != nil }
        let sendingSongs = stateLock.withLock { songBatch.filter { diarySaves.contains($0.key) && pendingSaves[$0.key] === $0.value } }
        guard songsCurrent(sendingSongs) else { return nil }
        let hasDiary = !diarySaves.isEmpty || !diaryDeletes.isEmpty
        if hasDiary {
            guard cycle != nil, owner.current(self), source?.current() == true else { return nil }
        }
        let draftSaveIDs = Set(inScope.compactMap { change -> CKRecord.ID? in
            guard case .saveRecord(let recordID) = change, draftId(from: recordID) != nil else { return nil }
            return recordID
        })
        // SDK callback and this nonisolated async boundary run off the UI actor.
        // Nothing validated before construction is assumed still valid after await.
        let result = await BearyCloudBatchBoundary.build(
            make: {
                await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: inScope) { [weak self] recordID in
                    guard let self, self.isLifecycleActive,
                          self.stateLock.withLock({ self.engine === syncEngine }) else { return nil }
                    if let draftId = self.draftId(from: recordID) {
                        guard let cycle else { return nil }
                        return self.provideDraftSave(recordID, draftId: draftId, syncEngine: syncEngine,
                                                     cycle: cycle, batch: batch)
                    }
                    if self.entryId(from: recordID) != nil {
                        guard let cycle, diarySaves.contains(recordID),
                              owner.current(self), source?.current() == true else { return nil }
                        return self.stateLock.withLock {
                            guard self.engine === syncEngine,
                                  self.draftSendCycle?.permits(engine: syncEngine, token: cycle) == true,
                                  self.diaryBuilds.unchanged(batch, ids: [recordID]),
                                  !self.pendingDeletes.contains(recordID) else { return nil }
                            if !self.songBatch.isEmpty {
                                guard let exact = sendingSongs[recordID],
                                      self.pendingSaves[recordID] === exact,
                                      self.songBatch[recordID] === exact else { return nil }
                                return exact
                            }
                            return self.pendingSaves[recordID]
                        }
                    }
                    guard let record = self.stateLock.withLock({ self.pendingSaves[recordID] }),
                          self.admitsQueuedSave(record, proof: admission) else { return nil }
                    if record.recordType == BearyCloudKitRecord.RecordType.attachment,
                       !attachments.contains(where: { $0 === record }) { return nil }
                    return record
                }
            },
            validateAfterBuild: {
                attachmentCurrent() && (!dependentSaves || (owner.current(self) && admission?.current == true))
                    && (!hasDiary || (owner.current(self) && source?.current() == true))
                    && self.revalidateBatchDeletionProof(deletionIDs, batch: batch, syncEngine: syncEngine)
                    && self.revalidateDraftRepairBatch(draftSaveIDs, syncEngine: syncEngine,
                                                       cycle: cycle, batch: batch)
            })
        // The helper itself can suspend after validation. Recheck the
        // original engine, owner, source and pending intent at handoff.
        guard songsCurrent(sendingSongs) else {
            releaseRejectedDraftBatch(syncEngine: syncEngine, cycle: cycle, batch: batch)
            return nil
        }
        let gate = BearyPaths.restoreAdmission
        let reader = attachments.isEmpty ? nil : gate.beginAttachmentRead()
        defer { if reader != nil { gate.endAttachmentRead() } }
        guard let result, !Task.isCancelled, attachments.isEmpty || reader != nil,
              attachmentCurrent(), !dependentSaves || (owner.current(self) && admission?.current == true),
              !hasDiary || acceptsDiaryHandoff(batch, syncEngine: syncEngine, cycle: cycle,
                                                owner: owner, source: source,
                                                saves: diarySaves, deletes: diaryDeletes) else {
            releaseRejectedDraftBatch(syncEngine: syncEngine, cycle: cycle, batch: batch)
            return nil
        }
        if !attachments.isEmpty {
            guard let cycle, attachmentCurrent(), stateLock.withLock({
                guard engine === syncEngine, draftSendCycle?.permits(engine: syncEngine, token: cycle) == true,
                      attachments.allSatisfy({ pendingSaves[$0.recordID] === $0 }) else { return false }
                sentAttachmentRecords[cycle, default: []].append(contentsOf: attachments)
                return true
            }) else {
                releaseRejectedDraftBatch(syncEngine: syncEngine, cycle: cycle, batch: batch)
                return nil
            }
        }
        if !sendingSongs.isEmpty {
            guard let cycle, owner.current(self), source?.current() == true,
                  stateLock.withLock({
                guard engine === syncEngine, draftSendCycle?.permits(engine: syncEngine, token: cycle) == true,
                      diarySaves == Set(sendingSongs.keys) else { return false }
                var flights: [CKRecord.ID: SongFlight] = [:]
                for (id, sent) in sendingSongs {
                    guard songBatch[id] === sent, pendingSaves[id] === sent,
                          !pendingDeletes.contains(id), songFlights[id] == nil,
                          case .valid(let version) = BearyCloudKitRecord.songVersion(sent) else { return false }
                    flights[id] = SongFlight(cycle: cycle, outgoing: sent, version: version)
                }
                songFlights.merge(flights) { _, next in next }
                return true
            }) else { return nil }
        }
        handedOff = hasDiary
        return result
    }
}

/// A small SDK-independent seam for testing the actual suspension boundary.
enum BearyCloudBatchBoundary {
    // The transport identity already checks the resolved session. A nil
    // API account is valid only for that resolved local session.
    static func matchesDiaryAccount(_ accountId: Int, auth: Int?) -> Bool {
        accountId == (auth ?? SessionManager.localAccountId)
    }

    // Revocation only. Keep changes for the lifetime of a build, never
    // infer a successful send or an outbox acknowledgement from this map.
    struct DiaryBuilds<ID: Hashable> {
        private var changed: [UUID: Set<ID>] = [:]

        mutating func begin(_ batch: UUID) { changed[batch] = [] }
        mutating func end(_ batch: UUID) { changed.removeValue(forKey: batch) }

        mutating func replaced(_ id: ID) {
            for batch in Array(changed.keys) { changed[batch]?.insert(id) }
        }

        func unchanged(_ batch: UUID, ids: Set<ID>) -> Bool {
            changed[batch]?.isDisjoint(with: ids) == true
        }

        func accepts<Record>(_ batch: UUID, saves: Set<ID>, deletes: Set<ID>,
                             pendingSaves: [ID: Record], pendingDeletes: Set<ID>,
                             recordID: (Record) -> ID) -> Bool {
            unchanged(batch, ids: saves) && unchanged(batch, ids: deletes)
                && saves.allSatisfy { pendingSaves[$0].map(recordID) == $0 && !pendingDeletes.contains($0) }
                && deletes.allSatisfy { pendingDeletes.contains($0) && pendingSaves[$0] == nil }
        }
    }

    static func rejected<ID: Hashable>(requested: Set<ID>, pending: Set<ID>,
                                      maySubmit: (ID) -> Bool) -> Set<ID> {
        Set(requested.filter { !pending.contains($0) || !maySubmit($0) })
    }

    static func build<Batch>(make: () async -> Batch?,
                             validateAfterBuild: () -> Bool) async -> Batch? {
        guard let batch = await make(), validateAfterBuild() else { return nil }
        return batch
    }
}

/// async 串行队列（FIFO 互斥）：后入队的操作等前一个完成
/// （成败都算）才跑，不合流、不丢弃。纯逻辑，单测直测；
/// 操作内部不得再入队同一队列（会等自己）。
final class BearyAsyncSerialQueue: @unchecked Sendable {
    private let lock = NSLock()
    private var tail: Task<Void, Never>?

    func run<T>(_ operation: @escaping @Sendable () async throws -> T) async throws -> T {
        let task: Task<T, Error> = lock.withLock {
            let previous = tail
            let created = Task<T, Error> {
                if let previous { await previous.value }
                return try await operation()
            }
            tail = Task { _ = try? await created.value }
            return created
        }
        return try await task.value
    }
}
