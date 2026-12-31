import CoreText
import UIKit

// Dynamic Type 缩放入口（只依赖 UIKit，不引用任何 App 内类型）。
// 原在 BearyNativeCommon.swift 内；测试 target 单独编译双 target
// 文件时找不到它（同 #555 修红 BearyColors 的原因），
// 故抽成独立文件、双 target 注册。

// MARK: - C8/C9：Dynamic Type 与骨架屏（C 批视觉线）

/// C8 审计口径（只此两处，不扩大）：
/// - 日记正文 17pt、卡片标题 18pt 粗体：走 UIFontMetrics scaledFont，label 侧须配
///   adjustsFontForContentSizeCategory = true；富文本 attributed 内的字号不随
///   adjustsFont 自动重解——日记卡片（BearyDiaryCardCell）在内容字号档变化时
///   经 traitCollectionDidChange 立即重建正文/标题富文本并通知行高重算
///   （审计第 27 项修复；详情/时间线格/搜索行/收藏摘要同走
///   richTextTraitsChanged 判定在 trait 变化时重建，不再等下次 configure）。
/// - 固定高度容器（Profile modal 顶栏 44pt，顶栏名 17pt）：cappedFont 上限 20pt 防撑破；
///   默认字号下与原字号完全一致（17 -> 17），只在超大字号档截断。
/// 全工程其余硬编码 systemFont 本批不动，见 PR 描述后续清单。
enum BearyDynamicType {
    // Annual R5.1 is authored on a fixed 360×720 paper coordinate system.
    // These unscaled fonts preserve its hand-set glyph anchors; the separate
    // accessibility reader uses preferredFont and dynamic layouts.
    static func annualQuotationFont(bold: Bool = false) -> UIFont {
        UIFont.systemFont(ofSize: 19, weight: bold ? .bold : .regular)
    }
    static func annualInlineUnitFont() -> UIFont { UIFont.boldSystemFont(ofSize: 21) }
    static func annualInlineNumberFont() -> UIFont { UIFont.systemFont(ofSize: 48, weight: .semibold) }
    static func annualReadLinkFont() -> UIFont { UIFont.boldSystemFont(ofSize: 15) }
    static func annualClockTransitionFont(progress: CGFloat) -> UIFont {
        UIFont.systemFont(ofSize: 47 + 5 * progress, weight: .semibold)
    }
    static func annualKeywordFont() -> UIFont { UIFont.boldSystemFont(ofSize: 33) }

    /// 富文本重建判定（共享入口）：字号档或粗体字（legibilityWeight）
    /// 变化时，attributed 内的字号/字重不随 adjustsFont 自动重解，
    /// 各富文本面凭此判定重建。previous 为 nil 是首现、不是变化，不触发。
    static func richTextTraitsChanged(previous: UITraitCollection?,
                                      current: UITraitCollection) -> Bool {
        guard let previous else { return false }
        return previous.preferredContentSizeCategory != current.preferredContentSizeCategory
            || previous.legibilityWeight != current.legibilityWeight
    }

    /// 固定高度容器字号上限（C8 口径示例值 20pt）。
    static let fixedContainerMaxPointSize: CGFloat = 20

    /// 加粗字体（系统“粗体文本”开启时）：给走本入口的字号加粗体 trait；
    /// 已是粗体的字重不变；默认关闭时不影响任何现有显示。
    /// 只依赖 UIKit（本文件双 target 共用，不引 App 内类型）。
    static func boldedFont(for base: UIFont) -> UIFont {
        guard UIAccessibility.isBoldTextEnabled else { return tabular(base) }
        let traits = base.fontDescriptor.symbolicTraits
        guard !traits.contains(.traitBold) else { return tabular(base) }
        guard let descriptor = base.fontDescriptor.withSymbolicTraits(traits.union(.traitBold)) else { return tabular(base) }
        return tabular(UIFont(descriptor: descriptor, size: base.pointSize))
    }

    /// 等宽数字（tabular figures，2026-12-22 Li 定全仓）：给任意字体加
    /// number-spacing 特性，0–9 同宽，时间／日期／计数／价格进位不抖、
    /// 不同数字不再占宽不一；字号、字重、设计（衬线／圆体）与字母中文
    /// 字形不变。字体不支持该特性时系统静默忽略（封面自选装饰字体）。
    /// 幂等：已有 number-spacing 设置先剔除再加，不叠两条；其余既有
    /// 特性设置保留。须在缩放／封顶／换设计／加粗之后、返回前最后一环
    /// 调用——那些变换是否保留特性设置无文档保证，不赌。
    static func tabular(_ font: UIFont) -> UIFont {
        let existing = (font.fontDescriptor.object(forKey: .featureSettings)
            as? [[UIFontDescriptor.FeatureKey: Any]]) ?? []
        let filtered = existing.filter {
            ($0[.type] as? NSNumber)?.intValue != Int(kNumberSpacingType)
        }
        let feature: [UIFontDescriptor.FeatureKey: Any] = [
            .type: NSNumber(value: kNumberSpacingType),
            .selector: NSNumber(value: kMonospacedNumbersSelector),
        ]
        let descriptor = font.fontDescriptor.addingAttributes(
            [.featureSettings: filtered + [feature]])
        return UIFont(descriptor: descriptor, size: font.pointSize)
    }

