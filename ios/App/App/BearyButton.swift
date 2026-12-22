import ObjectiveC
import UIKit

// ===== BearyButton 按钮工厂（B 批）=====
// 四类样式（各页实测形态的归纳口径，见下方各 case 注释；数值即原各页数值，
// 工厂只收敛写法，不改任何一处视觉）：
//  .primaryPill：高 44、圆角 single（12）；柔和灰底（surface2）+ ink 字
//    （2026-11-14 Li 定：纯白／纯黑墨底太突兀，改走 surface2，与心情选择器
//    pill 同款；字仍走 ink，深浅对比都够），或橙底 + onBrand 深墨字
//    （视觉清单第 5 项：橙底前景固定深墨色，不用深色下会变白的 ink；
//    引导/主操作，Onboarding 主钮同款口径）。
//  .secondaryOutline：高 44/36、圆角 single（12）、无外框线，surface2 微明度底 + ink 字
//    （2026-11-14 同上：原 surface1 在深色 sheet 上仍显纯黑，改 surface2）。
//    （搜索页“清空搜索”44/22 同款；36/18 为其紧凑版）。
//  .destructiveOutline：高 36/44、圆角 single（12）、无外框线，红字 + surface2 微明度底。
//  .iconCircleClose：关闭玻璃圆的尺寸档——视觉 40×40（2026-12-11 Li 定
//    返回／关闭玻璃圆，32 放大到 40）、icon_close 24 + ink tint；
//    工厂 closeButton() 返回 BearyGlassButton.navCircle（无 tint 玻璃），
//    本档只留 height 尺寸口径；热区 44×44 由 BearyHit44Button 自动扩。
// 统一规则（2026-12-18 Li 定）：统一的是规则不是定死同高——高度与内容
// 各页各自、随内容和字号自适应长高；共享组件只统一最小高、热区、
// 内边距、拉伸防护。工厂钮出生即自带：最小高 = style.height（下限，
// 不是定高）、上下内边距 sm／左右 lg（紧凑档 md）、纵向 hugging 960
// 防栈余高拉伸、纵向抗压 required 防压扁截字，热区由 BearyHit44Button
// 扩到 44。调用方不再重复下高约束；确需更高下限（如空态 48）传 minimumHeight 或另加更大的最小高，两者取大不冲突。
// 默认字号（调用方可事后改 titleLabel?.font 覆盖）：pill/outline 常规 16 semibold，
// 紧凑 14 semibold（搜索 CTA 同款；U8 起三款均走 scaledFont 不封顶，见 titleFont）；
// 关闭钮文字兜底 15。
// 2026-12-15 Li 定：按钮不要外框线，只靠微明度底分层。工厂钮一律 .custom 类型（UIButton(type:) 工厂
// 方法无法走子类初始化链；Pickers 旧关闭钮是 .system，换工厂后按压反馈仍由调用方的
// bearyAddPressFeedback 提供，行为不变）。
// 部署目标 iOS 15.0、Swift 5.0——只用闭包回调，不用 async/await，不用 if-let 简写。

enum BearyButtonTone: Equatable {
    case ink
    case orange
}

enum BearyButtonSize: Equatable {
    case regular
    case compact
}

enum BearyButtonStyle: Equatable {
    case primaryPill(BearyButtonTone)
    case secondaryOutline(BearyButtonSize)
    case destructiveOutline(BearyButtonSize)
    case iconCircleClose
    /// large 主钮档（审查批3条58/61）：欢迎邮箱钮／引导主钮现行 56 高
    /// ink 底 bg 字（与 primaryPill(.ink) 的 surface2 底不同，单列一档保现值）。
    case heroInk
    /// large 次钮档（审查批3条58）：欢迎 Google／Passkey 小胶囊现行 52 高
    /// surface2 底 ink 字。Apple 官方钮守品牌规范，不走本档。
    case heroSurface

    /// 调用方下高约束时取本值；关闭钮取 40（视觉），热区由父类扩到 44。
    var height: CGFloat {
        switch self {
        case .primaryPill:
            return 44
        case .secondaryOutline(let size):
            return size == .regular ? 44 : 36
        case .destructiveOutline(let size):
            return size == .regular ? 44 : 36
        case .iconCircleClose:
            return 40
        case .heroInk:
            return 56
        case .heroSurface:
            return 52
        }
    }

    var cornerRadius: CGFloat {
        switch self {
        case .primaryPill:
            return BearyCorners.single
        case .secondaryOutline(let size):
            return BearyCorners.single
        case .destructiveOutline(let size):
            return BearyCorners.single
        case .iconCircleClose:
            return 20
        case .heroInk, .heroSurface:
            return BearyCorners.single
        }
    }

