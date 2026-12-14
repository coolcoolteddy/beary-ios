import UIKit

// O-2 拆分：在途写落盘／防重复点按／未登录拦截／空态（自 BearyNativeCommon.swift 纯搬移，零行为变化）


// MARK: - 在途写落盘（数据同步审阅 #7）
// 改资料的在途写落盘：保存开始时记一笔，落定清掉；被杀或断网时
// 记录留着，进页恢复填回。删除不再走在途落盘续传——删除先写
// 本地墓碑（回收站桶＋日文件摘篇）为唯一真相，传播走同步路
// （BearyTombstonePropagation），旧删除记录启动时迁移成墓碑。

/// 磁盘小文件读写（DM 待发文件同款：Application Support 下按账号分文件，
/// JSON 编解码、原子写；读失败按缺失处理，不抛错）。
private enum BearyInflightPersistIO {
    static func fileURL(name: String, accountId: Int) -> URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        if !FileManager.default.fileExists(atPath: base.path) {
            try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true, attributes: nil)
        }
        return base.appendingPathComponent("\(name)_\(accountId).json")
    }

    static func save<T: Encodable>(_ value: T, name: String, accountId: Int) {
        guard let url = fileURL(name: name, accountId: accountId),
              let data = try? JSONEncoder().encode(value) else { return }
        try? data.write(to: url, options: .atomic)
    }

    static func load<T: Decodable>(_ type: T.Type, name: String, accountId: Int) -> T? {
        guard let url = fileURL(name: name, accountId: accountId),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    static func remove(name: String, accountId: Int) {
        guard let url = fileURL(name: name, accountId: accountId) else { return }
        try? FileManager.default.removeItem(at: url)
    }
}


/// 改资料在途／离线 pending 落盘：保存开始时先记一份文字快照（名字／
/// 用户名／签名＋改动标记＋提交前基线），不记图片 dataURL；只有保存
/// 成功（或确定性冲突裁决）才清。离线保存记 queued=true 并乐观写本地
/// 快照，联网／回前台／登录确认后 resumeIfNeeded 自动提交；在线保存
/// 中途断网同样转 queued，不回滚乐观值。进页恢复与自动提交共用同一套
/// 基线比对：服务端值仍等于基线（或已等于意图）才继续，基线已被别处
/// 改过则不覆盖新值——回滚乐观快照并提示。一次只留最新一份；游客
/// （-1 桶）与登录账号分桶，游客记录永不自动提交到登录账号。
enum BearyPendingProfileEdit {
    struct Record: Codable {
        var displayName: String
        var handle: String
        var signature: String
        var nameChanged: Bool
        var handleChanged: Bool
        var signatureChanged: Bool
        var baseDisplayName: String
        var baseHandle: String
        var baseSignature: String
        var accountId: Int
        var atMs: Int
        /// 离线排队等联网自动提交（旧记录无此键按 false 解）。
        var queued: Bool?
        /// handle 步已在服务端成功（资料步未落定时续传跳过 handle 步）。
        var handleSubmitted: Bool?
    }

    private static let fileName = "beary_pending_profile_edit"
    private static var resuming = false

    /// 游客 -1 桶（与头像／本地桶同口径）；已登录用真账号 id；身份未
    /// 确认（非游客又无 id）返回 nil，调用方不得把记录塞进游客桶冒充。
    static func bucketId(isGuest: Bool, accountId: Int?) -> Int? {
        if isGuest { return -1 }
        guard let accountId = accountId, accountId > 0 else { return nil }
        return accountId
    }

    static func record(_ record: Record) {
        var merged = record
        // 已有 queued 记录时再保存：乐观快照已是上一份意图，调用方算的
        // 基线是意图不是服务端旧值；保留原基线、按原基线重算改动标记，
        // 否则联网基线比对会把自己的排队改动误判成别处冲突。
        if let existing = load(accountId: record.accountId), existing.queued == true {
            merged.baseDisplayName = existing.baseDisplayName
            merged.baseHandle = existing.baseHandle
            merged.baseSignature = existing.baseSignature
            merged.nameChanged = merged.displayName != merged.baseDisplayName
            merged.handleChanged = merged.handle != merged.baseHandle
            merged.signatureChanged = merged.signature != merged.baseSignature
            if existing.handleSubmitted == true, merged.handle == existing.handle {
                merged.handleSubmitted = true
            }
        }
        BearyInflightPersistIO.save(merged, name: fileName, accountId: merged.accountId)
    }