    static func scaledFont(for base: UIFont) -> UIFont {
        // M1+M8 加粗字体：先按系统“粗体文本”加粗体 trait，再走缩放。
        let boldBase = boldedFont(for: base)
        // 开发者模式大字号（仅内存倍率）：只放大走本入口的字号；
        // 裸 UIFont.systemFont 不受影响，固定容器仍走 cappedFont 截断。
        let scale = BearyDevPreviewState.fontScale
        guard scale != 1.0 else { return tabular(UIFontMetrics.default.scaledFont(for: boldBase)) }
        return tabular(UIFontMetrics.default.scaledFont(for: boldBase.withSize(boldBase.pointSize * CGFloat(scale))))
    }

    /// L4：按文本样式缩放——基值字号不变，缩放曲线跟文本样式走
    /// （.body／.headline 在超大字号档的放大倍率与默认 metrics 不同）。
    static func scaledFont(for base: UIFont, textStyle: UIFont.TextStyle) -> UIFont {
        // 审查批2-28：textStyle 重载与 scaledFont(for:) 同口径，先过 boldedFont
        // 响应系统 Bold Text（正文 diaryBodyFont／标题 pageTitleFont 走本重载）。
        let boldBase = boldedFont(for: base)
        let scale = BearyDevPreviewState.fontScale
        let sized = scale == 1.0 ? boldBase : boldBase.withSize(boldBase.pointSize * CGFloat(scale))
        return tabular(UIFontMetrics(forTextStyle: textStyle).scaledFont(for: sized))
    }

    /// 日记正文 17pt（Feed/Timeline/Search 渲染态卡片正文）。
    /// L4：基值 17pt 不变，缩放走 .body 文本样式曲线。
    static func diaryBodyFont() -> UIFont {
        scaledFont(for: UIFont.systemFont(ofSize: 17), textStyle: .body)
    }

    /// 正文行距统一口径（2026-12-14 Li 定收紧）：行 pitch = 字号 × 1.41
    /// （17pt 正文 pitch 约 24pt，旧约 26pt；编辑器旧 1.7 倍行高一并收）。
    /// 全 App 日记正文／摘要／引用／评论／编辑器同走本口径，标题行距不动。
    /// Dynamic Type 按比例走：pitch 随缩放后字号等比，不写固定 pt。
    static let bodyLineHeightRatio: CGFloat = 1.41

    /// lineSpacing 口径（只加行间距离、首行顶不垫空白）：pitch 减字体自然行高。
    static func bodyLineSpacing(for font: UIFont) -> CGFloat {
        max(0, font.pointSize * bodyLineHeightRatio - font.lineHeight)
    }

    /// lineHeightMultiple 口径（倍数乘自然行高）：与上面同 pitch。
    /// 倍数只取决于字体度量比，取正文字体算一份全 App 共用。
    static var bodyLineHeightMultiple: CGFloat {
        let font = diaryBodyFont()
        return font.pointSize * bodyLineHeightRatio / font.lineHeight
    }

    /// 详情阅读页 R2，标题和正文独立于列表的字号。
    static func detailReadingTitleFont() -> UIFont {
        scaledFont(for: serifDesign(for: UIFont.systemFont(ofSize: 25, weight: .bold)), textStyle: .title2)
    }

    /// 日记标题 18pt 粗体（卡片；其余页面的名字行亦用本入口；2026-12-10 Li 定：标题须比正文 17pt 大）。
    static func cardTitleFont() -> UIFont {
        scaledFont(for: UIFont.boldSystemFont(ofSize: 18))
    }


    /// 作者名 15pt semibold（展示审计 G4-05：作者名降级，与日记标题 18pt 粗体
    /// 拉开层级，标题为每篇的第一视觉落点；只用于日记卡片／详情页作者行，
    /// 其余页面的名字仍走 cardTitleFont，不动）。
    static func authorNameFont() -> UIFont {
        scaledFont(for: UIFont.systemFont(ofSize: 15, weight: .semibold))
    }

    /// 固定高度容器用：先缩放、超上限则截断到上限（withSize 保留原字重）。
    static func cappedFont(for base: UIFont, maximumPointSize: CGFloat = fixedContainerMaxPointSize) -> UIFont {
        // M1+M8 加粗字体：先按系统“粗体文本”加粗体 trait，再走缩放／截断。
        let boldBase = boldedFont(for: base)
        let scale = BearyDevPreviewState.fontScale
        let scaledBase = scale == 1.0 ? boldBase : boldBase.withSize(boldBase.pointSize * CGFloat(scale))
        let scaled = UIFontMetrics.default.scaledFont(for: scaledBase)
        guard scaled.pointSize > maximumPointSize else { return tabular(scaled) }
        return tabular(boldBase.withSize(maximumPointSize))
    }
}

