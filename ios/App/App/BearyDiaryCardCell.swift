import UIKit
import Photos

// ===== BearyDiaryCardCell 共享日记卡片（B 批卡片合并）=====
// 首页 BearyFeedCell 与个人主页 BearyProfileEntryCell 的合并体，两页共用一处
// 实现。两页卡片骨架相同（2026-11-05 日记布局统一：头行独占一行——头像 40 +
// 写给行 / 标题行；其下正文栈全宽——标题 / 正文 / 折叠 / 图片条 216 / 引用卡 /
// 操作行 / 回应行 / 底线 1），但互动架构与若干视觉本就不同，合并时以 cardMode
// 区分，不擅自统一：
//  - 标题行对齐（Li 2026-10-27 定：两页统一 .firstBaseline，按文字基线对齐）。
//  - 互动架构：feed 模式 cell 内直发 API（点赞/收藏/回应，成功失败路径
//    就地同步）；profile 模式 cell 只转发回调（onLike/onBookmark/onEmoteTap
//    等），API 与就地同步归控制器（syncInteraction(entry:interactionDisabled:)）。
//  - 视觉分歧点（各保各的）：正文字号 feed 16 / profile 15；0 赞时 feed
//    显示“0”、profile 隐藏数字位；未赞色 feed 爱心 ink + 计数灰、profile
//    爱心与计数同灰；取消赞预态 feed ink / profile 灰；写给行字号 feed
//    12 粗体 / profile 13 常规；心情行间距 feed 3 / profile 4；操作行
//    feed 右上角公开小地球、profile 同款（A-2 补齐）；折叠两模式同口径：
//    只按实测行数判定（超 6 行折叠，展示审计 G4-07，300 字门槛已去掉）；图片槽底色 feed line / profile surface2。
//  - 统一项：回应流一律 Feed 流式换行 BearyEmoteFlowView（profile 单行横滑
//    emoteScrollView 废弃）；图片失败重试一律 Feed 口径（头像/主图均有重试钮，
//    profile 主图槽位补重试）；引用卡一律共享 BearyQuoteCardView（profile
//    圆角 12→8、补左侧线，内边距与字号不动）；回应 chip 一律 BearyEmoteChipView
//    （自带 trait 重刷边框）；操作行一律 BearyActionStackView（point 透传，
//    Hit44 热区不再被 22pt 高的操作行截掉）；回应 chip 点击层与 + 钮一律
//    BearyHit44Button（视觉尺寸不变，只扩热区）。
// 必须保留的既有成果：94 包主图 9 槽位复用（两页都走槽位，复用即取消在途
// 下载）；#67 互动就地同步（两套 syncInteraction 均保留，成功与失败路径不再
// reload 换 cell）；#70 Profile 引用缩略图池化（已下沉到 BearyQuoteCardView
// 内置 thumbPool）；69 批天气 Lottie 管控（本 cell 只用静态天气图标，不碰
// 播放器）、点赞先行反馈口径与 pre-unlike/收藏先行例外（只搬运、不改语义）。
// 部署目标 iOS 15.0、Swift 5.0——只用闭包回调，不用 async/await，不用 if-let 简写。

/// 卡片模式：feed = 首页（广场），profile = 个人主页（三页签）。
/// cell 实例一生只属于一张表，mode 在创建时定死，不中途切换。
enum BearyDiaryCardMode {
    case feed
    case profile
}

// MARK: - E1-5：本文件内图标重绘缓存（原首页文件内私有，现共享给两页 cell 与引用卡）

/// BearyIconImages 每次调用都重绘一次 PNG；卡片内的调用全部经此缓存，
/// key = 名字 + 尺寸（template 图与 tint 无关，深浅模式共用同一缓存图）。
enum BearyFeedIconCache {
    // 审计-性能：图标重绘缓存补条数上限（名字 × 尺寸组合本就有限，
    // countLimit 只作后备，不作日常淘汰依据；NSCache 内存压力下仍自动逐出）。
    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 300
        return cache
    }()
    static func image(named name: String, pointSize: CGFloat) -> UIImage? {
        let key = "\(name)#\(pointSize)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        guard let made = BearyIconImages.image(named: name, pointSize: pointSize) else { return nil }
        cache.setObject(made, forKey: key)
        return made
    }
}

// MARK: - 操作行无障碍标签（详情页与卡片共用）

/// 操作行三钮的读屏标签：点赞含状态与计数，零赞只读“点赞”不读数字；
/// 收藏含状态；分享为功能标签。文案走 action_a11y.* 语义 key。
/// 零赞不读数字的口径只定这一处，详情页与卡片共用。
enum BearyActionAccessibility {
    static func labels(liked: Bool, likeCount: Int, bookmarked: Bool) -> (like: String, bookmark: String, share: String) {
        let likeWord = NSLocalizedString(liked ? "action_a11y.liked" : "action_a11y.like", comment: "")
        let like = likeCount <= 0
            ? likeWord
            : String(format: NSLocalizedString("action_a11y.like_count", comment: ""), likeWord, likeCount)
        let bookmark = NSLocalizedString(bookmarked ? "action_a11y.bookmarked" : "action_a11y.bookmark", comment: "")
        return (like: like, bookmark: bookmark, share: NSLocalizedString("action_a11y.share", comment: ""))
    }
}

// MARK: - 图片失败重试（清单第 13 项首页部分：主卡图片 + 头像；合并后两页同款）

/// 纯图标重试钮（用户定形态就是图标，不要文字按钮）：28pt bg 色圆盘 + icon_refresh（#224 误用 icon_restore 已回退；icon_restore 是回收站恢复图标，不得用于重试）。
/// 只由失败回调显示；点按先藏、重载成功后保持隐藏、再失败则重新出现。
/// 加载中与成功态不碰——成功路径不回调，图标自然不会出现。
final class BearyFeedRetryButton: UIButton {
    weak var targetImageView: UIImageView?
    var retryURL: URL?
    /// 重试沿用首次加载口径：图片槽走模糊到清晰（见 bearyFeedLoadImage），
    /// 头像等不走。本标志由 bearyFeedLoadImage 在挂重试钮时写入。
    var retryBlurUp = false
    /// 重试沿用首次加载的成功回调（图片条按实测尺寸纠槽宽，见 bearyFeedLoadImage）：
    /// 失败重试成功后同样纠宽，否则重试回来的图仍停在 280 默认宽下被裁切。
    var retryOnSuccess: ((UIImage) -> Void)?
    // B 组：帧 28 时 point 外扩至 44（头像帧另改 44 后本扩不生效，图片重试仍靠它）。
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let dx: CGFloat = bounds.width < 44 ? (44 - bounds.width) / 2 : 0
        let dy: CGFloat = bounds.height < 44 ? (44 - bounds.height) / 2 : 0
        if dx == 0 && dy == 0 { return super.point(inside: point, with: event) }
        return bounds.insetBy(dx: -dx, dy: -dy).contains(point)
    }
}

func bearyFeedRetryButton(target: Any?, action: Selector) -> BearyFeedRetryButton {
    let btn = BearyFeedRetryButton(type: .system)
    btn.translatesAutoresizingMaskIntoConstraints = false
    btn.setImage(BearyFeedIconCache.image(named: "icon_refresh", pointSize: 24), for: .normal)
    btn.tintColor = BearyColors.gray
    btn.backgroundColor = BearyColors.bg
    btn.layer.cornerRadius = BearyCorners.single
    btn.clipsToBounds = true
    btn.isHidden = true
    btn.accessibilityLabel = "重新加载图片"
    btn.addTarget(target, action: action, for: .touchUpInside)
    btn.bearyAddPressFeedback()
    return btn
}

/// 图片条槽宽（卡片／详情同款夹取口径）：高 216、宽按实测宽高比定，
/// 0.55–2.22 倍高夹取；尺寸无效（0 或 nil）时回落 280 默认宽。
/// 旧口径只认服务端 imgDims，而服务端现阶段恒不下发（恒 nil），
/// 槽宽恒为 280：竖图 3:4 在 280×216 框里 aspectFill 要裁掉约 42% 高、
/// 9:16 裁约 55%、截图上下文字同被裁掉；横图 16:9 也裁约 27% 高。
/// 调用方在图到后拿 UIImage.size 走本函数纠宽（见卡片／详情 renderImages），
/// 高 216、圆角 12、间距 8 一字不动，只纠被裁掉的部分。
func bearyStripWidth(forImageSize size: CGSize, height: CGFloat) -> CGFloat {
    guard size.width > 0, size.height > 0 else { return 280 }
    let raw = height * size.width / size.height
    return round(max(height * 0.55, min(height * 2.22, raw)))
}
/// 图片条槽宽 dims 版（与 CGSize 版同口径）：高按宽高比定宽，
/// 0.55–2.22 倍高夹取；无 dims／尺寸无效时回落 280 默认宽。
/// 卡片／详情／预热／时间线四处原私有同款合于此。
func bearyStripWidth(forKey key: String, dims: [String: [Int]]?, height: CGFloat) -> CGFloat {
    if let dims = dims, let d = dims[key], d.count >= 2, d[0] > 0, d[1] > 0 {
        let raw = height * CGFloat(d[0]) / CGFloat(d[1])
        let low = height * 0.55
        let high = height * 2.22
        return round(max(low, min(high, raw)))
    }
    return 280
}

/// 图片条高：卡片／详情／时间线主图条与骨架图片块共用。
enum BearyImageStrip {
    static let height: CGFloat = 216
}


/// 经 bearySetImage 的 onFailure 钩子加载：失败（取消除外，复用取消不算失败）时亮重试图标。
/// blurUp=true 时走模糊到清晰（32px 小图占位 → 原图 1.04→1 缩放淡入），
/// 只用于卡片/详情图片槽与盲盒收到的日记图；头像等传 false，走原口径。
/// onSuccess：图到后回调（小图与原图各一次，宽高比一致），图片条用它按
/// 实测尺寸纠槽宽；不传时行为与原来一致。
func bearyFeedLoadImage(into imageView: UIImageView, url: URL?, retryButton: BearyFeedRetryButton, downsampleToWidth: CGFloat? = nil, blurUp: Bool = false, onSuccess: ((UIImage) -> Void)? = nil) {
    retryButton.targetImageView = imageView
    retryButton.retryURL = url
    retryButton.retryBlurUp = blurUp
    retryButton.retryOnSuccess = onSuccess
    retryButton.isHidden = true
    if blurUp {
        imageView.bearySetImageWithBlurUp(url: url, downsampleToWidth: downsampleToWidth, onSuccess: onSuccess, onFailure: { [weak retryButton] _ in
            retryButton?.isHidden = false
        })
        return
    }
    imageView.bearySetImage(url: url, placeholder: nil, downsampleToWidth: downsampleToWidth, onSuccess: onSuccess, onFailure: { [weak retryButton] _ in
        retryButton?.isHidden = false
    })
}

func bearyFeedPerformRetry(_ button: BearyFeedRetryButton) {
    guard let imageView = button.targetImageView, let url = button.retryURL else { return }
    // 80 包 B3-2：重试时图框已布局，按实测框宽下采样（未布局时传 nil 走原路）。
    let retryDownsample = imageView.bounds.width > 0 ? imageView.bounds.width * UIScreen.main.scale : nil
    if button.retryBlurUp {
        // forceRetry 绕过“同 URL＋image 非空”守卫：缩略图已显示时也一定重发完整图请求。
        imageView.bearySetImageWithBlurUp(url: url, downsampleToWidth: retryDownsample, onSuccess: button.retryOnSuccess, onFailure: { [weak button] _ in
            button?.isHidden = false
        }, forceRetry: true)
    } else {
        imageView.bearySetImage(url: url, placeholder: nil, downsampleToWidth: retryDownsample, onSuccess: button.retryOnSuccess, onFailure: { [weak button] _ in
            button?.isHidden = false
        })
    }
    // 请求已启动（url 非空时上述调用一定建了新任务）再藏按钮；失败时 onFailure 重亮。
    button.isHidden = true
}

// MARK: - 操作行透传栈（A 批小修：actionStack 命中截断）

/// 普通 UIStackView、无高度约束、高度由 22pt 级子视图撑开时，子视图的
/// BearyHit44Button 扩后热区（上下各 11pt）会超出栈 bounds 而被截掉；
/// 本栈重写 point(inside:)：点落在栈内照常，落在外时只当它命中了某个
/// UIButton 子孙的扩后热区才放行（视觉尺寸与布局一字不动，只扩热区）。
final class BearyActionStackView: UIStackView {

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        if super.point(inside: point, with: event) {
            return true
        }
        for sub in arrangedSubviews {
            if self.hitExpandedButton(in: sub, point: point) {
                return true
            }
        }
        return false
    }

    /// 追加 1（B 法，今为兜底）：点赞—收藏间距改 BearySpace.xxl（24）后，
    /// 两钮 44pt 热区之间已留 4pt 间隙、不再重叠（见 actionStack 注释的算法），
    /// 本分支不再是重叠带的分流主路径；仅保留作舍入/边界点的确定性兜底——多钮
    /// 同时命中时按视觉中心最近者胜，单钮命中时走默认路径，spacer、公开行
    /// 等其他视图行为一字不动。旧行为注记：间距 16 时两 44pt 热区重叠 4pt，
    /// UIKit 默认按子视图逆序命中，重叠带一律落到右侧钮。
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard self.point(inside: point, with: event) else { return nil }
        var claimants: [UIButton] = []
        collectClaimingButtons(in: self, point: point, event: event, into: &claimants)
        if claimants.count >= 2 {
            var best: UIButton?
            var bestDistance: CGFloat = .greatestFiniteMagnitude
            for button in claimants {
                let center = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: self)
                let distance = abs(center.x - point.x)
                if distance < bestDistance {
                    bestDistance = distance
                    best = button
                }
            }
            return best
        }
        return super.hitTest(point, with: event)
    }

    /// 递归收集扩后热区命中该点的 UIButton 子孙（隐藏/不可交互/透明者不算，
    /// 与 UIKit hitTest 的可达条件一致；isEnabled 不参与判定，禁用钮仍占位吞点，
    /// 与现行行为一致）。
    private func collectClaimingButtons(in view: UIView, point: CGPoint, event: UIEvent?, into out: inout [UIButton]) {
        for sub in view.subviews {
            guard sub.isHidden == false, sub.alpha >= 0.01, sub.isUserInteractionEnabled else { continue }
            if let button = sub as? UIButton {
                let local = sub.convert(point, from: self)
                if button.point(inside: local, with: event) {
                    out.append(button)
                }
            }
            collectClaimingButtons(in: sub, point: point, event: event, into: &out)
        }
    }

    private func hitExpandedButton(in view: UIView, point: CGPoint) -> Bool {
        if view.isHidden {
            return false
        }
        if let button = view as? UIButton {
            let local = view.convert(point, from: self)
            if button.point(inside: local, with: nil) {
                return true
            }
        }
        for sub in view.subviews {
            if self.hitExpandedButton(in: sub, point: point) {
                return true
            }
        }
        return false
    }
}

// MARK: - 回应 chip（A 批小修：边框深浅切换不跟随）

/// 两页原 chip 都是 UIView 容器 + 内层横排（播放器 24 + 计数）+ 透明点击层；
/// 本组件收敛为一处，并自带 traitCollectionDidChange 重刷边框（CGColor
/// 赋值时固化，不重赋即停留在旧主题色）——个人主页 chip 边框深浅切换不
/// 跟随的问题由此根治，cell 侧不再另起一套遍历重刷（二选一，只此一套）。
/// 点击层为 BearyHit44Button（视觉仍为整 chip 尺寸，只扩热区）；mine 态：
/// 底色 hov、边框 ink、计数 ink 粗体；非 mine：底色 surface2、边框 line、计数 gray。
final class BearyEmoteChipView: UIView {

    private let row = UIStackView()
    private let countLabel = UILabel()
    private var emotePlayer: BearyEmoteView?
    private var mineFlag = false
    /// 透明点击层：cell 侧挂 target、写 tag、控 enabled；热区由父类扩到 44。
    let overlayButton = BearyHit44Button(type: .custom)

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        layer.cornerRadius = BearyCorners.single
        layer.borderWidth = 1
        clipsToBounds = true
        row.axis = .horizontal
        row.spacing = 6
        row.alignment = .center
        row.translatesAutoresizingMaskIntoConstraints = false
        countLabel.translatesAutoresizingMaskIntoConstraints = false
        // 计数文本不参与读屏：无障碍名统一读点击层上的整句，防重复读数。
        countLabel.isAccessibilityElement = false
        row.addArrangedSubview(countLabel)
        addSubview(row)
        overlayButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(overlayButton)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            overlayButton.topAnchor.constraint(equalTo: topAnchor),
            overlayButton.bottomAnchor.constraint(equalTo: bottomAnchor),
            overlayButton.leadingAnchor.constraint(equalTo: leadingAnchor),
            overlayButton.trailingAnchor.constraint(equalTo: trailingAnchor),
            // v19：最小高 34（minHeight）——大字号时内容长高，chip 跟着长，不裁内容。
            heightAnchor.constraint(greaterThanOrEqualToConstant: 34),
        ])
        self.applyChrome()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// pill 形兜底：圆角恒取高的一半，任何高度下都是 pill 形（34 高时即 17）；
    /// 即使某路残留 transform 使 bounds 翻倍，显示圆角仍为显示高的一半。
    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.height > 0 {
            layer.cornerRadius = bounds.height / 2
        }
    }
    /// 池化渲染：样式/计数/tag 由调用方随后写 overlayButton；key 不变且已在播时
    /// 不重播（每次渲染都 play() 会从 0 帧重画描线）、停播时恢复播放；key 变了
    /// 才换播放器；不重建容器与约束。
    func render(key: String, count: Int, mine: Bool) {
        mineFlag = mine
        countLabel.font = BearyDynamicType.numberFont()
        countLabel.textColor = mine ? BearyColors.ink : BearyColors.gray
        countLabel.text = "\(count)"
        // 无障碍名（v28 §八）：表情名＋总数＋已贴／未贴，如「抱抱，12 只，已贴」。
        // 名字走 BearyText.moodNames（32 熊脸名已进 String Catalog mood.*，跟随系统语言）。
        // 模板与已贴／未贴走 String Catalog（diary_card.emote_chip_a11y 等）。
        // 标签挂在整 chip 的点击层上（可交互元素），计数文本本身不参与读屏。
        let emoteName = BearyText.moodNames[key] ?? key
        let postedState = NSLocalizedString(
            mine ? "diary_card.emote_chip_posted" : "diary_card.emote_chip_not_posted", comment: "")
        overlayButton.accessibilityLabel = String(
            format: NSLocalizedString("diary_card.emote_chip_a11y", comment: ""),
            emoteName, count, postedState)
        if let current = emotePlayer, current.emoteKey == key {
            if current.isPlayingNow == false {
                current.play()
            }
        } else {
            emotePlayer?.stop()
            emotePlayer?.removeFromSuperview()
            let next = BearyEmoteView(key: key, animated: true)
            next.translatesAutoresizingMaskIntoConstraints = false
            row.insertArrangedSubview(next, at: 0)
            NSLayoutConstraint.activate([
                next.widthAnchor.constraint(equalToConstant: 24),
                next.heightAnchor.constraint(equalToConstant: 24),
            ])
            emotePlayer = next
        }
        self.applyChrome()
    }

    var player: BearyEmoteView? {
        return emotePlayer
    }

    func stopPlayer() {
        emotePlayer?.stop()
    }

    private func applyChrome() {
        backgroundColor = mineFlag ? BearyColors.hov : BearyColors.surface2
        layer.bearyDynamicBorderColor = (mineFlag ? BearyColors.ink : BearyColors.line)
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
            self.applyChrome()
        }
    }
}

// MARK: - 虚线 + 钮：34px 圆圈、CAShapeLayer 虚线边框、灰色加号（网页 .emote-add 口径）

/// 首页原 BearyFeedDashedAddButton，合并时父类由 UIButton 换为
/// BearyHit44Button（视觉 34×34 不变，热区扩到 44）；虚线描边仍自带 trait 重刷。
final class BearyDiaryCardDashedAddButton: BearyHit44Button {

    private let dashedLayer = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        dashedLayer.fillColor = UIColor.clear.cgColor
        dashedLayer.lineWidth = 1
        dashedLayer.lineDashPattern = [4, 3]
        updateStrokeColor()
        layer.addSublayer(dashedLayer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func updateStrokeColor() {
        dashedLayer.strokeColor = BearyColors.line.cgColor
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        dashedLayer.frame = bounds
        // 描边以 path 为中心：path 贴 bounds 边时，外侧一半落在 layer 背板外被裁掉，
        // 上下粗细不一（草稿箱 #2019 同款毛病）。path 内缩半个线宽（线宽 1 → 0.5），
        // 整条描边落进 layer 内，四边同粗；外沿仍贴 bounds、圆角同步减半个线宽，
        // 34px 圆圈外形不动。
        let halfLine = dashedLayer.lineWidth / 2
        dashedLayer.path = UIBezierPath(
            roundedRect: bounds.insetBy(dx: halfLine, dy: halfLine),
            cornerRadius: bounds.height / 2 - halfLine
        ).cgPath
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        updateStrokeColor()
    }

    /// 回应行末 + 钮共享构造（详情页、卡片 feed、卡片 profile 三处同款）：
    /// 34 虚线圆、icon_plus 24、灰色、无障碍名「贴一只小熊」、34×34、
    /// 按压反馈（同收藏钮，通用按压缩 .84 + .light）。target 由调用方挂
    ///（各处 emoteAddTapped 分属不同类）。
    static func makeEmoteAddButton() -> BearyDiaryCardDashedAddButton {
        let made = BearyDiaryCardDashedAddButton(frame: .zero)
        made.translatesAutoresizingMaskIntoConstraints = false
        made.setImage(BearyFeedIconCache.image(named: "icon_plus", pointSize: 24), for: .normal)
        made.tintColor = BearyColors.gray
        made.accessibilityLabel = NSLocalizedString("emote_picker.sticker_title", comment: "")
        made.widthAnchor.constraint(equalToConstant: 34).isActive = true
        made.heightAnchor.constraint(equalToConstant: 34).isActive = true
        made.bearyAddPressFeedback()
        return made
    }
}

// MARK: - 日记卡片 cell（首页 F1–F13 ＋个人主页列表行合并体）

class BearyDiaryCardCell: UITableViewCell {

    let cardMode: BearyDiaryCardMode

    // MARK: 首页模式回调（cell 内直发 API，成功失败经此回传控制器）

    /// 点图片条时触发（传图片下标与被点缩略图在 window 下的矩形，控制器开图片查看器；不再进详情；矩形供关场回到原处用；另传被点缩略图已显示的 UIImage，灯箱打开先显它）。
    var onImageTapped: ((Int, CGRect?, UIImage?) -> Void)?
    /// 九宫格入口点按：容器接线（Plus 门控 + 开网格都在容器侧，本处只转发）。
    var onNineGridTapped: ((UIButton) -> Void)?
    /// 引用卡点按：传引用 id（容器先 fetchEntry 校验可见性再放行，私密时显占位）。
    var onQuoteSelected: ((String) -> Void)?
    /// 标签完整版（2026-11-18）：卡片上标签 chip 点按，传标签原文；容器推聚合页。
    var onTagTapped: ((String) -> Void)?
    /// 点赞/收藏成功后回传（控制器用 applyInteraction 同步模型并刷新该行）。
    var onInteractionChanged: ((String, Int?, Bool?, Bool?) -> Void)?
    /// 回应成功后回传聚合 emotes（控制器走现有 applyInteraction 只刷该行）。
    var onEmoteChanged: ((String, [EmoteCount]?) -> Void)?
    /// 回应行 + 号被点时转发（控制器弹出统一回应 Sheet）。
    var onEmoteAddRequested: (() -> Void)?
    var onRequireLogin: (() -> Void)?
    var onActionFailed: (() -> Void)?
    /// 回应失败后回传（控制器弹 toast；点赞/收藏失败仍走 onActionFailed 的 alert，不混用）。
    var onEmoteFailed: (() -> Void)?
    var onShareRequested: ((Entry) -> Void)?
    /// 可见性切换（⋯ 菜单“修改权限”触发）：本人卡片公开↔私密，目标态由控制器按当前模型算。
    var onPublishTapped: (() -> Void)?
    /// 卡片菜单举报：仅他人公开卡出现，控制器走 BearyReportFlow。
    var onReportRequested: ((Entry) -> Void)?
    /// 2026-10-31 卡片 ⋯ 菜单（时间线风格）：控制器弹 actionSheet，管理类操作
    /// （编辑／修改权限／删除／举报）走原 onPublishTapped／onContextMenuEdit／
    /// onContextMenuDelete／onReportRequested 同一路；点赞／收藏／分享是互动，
    /// 仍留在底部操作行，不进菜单。
    var onMoreRequested: ((Entry, UIView) -> Void)?
    /// 点头像或作者名：打开作者主页。
    var onAuthorTapped: (() -> Void)?
    /// C6 卡片上下文菜单：编辑/删除转发给控制器（容器接线到编辑器与删除确认流程）；
    /// 首页与个人主页两模式共用同一对回调（分享/收藏走 cell 内已有按钮路径）。
    var onContextMenuEdit: (() -> Void)?
    var onContextMenuDelete: (() -> Void)?
    /// 折叠切换 / 引用异步落位后，行高需重算时通知控制器 reloadRows（.none，无动画）。
    var onNeedsRowReload: (() -> Void)?
    /// L21（91 包）：仅展开/收起路径用——控制器改走 performBatchUpdates 平滑伸缩，
    /// 正文 0.22s 交叉淡入在 cell 内做；引用异步落位仍走 onNeedsRowReload。
    var onNeedsFoldAnimation: (() -> Void)?
    /// fixall-cell 6-4：回应行高变化时的控制器 batch 口径（与折叠同款）。
    /// 控制器接线后 renderEmotes(animatedLayout:) 不再在 cell 内播 flow 位移动画，
    /// 而是调本回调、由控制器 performBatchUpdates 平滑伸缩行高；未接线时
    /// （本分支单独合入前）仍走 cell 内原有 0.26s flow 位移动画，不回退为瞬变。
    /// 减动效下两种路径均为直设终值。
    var onNeedsEmoteRowAnimation: (() -> Void)?

    // MARK: 个人主页模式回调（cell 只转发，API 归控制器）

    var onLike: (() -> Void)?
    var onBookmark: (() -> Void)?
    var onShare: (() -> Void)?
    var onEmoteTap: ((String) -> Void)?
    var onEmoteAdd: (() -> Void)?
    /// A1（个人主页模式）：非公开卡片点“+”时转发——控制器弹“公开后才能回应”
    /// toast，不打开选择器；chip 本身已禁用，点按无事件，故提示只能挂在“+”钮上。
    var onEmoteAddNotPublic: (() -> Void)?
    var onQuoteTap: (() -> Void)?
    var onFoldToggle: (() -> Void)?
    /// N7 主页图片灯箱：图片条点按回调（keys=本条图 key，index=点按位置），
    /// VC 侧复用独立文件内的 BearyEntryImageViewerViewController 全屏弹出（时间线同款）；
    /// 另传被点缩略图已显示的 UIImage，灯箱打开先显它。
    var onTapImages: (([String], Int, CGRect?, UIImage?) -> Void)?

    /// 折叠展开态按条目持久化（首页模式；滚动复用、整表刷新都不收起），与网页 __foldOpen 同口径。
    static var expandedEntryIds: Set<String> = []
    /// 引用单篇缓存（首页模式 F11）：quoteId -> 拉到的整条 Entry；失败集合避免滚动时反复重拉；
    /// 下拉刷新时由 resetQuoteFetchState 清空，失败引用在刷新后可重试。
    /// 审计 2026-11-02 第十节：按账号分桶——桶 key 为当前登录用户 id（游客为 guest），
    /// 切号即换桶，旧号缓存绝不渲染给新身份（广场组 Feed 内换桶重置另行负责，
    /// 本分桶为纵深防御：即使换桶重置漏调，旧桶也不会被新身份命中）。
    /// TTL 数值未定（须 Li 确认），本支不编造数值、不设过期时间，见 PR 未做项。
    private static var quoteCacheBuckets: [String: [String: Entry]] = [:]
    private static func currentQuoteBucket() -> String {
        if let id = SessionManager.shared.currentUser?.id { return String(id) }
        return "guest"
    }
    /// 当前账号桶的引用缓存（读写均走本桶；外部 removeValue/下标写入同样经此代理）。
    static var quoteCache: [String: Entry] {
        get { quoteCacheBuckets[currentQuoteBucket()] ?? [:] }
        set { quoteCacheBuckets[currentQuoteBucket()] = newValue }
    }
    static var quoteFailedIds: Set<String> = []
    static var quoteLoadingIds: Set<String> = []
    static var quoteCacheOwnerKey: String?
    /// LRU 顺序（队尾最新）；只由本文件内的 cachedQuote/storeQuote 维护，
    /// 外部直删 quoteCache 时残留的旧键在下次命中/写入时惰性清理。
    private static var quoteCacheOrder: [String] = []
    static let quoteCacheLimit = 100
    /// 引用 fetch 代次：每次 resetQuoteFetchState（下拉刷新/内存警告/
    /// 换桶清空）+1。fetch 发起时捕获当时桶 + 代次，回包写缓存前双重
    /// 复核，任一不符即过期回包（审计第 5 项残留缺口：刷新清空后在途
    /// 旧请求仍可写入当前新号桶）。
    private static var quoteFetchGeneration = 0

    static func resetQuoteFetchState() {
        quoteFetchGeneration += 1
        quoteCacheBuckets = [:]
        quoteFailedIds = []
        quoteLoadingIds = []
        quoteCacheOrder = []
        // 账号/刷新失效：互关验证结果与引用缓存同清，下次按现行关系重验。
        quoteMutualAccessBuckets = [:]
        emoteMutualAccessBuckets = [:]
    }

    /// 换桶：桶变了才清空（同桶重调不丢缓存）；Feed 切号与冷启动首桶均走这里。
    static func switchQuoteCacheOwner(to bucket: String) {
        guard bucket != quoteCacheOwnerKey else { return }
        quoteCacheOwnerKey = bucket
        resetQuoteFetchState()
    }

    /// 读缓存：命中时把键移到队尾（最新用过），保持 LRU 顺序。
    static func cachedQuote(for quoteId: String) -> Entry? {
        guard let entry = quoteCache[quoteId] else {
            quoteCacheOrder.removeAll { $0 == quoteId }
            return nil
        }
        quoteCacheOrder.removeAll { $0 == quoteId }
        quoteCacheOrder.append(quoteId)
        return entry
    }

    /// 写缓存：定量 100，超量从队头逐出最久未用；写入失败集合里若有该 id
    /// 一并清除（成功拉到即不再是失败态）。
    static func storeQuote(_ entry: Entry, for quoteId: String) {
        _ = storeQuote(entry, for: quoteId, requestBucket: currentQuoteBucket(), generation: quoteFetchGeneration)
    }

    /// 写缓存（带请求校验）：仅当请求桶仍为当前桶且代次仍为当前代次时写入；
    /// 过期回包返回 false，且不写缓存、不动失败集与 LRU。服务端实际
    /// visibility 原样存入，绝不根据正文是否非空推断公开状态（公开判定在
    /// 落卡处走 isEffectivelyPublic，本处只存不判）。
    @discardableResult
    static func storeQuote(_ entry: Entry, for quoteId: String, requestBucket: String, generation: Int) -> Bool {
        guard requestBucket == currentQuoteBucket(), generation == quoteFetchGeneration else { return false }
        quoteCache[quoteId] = entry
        quoteFailedIds.remove(quoteId)
        quoteCacheOrder.removeAll { $0 == quoteId }
        quoteCacheOrder.append(quoteId)
        while quoteCacheOrder.count > quoteCacheLimit {
            let oldest = quoteCacheOrder.removeFirst()
            quoteCache.removeValue(forKey: oldest)
        }
        return true
    }

    /// 定向失效（删除/转私密/举报/拉黑清行时调）：清掉该篇作为被引源的
    /// 缓存与失败态，下次 configure 重新拉取、按现行可见性渲染占位；
    /// 在途 loading 不动——在途回包落的是服务端现态（私密占位/失败），
    /// 不会把旧正文写回，动 loading 反而会让重配重复发请求。
    static func invalidateQuote(forQuoteId quoteId: String) {
        quoteCache.removeValue(forKey: quoteId)
        quoteCacheOrder.removeAll { $0 == quoteId }
        quoteFailedIds.remove(quoteId)
        invalidateQuoteMutualAccess(forQuoteId: quoteId)
    }

    /// 定向失效：被引篇删除/转非公开时清掉该篇在全部桶里的引用缓存与失败态，
    /// 下次渲染重新拉取、不再按旧可见性出全文（只收紧，不放宽）。
    static func invalidateQuote(id: String) {
        guard !id.isEmpty else { return }
        for bucket in quoteCacheBuckets.keys {
            quoteCacheBuckets[bucket]?.removeValue(forKey: id)
        }
        quoteFailedIds.remove(id)
        quoteLoadingIds.remove(id)
        invalidateQuoteMutualAccess(forQuoteId: id)
    }

    /// 仅好友引用互关验证结果（跳动审计第 6 条）：已确认互关的引用按账号分桶保存。
    /// 键 "authorId:quoteId"，只记本次 viewer 对该引用的访问结论，不改写原日记的
    /// 可见性字段。重配时命中即直接落全文，不再发请求、不再触发行重载，检查-重载
    /// 循环到此终止。失效见 resetQuoteFetchState（账号/刷新）、invalidateQuote
    /// （被引篇可见性变化）、invalidateQuoteMutualAccess（关系变化）。
    private static var quoteMutualAccessBuckets: [String: Set<String>] = [:]
    private static func quoteMutualAccessKey(authorId: Int, quoteId: String) -> String {
        "\(authorId):\(quoteId)"
    }

    /// 读：当前账号桶里该（作者，引用）是否已验证互关。
    static func hasQuoteMutualAccess(authorId: Int, quoteId: String) -> Bool {
        quoteMutualAccessBuckets[currentQuoteBucket()]?.contains(quoteMutualAccessKey(authorId: authorId, quoteId: quoteId)) == true
    }

    /// 写：互关回包确认后记下，供重配时直接落全文。
    static func markQuoteMutualAccess(authorId: Int, quoteId: String) {
        quoteMutualAccessBuckets[currentQuoteBucket(), default: []].insert(quoteMutualAccessKey(authorId: authorId, quoteId: quoteId))
    }

    /// 关系变化失效：取关/拉黑/关注变化时清掉当前桶里该作者的全部验证标记；
    /// authorId 为 nil 时清当前桶全部（保守清理，与 quoteCache 同口径）。
    static func invalidateQuoteMutualAccess(forAuthorId authorId: Int? = nil) {
        let bucket = currentQuoteBucket()
        guard var marks = quoteMutualAccessBuckets[bucket] else { return }
        if let authorId = authorId {
            let prefix = "\(authorId):"
            marks = marks.filter { !$0.hasPrefix(prefix) }
        } else {
            marks.removeAll()
        }
        quoteMutualAccessBuckets[bucket] = marks
    }

    /// 被引篇可见性失效：删/转非公开时清掉该 quoteId 在全部桶里的验证标记。
    static func invalidateQuoteMutualAccess(forQuoteId quoteId: String) {
        guard !quoteId.isEmpty else { return }
        let suffix = ":\(quoteId)"
        for bucket in quoteMutualAccessBuckets.keys {
            // Set 没有 removeAll(where:)（只有无参版），用 filter 重建集合。
            if var marks = quoteMutualAccessBuckets[bucket] {
                marks = marks.filter { !$0.hasSuffix(suffix) }
                quoteMutualAccessBuckets[bucket] = marks
            }
        }
    }

    /// 仅好友回应互关验证结果（v15）：作者 id → 是否互关，按账号分桶保存
    /// （桶 key 与引用缓存同款 currentQuoteBucket：当前登录用户 id，游客 guest）。
    /// 只记本次 viewer 对该作者的互关结论；未知时 fail-closed（不放行），
    /// 由 refreshEmoteMutualAccessIfNeeded 按需查 fetchFollowState 补齐。
    /// 失效见 resetQuoteFetchState（账号/刷新）、invalidateEmoteMutualAccess
    /// （关系变化：取关/拉黑与引用标记同清）。
    private static var emoteMutualAccessBuckets: [String: [Int: Bool]] = [:]

    /// 读：当前账号桶里该作者是否已验证互关（nil＝未知，需发请求）。
    static func emoteMutualAccess(for authorId: Int) -> Bool? {
        emoteMutualAccessBuckets[currentQuoteBucket()]?[authorId]
    }

    /// 写：互关回包确认后记下（含否定结论，防重配反复发请求）。
    static func setEmoteMutualAccess(_ mutual: Bool, for authorId: Int) {
        emoteMutualAccessBuckets[currentQuoteBucket(), default: [:]][authorId] = mutual
    }

