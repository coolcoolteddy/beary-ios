import UIKit
import AVFoundation
import ObjectiveC
import CryptoKit
import ImageIO
import Network

// ===== 原生页共享契约（第二阶段第一项）=====
// 三个原生页（列表 / 详情 / 编辑器）共用：动态色、图片地址与加载、时间文案、
// 心情与天气名字、写接口响应模型、BearyAPI 扩展、图片压缩。
// 本地草稿 v2（文件原子写 + 图片落盘）见 BearyDraftFiles.swift。
// 约束：部署目标 iOS 15.0、Swift 5.0——只用闭包回调，不用 async/await，不用 if-let 简写。

/// 本地优先：已删 BearyFeedCache（随广场页删除）的小口径替代——只留仍需要的
/// 桶名与冷启动用户提示（同 key "beary.feed.lastUserId"，与旧快照互通）。
/// 时间线快照桶（BearyTimelineCache）仍按账号分桶，桶名即账号 id 字符串。
enum BearyLocalBucket {
    /// 上次已知登录用户 id 的 UserDefaults key（唯一出处；搜索/标签快照与截图种子同读同写此键）。
    static let lastUserIdKey = "beary.feed.lastUserId"

    static func bucket(userId: Int?) -> String {
        // 单桶（2026-12-15）：缓存桶恒 local，不认账号。
        "local"
    }

    /// 上次已知登录用户 id（仅作冷启动桶提示）。
    static func lastKnownUserId() -> Int? {
        let v = UserDefaults.standard.integer(forKey: lastUserIdKey)
        return v == 0 ? nil : v
    }

    static func forgetUserId() {
        UserDefaults.standard.removeObject(forKey: lastUserIdKey)
    }

    /// 账号隔离：身份确认后的缓存桶（原 BearyFeedCache.confirmedBucket 同口径）。
    /// - currentUser 已立（vault 恢复或 /me 回包均算确认）：本号桶。
    /// - currentUser 为 nil 且 /me 已回包确认（未登录）：local 桶。
    /// - currentUser 为 nil 且 /me 未回包、本地有旧号：nil——身份未知，
    ///   绝不用旧号桶渲染，调用方显中性加载态、等 /me 回包后重调。
    /// - currentUser 为 nil 且 /me 未回包、本地无旧号：local 桶（无私密数据可漏）。
    static func confirmedBucket() -> String? {
        // 单桶后身份未确认也不串桶，恒 local。
        "local"
    }
}

/// 相机权限分流（唯一出处）：已授权直接走 authorized；未定先向系统请求，
/// 回主线程按结果分流；已拒/受限走 denied。调用方的设备可用性守卫与
/// 拒绝后的退路文案各异，留在调用方；此处只收两处逐字相同的 switch。
enum BearyCameraPermission {
    static func request(authorized: @escaping () -> Void, denied: @escaping () -> Void) {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            authorized()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                DispatchQueue.main.async {
                    if granted { authorized() } else { denied() }
                }
            }
        default:
            denied()
        }
    }
}


// MARK: - 动态色（与 SceneDelegate 原生栏、网页三色制同值）

// 动态色 token 见 BearyColors.swift（App 与 BearyCoreTests 双 target 共用，只依赖 UIKit）。

/// 间距 token（视觉清单 Grok 项 1.1）：页面只引用 token，不再写散落数字。
/// xs 组内间距 / sm 相关间距 / md 卡片内边距 / lg 页边距 / xxl 组间距 / xxxl 大间距（2026-12-15 Li 定删 20 档：页边距归 lg、组间距归 xxl）。
/// 按钮内边距（图标-文字间距 6、横向内边距 12、chip 内边距、宽横向内边距 16）
/// 同收本枚举，不另立 BearySpacing。
enum BearySpace {
    static let xs: CGFloat = 4
    static let sm: CGFloat = 8
    static let md: CGFloat = 12
    static let lg: CGFloat = 16
    static let xxl: CGFloat = 24
    static let xxxl: CGFloat = 32
    /// 卡内边距 14（设置卡／反馈卡／撤销条等卡内四边主流值）：语义内边距，
    /// 不进通用间距档，新页面间距仍走 xs~xxxl。
    static let cardInset: CGFloat = 14
    /// 紧凑内边距 10（toast／气泡／小卡上下内边距主流值）：语义同 cardInset。
    static let compactInset: CGFloat = 10
    /// 紧贴间距 6（骨架行间／小元素贴边主流值）：语义同 cardInset。
    static let tightGap: CGFloat = 6
    static let iconTextGap: CGFloat = 6
    static let pillHorizontalInset: CGFloat = 12
    static let chipInsets = UIEdgeInsets(top: 7, left: 12, bottom: 7, right: 12) // beary-lint: allow
    static let wideHorizontalInset: CGFloat = 16
}