// MARK: - C2：语义字体入口（只立入口，不改数值、不迁调用点）
//
// 只新增转发入口，旧入口（diaryBodyFont / cardTitleFont / scaledFont /
// cappedFont）全部保留不动，全仓调用点一处不改，故任何实际显示字号不变。
// 每条新入口的底值均取自现行调用点已在用的内联写法，不是新定字号：
// - pageTitleFont：顶栏标题 20 bold scaled（2026-12-15 Li 定 18→20，与正文 17 拉开层级；
//   规范第 11 节子页标题；Composer / DMChat /
//   DMConversations / Login 顶栏标题现行写法；固定高度容器内的 17 标题
//   仍走原 cappedFont 调用点，本入口不覆盖那种情形）。
// - secondaryFont：次要文本 15 regular scaled（2026-12-14 字阶整档升 13→15；DM snippet、AppLock 状态、
//   Detail/卡片辅助行现行写法）。
// - captionFont：辅助/时间/提示 13 regular scaled（2026-12-14 字阶整档升 12→13；BlindBox 副标题、DM 时间、
//   Composer results、Detail 辅助行现行写法）。
// - buttonFont / buttonCompactFont：与 BearyButton.titleFont 现行值逐字一致
//   （常规 16 semibold scaled 不封顶、紧凑 14 semibold scaled 不封顶）。
// 小号与展示字已于 2026-11-04 定版（见 smallActionFont /
//   buttonRegularFont / buttonSmallFont / heroNameFont /
//   smallSemiboldFont），
//   均为 scaled；设置页 12 处迁入。
// 数值角色已于 2026-11-04 定版（13 semibold scaled，见 numberFont），
// 此前混用的 11 regular / 12 bold / 13 semibold 按页分批迁入本入口。
// diaryBodyFont（正文）与 cardTitleFont（卡片标题）本身已是按角色命名，
// 直接列入语义清单，不重复造入口。
extension BearyDynamicType {
    /// 语义：页面/顶栏标题。定版值：20 bold，scaled（2026-12-15 Li 定
    /// 18→20，与正文 17 拉开层级）。
    /// L4：缩放走 .headline 文本样式曲线。
    static func pageTitleFont() -> UIFont {
        scaledFont(for: UIFont.systemFont(ofSize: 20, weight: .bold), textStyle: .headline)
    }

    /// 语义：独立页头大标题（抽屉「整理」／回顾页「回顾」共用，2026-12-15 Li 定
    /// 同规格）。定版值：24 bold 系统字（.default，英文 SF Pro、中文苹方，
    /// 不用 rounded 圆体），scaled（.title2 曲线跟随 Dynamic Type；
    /// 基底 24pt 决定默认字号，曲线只管缩放倍率）。顶栏标题仍走 pageTitleFont
    /// 18 bold，不走本入口；衬线展示字／Plus／登录大标题各有定版，不并入。
    static func largeTitleFont() -> UIFont {
        scaledFont(for: UIFont.systemFont(ofSize: 24, weight: .bold), textStyle: .title2)
    }

    /// 语义：写作统计数值。定版值：20 semibold，scaled（2026-12-14 统计卡统一升档）。
    static func statValueFont() -> UIFont {
        scaledFont(for: UIFont.systemFont(ofSize: 20, weight: .semibold))
    }

    /// 书页回顾的统计数字：使用原生衬线字，不改变全站统计 token。
    static func reviewMetricFont(primary: Bool) -> UIFont {
        scaledFont(for: serifDesign(for: UIFont.systemFont(ofSize: primary ? 23 : 20, weight: .semibold)), textStyle: .title2)
    }

    /// 回访摘要的文章标题，独立于时间线卡片字号。
    static func reviewExcerptTitleFont() -> UIFont {
        scaledFont(for: serifDesign(for: UIFont.systemFont(ofSize: 23, weight: .bold)), textStyle: .title2)
    }


    /// 语义：底部 sheet 标题。定版值：18 semibold，scaled（2026-12-14 字阶整档升
    /// 17→18 并 token 化，原内联在 BearyNativeDesign.configureTitle）。
    /// 缩放走 .headline 文本样式曲线，与 pageTitleFont 相邻档不同字重。
    static func sheetTitleFont() -> UIFont {
        scaledFont(for: UIFont.systemFont(ofSize: 18, weight: .semibold), textStyle: .headline)
    }

    /// 语义：草稿箱行标题。定版值：17 semibold，scaled（2026-12-20 Li 选 B 更轻版，
    /// 行标题降一档、与 sheet 标题 18 semibold 拉开层级）。
    static func draftRowTitleFont() -> UIFont {
        scaledFont(for: UIFont.systemFont(ofSize: 17, weight: .semibold), textStyle: .body)
    }

    /// 语义：次要文本。定版值：15 regular，scaled（2026-12-14 字阶整档升 13→15）。
    static func secondaryFont() -> UIFont {
        scaledFont(for: UIFont.systemFont(ofSize: 15))
    }

    /// 语义：次要半粗文本。定版值：15 semibold，scaled
    /// （三套审查 G10 新增，N2/M5 迁移用；2026-12-14 字阶整档升 13→15）。
    static func secondarySemiboldFont() -> UIFont {
        scaledFont(for: UIFont.systemFont(ofSize: 15, weight: .semibold))
    }

    /// 语义：日组头（时间线分区头／当日面板头／吸顶日头）。定版值：15 bold，scaled（2026-12-14 字阶残留升 13→15，与 secondary 同档）
    /// （2026-12-06 时间线两处修：当日面板头与分区头同一套字，此前分区头与
    /// 吸顶头 inline 写 bold 13、面板头 inline 写 bold 15＋caption 12，收进本入口）。
    static func daySectionHeaderFont() -> UIFont {
        scaledFont(for: UIFont.boldSystemFont(ofSize: 15))
    }

    /// 语义：辅助/时间/提示。定版值：13 regular，scaled（2026-12-14 字阶整档升 12→13）。
    static func captionFont() -> UIFont {
        scaledFont(for: UIFont.systemFont(ofSize: 13))
    }

    /// 语义：引用来源行。定版值：12 regular，scaled（2026-12-22 Li 点头引用卡预览）。
    static func quoteSourceFont() -> UIFont {
        scaledFont(for: UIFont.systemFont(ofSize: 12))
    }