    /// 关系变化失效：取关/拉黑时清掉当前桶里该作者的验证结论；
    /// authorId 为 nil 时清当前桶全部（保守清理，与引用标记同口径）。
    static func invalidateEmoteMutualAccess(forAuthorId authorId: Int? = nil) {
        let bucket = currentQuoteBucket()
        if let authorId = authorId {
            emoteMutualAccessBuckets[bucket]?.removeValue(forKey: authorId)
        } else {
            emoteMutualAccessBuckets[bucket] = [:]
        }
    }

    private var currentEntry: Entry?
    /// 就地同步用条目 id（首页 currentEntryIdValue 与个人主页 cellEntryId 合并为一处；
    /// 个人主页控制器以 cellEntryId 读取，故本属性为 internal，不再是原同文件 fileprivate）。
    var cellEntryId: String?
    private var currentImageKeys: [String] = []
    /// 内联 GIF 覆盖层（正文＋标题各一）：按 label 实际排版贴动画 GIF，
    /// 只播可见的；长按 GIF 弹「添加表情」进我的库。
    private let bodyGIFOverlay = BearyInlineGIFOverlay()
    private let titleGIFOverlay = BearyInlineGIFOverlay()
    private var isExpanded = false
    /// 快连点代次（首页模式，2026-10-29 及时性口径）：点按不再锁按钮丢点按，
    /// 每次点按代次 +1 并立即按本次点按态渲染；在途回包代次落后于最新代次时
    /// 直接丢弃，不得覆盖更新的点按态；个人主页模式由控制器持代次，cell 不用。
    /// 最后服务端确认态（首页模式，共享协议，见 BearyNativeCommon.BearyConfirmedState）：
    /// configure 与服务端同步（syncInteraction）时刷新；最新请求失败时回滚到这里，不回滚到中间态。
    private var likeState = BearyConfirmedState(confirmed: BearyLikeState(liked: false, count: 0))
    private var bookmarkState = BearyConfirmedState(confirmed: BearyBookmarkState(bookmarked: false, count: 0))
    /// 点赞／收藏串行（数据同步审阅 #4，详情页 submitLike 同款）：一次只发
    /// 一个写请求；在途点按只记最新意图（带 entryId，复用换条后旧意图不补发），
    /// 回包后按最新意图补发一次，抵消时不发。
    private var likeInFlight = false
    private var pendingLikeTarget: (entryId: String, target: Bool)?
    private var bookmarkInFlight = false
    private var pendingBookmarkTarget: (entryId: String, target: Bool)?
    /// 跟手批：按下已给过视觉预态（预取消赞），抬起确认时不再重播。
    private var likePressPreviewActive = false
    /// 点赞钮显式宽约束：见 updateLikeButton / applyLikeButtonState 的宽度算法。
    private var likeButtonWidthConstraint: NSLayoutConstraint?
    /// 收藏钮显式宽约束（L-03）：见 updateBookmarkButton / applyProfileBookmarkState 的宽度算法。
    private var bookmarkButtonWidthConstraint: NSLayoutConstraint?
    /// 折叠溢出判定缓存（首页模式 nil = 未测）：实测超 6 行才溢出（展示审计 G4-07，300 字门槛已去掉）。
    private var foldOverflow: Bool?
    /// 80 包 B12：折叠实测缓存（entryId + 宽度 + 字号 16 + 字号类别 + 字数 + 文本哈希），
    /// 跨复用命中，文本/宽度/字号类别变化即换键（审计第 27 项：字号档变了实测
    /// 行数会变，旧档结论不得复用）；超 200 条清库防无界增长。
    private var foldOverflowCache: [String: Bool] = [:]
    /// 回应行当前快照（按 count 降序；chip 点选按下标取 key；成功后由服务端聚合覆盖）。
    /// 仅好友回应互关态（v15）：当前篇作者是否与 viewer 互关。
    /// 仅当 currentEntry 为仅好友篇且 viewer 非作者时有效；其余一律 false。
    /// 由 refreshEmoteMutualAccessIfNeeded 按需查（静态桶缓存＋fetchFollowState），
    /// emoteMutualCheckEntryId 钉住已查过的篇，复用不再重复发请求。
    private var emoteMutualFriend = false
    private var emoteMutualCheckEntryId: String?
    private var currentEmoteList: [EmoteCount] = []
    /// 个人主页模式 chip key 快照（与 currentEmoteList 同序，点选按下标取 key）。
    private var chipKeys: [String] = []
    /// 80 包 B4-1：回应 chip 池——chip 容器留池复用，只在 key 变化时换播放器。
    /// 审计第 7 项（收窄后修）：池不再按位置下标取 chip，改按表情 key 取 chip。
    /// 旧按位复用在 count 降序变化时，会把原槽位 chip 的播放器换成另一只熊；
    /// 按 key 复用后，排序变化只是同一节点换位，计数只改文字，不重建播放器。
    private var emoteChipPoolByKey: [String: BearyEmoteChipView] = [:]
    /// 回应串行提交器（首页模式，点赞/收藏同款口径）：每次点按都落地、
    /// 带代次、过期回包丢弃；在途点按只记最新意图，回包后按意图补发。
    /// 先行反馈仍立即给（贴上立即进场、摘下先播退场动画再离行）。
    private let emoteSubmitter = BearyEmoteSerialSubmitter()
    /// 摘下在途的 key 集：退场动画播完前回包到达时先记结果、不抢动画中的
    /// chip，动画完再对齐或回滚（按 key 记，支持连续摘两只）。
    private var emoteStagedRemovals: Set<String> = []
    /// 摘下动画在途时到达的失败回包：先记下，等动画播完、行上无其他摘下
    /// 动画时再回滚（回滚会重建 chip 行，不能抢动画中的 chip）。
    /// 新点按一旦开始新一发即清掉——新一发的回包会决定最终显示态，
    /// 旧失败不再单独回滚（否则会把新点按的先行态闪掉）。
    private var emoteDeferredFailure: (key: String, added: Bool, unauthorized: Bool)?
    /// 表情 sheet 选中锁（首页模式）：选定后 140ms 内同 key 再选直接丢弃
    /// （防面板双击导致 onPick 连发两次）；不同 key 是合法意图，放行走串行提交。
    private var emotePickLocked = false
    private var emotePickLockedKey: String?
    /// 引用卡点按态：gone/locked 不动作；加载失败点按重试；其余一律经容器先校验再放行。
    private var quoteTapId: String?
    private var quoteTapGoneOrLocked = false
    private var quoteTapLoadFailed = false
    /// 112：本卡当前正在等回包的 quoteId（发起卡与等待中的同 quoteId 卡同置）。
    /// 回包到达时只补刷 quoteAwaitingId == 该 quoteId 的可见卡，已落卡/已失败的卡不重配；
    /// 复用与下一次 configureQuoteFeed 入口处清零，防等待标记串位到新篇。
    private var quoteAwaitingId: String?
    private var emoteRowHeightConstraint: NSLayoutConstraint?
    /// 109：个人页首卡顶留白标志（仅 .profile 模式、表格第 0 行由容器在
    /// configure 前置 true）。tab 跟移 transform 最大下移 16pt（见
    /// BearyProfileViewController.applyProfileBelowShift：墙→标签布局间隙 16
    /// 即封顶值），而首卡内容顶原为 cell 顶 +14、限时虚线框顶为 +6——
    /// tab 视觉底边 = header 底 −2 +16 = 首卡顶 +14，恰好压住虚线框顶边、
    /// 贴住内容顶；第二张卡以下不受影响（tab 只压首卡区）。
    /// 首卡时右列顶 14→30、虚线框顶 6→22：tab 底边到框顶留 8pt、到内容顶
    /// 留 16pt。不改 tab 跟移行为本身，只给首卡加留白。
    /// 110 修正（109 #277 的漏项）：首卡留白只动了右列与框顶，头像顶
    /// 约束仍是 build 里写死的 +14——相对右列（30）头像高出 16pt、相对
    /// 框顶（22）高出 8pt，限时首卡头像上半部穿出虚线框、框顶圆角弧线
    /// 从头像左上切过，看起来像头像“上移了”。实测头像锚点并未被连带
    /// 抬高（恒为 contentView.top +14，不锚右列/框顶），错的是留白没跟
    /// 上头像；修法以头像归位为准：首卡头像顶同右列取 30（与作者行顶
    /// 对齐），框顶仍 22（框完整包住头像，上下各留 8pt），不用框去迁就
    /// 错位头像；非首卡与首页/时间线一字不动。
    var profileFirstRow = false
    /// 个人页“更多日记”行上方：本卡为日记 tab 最后一篇且后接“更多日记”行时，
    /// 卡片底线整段塌掉（高 0.5 → 0 并隐藏，不留空占位）。#360 删的是“更多日记”
    /// 行自带的顶线，本卡底线是另一条（同为 0.5pt、BearyColors.line、全宽、
    /// 贴 cell 底），故 #360 后截图里仍可见一条粗线。仅个人页容器在
    /// configure 前置 true；其余行、首页模式一律不动；复用时复位。
    var suppressBottomSeparator = false
    /// 本人个人页可见性图标开关（2026-11-30 Li 定）：仅个人页容器在 configure
    /// 前按 isOwnProfile 置 true；其余行、首页／时间线／搜索／详情模式一律
    /// false，不画图标；复用时复位。
    var profileShowsVisibilityIcon = false
    private var separatorHeightConstraint: NSLayoutConstraint?
    private var headerStackTopConstraint: NSLayoutConstraint?
    private var avatarTopConstraint: NSLayoutConstraint?
    /// 作者行顶对齐约束：titleStack.top == avatarContainer.top（用户名顶部与头像顶部平行）。
    /// 只在 pinRow 与 recipientRow 都藏时激活（见 updateDiaryStackSpacing）；
    /// 有行在作者行之上时停用、改走头行顶约束。
    private var authorRowTopConstraint: NSLayoutConstraint?
    /// 展示审计 G4-10：标题顶对齐约束：entryTitleLabel.top == avatarContainer.top
    /// （标题移到作者行上方后，头像顶改钉最上方文本行——标题在头行栈内且可见时
    /// 钉标题顶，否则钉作者行顶；见 updateDiaryStackSpacing）。
    private var titleTopConstraint: NSLayoutConstraint?
    /// 标题行零高约束：标题藏时用 required 把它压到 0 高（#1443 同款：隐藏行
    /// 仍占约 12pt 高会把作者行往下顶，顶掉外部钉顶约束）。
    private var titleZeroHeightConstraint: NSLayoutConstraint?
    /// 置顶行／@ 行零高约束：对应行藏时用 required 把它压到 0 高（只在对应行藏时激活，见 updateDiaryStackSpacing）。
    /// 132 真机实测（详情同款）：隐藏行仍占约 12pt 高，栈内链把作者行往下顶，#1443 的
    /// 钉顶约束被栈内部约束顶掉；零高约束钉死它。
    private var pinRowZeroHeightConstraint: NSLayoutConstraint?
    private var recipientRowZeroHeightConstraint: NSLayoutConstraint?
    /// 头行右缩进恒 −16；⋯ 留位走标题行末 titleMoreSpacer，不再按本人／他人改右缩进。
    private var headerStackTrailingConstraint: NSLayoutConstraint?
    /// 正文栈顶：头行底 + 6（紧贴用户名下方，取规范标题→正文档 6）；
    /// 头像底约束保留但停用（见 updateDiaryStackSpacing：#1184 后正文栈左缘在名字列、
    /// 头像列下方无文字，头像底不再是下限）；两条 required ≥ 约束定下限，
    /// 一条 999 的 = 约束把栈顶拉回头行底 + 6。
    private var bodyStackTopFromAvatarConstraint: NSLayoutConstraint?
    private var bodyStackTopFromHeaderConstraint: NSLayoutConstraint?
    private var bodyStackTopPinConstraint: NSLayoutConstraint?
    /// L21（91 包，个人主页模式）：本卡正文是否实测超 6 行（折叠按钮是否适用；
    /// 展示审计 G4-07：只按行数判定，300 字门槛已去掉），
    /// configure 时记下，供 setFoldDisplay 就地切换显示用，不再每次重算。
    private var foldApplies = false
    /// 就地同步用已显示态（个人主页模式；configure 写入、syncInteraction 维护）：
    /// 点赞数、收藏态、回应行显示签名，供判等与失败复原用，不另建模型副本。
    private var cellLikedByMe = false
    private var cellLikeCount = 0
    private var cellBookmarkedByMe = false
    /// 个人页控制器快连点时读取可见行最新点按态（不依赖 configure 时捕获的旧 entry；
    /// cellLikedByMe/cellLikeCount 由就地同步维护，恒等于最后一次点按态）。
    var profileLikeState: (liked: Bool, count: Int) { (cellLikedByMe, cellLikeCount) }
    /// 个人页控制器读行内最新先行回应态（快连点下控制器收到的 entry 形参是
    /// configure 时的旧快照，方向须按本值算；点赞同款 profileLikeState 口径）。
    var profileEmoteState: [EmoteCount] { currentEntry?.emotes ?? [] }
    var profileBookmarkedState: Bool { cellBookmarkedByMe }
    private var cellEmoteSignature = ""
    /// 回应行签名守卫有效标记：仅 renderEmotes 完成一次拆建后才置真，
    /// prepareForReuse 时清掉。没有它时，复用后首次渲染空列表会因
    /// 签名同为空串而误判“无变化”跳过拆建、旧篇 chip 残留。
    private var cellEmoteSignatureValid = false
    /// 个人主页模式互动禁用态（控制器传入；回应快连点改代次后不再按在途禁用）。
    private var profileDisabled = false
    private var authorTapInstalled = false

    // MARK: 左列头像（F4：无图时背后首字母圆透出；合并后两页同款容器 + 重试钮）

    private let avatarContainer: UIView = {
        let v = UIView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.backgroundColor = BearyColors.line
        v.layer.cornerRadius = 20
        v.clipsToBounds = true
        return v
    }()

    private let avatarInitialLabel: UILabel = {
        let lb = UILabel()
        lb.translatesAutoresizingMaskIntoConstraints = false
        lb.font = BearyDynamicType.avatarInitialSmallFont()
        lb.adjustsFontForContentSizeCategory = true
        lb.textColor = BearyColors.gray
        lb.textAlignment = .center
        return lb
    }()

    private let avatarImageView: UIImageView = {
        let v = UIImageView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.contentMode = .scaleAspectFill
        v.clipsToBounds = true
        v.layer.cornerRadius = 20
        v.backgroundColor = BearyColors.alpha(BearyColors.line, 0)
        return v
    }()

    /// 头像失败重试钮（清单第 13 项）：放 avatarContainer 内（avatarImageView 的兄弟层，
    /// 不拦截作者点按手势；隐藏时不占交互），失败时亮、点按重载头像。
    private lazy var avatarRetryButton: BearyFeedRetryButton = {
        return bearyFeedRetryButton(target: self, action: #selector(feedRetryTapped(_:)))
    }()

    // MARK: 头行

    // 112 视觉扫查：@ 行图标用 icon_at（编辑器/草稿箱/消息页 @ 同款），不用 icon_mail 信封。
    private let recipientIconView: UIImageView = {
        let v = UIImageView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.image = BearyFeedIconCache.image(named: "icon_at", pointSize: 13)
        v.tintColor = BearyColors.ink
        v.contentMode = .scaleAspectFit
        return v
    }()

    private let recipientLabel: UILabel = {
        let lb = UILabel()
        lb.translatesAutoresizingMaskIntoConstraints = false
        lb.textColor = BearyColors.ink
        lb.numberOfLines = 1
        return lb
    }()

    private lazy var recipientRow: UIStackView = {
        let st = UIStackView(arrangedSubviews: [recipientIconView, recipientLabel])
        st.translatesAutoresizingMaskIntoConstraints = false
        st.axis = .horizontal
        st.spacing = self.cardMode == .feed ? 5 : 4
        st.alignment = .center
        return st
    }()

    /// 批 E 卡片位置行：官方 icon_location 13 灰 + 位置文案；公开篇作者本人
    /// 也只看区级（与他人视角一致），不再另附提示行。无位置、或他人视角
    /// 下无区级、或公开篇无区级时整组隐藏，不留空行。
    private let locationIconView: UIImageView =
        BearyIconImageView.make(image: BearyLocationIcon.image(pointSize: 13))

    private let locationLabel: UILabel = {
        let lb = UILabel()
        lb.translatesAutoresizingMaskIntoConstraints = false
        lb.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 13))
        lb.adjustsFontForContentSizeCategory = true
        lb.textColor = BearyColors.gray
        lb.numberOfLines = 1
        lb.lineBreakMode = .byTruncatingTail
        return lb
    }()

    /// 地址与天气之间的间隔（宽 4，与栈间距 4 合计 12pt；无地址时与地址组
    /// 同藏，天气顶到左边缘；固定宽，不被栈拉伸）。
    private let locationWeatherSpacer: UIView = {
        let v = UIView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.isHidden = true
        return v
    }()

    /// 行尾吸余 spacer：满宽行富余宽度全由它吸掉（横向抱紧／抗压均为 1），
    /// 天气组贴在地址右侧、不被顶到右边缘；无地址时它仍在行尾，天气顶左。
    /// 不接手势，不挡卡片点按。
    private let locationTrailingSpacer: UIView = {
        let v = UIView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.isUserInteractionEnabled = false
        v.setContentHuggingPriority(UILayoutPriority(1), for: .horizontal)
        v.setContentCompressionResistancePriority(UILayoutPriority(1), for: .horizontal)
        return v
    }()

    /// 底行（左下角、正文区下面）：地址在左、天气组在地址右侧；无地址时
    /// 地址组与间隔同藏，天气组顶到左边缘；地址与天气全无时整行由
    /// updateBottomRowVisibility 藏起、不占位。行尾 locationTrailingSpacer
    /// 吸掉富余宽度，天气组贴地址、不顶右缘。
    private lazy var locationLineRow: UIStackView = {
        let st = UIStackView(arrangedSubviews: [locationIconView, locationLabel, locationWeatherSpacer, weatherGroup, locationTrailingSpacer])
        st.translatesAutoresizingMaskIntoConstraints = false
        st.axis = .horizontal
        st.spacing = 4
        st.alignment = .center
        return st
    }()

    private lazy var locationStack: UIStackView = {
        let st = UIStackView(arrangedSubviews: [locationLineRow])
        st.translatesAutoresizingMaskIntoConstraints = false
        st.axis = .vertical
        st.spacing = 4
        st.isHidden = true
        return st
    }()

    /// 标签完整版（2026-11-18）：标签 chips 横向滚动行（位置行之后、操作行
    /// 之前）。横向滚动不换行：标签多时向右滑看全，不撑高卡片；行高固定 28，
    /// chip 高 28、圆角 14，点按走 onTagTapped。无标签时整行隐藏、不占位。
    private lazy var tagsStack: UIStackView = {
        let st = UIStackView()
        st.translatesAutoresizingMaskIntoConstraints = false
        st.axis = .horizontal
        st.spacing = 8
        st.alignment = .center
        return st
    }()

    /// 标签行可视高度约束（28pt）：只在有标签时启用；无标签时停用，
    /// 让 bodyStack 把隐藏的整行压为 0。定高不能常驻——隐藏的
    /// arrangedSubview 若仍带高度约束会被栈重新撑开。
    private lazy var tagsScrollViewHeightConstraint: NSLayoutConstraint = {
        tagsScrollView.heightAnchor.constraint(equalToConstant: 28)
    }()

    private lazy var tagsScrollView: UIScrollView = {
        let sv = UIScrollView()
        sv.translatesAutoresizingMaskIntoConstraints = false
        sv.showsHorizontalScrollIndicator = false
        sv.isHidden = true
        sv.addSubview(tagsStack)
        NSLayoutConstraint.activate([
            tagsStack.topAnchor.constraint(equalTo: sv.contentLayoutGuide.topAnchor),
            tagsStack.bottomAnchor.constraint(equalTo: sv.contentLayoutGuide.bottomAnchor),
            tagsStack.leadingAnchor.constraint(equalTo: sv.contentLayoutGuide.leadingAnchor),
            tagsStack.trailingAnchor.constraint(equalTo: sv.contentLayoutGuide.trailingAnchor),
            tagsStack.heightAnchor.constraint(equalToConstant: 28),
        ])
        return sv
    }()

    private let nameLabel: UILabel = {
        let lb = UILabel()
        lb.translatesAutoresizingMaskIntoConstraints = false
        lb.font = BearyDynamicType.cardTitleFont()
        lb.adjustsFontForContentSizeCategory = true
        lb.textColor = BearyColors.ink
        lb.numberOfLines = 1
        return lb
    }()

    private let crownView: BearyCrownView = {
        let v = BearyCrownView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.isHidden = true
        return v
    }()

    /// 皇冠容器：卡片/详情作者行是 .firstBaseline 栈，纯 UIView 的基线就是底边，
    /// 皇冠直接进栈时底边钉在名字基线上，中心比名字大写字母中心高约
    /// (19 − capHeight)/2 ≈ 3.6pt，即肉眼可见的“偏上”。容器与名字等高、
    /// 底边钉基线，皇冠在容器内居中后中心即落在 cap 中心附近（SF 度量下
    /// label 高度中心与 cap 中心差 <0.3pt），且等高约束随动态字号自动跟随。
    /// 隐藏时容器与皇冠同藏，不留 19pt 空位。
    private let crownWrapView: UIView = {
        let v = UIView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.isHidden = true
        return v
    }()