    /// 默认标题字号（紧凑 14 / 常规 16，与搜索 CTA / 通知弹窗主副钮同款）。
    /// U8：primaryPill、secondaryOutline、destructiveOutline 三款一律走
    /// scaledFont 跟随系统字号，不再封顶 20pt；基准字号不变（常规 16 / 紧凑 14），
    /// 不自定新字号数值。iconCircleClose 例外不动（此前已是 scaledFont 15）。
    var titleFont: UIFont {
        switch self {
        case .primaryPill:
            return BearyDynamicType.buttonFont()
        case .secondaryOutline(let size):
            if size == .compact {
                return BearyDynamicType.buttonCompactFont()
            }
            return BearyDynamicType.buttonFont()
        case .destructiveOutline(let size):
            if size == .compact {
                return BearyDynamicType.buttonCompactFont()
            }
            return BearyDynamicType.buttonFont()
        case .iconCircleClose:
            return BearyDynamicType.secondaryFont()
        case .heroInk, .heroSurface:
            return BearyDynamicType.buttonFont()
        }
    }
}

class BearyButton: BearyHit44Button {

    let style: BearyButtonStyle

    /// 投票选中态（仅许愿墙两票钮经 applyVoteSelected 设定后非 nil；其余工厂钮恒 nil，
    /// refreshChrome 仍走原样式边框，不受影响）。
    private var voteSelected: Bool?

    init(style: BearyButtonStyle, minimumHeight: CGFloat? = nil) {
        self.style = style
        super.init(frame: .zero)
        self.applyStyle()
        self.bearyApplyUnifiedButtonRules(minimumHeight: minimumHeight ?? style.height)
        // 按压反馈工厂自带（不再靠调用方记着补挂，漏补即无反馈）；
        // bearyAddPressFeedback 自带防双挂，调用方旧补挂无害。
        self.bearyAddPressFeedback()
    }

    required init?(coder: NSCoder) {
        self.style = .secondaryOutline(.regular)
        super.init(coder: coder)
        self.applyStyle()
        self.bearyApplyUnifiedButtonRules(minimumHeight: style.height)
        self.bearyAddPressFeedback()
    }

    /// 快捷构造：带标题的工厂钮（标题仍可事后改 setTitle 覆盖）。
    static func make(style: BearyButtonStyle, title: String) -> BearyButton {
        let button = BearyButton(style: style)
        button.setTitle(title, for: .normal)
        return button
    }

    /// 快捷构造：关闭玻璃圆（无 tint 玻璃 40 圆钮 + icon_close 24；资产缺失时“✕”文字兜底）。
    /// 关闭口径（2026-11-04 定，2026-12-11 改玻璃圆）：全屏页左上角左箭头返回、
    /// 整页任务页右上角叉叉关闭、底部弹窗无关闭钮；本圆钮用于整页右上角关闭
    /// （灯箱全屏页借用本钮换 icon_back 左上返回，尺寸同走 40）。
    static func closeButton() -> BearyGlassButton {
        let button = BearyGlassButton.navCircle(type: .custom)
        button.tintColor = BearyColors.ink
        button.accessibilityLabel = NSLocalizedString("common.close", comment: "")
        if let closeImage = BearyIconImages.image(named: "icon_close", pointSize: 24) {
            button.setImage(closeImage, for: .normal)
        } else {
            // 资产缺失时文字兜底，保证关闭入口永在（与旧工厂同口径）。
            button.setTitle("✕", for: .normal)
            button.setTitleColor(BearyColors.ink, for: .normal)
            button.titleLabel?.font = BearyButtonStyle.iconCircleClose.titleFont
            button.titleLabel?.adjustsFontForContentSizeCategory = true
        }
        return button
    }

    /// 重试类描边 pill 唯一档：常规描边款（44 高 / 圆角 12 / 14 semibold）。
    /// 搜索页两处重试钮共用本工厂，不再各写一套尺寸。
    /// 重试两档（ChatGPT 界面清单第 5 件：跨页分裂收敛，两档并存、不强行统一成一种）：
    ///  行内档 retryInline()：卡片行内失败态——无边框/无底色、ink 字、14 bold、左对齐
    ///    （原设置子页两处手写规格原样收进工厂；沿原写法用固定 14 bold，不走
    ///    cappedFont/scaledFont，与原视觉逐字一致；热区仍由 BearyHit44Button 扩到 44pt）。
    ///  整页档 retryPage()：整页/尾行失败态——即 retryPageStyle（secondaryOutline(.regular)：
    ///    44 高/圆角 12/1pt line 边框 + surface1 底 + ink 字、14 semibold；左右内边距 20
    ///    由调用方下，工厂只定底色/字色/边框/圆角/字号）。
    ///  两档只定视觉；target/回调/启用条件一律由调用方下，工厂不动行为语义。
    static let retryPageStyle: BearyButtonStyle = .secondaryOutline(.regular)