    /// 语义：引用正文。定版值：14 regular，scaled（2026-12-22 Li 点头引用卡预览，比主正文小一号）。
    static func quoteBodyFont() -> UIFont {
        scaledFont(for: UIFont.systemFont(ofSize: 14))
    }

    /// 语义：诊断日志等宽正文。定版值：12 regular monospaced，scaled
    /// （跟 Dynamic Type；此前诊断页写死 12pt 不缩放）。
    static func diagnosticsFont() -> UIFont {
        scaledFont(for: UIFont.monospacedSystemFont(ofSize: 12, weight: .regular))
    }

    /// 语义：小号半粗元信息（状态／置顶／重试 chip）。定版值：13 semibold，scaled
    /// （三套审查 G10 新增，N2/M5 迁移用；2026-12-14 字阶整档升 12→13）。
    static func captionSemiboldFont() -> UIFont {
        scaledFont(for: UIFont.systemFont(ofSize: 13, weight: .semibold))
    }

    /// 语义：小号中等字重 chip（草稿箱“忽略丢失图片”）。定版值：13 medium，scaled
    /// （三套审查 G10 新增，N2/M5 迁移用；2026-12-14 字阶整档升 12→13）。
    static func captionMediumFont() -> UIFont {
        scaledFont(for: UIFont.systemFont(ofSize: 13, weight: .medium))
    }

    /// 语义：按钮（常规款）。沿用值：16 semibold，scaled 不封顶（与 BearyButton.titleFont 一致）。
    static func buttonFont() -> UIFont {
        scaledFont(for: UIFont.systemFont(ofSize: 16, weight: .semibold))
    }

    /// 语义：按钮（紧凑款）。沿用值：14 semibold，scaled 不封顶（与 BearyButton.titleFont 一致）。
    /// 语义：瞬时提示（Toast／发布 pill）正文。定版值：14 medium，scaled；
    /// 此前两处内联 scaledFont(systemFont 14 medium)，收成 token 后数值不变。
    static func toastFont() -> UIFont {
        scaledFont(for: UIFont.systemFont(ofSize: 14, weight: .medium))
    }

    static func buttonCompactFont() -> UIFont {
        scaledFont(for: UIFont.systemFont(ofSize: 14, weight: .semibold))
    }

    /// 等宽数字（tabular figures）：倒计时、剩余分钟、点赞数等会变的数字走本入口，
    /// 数字进位宽度一致，跳字时不抖；字号字重与 Dynamic Type 缩放与原入口一致。
    static func tabularDigitsFont(ofSize size: CGFloat, weight: UIFont.Weight = .regular) -> UIFont {
        scaledFont(for: UIFont.monospacedDigitSystemFont(ofSize: size, weight: weight))
    }

    /// 语义：数值（行内计数）。定版值：13 semibold（2026-12-14 字阶残留升 12→13，与 caption 同档），scaled（规范第 11 节）。
    static func numberFont() -> UIFont {
        tabularDigitsFont(ofSize: 13, weight: .semibold)
    }

    /// 语义：小号粗体操作（登录钮、复制钮、账号行头像字）。定版值：15 bold，scaled（规范第 11 节，2026-11-04 Li 定）。
    static func smallActionFont() -> UIFont {
        scaledFont(for: UIFont.systemFont(ofSize: 15, weight: .bold))
    }

    /// 语义：空态标题（BearyStateView／搜索状态区共用）。定版值：
    /// 15 semibold，scaled（2026-12-19 Li 定空态字降一档，旧 18 semibold；
    /// 副文走 captionFont 13 regular，不另立入口）。
    static func emptyStateTitleFont() -> UIFont {
        scaledFont(for: UIFont.systemFont(ofSize: 15, weight: .semibold))
    }

    /// 语义：常规字重按钮（编辑资料钮，与紧凑款半粗区分）。定版值：14 regular，scaled（规范第 11 节，2026-11-04 Li 定）。
    static func buttonRegularFont() -> UIFont {
        scaledFont(for: UIFont.systemFont(ofSize: 14))
    }

    /// 语义：小号半粗按钮（退出其他设备钮）。定版值：13 semibold，scaled（规范第 11 节，2026-11-04 Li 定）。
    static func buttonSmallFont() -> UIFont {
        scaledFont(for: UIFont.systemFont(ofSize: 13, weight: .semibold))
    }

    /// 衬线设计（2026-11-19 Li 定，规范 §11 克制版）：对给定系统字体取 New York＋宋体
    /// 设计（withDesign(.serif)，不装字体）；取不到时回退原字体。字号字重不变。
    /// 中文最终回退字体（是否宋体）须真机验证，本入口不做额外渲染工作。
    static func serifDesign(for font: UIFont) -> UIFont {
        guard let serif = font.fontDescriptor.withDesign(.serif) else { return tabular(font) }
        return tabular(UIFont(descriptor: serif, size: font.pointSize))
    }

    /// 语义：个人页姓名展示字。定版值：24 heavy，scaled（规范第 11 节，2026-11-04 Li 定）。
    /// 衬线（2026-11-19 Li 定）：个人页姓名／设置页账号名／年报年度关键词同走本入口，一处覆盖三点。
    static func heroNameFont() -> UIFont {
        scaledFont(for: serifDesign(for: UIFont.systemFont(ofSize: 24, weight: .heavy)))
    }

    /// 语义：年度回顾精美版统计大数字。定版值：28 semibold，scaled（v11 设计稿，
    /// 2026-12-04 Li 定按 v11 做）。不复用 welcomeDisplayFont（28 bold、登录改版专用）。
    static func yearReviewStatFont() -> UIFont {
        scaledFont(for: UIFont.systemFont(ofSize: 28, weight: .semibold))
    }