    static func load(accountId: Int) -> Record? {
        return BearyInflightPersistIO.load(Record.self, name: fileName, accountId: accountId)
    }

    static func clear(accountId: Int) {
        BearyInflightPersistIO.remove(name: fileName, accountId: accountId)
    }

    /// 基线比对（进页恢复与自动提交共用）：只比有改动的字段；服务端／
    /// 当前值等于基线或已等于意图都算对得上。signature 为 nil 表示
    /// 尚不知道签名基线（无缓存未拉到），跳过签名比对。
    static func baselineMatches(_ record: Record, displayName: String, handle: String, signature: String?) -> Bool {
        if record.nameChanged, displayName != record.baseDisplayName, displayName != record.displayName {
            return false
        }
        if record.handleChanged, handle != record.baseHandle, handle != record.handle {
            return false
        }
        if record.signatureChanged, let signature = signature,
           signature != record.baseSignature, signature != record.signature {
            return false
        }
        return true
    }

    // MARK: - 联网自动提交

    /// 当前登录账号有 queued 记录且在线时自动提交：先拉服务端资料做
    /// 基线比对，再按 handle→profile 两步提交。传输失败／5xx／鉴权
    /// 失效保留 queued 等下次；handle 被占用等确定性冲突清记录、回滚
    /// 乐观快照并 toast；其余确定性失败保留记录（queued 置 false，
    /// 进页填回可重试）并回滚提示。主线程调用，链内串行防重入。
    static func resumeIfNeeded() {
        guard !resuming, !BearyConnectivity.isOffline,
              let accountId = SessionManager.shared.currentUser?.id, accountId > 0,
              let record = load(accountId: accountId), record.queued == true else { return }
        resuming = true
        BearyAPI.shared.fetchUserProfile(userIdValue: accountId) { result in
            DispatchQueue.main.async {
                guard SessionManager.shared.currentUser?.id == accountId,
                      let latest = load(accountId: accountId),
                      latest.atMs == record.atMs, latest.queued == true else {
                    resuming = false
                    return
                }
                switch result {
                case .success(let profile):
                    let serverName = profile.displayName ?? ""
                    let serverHandle = profile.handle ?? ""
                    let serverSignature = profile.signature ?? ""
                    BearyProfileSignatureBaseline.save(signature: profile.signature, accountId: accountId)
                    guard baselineMatches(latest, displayName: serverName, handle: serverHandle, signature: serverSignature) else {
                        // 基线已被别处改过：不覆盖新值，清记录、乐观快照
                        // 回滚到服务端现值；handle 冲突明示被占用。
                        clear(accountId: accountId)
                        SessionManager.shared.applyEditedProfile(
                            displayName: serverName, handle: serverHandle, avatarDataURL: nil)
                        let handleConflict = latest.handleChanged
                            && serverHandle != latest.baseHandle && serverHandle != latest.handle
                        showToast(message: NSLocalizedString(
                            handleConflict ? "editprofile.handle_taken" : "composer.save_failed_retry", comment: ""))
                        resuming = false
                        return
                    }
                    submit(latest, accountId: accountId)
                case .failure:
                    // 拉不到服务端基线就不盲交，保留 queued 等下次触发。
                    resuming = false
                }
            }
        }
    }

    private static func submit(_ record: Record, accountId: Int) {
        if record.handleChanged, record.handleSubmitted != true {
            BearyAPI.shared.request("/api/account/handle", method: "POST", jsonBody: ["handle": record.handle]) { (result: Result<BearyHandleUpdateResponse, APIError>) in
                DispatchQueue.main.async {
                    guard SessionManager.shared.currentUser?.id == accountId else {
                        resuming = false
                        return
                    }
                    switch result {
                    case .success:
                        var updated = record
                        updated.handleSubmitted = true
                        BearyInflightPersistIO.save(updated, name: fileName, accountId: accountId)
                        submitProfile(updated, accountId: accountId)
                    case .failure(let err):
                        finishWithFailure(err, record: record, accountId: accountId, isHandleStep: true)
                    }
                }
            }
        } else {
            submitProfile(record, accountId: accountId)
        }
    }