    /// 行内重试：行内文字钮（设置子页失败行用）。审查批3-34 参数化：
    /// 标题／字号／字色／对齐可传，默认值即原固定规格（“重试”、墨、
    /// sectionTitleFont 14 bold、左对齐），既有调用视觉不变；各页手写
    /// 变体（13 灰／15 灰／13 墨等）传原值收编，不强行统一成一档。
    static func retryInline(title: String = NSLocalizedString("common.retry", comment: ""),
                            font: UIFont = BearyDynamicType.sectionTitleFont(),
                            color: UIColor = BearyColors.ink,
                            alignment: UIControl.ContentHorizontalAlignment = .left) -> BearyHit44Button {
        let button = BearyHit44Button(type: .system)
        configureRetryInline(button, title: title, font: font, color: color, alignment: alignment)
        return button
    }

    /// 给既有存储属性钮套行内重试规格（评论／标签页的重试钮是存储属性，
    /// 不能换构造时走本入口；与 retryInline 同一份配置，不另写一套）。
    static func configureRetryInline(_ button: UIButton, title: String, font: UIFont, color: UIColor,
                                     alignment: UIControl.ContentHorizontalAlignment = .left) {
        button.translatesAutoresizingMaskIntoConstraints = false
        button.setTitle(title, for: .normal)
        button.setTitleColor(color, for: .normal)
        button.titleLabel?.font = font
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.contentHorizontalAlignment = alignment
        button.bearyApplyUnifiedButtonRules(minimumHeight: BearyHit44.minSize)
    }

    /// 审查批3-43：破坏性行内文字动作（快照列表头「清空快照」原手写：
    /// 图标 16＋16 semibold＋破坏色＋image insets -4/+4）。与
    /// destructiveOutline 的带边框 pill 形态不同，此为无边框文字档；
    /// 高度约束与 target 仍归调用方。数值与原写法逐项一致。
    static func destructiveInline(title: String, iconName: String) -> BearyHit44Button {
        let button = BearyHit44Button(type: .system)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.setImage(BearyIconImages.image(named: iconName, pointSize: 16), for: .normal)
        button.setTitle(title, for: .normal)
        button.titleLabel?.font = BearyDynamicType.buttonFont()
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.setTitleColor(BearyColors.destructiveText, for: .normal)
        button.tintColor = BearyColors.destructiveText
        button.imageEdgeInsets = UIEdgeInsets(top: 0, left: -4, bottom: 0, right: 4) // beary-lint: allow（快照清空钮原值）
        button.bearyApplyUnifiedButtonRules(minimumHeight: BearyHit44.minSize)
        button.bearyAddPressFeedback()
        return button
    }

    // audit batch3 H: inline text button (wish-wall expand spec, unchanged values)
    static func inlineText() -> BearyHit44Button {
        let button = BearyHit44Button(type: .system)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.titleLabel?.font = BearyDynamicType.secondarySemiboldFont()
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.setTitleColor(BearyColors.ink, for: .normal)
        button.contentHorizontalAlignment = .left
        button.bearyApplyUnifiedButtonRules(minimumHeight: BearyHit44.minSize)
        return button
    }

    // audit batch3 H: hero primary (onboarding/welcome spec, unchanged values)
    static func heroButton() -> BearyHit44Button {
        let button = BearyHit44Button(type: .system)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.backgroundColor = BearyColors.ink
        button.setTitleColor(BearyColors.bg, for: .normal)
        button.setTitleColor(BearyColors.bg, for: .highlighted)
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.layer.cornerRadius = BearyCorners.single
        button.contentEdgeInsets = UIEdgeInsets(top: BearySpace.sm, left: BearySpace.lg, bottom: BearySpace.sm, right: BearySpace.lg)
        button.bearyApplyUnifiedButtonRules(minimumHeight: BearyButtonStyle.heroInk.height)
        return button
    }

    /// 紧凑清除钮：与主搜索清除钮同款 26 圆 surface2 底＋icon_close 13 灰，
    /// 热区由 BearyHit44Button 扩到 44。调用方须给 26×26 视觉框。
    static func compactPlainClear() -> BearyHit44Button {
        let button = BearyHit44Button(type: .system)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.setImage(BearyIconImages.image(named: "icon_close", pointSize: 13), for: .normal)
        button.tintColor = BearyColors.gray
        button.backgroundColor = BearyColors.surface2
        button.layer.cornerRadius = 13 // beary-lint: allow（26 圆半高，与主搜索清除钮同值）
        button.clipsToBounds = true
        return button
    }