/// 个人页封面高（第二十四批第 4 项）：个人页（ProfileVC）与编辑资料页
/// 共用同一值，改一处两处同步；编辑资料页裁剪窗比例按同一高算。
/// 注意：CoverView :710 的 [180, 480, 760] 是 overlay 元素 x 坐标、
/// Timeline estimatedRowHeight 与 DraftBox chip 宽上限 180 语义不同，不走本值。
enum BearyProfileCover {
    static let height: CGFloat = 180
}

/// 圆角唯一档 BearyCorners 见 BearyColors.swift（#790 修红：本文件不在
/// BearyCoreTests target 内，BearyPastSelf.swift 单测编不过；token 须放双 target
/// 共用文件，与 #555 把 BearyColors 抽出同款处理）。

/// 底边距统一口径（视觉清单 Grok 项 1.2）：宽 ≥821 时 44（消息页口径）；
/// 窄屏时底栏占位 64（分段器 58 + 距安全区 6）+ 16 余量 = 80，含 FAB 的页
/// 保留既有 90，再叠加安全区底。只算底边距，不碰 contentInset.top。
enum BearyChrome {
    static func chromeBottomInset(includesFab: Bool, width: CGFloat, safeAreaBottom: CGFloat) -> CGFloat {
        if width >= 821 { return 44 }
        return (includesFab ? 90 : 80) + safeAreaBottom
    }
}

/// 分页 hasMore 满页判定（可复用资源 26 遍第 11 条）：回包满一页即可能还有，
/// 反之到底。页大小作参数（搜索 20／标签 pageSize／时间线 12／个人页 tabPageLimit）。
enum BearyPagination {
    static func hasMoreByPage(count: Int, pageSize: Int) -> Bool {
        return count >= pageSize
    }
}

/// 桌面式断点（第十二轮第五轮第 3 项，#1424 同款判定）：仅 iPad 且宽 ≥821 才为真；
/// iPhone 横屏 932/852/844/926pt 也 ≥821，但仍走 iPhone 式全宽，不进 600 居中桌面态。
/// 宽度阈值保留作 iPad 窄屏/分屏的补充条件。内容列各页共用此入口，不再各写宽判定。
/// 注意：底 sheet／居中卡片等浮层仍各按 ≥821 限宽（iPhone 横屏限宽居中本来就合适），不走此入口。
/// N7（2026-12-05）：不断点改走 horizontalSizeClass，保留现状——22 个调用文件只传
/// view.bounds.width，改 size class 须把 traitCollection 穿过全部调用点；且分屏
/// 影响为无：宽 ≥821 已排除 1/3 与 1/2 分屏及侧拉，唯一能过宽门槛的分屏是
/// 13 寸 2/3（约 911pt），其 size class 为 regular，与现行判定结果一致。
enum BearyDesktop {
    /// iPad 宽屏内容列宽（各页现行值）：600 居中。各页约束写法不同
    /// （上限开关／等式直派／双组切换），数值只从这里取。
    static let columnWidth: CGFloat = 600

    /// 登录页宽屏表单列宽（2026-12-17 Li 定）：432 居中，窄表单不跟全站 600 内容列。
    static let loginColumnWidth: CGFloat = 432

    /// iPad/Duo 两栏左栏定宽（2026-12-20 Li 定 380，原 320 左卡文字挤）：
    /// 时间线定宽 380；右栏吃余宽，内容列仍 600 居中。
    static let splitListWidth: CGFloat = 380

    /// 两栏最小窗宽：左栏 380＋右内容列 600＋两侧留白 32；
    /// 不足此宽收回单栏现行布局（iPad 竖屏/分屏窄窗不进两栏）。
    static var splitMinWidth: CGFloat { splitListWidth + columnWidth + 32 }

    static func isSplitLayout(_ width: CGFloat) -> Bool {
        UIDevice.current.userInterfaceIdiom == .pad && width >= splitMinWidth
    }

    /// 列宽直派约束常量（暗格／收藏／回收站现行口径）：宽屏取
    /// columnWidth 居中（相对全宽的负偏移），其余全宽减 32。
    static func columnWidthConstant(boundsWidth: CGFloat) -> CGFloat {
        isWide(boundsWidth) ? columnWidth - boundsWidth : -32
    }

    static func isWide(_ width: CGFloat) -> Bool {
        UIDevice.current.userInterfaceIdiom == .pad && width >= 821
    }

