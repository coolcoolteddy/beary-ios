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


/// 改资料在途落盘：保存开始时记一份文字快照（名字／用户名／签名＋改动
/// 标记＋提交前基线），不记图片 dataURL；只有保存成功才清。进页时若
/// 服务端基线仍等于记录时的基线，把未同步的文字填回输入框并提示；
/// 基线已变（别处已改过）则丢弃记录，不覆盖新值。一次只留最新一份。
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
    }

    private static let fileName = "beary_pending_profile_edit"

    static func record(_ record: Record) {
        BearyInflightPersistIO.save(record, name: fileName, accountId: record.accountId)
    }

    static func load(accountId: Int) -> Record? {
        return BearyInflightPersistIO.load(Record.self, name: fileName, accountId: accountId)
    }

    static func clear(accountId: Int) {
        BearyInflightPersistIO.remove(name: fileName, accountId: accountId)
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