    /// 整页重试：与既有 retryPill() 同一规格；retryPill() 保留供时间线/个人主页等
    /// 既有调用方，新写与本次收敛的搜索页走本名，档名即语义。
    static func retryPage() -> BearyButton {
        return BearyButton(style: retryPageStyle)
    }

    static func retryPill() -> BearyButton {
        return BearyButton(style: retryPageStyle)
    }

    /// 小图标钮（审查批3-31）：附件行删除钮同款规格收口——system 型、
    /// 图标点数/色/读屏名由调用方给，44x44 命中框工厂内定；不加按压反馈
    /// （附件行原无反馈，调用方需要时自行 bearyAddPressFeedback）。
    /// 纯图标无文字，44 等边是热区下限本身，不属样式§5 禁的文字钮硬高。
    static func smallIconButton(iconName: String, pointSize: CGFloat, tintColor: UIColor, accessibilityLabel: String) -> UIButton {
        let button = UIButton(type: .system)
        button.setImage(BearyIconImages.image(named: iconName, pointSize: pointSize), for: .normal)
        button.tintColor = tintColor
        button.accessibilityLabel = accessibilityLabel
        button.translatesAutoresizingMaskIntoConstraints = false
        button.widthAnchor.constraint(equalToConstant: 44).isActive = true
        button.heightAnchor.constraint(equalToConstant: 44).isActive = true
        return button
    }

    /// 小文字钮（审查批3-31）：编辑器视频/语音移除钮逐字同款收口——
    /// BearyHit44Button system 型、ink 字、secondaryFont、读屏名同标题；
    /// target 与按压反馈由调用方挂（与原两处一致）。
    static func smallTextButton(title: String) -> BearyHit44Button {
        let button = BearyHit44Button(type: .system)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.setTitle(title, for: .normal)
        button.setTitleColor(BearyColors.ink, for: .normal)
        button.titleLabel?.font = BearyDynamicType.secondaryFont()
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.accessibilityLabel = title
        button.bearyApplyUnifiedButtonRules(minimumHeight: BearyHit44.minSize)
        return button
    }

    /// 投票选中态公共样式（许愿墙赞成/反对钮共用）：选中 = ink 底 + bg 字——bg 与 ink
    /// 恒成反色（深浅下 bg 自动跟随，不写死 .white）；未选中 = surface2 微明度底 + ink 字，无外框线。
    /// 只管投票选中文字/底色；公开 pill 橙色、donePill 绿色不在此方法管辖内，一律不动。
    func applyVoteSelected(_ selected: Bool) {
        voteSelected = selected
        layer.borderWidth = 0
        if selected {
            backgroundColor = BearyColors.ink
            setTitleColor(BearyColors.bg, for: .normal)
        } else {
            backgroundColor = BearyColors.surface2
            setTitleColor(BearyColors.ink, for: .normal)
        }
    }