    /// 语义：记忆页大数字。定版值：64 bold，scaled（记忆页设计稿，2026-12-09）。
    static func memoryBigNumberFont() -> UIFont {
        scaledFont(for: UIFont.boldSystemFont(ofSize: 64))
    }

    /// 语义：记忆页大数字单位（“个雨天”）。定版值：22 regular，scaled（记忆页设计稿，2026-12-09）。
    static func memoryBigNumberUnitFont() -> UIFont {
        scaledFont(for: UIFont.systemFont(ofSize: 22))
    }

    /// 语义：年度回顾精美版引用卡正文。定版值：18 衬线常规，scaled（v11 设计稿，
    /// 2026-12-04 Li 定按 v11 做；衬线只走系统衬线栈，不另装字体）。
    static func yearReviewQuoteFont() -> UIFont {
        scaledFont(for: serifDesign(for: UIFont.systemFont(ofSize: 18)))
    }

    /// 年报纸面字号封顶（2026-12-20 竖排 bug）：年报是固定构图纸面，
    /// AX 大字号档不封顶时备注 13→31pt、金句 40→94pt，几字一行整页
    /// 看着竖排。缩放上限为定版值的 1.35 倍（约 XXXL 档），默认与
    /// 常规大字号档显示不变，只截 AX 档。
    static func annualScaledFont(for base: UIFont) -> UIFont {
        cappedFont(for: base, maximumPointSize: base.pointSize * 1.35)
    }

    // MARK: - 年报纸面例外（2026-12-14 字阶整档升定版例外：纸面版式不动）

    /// 语义：年报／年度回顾纸面次要字。定版值：13 regular，scaled
    /// （整档升前 secondaryFont 的值；纸面固定构图不随 secondary 升 15，
    /// 与 annualReportNoteBoldFont 13 bold 同行配对。页眉标题不走本入口）。
    static func annualPaperSecondaryFont() -> UIFont {
        annualScaledFont(for: UIFont.systemFont(ofSize: 13))
    }

    /// 语义：年报／年度回顾纸面元信息字。定版值：12 regular，scaled
    /// （整档升前 captionFont 的值；纸面固定构图不随 caption 升 13）。
    static func annualPaperCaptionFont() -> UIFont {
        annualScaledFont(for: UIFont.systemFont(ofSize: 12))
    }

    /// 年报／完整回顾内原走通用入口的字号（5B）：基值与通用入口逐一相同，
    /// 只把缩放封顶到定版值的 1.35 倍，固定构图页在 AX 档不溢出/不竖排；
    /// 默认与常规大字号档显示不变。
    static func annualCappedSecondaryFont() -> UIFont {
        annualScaledFont(for: UIFont.systemFont(ofSize: 15))
    }

    static func annualCappedPageTitleFont() -> UIFont {
        annualScaledFont(for: UIFont.systemFont(ofSize: 20, weight: .bold))
    }

    static func annualCappedSectionTitleFont() -> UIFont {
        annualScaledFont(for: UIFont.systemFont(ofSize: 15, weight: .bold))
    }

    static func annualCappedSmallSemiboldFont() -> UIFont {
        annualScaledFont(for: UIFont.systemFont(ofSize: 15, weight: .semibold))
    }

    static func annualCappedButtonCompactFont() -> UIFont {
        annualScaledFont(for: UIFont.systemFont(ofSize: 14, weight: .semibold))
    }

    static func annualCappedButtonSmallFont() -> UIFont {
        annualScaledFont(for: UIFont.systemFont(ofSize: 13, weight: .semibold))
    }

    static func annualCappedHeroNameFont() -> UIFont {
        annualScaledFont(for: serifDesign(for: UIFont.systemFont(ofSize: 24, weight: .heavy)))
    }

    static func annualCappedYearReviewStatFont() -> UIFont {
        annualScaledFont(for: UIFont.systemFont(ofSize: 28, weight: .semibold))
    }

    static func annualCappedYearReviewQuoteFont() -> UIFont {
        annualScaledFont(for: serifDesign(for: UIFont.systemFont(ofSize: 18)))
    }

    // MARK: - 年度报告（2026-12-10 Li 定做；预览 v5 逐页对齐，字号全部走本入口）

    /// 年度报告标题行。定版值：16 bold，scaled（预览 v5 .kicker）。
    static func annualReportKickerFont() -> UIFont {
        annualScaledFont(for: UIFont.systemFont(ofSize: 16, weight: .bold))
    }

    /// 年度报告大数字。定版值：96 衬线 semibold，scaled（预览 v5 .bignum）。
    static func annualReportBignumFont() -> UIFont {
        annualScaledFont(for: serifDesign(for: UIFont.systemFont(ofSize: 96, weight: .semibold)))
    }

    /// 年度报告大数字（紧凑版，字数页用）。定版值：64 衬线 semibold，scaled。
    static func annualReportBignumCompactFont() -> UIFont {
        annualScaledFont(for: serifDesign(for: UIFont.systemFont(ofSize: 64, weight: .semibold)))
    }

    /// 年度报告大数字单位。定版值：30 衬线常规，scaled（随大数字走衬线）。
    static func annualReportUnitFont() -> UIFont {
        annualScaledFont(for: serifDesign(for: UIFont.systemFont(ofSize: 30)))
    }