    private let timeLabel: UILabel = {
        let lb = UILabel()
        lb.translatesAutoresizingMaskIntoConstraints = false
        lb.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 13))
        lb.adjustsFontForContentSizeCategory = true
        lb.textColor = BearyColors.gray
        lb.numberOfLines = 1
        return lb
    }()

    private let weatherImageView: UIImageView = BearyIconImageView.make(isHidden: true)

    /// 天气图标的 15×15 盒：图标在盒内居中；盒与气温标签同在左下角天气行。
    /// （原在作者行 timeLabel 旁做基线对齐，2026-11-10 移入正文区下面的天气行，
    /// 盒改为固定 15 高，不再与 timeLabel 等高。）
    private let weatherWrapLabel: UILabel = {
        let lb = UILabel()
        lb.translatesAutoresizingMaskIntoConstraints = false
        lb.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 13))
        lb.adjustsFontForContentSizeCategory = true
        lb.isHidden = true
        return lb
    }()

    /// 卡片作者行气温（跟天气图标走同一处：有后端 temperature_c 才显，无值不留空位）。
    private let weatherTempLabel: UILabel = {
        let lb = UILabel()
        lb.translatesAutoresizingMaskIntoConstraints = false
        lb.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 13))
        lb.adjustsFontForContentSizeCategory = true
        lb.textColor = BearyColors.gray
        lb.numberOfLines = 1
        lb.isHidden = true
        lb.setContentHuggingPriority(.required, for: .horizontal)
        lb.setContentCompressionResistancePriority(.required, for: .horizontal)
        return lb
    }()

    /// 卡片中文天气名（BearyText.weatherNames：晴／多云／阴……；无 key 或查不到
    /// 映射时隐藏、不留空位，与气温同款 13pt 动态字号灰字）。
    private let weatherNameLabel: UILabel = {
        let lb = UILabel()
        lb.translatesAutoresizingMaskIntoConstraints = false
        lb.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 13))
        lb.adjustsFontForContentSizeCategory = true
        lb.textColor = BearyColors.gray
        lb.numberOfLines = 1
        lb.isHidden = true
        lb.setContentHuggingPriority(.required, for: .horizontal)
        lb.setContentCompressionResistancePriority(.required, for: .horizontal)
        return lb
    }()

    /// 天气组（图标 15 + 中文名 + 气温，间距 6，与旧天气行同款；并进地址行后
    /// 仍是独立一组，三个子视图各自显隐、全藏时整组不占位）。
    private lazy var weatherGroup: UIStackView = {
        let st = UIStackView(arrangedSubviews: [weatherWrapLabel, weatherNameLabel, weatherTempLabel])
        st.translatesAutoresizingMaskIntoConstraints = false
        st.axis = .horizontal
        st.spacing = 6
        st.alignment = .center
        return st
    }()

    /// E3：落点行天气 Lottie 覆盖层（仅 gotoEntry 落点行创建；其他行恒为 nil，
    /// 天气标只显示底层 wx 静态图）。停播时摘层即回到静态图，不改静态图本身。
    private var weatherEmoteView: BearyEmoteView?

    private lazy var titleStack: UIStackView = {
        // 2026-11-25 Li 定：时间贴昵称／皇冠右侧（垫片挪到时间组之后吸掉剩余
        // 宽度），不再钉右缘；间距仍统一 6。
        let st = UIStackView(arrangedSubviews: [nameLabel, crownWrapView, timeLabel, visibilityIconView, limitedPillView, titleSpacerLabel])
        st.translatesAutoresizingMaskIntoConstraints = false
        st.axis = .horizontal
        // 姓名→皇冠间距 6（2026-11-05 ChatGPT 间距跟进；徽章已下线摘掉，
        // 皇冠直接贴名字；整行统一间距，名字→皇冠、皇冠→时间等同值）。
        st.spacing = 6
        // 标题行对齐（Li 2026-10-27 定：两页统一按文字基线对齐）：feed 与
        // profile 均为 .firstBaseline（网页口径 display:flex;align-items:baseline，
        // 16.5 名与 14 时间、天气、心情按基线对齐）。
        st.alignment = .firstBaseline
        st.distribution = .fill
        return st
    }()

    /// 标题行弹性垫片：横向 hugging/compression 均为最低（1），独吞标题行全部
    /// 剩余宽度，使名字／皇冠／时间／心情组紧贴在左、⋯ 槽位仍在右缘；空间不足时垫片先缩到 0，
    /// 再由名字（defaultLow）截断。空 UILabel 自带基线，不破坏 firstBaseline 对齐。
    private let titleSpacerLabel: UILabel = {
        let lb = UILabel()
        lb.translatesAutoresizingMaskIntoConstraints = false
        return lb
    }()

    /// R4 App：日记标题行（非作者行 titleStack）。16.5pt 粗体，走
    /// BearyDynamicType.cardTitleFont()（scaledFont）+ adjustsFontForContentSizeCategory；
    /// 两行截断（小屏及大字号下单行易截断，放宽至 2 行；仍截尾，不另发明文案）；空标题时
    /// isHidden，stack 不为其留高度、不留空行（见 updateEntryTitle）。
    private let entryTitleLabel: UILabel = {
        let lb = UILabel()
        lb.translatesAutoresizingMaskIntoConstraints = false
        lb.font = BearyDynamicType.cardTitleFont()
        lb.adjustsFontForContentSizeCategory = true
        lb.textColor = BearyColors.ink
        lb.numberOfLines = 2
        lb.lineBreakMode = .byTruncatingTail
        lb.isHidden = true
        return lb
    }()

    private let contentLabel: UILabel = {
        let lb = UILabel()
        lb.translatesAutoresizingMaskIntoConstraints = false
        lb.font = BearyDynamicType.diaryBodyFont()
        lb.adjustsFontForContentSizeCategory = true
        lb.textColor = BearyColors.ink
        lb.numberOfLines = 0
        // P3-3：长串断行——超长无空格 token 按字符断行，不溢出；字号行高不动。
        lb.lineBreakMode = .byCharWrapping
        // 2026-12-05 三套审查 L-02：标点避头尾——“。”等标点不再单独占一行成孤字。
        lb.lineBreakStrategy = .pushOut
        return lb
    }()

    private lazy var foldButton: UIButton = {
        let btn = BearyHit44Button(type: .system)
        btn.translatesAutoresizingMaskIntoConstraints = false
        btn.titleLabel?.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 14))
        btn.titleLabel?.adjustsFontForContentSizeCategory = true
        btn.setTitleColor(BearyColors.gray, for: .normal)
        btn.tintColor = BearyColors.gray
        btn.setImage(BearyFeedIconCache.image(named: "icon_chevron_down", pointSize: 14), for: .normal)
        btn.titleEdgeInsets = UIEdgeInsets(top: 0, left: 4, bottom: 0, right: 0)
        btn.contentHorizontalAlignment = .left
        // 首页口径带内边距（4/2/4/2），个人主页口径无内边距，各保各的。
        if self.cardMode == .feed {
            btn.contentEdgeInsets = UIEdgeInsets(top: 4, left: 2, bottom: 4, right: 2)
        }
        btn.isHidden = true
        btn.addTarget(self, action: #selector(foldButtonTapped), for: .touchUpInside)
        return btn
    }()

    /// 九宫格入口：图片数 > 3 时在图片条下方弹起；纯文字 pill（官方手绘包里
    /// 无现成网格图标，不自绘）。样式走规范 token：surface2 底、墨字、13 semibold、
    /// 圆角 single 12、高 32。点按走 onNineGridTapped，Plus 门控在容器侧。
    private lazy var nineGridButton: UIButton = {
        let btn = BearyHit44Button(type: .system)
        btn.translatesAutoresizingMaskIntoConstraints = false
        btn.titleLabel?.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 13, weight: .semibold))
        btn.titleLabel?.adjustsFontForContentSizeCategory = true
        btn.setTitle("九宫格", for: .normal)
        btn.setTitleColor(BearyColors.ink, for: .normal)
        btn.backgroundColor = BearyColors.surface2
        btn.layer.cornerRadius = BearyCorners.single
        btn.clipsToBounds = true
        btn.contentEdgeInsets = UIEdgeInsets(top: 0, left: 12, bottom: 0, right: 12)
        btn.addTarget(self, action: #selector(nineGridButtonTapped), for: .touchUpInside)
        return btn
    }()

    /// 九宫格按钮容器：左贴内容缘，栈内隐藏时自动压零、不留空位。
    private lazy var nineGridWrapView: UIView = {
        let v = UIView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.isHidden = true
        v.alpha = 0
        v.addSubview(nineGridButton)
        NSLayoutConstraint.activate([
            nineGridButton.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            nineGridButton.topAnchor.constraint(equalTo: v.topAnchor),
            nineGridButton.bottomAnchor.constraint(equalTo: v.bottomAnchor),
            nineGridButton.heightAnchor.constraint(equalToConstant: 32),
        ])
        return v
    }()

    private let quoteView = BearyQuoteCardView()

    /// 视频日记播放区（第一媒体位，图片条之前）：封面＋播放钮＋时长角标，
    /// 点按用系统播放器播签名 URL；无 video_key/video_url 时隐藏（见 renderVideo）。
    private let videoPlayerView = BearyVideoPlayerView()

    private let imagesScrollView: UIScrollView = {
        let sv = UIScrollView()
        sv.translatesAutoresizingMaskIntoConstraints = false
        sv.showsHorizontalScrollIndicator = false
        // 116 后扫查：与广场/个人页同口径——关掉 delaysContentTouches，滚动容器里的点按立即响应，不等滚动判定。
        sv.delaysContentTouches = false
        sv.isHidden = true
        return sv
    }()

    private let imagesStack: UIStackView = {
        let st = UIStackView()
        st.translatesAutoresizingMaskIntoConstraints = false
        st.axis = .horizontal
        st.spacing = 8
        st.alignment = .fill
        st.distribution = .fill
        return st
    }()

    private lazy var likeButton: UIButton = {
        let btn = BearyHit44Button(type: .system)
        btn.translatesAutoresizingMaskIntoConstraints = false
        btn.titleLabel?.font = BearyDynamicType.tabularDigitsFont(ofSize: 14)
        btn.titleLabel?.adjustsFontForContentSizeCategory = true
        btn.contentEdgeInsets = UIEdgeInsets.zero
        btn.titleEdgeInsets = UIEdgeInsets(top: 0, left: 6, bottom: 0, right: 0)
        btn.addTarget(self, action: #selector(likeButtonTapped), for: .touchUpInside)
        btn.addTarget(self, action: #selector(iconTouchDown(_:)), for: .touchDown)
        btn.addTarget(self, action: #selector(iconTouchUp(_:)), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        // 跟手批：按下即预览、抬起在外/滚动取消即复原（API 只在抬起确认时发）。
        btn.addTarget(self, action: #selector(likePressDown), for: .touchDown)
        btn.addTarget(self, action: #selector(likePressCancelled), for: [.touchUpOutside, .touchCancel])
        return btn
    }()

    private lazy var bookmarkButton: UIButton = {
        let btn = BearyHit44Button(type: .system)
        btn.translatesAutoresizingMaskIntoConstraints = false
        // L-03：收藏数同款标题（图标＋数字，点赞钮同款字号／边距）。
        btn.titleLabel?.font = BearyDynamicType.tabularDigitsFont(ofSize: 14)
        btn.titleLabel?.adjustsFontForContentSizeCategory = true
        btn.contentEdgeInsets = UIEdgeInsets.zero
        btn.titleEdgeInsets = likeButton.titleEdgeInsets
        btn.addTarget(self, action: #selector(bookmarkButtonTapped), for: .touchUpInside)
        // W6：原 iconTouchDown 只缩 .84，改通用按压（只缩放），点赞钮不动（已有 likePressDown）。
        btn.bearyAddPressFeedback()
        return btn
    }()

    private lazy var shareButton: UIButton = {
        let btn = BearyHit44Button(type: .system)
        btn.translatesAutoresizingMaskIntoConstraints = false
        btn.setImage(BearyFeedIconCache.image(named: "icon_share", pointSize: 24), for: .normal)
        btn.tintColor = BearyColors.gray
        btn.addTarget(self, action: #selector(shareButtonTapped), for: .touchUpInside)
        // W6：同收藏钮，改通用按压（缩 .84 + .light）。
        btn.bearyAddPressFeedback()
        return btn
    }()

    /// 分享钮隐藏时的槽位占位：非公开卡没有分享钮，栈尾留一个与分享钮同
    /// 框 24pt 的空位，行尾槽位不随分享显隐变化。收藏改到点赞右边当邻居
    /// 后不再依赖它定位（见 actionStack）。空白 UIView 默认不拦截触摸、
    /// 不进无障碍；只占位，不画任何东西。
    private lazy var shareSlotSpacer: UIView = {
        let v = UIView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.isHidden = true
        v.isAccessibilityElement = false
        v.widthAnchor.constraint(equalToConstant: 24).isActive = true
        v.heightAnchor.constraint(equalToConstant: 24).isActive = true
        return v
    }()

    // MARK: 回应行（网页 .emote-row 口径：chip + 行末 + 钮，自动换行；两页统一流式）

    private let emoteFlowView: BearyEmoteFlowView = {
        let v = BearyEmoteFlowView()
        v.translatesAutoresizingMaskIntoConstraints = false
        return v
    }()

    /// 首页模式 + 钮：虚线 34 圆圈（原 BearyFeedDashedAddButton，父类已换 Hit44）。
    private var feedAddButton: BearyDiaryCardDashedAddButton?
    /// 个人主页模式 + 钮：与首页同款虚线 34 圆圈（原实心 32 圆钮已随本修统一删除）。
    private var profileAddButton: BearyDiaryCardDashedAddButton?

    /// 2026-10-31 卡片 ⋯ 菜单钮（时间线风格）：官方 icon_more 横向三点 21pt 灰色、
    /// 28×28 帧（BearyHit44Button 扩后热区仍 44），挂 contentView 右上角、对齐标题行；
    /// 本人卡与他人公开卡均显（本人：编辑／修改权限／删除；他人：举报），其余藏。
    /// 标题行末的 titleMoreSpacer（28 宽 + 8 间距）给 ⋯ 留位，头行右缩进恒 −16，
    /// 操作行不再随本人／他人左移（旧小地球 −52 口径随本批废止）。
    private lazy var moreButton: UIButton = {
        let btn = BearyHit44Button(type: .custom)
        btn.translatesAutoresizingMaskIntoConstraints = false
        btn.setImage(BearyFeedIconCache.image(named: "icon_more", pointSize: 24), for: .normal)
        btn.tintColor = BearyColors.gray
        btn.widthAnchor.constraint(equalToConstant: 28).isActive = true
        btn.heightAnchor.constraint(equalToConstant: 28).isActive = true
        btn.addTarget(self, action: #selector(moreTapped), for: .touchUpInside)
        btn.bearyAddPressFeedback()
        btn.accessibilityLabel = "更多操作"
        btn.isHidden = true
        return btn
    }()

    /// 标题行末 ⋯ 留位垫片：宽 28，与 ⋯（28 框、右沿 −16）之间隔标题行间距 8，
    /// 标题内容末缘恒为 −52；⋯ 藏时垫片同步藏，标题行恢复满宽。
    private let titleMoreSpacer: UILabel = {
        // 空 UILabel 自带基线，不破坏标题行 firstBaseline 对齐（titleSpacerLabel 同款口径）。
        let lb = UILabel()
        lb.translatesAutoresizingMaskIntoConstraints = false
        lb.widthAnchor.constraint(equalToConstant: 28).isActive = true
        return lb
    }()

    private lazy var actionStack: BearyActionStackView = {
        // 收藏挪到点赞右边当邻居：点赞留左，收藏紧邻其右，分享仍钉右缘。
        // 顺序 [点赞， 收藏， 倒计时图标， 倒计时， spacer， 分享， 占位 spacer]：
        // 限时倒计时（图标＋文字）贴在收藏右边（2026-11-29 Li 定，此前贴点赞右边）；
        // 非限时篇倒计时两项隐藏，顺序退回 [点赞， 收藏， spacer， 分享， 占位 spacer]。
        // 中部 spacer（最低 hugging / 最低抗压）吸掉全部剩余宽度，分享位置一字不动。
        // 两模式共用同一 actionStack（广场 .feed / 个人页 .profile 均走此栈），改一处
        // 即全覆盖，无分叉面。
        // 点赞—收藏间距单独 BearySpace.xxl（24，规范 §3）：栈 spacing 仍 16，
        // 落在收藏—spacer 与 spacer—分享之间，被 spacer 宽度吸收。24 不是
        // 16：两钮框均为 24，BearyHit44Button 各向外扩 (44-24)/2 = 10，
        // 间距 16 时两 44pt 热区重叠 10+10-16 = 4pt；间距 24 时留
        // 24-10-10 = 4pt 间隙、严格不交。点赞有数时框更宽、外扩更小、间隙
        // 更大，最坏情况即 0 赞图标-only。视觉尺寸不动：收藏仍 21 视觉、
        // 24 框，行尾右沿仍钉在右列右缘；分享隐藏时占位 spacer 仍占分享槽位。
        // 操作行三处间距（点赞—收藏、收藏—图标、图标—倒计时）一律 xxl
        //（2026-11-30 Li 定均分），图标与倒计时文字不再贴紧。
        let actionSpacer = UIView()
        actionSpacer.setContentHuggingPriority(UILayoutPriority(1), for: .horizontal)
        actionSpacer.setContentCompressionResistancePriority(UILayoutPriority(1), for: .horizontal)
        let st = BearyActionStackView(arrangedSubviews: [likeButton, bookmarkButton, limitedCountdownIconView, limitedCountdownLabel, actionSpacer, shareButton, shareSlotSpacer])
        st.translatesAutoresizingMaskIntoConstraints = false
        st.axis = .horizontal
        st.spacing = 16
        st.setCustomSpacing(BearySpace.xxl, after: likeButton)
        st.setCustomSpacing(BearySpace.xxl, after: limitedCountdownIconView)
        st.setCustomSpacing(BearySpace.xxl, after: limitedCountdownLabel)
        st.alignment = .center
        return st
    }()

    /// 游客详情（作者主页展开态）：登录提示条，lazy 只创建一次，默认隐藏，
    /// 仅由个人主页模式 configure 在游客展开态时显示（见该方法末尾的游客分支；
    /// Feed 的 configure(with:) 从不碰它）。整行 44pt 可点，点按走 onRequireLogin
    ///（容器接登录提示 Sheet，本 cell 不建 Sheet）；isGuestMode 由协调员在
    /// SessionManager 加，只读、不在本文件定义。
    private lazy var guestLoginPromptButton: UIButton = {
        let btn = BearyHit44Button(type: .system)
        btn.translatesAutoresizingMaskIntoConstraints = false
        btn.titleLabel?.font = BearyDynamicType.smallBodyFont()
        btn.titleLabel?.adjustsFontForContentSizeCategory = true
        btn.setTitle("登录后可点赞、回应、收藏 ›", for: .normal)
        btn.setTitleColor(BearyColors.gray, for: .normal)
        btn.setTitleColor(BearyColors.gray, for: .highlighted)
        btn.adjustsImageWhenHighlighted = false
        btn.contentHorizontalAlignment = .left
        btn.heightAnchor.constraint(equalToConstant: 44).isActive = true
        btn.isHidden = true
        btn.addTarget(self, action: #selector(guestLoginPromptTapped), for: .touchUpInside)
        btn.bearyAddPressFeedback()
        return btn
    }()

    @objc private func guestLoginPromptTapped() {
        onRequireLogin?()
    }

    /// 头行栈（2026-11-05 日记布局统一：头像 + 昵称行独占一行，标题/正文不再侵入）：
    /// 只放置顶行、写给行、作者行；左缘贴头像右缘（间距 12），右缩进 16。
    private lazy var headerStack: UIStackView = {
        let st = UIStackView(arrangedSubviews: [pinRow, recipientRow, entryTitleLabel, titleStack])
        st.translatesAutoresizingMaskIntoConstraints = false
        st.axis = .vertical
        st.alignment = .fill
        st.distribution = .fill
        // 两栈共用 spacing 0 + 一张对照表（见 updateDiaryStackSpacing）。
        st.spacing = 0
        return st
    }()

    /// 正文栈（2026-11-05 日记布局统一）：折叠正文、图片条、引用卡、位置行、
    /// 操作行、游客提示条、回应行一律全宽——左缘与内容左缘齐平（16），不再缩进
    /// 到昵称位置；顶缘取头像底与头行底较大者 + 间距（见 setupConstraints）。
    /// 标题已移到头行栈作者行上方（展示审计 G4-10），不在此栈。
    private lazy var bodyStack: BearyPassThroughStackView = {
        quoteView.translatesAutoresizingMaskIntoConstraints = false
        let st = BearyPassThroughStackView(arrangedSubviews: [contentLabel, foldButton, videoPlayerView, imagesScrollView, nineGridWrapView, quoteView, locationStack, tagsScrollView, actionStack, guestLoginPromptButton, emoteFlowView])
        // 清单 18：中间栈透传回应行扩后热区（只认 emoteFlowView 内钮，其他行不动）。
        st.passThroughRoot = emoteFlowView
        st.translatesAutoresizingMaskIntoConstraints = false
        st.axis = .vertical
        st.alignment = .fill
        st.distribution = .fill
        // fixall-cell 2-2：两模式共用 spacing 0 + 一张对照表（见 updateDiaryStackSpacing），
        // 不再靠个人页的基底 spacing 10 补 quote/images/action 三处空缺。
        st.spacing = 0
        return st
    }()

    private let separatorView: UIView = {
        let v = UIView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.backgroundColor = BearyColors.line
        return v
    }()

    /// 限时虚线气泡（2026-11-19 预览定版）：包住标题＋正文；仅限时篇（存活或已到期）显。
    /// 平时隐藏，不影响普通卡；限时态下标题／正文 label 移进气泡内文字栈。
    private let limitedBubbleView = BearyLimitedBubbleView()
    /// 气泡外框（2026-11-29 Li 定：外框跟着内容自动变）：正文栈是 .fill 对齐，
    /// 气泡直接进栈会被拉满卡宽；改走包一层容器——容器撑满栈宽，气泡在容器内
    /// 左贴边、右缘 ≤ 容器右缘，宽度贴着内容走（短文本收窄、多行撑满到卡宽、
    /// 大表情只包着表情），高度随内容长。气泡常驻容器内，只随容器进出正文栈。
    private lazy var limitedBubbleWrapView: UIView = {
        let wrap = UIView()
        wrap.translatesAutoresizingMaskIntoConstraints = false
        limitedBubbleView.translatesAutoresizingMaskIntoConstraints = false
        wrap.addSubview(limitedBubbleView)
        NSLayoutConstraint.activate([
            limitedBubbleView.topAnchor.constraint(equalTo: wrap.topAnchor),
            limitedBubbleView.bottomAnchor.constraint(equalTo: wrap.bottomAnchor),
            limitedBubbleView.leadingAnchor.constraint(equalTo: wrap.leadingAnchor),
            limitedBubbleView.trailingAnchor.constraint(lessThanOrEqualTo: wrap.trailingAnchor),
        ])
        return wrap
    }()
    /// 气泡是否已接管标题／正文（移入移出须幂等，复用与 configure 都可能重复调）。
    private var limitedBubbleActive = false

    /// 限时倒计时（操作行第一行，紧贴收藏右边；15 semibold，颜色跟随四档状态；
    /// 仅限时篇显，<1 小时每秒跳一次）。展示审计 G4-11：走 scaledFont＋
    /// adjustsFontForContentSizeCategory，与其余行内文字同口径，大字号档位跟随缩放。
    private let limitedCountdownLabel: UILabel = {
        let l = UILabel()
        l.translatesAutoresizingMaskIntoConstraints = false
        l.font = BearyDynamicType.smallSemiboldFont()
        l.adjustsFontForContentSizeCategory = true
        l.textColor = BearyColors.limitedCalmCountdown
        l.numberOfLines = 1
        l.isHidden = true
        l.setContentHuggingPriority(.required, for: .horizontal)
        l.setContentCompressionResistancePriority(.required, for: .horizontal)
        return l
    }()

    /// 限时倒计时前的小熊脸（2026-11-19 Li 定补）：官方 icon_limited（熊头＋虚线环，
    /// 与限时档同款），24×24 模板图，tint 跟随倒计时四档颜色；仅限时篇显。
    /// 光学对齐（2026-11-30 实测）：资产墨量偏上——耳与眼在中心线上方、下半只剩细虚线弧，
    /// 视觉中心比点赞／收藏高约 1pt；栈是 .center 对齐、框都是 24，约束层面已对齐，
    /// 改数值修不了。只把渲染下移 1pt（不改布局、不改间距）；下移后虚线环外框
    /// 与爱心外框上下沿恰好重合（均为 13–64px @3x）。
    private let limitedCountdownIconView: UIImageView = {
        let v = UIImageView(image: BearyIconImages.image(named: "icon_limited", pointSize: 24))
        v.translatesAutoresizingMaskIntoConstraints = false
        v.contentMode = .scaleAspectFit
        v.tintColor = BearyColors.limitedCalmCountdown
        v.isHidden = true
        v.widthAnchor.constraint(equalToConstant: 24).isActive = true
        v.heightAnchor.constraint(equalToConstant: 24).isActive = true
        v.transform = CGAffineTransform(translationX: 0, y: 1)
        v.setContentHuggingPriority(.required, for: .horizontal)
        v.setContentCompressionResistancePriority(.required, for: .horizontal)
        return v
    }()

    /// 本人个人页可见性图标（2026-11-30 Li 定）：只在本人看自己的个人页时显，
    /// 非公开档才画——私密 icon_lock／仅好友 icon_friends_lock／存活限时 icon_clock
    ///（限时不用 icon_limited：倒计时行已有 24pt 同款熊脸标，再挂一个是重复标）；
    /// 公开不画，到期转私密的限时篇已有“私密”pill，不再重复标。13×13 灰，跟时间同色。
    private let visibilityIconView: UIImageView = {
        let v = UIImageView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.contentMode = .scaleAspectFit
        v.tintColor = BearyColors.gray
        v.isHidden = true
        v.widthAnchor.constraint(equalToConstant: 13).isActive = true
        v.heightAnchor.constraint(equalToConstant: 13).isActive = true
        v.setContentHuggingPriority(.required, for: .horizontal)
        v.setContentCompressionResistancePriority(.required, for: .horizontal)
        return v
    }()

    /// 限时 pill（作者行时间后；13 semibold，按态取色：存活“限时”深紫虚线边／到期“私密”深蓝实线边）。
    private let limitedPillView = BearyLimitedPillView()

    /// 限时倒计时 1 秒 tick：仅存活期限时篇在窗时跑；复用／离窗／到期即停。
    /// 起停走共享 BearyCountdownTimer，tick 留本卡自己的 limitedCountdownTick。
    private var limitedCountdownTimer = BearyCountdownTimer()
    /// 上次应用的倒计时档位：tick 只在档位跃迁时整组重算，其余只刷文字。
    private var limitedCountdownState: BearyEphemeral.CountdownState?

    /// 置顶标识行（卡片最上方，仅个人页显示）：官方 icon_pin 15（模板图＋deepOrangeText tint，
    /// 2026-12-05 三套审查 L5：橙 tint 白底仅 2.20:1；BearyFeedIconCache 同款缓存口径）＋ 12 semibold 文案；文案色走 deepOrangeText
    /// （文字前景 token，浅色为深橙 #C2410C、深色为预览橙 #ff9500）；非置顶整组隐藏，不留空行。
    /// 2026-11-03 Li 再纠正：置顶标识仅限个人页，广场不画（pinRow 按 cardMode 隐藏）。
    private let pinIconView: UIImageView = {
        let v = UIImageView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.image = BearyFeedIconCache.image(named: "icon_pin", pointSize: 15)
        v.tintColor = BearyColors.deepOrangeText
        v.contentMode = .scaleAspectFit
        return v
    }()

    private let pinLabel: UILabel = {
        let l = UILabel()
        l.translatesAutoresizingMaskIntoConstraints = false
        l.font = BearyDynamicType.captionSemiboldFont()
        l.adjustsFontForContentSizeCategory = true
        l.textColor = BearyColors.deepOrangeText
        l.text = "置顶"
        return l
    }()

    private lazy var pinRow: UIStackView = {
        let st = UIStackView(arrangedSubviews: [pinIconView, pinLabel])
        st.translatesAutoresizingMaskIntoConstraints = false
        st.axis = .horizontal
        st.spacing = 4
        st.alignment = .center
        st.isHidden = true
        return st
    }()

    private var imageHeightConstraint: NSLayoutConstraint?
    private var separatorTopGap: CGFloat {
        // 底线距正文栈 17（线高 1：16 + 1，正文栈底到 cell 底总距仍 18，行高与篇间节奏不变）。
        return 17
    }

    /// 94 包：图片槽位复用——9 只槽位在 init 时一次建好挂进 imagesStack
    /// （条目图片上限 9 张），configure 只改图/宽/显隐，prepareForReuse
    /// 只取消在途加载并隐藏，不再每次销毁重建 UIImageView。合并后首页也走
    /// 槽位（原首页每 configure 新建一批视图）；每槽位带 Feed 口径重试钮
    /// （个人主页原槽位无重试，合并后补齐，池化保留）。
    private var imageSlots: [UIImageView] = []
    private var imageSlotWidthConstraints: [NSLayoutConstraint] = []
    private var imageSlotRetryButtons: [BearyFeedRetryButton] = []
    /// 实况覆盖层（与槽位一一对应）与每槽长按手势：平时隐藏、静态帧仍是
    /// 原槽位 UIImageView；实况就绪后覆盖层显现，长按播实况，点按进灯箱
    /// 不动（长按后的抬手点按凭覆盖层的 suppressTapUntil 压住一次）。
    private var imageSlotLiveViews: [BearyLivePhotoView] = []
    private var imageSlotLivePresses: [UILongPressGestureRecognizer?] = []

    /// 图片条捏合拼图：双指捏合把间距 8 → 0、圆角 12 → 0（图贴在一起且无圆角），张开恢复 8 / 12。
    /// 只动 imagesStack.spacing 与槽位圆角，不动槽宽/高，不缩放单张图；灯箱自带的
    /// 单图捏合缩放不在此改动范围。滚动视图本身未开 zoom（min/max 均为 1），
    /// 其内置捏合手势不会抢占本手势。
    private var stripPinchStartProgress: CGFloat = 0
    private var stripPinchJoined = false

    private func installImageStripPinch() {
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(imageStripPinched(_:)))
        pinch.delegate = self
        imagesScrollView.addGestureRecognizer(pinch)
    }

    /// 捏合跟手圆角：progress 0 → 圆角 12，progress 1（贴合）→ 圆角 0，与间距同一进度走，
    /// 不在松手瞬间跳变；只改槽位图层圆角，不动其他圆角。
    private func applyImageStripCornerRadius(progress: CGFloat) {
        let radius = 12 * (1 - max(0, min(1, progress)))
        for slot in imageSlots { slot.layer.cornerRadius = radius }
    }

    /// 展示审计 G7-07：灯箱关场回当前图——按下标取槽位在 window 下的矩形与焦点视图；
    /// 槽位隐藏（未用）或被图片条横向滚出视口时返回 nil，走淡出兜底。
    func imageSlotOrigin(at index: Int) -> (frame: CGRect, element: UIView?)? {
        guard index >= 0, index < imageSlots.count else { return nil }
        let slot = imageSlots[index]
        guard !slot.isHidden else { return nil }
        let frame = slot.convert(slot.bounds, to: nil)
        let visible = imagesScrollView.convert(imagesScrollView.bounds, to: nil)
        guard frame.intersects(visible) else { return nil }
        return (frame: frame, element: slot)
    }

    @objc private func imageStripPinched(_ gesture: UIPinchGestureRecognizer) {
        // 单图时无间距可收，不接管手势（也不禁滚动）。
        let visibleCount = imageSlots.filter { !$0.isHidden }.count
        guard visibleCount >= 2 else { return }
        switch gesture.state {
        case .began:
            // 以当前实际间距起算，防上一轮贴合动画中途被新一轮捏合打断时跳变。
            stripPinchStartProgress = max(0, min(1, 1 - imagesStack.spacing / 8))
            imagesScrollView.isScrollEnabled = false
        case .changed:
            // scale < 1 为捏合（progress 增大、间距收小），scale > 1 为张开（反向）；
            // 从贴合态起手张开同样走这条式子，不会出现“贴合后张开无效”。
            let progress = max(0, min(1, stripPinchStartProgress + (1 - gesture.scale)))
            imagesStack.spacing = 8 * (1 - progress)
            applyImageStripCornerRadius(progress: progress)
            // 审计动效组：跟手过程只改值 + setNeedsLayout，不逐帧强制 layout；
            // 下一 runloop 布局即下一帧见效，跟手感不变；松手后的落点动画
            // （.ended 的 UIView.animate 内）仍用 layoutIfNeeded 做结算。
            imagesScrollView.setNeedsLayout()
        case .ended, .cancelled, .failed:
            imagesScrollView.isScrollEnabled = true
            let progress = max(0, min(1, stripPinchStartProgress + (1 - gesture.scale)))
            let wasJoined = stripPinchJoined
            stripPinchJoined = progress >= 0.5
            // 拼合/张开落点到位时各轻震一次：只在 .ended 且落点状态真的变化时震，
            // 跟手过程、取消/失败、原地未变都不震；震动走 BearyHaptics 口径，
            // 不拿减动效门控（两者不是一回事，见 BearyHaptics 头注释）。
            if gesture.state == .ended && wasJoined != stripPinchJoined {
                BearyHaptics.press()
            }
            // 捏合拼图落点走拖拽收尾统一弹簧 0.26s／damping 0.7（落点动画
            // 属性是间距／圆角、非缩放量，捏合速度无直接映射，初速度取 0）；减动效直接落终值，不播弹簧。
            if UIAccessibility.isReduceMotionEnabled {
                self.imagesStack.spacing = self.stripPinchJoined ? 0 : 8
                self.applyImageStripCornerRadius(progress: self.stripPinchJoined ? 1 : 0)
                self.imagesScrollView.layoutIfNeeded()
            } else {
                UIView.animate(withDuration: BearyMotion.normal, delay: 0, usingSpringWithDamping: 0.7, initialSpringVelocity: 0, options: [], animations: {
                    self.imagesStack.spacing = self.stripPinchJoined ? 0 : 8
                    self.applyImageStripCornerRadius(progress: self.stripPinchJoined ? 1 : 0)
                    self.imagesScrollView.layoutIfNeeded()
                })
            }
        default:
            break
        }
    }

    private func resetImageStripPinch() {
        stripPinchJoined = false
        imagesStack.spacing = 8
        applyImageStripCornerRadius(progress: 0)
        imagesScrollView.isScrollEnabled = true
    }

    /// 九宫格入口隐藏动画代次：收起动画完成时若已有新一轮展开，须以新态为准、不再藏。
    private var nineGridHideToken = 0

    /// 九宫格入口显隐：图片数 > 3 才出现；状态真变时才动（复用滚动不闪）。
    /// 出现走规范 §6 局部状态 0.18s 淡入，减动效直设；收起先淡出、完成再藏。
    private func updateNineGridButton(count: Int) {
        let shouldShow = count > 3
        guard nineGridWrapView.isHidden == shouldShow else { return }
        nineGridHideToken += 1
        let animated = window != nil && !UIAccessibility.isReduceMotionEnabled
        if shouldShow {
            nineGridWrapView.isHidden = false
            nineGridWrapView.alpha = animated ? 0 : 1
            if animated {
                UIView.animate(withDuration: BearyMotion.micro) {
                    self.nineGridWrapView.alpha = 1
                }
            }
        } else {
            if animated {
                let token = nineGridHideToken
                UIView.animate(withDuration: BearyMotion.micro, animations: {
                    self.nineGridWrapView.alpha = 0
                }, completion: { _ in
                    guard token == self.nineGridHideToken else { return }
                    self.nineGridWrapView.isHidden = true
                    self.updateDiaryStackSpacing()
                })
            } else {
                nineGridWrapView.isHidden = true
                nineGridWrapView.alpha = 0
            }
        }
        updateDiaryStackSpacing()
    }

    @objc private func nineGridButtonTapped() {
        onNineGridTapped?(nineGridButton)
    }

    private func makeImageSlots() {
        guard imageSlots.isEmpty else { return }
        for index in 0..<9 {
            let slot = UIImageView()
            slot.translatesAutoresizingMaskIntoConstraints = false
            // 槽底色各保各的：首页 line、个人主页 surface2。
            slot.backgroundColor = cardMode == .feed ? BearyColors.line : BearyColors.surface2
            slot.contentMode = .scaleAspectFill
            slot.clipsToBounds = true
            slot.layer.cornerRadius = BearyCorners.single
            slot.isUserInteractionEnabled = true
            slot.tag = index
            slot.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(imageTapped(_:))))
            slot.isHidden = true
            let liveView = BearyLivePhotoView(contentMode: .aspectFill)
            slot.addSubview(liveView)
            NSLayoutConstraint.activate([
                liveView.topAnchor.constraint(equalTo: slot.topAnchor),
                liveView.bottomAnchor.constraint(equalTo: slot.bottomAnchor),
                liveView.leadingAnchor.constraint(equalTo: slot.leadingAnchor),
                liveView.trailingAnchor.constraint(equalTo: slot.trailingAnchor),
            ])
            imageSlotLiveViews.append(liveView)
            imageSlotLivePresses.append(nil)
            imagesStack.addArrangedSubview(slot)
            let widthConstraint = slot.widthAnchor.constraint(equalToConstant: 280)
            // 隐藏槽位时 UIStackView 的 UISV-hiding 约束需压过槽位宽度：
            // 宽约束降到 999（仍主导宽度、捏合改 constant 不受影响），
            // 高度约束不动。
            widthConstraint.priority = UILayoutPriority(999)
            imageSlotWidthConstraints.append(widthConstraint)
            NSLayoutConstraint.activate([
                widthConstraint,
                slot.heightAnchor.constraint(equalToConstant: BearyImageStrip.height),
            ])
            let retry = bearyFeedRetryButton(target: self, action: #selector(feedRetryTapped(_:)))
            slot.addSubview(retry)
            NSLayoutConstraint.activate([
                retry.centerXAnchor.constraint(equalTo: slot.centerXAnchor),
                retry.centerYAnchor.constraint(equalTo: slot.centerYAnchor),
                retry.widthAnchor.constraint(equalToConstant: 28),
                retry.heightAnchor.constraint(equalToConstant: 28),
            ])
            imageSlotRetryButtons.append(retry)
            imageSlots.append(slot)
        }
        installImageStripPinch()
    }

    init(style: UITableViewCell.CellStyle, reuseIdentifier: String?, mode: BearyDiaryCardMode) {
        self.cardMode = mode
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        self.build()
    }

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        // 仅作兜底（两页 VC 一律走带 mode 的创建，不依赖本初始化）；
        // 默认 feed，与原 BearyFeedCell 的默认行为一致。
        self.cardMode = .feed
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        self.build()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func build() {
        selectionStyle = .none
        backgroundColor = BearyColors.bg
        contentView.backgroundColor = BearyColors.bg
        // @ 行字号各保各的：首页 12 粗体、个人主页 13 常规；文案由 configure 按 mentionedName 写“@名”。
        // 113：底数不动，只加 scaledFont + adjusts（#322/#324 时间线 @ 行同款做法）。
        recipientLabel.font = cardMode == .feed ? BearyDynamicType.scaledFont(for: UIFont.boldSystemFont(ofSize: 12)) : BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 13))
        recipientLabel.adjustsFontForContentSizeCategory = true
        recipientLabel.text = nil
        // 展示审计 G1-19：首页皇冠投影已去掉（原网页 drop-shadow 0 1px 1px 黑 30%，
        // 是卡片上唯一的投影效果、视觉上跳；其余元素一律扁平，皇冠与之对齐）。
        // 引用卡点按分流：首页 gone/locked 不动作、加载失败重试、公开/未公开分流；
        // 个人主页 gone 卡也透传（allowGoneTap），控制器弹提示。
        quoteView.allowGoneTap = (cardMode == .profile)
        quoteView.onTapped = { [weak self] in self?.quoteViewTapped() }
        quoteView.onRetryTapped = { [weak self] in self?.retryQuoteFetch() }
        quoteView.onExpansionChanged = { [weak self] in self?.notifyQuoteExpanded() }
        avatarContainer.addSubview(avatarInitialLabel)
        avatarContainer.addSubview(avatarImageView)
        avatarContainer.addSubview(avatarRetryButton)
        contentView.addSubview(avatarContainer)
        contentView.addSubview(headerStack)
        contentView.addSubview(bodyStack)
        imagesScrollView.addSubview(imagesStack)
        contentView.addSubview(separatorView)
        // 2026-10-31：长按上下文菜单已归并进右上角 ⋯ 菜单（时间线风格），本行不再挂
        // UIContextMenuInteraction；长按不再弹菜单，管理类操作一律走 ⋯。
        // ⋯ 挂 contentView 右上角（对齐标题行），标题行末 titleMoreSpacer 给它留位。
        contentView.addSubview(moreButton)
        titleStack.addArrangedSubview(titleMoreSpacer)
        NSLayoutConstraint.activate([
            moreButton.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            moreButton.centerYAnchor.constraint(equalTo: titleStack.centerYAnchor),
        ])
        makeImageSlots()
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        timeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        titleSpacerLabel.setContentHuggingPriority(UILayoutPriority(1), for: .horizontal)
        titleSpacerLabel.setContentCompressionResistancePriority(UILayoutPriority(1), for: .horizontal)
        crownView.setContentCompressionResistancePriority(.required, for: .horizontal)
        crownWrapView.setContentCompressionResistancePriority(.required, for: .horizontal)
        // 皇冠在等高容器内居中（容器底边钉基线，中心即 cap 中心）。
        crownWrapView.addSubview(crownView)
        // 置顶图钉固定 15×15（两模式同款，不靠 stack 固有尺寸浮动；可隐藏行内
        // 固定尺寸用 999，免与 stack 的零尺寸约束冲突出警告——同 recipientIconView
        // 首页分支口径，此前漏成 required，顶着 feed 下恒藏 pinRow 的压扁）。
        let pinIconWidth = pinIconView.widthAnchor.constraint(equalToConstant: 15)
        pinIconWidth.priority = UILayoutPriority(999)
        let pinIconHeight = pinIconView.heightAnchor.constraint(equalToConstant: 15)
        pinIconHeight.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([pinIconWidth, pinIconHeight])
        NSLayoutConstraint.activate([
            crownView.centerXAnchor.constraint(equalTo: crownWrapView.centerXAnchor),
            crownView.centerYAnchor.constraint(equalTo: crownWrapView.centerYAnchor),
        ])
        // 天气图标在包内居中（15×15 盒固定，图标在盒内居中；盒不再与
        // timeLabel 等高，天气行高由气温标签字号定）。
        weatherWrapLabel.addSubview(weatherImageView)
        NSLayoutConstraint.activate([
            weatherImageView.centerXAnchor.constraint(equalTo: weatherWrapLabel.centerXAnchor),
            weatherImageView.centerYAnchor.constraint(equalTo: weatherWrapLabel.centerYAnchor),
            weatherImageView.widthAnchor.constraint(equalToConstant: 15),
            weatherImageView.heightAnchor.constraint(equalToConstant: 15),
        ])
        weatherWrapLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        let imageHeight = imagesScrollView.heightAnchor.constraint(equalToConstant: 0)
        imageHeightConstraint = imageHeight
        let likeWidth = likeButton.widthAnchor.constraint(equalToConstant: 24)
        likeWidth.isActive = true
        likeButtonWidthConstraint = likeWidth
        // L-03：收藏钮显式宽约束（图标宽起步，有数时按数字重算，见 setBookmarkTitle）。
        let bookmarkWidth = bookmarkButton.widthAnchor.constraint(equalToConstant: 24)
        bookmarkWidth.isActive = true
        bookmarkButtonWidthConstraint = bookmarkWidth
        let emoteHeight = emoteFlowView.heightAnchor.constraint(equalToConstant: 0)
        emoteRowHeightConstraint = emoteHeight
        let headerTop = headerStack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 16)
        headerStackTopConstraint = headerTop
        // 110：头像顶约束显式持有，首卡与头行同值跟移（见 updateDiaryStackSpacing）。
        let avatarTop = avatarContainer.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 16)
        avatarTopConstraint = avatarTop
        // 作者行顶对齐约束：初始不激活，只在两行都藏时启用（见 updateDiaryStackSpacing）。
        // 建在此处：titleStack 与 avatarContainer 此时已同属 contentView 层级。
        authorRowTopConstraint = titleStack.topAnchor.constraint(equalTo: avatarContainer.topAnchor)
        // 展示审计 G4-10：标题顶对齐约束（标题在头行栈内且可见时钉标题顶）与
        // 标题零高约束（标题藏时压 0 高，#1443 同款），初始均不激活。
        titleTopConstraint = entryTitleLabel.topAnchor.constraint(equalTo: avatarContainer.topAnchor)
        titleZeroHeightConstraint = entryTitleLabel.heightAnchor.constraint(equalToConstant: 0)
        // 两行零高约束：初始不激活，只在对应行藏时启用（见 updateDiaryStackSpacing）。
        pinRowZeroHeightConstraint = pinRow.heightAnchor.constraint(equalToConstant: 0)
        recipientRowZeroHeightConstraint = recipientRow.heightAnchor.constraint(equalToConstant: 0)
        var extraConstraints: [NSLayoutConstraint] = []
        if cardMode == .profile {
            // 个人主页口径：点赞高 22、收藏/分享 21×21（原 required 约束）。
            extraConstraints.append(likeButton.heightAnchor.constraint(equalToConstant: 24))
            extraConstraints.append(bookmarkButton.heightAnchor.constraint(equalToConstant: 24))
            extraConstraints.append(shareButton.widthAnchor.constraint(equalToConstant: 24))
            extraConstraints.append(shareButton.heightAnchor.constraint(equalToConstant: 24))
            extraConstraints.append(recipientIconView.widthAnchor.constraint(equalToConstant: 13))
            extraConstraints.append(recipientIconView.heightAnchor.constraint(equalToConstant: 13))
            extraConstraints.append(crownView.widthAnchor.constraint(equalToConstant: 19))
            extraConstraints.append(crownView.heightAnchor.constraint(equalToConstant: 19))
            extraConstraints.append(crownWrapView.widthAnchor.constraint(equalToConstant: 19))
            extraConstraints.append(crownWrapView.heightAnchor.constraint(equalTo: nameLabel.heightAnchor))
            extraConstraints.append(weatherWrapLabel.widthAnchor.constraint(equalToConstant: 15))
            extraConstraints.append(weatherWrapLabel.heightAnchor.constraint(equalToConstant: 15))
        } else {
            // fixall-cell 8-12：首页收藏/分享与个人页同款 21×21 尺寸约束，
            // 原 2pt 内边距依赖删除（内边距 + 无约束曾使图标框随内容浮动）。
            // 标题行内可隐藏子视图的固定尺寸用 999 优先级，避免与 stack 的
            // 零尺寸约束冲突出警告。
            extraConstraints.append(bookmarkButton.heightAnchor.constraint(equalToConstant: 24))
            extraConstraints.append(shareButton.widthAnchor.constraint(equalToConstant: 24))
            extraConstraints.append(shareButton.heightAnchor.constraint(equalToConstant: 24))
            let recipientIconHeight = recipientIconView.heightAnchor.constraint(equalToConstant: 13)
            recipientIconHeight.priority = UILayoutPriority(999)
            let crownWidth = crownView.widthAnchor.constraint(equalToConstant: 19)
            crownWidth.priority = UILayoutPriority(999)
            let crownWrapWidth = crownWrapView.widthAnchor.constraint(equalToConstant: 19)
            crownWrapWidth.priority = UILayoutPriority(999)
            let crownWrapHeight = crownWrapView.heightAnchor.constraint(equalTo: nameLabel.heightAnchor)
            crownWrapHeight.priority = UILayoutPriority(999)
            extraConstraints.append(crownWrapWidth)
            extraConstraints.append(crownWrapHeight)
            let weatherWidth = weatherWrapLabel.widthAnchor.constraint(equalToConstant: 15)
            weatherWidth.priority = UILayoutPriority(999)
            extraConstraints.append(recipientIconView.widthAnchor.constraint(equalToConstant: 13))
            extraConstraints.append(recipientIconHeight)
            extraConstraints.append(crownWidth)
            extraConstraints.append(crownView.heightAnchor.constraint(equalToConstant: 19))
            extraConstraints.append(weatherWidth)
            let weatherWrapHeight = weatherWrapLabel.heightAnchor.constraint(equalToConstant: 15)
            weatherWrapHeight.priority = UILayoutPriority(999)
            extraConstraints.append(weatherWrapHeight)
        }
        // 批 E 位置行图钉：与详情/时间线同款 13×13。之前没钉尺寸，.fill 行里
        // 图钉框（hugging 250）比文案（251）先吸满多余宽度，scaleAspectFit 把
        // 针居中在拉宽的框里，针落列中、地址贴右缘。位置行按篇目隐藏，固定尺寸
        // 用 999 优先级，免与 stack 的零尺寸约束冲突出警告（同 recipientIconView
        // 首页分支口径）。
        let locationIconWidth = locationIconView.widthAnchor.constraint(equalToConstant: 13)
        locationIconWidth.priority = UILayoutPriority(999)
        let locationIconHeight = locationIconView.heightAnchor.constraint(equalToConstant: 13)
        locationIconHeight.priority = UILayoutPriority(999)
        extraConstraints.append(locationIconWidth)
        extraConstraints.append(locationIconHeight)
        // 地址与天气的间隔固定 4 宽（与栈间距合计 12pt）；隐藏时栈自动压零。
        let locationWeatherSpacerWidth = locationWeatherSpacer.widthAnchor.constraint(equalToConstant: 4)
        locationWeatherSpacerWidth.priority = UILayoutPriority(999)
        extraConstraints.append(locationWeatherSpacerWidth)
        if headerStackTrailingConstraint == nil {
            headerStackTrailingConstraint = headerStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16)
        }
        // 正文栈顶（2026-11-05 日记布局统一）：取头像底与头行底较大者 + 间距。
        // 初始间距按无标题 14 取，configure 经 updateDiaryStackSpacing 按标题显隐重定；
        // 两条 required ≥ 定下限，999 的 = 把栈顶拉回头行底 + 间距（头像更高时该条自动断开）。
        let bodyTopFromAvatar = bodyStack.topAnchor.constraint(greaterThanOrEqualTo: avatarContainer.bottomAnchor, constant: 14)
        bodyStackTopFromAvatarConstraint = bodyTopFromAvatar
        let bodyTopFromHeader = bodyStack.topAnchor.constraint(greaterThanOrEqualTo: headerStack.bottomAnchor, constant: 8)
        bodyStackTopFromHeaderConstraint = bodyTopFromHeader
        let bodyTopPin = bodyStack.topAnchor.constraint(equalTo: headerStack.bottomAnchor, constant: 8)
        bodyTopPin.priority = UILayoutPriority(999)
        bodyStackTopPinConstraint = bodyTopPin
        if separatorHeightConstraint == nil {
            separatorHeightConstraint = separatorView.heightAnchor.constraint(equalToConstant: 0.5)
        }
        NSLayoutConstraint.activate([
            avatarTop,
            avatarContainer.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            avatarContainer.widthAnchor.constraint(equalToConstant: 40),
            avatarContainer.heightAnchor.constraint(equalToConstant: 40),
            avatarInitialLabel.centerXAnchor.constraint(equalTo: avatarContainer.centerXAnchor),
            avatarInitialLabel.centerYAnchor.constraint(equalTo: avatarContainer.centerYAnchor),
            avatarImageView.topAnchor.constraint(equalTo: avatarContainer.topAnchor),
            avatarImageView.leadingAnchor.constraint(equalTo: avatarContainer.leadingAnchor),
            avatarImageView.trailingAnchor.constraint(equalTo: avatarContainer.trailingAnchor),
            avatarImageView.bottomAnchor.constraint(equalTo: avatarContainer.bottomAnchor),
            avatarRetryButton.centerXAnchor.constraint(equalTo: avatarContainer.centerXAnchor),
            avatarRetryButton.centerYAnchor.constraint(equalTo: avatarContainer.centerYAnchor),
            avatarRetryButton.widthAnchor.constraint(equalToConstant: 44),
            avatarRetryButton.heightAnchor.constraint(equalToConstant: 44),
            headerTop,
            headerStack.leadingAnchor.constraint(equalTo: avatarContainer.trailingAnchor, constant: 12),
            headerStackTrailingConstraint!,
            // 2026-11-08 正文栈左缘对齐名字列：旧版取 16（与头像同左缘），正文/位置/
            // 操作行全落在头像列下方；改走 headerStack 左缘（头像右 + 12），头像列下方不再有文字。
            // 正文栈内图片、引用、回应行随栈同移，保持一列。
            bodyStack.leadingAnchor.constraint(equalTo: headerStack.leadingAnchor),
            bodyStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            bodyTopFromAvatar,
            bodyTopFromHeader,
            bodyTopPin,
            imageHeight,
            emoteHeight,
            imagesStack.topAnchor.constraint(equalTo: imagesScrollView.contentLayoutGuide.topAnchor),
            imagesStack.bottomAnchor.constraint(equalTo: imagesScrollView.contentLayoutGuide.bottomAnchor),
            imagesStack.leadingAnchor.constraint(equalTo: imagesScrollView.contentLayoutGuide.leadingAnchor),
            imagesStack.trailingAnchor.constraint(equalTo: imagesScrollView.contentLayoutGuide.trailingAnchor),
            imagesStack.heightAnchor.constraint(equalTo: imagesScrollView.frameLayoutGuide.heightAnchor),
            separatorView.topAnchor.constraint(equalTo: bodyStack.bottomAnchor, constant: separatorTopGap),
            separatorView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            separatorView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            separatorHeightConstraint!,
            separatorView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
        ] + extraConstraints)
        // imagesScrollView 的高度只由 imageHeightConstraint 驱动（216 有图 / 0 无图）。
        imageHeight.isActive = true
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // 回应行高随 flow 实测走（两模式）；折叠判定以实测行宽为准，初次
        // configure 时 cell 宽可能尚未落位（用屏宽估算），布局落位后若溢出
        // 结论变了，在此纠正一次（结论稳定后不再变动，不会往复）。
        let emoteHeightChanged = updateEmoteRowHeight()
        // 个人主页：回应行高在初次布局（宽未落位、走估算）与落位后不一致时，
        // 行高会变一次；此前个人主页没有行高重算回调（首页有 onNeedsRowReload），
        // 行高停留在初算值、内容溢出或回缩即表现为滑动抽搐。异步通知一次，
        // 控制器走 begin/end 平滑重算该行（可见行才刷，见控制器接线）。
        if cardMode == .profile, emoteHeightChanged,
           let entryIdValue = cellEntryId,
           let settledHeight = emoteRowHeightConstraint?.constant {
            let key = (entryId: entryIdValue, height: settledHeight)
            if lastEmoteHeightNotified?.entryId != key.entryId || lastEmoteHeightNotified?.height != key.height {
                lastEmoteHeightNotified = key
                DispatchQueue.main.async { [weak self] in
                    guard let self = self, self.cellEntryId == entryIdValue,
                          self.emoteRowHeightConstraint?.constant == settledHeight else { return }
                    self.onNeedsRowReload?()
                }
            }
        }
        guard cardMode == .feed else { return }
        if currentEntry != nil, contentLabel.bounds.width > 0 {
            let overflow = measuredFoldOverflow(contentWidth: contentLabel.bounds.width)
            if overflow != foldOverflow {
                foldOverflow = overflow
                applyFoldVisibility(overflow: overflow)
                updateDiaryStackSpacing()
            }
        }
        // 内联 GIF 覆盖层：label 宽变或文本重建后跟帧刷新（签名未变时内部短路，不重载）。
        refreshGIFOverlays()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // 离屏即停播（cell 复用池离树时动画不空转）；入窗后刷新（可见才播）。
        let visible = window != nil
        bodyGIFOverlay.setVisible(visible)
        titleGIFOverlay.setVisible(visible)
        if visible { refreshGIFOverlays() }
        // 限时倒计时 tick 与 GIF 同步：离窗停、入窗起（存活期限时篇才跑）。
        if visible {
            if let entry = currentEntry, entry.ephemeralUntil != nil, BearyEphemeral.isLive(entry) {
                startLimitedCountdownTimer()
            }
        } else {
            stopLimitedCountdownTimer()
        }
    }

    /// 内联 GIF 覆盖层刷新：正文/标题各配一个，label 宽变或文本重建后
    /// 跟帧刷新；长按回 fullKey（按 rand 在 entry.images 里找回）。
    private func refreshGIFOverlays() {
        let keys = currentEntry?.images ?? []
        bodyGIFOverlay.attach(
            to: contentLabel,
            gifKeys: keys,
            onLongPressGIF: { [weak self] rand in
                guard let self = self,
                      let fullKey = BearyGIF.fullKey(for: rand, in: self.currentEntry?.images ?? []) else { return }
                BearyGIFAddPresenter.presentAddGIF(from: self, fullKey: fullKey)
            }
        )
        titleGIFOverlay.attach(
            to: entryTitleLabel,
            gifKeys: keys,
            onLongPressGIF: { [weak self] rand in
                guard let self = self,
                      let fullKey = BearyGIF.fullKey(for: rand, in: self.currentEntry?.images ?? []) else { return }
                BearyGIFAddPresenter.presentAddGIF(from: self, fullKey: fullKey)
            }
        )
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        // 限时气泡描边／底色由 BearyLimitedBubbleView 自身在 trait 变化时重刷。
        // 首页模式：心情与公开行边框需重刷（chip 边框已由 BearyEmoteChipView
        // 自带 trait 重刷，此处不再调 renderEmotes——两套并存已摘掉一套）。
        // 主题切换时正文内联心情附件需换深浅变体，故两模式
        // 都重建正文（仅换附件变体，折叠态与行数不动）。
        if previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle, let e = currentEntry {
            contentLabel.attributedText = attributedBody(e.content ?? "", fontSize: currentBodyFontSize)
        }
        // 审计第 27 项：内容字号档变化时立即重建可见卡片富文本——
        // attributed 字号不随 adjustsFont 自动跟随，旧口径要等下次 configure
        // 才重解，字号切换当下卡片停留在旧字号。纯文本 label 靠 adjustsFont
        // 自动跟随，不在此重设。previous 为 nil 时不是一次变化（首现），不触发。
        if previousTraitCollection != nil,
           previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory,
           let e = currentEntry {
            updateEntryTitle(e.title)
            if cardMode == .feed {
                updateContentAndFold()
            } else {
                contentLabel.attributedText = attributedBody(e.content ?? "", fontSize: currentBodyFontSize)
                if foldApplies {
                    setFoldDisplay(expanded: isExpanded, animated: false)
                } else {
                    contentLabel.numberOfLines = 0
                }
            }
            // 行高：只刷本可见行（控制器 begin/end 平滑重算），不 reloadData、
            // 不滚动——阅读位置不动。异步发，避免在 trait 传播中途改表；
            // 复用或又变档时凭 entryId + 档位复核，过期通知丢弃。
            let entryIdValue = cellEntryId
            let categoryValue = traitCollection.preferredContentSizeCategory
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.cellEntryId == entryIdValue, self.currentEntry != nil,
                      self.traitCollection.preferredContentSizeCategory == categoryValue else { return }
                self.onNeedsRowReload?()
            }
        }
        // 主题/字号档变化后正文/标题已重建，GIF 覆盖层跟帧刷新（签名未变时短路）。
        refreshGIFOverlays()
        guard cardMode == .feed else { return }
        if currentEntry == nil { return }
        if previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle {
            refreshMoreRow()
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        resetImageStripPinch()
        // iCity 举报退场动画只动 contentView（alpha/transform），复用时复位，防残留到下一行。
        contentView.alpha = 1
        contentView.transform = .identity
        // 审计动效组：错峰入场动的是 cell 本体（alpha/transform），复用时须同步
        // 复位本体并清掉在途（含延迟未起播）动画，防残留到下一行。
        layer.removeAllAnimations()
        alpha = 1
        transform = .identity
        profileFirstRow = false
        suppressBottomSeparator = false
        profileShowsVisibilityIcon = false
        separatorHeightConstraint?.constant = 0.5
        avatarTopConstraint?.constant = 14
        // 限时态复位：气泡／倒计时／pill 藏起、定时器停、正文移回正文栈，防残留到下一行。
        stopLimitedCountdownTimer()
        moveTextOutOfLimitedBubble()
        limitedBubbleView.isHidden = true
        limitedBubbleWrapView.isHidden = true
        limitedCountdownLabel.isHidden = true
        limitedCountdownLabel.text = nil
        limitedCountdownIconView.isHidden = true
        limitedPillView.isHidden = true
        limitedCountdownState = nil
        // 可见性图标复位，防上一行非公开标串位到下一行。
        visibilityIconView.isHidden = true
        // 置顶标识行复位，防上一行置顶串位到下一行。
        pinRow.isHidden = true
        // 批 E：位置行复位，防上一行位置串位到下一行。
        locationStack.isHidden = true
        locationLabel.text = nil
        // 标签完整版（2026-11-18）：标签行复位，防上一行标签串位到下一行。
        tagsScrollView.isHidden = true
        tagsScrollViewHeightConstraint.isActive = false
        for view in tagsStack.arrangedSubviews {
            tagsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        onTagTapped = nil
        separatorView.isHidden = false
        // 皇冠动效复用时停播，防串位到下一行。
        crownView.stop()
        // 视频复用时停播并清封面，防串位到下一行。
        videoPlayerView.clear()
        onImageTapped = nil
        onQuoteSelected = nil
        onInteractionChanged = nil
        onEmoteChanged = nil
        onEmoteAddRequested = nil
        onRequireLogin = nil
        onActionFailed = nil
        onShareRequested = nil
        onPublishTapped = nil
        onMoreRequested = nil
        onReportRequested = nil
        onAuthorTapped = nil
        onNeedsRowReload = nil
        onNeedsFoldAnimation = nil
        onNeedsEmoteRowAnimation = nil
        // fixall-cell 6-12：复用时清点赞残留态——爆点微粒层与填充淡入
        // （0.55s 动画窗口内复用曾使微粒串位到新篇按钮上）。
        BearyIconMotion.clearLikeBurst(on: likeButton)
        BearyIconMotion.clearFillFade(on: likeButton)
        BearyBurstParticles.clear(from: likeButton)
        BearyBurstParticles.clear(from: bookmarkButton)
        onContextMenuEdit = nil
        onContextMenuDelete = nil
        onLike = nil
        onBookmark = nil
        onShare = nil
        onEmoteTap = nil
        onEmoteAdd = nil
        onEmoteAddNotPublic = nil
        onQuoteTap = nil
        onFoldToggle = nil
        onTapImages = nil
        onNineGridTapped = nil
        nineGridHideToken += 1
        nineGridWrapView.isHidden = true
        nineGridWrapView.alpha = 0
        currentEntry = nil
        cellEntryId = nil
        currentImageKeys = []
        // 内联 GIF 覆盖层复用时清理（动画停播、图层摘掉，防串位到下一行）。
        bodyGIFOverlay.clear()
        titleGIFOverlay.clear()
        isExpanded = false
        likeState.reset(to: BearyLikeState(liked: false, count: 0))
        bookmarkState.reset(to: BearyBookmarkState(bookmarked: false, count: 0))
        likePressPreviewActive = false
        foldOverflow = nil
        foldApplies = false
        cellLikedByMe = false
        cellLikeCount = 0
        cellBookmarkedByMe = false
        cellEmoteSignature = ""
        cellEmoteSignatureValid = false
        profileDisabled = false
        // 80 包 A4：错峰改 cell.alpha/transform，对称复位。
        alpha = 1
        transform = .identity
        // 80 包 B4-1：池 chip 离树时先停其播放器，复用分支按 key 决定重播或重建。
        // 圆角长方形根治：chip-out 会把摘下 chip 缩到 0.5 后留池，复用时若不复位
        // transform，flow 按帧设 frame 会使 bounds 翻倍、固定 16 圆角显示成 8、
        // 内容缩半——截图第三只 chip 即此状；此处与 renderEmotes 复用处双重复位。
        for chip in emoteChipPoolByKey.values {
            chip.stopPlayer()
            chip.transform = .identity
            chip.alpha = 1
        }
        currentEmoteList = []
        chipKeys = []
        emoteSubmitter.reset(baseline: [])
        emoteStagedRemovals.removeAll()
        emoteDeferredFailure = nil
        emotePickLocked = false
        emotePickLockedKey = nil
        quoteTapId = nil
        quoteTapGoneOrLocked = false
        quoteTapLoadFailed = false
        quoteAwaitingId = nil
        for sub in emoteFlowView.subviews {
            sub.removeFromSuperview()
        }
        emoteRowHeightConstraint?.constant = 0
        likeButton.setTitle(nil, for: .normal)
        moreButton.isHidden = true
        titleMoreSpacer.isHidden = true
        headerStackTrailingConstraint?.constant = -16
        // 游客详情复位：提示条默认藏、操作行与回应行默认显，防游客展开态
        // 串位到复用的下一张卡；下一次 configure 的游客分支会重新定显隐。
        guestLoginPromptButton.isHidden = true
        actionStack.isHidden = false
        emoteFlowView.isHidden = false
        likeButtonWidthConstraint?.constant = 24
        bookmarkButtonWidthConstraint?.constant = 24
        likeButton.isEnabled = true
        bookmarkButton.isEnabled = true
        likeButton.imageView?.transform = .identity
        bookmarkButton.imageView?.transform = .identity
        avatarImageView.bearySetImage(url: nil, placeholder: nil)
        avatarInitialLabel.text = nil
        avatarRetryButton.isHidden = true
        avatarRetryButton.retryURL = nil
        recipientRow.isHidden = true
        recipientLabel.text = nil
        // 94 包：槽位复用——只取消在途加载并隐藏，不摘不销毁；重试钮同步隐藏。
        for (slotIndex, slot) in imageSlots.enumerated() {
            slot.bearySetImage(url: nil)
            slot.isHidden = true
            if slotIndex < imageSlotRetryButtons.count {
                imageSlotRetryButtons[slotIndex].isHidden = true
                imageSlotRetryButtons[slotIndex].retryURL = nil
            }
            // 实况覆盖层同步清掉（在途加载凭 token 丢弃，复用不串位到下一行）。
            if slotIndex < imageSlotLiveViews.count {
                imageSlotLiveViews[slotIndex].clear()
            }
            if slotIndex < imageSlotLivePresses.count, let press = imageSlotLivePresses[slotIndex] {
                slot.removeGestureRecognizer(press)
                imageSlotLivePresses[slotIndex] = nil
            }
        }
        imagesScrollView.isHidden = true
        imageHeightConstraint?.constant = 0
        nameLabel.text = nil
        timeLabel.text = nil
        entryTitleLabel.text = nil
        entryTitleLabel.isHidden = true
        contentLabel.attributedText = nil
        contentLabel.text = nil
        foldButton.isHidden = true
        quoteView.clear()
        quoteView.isHidden = true
        setCrownHidden(true)
        stopWeatherLottie()
        weatherImageView.image = nil
        weatherImageView.isHidden = true
        weatherWrapLabel.isHidden = true
        weatherNameLabel.text = nil
        weatherNameLabel.isHidden = true
        weatherTempLabel.text = nil
        weatherTempLabel.isHidden = true
        locationWeatherSpacer.isHidden = true
    }

    // MARK: - 文案与样式 helpers

    /// F3：日记时间回落（2026-11-25 Li 定）：“/”绝对日期（同年只写月日、
    /// 跨年带年，月日顺序跟地区走），不带时分；时区默认设备时区（日记时区由 #2094 接线）。
    /// 共用绝对时间回落（diaryTimeString 无效 ms 时的兜底）。
    static func feedTimeString(ms: Int, timeZone: TimeZone? = nil) -> String {
        let date = Date(millisecondsSince1970: ms)
        return BearyLocalizedDate.slashDateString(from: date, timeZone: timeZone)
    }

    /// F2：正文 16pt（首页）、行距 lineHeight×0.6（段落样式实现，非默认行高；行 pitch 与 1.6 倍同值）。
    /// 正文仅表情放大（2026-11-18 Li 定）：1–3 个纯表情时字号 ×2，
    /// 显示与量算（折叠判断、行高估算）都走 currentBodyFontSize，行间距（lineHeight×0.6）跟字号走。
    private func attributedBody(_ text: String, fontSize: CGFloat) -> NSAttributedString {
        // C8 + R8 卡片内部分：正文字号一律走 scaledFont（两模式统一
        // diaryBodyFont 16，默认档点数不变）；contentLabel 侧
        // 已置 adjustsFontForContentSizeCategory，但富文本字号不随它自动重解，
        // 由 trait handler 在字号档变化时重建（审计第 27 项；离屏卡下次
        // configure 同样按新档重解）；装饰性小字不动。
        let bodyFont = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: fontSize))
        let paragraph = NSMutableParagraphStyle()
        // lineSpacing 代替 lineHeightMultiple：行 pitch 与 1.6 倍同值
        // （16pt 行高 19.2pt＋11.5pt 行距＝30.7pt），但只加行间距离、
        // 不垫首行顶——倍数会把首行字形顶下去约 15pt，是作者行到正文
        // 空一截的根因；纯表情 ×2 时 bodyFont 已含放大，行距跟着走。
        paragraph.lineSpacing = bodyFont.lineHeight * 0.6
        // P3-3：富文本段落样式会覆盖 label 的 lineBreakMode，此处同步按字符断行（字号行高不动）。
        paragraph.lineBreakMode = .byCharWrapping
        // 2026-12-05 三套审查 L-02：标点避头尾——段落样式会覆盖 label 的
        // lineBreakStrategy，此处同步置 .pushOut（label 侧同改，见 contentLabel）。
        paragraph.lineBreakStrategy = .pushOut
        // 内联心情：正文里的记号转回熊脸附件（与编辑器同一中间层），
        // 附件字号跟随正文字号。
        // 内联 GIF 同款：记号按 entry.images 解析，动画走覆盖层播（见 refreshGIFOverlays）。
        return BearyText.inlineAttributedText(from: text, font: bodyFont, color: BearyColors.ink, paragraphStyle: paragraph, dark: traitCollection.userInterfaceStyle == .dark, gifImageKeys: currentEntry?.images)
    }


    /// R4 App：日记标题渲染（两路 configure 共用，模型 Entry.title 由 A4-App
    /// 已透传，本处只做渲染、不加模型字段）。空白/缺失标题时 text 清空且
    /// isHidden，stack 不留空行、不预留高度；卡片高度随内容。
    private func updateEntryTitle(_ rawTitle: String?) {
        let trimmed = rawTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            entryTitleLabel.attributedText = nil
            entryTitleLabel.isHidden = true
        } else {
            // 标题里的记号同样转回熊脸附件（卡片标题 16.5 粗体）；GIF 同款按
            // entry.images 解析，动画走覆盖层播（见 refreshGIFOverlays）。
            entryTitleLabel.attributedText = BearyText.inlineAttributedText(from: trimmed, font: BearyDynamicType.cardTitleFont(), color: BearyColors.ink, paragraphStyle: nil, dark: traitCollection.userInterfaceStyle == .dark, gifImageKeys: currentEntry?.images)
            entryTitleLabel.isHidden = false
        }
    }

    /// R9 A 卡片部分：只补无障碍标签，不改视觉与热区。点赞含状态与计数
    /// （“点赞，12”/“已点赞，12”）；零赞时只读“点赞”，与详情口径一致
    /// （详情零赞不显示数字、读屏名就是“点赞”，旧口径卡片读“点赞，0”）；
    /// 收藏含状态（“收藏”/“已收藏”）；分享为功能标签“分享”。来源按模式取：feed 走
    /// currentEntry，profile 走 cellLikedByMe/cellLikeCount/cellBookmarkedByMe；
    /// profile 就地同步时 applyLike 与 applyProfileBookmark 先后各调一次，
    /// 末次调用时三项均为最新值。三行标签现走共享 BearyActionAccessibility.labels，口径只定一处。
    private func refreshActionAccessibility() {
        let liked: Bool
        let likeCount: Int
        let bookmarked: Bool
        if cardMode == .profile {
            liked = cellLikedByMe
            likeCount = cellLikeCount
            bookmarked = cellBookmarkedByMe
        } else {
            liked = currentEntry?.likedByMe ?? false
            likeCount = currentEntry?.likeCount ?? 0
            bookmarked = currentEntry?.bookmarkedByMe ?? false
        }
        let labels = BearyActionAccessibility.labels(liked: liked, likeCount: likeCount, bookmarked: bookmarked)
        likeButton.accessibilityLabel = labels.like
        bookmarkButton.accessibilityLabel = labels.bookmark
        shareButton.accessibilityLabel = labels.share
    }

    /// 空名回退一律为“beary 用户”（不再以 Li 的 handle "teddy" 充当他人名，避免错归属）。
    private func displayAuthorName(_ rawName: String?) -> String {
        // 32 注销口径：后端 author_name 下发“已注销用户”，卡片与引用卡统一显“用户已注销”。
        if rawName == "已注销用户" {
            return "用户已注销"
        }
        if let rawName = rawName, !rawName.isEmpty {
            return rawName
        }
        return NSLocalizedString("emote.posters.fallback_display_name", comment: "")
    }

    /// 图到后按实测尺寸纠槽宽（见 bearyStripWidth 注释：imgDims 恒 nil，
    /// 初宽恒 280，竖图会被 aspectFill 裁掉近半）。只改宽约束 constant，
    /// 高 216 与行高一字不动，不触发行高重算、不跳动；差值 ≤0.5pt 不动，
    /// 小图／原图两次回调收敛在同一值。复用守卫：槽位须仍属本 key，
    /// 换篇／换图后的迟到回调直接丢弃。
    private func applyStripWidthCorrection(imageIndex: Int, imageKey: String, image: UIImage) {
        guard imageIndex >= 0, imageIndex < currentImageKeys.count,
              currentImageKeys[imageIndex] == imageKey,
              imageIndex < imageSlotWidthConstraints.count else { return }
        let target = bearyStripWidth(forImageSize: image.size, height: BearyImageStrip.height)
        let constraint = imageSlotWidthConstraints[imageIndex]
        guard abs(target - constraint.constant) > 0.5 else { return }
        constraint.constant = target
    }

    /// fixall-cell 2-2：两模式共用一张对照表。收敛前差异逐项核查结果：
    /// - 写给行后：feed 3 / profile 4，无网页口径引文 → 统一为 4。
    /// - 正文后：feed 为折叠显 6 / 隐 14，profile 恒 6；但 profile 折叠隐藏时
    ///   实际落点是基底 spacing 14，与 feed 隐 14 一致 → 统一为折叠显 6 / 隐 14。
    /// - 折叠后：feed 显式 14，profile 落点基底 14 → 统一显式 14。
    /// - 引用/图片/操作行后：两模式实际均为 12 → 统一显式 12。
    /// - 顶距：feed 16（写给行可见 17）/ profile 16（2026-11-05 ChatGPT 间距
    ///   跟进统一；个人页首卡 30 是例外，保留为唯一模式差异）。
    private func updateDiaryStackSpacing() {
        // 作者行顶部统一 16（2026-11-05 ChatGPT 间距跟进）：@ 行显隐的 1pt
        // 差值保留（16／17），只改基线不改相对行为；个人页首卡 30 与置顶 +25
        // 是例外，一字不动。
        // 名字行偏下（129 真机实测：名字比头像顶低约 10pt，时间约 11pt，
        // 天气图标同行跟走——整行 titleStack 被往下顶）：#1145 的字体行高
        // 算顶距没修动；#1288 的钉中心也没修住——20pt 的行钉在 40pt 头像
        // 中心上，用户名顶仍比头像顶低 (40−20)/2 ≈ 10pt，居中从来不是顶对齐。
        // #1443 改钉顶部：两行都藏时作者行顶 == 头像顶，但 132 真机实测详情仍低
        // 约 16pt——钉顶约束钉的是栈内子视图，栈内它上方的隐藏行仍占约 12pt 高，
        // 栈内链把作者行往下顶，外部钉顶约束被栈内部约束顶掉。本次三处一致钉死：
        // 两行都藏时头行顶约束保持激活（16／首卡 30，不再停用）＋ 两行 required
        // 零高压零 ＋ 作者行钉顶保留；有行在作者行之上时恢复顶约束、保持顶对齐不动。
        // 展示审计 G4-10：标题移到作者行上方后，头像顶对齐改钉“最上方文本行”——
        // 标题在头行栈内且可见时钉标题顶，否则钉作者行顶（原行为）；有行在作者行
        // 之上（置顶／@ 行显）时两钉顶约束均停用、头像改走 pinOffset 下移（原行为）。
        // 标题藏时零高压 0（#1443 同款），标题在气泡内时不归头行栈管。
        let titleInHeader = !entryTitleLabel.isHidden && !limitedBubbleActive
        if pinRow.isHidden && recipientRow.isHidden {
            headerStackTopConstraint?.isActive = true
            headerStackTopConstraint?.constant = cardMode == .feed ? 16 : (profileFirstRow ? 30 : 16)
            titleTopConstraint?.isActive = titleInHeader
            authorRowTopConstraint?.isActive = !titleInHeader
        } else {
            titleTopConstraint?.isActive = false
            authorRowTopConstraint?.isActive = false
            headerStackTopConstraint?.isActive = true
            headerStackTopConstraint?.constant = cardMode == .feed ? (recipientRow.isHidden ? 16 : 17) : (profileFirstRow ? 30 : 16)
        }
        pinRowZeroHeightConstraint?.isActive = pinRow.isHidden
        recipientRowZeroHeightConstraint?.isActive = recipientRow.isHidden
        titleZeroHeightConstraint?.isActive = entryTitleLabel.isHidden
        // 110：头像顶与头行顶同值（个人页首卡 30、其余 16；首页恒 16）——
        // 有行在作者行之上时头像顶与作者行顶对齐；两行都藏时作者行改为与
        // 头像顶对齐（见上），头像顶不动。
        // 置顶时头像同步下移置顶行高（15）＋行间距（10）＝ 25，使头像仍与作者行对齐、
        // 置顶行落在卡片最上方（预览口径：标识在作者行之上）；未置顶时一字不动。
        let pinOffset: CGFloat = pinRow.isHidden ? 0 : 25
        avatarTopConstraint?.constant = (cardMode == .feed ? 16 : (profileFirstRow ? 30 : 16)) + pinOffset
        headerStack.setCustomSpacing(pinRow.isHidden ? 0 : 10, after: pinRow)
        headerStack.setCustomSpacing(recipientRow.isHidden ? 0 : 4, after: recipientRow)
        // 展示审计 G4-10：标题→作者行 6（标题在头行栈内时才设，气泡态下标题
        // 不在头行栈内；标题藏时置 0）。
        if entryTitleLabel.superview == headerStack {
            headerStack.setCustomSpacing(titleInHeader ? 6 : 0, after: entryTitleLabel)
        }
        // 正文紧贴用户名下方：头行→正文栈间距取规范标题→正文档 6（原 16 有标题／
        // 14 无标题，见规范 §3；该槽位改动须走规范同步）。限时卡取 12（预览口径，
        // 气泡与头行留足空隙；尖尖已去掉，不再按尖尖算）。
        // 头像底约束停用——#1184 后正文栈左缘在名字列（头像右 +12）、头像列下方
        // 无文字，头像底不再是正文顶的下限；正文顶即头行底 + 间距。
        let headerBodyGap: CGFloat = limitedBubbleActive ? 12 : 6
        bodyStackTopFromAvatarConstraint?.isActive = false
        bodyStackTopFromHeaderConstraint?.constant = headerBodyGap
        bodyStackTopPinConstraint?.constant = headerBodyGap
        // 展示审计 G4-10：标题已移出正文栈（标题→作者行 6 走头行栈，见上）；
        // 限时态下标题／正文在气泡内栈里，该间距走气泡内栈（固定 6），正文栈只认气泡后间距。
        // 正文→下行 14（折叠隐藏时）／6（折叠钮显时，正文→展开全文仍为 6），不动。
        if limitedBubbleActive {
            bodyStack.setCustomSpacing(foldButton.isHidden ? 14 : 6, after: limitedBubbleWrapView)
        } else {
            bodyStack.setCustomSpacing(foldButton.isHidden ? 14 : 6, after: contentLabel)
        }
        bodyStack.setCustomSpacing(14, after: foldButton)
        // 视频→图片条 12（与图片条→定位行同款；视频隐藏时 stack 自动忽略该间距，不留空隙）。
        bodyStack.setCustomSpacing(12, after: videoPlayerView)
        // 图片→定位 12（ChatGPT 间距跟进）：图片条与定位行中间隔着引用卡，
        // 两段相邻间距（图片→引用、引用→定位）各取 12（天气已并进定位行）；
        // 九宫格按钮在图片条与引用卡之间时，图片条→按钮、按钮→引用卡各取 12。
        bodyStack.setCustomSpacing(12, after: imagesScrollView)
        bodyStack.setCustomSpacing(12, after: nineGridWrapView)
        bodyStack.setCustomSpacing(12, after: quoteView)
        // 批 E：位置行→标签行 12；标签行→操作行 14（标签完整版 2026-11-18）；
        // 任一行隐藏时 stack 自动忽略该间距，不留空隙。
        bodyStack.setCustomSpacing(12, after: locationStack)
        bodyStack.setCustomSpacing(14, after: tagsScrollView)
        // 操作行→回应行 12（ChatGPT 间距跟进，#904 为 10）。
        bodyStack.setCustomSpacing(12, after: actionStack)
    }

    /// 正文列内容宽：左右各 16，共 32（2026-11-05 日记布局统一后标题/正文/
    /// 回应行一律全宽；旧右列宽屏宽 −84 已作废）。
    private func bodyColumnWidthEstimate() -> CGFloat {
        let cellWidth = bounds.width > 0 ? bounds.width : bearyFallbackWidth(for: self)
        return max(0, cellWidth - 32)
    }

    /// 批 E 卡片位置行刷新：文案与脱敏全走 BearyLocationDisplay.display（展示层实时判定，
    /// 不读服务端截断值）；公开翻私密/删除/恢复时调用方重 configure 即同步，无需本行另存状态。
    /// 口径（2026-11-10 Li 定）：公开篇作者本人也只看区级，不再附提示行；
    /// 非公开篇作者本人看精确名；他人只到区级、无区级不显示。
    /// display 返回 nil 时整组隐藏（无位置、他人视角无区级、公开篇无区级），不留空行。
    private func refreshLocationRow(entry: Entry) {
        guard BearyBottomRow.refreshLocationRow(entry: entry, locationLabel: locationLabel, updateVisibility: { self.updateBottomRowVisibility() }) else { return }
        // 2026-11-14 存经纬度：有坐标时按当前语言重取地名；失败／无坐标时保留原存文本行。
        // 复用守卫以 cellEntryId 为准（configure 已先赋值；复用后旧回调凭 id 不符丢弃）。
        let entryId = entry.id
        BearyLocationDisplayNames.displayLine(for: entry) { [weak self] resolved in
            guard let self = self, let resolved = resolved, self.cellEntryId == entryId else { return }
            BearyBottomRow.applyResolvedLine(resolved, locationLabel: self.locationLabel, locationLineRow: self.locationLineRow, updateVisibility: { self.updateBottomRowVisibility() })
        }
    }

    /// 标签完整版（2026-11-18）：标签 chips 行刷新。无标签（nil 或空组）时
    /// 整行隐藏、不占位；有标签时每枚 chip 显示“#标签”，点按走 onTagTapped。
    /// chip 是普通 UIButton（28 高、圆角 14、surface2 底），不是 Hit44 钮——
    /// 行高 28 是卡片内联 chip 的尺寸，不是独立操作按钮。
    private func refreshTagsRow(entry: Entry) {
        for view in tagsStack.arrangedSubviews {
            tagsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        guard let tags = entry.tags, !tags.isEmpty else {
            tagsScrollView.isHidden = true
            tagsScrollViewHeightConstraint.isActive = false
            return
        }
        for tag in tags {
            let chip = BearyTagChip.make(
                tag: tag,
                cornerRadius: 14, // beary-lint: allow
                contentInsets: UIEdgeInsets(top: 0, left: 10, bottom: 0, right: 10), // beary-lint: allow
                target: self,
                action: #selector(tagChipTapped(_:))
            )
            chip.heightAnchor.constraint(equalToConstant: 28).isActive = true
            chip.accessibilityLabel = "标签 \(tag)"
            tagsStack.addArrangedSubview(chip)
        }
        tagsScrollView.isHidden = false
        tagsScrollViewHeightConstraint.isActive = true
    }

    @objc private func tagChipTapped(_ sender: UIButton) {
        guard let title = sender.title(for: .normal) else { return }
        let tag = title.hasPrefix("#") ? String(title.dropFirst()) : title
        onTagTapped?(tag)
    }

    /// 底行（地址＋天气）显隐：地址与天气任一有内容即显，全无即整行隐藏、
    /// 不占位；无地址时地址组与间隔同藏，天气顶到左边缘。
    private func updateBottomRowVisibility() {
        BearyBottomRow.updateVisibility(locationLabel: locationLabel, locationIconView: locationIconView, weatherSpacer: locationWeatherSpacer, locationStack: locationStack, weatherWrapLabel: weatherWrapLabel, weatherNameLabel: weatherNameLabel, weatherTempLabel: weatherTempLabel)
    }

    /// 置顶标识行刷新：只认 entry.isPinned（显式 1）；隐藏后 stack 自动压为 0，不留空行。
    /// 2026-11-03 Li 再纠正：置顶标识仅限个人页，广场整行隐藏（pinOffset 随 pinRow.isHidden 自动归零）。
    /// 计数与内容同时渲染：本行只随 configure 走，不单独播动效。
    private func refreshPinRow(entry: Entry) {
        pinRow.isHidden = cardMode == .feed || !entry.isPinned
    }

    /// E3：天气 key → Lottie 资源 key（编辑器选择器同款映射，唯 night 对应 moon）。
    private static func weatherLottieKey(for weatherKey: String) -> String {
        weatherKey == "night" ? "moon" : weatherKey
    }

    /// E3：gotoEntry 落点行天气标播 Lottie。仅落点控制器在定位落定后调用；
    /// 其他行从不调用，天气标保持底层 wx 静态图。覆盖层贴在 weatherImageView
    /// 上（编辑器选择器同款 BearyEmoteView + LottieWeather 资源；深浅切换与
    /// 减动效静态帧均由播放器内部口径处理，解析中/失败时回退 wx 静态图）。
    /// 已有同 key 覆盖层时只重播，不重建，避免落点重复调用时从头闪一下。
    func playWeatherLottie() {
        BearyWeatherLottie.play(weatherKey: currentEntry?.weather, iconView: weatherImageView, overlay: &weatherEmoteView)
    }

    /// E3：停播落点天气 Lottie 并摘掉覆盖层，底层 wx 静态图即恢复。
    /// 复用、重配、滑出可视区（播放器离窗自停 + 复用/重配摘层）与新落点
    /// 盖掉旧落点时均走此路，不留错播与空转。
    func stopWeatherLottie() {
        BearyWeatherLottie.stop(overlay: &weatherEmoteView)
    }

    @objc private func authorTapped() {
        onAuthorTapped?()
    }

    // MARK: - configure（首页模式）

    func configure(with entry: Entry) {
        stopWeatherLottie()
        // 换篇时回应提交器硬复位（旧篇在途回包凭代次丢弃）；同篇重配时只在
        // 空闲时同步确认态，在途意图不动。
        let previousEntryId = cellEntryId
        currentEntry = entry
        cellEntryId = entry.id
        if previousEntryId != entry.id {
            emoteSubmitter.reset(baseline: entry.emotes ?? [])
            emoteStagedRemovals.removeAll()
            emoteDeferredFailure = nil
        } else {
            emoteSubmitter.sync(baseline: entry.emotes ?? [])
        }
        // 快连点确认态初值：configure 的 entry 来自服务端数据，即确认态。
        likeState.adopt(BearyLikeState(liked: entry.likedByMe ?? false, count: entry.likeCount ?? 0))
        bookmarkState.adopt(BearyBookmarkState(bookmarked: entry.bookmarkedByMe ?? false, count: entry.bookmarkCount ?? 0))
        if let entryIdValue = entry.id {
            isExpanded = BearyDiaryCardCell.expandedEntryIds.contains(entryIdValue)
        } else {
            isExpanded = false
        }

        // F4：头像。无 URL 时 imageView 为空、背后首字母圆透出；有 URL 时照片盖住首字母。
        // 失败时 avatarRetryButton 亮重试图标（无 URL 不算失败，不亮）。
        let authorNameValue = displayAuthorName(entry.authorName)
        avatarInitialLabel.text = String(authorNameValue.prefix(1)).uppercased()
        if !authorTapInstalled {
            authorTapInstalled = true
            avatarImageView.isUserInteractionEnabled = true
            nameLabel.isUserInteractionEnabled = true
            avatarImageView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(authorTapped)))
            nameLabel.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(authorTapped)))
        }
        bearyFeedLoadImage(into: avatarImageView, url: BearyImageURLs.avatarURL(entry.authorAvatar), retryButton: avatarRetryButton, downsampleToWidth: 40 * UIScreen.main.scale)

        // iCity @ 标签：有 mentionedName 即显“@名”（替代旧“写给 X”文案），无则隐藏。
        if let mentioned = entry.mentionedName, !mentioned.isEmpty {
            recipientRow.isHidden = false
            // 32 注销口径：被 @ 者已注销时显“@用户已注销”，不用后端原名。
            recipientLabel.text = "@" + (bearyDeletedAuthorDisplayName(mentioned) ?? mentioned)
        } else {
            recipientRow.isHidden = true
            recipientLabel.text = nil
        }

        // F2/F13：名 16.5 粗体。Plus 皇冠按网页复刻：authorPlus==1 时显示。
        // 无残留空位：crownView 是 titleStack 的 arrangedSubview，隐藏后 stack 自动
        // 将其尺寸压为 0，间距只算在可见项之间；19pt 宽约束是 999 优先级，不与压零冲突。
        nameLabel.text = authorNameValue
        setCrownHidden(BearyPlusGate.hidePlusForLaunch || (entry.authorPlus ?? 0) != 1 || !crownView.hasCrown)

        // F3：日记时间（2026-11-25 Li 定）：7 天内相对、7 天外“/”绝对日期，不带时分；
        // 见 BearyVisibilityText.diaryTimeString。广场卡有效公开且有 publishedAt 时
        // 按发布时间，其余按创建时间。
        // 日记时区（2026-11-21 v20 §二）：7 天外绝对回落按篇时区显示。
        if BearyEphemeral.isEffectivelyPublic(entry), let relative = BearyVisibilityText.diaryTimeString(publishedAtMs: entry.publishedAt, timeZone: entry.diaryTimeZone) {
            timeLabel.text = relative
        } else {
            timeLabel.text = BearyVisibilityText.diaryTimeString(publishedAtMs: entry.createdAt, timeZone: entry.diaryTimeZone) ?? BearyDiaryCardCell.feedTimeString(ms: entry.createdAt ?? 0, timeZone: entry.diaryTimeZone)
        }

        // F10：天气图标 15px（icon_wx_<weatherKey>，取不到图时隐藏、不留空）。
        if let weatherKey = entry.weather, !weatherKey.isEmpty {
            if let weatherImage = BearyFeedIconCache.image(named: "icon_wx_" + BearyText.weatherStaticKey(for: weatherKey), pointSize: 15) {
                weatherImageView.image = weatherImage
                weatherImageView.isHidden = false
                weatherWrapLabel.isHidden = false
            } else {
                weatherImageView.image = nil
                weatherImageView.isHidden = true
                weatherWrapLabel.isHidden = true
            }
        } else {
            weatherImageView.image = nil
            weatherImageView.isHidden = true
            weatherWrapLabel.isHidden = true
        }
        // 中文天气名（BearyText.weatherNames）：有映射才显，无 key 或查不到
        // 映射时隐藏、不留空位。
        if let weatherKey = entry.weather, !weatherKey.isEmpty, let weatherName = BearyText.weatherNames[weatherKey] {
            weatherNameLabel.text = weatherName
            weatherNameLabel.isHidden = false
        } else {
            weatherNameLabel.text = nil
            weatherNameLabel.isHidden = true
        }
        // 天气图标改动态 Lottie（落点行 playWeatherLottie 同款；无天气时其内守卫停播）。
        playWeatherLottie()
        // 气温跟天气图标走同一处：有值显“18°”，无值隐藏、不留空位。
        if let temp = entry.temperatureC, entry.weather != nil, !entry.weather!.isEmpty {
            weatherTempLabel.text = "\(temp)°"
            weatherTempLabel.isHidden = false
        } else {
            weatherTempLabel.text = nil
            weatherTempLabel.isHidden = true
        }
        // 底行显隐跟图标／中文名／气温走：三者全无时整行隐藏、不占位
        // （地址行随后 refreshLocationRow 再结算一次）。
        updateBottomRowVisibility()

        // 置顶标识行（卡片最上方；两模式同款）。
        refreshPinRow(entry: entry)

        // R4 App：日记标题在作者行（titleStack）与正文之间，空标题不占位。
        updateEntryTitle(entry.title)

        // F6：正文折叠。
        updateContentAndFold()

        // F11：引用 lite 卡（见 configureQuoteFeed）。
        configureQuoteFeed(for: entry)

        // F5：图片条 216 高、按宽高比定宽、圆角 12、间距 8、横向滚动（94 包槽位复用）。
        renderImages(keys: entry.images ?? [], dims: entry.imgDims, liveVideos: entry.liveVideos)
        // 视频日记：第一媒体位（图片条之前），见 renderVideo。
        renderVideo(entry: entry)
        // 批 E：位置行（图片条之后、操作行之前）。
        refreshLocationRow(entry: entry)
        // 标签完整版（2026-11-18）：标签行（位置行之后、操作行之前）。
        refreshTagsRow(entry: entry)

        // F7/F8：点赞、收藏、分享（按钮状态见 updateLikeButton / updateBookmarkButton；
        // 互动门控见 updateActionInteractivity，与详情 isPublic == true 一致）。
        updateLikeButton()
        updateBookmarkButton()
        updateActionInteractivity()
        refreshMoreRow()
        refreshEphemeralState(entry: entry)
        // 回应行：操作行下方、行上边距 10（见 updateDiaryStackSpacing）。
        renderEmotes()
        updateDiaryStackSpacing()
    }

    // MARK: - configure（个人主页模式）

    func configure(entry: Entry, isExpanded: Bool, interactionDisabled: Bool) {
        stopWeatherLottie()
        // 跟手批：记下本卡赞态，供按下预览与取消复原用（configure 是唯一写入点）。
        // 回应提交器：换篇硬复位（旧篇在途回包凭代次丢弃），同篇重配只在空闲时同步确认态。
        let previousEntryId = cellEntryId
        currentEntry = entry
        cellEntryId = entry.id
        if previousEntryId != entry.id {
            emoteSubmitter.reset(baseline: entry.emotes ?? [])
            emoteStagedRemovals.removeAll()
            emoteDeferredFailure = nil
        } else {
            emoteSubmitter.sync(baseline: entry.emotes ?? [])
        }
        cellLikedByMe = entry.likedByMe ?? false
        cellLikeCount = entry.likeCount ?? 0
        cellBookmarkedByMe = entry.bookmarkedByMe ?? false
        profileDisabled = interactionDisabled
        self.isExpanded = isExpanded
        let authorNameValue = bearyDeletedAuthorDisplayName(entry.authorName) ?? NSLocalizedString("emote.posters.fallback_display_name", comment: "")
        nameLabel.text = authorNameValue
        // 我的页时间走绝对口径（2026-11-30 Li 定：广场外一律“/”绝对日期；
        // 有效公开取发布时间，否则取创建时间；见 BearyVisibilityText.diaryAbsoluteTimeString）。
        // 日记时区（2026-11-21 v20 §二）：绝对日期按篇时区显示。
        if BearyEphemeral.isEffectivelyPublic(entry), let absolute = BearyVisibilityText.diaryAbsoluteTimeString(publishedAtMs: entry.publishedAt, timeZone: entry.diaryTimeZone) {
            timeLabel.text = absolute
        } else if let absolute = BearyVisibilityText.diaryAbsoluteTimeString(publishedAtMs: entry.createdAt, timeZone: entry.diaryTimeZone) {
            timeLabel.text = absolute
        } else {
            timeLabel.text = nil
        }
        if let avatarPath = entry.authorAvatar, let avatarURLValue = BearyImageURLs.avatarURL(avatarPath) {
            avatarInitialLabel.isHidden = true
            // 合并后补齐：头像失败也有 Feed 口径重试钮（原个人主页只走普通加载，无重试）。
            bearyFeedLoadImage(into: avatarImageView, url: avatarURLValue, retryButton: avatarRetryButton, downsampleToWidth: 40 * UIScreen.main.scale)
        } else {
            avatarImageView.bearySetImage(url: nil)
            avatarRetryButton.isHidden = true
            avatarRetryButton.retryURL = nil
            avatarInitialLabel.isHidden = false
            avatarInitialLabel.text = String(authorNameValue.prefix(1)).uppercased()
        }
        // iCity @ 标签：有 mentionedName 即显“@名”，无则隐藏。
        if let mentioned = entry.mentionedName, !mentioned.isEmpty {
            recipientRow.isHidden = false
            // 32 注销口径：被 @ 者已注销时显“@用户已注销”，不用后端原名。
            recipientLabel.text = "@" + (bearyDeletedAuthorDisplayName(mentioned) ?? mentioned)
        } else {
            recipientRow.isHidden = true
            recipientLabel.text = nil
        }
        // Plus 皇冠按 authorPlus 显示
        // （1:1 复刻，推翻清单 14；authorPlus 为 Int，0/缺失 = 不显示）。
        rowCrownHiddenUpdate(entry: entry)
        // 天气图标（icon_wx_<key>，取不到图时隐藏、不留空）。
        if let weatherKey = entry.weather, !weatherKey.isEmpty, let weatherImage = BearyFeedIconCache.image(named: "icon_wx_" + BearyText.weatherStaticKey(for: weatherKey), pointSize: 15) {
            weatherImageView.image = weatherImage
            weatherImageView.isHidden = false
            weatherWrapLabel.isHidden = false
        } else {
            weatherImageView.image = nil
            weatherImageView.isHidden = true
            weatherWrapLabel.isHidden = true
        }
        // 中文天气名（BearyText.weatherNames）：有映射才显，无 key 或查不到
        // 映射时隐藏、不留空位。
        if let weatherKey = entry.weather, !weatherKey.isEmpty, let weatherName = BearyText.weatherNames[weatherKey] {
            weatherNameLabel.text = weatherName
            weatherNameLabel.isHidden = false
        } else {
            weatherNameLabel.text = nil
            weatherNameLabel.isHidden = true
        }
        // 天气图标改动态 Lottie（落点行 playWeatherLottie 同款；无天气时其内守卫停播）。
        playWeatherLottie()
        // #427 的气温显示保留。
        if let temp = entry.temperatureC, entry.weather != nil, !entry.weather!.isEmpty {
            weatherTempLabel.text = "\(temp)°"
            weatherTempLabel.isHidden = false
        } else {
            weatherTempLabel.text = nil
            weatherTempLabel.isHidden = true
        }
        // 底行显隐跟图标／中文名／气温走：三者全无时整行隐藏、不占位
        // （地址行随后 refreshLocationRow 再结算一次）。
        updateBottomRowVisibility()
        // 置顶标识行（卡片最上方；两模式同款）。
        refreshPinRow(entry: entry)
        // R4 App：日记标题在作者行（titleStack）与正文之间，空标题不占位。
        updateEntryTitle(entry.title)
        // 正文折叠只按行数判定（展示审计 G4-07：300 字前置门槛已去掉，
        // 与首页同口径——超 6 行才折叠＋展开全文；宽度未落位时用列宽估算，
        // 与 updateContentAndFold 同款回落）。
        let bodyText = entry.content ?? ""
        contentLabel.attributedText = attributedBody(bodyText, fontSize: currentBodyFontSize)
        let foldWidth = contentLabel.bounds.width > 0 ? contentLabel.bounds.width : bodyColumnWidthEstimate()
        foldApplies = measuredFoldOverflow(contentWidth: foldWidth)
        foldButton.isHidden = !foldApplies
        if foldApplies {
            setFoldDisplay(expanded: isExpanded, animated: false)
        } else {
            contentLabel.numberOfLines = 0
        }
        configureQuoteProfile(entry: entry)
        // 图片条 216 高、按宽高比定宽（原 stripW 口径；94 包槽位复用 + 合并后补重试）。
        renderImages(keys: entry.images ?? [], dims: entry.imgDims, liveVideos: entry.liveVideos)
        // 批 E：位置行（个人页模式同款，图片条之后、操作行之前）。
        refreshLocationRow(entry: entry)
        // 标签完整版（2026-11-18）：标签行（位置行之后、操作行之前）。
        refreshTagsRow(entry: entry)
        // 点赞 / 收藏 / 分享（已赞为红色、已收藏为橙色；忙时整行互动禁用）。
        // 计数位宽度由显式约束定，不靠按钮固有宽：按钮固有宽不含标题边距，
        // 栈按固有宽给帧时标题框只剩边距差，数字会被裁成左半弧。
        // 0 赞隐藏数字位，只剩爱心；非 0 按实测字宽给足整段标题宽。
        applyLikeButtonState(liked: entry.likedByMe ?? false, count: entry.likeCount ?? 0)
        applyProfileBookmarkState(bookmarked: entry.bookmarkedByMe ?? false)
        likeButton.isEnabled = !interactionDisabled
        bookmarkButton.isEnabled = !interactionDisabled
        shareButton.isEnabled = !interactionDisabled
        let publicOK = BearyEphemeral.isEffectivelyPublic(entry)
        shareButton.isHidden = publicOK == false
        shareSlotSpacer.isHidden = !shareButton.isHidden
        // 2026-10-29 100 包反馈第 4 项根因 A：个人页 configure 此前从未调
        // refreshMoreRow，而 prepareForReuse 把 moreButton 藏起，导致本人
        // 卡在个人页上根本没有地球切换钮（广场 configure 有此调用，故只坏
        // 个人页一面）。此处补上，与广场 configure 同款。
        refreshMoreRow()
        renderEmotes()
        // 游客详情（只读）：游客展开态藏操作行与回应行，改显登录提示条
        //（提示条占操作行原位：操作行隐藏后 stack 将其压为 0，提示条紧接
        // 图片条后、间距沿用图片条后的 10）；非展开、登录态一律恢复原样。
        // Feed 的 configure(with:) 不走本分支，行为不动。
        let guestExpanded = SessionManager.shared.isGuestMode && isExpanded
        actionStack.isHidden = guestExpanded
        // 自己的日记不显示回应行（renderEmotes 已藏，此处与游客门并列，防本行把它放回）。
        emoteFlowView.isHidden = guestExpanded || (currentEntry.map(isEntryAuthor) ?? false)
        guestLoginPromptButton.isHidden = !guestExpanded
        refreshEphemeralState(entry: entry)
        updateDiaryStackSpacing()
    }

    /// 皇冠显隐唯一入口：容器与皇冠同藏同显，容器留在栈内时不留 19pt 空位。
    private func setCrownHidden(_ hidden: Bool) {
        crownWrapView.isHidden = hidden
        crownView.isHidden = hidden
        if hidden { crownView.stop() } else { crownView.start() }
    }

    private func rowCrownHiddenUpdate(entry: Entry) {
        // 个人主页原口径：authorPlus==0 即隐藏；合并后补 Feed 的资产缺失守卫
        // （资产缺失时不再留 19pt 空盒，资产在时行为一字不动）。
        setCrownHidden(BearyPlusGate.hidePlusForLaunch || (entry.authorPlus ?? 0) == 0 || !crownView.hasCrown)
    }

    // MARK: - 图片条（94 包槽位复用，两页同款；失败重试 Feed 口径）

    /// 实况：调用方传本条 entry.liveVideos；无实况的图映射里无项，覆盖层
    /// 即清掉（旧静态图、纯静态新图一律走这里，不动原静态加载）。
    private func renderImages(keys: [String], dims: [String: [Int]]?, liveVideos: [String: String]? = nil) {
        resetImageStripPinch()
        // 内联图不进图条：已插进正文/标题里播，再进图条会同一张图
        // 出现两次（正文动画＋图条静态）；图条只放照片。
        // 112：卡片图片条上限 9 张（详情侧同款 Array(allKeys.prefix(9))）。
        // 脏数据超 9 张时先截断再渲染，灯箱 keys 同步取截断后列表，
        // 第 10 张起既不渲染也不进灯箱；逐项再 guard 三池下标，防池化异常越界。
        let keys = Array(keys.filter { BearyGIF.isInlineImageKey($0, content: currentEntry?.content ?? "", title: currentEntry?.title ?? "") == false }.prefix(9))
        currentImageKeys = keys
        updateNineGridButton(count: keys.count)
        if imageSlots.isEmpty { makeImageSlots() }
        if keys.isEmpty {
            imagesScrollView.isHidden = true
            imageHeightConstraint?.constant = 0
            for (slotIndex, slot) in imageSlots.enumerated() {
                slot.bearySetImage(url: nil)
                slot.isHidden = true
                if slotIndex < imageSlotRetryButtons.count {
                    imageSlotRetryButtons[slotIndex].isHidden = true
                    imageSlotRetryButtons[slotIndex].retryURL = nil
                }
                setLiveOverlay(index: slotIndex, staticKey: nil, liveKey: nil)
            }
            return
        }
        imagesScrollView.isHidden = false
        imageHeightConstraint?.constant = BearyImageStrip.height
        for (imageIndex, imageKey) in keys.enumerated() {
            // 详情侧同款守卫：槽位池、重试钮池、宽约束池须同下标，任一池短了都跳过该图、不下标越界。
            guard imageIndex < imageSlots.count, imageIndex < imageSlotRetryButtons.count,
                  imageIndex < imageSlotWidthConstraints.count else { continue }
            let slot = imageSlots[imageIndex]
            slot.tag = imageIndex
            let strip = bearyStripWidth(forKey: imageKey, dims: dims, height: BearyImageStrip.height)
            // 卡片糊修复：216 条直接走全尺寸图——缩略图长边只有 480px，
            // 3× 机上宽图条要 1438px，缩略图拉大 3 倍必糊；全尺寸 1600px 够用。
            // 图到后按实测尺寸纠宽（imgDims 恒 nil，初宽恒 280 会裁竖图）；
            // 缓存已命中时加载层直接返回不回调，同步按现图纠一次。
            // 流量节省程序开、或当前网络是弱网档（蜂窝／低数据模式）时
            // 只加载缩略图、不加载原图（画质下降换流量），点开大图才加载原图；
            // blurUp 也随之关掉（否则 blurUp 会接着拉原图）。
            bearyFeedLoadImage(into: slot, url: BearyImageURLs.imageURL(key: imageKey, thumb: BearyConnectivity.shouldLoadThumbnailOnly), retryButton: imageSlotRetryButtons[imageIndex], downsampleToWidth: strip * UIScreen.main.scale, blurUp: !BearyConnectivity.shouldLoadThumbnailOnly, onSuccess: { [weak self] image in
                self?.applyStripWidthCorrection(imageIndex: imageIndex, imageKey: imageKey, image: image)
            })
            imageSlotWidthConstraints[imageIndex].constant = strip
            if let shownImage = slot.image {
                applyStripWidthCorrection(imageIndex: imageIndex, imageKey: imageKey, image: shownImage)
            }
            slot.isHidden = false
            setLiveOverlay(index: imageIndex, staticKey: imageKey, liveKey: liveVideos?[imageKey])
        }
        for (slotIndex, slot) in imageSlots.dropFirst(keys.count).enumerated() {
            slot.bearySetImage(url: nil)
            slot.isHidden = true
            let retryIndex = keys.count + slotIndex
            if retryIndex < imageSlotRetryButtons.count {
                imageSlotRetryButtons[retryIndex].isHidden = true
                imageSlotRetryButtons[retryIndex].retryURL = nil
            }
            setLiveOverlay(index: retryIndex, staticKey: nil, liveKey: nil)
        }
    }

    /// 视频日记区：只在有 video_key 且有 video_url 时显示（否则与旧版一致，
    /// 整区隐藏、不占位）；封面优先用服务端下发的 video_poster_url，
    /// 没有时用 poster key 走现有图片加载器；长宽比取封面图实际尺寸，
    /// 回落 16:9（见 BearyVideoPlayerView）。
    private func renderVideo(entry: Entry) {
        guard let videoKey = entry.videoKey, !videoKey.isEmpty,
              let videoURLString = entry.videoUrl, let videoURL = URL(string: videoURLString) else {
            videoPlayerView.clear()
            return
        }
        let posterURL: URL?
        if let posterURLString = entry.videoPosterUrl, let url = URL(string: posterURLString) {
            posterURL = url
        } else if let posterKey = entry.videoPosterKey {
            posterURL = BearyImageURLs.imageURL(key: posterKey, thumb: false)
        } else {
            posterURL = nil
        }
        let duration = entry.videoDuration.map { TimeInterval($0) }
        videoPlayerView.configure(posterURL: posterURL, videoURL: videoURL, duration: duration)
    }

    /// 实况覆盖层开关：有 liveKey 时配覆盖层并给槽位挂长按手势（只挂实况槽，
    /// 静态槽不挂、点按无延迟）；无 liveKey 时清覆盖层并摘长按手势。
    private func setLiveOverlay(index: Int, staticKey: String?, liveKey: String?) {
        BearyLiveLongPress.setLiveOverlay(index: index, staticKey: staticKey, liveKey: liveKey,
                                          liveViews: imageSlotLiveViews, slots: imageSlots,
                                          presses: &imageSlotLivePresses,
                                          target: self, action: #selector(liveLongPressed(_:)))
    }

    @objc private func liveLongPressed(_ sender: UILongPressGestureRecognizer) {
        BearyLiveLongPress.handleLongPress(sender, liveViews: imageSlotLiveViews)
    }

    /// 图片重试（头像与图片条共用）：先藏图标再重载，成功保持隐藏、再失败重新亮起。
    @objc private func feedRetryTapped(_ sender: BearyFeedRetryButton) {
        bearyFeedPerformRetry(sender)
    }

    // MARK: - 折叠（首页实测溢出，各保各的）

    /// F5：只按行判定折叠——实测行数：≤6 行摘按钮（网页 pruneFolds 同口径；
    /// 网页 .txt-fold 10.5em ÷ 1.6 行高 ≈ 6 行）。展示审计 G4-07：
    /// 旧 300 字前置门槛已去掉，短文超 6 行也折叠（规范：超 6 行折叠＋展开全文）。
    /// 行高取实测（16pt、行距 lineHeight×0.6 段落样式），不硬编码 24，避免字体度量偏差。
    private func measuredFoldOverflow(contentWidth: CGFloat) -> Bool {
        let fullText = currentEntry?.content ?? ""
        if fullText.isEmpty || contentWidth <= 0 { return false }
        // 折叠量算与显示同字号（仅表情放大时也用放大字号量，缓存键带字号）。
        let foldCacheKey = "\(currentEntry?.id ?? "")|\(Int(contentWidth.rounded()))|\(currentBodyFontSize)|\(traitCollection.preferredContentSizeCategory.rawValue)|\(fullText.count)|\(fullText.hashValue)"
        if let cached = foldOverflowCache[foldCacheKey] { return cached }
        let full = attributedBody(fullText, fontSize: currentBodyFontSize)
        let fullHeight = full.boundingRect(
            with: CGSize(width: contentWidth, height: CGFloat.greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        ).height
        let singleHeight = attributedBody("X", fontSize: currentBodyFontSize).boundingRect(
            with: CGSize(width: contentWidth, height: CGFloat.greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        ).height
        if singleHeight <= 0 { return false }
        // lineSpacing 口径：行间距离只加在行与行之间，单行高不含间距；
        // 直接 full/single 会把 (n−1) 份间距算进行数（6 行量成 9 行），
        // 须按 (full + spacing) / (single + spacing) 计（与 estimatedCardHeight 同口径）。
        let spacing = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: currentBodyFontSize)).lineHeight * 0.6
        let lines = Int(ceil((fullHeight + spacing) / (singleHeight + spacing) - 0.01))
        let overflow = lines > 6
        if foldOverflowCache.count > 200 { foldOverflowCache.removeAll() }
        foldOverflowCache[foldCacheKey] = overflow
        return overflow
    }

    /// M7：折叠箭头与编辑器附加栏同口径——0.18s 旋转动画；变换未变时不播（复用/重渲染不闪）。
    /// 折叠正文无透明度动画是刻意选择（与网页一致），不补。
    private func animateFoldArrow(expanded: Bool) {
        let target = expanded ? CGAffineTransform(rotationAngle: CGFloat.pi) : .identity
        guard foldButton.imageView?.transform != target else { return }
        if UIAccessibility.isReduceMotionEnabled {
            foldButton.imageView?.transform = target
        } else {
            UIView.animate(withDuration: BearyMotion.micro) { self.foldButton.imageView?.transform = target }
        }
    }

    private func applyFoldVisibility(overflow: Bool) {
        contentLabel.numberOfLines = isExpanded ? 0 : (overflow ? 6 : 0)
        if overflow {
            foldButton.isHidden = false
            foldButton.setTitle(isExpanded ? "收起" : "展开全文", for: .normal)
            animateFoldArrow(expanded: isExpanded)
        } else {
            foldButton.isHidden = true
        }
    }

    private func updateContentAndFold() {
        let fullText = currentEntry?.content ?? ""
        contentLabel.attributedText = attributedBody(fullText, fontSize: currentBodyFontSize)
        let width = contentLabel.bounds.width > 0 ? contentLabel.bounds.width : bodyColumnWidthEstimate()
        let overflow = measuredFoldOverflow(contentWidth: width)
        foldOverflow = overflow
        applyFoldVisibility(overflow: overflow)
    }

    /// 展开态（只读，供控制器判断本次点按是展开还是收起）。
    var isFoldExpanded: Bool { isExpanded }

    /// 收起锚点：折叠钮中心在指定视图坐标系里的 Y（传表即内容坐标）。
    /// 控制器在收起时用它锚定滚动——钮在屏幕上的位置不动，日记就不被顶到上面。
    /// 钮隐藏时返回 nil，调用方回落原口径。
    func foldButtonCenterY(in view: UIView) -> CGFloat? {
        guard !foldButton.isHidden else { return nil }
        let center = CGPoint(x: foldButton.bounds.midX, y: foldButton.bounds.midY)
        return foldButton.convert(center, to: view).y
    }

    /// L21（91 包，个人主页模式）：展开/收起显示切换（标题/箭头/行数三件与 configure 原口径一致）。
    /// animated 时正文 0.22s 交叉淡入，行高由控制器 performBatchUpdates 平滑伸缩。
    func setFoldDisplay(expanded: Bool, animated: Bool) {
        guard foldApplies else { return }
        let apply = {
            self.foldButton.setTitle(expanded ? "收起" : "展开全文", for: .normal)
            self.foldButton.imageView?.transform = expanded ? CGAffineTransform(rotationAngle: CGFloat.pi) : .identity
            self.contentLabel.numberOfLines = expanded ? 0 : 6
        }
        if animated {
            UIView.transition(with: contentLabel, duration: BearyMotion.normal, options: .transitionCrossDissolve, animations: apply)
        } else {
            apply()
        }
    }

    @objc private func foldButtonTapped() {
        if cardMode == .profile {
            onFoldToggle?()
            return
        }
        // F6：展开/收起平滑切换（91 包 L21，已推翻即时切换定版）：正文 0.22s 交叉淡入，
        // 行高由控制器 performBatchUpdates 平滑伸缩；引用异步落位仍走 onNeedsRowReload。
        guard let entryIdValue = cellEntryId else { return }
        if isExpanded {
            BearyDiaryCardCell.expandedEntryIds.remove(entryIdValue)
            isExpanded = false
        } else {
            BearyDiaryCardCell.expandedEntryIds.insert(entryIdValue)
            isExpanded = true
        }
        UIView.transition(with: contentLabel, duration: BearyMotion.normal, options: .transitionCrossDissolve, animations: {
            self.updateContentAndFold()
        })
        updateDiaryStackSpacing()
        onNeedsFoldAnimation?()
    }

    // MARK: - 引用 lite 卡（首页异步 / 个人主页同步，各保各的；视图共享）

    /// 引用卡统一落点（首页模式）。服务端 attachQuotes 直传 gone/locked（Quote 模型已解码，
    /// F3 收尾）；判定走 BearyQuoteGate 共享判定表（详情／时间线同一份顺序），
    /// isPublic 入参调用方已折算为有效公开态（限时过期即非公开）：
    /// iCity viewer 实时判定：作者本人（quoteIsMine 或 quoteAuthorId == 当前用户）或被引篇当前有效公开
    /// 才显全文，否则 showGone 占位（占位不带日期与缩略图，见 BearyQuoteCardView.showGone）。
    /// - gone：gone 态 → “引用的日记已删除”（点按无动作）；
    /// - locked / 未公开：→ 引用规则简化占位文案（见 BearyQuoteGate.placeholderText；
    ///   曾公开“该日记已设为私密”＋提醒句，从未公开“该日记未公开”），点按无动作；
    /// - 正文空：未公开→未公开占位，其余→已删占位；
    /// - 正文非空但 viewer 非作者且未公开：占位（绝不凭“正文非空”推断作者身份，fail-closed）。
    /// - 限时过期：quoteEphemeralUntil 非空且已过 → 与未公开同口径占位（复用“已设为私密”
    ///   占位文案，不新造文案）；互关通道同样受过期门控。落卡时按当前时间重算有效态，
    ///   不只信调用方传的 isPublic 快照（缓存旧条目原篇存活时 is_public=true）。
    /// 缩略图门控：仅被引公开或 viewer 为作者时出。
    private func presentQuoteCard(authorName: String, authorAvatar: String?, content: String, images: [String], dims: [String: [Int]]?, createdAt: Int?, isPublic: Bool?, gone: Bool?, locked: Bool?, quoteId: String?, hostId: String?, quoteAuthorId: Int?, quoteIsMine: Bool?, hostIsPublic: Bool, quotePublishedAt: Int? = nil, authorHandle: String? = nil, quoteVisibility: String? = nil, quoteEphemeralUntil: Int? = nil, quoteTimeZone: TimeZone? = nil) {
        // 112：落卡即不再等待，回包补刷不再重复命中本卡。
        quoteAwaitingId = nil
        // A2：本卡的视图外展开键（宿主 + 引用）；终态占位分支凭它忘掉展开态。
        let expandKey = BearyQuoteExpandState.key(hostId: hostId, quoteId: quoteId)
        quoteTapId = quoteId
        quoteTapGoneOrLocked = false
        quoteTapLoadFailed = false
        // 限时过期（dsh v27 审校新问题 1）：调用方传的 isPublic 可能是拉取时刻的快照，
        // 凭 quoteEphemeralUntil 按当前时间再验一次；过期即非有效公开。
        let nowMs = Int(Date().timeIntervalSince1970 * 1000)
        let quoteExpired = quoteEphemeralUntil.map { $0 <= nowMs } ?? false
        let effectivelyPublic = isPublic == true && !quoteExpired
        let viewerId = SessionManager.shared.currentUser?.id
        let viewerIsAuthor = quoteIsMine == true || (quoteAuthorId != nil && viewerId != nil && quoteAuthorId == viewerId)
        // 引用判定走 BearyQuoteGate 共享判定表（详情／时间线同一份顺序）；
        // 有效公开态不在此信调用方传的 isPublic 快照：上方已凭 quoteEphemeralUntil
        // 按当前时间重算 effectivelyPublic（dsh v27 审校新问题 1），过期即非公开。
        // .full 时落到下方 configure；其余态上面落卡并 return。
        switch BearyQuoteGate.quoteVisibility(gone: gone, locked: locked, content: content, isEffectivelyPublic: effectivelyPublic, viewerIsAuthor: viewerIsAuthor, visibility: quoteVisibility) {
        case .deleted:
            quoteTapGoneOrLocked = true
            // A2：已删除为终态占位，忘掉该键的展开态。
            BearyQuoteExpandState.forget(key: expandKey)
            quoteView.showGone(message: BearyRepeatedCopy.quotedEntryDeleted, iconName: "icon_quote", sourceDeleted: true)
            quoteView.isHidden = false
            return
        case .lockedPlaceholder(let locked):
            quoteTapGoneOrLocked = true
            // A2：锁定／未公开占位为终态，忘掉该键的展开态。
            BearyQuoteExpandState.forget(key: expandKey)
            let placeholder = BearyQuoteGate.placeholderTextForQuote(publishedAt: quotePublishedAt, locked: locked, visibility: quoteVisibility)
            quoteView.showGone(message: placeholder.main, iconName: "icon_lock", detail: placeholder.detail, sourceHandle: authorHandle, sourceDateMs: createdAt, sourceTimeZone: quoteTimeZone)
            quoteView.isHidden = false
            return
        case .friendsPending:
            quoteTapGoneOrLocked = true
            let placeholder = BearyQuoteGate.placeholderTextForQuote(publishedAt: quotePublishedAt, locked: false, visibility: quoteVisibility)
            quoteView.showGone(message: placeholder.main, iconName: "icon_lock", detail: placeholder.detail, sourceHandle: authorHandle, sourceDateMs: createdAt, sourceTimeZone: quoteTimeZone)
            quoteView.isHidden = false
            // 审计 2026-11-02 第十节：仅好友档互关通道——先占位（fail-closed），
            // 服务端 state 确认互关后再补全文；cell 已复用（quoteTapId 已变）时丢弃。
            if BearyVisibility.isFriendsOnlyValue(quoteVisibility), let quoteId = quoteId, !quoteId.isEmpty, let authorId = quoteAuthorId, SessionManager.shared.isLoggedIn {
                // 跳动审计第 6 条：已验证互关的引用直接落全文，不再发请求、不再触发
                // 行重载——重配时不再进入“占位→请求→补全文→重载→重配”循环。
                // 行高由外层 configure / 回包分支结算，这里只落卡。
                if BearyDiaryCardCell.hasQuoteMutualAccess(authorId: authorId, quoteId: quoteId) {
                    presentQuoteCard(
                        authorName: authorName,
                        authorAvatar: authorAvatar,
                        content: content,
                        images: images,
                        dims: dims,
                        createdAt: createdAt,
                        isPublic: true,
                        gone: gone,
                        locked: locked,
                        quoteId: quoteId,
                        hostId: hostId,
                        quoteAuthorId: quoteAuthorId,
                        quoteIsMine: quoteIsMine,
                        hostIsPublic: hostIsPublic,
                        quotePublishedAt: quotePublishedAt,
                        authorHandle: authorHandle,
                        quoteVisibility: quoteVisibility,
                        quoteEphemeralUntil: quoteEphemeralUntil,
                        quoteTimeZone: quoteTimeZone
                    )
                    return
                }
                BearyAPI.shared.fetchFollowState(userId: authorId) { [weak self] result in
                    DispatchQueue.main.async {
                        guard let strongSelf = self, strongSelf.quoteTapId == quoteId else { return }
                        guard case .success(let state) = result,
                              (state.mutual ?? false) || ((state.following ?? false) && (state.followedBy ?? false)) else { return }
                        // 先记标记再落卡：重配/重载期间的再次 configure 即命中缓存路径。
                        BearyDiaryCardCell.markQuoteMutualAccess(authorId: authorId, quoteId: quoteId)
                        strongSelf.presentQuoteCard(
                            authorName: authorName,
                            authorAvatar: authorAvatar,
                            content: content,
                            images: images,
                            dims: dims,
                            createdAt: createdAt,
                            isPublic: true,
                            gone: gone,
                            locked: locked,
                            quoteId: quoteId,
                            hostId: hostId,
                            quoteAuthorId: quoteAuthorId,
                            quoteIsMine: quoteIsMine,
                            hostIsPublic: hostIsPublic,
                            quotePublishedAt: quotePublishedAt,
                            authorHandle: authorHandle,
                            quoteVisibility: quoteVisibility,
                            quoteEphemeralUntil: quoteEphemeralUntil,
                            quoteTimeZone: quoteTimeZone
                        )
                        strongSelf.updateDiaryStackSpacing()
                        strongSelf.onNeedsRowReload?()
                    }
                }
            } else {
                // A2：仅好友异步确认未发起时，此占位为终态，忘掉该键的展开态；
                // 发起确认时不忘——回包确认互关后重配仍恢复展开。
                BearyQuoteExpandState.forget(key: expandKey)
            }
            return
        case .full:
            break
        }
        quoteView.configure(
            authorName: authorName,
            authorAvatar: authorAvatar,
            content: content,
            images: images,
            dims: dims,
            createdAt: createdAt,
            allowThumbs: effectivelyPublic || viewerIsAuthor,
            authorHandle: authorHandle,
            sourceTappable: true,
            quoteId: quoteId,
            hostId: hostId,
            sourceTimeZone: quoteTimeZone
        )
        quoteView.isHidden = false
    }

    /// F2：引用卡点按分流。首页模式：gone/locked 不动作；加载失败点按重试；
    /// 其余一律传引用 id，容器先 fetchEntry 校验可见性再放行（私密时显占位，不凭渲染时快照放行）。
    /// 个人主页模式：正常与 gone 卡都透传 onQuoteTap，控制器弹提示或打开目标。
    private func quoteViewTapped() {
        if cardMode == .profile {
            onQuoteTap?()
            return
        }
        if quoteTapGoneOrLocked { return }
        if quoteTapLoadFailed {
            retryQuoteFetch()
            return
        }
        guard let quoteIdValue = quoteTapId, !quoteIdValue.isEmpty else { return }
        onQuoteSelected?(quoteIdValue)
    }

    private func retryQuoteFetch() {
        guard let entryValue = currentEntry, let quoteIdValue = entryValue.quoteId, !quoteIdValue.isEmpty else { return }
        BearyDiaryCardCell.quoteFailedIds.remove(quoteIdValue)
        configureQuoteFeed(for: entryValue)
    }

    /// 112：加载中占位——纯文字，不是骨架屏。复用引用卡现成的 gone 行
    /// （图标仍是原引用图标 icon_quote，不新加图标语义），点按无动作
    /// （quoteTapId 为空，quoteViewTapped 本就 return；gone 标志位保持 false，
    /// 不与真正的 gone/locked 态混淆）。
    private func showQuoteLoadingPlaceholder(quoteId: String) {
        quoteAwaitingId = quoteId
        quoteTapId = nil
        quoteTapGoneOrLocked = false
        quoteTapLoadFailed = false
        quoteView.showGone(message: "引用加载中…")
        quoteView.isHidden = false
    }

    /// 112：回包到达时补刷同表内仍在等该 quoteId 的可见卡（第二张同引用卡）。
    /// 只命中 quoteAwaitingId == quoteId 的卡：其 configureQuoteFeed 走
    /// quoteCache / quoteFailedIds 分支落卡或失败态，不重复发请求；
    /// 已落卡的卡不重配。宿主卡由回包分支自己落卡，此处跳过 self。
    /// 找不到 UITableView（卡未挂表）时不做事——离屏卡下次 configure 命中缓存。
    private func refreshWaitingQuoteCells(quoteId: String) {
        var tableView: UITableView?
        var view = superview
        while let current = view {
            if let table = current as? UITableView { tableView = table; break }
            view = current.superview
        }
        guard let table = tableView else { return }
        for case let waiter as BearyDiaryCardCell in table.visibleCells {
            guard waiter !== self, waiter.cardMode == .feed,
                  waiter.quoteAwaitingId == quoteId,
                  let waiterEntry = waiter.currentEntry else { continue }
            waiter.configureQuoteFeed(for: waiterEntry)
            waiter.updateDiaryStackSpacing()
            waiter.onNeedsRowReload?()
        }
    }

    /// 引用卡展开后通知表格重算行高（审计第十轮第 4 项）：卡片内部只改行数，
    /// 行高归表格所有。A5：开启减少动态效果时直接落终态，不播视觉动画；
    /// A6：不再用 begin/endUpdates 插值行高——先无动画结算最终行高，
    /// 再对引用卡做 0.26s transform/opacity 视觉过渡。找不到表（卡未挂表）时不做事。
    private func notifyQuoteExpanded() {
        var tableView: UITableView?
        var view = superview
        while let current = view {
            if let table = current as? UITableView { tableView = table; break }
            view = current.superview
        }
        guard let tableView = tableView else { return }
        // A5：减动效直接落终态。
        if UIAccessibility.isReduceMotionEnabled {
            UIView.performWithoutAnimation {
                tableView.beginUpdates()
                tableView.endUpdates()
                tableView.layoutIfNeeded()
            }
            return
        }
        // A6：先结算最终行高（无插值），再播视觉过渡。
        UIView.performWithoutAnimation {
            tableView.beginUpdates()
            tableView.endUpdates()
            tableView.layoutIfNeeded()
        }
        quoteView.transform = CGAffineTransform(translationX: 0, y: 4)
        quoteView.alpha = 0.75
        UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.curveEaseOut, .beginFromCurrentState], animations: {
            self.quoteView.transform = .identity
            self.quoteView.alpha = 1
        }, completion: { [weak self] _ in
            self?.quoteView.transform = .identity
            self?.quoteView.alpha = 1
        })
    }

    private func configureQuoteFeed(for entry: Entry) {
        quoteView.clear()
        quoteView.isHidden = true
        quoteTapId = nil
        quoteTapGoneOrLocked = false
        quoteTapLoadFailed = false
        quoteAwaitingId = nil
        if let quoteValue = entry.quote {
            presentQuoteCard(
                authorName: displayAuthorName(quoteValue.authorName ?? entry.authorName),
                authorAvatar: quoteValue.authorAvatar ?? entry.authorAvatar,
                content: quoteValue.content ?? "",
                images: quoteValue.images ?? [],
                dims: quoteValue.imgDims,
                createdAt: quoteValue.createdAt,
                // 审计 2026-11-02 第十节：直传引用体同样走有效态（过期即非公开），
                // 绝不凭正文非空反推公开；仅好友档由 presentQuoteCard 内互关通道复核。
                isPublic: quoteValue.isEffectivelyPublic,
                gone: quoteValue.gone,
                locked: quoteValue.locked,
                quoteId: quoteValue.id,
                hostId: entry.id,
                quoteAuthorId: quoteValue.authorId,
                quoteIsMine: quoteValue.isMine,
                hostIsPublic: BearyEphemeral.isEffectivelyPublic(entry),
                quotePublishedAt: quoteValue.publishedAt,
                authorHandle: quoteValue.authorHandle,
                quoteVisibility: quoteValue.visibility,
                quoteEphemeralUntil: quoteValue.ephemeralUntil,
                quoteTimeZone: quoteValue.diaryTimeZone
            )
            return
        }
        guard let quoteIdValue = entry.quoteId, !quoteIdValue.isEmpty else { return }
        if let cachedEntry = BearyDiaryCardCell.cachedQuote(for: quoteIdValue) {
            presentQuoteCard(
                authorName: displayAuthorName(cachedEntry.authorName),
                authorAvatar: cachedEntry.authorAvatar,
                content: cachedEntry.content ?? "",
                images: cachedEntry.images ?? [],
                dims: cachedEntry.imgDims,
                createdAt: cachedEntry.createdAt,
                // 审计 2026-11-02 第十节：缓存命中同样走 viewer 实时判定——
                // 作者本人或当前有效公开才显全文，绝不以“有正文即公开”反推；
                // 仅好友档由 presentQuoteCard 内互关通道复核。
                // 审计-广场：公开态只认服务端 isPublic + 限时过期（isEffectivelyPublic），
                // 正文非空只证明服务端给了内容（仅好友篇也会给好友看正文），绝不反推公开。
                isPublic: BearyEphemeral.isEffectivelyPublic(cachedEntry),
                gone: nil,
                locked: nil,
                quoteId: quoteIdValue,
                hostId: entry.id,
                quoteAuthorId: cachedEntry.authorId,
                quoteIsMine: cachedEntry.isMine,
                hostIsPublic: BearyEphemeral.isEffectivelyPublic(entry),
                quotePublishedAt: cachedEntry.publishedAt,
                authorHandle: cachedEntry.authorHandle,
                quoteVisibility: cachedEntry.visibility,
                quoteEphemeralUntil: cachedEntry.ephemeralUntil,
                quoteTimeZone: cachedEntry.diaryTimeZone
            )
            return
        }
        // F3：拉取失败只记加载失败态，不再记“已删除”；卡片可点重试。
        if BearyDiaryCardCell.quoteFailedIds.contains(quoteIdValue) {
            quoteTapId = quoteIdValue
            quoteTapLoadFailed = true
            quoteView.showLoadFailed(message: "引用加载失败，重试")
            quoteView.isHidden = false
            return
        }
        // 112：同 quoteId 已在途时不再重复发请求，但不再直接 return 藏卡——
        // 给等待卡一个“加载中”文字占位，回包到达时由发起卡补刷（见下）。
        if BearyDiaryCardCell.quoteLoadingIds.contains(quoteIdValue) {
            showQuoteLoadingPlaceholder(quoteId: quoteIdValue)
            return
        }
        BearyDiaryCardCell.quoteLoadingIds.insert(quoteIdValue)
        showQuoteLoadingPlaceholder(quoteId: quoteIdValue)
        let hostEntryIdValue = entry.id
        // 审计第 5 项残留：发起时捕获请求桶 + 代次；刷新清空/换桶后到达的
        // 旧回包在写缓存前即丢弃，不得写入当前（新号）桶。
        let requestBucket = BearyDiaryCardCell.currentQuoteBucket()
        let requestGeneration = BearyDiaryCardCell.quoteFetchGeneration
        BearyAPI.shared.fetchEntry(id: quoteIdValue) { [weak self] result in
            DispatchQueue.main.async {
                // 过期回包：不写缓存、不落卡、不记失败；也不清在途位——
                // 该位可能已属新代次同 id 请求，清掉会让新请求被误判为未在途而重复发。
                guard requestBucket == BearyDiaryCardCell.currentQuoteBucket(),
                      requestGeneration == BearyDiaryCardCell.quoteFetchGeneration else { return }
                BearyDiaryCardCell.quoteLoadingIds.remove(quoteIdValue)
                switch result {
                case .success(let fetchedEntry):
                    guard BearyDiaryCardCell.storeQuote(fetchedEntry, for: quoteIdValue, requestBucket: requestBucket, generation: requestGeneration) else { return }
                    // 宿主复用走了也先补刷等待卡（缓存已落，等待卡命中缓存不重发）；
                    // 再按宿主身份决定宿主自己是否落卡。
                    guard let strongSelf = self else { return }
                    strongSelf.refreshWaitingQuoteCells(quoteId: quoteIdValue)
                    guard strongSelf.cellEntryId == hostEntryIdValue else { return }
                    strongSelf.presentQuoteCard(
                        authorName: strongSelf.displayAuthorName(fetchedEntry.authorName),
                        authorAvatar: fetchedEntry.authorAvatar,
                        content: fetchedEntry.content ?? "",
                        images: fetchedEntry.images ?? [],
                        dims: fetchedEntry.imgDims,
                        createdAt: fetchedEntry.createdAt,
                        // 审计 2026-11-02 第十节：拉取回包同样走 viewer 实时判定，
                        // 绝不以“有正文即公开”反推；仅好友档由 presentQuoteCard 内互关通道复核。
                        // 审计-广场：同缓存分支，公开态只认服务端字段，不以正文非空反推。
                        isPublic: BearyEphemeral.isEffectivelyPublic(fetchedEntry),
                        gone: nil,
                        locked: nil,
                        quoteId: quoteIdValue,
                        hostId: hostEntryIdValue,
                        quoteAuthorId: fetchedEntry.authorId,
                        quoteIsMine: fetchedEntry.isMine,
                        hostIsPublic: BearyEphemeral.isEffectivelyPublic(entry),
                        quotePublishedAt: fetchedEntry.publishedAt,
                        authorHandle: fetchedEntry.authorHandle,
                        quoteVisibility: fetchedEntry.visibility,
                        quoteEphemeralUntil: fetchedEntry.ephemeralUntil,
                        quoteTimeZone: fetchedEntry.diaryTimeZone
                    )
                    strongSelf.updateDiaryStackSpacing()
                    strongSelf.onNeedsRowReload?()
                case .failure:
                    BearyDiaryCardCell.quoteFailedIds.insert(quoteIdValue)
                    // 失败同样补刷等待卡：等待卡命中失败分支显“加载失败，重试”，
                    // 不再全程停在“加载中”占位；宿主复用走了也先补刷等待卡。
                    guard let strongSelf = self else { return }
                    strongSelf.refreshWaitingQuoteCells(quoteId: quoteIdValue)
                    guard strongSelf.cellEntryId == hostEntryIdValue else { return }
                    strongSelf.quoteAwaitingId = nil
                    strongSelf.quoteTapId = quoteIdValue
                    strongSelf.quoteTapLoadFailed = true
                    strongSelf.quoteView.showLoadFailed(message: "引用加载失败，重试")
                    strongSelf.quoteView.isHidden = false
                    strongSelf.updateDiaryStackSpacing()
                    strongSelf.onNeedsRowReload?()
                }
            }
        }
    }

    /// 引用卡（个人主页模式，同步）：按返回形状推断
    /// （首页行同口径）：正文空 + 未公开 = 锁定；正文空 + 其他 = 已删除；正文非空 = 正常卡。
    /// 锁定占位走引用规则简化文案（见 BearyQuoteGate.placeholderText；locked 体按
    /// published_at 区分曾公开/从未公开）。缩略图门控与网页 quoteThumbsHtml 同口径：
    /// 公开或本人日记才出图。
    /// 正常卡不带“投递中”pill（个人主页原口径）；gone 卡点按透传控制器（allowGoneTap）。
    private func configureQuoteProfile(entry: Entry) {
        quoteView.clear()
        // A2：个人主页模式与首页共用同一份视图外展开键（宿主 + 引用）。
        let profileExpandKey = BearyQuoteExpandState.key(hostId: entry.id, quoteId: entry.quote?.id ?? entry.quoteId)
        guard let quoteValue = entry.quote else {
            if let quoteId = entry.quoteId, !quoteId.isEmpty {
                // A2：无引用体为终态占位，忘掉该键的展开态。
                BearyQuoteExpandState.forget(key: profileExpandKey)
                quoteView.showGone(message: BearyRepeatedCopy.quotedEntryDeleted, iconName: "icon_quote", sourceDeleted: true)
                quoteView.isHidden = false
            } else {
                quoteView.isHidden = true
            }
            return
        }
        let quoteContent = quoteValue.content ?? ""
        if quoteContent.isEmpty {
            // 审计 2026-11-02 第十节：个人主页模式同样走有效态（过期即非公开）。
            // A2：正文空的占位为终态，忘掉该键的展开态。
            BearyQuoteExpandState.forget(key: profileExpandKey)
            if quoteValue.isEffectivelyPublic == false {
                let placeholder = BearyQuoteGate.placeholderTextForQuote(publishedAt: quoteValue.publishedAt, locked: quoteValue.locked == true, visibility: quoteValue.visibility)
                quoteView.showGone(message: placeholder.main, iconName: "icon_lock", detail: placeholder.detail, sourceHandle: quoteValue.authorHandle, sourceDateMs: quoteValue.createdAt, sourceTimeZone: quoteValue.diaryTimeZone)
            } else {
                quoteView.showGone(message: BearyRepeatedCopy.quotedEntryDeleted, iconName: "icon_quote", sourceDeleted: true)
            }
            quoteView.isHidden = false
            return
        }
        // iCity viewer 判定（个人主页模式同款）：作者本人或当前有效公开才全文，否则占位。
        // （仅好友档互关通道本模式暂不接——维持现行占位 fail-closed，不放宽；
        // 个人页组如需接通可复用 BearyQuoteGate.resolveQuoteFullAccess。）
        let viewerId = SessionManager.shared.currentUser?.id
        let viewerIsAuthor = quoteValue.isMine == true || (quoteValue.authorId != nil && viewerId != nil && quoteValue.authorId == viewerId)
        guard viewerIsAuthor || quoteValue.isEffectivelyPublic else {
            // A2：仅好友档互关通道本模式暂不接，此占位为终态，忘掉该键的展开态。
            BearyQuoteExpandState.forget(key: profileExpandKey)
            let placeholder = BearyQuoteGate.placeholderTextForQuote(publishedAt: quoteValue.publishedAt, locked: false, visibility: quoteValue.visibility)
            quoteView.showGone(message: placeholder.main, iconName: "icon_lock", detail: placeholder.detail, sourceHandle: quoteValue.authorHandle, sourceDateMs: quoteValue.createdAt, sourceTimeZone: quoteValue.diaryTimeZone)
            quoteView.isHidden = false
            return
        }
        quoteView.configure(
            authorName: displayAuthorName(quoteValue.authorName),
            authorAvatar: quoteValue.authorAvatar,
            content: quoteContent,
            images: quoteValue.images ?? [],
            dims: quoteValue.imgDims,
            createdAt: quoteValue.createdAt,
            allowThumbs: quoteValue.isEffectivelyPublic || viewerIsAuthor,
            authorHandle: quoteValue.authorHandle,
            sourceTappable: true,
            quoteId: quoteValue.id,
            hostId: entry.id,
            sourceTimeZone: quoteValue.diaryTimeZone
        )
        quoteView.isHidden = false
    }

    // MARK: - 点赞 / 收藏 / 公开行（两模式各保语义）

    /// D1（审计五轮第 6 项，规范 §6）：点赞数变化时 0.18s opacity 交叉淡变
    /// （BearyMotion.localStateDuration，站内 contentLabel 同款 transitionCrossDissolve）；
    /// 数字未变、减动效开、或按钮未进窗口时直设终值；宽度与数字同 0.18s 走——
    /// 约束先改终值，再在同 dur 的 animate 里 layoutIfNeeded，栈内邻钮
    /// （收藏/分享）平滑滑到终位，不再瞬间横移；0 仍走现行分支
    /// （setTitle(nil)＋宽只剩图标宽），语义不动。
    private func setLikeTitle(_ title: String?, width: CGFloat) {
        let oldWidth = likeButtonWidthConstraint?.constant ?? width
        likeButtonWidthConstraint?.constant = width
        guard likeButton.title(for: .normal) != title,
              !UIAccessibility.isReduceMotionEnabled,
              likeButton.window != nil else {
            likeButton.setTitle(title, for: .normal)
            return
        }
        UIView.transition(with: likeButton, duration: BearyMotion.localStateDuration, options: .transitionCrossDissolve, animations: {
            self.likeButton.setTitle(title, for: .normal)
        })
        // 宽度变化与数字淡变同 0.18s：约束已是终值，layoutIfNeeded 把栈内
        // 邻钮平滑推到终位；宽未变（同位数）时不另启动画。
        if oldWidth != width, let stackView = likeButton.superview {
            UIView.animate(withDuration: BearyMotion.localStateDuration, animations: {
                stackView.layoutIfNeeded()
            })
        }
    }

    /// L-03：收藏数标题＋显式宽（setLikeTitle 同款：数字淡变 0.18s、宽同步走；
    /// 0 仍走现行分支（setTitle(nil)＋宽只剩图标宽），语义不动。
    private func setBookmarkTitle(_ title: String?, width: CGFloat) {
        let oldWidth = bookmarkButtonWidthConstraint?.constant ?? width
        bookmarkButtonWidthConstraint?.constant = width
        guard bookmarkButton.title(for: .normal) != title,
              !UIAccessibility.isReduceMotionEnabled,
              bookmarkButton.window != nil else {
            bookmarkButton.setTitle(title, for: .normal)
            return
        }
        UIView.transition(with: bookmarkButton, duration: BearyMotion.localStateDuration, options: .transitionCrossDissolve, animations: {
            self.bookmarkButton.setTitle(title, for: .normal)
        })
        if oldWidth != width, let stackView = bookmarkButton.superview {
            UIView.animate(withDuration: BearyMotion.localStateDuration, animations: {
                stackView.layoutIfNeeded()
            })
        }
    }

    private func updateLikeButton() {
        let liked = currentEntry?.likedByMe ?? false
        let countValue = currentEntry?.likeCount ?? 0
        let heartImage = BearyFeedIconCache.image(named: liked ? "icon_heart_fill" : "icon_heart", pointSize: 24) ?? BearyFeedIconCache.image(named: "icon_heart", pointSize: 24)
        likeButton.setImage(heartImage, for: .normal)
        // 计数位宽度由显式约束定，不靠按钮固有宽：按钮固有宽不含标题边距，
        // 栈按固有宽给帧时标题框只剩边距差，数字会被裁成左半弧。
        // 2026-10-29 Li 定：赞为 0 时只隐藏数字（图标保留且仍可点按，保留点赞入口），
        // 宽度只剩图标宽，不留数字位；时间线按数显隐（图标＋数字同藏）的地方不动。
        let imageWidth = heartImage?.size.width ?? 22
        if countValue <= 0 {
            setLikeTitle(nil, width: imageWidth)
        } else {
            let titleText = "\(countValue)"
            let titleWidth = ceil((titleText as NSString).size(withAttributes: [NSAttributedString.Key.font: likeButton.titleLabel?.font ?? BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 14, weight: .semibold))]).width)
            setLikeTitle(titleText, width: imageWidth + 6 + titleWidth)
        }
        // 2026-10-29 100 包反馈第 6 项：卡片脚三钮未点亮统一为同一灰
        // （此前爱心未赞为墨色 ink、收藏/分享为灰，三钮色不一致；旧 fixall-cell
        // 8-9 的“未赞爱心墨色”网页口径就此作废，图标与计数同灰）。
        // 点亮态爱心为点赞亮红（BearyColors.likeRed = #ff3b30），计数走
        // destructiveText #C92A2A（2026-12-05 三套审查 H4：亮红 14 regular 白底仅 3.55:1；爱心填色留 likeRed）。
        likeButton.tintColor = liked ? BearyColors.likeRed : BearyColors.gray
        likeButton.setTitleColor(liked ? BearyColors.destructiveText : BearyColors.gray, for: .normal)
        likeButton.imageView?.transform = .identity
        refreshActionAccessibility()
    }

    /// 点赞钮渲染（个人主页模式；configure 与就地同步共用；同步侧先调它
    /// 再播爆点，爆点不被 transform 复位打断）。
    /// 2026-10-29 100 包反馈第 6 项：未赞态两模式统一——爱心与计数同灰
    /// （旧 fixall-cell 8-9 的未赞爱心墨色口径作废）。
    /// 2026-10-29 Li 定：赞为 0 时只隐藏数字（图标保留且仍可点按），宽度只剩图标宽。
    /// 已赞态爱心为点赞亮红，计数走 destructiveText（H4 同款，见 updateLikeButton）。
    private func applyLikeButtonState(liked: Bool, count: Int) {
        let likedImageName = liked ? "icon_heart_fill" : "icon_heart"
        let likedImage = BearyFeedIconCache.image(named: likedImageName, pointSize: 24)
        likeButton.setImage(likedImage, for: .normal)
        let imageWidth = likedImage?.size.width ?? 22
        if count <= 0 {
            setLikeTitle(nil, width: imageWidth)
        } else {
            let titleText = "\(count)"
            let titleWidth = ceil((titleText as NSString).size(withAttributes: [NSAttributedString.Key.font: likeButton.titleLabel?.font ?? BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 14, weight: .semibold))]).width)
            setLikeTitle(titleText, width: imageWidth + 6 + titleWidth)
        }
        likeButton.tintColor = liked ? BearyColors.likeRed : BearyColors.gray
        likeButton.setTitleColor(liked ? BearyColors.destructiveText : BearyColors.gray, for: .normal)
        likeButton.imageView?.transform = .identity
        refreshActionAccessibility()
    }

    private func applyProfileBookmarkState(bookmarked: Bool) {
        let bookmarkImageName = bookmarked ? "icon_bookmark_fill" : "icon_bookmark"
        let bookmarkImage = BearyFeedIconCache.image(named: bookmarkImageName, pointSize: 24) ?? BearyFeedIconCache.image(named: "icon_bookmark", pointSize: 24)
        bookmarkButton.setImage(bookmarkImage, for: .normal)
        bookmarkButton.tintColor = bookmarked ? BearyColors.bookmarkGold : BearyColors.gray
        bookmarkButton.setTitleColor(bookmarked ? BearyColors.bookmarkGold : BearyColors.gray, for: .normal)
        // L-03：个人页卡片同款图标＋数字（0 隐藏数字、只留图标，点赞同款口径）。
        let count = currentEntry?.bookmarkCount ?? 0
        let imageWidth = bookmarkImage?.size.width ?? 24
        if count <= 0 {
            setBookmarkTitle(nil, width: imageWidth)
        } else {
            let titleText = "\(count)"
            let titleWidth = ceil((titleText as NSString).size(withAttributes: [NSAttributedString.Key.font: bookmarkButton.titleLabel?.font ?? BearyDynamicType.tabularDigitsFont(ofSize: 14)]).width)
            setBookmarkTitle(titleText, width: imageWidth + 6 + titleWidth)
        }
        refreshActionAccessibility()
    }

    /// 取消点赞 pre-unlike（首页模式；网页 .pre-unlike 同款：心形缩 .8 + 填充先清），
    /// 失败由完成回调调 updateLikeButton 恢复。未赞色与第 6 项统一为灰。
    private func applyPreUnlike() {
        let outlineImage = BearyFeedIconCache.image(named: "icon_heart", pointSize: 24) ?? BearyFeedIconCache.image(named: "icon_heart", pointSize: 24)
        likeButton.setImage(outlineImage, for: .normal)
        likeButton.tintColor = BearyColors.gray
        likeButton.setTitleColor(BearyColors.gray, for: .normal)
        BearyIconMotion.animateIconScale(on: likeButton, to: 0.8)
    }

    /// 取消赞预态（个人主页模式；首页 applyPreUnlike 同款，未赞色与第 6 项统一为灰）：
    /// 先换空心图 + 灰色 + 缩 .8，失败由控制器 reload 复原。
    private func applyCellPreUnlike() {
        likeButton.setImage(BearyFeedIconCache.image(named: "icon_heart", pointSize: 24), for: .normal)
        likeButton.tintColor = BearyColors.gray
        likeButton.setTitleColor(BearyColors.gray, for: .normal)
        BearyIconMotion.animateIconScale(on: likeButton, to: 0.8)
    }

    private func updateBookmarkButton() {
        let bookmarked = currentEntry?.bookmarkedByMe ?? false
        let bookmarkImage = BearyFeedIconCache.image(named: bookmarked ? "icon_bookmark_fill" : "icon_bookmark", pointSize: 24) ?? BearyFeedIconCache.image(named: "icon_bookmark", pointSize: 24)
        bookmarkButton.setImage(bookmarkImage, for: .normal)
        bookmarkButton.tintColor = bookmarked ? BearyColors.bookmarkGold : BearyColors.gray
        bookmarkButton.setTitleColor(bookmarked ? BearyColors.bookmarkGold : BearyColors.gray, for: .normal)
        // L-03：收藏数统一为图标＋数字（时间线同款；0 隐藏数字、只留图标，点赞同款口径）。
        let bookmarkCount = currentEntry?.bookmarkCount ?? 0
        let imageWidth = bookmarkImage?.size.width ?? 24
        if bookmarkCount <= 0 {
            setBookmarkTitle(nil, width: imageWidth)
        } else {
            let titleText = "\(bookmarkCount)"
            let titleWidth = ceil((titleText as NSString).size(withAttributes: [NSAttributedString.Key.font: bookmarkButton.titleLabel?.font ?? BearyDynamicType.tabularDigitsFont(ofSize: 14)]).width)
            setBookmarkTitle(titleText, width: imageWidth + 6 + titleWidth)
        }
        refreshActionAccessibility()
    }

    /// 作者本人判定（现行口径复用，不新造：isMine 为 true，或 authorId == 当前登录用户 id；
    /// 详情 BearyDetailViewController.init 与本文件引用卡 viewerIsAuthor 同款 OR 口径）。
    private func isEntryAuthor(_ entry: Entry) -> Bool {
        if entry.isMine == true { return true }
        if let aid = entry.authorId, let uid = SessionManager.shared.currentUser?.id { return aid == uid }
        return false
    }

    /// 2026-10-31 私密自互动口径：点赞／收藏门控为“有效公开 或 作者本人”（详情同口径）；
    /// 分享不动，仍仅有效公开才有。注意：后端目前仍以 published=1 拦私密互动（见 PR 说明），
    /// 作者私密点赞／收藏的服务端请求仍会 404 并走既有失败回滚，本处只改 App 侧放行。
    /// F7/F8（首页模式）：首页与详情互动门控统一为上述口径。
    private func updateActionInteractivity() {
        // 审计 P0-4：有效态门控（过期限时篇不放行点赞/收藏/分享；作者本人例外只放行点赞/收藏）。
        // 2026-10-29 及时性口径：在途请求不再禁用按钮——快连点每次都必须立即
        // 落地，防重入只靠代次守卫，不靠按钮禁用。
        let publicOK = currentEntry.map(BearyEphemeral.isEffectivelyPublic) ?? false
        let interactOK = publicOK || (currentEntry.map(isEntryAuthor) ?? false)
        likeButton.isEnabled = interactOK
        bookmarkButton.isEnabled = interactOK
        likeButton.alpha = interactOK ? 1.0 : 0.4
        bookmarkButton.alpha = interactOK ? 1.0 : 0.4
        // 网页口径：shBtn 仅 is_public 时输出——非公开卡直接没有分享钮（不禁用占位）。
        shareButton.isHidden = publicOK == false
        shareSlotSpacer.isHidden = !shareButton.isHidden
    }

    /// 拒绝动效（首页模式；网页 .deny shakeX .4s 同口径）：左右小幅抖动，reduced-motion 时跳过。
    /// 可见性切换失败的拒绝动效：摇头 + warning 震动（playDenyShake 内含），
    /// 控制器回滚本地态后调用，toast 由控制器发。
    func playPublishDenyShake() {
        playDenyShake(on: moreButton)
    }

    /// 审计 P2-23：个人页控制器侧门控拒绝动效（与详情页同口径：摇头＋warning 震动）。
    func playLikeDenyShake() {
        playDenyShake(on: likeButton)
    }

    func playBookmarkDenyShake() {
        playDenyShake(on: bookmarkButton)
    }

    private func playDenyShake(on button: UIButton) {
        // 拒绝震动不拿减动效门控：减动效只跳过视觉抖动，震动照常给。
        BearyIconMotion.playDenyShake(on: button, key: "bearyDenyShake")
    }

    /// 2026-10-31 卡片 ⋯ 显隐（时间线风格）：本人卡或他人公开卡显，其余藏；
    /// 头行右缩进恒 −16，⋯ 留位走标题行末 titleMoreSpacer。
    func refreshPublishRow() {
        refreshMoreRow()
    }
    /// 限时卡渲染（2026-11-19 预览定版；2026-11-29 Li 定改版）：限时篇（存活或
    /// 已到期）正文包虚线气泡、倒计时贴收藏右边、作者行只挂到期“私密”pill
    /// （存活期不再挂“限时”pill）；其余一律按普通卡。
    /// 2026-10-31 107 真机报：首页限时篇下方没有分割线。旧口径是存活期
    /// “底线藏（边框代之）”，即 separatorView.isHidden = live，导致限时篇
    /// 下方与下一篇之间无实线。修法：首页模式（.feed）存活期底线也显，
    /// 与普通篇一致（0.5pt、BearyColors.line、贴 cell 底、全宽）；个人主页
    /// 模式保持旧口径不动（存活期限时篇藏底线但高仍 1）。
    private func refreshEphemeralState(entry: Entry) {
        let hasEphemeral = entry.ephemeralUntil != nil
        let live = BearyEphemeral.isLive(entry)
        // pill：只有到期的限时篇才显“私密”（深蓝实线边）；存活期不再挂“限时”
        // pill（2026-11-29 Li 定），其余不显。
        if hasEphemeral, !live {
            limitedPillView.isHidden = false
            limitedPillView.configure(text: NSLocalizedString("visibility.private", comment: ""), expired: true)
        } else {
            limitedPillView.isHidden = true
        }
        // 气泡＋倒计时：限时篇（存活或到期）才显；其余按普通卡。
        if hasEphemeral, let until = entry.ephemeralUntil {
            moveTextIntoLimitedBubble()
            let state = BearyEphemeral.countdownState(until: until)
            limitedBubbleView.apply(state: state)
            limitedBubbleView.isHidden = false
            limitedBubbleWrapView.isHidden = false
            limitedCountdownIconView.isHidden = false
            limitedCountdownIconView.tintColor = BearyEphemeral.countdownColor(for: state)
            limitedCountdownLabel.isHidden = false
            limitedCountdownLabel.text = BearyEphemeral.countdownText(until: until)
            limitedCountdownLabel.textColor = BearyEphemeral.countdownColor(for: state)
            limitedCountdownState = state
            // 操作行三处间距均分（2026-11-30 Li 定）：点赞—收藏、收藏—图标、
            // 图标—倒计时一律 BearySpace.xxl（24）；倒计时—spacer 仍留 24
            //（热区不交，同原口径算法）。
            actionStack.setCustomSpacing(BearySpace.xxl, after: likeButton)
            actionStack.setCustomSpacing(BearySpace.xxl, after: bookmarkButton)
            actionStack.setCustomSpacing(BearySpace.xxl, after: limitedCountdownIconView)
            actionStack.setCustomSpacing(BearySpace.xxl, after: limitedCountdownLabel)
            if live { startLimitedCountdownTimer() } else { stopLimitedCountdownTimer() }
        } else {
            moveTextOutOfLimitedBubble()
            limitedBubbleView.isHidden = true
            limitedBubbleWrapView.isHidden = true
            limitedCountdownIconView.isHidden = true
            limitedCountdownLabel.isHidden = true
            limitedCountdownLabel.text = nil
            limitedCountdownState = nil
            actionStack.setCustomSpacing(BearySpace.xxl, after: likeButton)
            // 限时态改过的收藏后间距复位：倒计时藏起后，收藏—spacer 回默认 16。
            actionStack.setCustomSpacing(BearySpace.lg, after: bookmarkButton)
            stopLimitedCountdownTimer()
        }
        // 个人页最后一篇后接“更多日记”行时底线整段塌掉（高 0 并隐藏），
        // 其余行沿用旧口径（首页存活期限时篇也显底线；个人页存活期限时篇藏底线但高仍 0.5）。
        separatorView.isHidden = ((cardMode == .feed) ? false : live) || suppressBottomSeparator
        separatorHeightConstraint?.constant = suppressBottomSeparator ? 0 : 0.5
        refreshVisibilityIcon(entry: entry)
        setNeedsLayout()
    }

    /// 本人个人页可见性图标（2026-11-30 Li 定）：只在 profileShowsVisibilityIcon
    ///（个人页容器按 isOwnProfile 置）时画；公开不画，到期转私密的限时篇已有
    /// “私密”pill、不再重复标。挂在 refreshEphemeralState 末尾：configure 两路
    /// 与倒计时档位跃迁都走这里，限时到期时图标随整组重算自动撤下。
    private func refreshVisibilityIcon(entry: Entry) {
        guard profileShowsVisibilityIcon else { visibilityIconView.isHidden = true; return }
        if entry.ephemeralUntil != nil, BearyEphemeral.isLive(entry) {
            visibilityIconView.image = BearyFeedIconCache.image(named: "icon_clock", pointSize: 13)
            visibilityIconView.isHidden = false
        } else if entry.isFriendsOnly {
            visibilityIconView.image = BearyFeedIconCache.image(named: "icon_friends_lock", pointSize: 13)
            visibilityIconView.isHidden = false
        } else if entry.ephemeralUntil != nil {
            // 已到期限时篇：按私密算，但“私密”pill 已在作者行标出，不再重复标图标。
            visibilityIconView.isHidden = true
        } else if !BearyEphemeral.isEffectivelyPublic(entry) {
            visibilityIconView.image = BearyFeedIconCache.image(named: "icon_lock", pointSize: 13)
            visibilityIconView.isHidden = false
        } else {
            visibilityIconView.isHidden = true
        }
    }

    /// 标题／正文移进气泡内文字栈（幂等）：气泡是正文栈首个 arrangedSubview，
    /// 标题→正文 6 走气泡内栈间距；标题取自头行栈（展示审计 G4-10），正文取自
    /// 正文栈；移出时标题插回头行栈作者行上方、正文插回正文栈首位。
    private func moveTextIntoLimitedBubble() {
        guard !limitedBubbleActive else { return }
        limitedBubbleActive = true
        headerStack.removeArrangedSubview(entryTitleLabel)
        entryTitleLabel.removeFromSuperview()
        bodyStack.removeArrangedSubview(contentLabel)
        contentLabel.removeFromSuperview()
        limitedBubbleView.textStack.addArrangedSubview(entryTitleLabel)
        limitedBubbleView.textStack.addArrangedSubview(contentLabel)
        if limitedBubbleWrapView.superview == nil {
            bodyStack.insertArrangedSubview(limitedBubbleWrapView, at: 0)
        }
        limitedBubbleWrapView.isHidden = false
        limitedBubbleView.isHidden = false
    }

    private func moveTextOutOfLimitedBubble() {
        guard limitedBubbleActive else { return }
        limitedBubbleActive = false
        limitedBubbleView.textStack.removeArrangedSubview(entryTitleLabel)
        entryTitleLabel.removeFromSuperview()
        limitedBubbleView.textStack.removeArrangedSubview(contentLabel)
        contentLabel.removeFromSuperview()
        bodyStack.removeArrangedSubview(limitedBubbleWrapView)
        limitedBubbleWrapView.removeFromSuperview()
        bodyStack.insertArrangedSubview(contentLabel, at: 0)
        // 展示审计 G4-10：标题回头行栈作者行上方（标题→作者行 6 与零高约束
        // 由 updateDiaryStackSpacing 重算）。
        let titleIndex = headerStack.arrangedSubviews.firstIndex(of: titleStack) ?? headerStack.arrangedSubviews.count
        headerStack.insertArrangedSubview(entryTitleLabel, at: titleIndex)
    }

    /// 限时卡正文字号与普通卡一致：16pt（2026-11-29 Li 定；短句 19／长文 16.5 已作废）。
    /// 仅表情放大（2026-11-18 Li 定）叠加其上：1–3 个纯表情时基准字号 ×2，
    /// 显示与量算都走此处，行间距（lineHeight×0.6）跟字号走。
    private var currentBodyFontSize: CGFloat {
        guard let entry = currentEntry else { return 16 }
        let base = BearyEphemeral.bodyFontSize(content: entry.content, limited: entry.ephemeralUntil != nil)
        return BearyText.isEmojiOnlyBodyText(entry.content ?? "") ? base * BearyText.emojiOnlyFontScale : base
    }

    /// 倒计时 1 秒 tick：只在档位跃迁时整组重算（颜色／边框／pill／底线），
    /// 其余只刷倒计时文字；到期跃迁由整组重算落定（定时器随之停）。
    private func startLimitedCountdownTimer() {
        limitedCountdownTimer.start(canStart: window != nil) { [weak self] in self?.limitedCountdownTick() }
    }

    private func stopLimitedCountdownTimer() {
        limitedCountdownTimer.stop()
    }

    private func limitedCountdownTick() {
        guard let entry = currentEntry, let until = entry.ephemeralUntil else {
            stopLimitedCountdownTimer()
            return
        }
        let state = BearyEphemeral.countdownState(until: until)
        if state != limitedCountdownState {
            refreshEphemeralState(entry: entry)
            updateDiaryStackSpacing()
        } else if BearyEphemeral.isLive(entry) {
            let text = BearyEphemeral.countdownText(until: until)
            if limitedCountdownLabel.text != text { limitedCountdownLabel.text = text }
        }
    }

    private func refreshMoreRow() {
        guard let entry = currentEntry else {
            moreButton.isHidden = true
            titleMoreSpacer.isHidden = true
            return
        }
        // ⋯ 常驻条件：本人卡（编辑／修改权限／删除）或他人公开卡（举报）；
        // 他人私密卡无菜单项，钮与垫片同藏，标题行恢复满宽。
        let show = entry.isMine == true || BearyEphemeral.isEffectivelyPublic(entry)
        moreButton.isHidden = !show
        titleMoreSpacer.isHidden = !show
        headerStackTrailingConstraint?.constant = -16
    }

    @objc private func moreTapped() {
        guard let entry = currentEntry else { return }
        onMoreRequested?(entry, moreButton)
    }

    /// 互动就地同步（首页模式，卡顿批）：只改点赞/收藏/回应三处控件，不重建图片/
    /// 正文/引用、不重算行高。控制器同步（跨页回传）与自家回包共用：
    /// 与当前显示相等时跳过——自家回包不再打断正在播的点赞爆点与 chip-in；
    /// 回应先按已显示顺序合并回包（见 BearyEmoteOrder），再判等；
    /// 不可见行不调用（模型已由控制器改好，滑回显示时 configure 自然取新值）。
    func syncInteraction(entryId: String, likeCount: Int?, likedByMe: Bool?, bookmarkedByMe: Bool?, emotes: [EmoteCount]?) {
        guard cellEntryId == entryId else { return }
        var likeChanged = false
        if let v = likeCount, v != (currentEntry?.likeCount ?? 0) {
            currentEntry?.likeCount = v
            likeChanged = true
        }
        if let v = likedByMe, v != (currentEntry?.likedByMe ?? false) {
            currentEntry?.likedByMe = v
            likeChanged = true
        }
        if likeChanged { updateLikeButton() }
        // 控制器经服务端全副本同步的值即确认态：快连点下失败回滚滚到这里，
        // 不滚到控制器旧模型或本次点按前的中间态。
        if let v = likedByMe {
            likeState.adopt(BearyLikeState(liked: v, count: currentEntry?.likeCount ?? 0))
        }
        if let v = bookmarkedByMe {
            bookmarkState.adopt(BearyBookmarkState(bookmarked: v, count: currentEntry?.bookmarkCount ?? 0))
        }
        var bookmarkChanged = false
        if let v = bookmarkedByMe, v != (currentEntry?.bookmarkedByMe ?? false) {
            currentEntry?.bookmarkedByMe = v
            bookmarkChanged = true
        }
        if bookmarkChanged { updateBookmarkButton() }
        if let server = emotes {
            let merged = BearyEmoteOrder.merged(previous: currentEntry?.emotes, server: server)
            if BearyEmoteOrder.signature(merged) != BearyEmoteOrder.signature(currentEntry?.emotes) {
                currentEntry?.emotes = merged
                renderEmotes()
            }
        }
    }

    /// 互动就地同步（个人主页模式，卡顿批）：只改点赞/收藏/回应三处与按钮启用态，
    /// 不重建图片/引用/正文、不重算行高。点赞/收藏恒按 entry 重绘
    /// （失败复原靠它把按下预览刷回原态）；回应只在显示签名变化时
    /// 重绘 chip 行（签名相等即跳过，避免无谓重启播放器）。
    /// 调用方保证先改模型再调本方法；行不可见时控制器不调（模型已改，
    /// 滑回显示时 configure 自然取新值）。
    func syncInteraction(entry: Entry, interactionDisabled: Bool, animatedEmoteLayout: Bool = false) {
        guard cellEntryId == entry.id else { return }
        currentEntry = entry
        cellLikedByMe = entry.likedByMe ?? false
        cellLikeCount = entry.likeCount ?? 0
        applyLikeButtonState(liked: cellLikedByMe, count: cellLikeCount)
        cellBookmarkedByMe = entry.bookmarkedByMe ?? false
        applyProfileBookmarkState(bookmarked: cellBookmarkedByMe)
        likeButton.isEnabled = !interactionDisabled
        bookmarkButton.isEnabled = !interactionDisabled
        shareButton.isEnabled = !interactionDisabled
        // 2026-10-29 100 包反馈第 4 项根因 B：就地同步此前不跟可见性走——
        // 个人页原地翻公开/私密后，分享钮显隐仍停在旧态（私密→公开仍藏、
        // 公开→私密仍显），失败回滚后文案也停在目标态（⋯ 菜单内无文案态可停）。
        // 此处按新 entry 的有效态同步两处（与 profile configure 同款口径；
        // 控制器失败回滚同样走本方法，文案随之回到原态）。
        shareButton.isHidden = BearyEphemeral.isEffectivelyPublic(entry) == false
        shareSlotSpacer.isHidden = !shareButton.isHidden
        refreshMoreRow()
        // 批 E 补漏：就地同步此前不刷位置行——可见行经本方法同步新模型
        // （如详情编辑回传带定位的 entry）后，位置行仍停在旧 configure 态，
        // 直到整行重配才变；此处与 configure 同款刷新，nil 即隐藏不留空行。
        refreshLocationRow(entry: entry)
        profileDisabled = interactionDisabled
        let candidate = BearyEmoteOrder.signature((entry.emotes ?? []).sorted { ($0.count ?? 0) > ($1.count ?? 0) }.filter { ($0.emote ?? "").isEmpty == false })
        if candidate != cellEmoteSignature {
            renderEmotes(animatedLayout: animatedEmoteLayout)
        } else {
            // A1：签名未变时就地同步也须走同一公开门控，否则会把
            // updateEmoteInteractivity 置灰/禁用的 chip 重新放行。
            updateEmoteInteractivity()
        }
    }

    /// 卡顿批：就地同步后直接对同 cell 补弹（不再 reload 换 cell）。
    func playBookmarkPop() {
        BearyIconMotion.playBookmarkPop(on: bookmarkButton)
    }

    /// 收藏变橙时炸星星（只在变橙时调；取消收藏不调）。
    func playBookmarkBurst() {
        BearyBurstParticles.burstStar(from: bookmarkButton)
    }

    /// 点赞爆点（Li 2026-10-27 新规格）：与填色同起，点按确认时播；
    /// 取消点赞不调用（取消时由调用方清在飞微粒）。
    func playLikeBurst() {
        BearyIconMotion.playLikeBurst(on: likeButton)
        BearyBurstParticles.burstLike(from: likeButton)
    }

    /// 清掉在飞的炸开微粒（取消点赞时，屏幕只反映最新点按态）。
    func clearLikeBurst() {
        BearyIconMotion.clearLikeBurst(on: likeButton)
        BearyBurstParticles.clear(from: likeButton)
    }

    // MARK: - 交互

    /// F1：点图进查看器（带下标）；正文点按走行导航进详情（展开只走「展开全文」钮）。
    /// 重试图标可见时点按只走重试，不进查看器（钮是槽位子视图，父层手势可能同收该点按）。
    @objc private func imageTapped(_ sender: UITapGestureRecognizer) {
        // 实况长按后的抬手点按：压住一次，不进灯箱（覆盖层在长按 began 时
        // 已置 3 秒窗，ended 后又延 0.35 秒；窗外点按照常进灯箱）。
        let tappedIndex = sender.view?.tag ?? -1
        if tappedIndex >= 0, tappedIndex < imageSlotLiveViews.count,
           let until = imageSlotLiveViews[tappedIndex].suppressTapUntil, until > Date() {
            return
        }
        if cardMode == .feed {
            if let iv = sender.view as? UIImageView,
               iv.subviews.contains(where: { ($0 as? BearyFeedRetryButton)?.isHidden == false }) {
                return
            }
            let index = sender.view?.tag ?? 0
            if index < 0 || index >= currentImageKeys.count { return }
            onImageTapped?(index, sender.view.map { $0.convert($0.bounds, to: nil) }, (sender.view as? UIImageView)?.image)
            return
        }
        // N7 主页图片条点按：下标取自槽位 tag，keys 为 configure 存下的本条图 key；
        // 手势截获此次点按，行点按进详情（didSelectRowAt）不再触发（时间线／首页同款守卫）；
        // 卡片其他区域无手势，仍走 didSelectRowAt 进详情。
        let index = sender.view?.tag ?? 0
        guard index >= 0, index < currentImageKeys.count else { return }
        onTapImages?(currentImageKeys, index, sender.view.map { $0.convert($0.bounds, to: nil) }, (sender.view as? UIImageView)?.image)
    }

    /// 按压反馈（预览 v3 定版：按下 0.95 / 0.1s、松手弹簧 1.03 → 0.99 → 1 / motion.micro 0.18s，
    /// 走按钮层，与共用按压路径同款核心；震动仍由各点按流程自理，不在此补）。
    @objc private func iconTouchDown(_ sender: UIButton) {
        BearyIconMotion.pressDownVisual(on: sender)
    }

    @objc private func iconTouchUp(_ sender: UIButton) {
        BearyIconMotion.pressUp(on: sender)
    }

    /// 跟手批：按下即给视觉预态（预取消赞），手指的按压不等抬起；
    /// 首页模式守卫与 likeTapped 完全一致（公开、已登录、非忙碌、有 id），不满足不预览；
    /// 个人主页模式守卫为登录态（原口径）；API 仍只在抬起确认时发。
    @objc private func likePressDown() {
        if cardMode == .profile {
            guard SessionManager.shared.isLoggedIn else { return }
            if cellLikedByMe {
                applyCellPreUnlike()
            }
            // 审计动效组：按下只做视觉预态（按压缩放由 iconTouchDown 给），
            // 震动＋音效移到抬起确认后播（个人页由控制器补，首页由 feedLikeTapped 播），
            // 取消时只复位视觉预态（见 likePressCancelled）；此处先 prepare。
            BearyHaptics.prepareLike()
            likePressPreviewActive = true
            return
        }
        // 及时性口径：按下预览不拿在途请求门控——在途时按下仍按当前
        // （最新点按态）模型给预览，抬起取消时复原到同一模型。
        // 2026-10-31 私密自互动口径：按下预览守卫与抬起确认同款（有效公开 或 作者本人）。
        guard currentEntry.map({ BearyEphemeral.isEffectivelyPublic($0) || isEntryAuthor($0) }) ?? false else { return }
        guard SessionManager.shared.isLoggedIn else { return }
        guard let entryIdValue = cellEntryId, !entryIdValue.isEmpty else { return }
        if currentEntry?.likedByMe == true {
            applyPreUnlike()
        }
        // 审计动效组：按下只做视觉预态（同上），震动＋音效移到抬起确认后播；
        // 此处先 prepare，确认时 likeTap 低延迟。
        BearyHaptics.prepareLike()
        likePressPreviewActive = true
    }

    /// 跟手批：抬起在外或滚动取消时复原按下预览（API 未发，状态一字未动）。
    @objc private func likePressCancelled() {
        guard likePressPreviewActive else { return }
        likePressPreviewActive = false
        if cardMode == .profile {
            if cellLikedByMe {
                likeButton.setImage(BearyFeedIconCache.image(named: "icon_heart_fill", pointSize: 24), for: .normal)
                likeButton.tintColor = BearyColors.likeRed
                likeButton.setTitleColor(BearyColors.destructiveText, for: .normal)
            }
            likeButton.imageView?.transform = .identity
            return
        }
        updateLikeButton()
    }

    @objc private func likeButtonTapped() {
        if cardMode == .profile {
            // 按下没给过预览（极少数触摸直达抬起）才在这里补一次，避免与按下预览重复；
            // 预览本身不随抬起消失，留给控制器 API 回包后的同步复原。
            if likePressPreviewActive == false {
                likePressDown()
            }
            likePressPreviewActive = false
            onLike?()
            return
        }
        self.feedLikeTapped()
    }

    /// F8（首页模式）：点赞——Li 2026-10-27 定全量先行：抬起确认时立即填红色、
    /// 计数 +1，不等服务端；回包后以服务端值为准对齐，成功补爆点（填充已先行，
    /// 不再重播填充淡入）；失败按原模型回滚 + 拒绝动效 + 通用提示。
    /// 取消点赞双向即时（2026-10-29 定版，覆盖 pre-unlike 只改视图旧口径）：
    /// 抬起确认时立即褪色、计数 -1，失败同样回滚。
    /// 离线已排队提示：卡片是 cell，toast 挂自己身上会被裁剪；
    /// 沿响应链找宿主 VC，挂它 view 上（与详情页 toast 同款落点）。
    private func showOfflineQueuedToast() {
        var responder: UIResponder? = self
        while let current = responder {
            if let vc = current as? UIViewController {
                BearyToast.show(in: vc.view, message: NSLocalizedString("offline.toast.queued", comment: ""))
                return
            }
            responder = current.next
        }
    }

    private func feedLikeTapped() {
        // 按下已给过先行反馈时抬起不再重播（否则震动来两次）；
        // 守卫失败时把按下预览复原（按下与抬起之间状态几乎不可能变，纯防御）。
        let hadPressPreview = likePressPreviewActive
        likePressPreviewActive = false
        func restorePressPreview() {
            updateLikeButton()
        }
        guard let entryIdValue = cellEntryId, !entryIdValue.isEmpty else {
            if hadPressPreview { restorePressPreview() }
            return
        }
        if !(currentEntry.map({ BearyEphemeral.isEffectivelyPublic($0) || isEntryAuthor($0) }) ?? false) {
            if hadPressPreview { restorePressPreview() }
            return
        }
        if SessionManager.shared.isLoggedIn == false {
            if hadPressPreview { restorePressPreview() }
            onRequireLogin?()
            return
        }
        // 2026-10-29 及时性口径：快连点不再丢点按——每次点按都立即按本次
        // 点按后的态渲染（填色＋计数点按瞬间就变，不等服务端）；在途请求只
        // 带代次，过期回包直接丢弃，不得覆盖更新的点按态。
        let currentlyLiked = currentEntry?.likedByMe ?? false
        let originalCount = currentEntry?.likeCount ?? 0
        // 审计动效组：按下已改为纯视觉预态，故确认时恒播震动（不再以
        // hadPressPreview 跳过）；hadPressPreview 只用于上方守卫失败时复位视觉。
        // 点赞音随点按立即播（不等回包，网络往返是此前延迟的根因）；
        // 回包成功不再重播，失败只回滚、不补播。
        if currentlyLiked == false {
            BearyHaptics.likeTap()
        } else {
            applyPreUnlike()
            // 取消点赞与点赞对称：确认时同样补一次 likeTap（按下仅 prepare，不双震）。
            BearyHaptics.likeTap()
        }
        let targetLiked = currentlyLiked == false
        if targetLiked {
            // 点赞全量先行（Li 2026-10-27 定）：抬起确认时立即填亮红、计数 +1；
            // 液体炸开与填色同起——点按确认时即播，不再等服务端回包。
            currentEntry?.likedByMe = true
            currentEntry?.likeCount = originalCount + 1
            updateLikeButton()
            playLikeBurst()
        } else {
            // 取消点赞双向即时（2026-10-29 定版）：抬起确认时立即褪色、计数 -1；
            // 按下预览（applyPreUnlike 的空心 + .8）与新模型渲染一致，不闪；
            // 若上一轮炸开微粒还在飞，一并清掉，屏幕只反映最新点按态。
            currentEntry?.likedByMe = false
            currentEntry?.likeCount = max(0, originalCount - 1)
            updateLikeButton()
            clearLikeBurst()
        }
        BearySoundPlayer.play(targetLiked ? .likePop : .unlikeSoft)
        if BearyConnectivity.isOffline && !likeInFlight {
            // 无网且无在途请求：不发请求，意图落盘排队；先行态保留，联网后补发最后一次。
            // 有在途请求时不落盘，只在内存记最新意图，等在途回包时再落盘。
            BearyOfflineOutbox.enqueueLike(entryId: entryIdValue, liked: targetLiked)
            showOfflineQueuedToast()
            return
        }
        // 串行提交（详情页 submitLike 同款）：在途时只记最新意图，不并行发请求。
        if likeInFlight {
            pendingLikeTarget = (entryId: entryIdValue, target: targetLiked)
            return
        }
        submitLike(entryId: entryIdValue, targetLiked: targetLiked)
    }

    /// 发一次点赞写请求（串行：调用前须确认无在途请求）。回包后若期间有
    /// 更新的点按意图，按最新意图再发一次；意图与已确认态相同（两次点按
    /// 互相抵消）时不发，只把界面刷回已确认态。
    private func submitLike(entryId: String, targetLiked: Bool) {
        likeInFlight = true
        let reqSeq = likeState.beginRequest()
        // 超 800ms 未确认才给轻量待定态（图标变淡）；800ms 内回包则延迟
        // 根本没触发过，点按瞬间仍是最终态。
        BearyPendingVisual.begin(for: likeButton)
        BearyAPI.shared.toggleLike(id: entryId, liked: targetLiked) { [weak self] result in
            DispatchQueue.main.async {
                guard let strongSelf = self else { return }
                // 代次守卫：复用换条或已有更新点按时，过期回包直接丢弃；
                // 复用换条时同时清在途标记——新条的点按不再被旧条的在途态拦住。
                guard strongSelf.cellEntryId == entryId, strongSelf.likeState.isCurrent(reqSeq) else {
                    BearyPendingVisual.end(for: strongSelf.likeButton)
                    strongSelf.likeInFlight = false
                    strongSelf.drainPendingLike()
                    return
                }
                strongSelf.likeState.markConfirmed(reqSeq)
                BearyIconMotion.animateIconScale(on: strongSelf.likeButton, to: 1)
                strongSelf.updateActionInteractivity()
                switch result {
                case .success(let resp):
                    let newLiked = resp.liked ?? targetLiked
                    strongSelf.currentEntry?.likedByMe = newLiked
                    if let countValue = resp.count {
                        strongSelf.currentEntry?.likeCount = countValue
                    }
                    strongSelf.likeState.confirm(reqSeq, value: BearyLikeState(liked: newLiked, count: strongSelf.currentEntry?.likeCount ?? 0))
                    strongSelf.updateLikeButton()
                    // 炸开已在点按时播过，成功回包不再重播（否则已填好的爱心
                    // 会再炸一次）；取消点赞不炸。
                    strongSelf.onInteractionChanged?(entryId, strongSelf.currentEntry?.likeCount, newLiked, nil)
                case .failure(let err):
                    if case .network = err {
                        // 在途中断网：意图落盘排队，不回滚，先行态保留；
                        // 有更新的点按意图时落盘该意图（更新的优先），否则落盘在途目标。
                        // 联网后补发最后一次。
                        if let pending = strongSelf.pendingLikeTarget, pending.entryId == entryId {
                            strongSelf.pendingLikeTarget = nil
                            BearyOfflineOutbox.enqueueLike(entryId: pending.entryId, liked: pending.target)
                        } else {
                            BearyOfflineOutbox.enqueueLike(entryId: entryId, liked: targetLiked)
                        }
                        strongSelf.showOfflineQueuedToast()
                        // 结算即结束待定态（意图已落盘排队，本次请求不再补发）。
                        BearyPendingVisual.end(for: strongSelf.likeButton)
                        strongSelf.likeInFlight = false
                        return
                    } else {
                        if case .unauthorized = err {
                            // 401 走登录门：回滚＋登录入口，不复核。
                            strongSelf.currentEntry?.likedByMe = strongSelf.likeState.confirmed.liked
                            strongSelf.currentEntry?.likeCount = strongSelf.likeState.confirmed.count
                            strongSelf.updateLikeButton()
                            // 回滚到未填色：在飞的点赞微粒一并清掉，屏幕只反映最新点按态。
                            strongSelf.clearLikeBurst()
                            strongSelf.onRequireLogin?()
                        } else {
                            // 回滚前复核一次：服务端若已是目标态（回包丢了／别处
                            // 已写），静默保留成功态，不回滚、不提示；否则回滚＋
                            // 原失败反馈。
                            BearyRollbackRefetch.refetch(
                                fetch: { completion in BearyAPI.shared.fetchEntry(id: entryId, completion: completion) },
                                matches: { $0.likedByMe == targetLiked }
                            ) { [weak strongSelf] server in
                                guard let strongSelf = strongSelf,
                                      strongSelf.cellEntryId == entryId,
                                      strongSelf.likeState.isCurrent(reqSeq) else { return }
                                if let server = server {
                                    strongSelf.currentEntry?.likedByMe = server.likedByMe ?? targetLiked
                                    if let count = server.likeCount { strongSelf.currentEntry?.likeCount = count }
                                    strongSelf.likeState.confirm(reqSeq, value: BearyLikeState(liked: strongSelf.currentEntry?.likedByMe ?? targetLiked, count: strongSelf.currentEntry?.likeCount ?? 0))
                                    strongSelf.updateLikeButton()
                                    strongSelf.onInteractionChanged?(entryId, strongSelf.currentEntry?.likeCount, strongSelf.currentEntry?.likedByMe, nil)
                                } else {
                                    // 失败回滚到最后服务端确认态（不是本次点按前的中间态），
                                    // 再走既有失败路径（拒绝动效 + 通用提示），不另起一套。
                                    strongSelf.currentEntry?.likedByMe = strongSelf.likeState.confirmed.liked
                                    strongSelf.currentEntry?.likeCount = strongSelf.likeState.confirmed.count
                                    strongSelf.updateLikeButton()
                                    // 回滚到未填色：在飞的点赞微粒一并清掉，屏幕只反映最新点按态。
                                    strongSelf.clearLikeBurst()
                                    strongSelf.playDenyShake(on: strongSelf.likeButton)
                                    strongSelf.onActionFailed?()
                                }
                            }
                        }
                    }
                }
                // 结算即结束待定态——放在补发之前，补发会重新 begin，
                // 不被本次的 end 取消。
                BearyPendingVisual.end(for: strongSelf.likeButton)
                strongSelf.likeInFlight = false
                strongSelf.drainPendingLike()
            }
        }
    }

    /// 补发在途期间记下的最新点按意图（只属于当前条的才补发；两次点按
    /// 互相抵消时不发，只把界面刷回已确认态；先行反馈已在点按时给过，
    /// 这里只发请求，不重播动效与音效）。
    private func drainPendingLike() {
        guard let pending = pendingLikeTarget, pending.entryId == cellEntryId else {
            pendingLikeTarget = nil
            return
        }
        pendingLikeTarget = nil
        guard let entryId = cellEntryId, !entryId.isEmpty else { return }
        if pending.target != likeState.confirmed.liked {
            submitLike(entryId: entryId, targetLiked: pending.target)
        } else {
            currentEntry?.likedByMe = likeState.confirmed.liked
            currentEntry?.likeCount = likeState.confirmed.count
            updateLikeButton()
        }
    }

    @objc private func bookmarkButtonTapped() {
        if cardMode == .profile {
            onBookmark?()
            return
        }
        self.feedBookmarkTapped()
    }

    /// F8（首页模式）：收藏先行切换、失败回滚 + 拒绝动效；先行期间不再半透明/禁用
    /// （方案一，Li 2026-10-28 定）；2026-10-29 及时性口径：快连点每次都立即
    /// 落地，防重入只靠代次守卫，过期回包直接丢弃。
    /// 成功后以服务端值为准并经控制器全副本同步。
    private func feedBookmarkTapped() {
        guard let entryIdValue = cellEntryId, !entryIdValue.isEmpty else { return }
        if !(currentEntry.map({ BearyEphemeral.isEffectivelyPublic($0) || isEntryAuthor($0) }) ?? false) { return }
        if SessionManager.shared.isLoggedIn == false {
            onRequireLogin?()
            return
        }
        let currentlyBookmarked = currentEntry?.bookmarkedByMe ?? false
        let flipped = currentlyBookmarked == false
        currentEntry?.bookmarkedByMe = flipped
        // L-03：收藏数点赞同款乐观计数（回包失败由确认态滚回，见 submitBookmark）。
        currentEntry?.bookmarkCount = max(0, (currentEntry?.bookmarkCount ?? 0) + (flipped ? 1 : -1))
        updateBookmarkButton()
        if flipped {
            BearyIconMotion.playBookmarkPop(on: bookmarkButton)
            playBookmarkBurst()
        } else {
            // 取消收藏不弹不炸：只清上一轮还在飞的星星。
            BearyBurstParticles.clear(from: bookmarkButton)
        }
        // 收藏音随点按立即播（不等回包）；回包成功不再重播，失败只回滚、不补播。
        // 取消收藏用 deleteSwoosh（2026-11-14 Li 定，不与取消点赞共用 unlikeSoft）。
        BearySoundPlayer.play(flipped ? .bookmarkTick : .deleteSwoosh)
        if BearyConnectivity.isOffline && !bookmarkInFlight {
            // 无网且无在途请求：不发请求，意图落盘排队；先行态保留，联网后补发最后一次。
            // 有在途请求时不落盘，只在内存记最新意图，等在途回包时再落盘。
            BearyOfflineOutbox.enqueueBookmark(entryId: entryIdValue, bookmarked: flipped)
            showOfflineQueuedToast()
            return
        }
        // 串行提交（点赞 submitLike 同款）：在途时只记最新意图，不并行发请求。
        if bookmarkInFlight {
            pendingBookmarkTarget = (entryId: entryIdValue, target: flipped)
            return
        }
        submitBookmark(entryId: entryIdValue, target: flipped)
    }

    /// 发一次收藏写请求（串行：调用前须确认无在途请求；toggle 接口无目标态
    /// 参数，补发时只发一次——从已确认态翻一次即到最新意图态）。
    /// 回包后若期间有更新的点按意图，按最新意图再发一次；意图与已确认态
    /// 相同（两次点按互相抵消）时不发，只把界面刷回已确认态。
    private func submitBookmark(entryId: String, target: Bool) {
        bookmarkInFlight = true
        let reqSeq = bookmarkState.beginRequest()
        BearyPendingVisual.begin(for: bookmarkButton)
        BearyAPI.shared.toggleBookmark(id: entryId) { [weak self] result in
            DispatchQueue.main.async {
                guard let strongSelf = self else { return }
                // 代次守卫：复用换条或已有更新点按时，过期回包直接丢弃；
                // 复用换条时同时清在途标记——新条的点按不再被旧条的在途态拦住。
                guard strongSelf.cellEntryId == entryId, strongSelf.bookmarkState.isCurrent(reqSeq) else {
                    BearyPendingVisual.end(for: strongSelf.bookmarkButton)
                    strongSelf.bookmarkInFlight = false
                    strongSelf.drainPendingBookmark()
                    return
                }
                strongSelf.bookmarkState.markConfirmed(reqSeq)
                switch result {
                case .success(let resp):
                    let newBookmarked = resp.bookmarked ?? target
                    strongSelf.currentEntry?.bookmarkedByMe = newBookmarked
                    strongSelf.bookmarkState.confirm(reqSeq, value: BearyBookmarkState(bookmarked: newBookmarked, count: strongSelf.currentEntry?.bookmarkCount ?? 0))
                    strongSelf.updateBookmarkButton()
                    strongSelf.updateActionInteractivity()
                    strongSelf.onInteractionChanged?(entryId, nil, nil, newBookmarked)
                case .failure(let err):
                    if case .network = err {
                        // 在途中断网：意图落盘排队，不回滚，先行态保留；
                        // 有更新的点按意图时落盘该意图（更新的优先），否则落盘在途目标。
                        // 联网后补发最后一次。
                        if let pending = strongSelf.pendingBookmarkTarget, pending.entryId == entryId {
                            strongSelf.pendingBookmarkTarget = nil
                            BearyOfflineOutbox.enqueueBookmark(entryId: pending.entryId, bookmarked: pending.target)
                        } else {
                            BearyOfflineOutbox.enqueueBookmark(entryId: entryId, bookmarked: target)
                        }
                        strongSelf.showOfflineQueuedToast()
                        // 结算即结束待定态（意图已落盘排队，本次请求不再补发）。
                        BearyPendingVisual.end(for: strongSelf.bookmarkButton)
                        strongSelf.bookmarkInFlight = false
                        return
                    } else {
                        if case .unauthorized = err {
                            // 401 走登录门：回滚＋登录入口，不复核。
                            strongSelf.currentEntry?.bookmarkedByMe = strongSelf.bookmarkState.confirmed.bookmarked
                            strongSelf.currentEntry?.bookmarkCount = strongSelf.bookmarkState.confirmed.count
                            strongSelf.updateBookmarkButton()
                            // 回滚到未填色：在飞的收藏微粒一并清掉。
                            BearyBurstParticles.clear(from: strongSelf.bookmarkButton)
                            strongSelf.updateActionInteractivity()
                            strongSelf.onRequireLogin?()
                        } else {
                            // 回滚前复核一次：服务端若已是目标态（回包丢了／别处
                            // 已写），静默保留成功态，不回滚、不提示；否则回滚＋
                            // 原失败反馈。
                            BearyRollbackRefetch.refetch(
                                fetch: { completion in BearyAPI.shared.fetchEntry(id: entryId, completion: completion) },
                                matches: { $0.bookmarkedByMe == target }
                            ) { [weak strongSelf] server in
                                guard let strongSelf = strongSelf,
                                      strongSelf.cellEntryId == entryId,
                                      strongSelf.bookmarkState.isCurrent(reqSeq) else { return }
                                if let server = server {
                                    strongSelf.currentEntry?.bookmarkedByMe = server.bookmarkedByMe ?? target
                                    strongSelf.currentEntry?.bookmarkCount = server.bookmarkCount ?? strongSelf.currentEntry?.bookmarkCount
                                    strongSelf.bookmarkState.confirm(reqSeq, value: BearyBookmarkState(bookmarked: strongSelf.currentEntry?.bookmarkedByMe ?? target, count: strongSelf.currentEntry?.bookmarkCount ?? 0))
                                    strongSelf.updateBookmarkButton()
                                    strongSelf.updateActionInteractivity()
                                    strongSelf.onInteractionChanged?(entryId, nil, nil, strongSelf.currentEntry?.bookmarkedByMe)
                                } else {
                                    // 失败回滚到最后服务端确认态，再走既有失败路径。
                                    strongSelf.currentEntry?.bookmarkedByMe = strongSelf.bookmarkState.confirmed.bookmarked
                                    strongSelf.currentEntry?.bookmarkCount = strongSelf.bookmarkState.confirmed.count
                                    strongSelf.updateBookmarkButton()
                                    // 回滚到未填色：在飞的收藏微粒一并清掉。
                                    BearyBurstParticles.clear(from: strongSelf.bookmarkButton)
                                    strongSelf.updateActionInteractivity()
                                    strongSelf.playDenyShake(on: strongSelf.bookmarkButton)
                                    strongSelf.onActionFailed?()
                                }
                            }
                        }
                    }
                }
                // 结算即结束待定态——放在补发之前，补发会重新 begin，
                // 不被本次的 end 取消。
                BearyPendingVisual.end(for: strongSelf.bookmarkButton)
                strongSelf.bookmarkInFlight = false
                strongSelf.drainPendingBookmark()
            }
        }
    }

    /// 补发在途期间记下的最新点按意图（只属于当前条的才补发；两次点按
    /// 互相抵消时不发，只把界面刷回已确认态；先行反馈已在点按时给过，
    /// 这里只发请求，不重播动效与音效）。
    private func drainPendingBookmark() {
        guard let pending = pendingBookmarkTarget, pending.entryId == cellEntryId else {
            pendingBookmarkTarget = nil
            return
        }
        pendingBookmarkTarget = nil
        guard let entryId = cellEntryId, !entryId.isEmpty else { return }
        if pending.target != bookmarkState.confirmed.bookmarked {
            submitBookmark(entryId: entryId, target: pending.target)
        } else {
            currentEntry?.bookmarkedByMe = bookmarkState.confirmed.bookmarked
            currentEntry?.bookmarkCount = bookmarkState.confirmed.count
            updateBookmarkButton()
        }
    }

    @objc private func shareButtonTapped() {
        if cardMode == .profile {
            onShare?()
            return
        }
        // 分享用原生分享 sheet（控制器侧 present，payload 见 presentShareSheet）。
        if !(currentEntry.map(BearyEphemeral.isEffectivelyPublic) ?? false) { return }
        if let entryValue = currentEntry {
            onShareRequested?(entryValue)
        }
    }

    // MARK: - 回应行（网页 .emote-row 口径；两页统一流式换行）

    /// 回应行高（首页模式）：flow 实测换行高；行宽取 flow 实测宽，落位前用正文列宽估算。
    /// fixall-cell 5-18（cell 侧）：行高约束只在变化超 0.5pt 时写（原判等保留并
    /// 收紧为 0.5pt 门限，与引用卡同款，防布局抖动反复写约束）。
    /// 注意：height(forWidth:) 与 BearyEmoteFlowView.layoutSubviews 的双份换行
    /// 算法抽取需改 BearyEmoteFlowView.swift，不在本批三个文件内，未动；
    /// 请协调人另派该文件（两处循环除设 frame 外完全一致，抽成同一
    /// layoutItems(forWidth:) 即可，cell 侧调用口径不变）。
    /// 返回本轮是否改写了行高约束（调用方据此决定是否通知控制器重算行高）。
    @discardableResult
    private func updateEmoteRowHeight() -> Bool {
        let width = emoteFlowView.bounds.width > 0 ? emoteFlowView.bounds.width : bodyColumnWidthEstimate()
        let height = emoteFlowView.height(forWidth: width)
        if let current = emoteRowHeightConstraint?.constant, abs(current - height) > 0.5 {
            emoteRowHeightConstraint?.constant = height
            return true
        }
        return false
    }

    /// 回应行高落定通知去重（entryId + 高度）：布局中行高初算与落位宽不一致
    /// 时会变一次，通知控制器重算该行；同一 (entry, 高度) 只通知一次，防
    /// reloadRows → 再布局 → 再通知的循环。
    private var lastEmoteHeightNotified: (entryId: String, height: CGFloat)?

    /// F7：回应 chip 按 count 降序（网页 emoteChipsHtml 同口径）。按 key 取 chip（动画用）。
    /// 查 chipKeys（已建 chip 的紧凑 key 表，与 overlay tag 对齐），不用 currentEmoteList
    /// （空 key 项不建 chip，两表下标会错位）。
    private func chipView(forKey key: String) -> BearyEmoteChipView? {
        guard let index = chipKeys.firstIndex(where: { $0 == key }) else { return nil }
        for sub in emoteFlowView.subviews {
            guard let chip = sub as? BearyEmoteChipView, chip.overlayButton.tag == index else { continue }
            return chip
        }
        return nil
    }

    /// 贴上动效：chip-in 弹入 + 熊图 wiggle（详情页同款口径，网页 chipIn/emoteWiggle）；
    /// reduced-motion 时不动画。
    private func playChipIn(forKey key: String, completion: (() -> Void)? = nil) {
        if UIAccessibility.isReduceMotionEnabled { completion?(); return }
        emoteFlowView.layoutIfNeeded()
        guard let chip = chipView(forKey: key) else { completion?(); return }
        chip.transform = CGAffineTransform(scaleX: 0.4, y: 0.4)
        chip.alpha = 0
        UIView.animateKeyframes(withDuration: BearyMotion.screen, delay: 0, options: [], animations: {
            UIView.addKeyframe(withRelativeStartTime: 0, relativeDuration: 0.6) {
                chip.transform = CGAffineTransform(scaleX: 1.12, y: 1.12)
                chip.alpha = 1
            }
            UIView.addKeyframe(withRelativeStartTime: 0.6, relativeDuration: 0.4) {
                chip.transform = .identity
                chip.alpha = 1
            }
        }, completion: { _ in completion?() })
        if let emoteView = chip.player {
            UIView.animateKeyframes(withDuration: BearyMotion.screen, delay: 0, options: [], animations: {
                UIView.addKeyframe(withRelativeStartTime: 0, relativeDuration: 0.3) {
                    emoteView.transform = CGAffineTransform(rotationAngle: -0.1745).scaledBy(x: 1.3, y: 1.3)
                }
                UIView.addKeyframe(withRelativeStartTime: 0.3, relativeDuration: 0.3) {
                    emoteView.transform = CGAffineTransform(rotationAngle: 0.1396).scaledBy(x: 1.15, y: 1.15)
                }
                UIView.addKeyframe(withRelativeStartTime: 0.6, relativeDuration: 0.4) {
                    emoteView.transform = .identity
                }
            }, completion: nil)
        }
    }

    /// 摘下动效：chip-out 缩没（网页 .chip-out .2s），只播动画、不重绘行；
    /// 离行与否由调用方在 completion 里决定（先行摘下：动画完再离行）。
    /// 减动效或 chip 已不在行时立即调 completion。
    func animateEmoteChipOut(key: String, completion: @escaping () -> Void) {
        if UIAccessibility.isReduceMotionEnabled {
            completion()
            return
        }
        guard let chip = chipView(forKey: key) else {
            completion()
            return
        }
        UIView.animate(withDuration: BearyMotion.micro, animations: {
            chip.transform = CGAffineTransform(scaleX: 0.5, y: 0.5)
            chip.alpha = 0
        }, completion: { _ in completion() })
    }

    /// 贴上动效外部入口（个人页控制器先行反馈用）：与 playChipIn 同款。
    func animateEmoteChipIn(key: String) {
        playChipIn(forKey: key)
    }

    /// 拒绝动效：摇指定 chip（找不到时摇 + 钮；失败回滚用）。
    func shakeEmoteChip(key: String) {
        if let chip = chipView(forKey: key) {
            playDenyShake(on: chip.overlayButton)
        } else {
            shakeEmoteAddButton()
        }
    }

    /// 拒绝动效：摇行末 + 钮（先行贴上失败回滚用）。
    func shakeEmoteAddButton() {
        for sub in emoteFlowView.subviews {
            if let button = sub as? BearyDiaryCardDashedAddButton {
                playDenyShake(on: button)
                return
            }
        }
    }

    /// 回应行统一渲染：count 降序（网页 emoteChipsHtml 同口径），mine 高亮，末尾常驻 + 按钮。
    /// 80 包 B4-1：chip 池化——只把 chip 从 flow 摘下留池，不销毁；本轮未复用
    /// 的池 chip 不再上树（仍留池供下轮）。
    /// 审计第 7 项（收窄后修）：池按表情 key 取，不再按位置下标取。排序变化时
    /// 同一 key 的原节点按新顺序重新上树（只移动位置，不换播放器、不重播开场）；
    /// 计数变化时复用 chip 的 render 只改文字与选中态（同 key 播放器守卫在
    /// BearyEmoteChipView.render 内：已在播不重建，停播才恢复播放）；只有本轮
    /// 新出现的 key 才新建 chip、建新播放器播放入场。tag 仍按本轮排序下标写，
    /// 与 chipKeys / 点选下标对齐（tag 不再等于池下标）。
    /// animatedLayout：用户动作（先行贴/摘、回滚）时 + 钮与已存 chip 随新布局平滑移位
    /// （flow 帧动画，只动位置，不重播已有 chip）；服务端对齐与初始渲染走瞬时。
    private func renderEmotes(animatedLayout: Bool = false) {
        // 自己的日记不显示回应行（所有可见性、所有 cardMode）：回应只能贴给别人的日记。
        if let entry = currentEntry, isEntryAuthor(entry) {
            emoteFlowView.isHidden = true
            return
        }
        let list = (currentEntry?.emotes ?? []).sorted(by: { ($0.count ?? 0) > ($1.count ?? 0) })
        let newSignature = BearyEmoteOrder.signature(list.filter { ($0.emote ?? "").isEmpty == false })
        if cellEmoteSignatureValid && newSignature == cellEmoteSignature {
            // 签名一致：chip 行内容无变化，跳过拆建。连续点按/回包对齐时
            // 第二次渲染若在 0.26s 位移动画中途拆掉在场 chip 再重建，
            // 第一个 chip 就会先消失再出现；此处只刷新互动启用态
            // （busy 等状态可能已变，内容未变），行高与 + 钮均不受影响。
            updateEmoteInteractivity()
            return
        }
        // 卡片重排位移（与详情页 #1415 同款）：记下本轮在场 chip 与 + 钮重排前的中心，
        // 重排落位后对位移者用 transform 平移回旧位再滑到新位（见下 animatedLayout 分支）。
        // 新 chip（本轮刚建）不在此列，入场关键帧自理；复用 chip 以对象为准。
        var reorderPreviousCenters: [ObjectIdentifier: CGPoint] = [:]
        for sub in emoteFlowView.subviews {
            reorderPreviousCenters[ObjectIdentifier(sub)] = sub.center
        }
        for sub in emoteFlowView.subviews {
            sub.removeFromSuperview()
        }
        currentEmoteList = list
        chipKeys = []
        var chipIndex = 0
        var seenKeys = Set<String>()
        for item in list {
            guard let key = item.emote, !key.isEmpty,
                  BearyEmoteKeys.bearFaceKeys.contains(key) else {
                // 个人主页原口径：空 key 不建 chip；首页原口径不设防，此处两页
                // 统一跳过空 key（空 key 的 BearyEmoteView 本就无图可播）。
                // 非熊脸兜底（与详情/回应墙同口径）：库里已清存量非熊脸行，
                // 卡片仍过滤一次，旧缓存里残留的非熊脸也不会再画出来。
                continue
            }
            // 同 key 只留首个：按 key 复用下同一节点不能同时占两个槽位，
            // 否则第二次上树会把第一次的位置挤掉；模型侧本就按 key 去重，
            // 此处只作防重复建 chip 的兜底（详情页同口径）。
            guard seenKeys.insert(key).inserted else { continue }
            let mine = item.mine ?? false
            let count = item.count ?? 0
            chipKeys.append(key)
            let chip: BearyEmoteChipView
            if let reused = emoteChipPoolByKey[key] {
                chip = reused
                // 圆角长方形根治：复用 chip 须先复位 transform（chip-out 残留 0.5
                // 会使 flow 设 frame 时 bounds 翻倍、圆角与内容同缩一半）；
                // alpha 同复位，防 chip-out 残留 0 的 chip 被无入场动画的
                // 渲染路径（计数/排序/服务端对齐）复用后一直不可见。
                // 后续若调用方播 playChipIn，会自行重设起态，不受此次复位影响。
                chip.transform = .identity
                chip.alpha = 1.0
                chip.render(key: key, count: count, mine: mine)
                chip.overlayButton.tag = chipIndex
            } else {
                let made = BearyEmoteChipView()
                made.render(key: key, count: count, mine: mine)
                made.overlayButton.tag = chipIndex
                made.overlayButton.addTarget(self, action: #selector(emoteChipTapped(_:)), for: .touchUpInside)
                made.overlayButton.bearyAddPressFeedback()
                emoteChipPoolByKey[key] = made
                chip = made
            }
            emoteFlowView.addSubview(chip)
            chipIndex += 1
        }
        // 就地同步判等用（个人主页模式）：本轮实际渲染的 chip 签名。
        cellEmoteSignature = newSignature
        cellEmoteSignatureValid = true
        var emoteHeightChanged = false
        if cardMode == .feed {
            let addButton: BearyDiaryCardDashedAddButton
            if let reused = feedAddButton {
                addButton = reused
            } else {
                let made = BearyDiaryCardDashedAddButton.makeEmoteAddButton()
                made.addTarget(self, action: #selector(emoteAddTapped), for: .touchUpInside)
                feedAddButton = made
                addButton = made
            }
            emoteFlowView.addSubview(addButton)
            emoteHeightChanged = updateEmoteRowHeight()
        } else {
            let addButton: BearyDiaryCardDashedAddButton
            if let reused = profileAddButton {
                addButton = reused
            } else {
                let made = BearyDiaryCardDashedAddButton.makeEmoteAddButton()
                made.addTarget(self, action: #selector(emoteAddTapped), for: .touchUpInside)
                profileAddButton = made
                addButton = made
            }
            emoteFlowView.addSubview(addButton)
            emoteHeightChanged = updateEmoteRowHeight()
        }
        updateEmoteInteractivity()
        // 卡片重排位移（与详情页 #1415 同款）：控制器接线后 cell 内原有 flow
        // 位移动画被 batch 回调取代，但 batch（performBatchUpdates(nil)）只动
        // 行高、同行重排时无物可动，且重建是先拆后建、chip 新帧落在动画块外，
        // 所以数量变化引起的重排一直直接跳位。改后：先把 flow 按新顺序落位
        // （行高变化先结算），再把位移的在场 chip／+ 钮用 transform 平移回旧位、
        // 0.26s（§6 normal）滑到新位；只走 transform，不重播已有 chip 的入场
        // 动效；新 chip 入场关键帧不动；减动效、行宽为 0 时直落终值。
        // 行高变化仍走控制器 batch 回调（折叠同款口径），与本位移动画各管一端，
        // 不叠加：落位已在 batch 前结算，batch 内 chip 帧不再变化。
        if animatedLayout, UIAccessibility.isReduceMotionEnabled == false, emoteFlowView.bounds.width > 0 {
            emoteFlowView.layoutIfNeeded()
            var sliding: [UIView] = []
            for sub in emoteFlowView.subviews {
                guard let oldCenter = reorderPreviousCenters[ObjectIdentifier(sub)],
                      sub.transform == .identity else { continue }
                let newCenter = sub.center
                if oldCenter != newCenter {
                    sub.transform = CGAffineTransform(translationX: oldCenter.x - newCenter.x, y: oldCenter.y - newCenter.y)
                    sliding.append(sub)
                }
            }
            if !sliding.isEmpty {
                UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
                    for view in sliding { view.transform = .identity }
                }
            }
            if let batchAnimation = onNeedsEmoteRowAnimation {
                batchAnimation()
            } else {
                emoteFlowView.setNeedsLayout()
                UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.curveEaseOut]) {
                    self.emoteFlowView.layoutIfNeeded()
                }
            }
        } else if emoteHeightChanged, UIAccessibility.isReduceMotionEnabled == false,
                  let entryIdValue = cellEntryId,
                  let settledHeight = emoteRowHeightConstraint?.constant {
            // 非用户动作的渲染（服务端对齐、失败复原）也改了行高：表内缓存行高
            // 仍是旧值，下次批更新才纠正，页面随之无故滑动（位置变化后再点回应
            // 时下滑即此因）。此处异步通知一次，让表立即取新高；复核 entryId
            // 与高度，防复用／又变高后过期通知误触发（个人主页布局通知同款口径）。
            // 异步发：防 configure／reloadRows 的更新块内嵌套批更新。
            // 去重（与个人主页布局通知同款 lastEmoteHeightNotified）：同一
            // (entry, 高度) 只通知一次——离屏行 reloadRows → configure →
            // 复位 0 → 再报 0→H 变化 → 再通知 → 再 reloadRows 是无终止
            // 循环，行高缓存翻转会让内容抖动、顶栏反复滑入滑出（广场抽搐）。
            let key = (entryId: entryIdValue, height: settledHeight)
            if lastEmoteHeightNotified?.entryId != key.entryId || lastEmoteHeightNotified?.height != key.height {
                lastEmoteHeightNotified = key
                DispatchQueue.main.async { [weak self] in
                    guard let self = self, self.cellEntryId == entryIdValue,
                          self.emoteRowHeightConstraint?.constant == settledHeight else { return }
                    self.onNeedsEmoteRowAnimation?()
                }
            }
        }
    }

    /// F7：互动门控与详情一致（首页模式 isPublic == true 才可互动）；先行反馈后
    /// 在途 chip 全量显示（旧 E3-3 pending 0.6 已废止，点赞/收藏同款口径）。
    /// A1（个人主页模式）：照抄首页口径——非公开日记的回应 chip 置灰禁用
    ///（overlay isEnabled=false + chip alpha=0.4），作者本人对自己私密日记
    /// 的回应同样不放行（无 isMine 例外）；“+”钮只控 busy 不按公开态
    /// 禁用/置灰，否则非公开提示（见 emoteAddTapped）无从触发。
    /// 回应点按门（v15）：有效公开篇谁都能贴；仅好友篇只放行互关好友。
    /// 互关态按作者查（静态桶缓存，未知时 refreshEmoteMutualAccessIfNeeded
    /// 发 fetchFollowState 补齐；未知＝fail-closed，不放行）。
    private var canPostEmoteForCurrentEntry: Bool {
        guard let entry = currentEntry else { return false }
        if BearyEphemeral.isEffectivelyPublic(entry) { return true }
        return entry.isFriendsOnly && emoteMutualFriend
    }

    /// 仅好友篇互关态按需补齐：仅好友＋已登录＋非作者时查；其余直接记 false。
    /// 命中静态缓存即落值；未命中发一次 fetchFollowState（API 层在途去重，
    /// 同作者并发只发一条），回包写缓存后若仍是本篇即刷新 chip 启用态。
    /// 调用点在 updateEmoteInteractivity 开头（每次渲染都过一遍，同一篇只查一次）。
    private func refreshEmoteMutualAccessIfNeeded() {
        guard let entry = currentEntry, let entryId = cellEntryId, !entryId.isEmpty else { return }
        guard entry.isFriendsOnly, SessionManager.shared.isLoggedIn, !isEntryAuthor(entry), let authorId = entry.authorId else {
            emoteMutualFriend = false
            emoteMutualCheckEntryId = entryId
            return
        }
        if let cached = Self.emoteMutualAccess(for: authorId) {
            emoteMutualFriend = cached
            emoteMutualCheckEntryId = entryId
            return
        }
        if emoteMutualCheckEntryId == entryId { return }
        emoteMutualCheckEntryId = entryId
        // 先按未知（false）落值，防复用旧篇的互关态串到本篇；回包再纠正。
        emoteMutualFriend = false
        BearyAPI.shared.fetchFollowState(userId: authorId) { [weak self] result in
            DispatchQueue.main.async {
                let mutual: Bool
                if case .success(let state) = result {
                    mutual = (state.mutual ?? false) || ((state.following ?? false) && (state.followedBy ?? false))
                } else {
                    mutual = false
                }
                Self.setEmoteMutualAccess(mutual, for: authorId)
                guard let strongSelf = self, strongSelf.cellEntryId == entryId else { return }
                strongSelf.emoteMutualFriend = mutual
                strongSelf.updateEmoteInteractivity()
            }
        }
    }

    private func updateEmoteInteractivity() {
        // 互关态先补齐（仅好友篇按需查一次；其余直接记 false，不发请求）。
        refreshEmoteMutualAccessIfNeeded()
        if cardMode == .profile {
            // 审计 P0-4：有效态门控（过期限时篇不放行回应；仅好友篇互关好友可贴，v15）。
            let emoteOK = canPostEmoteForCurrentEntry
            for sub in emoteFlowView.subviews {
                if let chip = sub as? BearyEmoteChipView {
                    chip.overlayButton.isEnabled = emoteOK && !profileDisabled
                    sub.alpha = emoteOK ? 1.0 : 0.4
                } else if let button = sub as? UIButton {
                    button.isEnabled = !profileDisabled
                }
            }
            return
        }
        // 审计 P0-4：有效态门控（过期限时篇不放行回应；仅好友篇互关好友可贴，v15）。
        let emoteOK = canPostEmoteForCurrentEntry
        for sub in emoteFlowView.subviews {
            if let button = sub as? UIButton {
                // 回应在途不再禁用 + 钮（点按即意图，由串行提交器排队发送）。
                button.isEnabled = emoteOK
                if emoteOK == false {
                    button.alpha = 0.4
                } else {
                    button.alpha = 1.0
                }
                continue
            }
            guard let chip = sub as? BearyEmoteChipView else { continue }
            let overlay = chip.overlayButton
            // 回应在途不再禁用 chip（点按即意图，由串行提交器排队发送）。
            overlay.isEnabled = emoteOK
            if emoteOK == false {
                sub.alpha = 0.4
            } else {
                sub.alpha = 1.0
            }
        }
    }

    @objc private func emoteChipTapped(_ sender: UIButton) {
        if cardMode == .profile {
            // A1 纵深守卫：chip 不可贴时本已禁用（点按无事件），此处再拦一道，
            // 确保私密日记的回应绝不经本路径转发（含作者本人）。
            if !canPostEmoteForCurrentEntry { return }
            let index = sender.tag
            guard index >= 0, index < chipKeys.count else { return }
            onEmoteTap?(chipKeys[index])
            return
        }
        if !canPostEmoteForCurrentEntry { return }
        if SessionManager.shared.isLoggedIn == false {
            onRequireLogin?()
            return
        }
        let index = sender.tag
        if index < 0 || index >= chipKeys.count { return }
        let tappedKey = chipKeys[index]
        if tappedKey.isEmpty { return }
        chooseEmote(key: tappedKey)
    }

    @objc private func emoteAddTapped() {
        if cardMode == .profile {
            // A1：不可贴回应的卡片点“+”不打开选择器，改走提示回调（控制器弹 toast）
            // 并返回，杜绝旧静默丢弃；可贴卡片原样走 onEmoteAdd。
            if !canPostEmoteForCurrentEntry {
                onEmoteAddNotPublic?()
                return
            }
            onEmoteAdd?()
            return
        }
        if !canPostEmoteForCurrentEntry { return }
        if SessionManager.shared.isLoggedIn == false {
            onRequireLogin?()
            return
        }
        onEmoteAddRequested?()
    }

    /// 首贴面板选定后的入口（首页模式）：按条目 id 校验（面板弹出期间 cell 可能已被复用），
    /// 校验失败静默丢弃；未登录时走 onRequireLogin；140ms 锁只防同一 pick 的
    /// 重复投递（面板双击导致 onPick 连发两次），同 key 在窗内直接丢弃，
    /// 不同 key 是合法意图，放行走串行提交。
    func handleEmoteSheetPick(entryIdValue: String, key: String) {
        if cellEntryId != entryIdValue { return }
        if key.isEmpty { return }
        if emotePickLocked, emotePickLockedKey == key { return }
        if SessionManager.shared.isLoggedIn == false {
            onRequireLogin?()
            return
        }
        emotePickLocked = true
        emotePickLockedKey = key
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) { [weak self] in
            guard let strongSelf = self else { return }
            if strongSelf.emotePickLockedKey == key {
                strongSelf.emotePickLocked = false
                strongSelf.emotePickLockedKey = nil
            }
            if strongSelf.cellEntryId != entryIdValue { return }
            strongSelf.chooseEmote(key: key)
        }
    }

    /// 贴/摘回应的唯一入口（首页模式；chip 与首贴面板共用，多选）：
    /// 同只再点即撤下那只；点自己没贴过的只直接 POST 新增，绝不因点新回应
    /// 而摘掉用户已贴的另一只；只有被点的那只计数变化。
    /// 先行反馈（点赞/收藏同款口径）：贴上立即进场 + 计数 +1，摘下先播退场
    /// 动画再离行，API 在后台跑；成功对齐服务端值，失败回滚 + 拒绝动效。
    /// 串行提交：每次点按都立即按本次点按后的态渲染，在途点按只记最新意图，
    /// 回包后按意图补发；过期回包丢弃。
    private func chooseEmote(key: String) {
        if key.isEmpty { return }
        guard let entryIdValue = cellEntryId, !entryIdValue.isEmpty else { return }
        if !canPostEmoteForCurrentEntry { return }
        if SessionManager.shared.isLoggedIn == false {
            onRequireLogin?()
            return
        }
        var tappedMine = false
        for item in currentEmoteList {
            guard let itemKey = item.emote, !itemKey.isEmpty else { continue }
            if itemKey == key && item.mine == true {
                tappedMine = true
            }
        }
        // 退场动画进行中时模型仍是摘下前的值：同只再点即重新贴上，不再当撤下。
        // （main 已有口径；提交器版按 key 集判断：重贴即取消该只的待摘下标记，
        // 旧退场动画 completion 到达时不再补摘；同只的暂存失败也清掉。）
        let restagingSameKey = emoteStagedRemovals.contains(key)
        if restagingSameKey {
            tappedMine = false
            emoteStagedRemovals.remove(key)
            if emoteDeferredFailure?.key == key { emoteDeferredFailure = nil }
        }
        // 先记意图（在途时只排队，不发请求）；新一发开始即清掉上一发的
        // 暂存失败——新一发的回包会决定最终显示态，旧失败不再单独回滚。
        let decision = emoteSubmitter.tap(key: key, displayedMine: tappedMine)
        if tappedMine {
            // 摘下：先播退场动画再离行；回包到达若动画未完先记结果、
            // 不抢动画中的 chip，动画完再对齐或回滚。
            emoteStagedRemovals.insert(key)
            animateEmoteChipOut(key: key) { [weak self] in
                guard let strongSelf = self, strongSelf.cellEntryId == entryIdValue,
                      strongSelf.emoteStagedRemovals.contains(key) else { return }
                strongSelf.emoteStagedRemovalCompleted(entryIdValue: entryIdValue, key: key)
            }
        } else {
            let optimistic = BearyEmoteOrder.delta((currentEntry?.emotes ?? []), key: key, added: true)
            currentEntry?.emotes = optimistic
            renderEmotes(animatedLayout: true)
            playChipIn(forKey: key)
            onEmoteChanged?(entryIdValue, optimistic)
        }
        if case .send(let seq, let sendKey, let added) = decision {
            emoteDeferredFailure = nil
            postEmoteOnce(key: sendKey, seq: seq, added: added)
        }
    }

    /// 摘下退场动画播完：对当前列表做摘下增量（期间的新点按已在列表里，
    /// 不丢）；行上无其他摘下动画时，再把暂存的失败回滚或按确认态对齐。
    private func emoteStagedRemovalCompleted(entryIdValue: String, key: String) {
        emoteStagedRemovals.remove(key)
        if emoteDeferredFailure == nil {
            let removal = BearyEmoteOrder.delta((currentEntry?.emotes ?? []), key: key, added: false)
            currentEntry?.emotes = removal
            renderEmotes(animatedLayout: true)
            onEmoteChanged?(entryIdValue, removal)
        }
        guard emoteStagedRemovals.isEmpty else { return }
        if let failure = emoteDeferredFailure {
            emoteDeferredFailure = nil
            rollbackEmoteFlight(entryIdValue: entryIdValue, key: failure.key, added: failure.added, unauthorized: failure.unauthorized)
            return
        }
        if emoteSubmitter.isBusy == false {
            alignEmoteFlight(entryIdValue: entryIdValue)
        }
    }

    /// 在途 POST（首页模式）：只发请求与终态处理，先行渲染由 chooseEmote 做。
    /// cell 复用后回包到达时直接丢弃（不碰新条目）。回包经串行提交器：
    /// 有更新意图时补发下一只；收敛时对齐；失败时回滚。对齐／回滚只在
    /// 行上无摘下动画在途时做，否则暂存，等最后一个动画 completion 收尾。
    private func postEmoteOnce(key: String, seq: Int, added: Bool) {
        guard let entryIdValue = cellEntryId, !entryIdValue.isEmpty else { return }
        BearyAPI.shared.postEmote(id: entryIdValue, emote: key) { [weak self] result in
            DispatchQueue.main.async {
                guard let strongSelf = self, strongSelf.cellEntryId == entryIdValue else { return }
                switch strongSelf.emoteSubmitter.response(seq: seq, key: key, result: result.map { $0.emotes }) {
                case .send(let nextSeq, let nextKey, let nextAdded):
                    strongSelf.postEmoteOnce(key: nextKey, seq: nextSeq, added: nextAdded)
                case .settled:
                    if strongSelf.emoteStagedRemovals.isEmpty {
                        strongSelf.alignEmoteFlight(entryIdValue: entryIdValue)
                    }
                case .failed(let unauthorized):
                    if strongSelf.emoteStagedRemovals.isEmpty {
                        strongSelf.rollbackEmoteFlight(entryIdValue: entryIdValue, key: key, added: added, unauthorized: unauthorized)
                    } else {
                        strongSelf.emoteDeferredFailure = (key: key, added: added, unauthorized: unauthorized)
                    }
                case .pending, .stale:
                    break
                }
            }
        }
    }

    /// 成功对齐：服务端值与先行值一致时不动（不重建、不重播已有 chip）；
    /// 不一致时瞬时重绘（非用户动作，不带位移动画）并通知容器。
    /// 表情排序批：回包先按已显示顺序合并（新贴追加末尾），再对齐；
    /// 直接覆盖回包顺序会把刚贴的 count=1 按聚合顺序顶到前面。
    private func alignEmoteFlight(entryIdValue: String) {
        let merged = BearyEmoteOrder.merged(previous: currentEntry?.emotes, server: emoteSubmitter.baseline)
        if BearyEmoteOrder.signature(merged) != BearyEmoteOrder.signature(currentEntry?.emotes) {
            currentEntry?.emotes = merged
            renderEmotes()
            onEmoteChanged?(entryIdValue, merged)
        }
    }

    /// 失败回滚：恢复服务端确认态，再把保留的后来意图重放上去（失败只丢弃
    /// 本次请求的意图，点赞 submitLike 同款），一次渲染；摘下失败时被摘 chip
    /// 带出现动画回来，再补拒绝动效（摇头 + toast）；容器同步回滚值。
    /// 未登录：先行态静默复原，再走登录页（不摇不 toast），不补发。
    private func rollbackEmoteFlight(entryIdValue: String, key: String?, added: Bool, unauthorized: Bool) {
        let restored = emoteSubmitter.rollbackList(displayed: currentEntry?.emotes ?? [])
        let desired = BearyEmoteOrder.merged(previous: restored, server: emoteSubmitter.desiredList())
        currentEntry?.emotes = desired
        renderEmotes(animatedLayout: true)
        if unauthorized {
            onEmoteChanged?(entryIdValue, desired)
            onRequireLogin?()
            return
        }
        if added == false, let backKey = key {
            playChipIn(forKey: backKey)
            shakeEmoteChip(key: backKey)
        } else {
            shakeEmoteAddButton()
        }
        onEmoteFailed?()
        onEmoteChanged?(entryIdValue, desired)
        // 未登录不补发（补发必再 401）；保留的意图随下一次点按发出。
        switch emoteSubmitter.startNextSend() {
        case .send(let seq, let sendKey, let nextAdded):
            postEmoteOnce(key: sendKey, seq: seq, added: nextAdded)
        case .settled, .pending, .failed, .stale:
            break
        }
    }
}

