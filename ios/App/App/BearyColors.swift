import UIKit

// 动态色 token（与 SceneDelegate 原生栏、网页三色制同值）。
// 本文件刻意只依赖 UIKit、不引用任何 App 内类型，以便同时编进 App target
// 与 BearyCoreTests target（与过去的自己单测共用；见 #555 修红）。
// 原在 BearyNativeCommon.swift 内，#555 后 PastSelf 改走本 token，测试 target
// 单独编译 BearyPastSelf.swift 时找不到它，故抽成独立文件、双 target 注册。

enum BearyColors {
    static var ink: UIColor { UIColor { t in t.userInterfaceStyle == .dark ? UIColor(white: 0.96, alpha: 1) : .black } }
    // 审查批2-30：Increase Contrast 开启时才加深／提亮（默认微明度不动）：
    // 次级文字与图标浅色 0.40→0.25、深色 0.66→0.82。
    static var gray: UIColor { UIColor { t in
        if t.accessibilityContrast == .high {
            return t.userInterfaceStyle == .dark ? UIColor(white: 0.82, alpha: 1) : UIColor(white: 0.25, alpha: 1)
        }
        return t.userInterfaceStyle == .dark ? UIColor(white: 0.66, alpha: 1) : UIColor(white: 0.40, alpha: 1)
    } }
    /// 图标三档（2026-12-08 图标明暗统一，Li 定）：导航／主操作走 iconPrimary，
    /// 次级操作／chevron 走 iconSecondary，正文元信息徽标走 iconSubtle。
    /// 只收 tint 口径，不改任何颜色值：iconPrimary＝ink、iconSecondary＝gray、
    /// iconSubtle＝timelineIconGray（浅 #8E8E93／深 0.66 白）。
    static var iconPrimary: UIColor { ink }
    static var iconSecondary: UIColor { gray }
    static var iconSubtle: UIColor { timelineIconGray }
    static var orange: UIColor { UIColor(red: 1.0, green: 0.584, blue: 0.0, alpha: 1) }
    /// 收藏选中金：浅 #B8860B／深 #FFCC00（2026-11-21 Li 定，规范 v12 选 1：收藏选中色从 orange 换暖金，
    /// 橙只留给公开档位；单值 #FFCC00 浅色对白底仅 1.51:1、不到非文本 3:1 线，故拆深浅）。
    /// 浅色对白底约 3.25:1、深色对黑底约 13.89:1，均 ≥3:1。只用于收藏选中态；
    /// 公开 pill／公开橙边／FAB／置顶等仍走 orange，不动。
    static var bookmarkGold: UIColor { UIColor { t in t.userInterfaceStyle == .dark ? UIColor(red: 1.0, green: 204.0/255.0, blue: 0.0, alpha: 1) : UIColor(red: 184.0/255.0, green: 134.0/255.0, blue: 11.0/255.0, alpha: 1) } }
    /// 品牌橙上的固定前景色（深墨色，视觉清单第 5 项）：固定纯黑，不随深浅切换。
    /// 不用 ink——ink 深色下是近白，放在固定橙底上会变白字（白字/橙底对比度
    /// 仅约 2.20:1，见 #508 注释）；onBrand 在深浅两模式下恒为墨色，
    /// 橙底对比度约 9.55:1。只用于橙底前景，不替代通用 ink。
    static var onBrand: UIColor { .black }
    /// 语义红：网页 --red #e5484d，浅深同值（失败徽标／横幅底等非文字语义红
    /// 走这里，不用 systemRed；删除类与错误文字走 destructiveText）。
    static var red: UIColor { UIColor(red: 0.898, green: 0.282, blue: 0.302, alpha: 1) }
    /// 删除／错误文字用深红（第十四轮审计 A1＋二-3，2026-11-12 Li 定版）：
    /// 浅 #C92A2A / 深 #FF6B61，白底／黑底对比均 ≥4.5:1。
    /// 只用于删除类与错误文字前景；描边走 BearyColors.alpha(destructiveText, 0.45)。
    /// 失败徽标／横幅底等非文字语义红仍走 red，点赞填色仍走 likeRed，不动。
    static var destructiveText: UIColor { UIColor { t in
        // M1+M8 高对比：浅色钉死加深目标值 #C92A2A（与正常值相同，防日后改浅）；
        // 深色 #FF6B61 黑底对比已达标，保持。
        if t.accessibilityContrast == .high, t.userInterfaceStyle != .dark {
            return UIColor(red: 201.0/255.0, green: 42.0/255.0, blue: 42.0/255.0, alpha: 1)
        }
        return t.userInterfaceStyle == .dark ? UIColor(red: 1.0, green: 107.0/255.0, blue: 97.0/255.0, alpha: 1) : UIColor(red: 201.0/255.0, green: 42.0/255.0, blue: 42.0/255.0, alpha: 1)
    } }
    /// 点赞填色：亮红 #ff3b30（2026-10-29 Li 定，明显亮于语义红 #e5484d；仅点赞入口用——
    /// 删除按钮走 destructiveText，语义红仍走 red，收藏点亮走 bookmarkGold（2026-11-21 v12），不动）。
    /// 刻意不用 .systemRed：深色 systemRed 为 #FF453A，与本值 #FF3B30 不同（M2 审计：与网页同值，故留字面量）。
    static var likeRed: UIColor { UIColor(red: 1.0, green: 59.0/255.0, blue: 48.0/255.0, alpha: 1) }
    /// 已开通／禁用 CTA 置灰色（Plus 页已开通态与景深页禁用态共用，v32 定版：浅 #ECECEC 底＋#616161 字／深 #2C2C30 底＋#A1A1A6 字；2026-12-05 三套审查 L1：浅色 #9A9A9A 白底仅 2.38:1、深色 #8E8E93 仅 4.27:1，均未达 4.5:1）。
    static var disabledCTAButtonBackground: UIColor { UIColor { t in t.userInterfaceStyle == .dark ? UIColor(red: 44.0/255.0, green: 44.0/255.0, blue: 48.0/255.0, alpha: 1) : UIColor(red: 236.0/255.0, green: 236.0/255.0, blue: 236.0/255.0, alpha: 1) } }
    static var disabledCTAButtonText: UIColor { UIColor { t in t.userInterfaceStyle == .dark ? UIColor(red: 161.0/255.0, green: 161.0/255.0, blue: 166.0/255.0, alpha: 1) : UIColor(red: 97.0/255.0, green: 97.0/255.0, blue: 97.0/255.0, alpha: 1) } }
    /// 图片上的深色衬底：固定黑色半透明（与 ink 不同——深色下 ink 是近白，白字会看不清）。
    static var scrim: UIColor { UIColor(white: 0, alpha: 0.6) }
    /// 网页 --blue：浅 #007aff / 深 #0a84ff（深色 G 通道精确 132/255，勿再写 0.52）。
    /// 直接走 .systemBlue：两档解析值与网页 --blue 完全一致（M2 审计）。
    static var blue: UIColor { .systemBlue }
    /// 语义绿：网页 --green #2fbf71，深浅同值。
    static var green: UIColor { UIColor(red: 47.0/255.0, green: 191.0/255.0, blue: 113.0/255.0, alpha: 1) }
    /// 压暗语义绿填充：#1F9D63（unslop 28：反馈页亮绿 #2FBF71 是整屏唯一饱和色块，
    /// 只改反馈页状态徽标；BearyColors.green 本身不动）。
    static var deepGreen: UIColor { UIColor(red: 31.0/255.0, green: 157.0/255.0, blue: 99.0/255.0, alpha: 1) }
    /// 正文用深橙（ChatGPT 审计第四类新 token）：浅 #C2410C / 深 #ff9500。
    /// 浅色白底对比约 5.18:1、橙底 0.12 浅底对比约 4.69:1；深色黑底对比约 9.55:1。
    /// 只用于文字前景；图标/FAB/大号文字/描边仍走 orange，收藏选中走 bookmarkGold，不动。
    /// 唯一例外（第十轮 #13）：系统通知图标（19pt 信封，橙 14% 底）浅色对比仅
    /// 约 2.20:1，浅色改走本 token（深色与 orange 同值 #ff9500，不变）。
    static var deepOrangeText: UIColor { UIColor { t in
        // M1+M8 高对比：浅色钉死加深目标值 #C2410C（与正常值相同，防日后改浅）；
        // 深色 #ff9500 黑底对比已达标，保持。
        if t.accessibilityContrast == .high, t.userInterfaceStyle != .dark {
            return UIColor(red: 194.0/255.0, green: 65.0/255.0, blue: 12.0/255.0, alpha: 1)
        }
        return t.userInterfaceStyle == .dark ? UIColor(red: 1.0, green: 0.584, blue: 0.0, alpha: 1) : UIColor(red: 194.0/255.0, green: 65.0/255.0, blue: 12.0/255.0, alpha: 1)
    } }
    /// 正文用深绿（同上）：浅 #166534 / 深 #34C759（系统绿亮值）。
    /// 浅色白底对比约 7.13:1、绿底 0.12 浅底对比约 6.42:1；深色黑底对比约 9.46:1。
    /// 只用于文字前景；语义绿填充 #2fbf71 底色不动。
    /// 刻意不用 .systemGreen：浅色 #166534 非系统值，深色 #34C759 是 systemGreen 的浅色值
    ///（深色 systemGreen 为 #30D158），两档都与 .systemGreen 不等（M2 审计：与网页同值，故留字面量）。
    static var deepGreenText: UIColor { UIColor { t in t.userInterfaceStyle == .dark ? UIColor(red: 52.0/255.0, green: 199.0/255.0, blue: 89.0/255.0, alpha: 1) : UIColor(red: 22.0/255.0, green: 101.0/255.0, blue: 52.0/255.0, alpha: 1) } }
    /// 正文用深蓝（G6 对比度修复，2026-11-21）：浅 #0066CC / 深 #0A84FF。
    /// 浅色白底对比约 5.57:1、蓝 13% 底对比约 4.71:1；深色黑底对比约 5.39:1、
    /// 蓝 13% 深底对比约 4.77:1，均 ≥4.5:1。只用于私密 pill 文字前景；
    /// 图标／描边／填充仍走 blue，不动。
    static var deepBlueText: UIColor { UIColor { t in t.userInterfaceStyle == .dark ? UIColor(red: 10.0/255.0, green: 132.0/255.0, blue: 1.0, alpha: 1) : UIColor(red: 0.0, green: 102.0/255.0, blue: 204.0/255.0, alpha: 1) } }
    /// 开关绿：iOS 系统绿 #34C759（UISwitch onTintColor 用；引导页提醒开关与
    /// ID 卡 Plus 预览开关共用）。固定 RGB，不随深浅变——两处原值皆然；
    /// 深色下不用 systemGreen（其深色值更亮，会改现有外观）。
    static var switchGreen: UIColor { UIColor(red: 52.0/255.0, green: 199.0/255.0, blue: 89.0/255.0, alpha: 1) }
    /// 分隔线（2026-12-14 统一优化批1）：改 alpha 叠色，叠在任意 surface 上
    /// 深浅一致——浅 rgba(60,60,67,.12)／深白 8%（旧实色浅 0.86 白／深 #3A3A40
    /// 叠在 surface1/2 上与白底上深浅不一）。高对比保留加深：alpha 三倍
    /// （浅 .36／深白 24%），不回退旧实色值。
    static var line: UIColor { UIColor { t in
        if t.accessibilityContrast == .high {
            return t.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.24) : UIColor(red: 60.0/255.0, green: 60.0/255.0, blue: 67.0/255.0, alpha: 0.36)
        }
        return t.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.08) : UIColor(red: 60.0/255.0, green: 60.0/255.0, blue: 67.0/255.0, alpha: 0.12)
    } }
    /// 网页 --bg：浅 #fff / 深 #0B0B0D（2026-11-07 微明度定版推翻 2026-10-27 纯黑决定：
    /// 深色底由纯黑抬为 #0B0B0D，页面分层改走 surface0~3 的明度阶）。
    /// 全 App 深色面（页面底、窗口底、容器底、玻璃 tint 基色）均走本变量，改一处即全跟走。
    /// 注意：裁剪页/灯箱的纯黑底、遮罩 scrim、阴影色是故意的黑，不走本变量，一律不动。
    static var bg: UIColor { UIColor { t in t.userInterfaceStyle == .dark ? UIColor(red: 11.0/255.0, green: 11.0/255.0, blue: 13.0/255.0, alpha: 1) : .white } }
    /// 页面分层（2026-11-07 微明度定版，2026-12-14 统一优化批1改值）：
    /// surface0 页面底（与 bg 同值）、surface1 页上卡片（深 #17171B／浅 #F2F2F7）、
    /// surface2 输入框／chip／嵌块（深 #1F1F24／浅 #EAEAEA 不变）、
    /// surface3 sheet／弹窗（深 #1F1F25／浅 #F2F2F7，2026-12-14 Li 定调暗：
    /// 旧深 #26262C／浅纯白太亮、与背景脱离，压暗一档与页面融合）。
    /// 高对比分支等比拉大阶差（深色按与 bg 的明度差 ×1.7、浅色逐档加深），
    /// 且 surface3 高对比不再与 surface1 同值。
    static var surface0: UIColor { UIColor { t in t.userInterfaceStyle == .dark ? UIColor(red: 11.0/255.0, green: 11.0/255.0, blue: 13.0/255.0, alpha: 1) : .white } }
    // 审查批2-30：高对比时 surface 阶差拉大（浅色逐档加深、深色逐档提亮），
    // 仅 accessibilityContrast=.high 生效，默认微明度一字不动。
    static var surface1: UIColor { UIColor { t in
        if t.accessibilityContrast == .high {
            return t.userInterfaceStyle == .dark ? UIColor(red: 31.0/255.0, green: 31.0/255.0, blue: 37.0/255.0, alpha: 1) : UIColor(red: 229.0/255.0, green: 229.0/255.0, blue: 234.0/255.0, alpha: 1)
        }
        return t.userInterfaceStyle == .dark ? UIColor(red: 23.0/255.0, green: 23.0/255.0, blue: 27.0/255.0, alpha: 1) : UIColor(red: 242.0/255.0, green: 242.0/255.0, blue: 247.0/255.0, alpha: 1)
    } }
    static var surface2: UIColor { UIColor { t in
        if t.accessibilityContrast == .high {
            return t.userInterfaceStyle == .dark ? UIColor(red: 45.0/255.0, green: 45.0/255.0, blue: 52.0/255.0, alpha: 1) : UIColor(red: 212.0/255.0, green: 212.0/255.0, blue: 212.0/255.0, alpha: 1)
        }
        return t.userInterfaceStyle == .dark ? UIColor(red: 31.0/255.0, green: 31.0/255.0, blue: 36.0/255.0, alpha: 1) : UIColor(red: 234.0/255.0, green: 234.0/255.0, blue: 234.0/255.0, alpha: 1)
    } }
    static var surface3: UIColor { UIColor { t in
        if t.accessibilityContrast == .high {
            // 浅色高对比仍纯白：与加深后的 surface1 阶差反而拉大，不再压灰。
            return t.userInterfaceStyle == .dark ? UIColor(red: 57.0/255.0, green: 57.0/255.0, blue: 66.0/255.0, alpha: 1) : .white
        }
        return t.userInterfaceStyle == .dark ? UIColor(red: 31.0/255.0, green: 31.0/255.0, blue: 37.0/255.0, alpha: 1) : UIColor(red: 242.0/255.0, green: 242.0/255.0, blue: 247.0/255.0, alpha: 1)
    } }
    /// 顶栏底（unslop 06：标签页顶栏灰底统一口径）：浅色纯白／深色 surface1。
    /// 浅色与页面底同值（白），深色比页面底高一档、与卡片同值。
    static var topBar: UIColor { UIColor { t in t.userInterfaceStyle == .dark ? BearyColors.surface1.resolvedColor(with: t) : .white } }
    /// 底部弹窗内卡片底兜底（Threads 式分组，2026-11-30 Li 定）：
    /// 分组弹窗实际卡色由 groupedSheetCard 覆盖（见下），本值只作
    /// BearySheetCardView 未覆盖时的兜底——浅 surface1／深 surface2，
    /// 与调暗后弹窗底同档相近，新增用处须显式选 groupedSheetCard
    /// 或与底错开一档。直接 resolved 跟随两档 token（含高对比分支），
    /// 不再写死数值。卡片无描边（2026-12-06 Li 定：分层只用颜色
    /// 微明度区分，不加描边框）；边界靠底色差＋圆角剪影＋16pt 边距认出。
    static var sheetCard: UIColor { UIColor { t in
        t.userInterfaceStyle == .dark ? BearyColors.surface2.resolvedColor(with: t) : BearyColors.surface1.resolvedColor(with: t)
    } }
    /// 选项弹窗微明度分组专用底/卡（2026-12-14 Li 定，Threads 式灰底白卡；
    /// 同日 Li 再定调暗：旧浅底 #F2F2F7／白卡、深底 #17171B／卡 #26262C
    /// 太亮与背景脱离，底卡各压暗一档、微明度差保留）：底浅 #E5E5EB／
    /// 深 #13131A，卡浅 #F2F2F7／深 #1F1F25（卡与普通弹窗 surface3 同档）。
    /// 普通弹窗（含网格/公告/草稿等未分组者）底走 surface3 同值，
    /// 两套底已对齐同档，不再并存两套亮度。
    static var groupedSheetBackground: UIColor { UIColor { t in
        t.userInterfaceStyle == .dark ? UIColor(red: 19.0/255.0, green: 19.0/255.0, blue: 26.0/255.0, alpha: 1) : UIColor(red: 229.0/255.0, green: 229.0/255.0, blue: 235.0/255.0, alpha: 1)
    } }
    static var groupedSheetCard: UIColor { BearyColors.surface3 }
    /// 时间线可见性裸图标灰：浅色保持 v3 值 #8e8e93；深色纯黑底上该值
    /// 对比偏弱，改走 BearyColors.gray（深色约 0.66 白）。时间文字仍走
    /// BearyColors.gray，不跟这个值走（此处只是深色与它同值）。
    static var timelineIconGray: UIColor { UIColor { t in
        // 审查批2-30：次级图标浅色高对比时加深（#8E8E93→#5A5A5E），深色跟 gray 提亮。
        if t.accessibilityContrast == .high, t.userInterfaceStyle != .dark {
            return UIColor(red: 90.0/255.0, green: 90.0/255.0, blue: 94.0/255.0, alpha: 1)
        }
        return t.userInterfaceStyle == .dark ? BearyColors.gray.resolvedColor(with: t) : UIColor(red: 142.0/255.0, green: 142.0/255.0, blue: 147.0/255.0, alpha: 1)
    } }
    /// 跨月日期文字（2026-12-05 三套审查 L-09）：浅 #666666（白底约 5.74:1）；
    /// 深色 #A1A1A6（浅色值在深底上不足 4.5:1，故深色另取亮灰）。
    static var timelineOffMonthText: UIColor { UIColor { t in t.userInterfaceStyle == .dark ? UIColor(red: 161.0/255.0, green: 161.0/255.0, blue: 166.0/255.0, alpha: 1) : UIColor(red: 102.0/255.0, green: 102.0/255.0, blue: 102.0/255.0, alpha: 1) } }
    /// 网页 --hov：浅 rgba(17,17,20,.06) / 深 rgba(244,244,248,.08)（悬停/按压底色）。
    static var hov: UIColor { UIColor { t in t.userInterfaceStyle == .dark ? UIColor(red: 244.0/255.0, green: 244.0/255.0, blue: 248.0/255.0, alpha: 0.08) : UIColor(red: 17.0/255.0, green: 17.0/255.0, blue: 20.0/255.0, alpha: 0.06) } }
    /// C6：按当前 trait 重解 base 色再降透明度的动态色。0.13 透明底
    /// （私密 pill 蓝底、草稿 chip 灰底、图片未保存红底等）一律走这里，
    /// 不得对动态色直接 withAlphaComponent——后者会在生成时固化当前
    /// trait 的解析值，深浅切换后不再跟随。固定色（橙/红/绿）重解后不变，
    /// 同样可走本方法。

    /// 失败横幅底色：底色混 12% 语义红（DM 会话列表与好友列表的刷新失败横幅共用）。
    static func failureBannerBackground() -> UIColor {
        UIColor { trait in
            let base = BearyColors.bg.resolvedColor(with: trait)
            let tint = BearyColors.red.resolvedColor(with: trait)
            var baseR: CGFloat = 0, baseG: CGFloat = 0, baseB: CGFloat = 0, baseA: CGFloat = 0
            var tintR: CGFloat = 0, tintG: CGFloat = 0, tintB: CGFloat = 0, tintA: CGFloat = 0
            base.getRed(&baseR, green: &baseG, blue: &baseB, alpha: &baseA)
            tint.getRed(&tintR, green: &tintG, blue: &tintB, alpha: &tintA)
            let a: CGFloat = 0.12
            return UIColor(red: tintR * a + baseR * (1 - a),
                           green: tintG * a + baseG * (1 - a),
                           blue: tintB * a + baseB * (1 - a),
                           alpha: 1)
        }
    }

    static func alpha(_ color: UIColor, _ alpha: CGFloat) -> UIColor {
        return UIColor { trait in
            color.resolvedColor(with: trait).withAlphaComponent(alpha)
        }
    }
}