    private func applyStyle() {
        layer.cornerRadius = style.cornerRadius
        layer.masksToBounds = true
        titleLabel?.font = style.titleFont
        // U8：工厂钮一律跟随系统字号（titleFont 三款走 scaledFont 不封顶；
        // 关闭钮此前已是 scaledFont，不动）；
        // 调用方事后覆写 titleLabel?.font 时须自行重配 scaledFont/cappedFont + 本开关。
        titleLabel?.adjustsFontForContentSizeCategory = true
        // 长标题／大字号换行长高，不单行尾截（钮高走最小高口径）。
        titleLabel?.numberOfLines = 0
        titleLabel?.lineBreakMode = .byWordWrapping
        titleLabel?.textAlignment = .center
        // 统一内边距：上下 sm 让多行标题长高时不贴边，左右 lg（紧凑 md）；
        // 关闭圆钮是定尺寸图标钮，不吃内边距。调用方事后覆写 insets 时
        // 纵向留 sm，不然大字号多行会贴边。
        switch style {
        case .secondaryOutline(.compact), .destructiveOutline(.compact):
            contentEdgeInsets = UIEdgeInsets(top: BearySpace.sm, left: BearySpace.md, bottom: BearySpace.sm, right: BearySpace.md)
        case .iconCircleClose:
            contentEdgeInsets = .zero
        default:
            contentEdgeInsets = UIEdgeInsets(top: BearySpace.sm, left: BearySpace.lg, bottom: BearySpace.sm, right: BearySpace.lg)
        }
        switch style {
        case .primaryPill(let tone):
            layer.borderWidth = 0
            if tone == .ink {
                // 2026-11-14 Li 定：纯白／纯黑墨底太突兀，改 surface2 柔和灰底 + ink 字
                //（深色 ink 字 245 配 surface2 约 14:1、浅色墨字配 surface2 约 17:1）。
                backgroundColor = BearyColors.surface2
                setTitleColor(BearyColors.ink, for: .normal)
                tintColor = BearyColors.ink
            } else {
                // 视觉清单第 5 项：橙底保留，前景固定深墨色 onBrand（不用 ink，
                // ink 深色下变近白、橙底白字对比度不足；onBrand 深浅恒墨色）。
                backgroundColor = BearyColors.orange
                setTitleColor(BearyColors.onBrand, for: .normal)
                tintColor = BearyColors.onBrand
            }
        case .secondaryOutline:
            // 2026-11-14 Li 定：同上，surface1 在深色 sheet 上仍显纯黑，改 surface2。
            backgroundColor = BearyColors.surface2
            setTitleColor(BearyColors.ink, for: .normal)
            tintColor = BearyColors.ink
            layer.borderWidth = 0
        case .destructiveOutline:
            backgroundColor = BearyColors.surface2
            setTitleColor(BearyColors.destructiveText, for: .normal)
            tintColor = BearyColors.destructiveText
            layer.borderWidth = 0
        case .heroInk:
            layer.borderWidth = 0
            backgroundColor = BearyColors.ink
            setTitleColor(BearyColors.bg, for: .normal)
            setTitleColor(BearyColors.bg, for: .highlighted)
            tintColor = BearyColors.bg
        case .heroSurface:
            layer.borderWidth = 0
            backgroundColor = BearyColors.surface2
            setTitleColor(BearyColors.ink, for: .normal)
            tintColor = BearyColors.ink
        case .iconCircleClose:
            backgroundColor = BearyColors.surface2
            tintColor = BearyColors.ink
            accessibilityLabel = NSLocalizedString("common.close", comment: "")
            if let closeImage = BearyIconImages.image(named: "icon_close", pointSize: 24) {
                setImage(closeImage, for: .normal)
            } else {
                // I15 同款兜底：icon_close 资产随包发布，正常路径恒取到图；
                // 此文字分支仅作资产缺失时的兜底，保证关闭入口永在。
                setTitle("✕", for: .normal)
                setTitleColor(BearyColors.ink, for: .normal)
            }
        }
    }

    /// 禁用／忙碌统一降透明口径（审查批3 G组 97）：全站工厂钮
    /// 不可点时一律本值，调用方不再各写 alpha 字面量。
    static let disabledAlpha: CGFloat = 0.4

    /// 禁用视觉唯一档（N11）：isEnabled 一切就同步 alpha，
    /// 调用方只写 isEnabled 也降到 disabledAlpha，不再两档并存；
    /// 按压反馈松手只在 isEnabled 时恢复 alpha 1，不打架。
    override var isEnabled: Bool {
        didSet { if oldValue != isEnabled { alpha = isEnabled ? 1 : Self.disabledAlpha } }
    }

    /// 切可用态（视觉由 isEnabled 覆写同步，保留旧入口）。
    func setEnabledVisual(_ enabled: Bool) {
        isEnabled = enabled
    }

    /// 底部弹窗里的单独主按钮：surface2 微明度底、无外框线
    /// （2026-12-15 Li 定，覆盖 2026-11-30 的描边口径）。
    /// 只用于弹窗里的单独主按钮（确认弹窗单操作、输入弹窗确定、公告知道了）。
    static func sheetPrimary() -> BearyButton {
        let button = BearyButton(style: .primaryPill(.ink))
        button.layer.borderWidth = 0
        return button
    }

    /// 深浅切换重刷：按钮已无外框线，背景/字色是动态色自动跟随；
    /// 只剩投票钮须按投票态重赋底色/字色。
    func refreshChrome() {
        if let selected = voteSelected {
            applyVoteSelected(selected)
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
            self.refreshChrome()
        }
    }
}


extension UIButton {
    /// 按钮统一规则（2026-12-18 Li 定，口径见文件头）：只统一下限与防护，
    /// 不定死高度——最小高是地板，内容与字号把钮撑多高就多高。
    /// 纵向 hugging 960：栈里有余高时不被拉伸（余高归 spacer／弹性区）；
    /// 纵向抗压 998：不被压到内容以下截字。最小高与抗压同降 998——
    /// 钮藏进 UIStackView 时塌高约束 required 须胜出，否则隐藏区按
    /// 最小高参与 fitting 把容器撑高（回顾卡撑满整屏实证）；
    /// 可见时 998 仍高于 hugging 960，高度不变。热区不在此列：
    /// BearyHit44Button 子类自带 44 扩区，普通 UIButton 调用方自理或换子类。
    func bearyApplyUnifiedButtonRules(minimumHeight: CGFloat) {
        let minimumHeightConstraint = heightAnchor.constraint(greaterThanOrEqualToConstant: minimumHeight)
        minimumHeightConstraint.priority = UILayoutPriority(rawValue: 998)
        minimumHeightConstraint.isActive = true
        setContentHuggingPriority(UILayoutPriority(rawValue: 960), for: .vertical)
        setContentCompressionResistancePriority(UILayoutPriority(rawValue: 998), for: .vertical)
        titleLabel?.numberOfLines = 0
        titleLabel?.lineBreakMode = .byWordWrapping
    }
}