// UITableViewCell 在新 SDK 下已自带 UIGestureRecognizerDelegate 遵循，
    // 故此处不再重复声明协议、方法改 override；行为与 #429 原意一致。
extension BearyDiaryCardCell {
    override func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        // 只放行本图片条捏合与条自身滚动平移的共存：捏合 began 即禁了条的
        // 滚动，故自家平移本就滑不动；外层列表的竖滑若也放行，两指捏合时
        // 手指稍带竖向漂移就会一边捏合一边滚页。先识别意图者胜：捏合先成立
        // 则外层平移失败，竖滑先成立则捏合失败，不再双轨并行。
        // 该 delegate 只挂在捏合手势上，不影响点赞、点图等其他手势。
        return otherGestureRecognizer is UIPanGestureRecognizer
            && otherGestureRecognizer.view === imagesScrollView
    }

    /// 时间线多图卡片捏合优先于外层列表竖滑：落在图片条上的双指捏合，
    /// 要求外层滚动视图的平移等它先失败——捏合一旦成立，外层平移随之失败；
    /// 单指滑动时捏合无从成立，直接放行，不拖慢列表滚动。只认外层滚动视图
    /// 的平移（UITableView 的竖滑），条自身平移仍走上面的共存口径；详情页
    /// 不走这条，不动。两指同向平移（双指滚页）时捏合始终不成立，外层竖滑
    /// 须等手指抬起、捏合失败后才认，是本修法的已知取舍。
    override func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer.view === imagesScrollView,
              otherGestureRecognizer is UIPanGestureRecognizer,
              let otherScrollView = otherGestureRecognizer.view as? UIScrollView,
              otherScrollView !== imagesScrollView,
              gestureRecognizer.numberOfTouches >= 2,
              imageSlots.filter({ !$0.isHidden }).count >= 2 else { return false }
        return true
    }
}