    /// 年度报告大数字单位（紧凑版）。定版值：26 衬线常规，scaled。
    static func annualReportUnitCompactFont() -> UIFont {
        annualScaledFont(for: serifDesign(for: UIFont.systemFont(ofSize: 26)))
    }

    /// 年度报告备注加粗段。定版值：13 bold，scaled（备注数字橙色加粗）。
    static func annualReportNoteBoldFont() -> UIFont {
        annualScaledFont(for: UIFont.systemFont(ofSize: 13, weight: .bold))
    }

    /// 年度报告节标题。定版值：16 bold，scaled（预览 v5 .sec-title）。
    static func annualReportSectionTitleFont() -> UIFont {
        annualScaledFont(for: UIFont.systemFont(ofSize: 16, weight: .bold))
    }

    /// 年度报告封面创意年份数字（按位尺寸）。定版值：衬线 600，scaled
    ///（预览 v5 .y2026 .yd；0 换笑脸小太阳，不走本入口）。
    static func annualReportCoverYearDigitFont(pointSize: CGFloat) -> UIFont {
        annualScaledFont(for: serifDesign(for: UIFont.systemFont(ofSize: pointSize, weight: .semibold)))
    }

    /// 年度报告封面标题「年度报告」。定版值：28 semibold，scaled（预览 v5
    /// .cover-title，无衬线、字距 10 由调用方配）。
    static func annualReportCoverTitleFont() -> UIFont {
        annualScaledFont(for: UIFont.systemFont(ofSize: 28, weight: .semibold))
    }

    /// 年度报告金句正文。定版值：40 衬线 semibold，scaled（预览 v5 金句页）。
    static func annualReportQuoteFont() -> UIFont {
        annualScaledFont(for: serifDesign(for: UIFont.systemFont(ofSize: 40, weight: .semibold)))
    }

    /// 年度报告金句大引号。定版值：96 衬线 semibold，scaled（预览 v5 金句页大引号）。
    static func annualReportQuoteMarkFont() -> UIFont {
        annualScaledFont(for: serifDesign(for: UIFont.systemFont(ofSize: 96, weight: .semibold)))
    }

    /// 年度报告金句脚注标记 *。定版值：26 衬线 semibold，scaled（预览 v5 * 标记）。
    static func annualReportQuoteFootnoteMarkFont() -> UIFont {
        annualScaledFont(for: serifDesign(for: UIFont.systemFont(ofSize: 26, weight: .semibold)))
    }

    /// 年度报告城市名。定版值：62 衬线 semibold，scaled（预览 v5 .city）。
    static func annualReportCityFont() -> UIFont {
        annualScaledFont(for: serifDesign(for: UIFont.systemFont(ofSize: 62, weight: .semibold)))
    }

    /// 年度报告城市单位（· N 篇）。定版值：20 regular，scaled。
    static func annualReportCityUnitFont() -> UIFont {
        annualScaledFont(for: UIFont.systemFont(ofSize: 20))
    }

    /// 年度报告坐标轴标签（折线月份／小时轴／峰值标签）。定版值：10 regular，scaled。
    static func annualReportAxisFont() -> UIFont {
        annualScaledFont(for: UIFont.systemFont(ofSize: 10))
    }

    /// 年度报告小时峰值标签（21 点）。定版值：10 bold，scaled。
    static func annualReportPeakLabelFont() -> UIFont {
        annualScaledFont(for: UIFont.systemFont(ofSize: 10, weight: .bold))
    }

    /// 年度报告月份字（柱状图／照片格月份）。定版值：11 regular，scaled。
    static func annualReportMonthFont() -> UIFont {
        annualScaledFont(for: UIFont.systemFont(ofSize: 11))
    }

    /// 年度报告月柱顶篇数标签。定版值：12 bold，scaled（预览 v5 P16 柱顶标签）。
    static func annualReportMonthCountFont() -> UIFont {
        annualScaledFont(for: UIFont.systemFont(ofSize: 12, weight: .bold))
    }

    /// 年度报告季篇数。定版值：40 衬线 semibold，scaled（预览 v5 .s-num）。
    static func annualReportSeasonNumFont() -> UIFont {
        annualScaledFont(for: serifDesign(for: UIFont.systemFont(ofSize: 40, weight: .semibold)))
    }

    /// 年度报告季篇数单位（篇）。定版值：15 regular，scaled。
    static func annualReportSeasonNumSmallFont() -> UIFont {
        annualScaledFont(for: UIFont.systemFont(ofSize: 15))
    }

    /// 年度报告季名。定版值：17 bold，scaled（预览 v5 .s-name）。
    static func annualReportSeasonNameFont() -> UIFont {
        annualScaledFont(for: UIFont.systemFont(ofSize: 17, weight: .bold))
    }

    /// 年度报告当季词胶囊。定版值：13 bold，scaled（预览 v5 .s-word）。
    static func annualReportSeasonWordFont() -> UIFont {
        annualScaledFont(for: UIFont.systemFont(ofSize: 13, weight: .bold))
    }

    /// 年度报告票根日期。定版值：26 衬线 semibold，scaled（预览 v5 票根卡日期）。
    static func annualReportTicketDateFont() -> UIFont {
        annualScaledFont(for: serifDesign(for: UIFont.systemFont(ofSize: 26, weight: .semibold)))
    }

    /// 年度报告结尾句。定版值：30 衬线 semibold，scaled（预览 v5 .final-line）。
    static func annualReportFinalLineFont() -> UIFont {
        annualScaledFont(for: serifDesign(for: UIFont.systemFont(ofSize: 30, weight: .semibold)))
    }