    private static func submitProfile(_ record: Record, accountId: Int) {
        var body: [String: Any] = [:]
        if record.nameChanged {
            body["display_name"] = record.displayName
        }
        if record.signatureChanged {
            body["signature"] = record.signature.isEmpty ? NSNull() : record.signature
        }
        if body.isEmpty {
            finishWithSuccess(record, accountId: accountId, signatureConfirmed: true)
            return
        }
        BearyAPI.shared.request("/api/account/profile", method: "PUT", jsonBody: body) { (result: Result<BearyProfileUpdateResponse, APIError>) in
            DispatchQueue.main.async {
                guard SessionManager.shared.currentUser?.id == accountId else {
                    resuming = false
                    return
                }
                switch result {
                case .success(let response):
                    let expected: String? = record.signature.isEmpty ? nil : record.signature
                    let confirmed = !record.signatureChanged
                        || (response.signatureKeyPresent && response.signature == expected)
                    finishWithSuccess(record, accountId: accountId, signatureConfirmed: confirmed)
                case .failure(let err):
                    finishWithFailure(err, record: record, accountId: accountId, isHandleStep: false)
                }
            }
        }
    }

    private static func finishWithSuccess(_ record: Record, accountId: Int, signatureConfirmed: Bool) {
        clear(accountId: accountId)
        if record.signatureChanged, signatureConfirmed {
            BearyProfileSignatureBaseline.save(
                signature: record.signature.isEmpty ? nil : record.signature, accountId: accountId)
        }
        SessionManager.shared.applyEditedProfile(
            displayName: record.displayName, handle: record.handle, avatarDataURL: nil)
        resuming = false
    }

    private static func finishWithFailure(_ err: APIError, record: Record, accountId: Int, isHandleStep: Bool) {
        resuming = false
        if isRetryLater(err) {
            return
        }
        // 确定性失败：handle 冲突清记录（意图已不可能落地）；其余保留
        // 记录供进页填回重试，但不再自动提交，避免回前台反复弹错。
        var messageKey = isHandleStep ? "editprofile.handle_change_failed" : "composer.save_failed_retry"
        if case .server(let code, _) = err {
            switch code {
            case "taken":
                messageKey = "editprofile.handle_taken"
                clear(accountId: accountId)
            case "bad_handle":
                messageKey = "editprofile.handle_invalid"
                clear(accountId: accountId)
            case "name_taken":
                messageKey = "editprofile.name_taken_hint"
            case "signature_too_long":
                messageKey = "editprofile.signature_too_long"
            default:
                break
            }
        }
        if load(accountId: accountId) != nil {
            var kept = record
            kept.queued = false
            BearyInflightPersistIO.save(kept, name: fileName, accountId: accountId)
        }
        // 回滚乐观快照：handle 步已成功时用户名已落库，只回滚名字；
        // 否则名字／用户名都回基线。签名无 currentUser 快照，基线缓存
        // 仍是服务端旧值，进页按缓存显示。
        SessionManager.shared.applyEditedProfile(
            displayName: record.baseDisplayName,
            handle: record.handleSubmitted == true ? record.handle : record.baseHandle,
            avatarDataURL: nil)
        var message = NSLocalizedString(messageKey, comment: "")
        if !isHandleStep, record.handleSubmitted == true {
            message += NSLocalizedString("editprofile.handle_saved_suffix", comment: "")
        }
        showToast(message: message)
    }

    /// 稍后再续：传输层失败、鉴权失效、取消、5xx——保留 queued。
    private static func isRetryLater(_ err: APIError) -> Bool {
        switch err {
        case .network, .unauthorized, .authFailure, .cancelled:
            return true
        case .http(let status, _):
            return (500...599).contains(status)
        case .server(_, let status):
            return status.map { (500...599).contains($0) } ?? false
        default:
            return false
        }
    }