/// pill 半高圆角同步器：bounds 变化时 cornerRadius = height/2。
/// 铁律（2026-12-22 探针钉死）：999 + masksToBounds 会把整 pill
/// 裁成空（天气/标签真机不可见真因），圆角只能按高度一半。
private final class BearyPillRadiusObserver: NSObject {
    private weak var button: UIButton?
    private var observation: NSKeyValueObservation?
    init(button: UIButton) {
        self.button = button
        super.init()
        observation = button.observe(\.bounds, options: [.initial, .new]) { [weak self] _, _ in
            guard let button = self?.button else { return }
            button.layer.cornerRadius = button.bounds.height / 2
        }
    }
}

private var bearyPillRadiusObserverKey: UInt8 = 0

/// 审查批3-36：通用 pill/chip 配置入口。三种变体数值各保原页原样
/// （可选中筛选／展示重试／可移除文本 chip），只收敛构造写法；
/// 圆角按高度一半（见 BearyPillRadiusObserver），chip 内边距走
/// BearySpace.chipInsets。
enum BearyPillButton {
    /// 给任意 pill 钮挂半高圆角同步（重复调用只挂一次）。
    static func applyHalfHeightRadius(_ button: UIButton) {
        if objc_getAssociatedObject(button, &bearyPillRadiusObserverKey) == nil {
            objc_setAssociatedObject(button, &bearyPillRadiusObserverKey,
                                     BearyPillRadiusObserver(button: button),
                                     .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }
        button.layer.cornerRadius = button.bounds.height / 2
    }

    /// 可选中筛选 pill（记忆页天气／季节原规格：secondaryFont、chipInsets、
    /// 全圆；选中态配色走 applySelected，复用钮原地更新不重建）。
    static func configureSelectable(_ button: UIButton) {
        button.titleLabel?.font = BearyDynamicType.secondaryFont()
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.contentEdgeInsets = BearySpace.chipInsets
        applyHalfHeightRadius(button)
    }

    static func applySelected(_ button: UIButton, selected: Bool) {
        button.backgroundColor = selected ? BearyColors.ink : BearyColors.surface1
        button.setTitleColor(selected ? BearyColors.bg : BearyColors.ink, for: .normal)
        button.accessibilityTraits = selected ? [.button, .selected] : .button
    }

    /// 展示／重试 pill（编辑器天气 chip 原规格：secondaryFont、墨字、
    /// surface2 底、全圆、chipInsets、单行截尾）。
    static func configureDisplay(_ button: UIButton) {
        button.titleLabel?.font = BearyDynamicType.secondaryFont()
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.titleLabel?.numberOfLines = 1
        button.titleLabel?.lineBreakMode = .byTruncatingTail
        button.titleLabel?.adjustsFontSizeToFitWidth = false
        button.setTitleColor(BearyColors.ink, for: .normal)
        button.backgroundColor = BearyColors.surface2
        applyHalfHeightRadius(button)
        button.layer.masksToBounds = true
        button.contentEdgeInsets = BearySpace.chipInsets
    }

    /// 可移除文本 chip（时间线速写原规格：secondaryFont、墨字、surface2 底、
    /// 全圆随高、横内边距 10、视觉高至少 24，热区由 Hit44 扩到 44）。
    static func makeRemovable(title: String) -> UIButton {
        let chip = BearyHit44Button(type: .system)
        chip.translatesAutoresizingMaskIntoConstraints = false
        chip.setTitle(title, for: .normal)
        chip.titleLabel?.font = BearyDynamicType.secondaryFont()
        chip.titleLabel?.adjustsFontForContentSizeCategory = true
        chip.setTitleColor(BearyColors.ink, for: .normal)
        chip.backgroundColor = BearyColors.surface2
        applyHalfHeightRadius(chip)
        chip.contentEdgeInsets = UIEdgeInsets(top: 0, left: 10, bottom: 0, right: 10) // beary-lint: allow（速写 chip 原值）
        chip.heightAnchor.constraint(greaterThanOrEqualToConstant: 24).isActive = true
        return chip
    }
}

/// 审查批3-37：导航／列表行共享构造器（两种现行规格各保原样）：
/// 图标＋标题行（时间线抽屉原规格）与图标＋标题＋副题行（模板选择
/// 原规格）。合集／日记本的封面行形态不同，不在本入口管辖内。
enum BearyNavRow {
    static func makeIconTitleRow(iconName: String, title: String, height: CGFloat) -> BearyHit44Button {
        let button = BearyHit44Button(type: .system)
        button.setImage(BearyIconImages.image(named: iconName, pointSize: 24), for: .normal)
        button.imageView?.contentMode = .scaleAspectFit
        button.tintColor = BearyColors.ink
        button.imageEdgeInsets = UIEdgeInsets.zero
        button.titleEdgeInsets = UIEdgeInsets(top: 0, left: BearySpace.md, bottom: 0, right: 0)
        button.contentHorizontalAlignment = .left
        button.contentEdgeInsets = UIEdgeInsets(top: BearySpace.sm, left: BearySpace.lg, bottom: BearySpace.sm, right: BearySpace.lg)
        button.setTitle(title, for: .normal)
        button.setTitleColor(BearyColors.ink, for: .normal)
        button.titleLabel?.font = BearyDynamicType.secondaryFont()
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.accessibilityLabel = title
        button.bearyAddPressFeedback()
        button.translatesAutoresizingMaskIntoConstraints = false
        // height 是最小高不是定高：大字号／长标题行自适应长高。
        button.bearyApplyUnifiedButtonRules(minimumHeight: height)
        return button
    }