    /// 内容列居中谓词（栏宽口径，编辑／详情／邮箱登录共用一份）：
    /// 传本页实际占的栏宽（两栏右栏、整页即整窗），不是整窗宽——
    /// 右栏 632–820 时整窗早已 ≥821，旧 isWide 拿整窗断点比栏宽
    /// 永不居中、全宽铺。栏宽 ≥ 列宽＋两侧各 16（600 列即 ≥632、
    /// 432 登录列即 ≥464）即居中；iPhone 仍恒假、横屏全宽不变。
    static func shouldCenter(columnWidth: CGFloat, inPaneWidth paneWidth: CGFloat) -> Bool {
        UIDevice.current.userInterfaceIdiom == .pad
            && paneWidth >= columnWidth + BearySpace.lg * 2
    }
}

/// 未进窗口时的宽度回退（N12）：窗口宽优先；无窗口时按当前 trait 取默认列宽
/// （regular 600／compact 375），不再读 UIScreen.main.bounds。
func bearyFallbackWidth(for view: UIView) -> CGFloat {
    if let windowWidth = view.window?.bounds.width, windowWidth > 0 { return windowWidth }
    return view.traitCollection.horizontalSizeClass == .regular ? BearyDesktop.columnWidth : 375
}

/// 三列网格格边长（九宫格／照片墙／个人页照片脚部共用）：主宽为 0 时回退到备用宽，
/// 再扣掉横向总边距（左右 inset＋格间间距），除以列数向下取整。
/// 边距按页传，不统一数值——九宫格 48（左右各 16＋两道 8），照片墙与脚部 56
/// （脚部左右各 20；照片墙 56 与本页布局 48 对不上，疑似从脚部抄来，本支只收公式、不改数值）。
func bearyGridSide(width: CGFloat, fallbackWidth: CGFloat, horizontalDeduction: CGFloat, columns: Int = 3) -> CGFloat {
    let widthValue = width > 0 ? width : fallbackWidth
    return floor((widthValue - horizontalDeduction) / CGFloat(columns))
}

// MARK: - 无障碍激活收口（专家审计 1220 第 5 组）
// 整行冒充按钮只挂手势时，VoiceOver 双击不触发手势识别器，行读得到打不开。
// 新整行一律用下面三类并设 onActivate（与点按同一入口）；自有类直接
// override accessibilityActivate。批量多选经 interceptor 接管激活改走勾选。
enum BearyAccessibilityActivate {
    /// 批量多选激活时设：返回 true 表示已接管（勾选），不再走行自身动作。
    static var interceptor: ((UIView) -> Bool)?

    static func activate(_ view: UIView, fallback: (() -> Bool)?) -> Bool {
        if let interceptor = interceptor, interceptor(view) { return true }
        return fallback?() ?? false
    }
}

class BearyActivateView: UIView {
    var onActivate: (() -> Bool)?
    override func accessibilityActivate() -> Bool {
        BearyAccessibilityActivate.activate(self, fallback: onActivate)
    }
}

class BearyActivateStackView: UIStackView {
    var onActivate: (() -> Bool)?
    override func accessibilityActivate() -> Bool {
        BearyAccessibilityActivate.activate(self, fallback: onActivate)
    }
}

class BearyActivateLabel: UILabel {
    var onActivate: (() -> Bool)?
    override func accessibilityActivate() -> Bool {
        BearyAccessibilityActivate.activate(self, fallback: onActivate)
    }
}

/// 上下调元素（灯箱计数翻页）：adjustable trait 的增减转发。
final class BearyAdjustableLabel: UILabel {
    var onIncrement: (() -> Bool)?
    var onDecrement: (() -> Bool)?
    override func accessibilityIncrement() { _ = onIncrement?() }
    override func accessibilityDecrement() { _ = onDecrement?() }
}

extension UIView {
    /// 合并朗读元素激活：与点按同路走祖先 table/collection 的 didSelect，
    /// 宿主的批量守卫、锁守卫、节流全在 didSelect 内，不另抄一份。
    func bearyActivateEnclosingRow() -> Bool {
        var current: UIView? = superview
        while let view = current {
            if let cell = view as? UITableViewCell,
               let table = cell.superview as? UITableView,
               let indexPath = table.indexPath(for: cell) {
                table.delegate?.tableView?(table, didSelectRowAt: indexPath)
                return true
            }
            if let cell = view as? UICollectionViewCell,
               let collection = cell.superview as? UICollectionView,
               let indexPath = collection.indexPath(for: cell) {
                collection.delegate?.collectionView?(collection, didSelectItemAt: indexPath)
                return true
            }
            current = view.superview
        }
        return false
    }
}