    /// 年度报告心情次数（×N）。定版值：26 衬线 semibold，scaled（预览 v5 .m-cnt）。
    static func annualReportMoodCountFont() -> UIFont {
        annualScaledFont(for: serifDesign(for: UIFont.systemFont(ofSize: 26, weight: .semibold)))
    }

    /// 年度报告心情名。定版值：16 bold，scaled（预览 v5 .m-name）。
    static func annualReportMoodNameFont() -> UIFont {
        annualScaledFont(for: UIFont.systemFont(ofSize: 16, weight: .bold))
    }

    /// 年度报告书页数（约 N 页）。定版值：32 衬线 semibold，scaled（预览 v5 书页卡）。
    static func annualReportBookNumFont() -> UIFont {
        annualScaledFont(for: serifDesign(for: UIFont.systemFont(ofSize: 32, weight: .semibold)))
    }

    /// 年度报告书页数单位（页）。定版值：17 regular，scaled。
    static func annualReportBookNumSmallFont() -> UIFont {
        annualScaledFont(for: UIFont.systemFont(ofSize: 17))
    }

    /// 年度报告底带数字。定版值：34 衬线 semibold，scaled（预览 v5 .band-num）。
    static func annualReportBandNumFont() -> UIFont {
        annualScaledFont(for: serifDesign(for: UIFont.systemFont(ofSize: 34, weight: .semibold)))
    }

    /// 年度报告底带数字单位（篇）。定版值：17 regular，scaled。
    static func annualReportBandNumSmallFont() -> UIFont {
        annualScaledFont(for: UIFont.systemFont(ofSize: 17))
    }

    /// 年度报告常写的词。定版值：15 semibold，scaled（预览 v5 词行）。
    static func annualReportWordFont() -> UIFont {
        annualScaledFont(for: UIFont.systemFont(ofSize: 15, weight: .semibold))
    }

    /// 年度报告标签。定版值：15 bold，scaled（预览 v5 标签行）。
    static func annualReportTagFont() -> UIFont {
        annualScaledFont(for: UIFont.systemFont(ofSize: 15, weight: .bold))
    }

    /// 年度报告出现次数（×N）。定版值：13 bold，scaled（预览 v5 .occ）。
    static func annualReportOccFont() -> UIFont {
        annualScaledFont(for: UIFont.systemFont(ofSize: 13, weight: .bold))
    }

    /// 年度报告节日名。定版值：12 regular，scaled（预览 v5 节日行名字）。
    static func annualReportFestNameFont() -> UIFont {
        annualScaledFont(for: UIFont.systemFont(ofSize: 12))
    }

    /// 年度报告按钮（出发／分享）。定版值：17 bold，scaled（预览 v5 .btn）。
    static func annualReportButtonFont() -> UIFont {
        annualScaledFont(for: UIFont.systemFont(ofSize: 17, weight: .bold))
    }

    /// 年度报告城市 chip。定版值：17 bold，scaled（预览 v5 .chip）。
    static func annualReportChipFont() -> UIFont {
        annualScaledFont(for: UIFont.systemFont(ofSize: 17, weight: .bold))
    }

    /// 年度报告冷知识大字。定版值：34 衬线 semibold，scaled（预览 v6 .fact-big；
    /// 感叹号用 44，调用方传 pointSize）。
    static func annualReportFactBigFont(pointSize: CGFloat = 34) -> UIFont {
        annualScaledFont(for: serifDesign(for: UIFont.systemFont(ofSize: pointSize, weight: .semibold)))
    }

    /// 年度报告冷知识引文（最长句卡片）。定版值：14 系统字常规，scaled
    /// （品牌审查 2026-12-18：小字阅读位不用衬线，年报大标题衬线保留）。
    static func annualReportFactQuoteFont() -> UIFont {
        annualScaledFont(for: UIFont.systemFont(ofSize: 14))
    }


    /// 语义：登录改版展示标题（欢迎页标语／登录区标题／邮箱页标题／资料页标题）。
    /// 定版值：28 bold，scaled。登录改版（2026-11-26，预览 v3）新增，与预览里的大标题一致；
    /// 不复用 heroNameFont（24 heavy 衬线——衬线只留规范列出的 10 处展示标题，登录改版标题不在其中）。
    static func welcomeDisplayFont() -> UIFont {
        scaledFont(for: UIFont.systemFont(ofSize: 28, weight: .bold))
    }

    /// 语义：欢迎页法律行。定版值：12 regular，scaled（2026-12-14 字阶整档升
    /// 定版例外：欢迎／引导截图版式不动，不随 caption 升 13）。
    static func welcomeLegalFont() -> UIFont {
        scaledFont(for: UIFont.systemFont(ofSize: 12))
    }


    /// 语义：输入框文字。定版值：16 regular，scaled。登录改版（2026-11-26）新增；
    /// 与旧登录页字段字号同值（旧代码写 ofSize: 16，lint 只认语义入口，故立新入口）。
    static func fieldFont() -> UIFont {
        scaledFont(for: UIFont.systemFont(ofSize: 16))
    }


    /// 语义：小头像首字（卡片／详情页头像首字母）。定版值：16 bold，scaled
    /// （三套审查 G10 新增，N2/M5 迁移用）。
    static func avatarInitialSmallFont() -> UIFont {
        scaledFont(for: UIFont.systemFont(ofSize: 16, weight: .bold))
    }