// MARK: - 行高估算（estimatedHeightForRowAt 用）
//
// 背景：三处日记列表（首页/个人页/时间线）都用 automaticDimension + 固定
// estimatedRowHeight（220/220/180），纯文字卡约 150pt、有图卡 400pt+，
// 估算与真实差近 200pt，表在滚动中逐行量出真实高度时 contentSize 不断
// 修正，滚动指示条跳变、reload 后滚动位置漂移。
// 本估算只复刻布局里决定高度的量，不碰真实行高计算：正文用与
// measuredFoldOverflow 同款 boundingRect（diaryBodyFont 16 + 行间距口径），
// 其余按约束与 updateDiaryStackSpacing 的对照表逐项累加。引用卡/回应行等
// 可变行取固定近似值，估算允许几十 pt 的误差，目标是把误差从 200pt 级
// 降下来，不是逐像素复刻。
extension BearyDiaryCardCell {

    /// 正文纯文本高度：与 attributedBody 同款字体 + 行高倍数，只量文字本身，
    /// 不含心情缀尾附件（附件只占末行尾部，可忽略）。
    /// font 为 nil 时按 diaryBodyFont（16）量；时间线行走下面 lineSpacing 口径变体（与 1.75 倍同值）。
    static func estimatedTextHeight(_ text: String, width: CGFloat, lineHeightMultiple: CGFloat, font: UIFont? = nil) -> CGFloat {
        guard !text.isEmpty, width > 0 else { return 0 }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineHeightMultiple = lineHeightMultiple
        paragraph.lineBreakMode = .byCharWrapping
        // L-02：与显示段落同口径（标点避头尾）。
        paragraph.lineBreakStrategy = .pushOut
        let attr = NSAttributedString(string: text, attributes: [
            .font: font ?? BearyDynamicType.diaryBodyFont(),
            .paragraphStyle: paragraph,
        ])
        return attr.boundingRect(
            with: CGSize(width: width, height: CGFloat.greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        ).height
    }

    /// 正文纯文本高度（lineSpacing 口径）：与上面 lineHeightMultiple 版同款，
    /// 只把行高倍数换成行间距离，供时间线行高估算与 configure 内正文段落同口径
    /// （行距 pitch 与 1.75 倍同值，首行顶不垫空白）。
    static func estimatedTextHeight(_ text: String, width: CGFloat, lineSpacing: CGFloat, font: UIFont? = nil) -> CGFloat {
        guard !text.isEmpty, width > 0 else { return 0 }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = lineSpacing
        paragraph.lineBreakMode = .byCharWrapping
        // L-02：与显示段落同口径（标点避头尾）。
        paragraph.lineBreakStrategy = .pushOut
        let attr = NSAttributedString(string: text, attributes: [
            .font: font ?? BearyDynamicType.diaryBodyFont(),
            .paragraphStyle: paragraph,
        ])
        return attr.boundingRect(
            with: CGSize(width: width, height: CGFloat.greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        ).height
    }

    /// 单行高（与 measuredFoldOverflow 同款 "X" 量法，供折叠 6 行封顶用）。
    static func estimatedSingleLineHeight(lineHeightMultiple: CGFloat, font: UIFont? = nil) -> CGFloat {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineHeightMultiple = lineHeightMultiple
        paragraph.lineBreakMode = .byCharWrapping
        // L-02：与显示段落同口径（标点避头尾）。
        paragraph.lineBreakStrategy = .pushOut
        let attr = NSAttributedString(string: "X", attributes: [
            .font: font ?? BearyDynamicType.diaryBodyFont(),
            .paragraphStyle: paragraph,
        ])
        return attr.boundingRect(
            with: CGSize(width: 320, height: CGFloat.greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        ).height
    }

    /// 单行高（lineSpacing 口径）：与上面 lineHeightMultiple 版同款，
    /// 只把行高倍数换成行间距离，供 estimatedCardHeight 与显示同口径
    /// （单行不含行间距离，行 pitch 与 1.6 倍同值，首行顶不垫空白）。
    static func estimatedSingleLineHeight(lineSpacing: CGFloat, font: UIFont? = nil) -> CGFloat {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = lineSpacing
        paragraph.lineBreakMode = .byCharWrapping
        // L-02：与显示段落同口径（标点避头尾）。
        paragraph.lineBreakStrategy = .pushOut
        let attr = NSAttributedString(string: "X", attributes: [
            .font: font ?? BearyDynamicType.diaryBodyFont(),
            .paragraphStyle: paragraph,
        ])
        return attr.boundingRect(
            with: CGSize(width: 320, height: CGFloat.greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        ).height
    }

    /// 卡片行高估算（首页/个人页共用）。正文列宽按约束取：左 68
    /// （16 边距 + 头像 40 + 12 间距）、右 16；行距与卡片一致（lineSpacing 口径）。
    /// 限时卡正文在气泡内（边距 32＋气泡左右内边距 52＝84），列宽同值，不用另算。
    static func estimatedCardHeight(for entry: Entry, mode: BearyDiaryCardMode, expanded: Bool, firstRow: Bool, tableWidth: CGFloat) -> CGFloat {
        let contentWidth = max(0, tableWidth - 84)
        let text = entry.content ?? ""
        // 限时正文字号与普通卡一致（16pt）与仅表情放大（×2）叠加，
        // 与显示（currentBodyFontSize 同口径）同字号量。
        let hasEphemeral = entry.ephemeralUntil != nil
        var bodyFont = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: BearyEphemeral.bodyFontSize(content: text, limited: hasEphemeral)))
        if BearyText.isEmojiOnlyBodyText(text) { bodyFont = bodyFont.withSize(bodyFont.pointSize * BearyText.emojiOnlyFontScale) }
        // 行距与显示同口径：lineSpacing = bodyFont.lineHeight × 0.6，行 pitch 与 1.6 倍同值。
        let lineSpacing = bodyFont.lineHeight * 0.6
        let fullHeight = estimatedTextHeight(text, width: contentWidth, lineSpacing: lineSpacing, font: bodyFont)
        let singleHeight = estimatedSingleLineHeight(lineSpacing: lineSpacing, font: bodyFont)
        // lineSpacing 口径：单行高不含间距，行数须按 (full + spacing) / (single + spacing) 计；
        // 直接 full/single 会把 (n−1) 份间距算进行数（6 行量成 9 行）。
        // 空正文 fullHeight 为 0 时行数记 0（旧公式同值）。
        let lines = singleHeight > 0 && fullHeight > 0 ? Int(ceil((fullHeight + lineSpacing) / (singleHeight + lineSpacing) - 0.01)) : 0
        // 与 measuredFoldOverflow 同口径：只按行数判定折叠（展示审计 G4-07，
        // 300 字前置门槛已去掉，短文超 6 行也折叠）。
        let overflow = lines > 6
        var textHeight = fullHeight
        if overflow && !expanded { textHeight = CGFloat(6) * singleHeight + CGFloat(5) * lineSpacing }  // 6 行显示高 = 6 × 单行高 + 5 份行间距离（lineSpacing 口径，单行不含间距）

        let imageKeys = (entry.images ?? []).filter { !$0.isEmpty && !BearyGIF.isInlineImageKey($0, content: text, title: entry.title ?? "") }
        let hasImages = !imageKeys.isEmpty
        let hasTitle = !(entry.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasQuote = entry.quote != nil || entry.quoteId != nil
        let hasLocation = !(entry.locationName ?? "").isEmpty || !(entry.locationDistrict ?? "").isEmpty
        let hasEmotes = (entry.emotes ?? []).contains { ($0.count ?? 0) > 0 }
        let hasTags = !(entry.tags ?? []).isEmpty

        var height: CGFloat = (mode == .profile && firstRow) ? 30 : 16  // 顶距（个人页首卡 30）
        if mode == .profile && entry.isPinned { height += 25 }          // 置顶行 15 + 间距 10
        height += 40   // 头行（头像 40）
        if (entry.mentionedName ?? "").isEmpty == false { height += 21 } // @ 行 17 + 间距 4
        height += hasEphemeral ? 12 : 6    // 头行→正文（限时卡 12，给气泡尖尖留空）
        if hasTitle { height += 20 + 6 }                                 // 标题行 + 间距
        height += textHeight
        if hasEphemeral { height += 40 }                                // 气泡上下内边距 20 + 20
        if overflow { height += 6 + 20 + 14 } else { height += 14 }      // 折叠钮行 / 正文→下行
        if hasImages { height += BearyImageStrip.height + 12 }                              // 图片条 + 间距
        if imageKeys.count > 3 { height += 32 + 12 }                     // 九宫格入口 + 间距
        if hasQuote { height += 72 + 12 }                                // 引用卡（近似）+ 间距
        if hasLocation { height += 18 + 14 }                             // 位置行 + 间距
        if hasTags { height += 28 + 14 }                                 // 标签行 28 + 标签行→操作行间距 14
        height += 24   // 操作行（图标 24）
        if hasEmotes { height += 12 + 30 }                               // 回应行（近似）+ 间距
        height += 18   // 底线 17 + 1
        return height
    }
}