/// 圆角唯一档（规格附录第 6 项已定，#790 立档）：角色圆角（卡片／容器／按钮）统一 12。
/// 例外（不在此档内）：高度一半的药丸／圆形（公式或等值字面量）、999 全圆角、
/// 0 方角、微元素（点／线／抓手／复选框小角）、引用卡走 small 8、
/// 底 sheet 悬浮圆角上 28／下同心走 BearySheetChrome（不在此档）。
/// 放本文件不放 BearyNativeCommon.swift：本文件双 target 共用（见文件头 #555 注释），
/// BearyPastSelf.swift 在 BearyCoreTests target 内用它，#790 修红（test 找不到 BearyCorners）。
enum BearyCorners {
    /// 小圆角（2026-12-14 批1补档）：引用卡／小缩略图等 8 档，
    /// 此前无 token 是裸 8/9.5/10/11 散写的主因；新代码走本值，
    /// 存量散写随各页批次收口，本支不逐处迁。
    static let small: CGFloat = 8
    static let single: CGFloat = 12
    /// 选项弹窗微明度分组卡圆角（2026-12-14 Li 定）：16。
    static let groupedCard: CGFloat = 16
    /// 大卡圆角（Plus 价格卡现行值）：20。权益小卡仍走 single，
    /// 两档是否并一档属可见改动，待预览定版后再动数值。
    static let cardLarge: CGFloat = 20
    /// 小徽章圆角（Plus 页“最划算”胶囊）：6。
    static let badge: CGFloat = 6
}

/// Application Support 目录共享入口（可复用扫查第七遍第 7 条）：
/// 21 处原先各写 `FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first`，
/// 目录一旦换位置（如迁 group container）只改这里。取不到目录时返回 nil，
/// 各调用点保留自己的 else 分支（return nil／return），不一刀切。
/// 放本文件不放 BearyNativeCommon.swift：后者不在 BearyCoreTests target 内，
/// EntrySyncStore／DraftFiles 两处在测试 target 里编不过（#790 同款处理）。
extension FileManager {
    static var appSupportDirectory: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
    }
}