    /// 语义：分段器选中态。定版值：15 semibold，scaled（规范第 11 节，2026-11-04 Li 补定）。
    static func smallSemiboldFont() -> UIFont {
        scaledFont(for: UIFont.systemFont(ofSize: 15, weight: .semibold))
    }

    /// 语义：小节标题。定版值：15 bold（2026-12-14 字阶残留升 14→15，与 secondary 同档），scaled（规范第 11 节，2026-11-11 审计第二轮 ①-1 新增；词汇详情「月份分布」标题）。
    static func sectionTitleFont() -> UIFont {
        scaledFont(for: UIFont.systemFont(ofSize: 15, weight: .bold))
    }

    /// 语义：实况角标（照片上「实况」小标签）。定版值：11 bold，scaled（规范第 11 节，2026-11-08 Li 定，T3-D2；与网页版 liveBadgeHtml 同款 11pt）。
    static func liveBadgeFont() -> UIFont {
        scaledFont(for: UIFont.systemFont(ofSize: 11, weight: .bold))
    }




    // MARK: - Plus 会员页（A 方向重做，2026-11-29）

    /// 语义：Plus paywall 大标题（2026-12-11 截图版：“开通 👑Plus，
    /// 日记写得更尽兴。”两行左对齐）。定版值：34 bold，scaled（2026-12-13 按 Li 截图一比一量测）
    /// （.largeTitle 曲线；超大字号档下标题换行，不撑破）。
    static func plusPaywallTitleFont() -> UIFont {
        scaledFont(for: UIFont.boldSystemFont(ofSize: 34), textStyle: .largeTitle)
    }

    /// 语义：套餐卡主价（¥6 / ¥25 / ¥68）。定版值：36 bold，scaled（2026-12-13 按 Li 截图一比一量测）。
    static func plusPlanPriceFont() -> UIFont {
        scaledFont(for: UIFont.systemFont(ofSize: 36, weight: .bold))
    }

    /// 语义：Plus 价格卡题（皇冠＋Beary Plus）。定版值：20 bold，scaled
    /// （2026-12-13 按 Li 截图一比一量测）。
    static func plusCardTitleFont() -> UIFont {
        scaledFont(for: UIFont.systemFont(ofSize: 20, weight: .bold))
    }

    /// 语义：Plus 页「把这一年，好好留下来。」保持行。定版值：17 系统字，scaled
    /// （品牌审查 2026-12-18：正文大小不用衬线）。
    static func plusKeepLineFont() -> UIFont {
        scaledFont(for: UIFont.systemFont(ofSize: 17))
    }

    /// 语义：个人页词汇指纹标题。定版值：22 heavy 系统字，scaled
    /// （品牌审查 2026-12-18：日常页标题不用衬线）。
    static func wordprintTitleFont() -> UIFont {
        scaledFont(for: UIFont.systemFont(ofSize: 22, weight: .heavy))
    }

    /// 语义：Plus 页小字说明（套餐副行、卡下说明、展开卡说明）。定版值：11 regular，scaled。
    static func plusNoteFont() -> UIFont {
        scaledFont(for: UIFont.systemFont(ofSize: 11, weight: .regular))
    }


    /// 语义：Plus 票根卡次要字（省钱行／取消行／价后缀）。定版值：13 regular，
    /// scaled（2026-12-14 字阶整档升定版例外：票根版式不动，不随 secondary 升 15；
    /// 页尾 CTA／续费行／法律行在票根外，随整档升，不走本入口）。
    static func plusTicketSecondaryFont() -> UIFont {
        scaledFont(for: UIFont.systemFont(ofSize: 13))
    }

    /// 语义：Plus 票根卡次要半粗字（气泡／自动续费行）。定版值：13 semibold，
    /// scaled（同 plusTicketSecondaryFont，票根版式例外）。
    static func plusTicketSecondarySemiboldFont() -> UIFont {
        scaledFont(for: UIFont.systemFont(ofSize: 13, weight: .semibold))
    }
    /// 语义：粗体标题（页内标题／模块标题／通知标题）。定版值：16 bold，scaled。
    /// 本批新立：16 bold 此前无角色，标题类 14 处迁入；头像首字母、计数、
    /// 按钮标题、capped 固定容器各留原写法（见核对 NOTES）。
    static func titleBoldFont() -> UIFont {
        scaledFont(for: UIFont.systemFont(ofSize: 16, weight: .bold))
    }

    /// 语义：小号粗体文本（@ 行人名、12pt 粗体小按钮）。定版值：12 bold，scaled。
    /// 本批新立：12 bold 此前无角色；头像首字母 1 处留原写法。
    static func smallBoldFont() -> UIFont {
        scaledFont(for: UIFont.systemFont(ofSize: 12, weight: .bold))
    }

    /// 语义：同步缝线状态字。定版值：11 semibold，scaled 跟系统字号
    /// （2026-12-20 批3 1F：旧写死 11pt 不缩放；基准值不变，
    /// 大字号下随系统放大，缝线 36 高内单行居中）。
    static func syncSeamFont() -> UIFont {
        scaledFont(for: UIFont.systemFont(ofSize: 11, weight: .semibold))
    }

    /// 语义：微型辅助字（表情名、头像下小名）。定版值：11 regular，scaled。
    /// 本批新立：11 regular 此前无角色；固定构图页 1 处留原写法。
    static func tinyCaptionFont() -> UIFont {
        scaledFont(for: UIFont.systemFont(ofSize: 11))
    }
}