    static func makeIconSubtitleRow(iconName: String, title: String, subtitle: String?, showsMore: Bool) -> BearyHit44Button {
        let button = BearyHit44Button(type: .system)
        button.bearyApplyUnifiedButtonRules(minimumHeight: BearyHit44.minSize)
        button.translatesAutoresizingMaskIntoConstraints = false
        let iconView = UIImageView(image: BearyIconImages.image(named: iconName, pointSize: 24))
        iconView.tintColor = BearyColors.ink
        iconView.contentMode = .scaleAspectFit
        iconView.translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(iconView)
        let nameLabel = UILabel()
        nameLabel.font = BearyDynamicType.secondaryFont()
        nameLabel.adjustsFontForContentSizeCategory = true
        nameLabel.textColor = BearyColors.ink
        nameLabel.numberOfLines = 0
        nameLabel.lineBreakMode = .byWordWrapping
        nameLabel.text = title
        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(nameLabel)
        let trailingInset: CGFloat = showsMore ? -56 : -BearySpace.lg
        var constraints: [NSLayoutConstraint] = [
            iconView.leadingAnchor.constraint(equalTo: button.leadingAnchor, constant: BearySpace.lg),
            iconView.centerYAnchor.constraint(equalTo: button.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 24),
            iconView.heightAnchor.constraint(equalToConstant: 24),
            nameLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: BearySpace.md),
            nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: button.trailingAnchor, constant: trailingInset),
        ]
        if let subtitle = subtitle, !subtitle.isEmpty {
            let subtitleLabel = UILabel()
            subtitleLabel.font = BearyDynamicType.captionFont()
            subtitleLabel.adjustsFontForContentSizeCategory = true
            subtitleLabel.textColor = BearyColors.gray
            subtitleLabel.text = subtitle
            subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
            button.addSubview(subtitleLabel)
            constraints.append(contentsOf: [
                nameLabel.topAnchor.constraint(equalTo: button.topAnchor, constant: BearySpace.compactInset),
                subtitleLabel.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 2),
                subtitleLabel.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
                subtitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: button.trailingAnchor, constant: trailingInset),
                // 副行底距给下限约束：行高只设最小高时大字号靠它把行撑高不裁字。
                subtitleLabel.bottomAnchor.constraint(lessThanOrEqualTo: button.bottomAnchor, constant: -BearySpace.compactInset),
            ])
        } else {
            // 无副题也给上下留白下限：大字号时行随字长高，不溢出最小高。
            nameLabel.numberOfLines = 0
            nameLabel.lineBreakMode = .byWordWrapping
            constraints.append(contentsOf: [
                nameLabel.centerYAnchor.constraint(equalTo: button.centerYAnchor),
                nameLabel.topAnchor.constraint(greaterThanOrEqualTo: button.topAnchor, constant: BearySpace.compactInset),
                nameLabel.bottomAnchor.constraint(lessThanOrEqualTo: button.bottomAnchor, constant: -BearySpace.compactInset),
            ])
        }
        NSLayoutConstraint.activate(constraints)
        return button
    }
}