    private static func showToast(message: String) {
        let window = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first { $0.isKeyWindow }
        guard let window = window else { return }
        BearyToast.show(in: window, message: message)
    }
}


/// 签名基线缓存：签名此前只在线拉（公开资料口），离线进编辑页拿不到
/// 初值、改动判定与 pending 基线比对都缺签名一腿。每次拉到／保存
/// 确认签名即按桶落盘（游客 -1 与登录账号分开），进页先用缓存作
/// 基线显示与比对，在线拉取回来再刷新。空串＝已确认未设签名，与
/// 「从未缓存过」（load 回 nil）区分。
enum BearyProfileSignatureBaseline {
    private struct Stored: Codable {
        var signature: String
    }

    private static let fileName = "beary_profile_signature_baseline"

    static func load(accountId: Int) -> String? {
        return BearyInflightPersistIO.load(Stored.self, name: fileName, accountId: accountId)?.signature
    }

    static func save(signature: String?, accountId: Int) {
        BearyInflightPersistIO.save(
            Stored(signature: signature ?? ""), name: fileName, accountId: accountId)
    }
}


// MARK: - 防重复点按节流（TapThrottle）
// 导航 0.8s 点按节流与 2 处 5s 首拉节流共用：判过＋记时只此一处。
// 点按入口各持一个实例（各页导航分开计时）；首拉两处的时间戳归首拉成功
// 逻辑所有，只读判过，不在此记时。看图 0.8s 节流已收进共享
// presentImageViewer 内部（BearyEntryImageViewerViewController 持表），不在此转。
final class TapThrottle {
    private var lastFireAt: Date?

    /// 距上次放行不足 interval 时返回 false（调用方直接 return / return false）；
    /// 否则记下此刻并返回 true。
    func tryFire(interval: TimeInterval) -> Bool {
        let now = Date()
        if let last = lastFireAt, now.timeIntervalSince(last) < interval { return false }
        lastFireAt = now
        return true
    }

    /// 只读判过：距 last 不足 interval 时为 true（不记时，供首拉节流用，
    /// 其时间戳由加载成功处维护）。
    static func isThrottled(since last: Date?, interval: TimeInterval) -> Bool {
        guard let last = last else { return false }
        return Date().timeIntervalSince(last) < interval
    }
}


// MARK: - 未登录加载拦截（DM 聊天／DM 会话列表／好友列表三处同形三联共用）

extension UIViewController {

    /// 加载前未登录拦截：停下拉刷新、调登录门。返回 true 表示已拦截，调用方直接 return。
    /// 三处原先各写一份 guard 块（收下拉刷新＋onRequireLogin＋return），收成一处；
    /// 收刷新走调用方传入的闭包（各页自定义下拉刷新收法不同，见 endCustomPullRefresh）。
    func requireLoginOrEndRefreshing(endRefreshing: () -> Void, onRequireLogin: (() -> Void)?) -> Bool {
        guard SessionManager.shared.isLoggedIn else {
            endRefreshing()
            onRequireLogin?()
            return true
        }
        return false
    }
}


// MARK: - 空态 label（六处手写空态的共用接线）
//
// 五件套：14 档＋BearyColors.gray＋居中＋0 行＋默认隐藏；各页只留自己的文案与字号。
// 14 档是默认字号（DMChat／PlusPage 现行值）；字号不同的页传 font
// （TagPicker／LocationPicker 传 smallBodyFont 15 档、Snapshot 传 secondaryFont 13 档、
// ProfilePhotos 传 15 档 scaled）。adjustsFontForContentSizeCategory 统一 true
// （14 档两处与 ProfilePhotos 现行值；其余三处此前没设，字体值不变，只跟随系统
// 字号档实时变）。PlusPage 的“暂无发放记录”是条件创建即显，传 isHidden: false
// （并由工厂居中，原先是默认左对齐，见 PR 说明）。
enum BearyEmptyLabel {
    static func make(text: String? = nil, font: UIFont? = nil, isHidden: Bool = true) -> UILabel {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = font ?? BearyDynamicType.buttonRegularFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = BearyColors.gray
        label.textAlignment = .center
        label.numberOfLines = 0
        label.text = text
        label.isHidden = isHidden
        return label
    }
}