// ===== pill 分段器（审查批3条62：Plus 三档手工分段抽共用件）=====
// 现行 Plus 几何原样：容器 surface1／圆角 single／高 52，内栈四边 xs、
// spacing xs、等宽；选中 bg pill＋hairline 影（浅暖灰 .08／深黑 .24）＋ink 字，
// 未选中透明底＋gray 字；标题 smallSemibold。反馈页系统分段器与本件视觉
// 不同（高 36、系统选中态），统一属可见改动、待预览，反馈页本批只换
// BearyHit44SegmentedControl 扩热区。点按只回调 onSelect、不自改选中态：
// 购买在途等守卫由调用方裁决后回写 selectedIndex，守卫语义不变。
final class BearyPillSegmentedControl: UIView {

    /// 当前选中下标；调用方回写时刷新选中态。
    var selectedIndex: Int {
        didSet { applySelection() }
    }

    /// 点按回调（下标）；本件不预先改选中态。
    var onSelect: ((Int) -> Void)?

    private var segmentButtons: [UIButton] = []

    init(titles: [String], selectedIndex: Int, height: CGFloat = 52, cornerRadius: CGFloat = BearyCorners.single, selectedCornerRadius: CGFloat? = nil) {
        self.selectedIndex = selectedIndex
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        backgroundColor = BearyColors.surface1
        layer.cornerRadius = cornerRadius
        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .horizontal
        stack.spacing = BearySpace.xs
        stack.alignment = .fill
        stack.distribution = .fillEqually
        for (index, title) in titles.enumerated() {
            let button = BearyHit44Button(type: .custom)
            button.translatesAutoresizingMaskIntoConstraints = false
            button.setTitle(title, for: .normal)
            button.titleLabel?.font = BearyDynamicType.smallSemiboldFont()
            button.titleLabel?.adjustsFontForContentSizeCategory = true
            // UI 审查二轮 A6：竖向内边距＋允许换行，大字号时段高随字长；
            // 默认 intrinsic（15pt 行高约 18＋上下 sm＋栈上下 xs 共约 42）
            // 小于现行调用高 45 与默认 52，视觉不变。
            button.titleLabel?.numberOfLines = 0
            button.contentEdgeInsets = UIEdgeInsets(top: BearySpace.sm, left: 0, bottom: BearySpace.sm, right: 0)
            // polish-p3-13: concentric r = R - inset (12 - 4)；截图款由调用方传选中圆角。
            button.layer.cornerRadius = selectedCornerRadius ?? (BearyCorners.single - BearySpace.xs)
            button.tag = index
            button.addTarget(self, action: #selector(segmentTapped(_:)), for: .touchUpInside)
            button.bearyAddPressFeedback()
            segmentButtons.append(button)
            stack.addArrangedSubview(button)
        }
        addSubview(stack)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(greaterThanOrEqualToConstant: height),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: BearySpace.xs),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: BearySpace.xs),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -BearySpace.xs),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -BearySpace.xs),
        ])
        applySelection()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// 整组禁用／启用（购买在途切档守卫的视觉侧，调用方 applyBusyState 驱动）。
    /// 禁用同步降透明：整控件（含 surface1 轨道）dim 到 0.6，与 Plus 页
    /// applyBusyState 其余 7 钮的忙碌 dim 口径一致，看得出不可点；
    /// animateAlpha 自带同值守卫，忙碌态频繁重入不重播动画。
    func setButtonsEnabled(_ enabled: Bool) {
        for button in segmentButtons { button.isEnabled = enabled }
        BearyMotion.animateAlpha(self, to: enabled ? 1 : 0.6)
    }

    /// 深浅切换重刷选中影：影色是 CGColor 不随动态色自动跟随，
    /// 切换后按新 trait 重 apply（与 BearyButton.refreshChrome 同口径）。
    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
            applySelection()
        }
    }

    @objc private func segmentTapped(_ sender: UIButton) {
        onSelect?(sender.tag)
    }

    private func applySelection() {
        for (index, button) in segmentButtons.enumerated() {
            let selected = index == selectedIndex
            button.backgroundColor = selected ? BearyColors.bg : .clear
            button.setTitleColor(selected ? BearyColors.ink : BearyColors.gray, for: .normal)
            button.accessibilityTraits = selected ? [.button, .selected] : .button
            if selected {
                // 选中影走 hairline token（浅暖灰 .08／深黑 .24，几何 r4 y1
                // 与旧纯黑写法同值），不自写纯黑绕 token（样式§2）。
                BearyShadow.applyHairline(to: button.layer, trait: traitCollection)
            } else {
                button.layer.shadowOpacity = 0
            }
        }
    }
}
