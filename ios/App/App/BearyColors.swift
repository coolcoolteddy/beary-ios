import Security
import UIKit
import ImageIO

// 动态色 token（与 SceneDelegate 原生栏、网页三色制同值）。
// 本文件刻意只依赖 UIKit、不引用任何 App 内类型，以便同时编进 App target
// 与 BearyCoreTests target（双 target 共用；见 #555 修红）。
// 原在 BearyNativeCommon.swift 内，测试 target 单独编译双 target
// 文件时找不到它，故抽成独立文件、双 target 注册。

enum BearyColors {
    // PaperFinal: the leaf is almost white, unlike the warm gray empty-state surfaces.
    static var diaryPaper: UIColor { UIColor { traits in
        if traits.accessibilityContrast == .high { return surface1Warm.resolvedColor(with: traits) }
        return traits.userInterfaceStyle == .dark
            ? UIColor(red: 48/255, green: 46/255, blue: 43/255, alpha: 1)
            : UIColor(red: 1, green: 254/255, blue: 250/255, alpha: 1)
    } }
    static var identityPaper: UIColor { UIColor(red: 238/255, green: 223/255, blue: 197/255, alpha: 1) }
    static var diaryGrain: UIColor { UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 224/255, green: 212/255, blue: 187/255, alpha: 32/255)
            : UIColor(red: 166/255, green: 146/255, blue: 117/255, alpha: 45/255)
    } }
    static var diaryShadow: UIColor { UIColor(red: 65/255, green: 41/255, blue: 16/255, alpha: 1) }

    static var ink: UIColor { UIColor { t in t.userInterfaceStyle == .dark ? UIColor(white: 0.92, alpha: 1) : .black } }
    // 审查批2-30：Increase Contrast 开启时才加深／提亮：
    // 次级文字与图标浅色 0.40→0.25、深色 0.72→0.85。
    // 2026-12-15 Li 定灰字提亮：深色 0.66→0.72（深底现为 bg #101010，见下方 bg；旧底对比数已过期）；浅色 0.40 不动——白底
    // 5.74:1、surface1 5.15:1、分组底 4.58:1 已达 17pt 以下文字
    // 4.5:1 线，再提亮（变浅）会跌破。全 App 次要灰字（日期／地址／
    // 天气／评论时间／占位等）同走本 token，一处改全跟走。
    static var gray: UIColor { UIColor { t in
        if t.accessibilityContrast == .high {
            return t.userInterfaceStyle == .dark ? UIColor(white: 0.85, alpha: 1) : UIColor(white: 0.25, alpha: 1)
        }
        return t.userInterfaceStyle == .dark ? UIColor(white: 0.72, alpha: 1) : UIColor(white: 0.40, alpha: 1)
    } }
    /// 轮播指示点（2026-12-15 Li 定手绘感圆点）：当前点走 deepOrangeText
    /// （浅 #C2410C／深 #FF9500，2026-12-17 UI 视觉审查：品牌橙浅底
    /// 2.2:1 不到非文字 3:1），其余暖灰——浅 #8C8072（白底约 3.9:1、
    /// 暖底 #F3EDE4 上约 3.3:1）／深 #7A6E60（bg 上约 3.9:1）；高对比时
    /// 暖灰再加深／提亮一档。只用于轮播圆点，不替代 gray 文字。
    static var carouselDotInactive: UIColor { UIColor { t in
        if t.accessibilityContrast == .high {
            return t.userInterfaceStyle == .dark ? UIColor(red: 0.62, green: 0.56, blue: 0.48, alpha: 1) : UIColor(red: 0.45, green: 0.39, blue: 0.31, alpha: 1)
        }
        return t.userInterfaceStyle == .dark ? UIColor(red: 122.0/255.0, green: 110.0/255.0, blue: 96.0/255.0, alpha: 1) : UIColor(red: 140.0/255.0, green: 128.0/255.0, blue: 114.0/255.0, alpha: 1)
    } }
    /// 轮播完整显示（aspect fit）暖底（2026-12-15 Li 定：空白处暖底
    /// 衔接，不黑边硬切）：浅 #F3EDE4／深 #211D19，与页面底同明度
    /// 阶、只带一点暖。只用于轮播／详情单图槽位底。
    static var carouselBackdrop: UIColor { UIColor { t in
        t.userInterfaceStyle == .dark ? UIColor(red: 33.0/255.0, green: 29.0/255.0, blue: 25.0/255.0, alpha: 1) : UIColor(red: 243.0/255.0, green: 237.0/255.0, blue: 228.0/255.0, alpha: 1)
    } }
    static var orange: UIColor { UIColor(red: 1.0, green: 0.584, blue: 0.0, alpha: 1) }
    /// 收藏选中金：浅 #AD7E00／深 #FFCC00（2026-11-21 Li 定，规范 v12 选 1：收藏选中色从 orange 换暖金，
    /// 橙只留给公开档位；单值 #FFCC00 浅色对白底仅 1.51:1、不到非文本 3:1 线，故拆深浅；
    /// 2026-12-17 UI 视觉审查浅色 #B8860B 在卡底 surface1 上 2.92:1，微压一档）。
    /// 浅色对白底约 3.65:1、卡底约 3.27:1、暖卡底约 3.24:1，深色对黑底约 13.89:1，均 ≥3:1。只用于收藏选中态；
    /// 公开 pill／公开橙边／FAB／置顶等仍走 orange，不动。
    static var bookmarkGold: UIColor { UIColor { t in t.userInterfaceStyle == .dark ? UIColor(red: 1.0, green: 204.0/255.0, blue: 0.0, alpha: 1) : UIColor(red: 173.0/255.0, green: 126.0/255.0, blue: 0.0, alpha: 1) } }
    /// 品牌橙上的固定前景色（深墨色，视觉清单第 5 项）：固定纯黑，不随深浅切换。
    /// 不用 ink——ink 深色下是近白，放在固定橙底上会变白字（白字/橙底对比度
    /// 仅约 2.20:1，见 #508 注释）；onBrand 在深浅两模式下恒为墨色，
    /// 橙底对比度约 9.55:1。只用于橙底前景，不替代通用 ink。
    static var onBrand: UIColor { .black }
    /// 骨架块底（2026-12-17 UI 视觉审查收 token，值不变）：浅 white 0.92／
    /// 深 white 0.14，压页面底 bg；扫光带 skeletonShimmerBand。骨架是瞬时
    /// 占位，层次克制不加深（加深会首屏闪现刺眼），只收 raw 色不改值。
    static var skeletonBlock: UIColor { UIColor { t in
        t.userInterfaceStyle == .dark ? UIColor(white: 0.14, alpha: 1) : UIColor(white: 0.92, alpha: 1)
    } }
    static var skeletonShimmerBand: UIColor { UIColor { t in
        t.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.15) : UIColor(white: 1, alpha: 0.65)
    } }
    /// 同步缝线五色（2026-12-17 UI 视觉审查收 token，值不变，原手拼在
    /// BearyChromeTopBar 缝线视图）：暖砂灰底线／橙墨／暖石字／橙点／砖红失败。
    static var seamBase: UIColor { UIColor { t in t.userInterfaceStyle == .dark ? UIColor(red: 58.0/255.0, green: 56.0/255.0, blue: 54.0/255.0, alpha: 1) : UIColor(red: 216.0/255.0, green: 211.0/255.0, blue: 205.0/255.0, alpha: 1) } }
    static var seamInk: UIColor { UIColor { t in t.userInterfaceStyle == .dark ? UIColor(red: 224.0/255.0, green: 109.0/255.0, blue: 47.0/255.0, alpha: 1) : UIColor(red: 242.0/255.0, green: 122.0/255.0, blue: 58.0/255.0, alpha: 1) } }
    static var seamLabel: UIColor { UIColor { t in t.userInterfaceStyle == .dark ? UIColor(red: 142.0/255.0, green: 138.0/255.0, blue: 133.0/255.0, alpha: 1) : UIColor(red: 140.0/255.0, green: 134.0/255.0, blue: 128.0/255.0, alpha: 1) } }
    static var seamDot: UIColor { UIColor(red: 242.0/255.0, green: 122.0/255.0, blue: 58.0/255.0, alpha: 1) }
    static var seamFail: UIColor { UIColor { t in t.userInterfaceStyle == .dark ? UIColor(red: 229.0/255.0, green: 90.0/255.0, blue: 64.0/255.0, alpha: 1) : UIColor(red: 217.0/255.0, green: 78.0/255.0, blue: 52.0/255.0, alpha: 1) } }
    /// 语义红：网页 --red #e5484d，浅深同值（失败徽标／横幅底等非文字语义红
    /// 走这里，不用 systemRed；删除类与错误文字走 destructiveText）。
    static var red: UIColor { UIColor(red: 0.898, green: 0.282, blue: 0.302, alpha: 1) }
    /// 删除／错误文字用深红（第十四轮审计 A1＋二-3，2026-11-12 Li 定版）：
    /// 浅 #C92A2A / 深 #FF6B61，白底／黑底对比均 ≥4.5:1。
    /// 只用于删除类与错误文字前景；描边走 BearyColors.alpha(destructiveText, 0.45)。
    /// 失败徽标／横幅底等非文字语义红仍走 red，粒子填色仍走 likeRed，不动。
    static var destructiveText: UIColor { UIColor { t in
        // M1+M8 高对比：浅色钉死加深目标值 #C92A2A（与正常值相同，防日后改浅）；
        // 深色 #FF6B61 黑底对比已达标，保持。
        if t.accessibilityContrast == .high, t.userInterfaceStyle != .dark {
            return UIColor(red: 201.0/255.0, green: 42.0/255.0, blue: 42.0/255.0, alpha: 1)
        }
        return t.userInterfaceStyle == .dark ? UIColor(red: 1.0, green: 107.0/255.0, blue: 97.0/255.0, alpha: 1) : UIColor(red: 201.0/255.0, green: 42.0/255.0, blue: 42.0/255.0, alpha: 1)
    } }
    /// 登录错误红专用（规范 §7）：浅 #C81E1E／深 #E5484D，只登录页错误文字，
    /// 不与通用危险色 destructiveText 混用。
    static var loginErrorText: UIColor { UIColor { t in t.userInterfaceStyle == .dark ? UIColor(red: 229.0/255.0, green: 72.0/255.0, blue: 77.0/255.0, alpha: 1) : UIColor(red: 200.0/255.0, green: 30.0/255.0, blue: 30.0/255.0, alpha: 1) } }
    /// 粒子填色：亮红 #ff3b30（2026-10-29 Li 定，明显亮于语义红 #e5484d；点赞已删，
    /// 现仅点按粒子效果用，BearyBurstParticles 引用——删除按钮走 destructiveText，
    /// 语义红仍走 red，收藏点亮走 bookmarkGold（2026-11-21 v12），不动）。
    /// 刻意不用 .systemRed：深色 systemRed 为 #FF453A，与本值 #FF3B30 不同（M2 审计：与网页同值，故留字面量）。
    static var likeRed: UIColor { UIColor(red: 1.0, green: 59.0/255.0, blue: 48.0/255.0, alpha: 1) }
    /// 已开通／禁用 CTA 置灰色（Plus 页已开通态与景深页禁用态共用，v32 定版：浅 #ECECEC 底＋#616161 字／深 #2C2C30 底＋#A1A1A6 字；2026-12-05 三套审查 L1：浅色 #9A9A9A 白底仅 2.38:1、深色 #8E8E93 仅 4.27:1，均未达 4.5:1）。
    static var disabledCTAButtonBackground: UIColor { UIColor { t in t.userInterfaceStyle == .dark ? UIColor(red: 44.0/255.0, green: 44.0/255.0, blue: 48.0/255.0, alpha: 1) : UIColor(red: 236.0/255.0, green: 236.0/255.0, blue: 236.0/255.0, alpha: 1) } }
    static var disabledCTAButtonText: UIColor { UIColor { t in t.userInterfaceStyle == .dark ? UIColor(red: 161.0/255.0, green: 161.0/255.0, blue: 166.0/255.0, alpha: 1) : UIColor(red: 97.0/255.0, green: 97.0/255.0, blue: 97.0/255.0, alpha: 1) } }
    /// 图片上的深色衬底：固定黑色半透明（与 ink 不同——深色下 ink 是近白，白字会看不清）。
    /// 与 sheetScrim 分角色同源本文件：图片衬底恒 0.6，弹窗遮罩浅 0.32／深 0.45，
    /// 两者不取同值（衬底要压住图片、遮罩要透出背后页面）。
    static var imageScrim: UIColor { UIColor(white: 0, alpha: 0.6) }
    /// 弹窗遮罩（2026-12-14 Li 定调暗融合）：浅 0.32／深 0.45，动态色按
    /// trait 解析、深浅切换跟随；勿对动态色直接 withAlphaComponent 固化。
    static var sheetScrim: UIColor { UIColor { t in
        UIColor(white: 0, alpha: t.userInterfaceStyle == .dark ? 0.45 : 0.32)
    } }
    /// 网页 --blue：浅 #007aff / 深 #0a84ff（深色 G 通道精确 132/255，勿再写 0.52）。
    /// 直接走 .systemBlue：两档解析值与网页 --blue 完全一致（M2 审计）。
    static var blue: UIColor { .systemBlue }
    /// 压暗语义绿填充：#1F9D63（unslop 28：反馈页亮绿 #2FBF71 是整屏唯一饱和色块，
    /// 只改反馈页状态徽标）。
    static var deepGreen: UIColor { UIColor(red: 31.0/255.0, green: 157.0/255.0, blue: 99.0/255.0, alpha: 1) }
    /// 正文用深橙（ChatGPT 审计第四类新 token）：浅 #C2410C / 深 #ff9500。
    /// 浅色白底对比约 5.18:1、橙底 0.12 浅底对比约 4.69:1；深色黑底对比约 9.55:1。
    /// 文字前景与浅色小面积前景（小图标／选中勾／2pt 描边／轮播当前点）走本 token；
    /// 品牌橙 orange 只大面积填充／深底／压图片（2026-12-17 UI 视觉审查定：橙浅底
    /// 2.2:1 不到非文字 3:1）。深色本 token 与 orange 同值 #ff9500，不变。
    /// 叠 12% 橙底：白底合成约 4.69:1 过 4.5，卡底 surface1 合成约 4.26:1 不过——
    /// 小号正文只许压白底的 12% 橙底，卡底上改纯底或加深字。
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
    /// 全站列表分隔线统一（2026-12-19 Li 定照 Threads：原时间线专用
    /// timelineLine 升为全站 divider，设置/弹窗/搜索/编辑器等行间线
    /// 全部迁入；line 本身不动，仍管描边/占位底/轨道等非分隔用途）。
    /// 2026-12-20 Li 定照脆式降一档：深白 8% 叠 #101010 合成约 RGB 35；
    /// 浅 rgba(60,60,67,.12) 叠纯白合成约 232，与 line 同值——故直接转调
    /// line、只留语义名，公式只一份防改一处漂移（收口第 6 项）；日后两档
    /// 真要分开，再在此处拆回独立公式。高对比随 line 保留。
    /// 年报/Fancy 暖色装饰线为例外，不走本 token。
    static var divider: UIColor { line }
    /// 分隔线统一粗细 0.5pt（2026-12-20 Li 定照脆式：原 1pt 比脆明显
    /// 约 3.5 倍；0.5pt=1.5px 非整像素、滚动可能微虚，Li 已点头）。
    /// 横线用 height、竖线用 width，缩进各页保留原角色差异。
    static let dividerHeight: CGFloat = 0.5
    /// 网页 --bg：浅 #fff / 深 #101010（2026-12-18 Li 定照 Threads 深色
    /// 实测 RGB 16：#0B0B0D 近纯黑看得累，抬一档暖灰黑；surface1~3
    /// 深色同步 +5 保明度阶差，不糊成一片。浅色纯白不动）。
    /// 全 App 深色面（页面底、窗口底、容器底、玻璃 tint 基色）均走本变量，改一处即全跟走。
    /// 注意：裁剪页/灯箱的纯黑底、遮罩 scrim、阴影色是故意的黑，不走本变量，一律不动。
    static var bg: UIColor { UIColor { t in t.userInterfaceStyle == .dark ? UIColor(red: 16.0/255.0, green: 16.0/255.0, blue: 16.0/255.0, alpha: 1) : .white } }
    /// 页面分层（2026-11-07 微明度定版，2026-12-14 统一优化批1改值）：
    /// 页面底走 bg、surface1 页上卡片（深 #1C1C20／浅 #F2F2F7）、
    /// surface2 输入框／chip／嵌块（深 #242429／浅 #EAEAEA 不变）、
    /// surface3 浮层／气泡（深 #24242A／浅 #F2F2F7；弹窗底 2026-12-16 起
    /// 走 sheetBackground 统一底，不再走 surface3，见下）。
    /// 高对比分支等比拉大阶差（深色按与 bg 的明度差 ×1.7、浅色逐档加深），
    /// 且 surface3 高对比不再与 surface1 同值。
    // 审查批2-30：高对比时 surface 阶差拉大（浅色逐档加深、深色逐档提亮），
    // 仅 accessibilityContrast=.high 生效，默认微明度一字不动。
    static var surface1: UIColor { UIColor { t in
        if t.accessibilityContrast == .high {
            return t.userInterfaceStyle == .dark ? UIColor(red: 36.0/255.0, green: 36.0/255.0, blue: 42.0/255.0, alpha: 1) : UIColor(red: 229.0/255.0, green: 229.0/255.0, blue: 234.0/255.0, alpha: 1)
        }
        return t.userInterfaceStyle == .dark ? UIColor(red: 28.0/255.0, green: 28.0/255.0, blue: 32.0/255.0, alpha: 1) : UIColor(red: 242.0/255.0, green: 242.0/255.0, blue: 247.0/255.0, alpha: 1)
    } }
    /// 暖灰档（2026-12-16 三方合版）：与 surface1 明度差约 1.5%、只带
    /// 一点暖，无描边无投影。登记范围：统一空态圆底、搜索无结果圆底、
    /// 评论图标圆底；回顾页全卡统一 surface1（2026-12-17 定版），不再用。
    static var surface1Warm: UIColor { UIColor { t in
        if t.accessibilityContrast == .high {
            return t.userInterfaceStyle == .dark ? UIColor(red: 35.0/255.0, green: 32.0/255.0, blue: 29.0/255.0, alpha: 1) : UIColor(red: 235.0/255.0, green: 228.0/255.0, blue: 218.0/255.0, alpha: 1)
        }
        return t.userInterfaceStyle == .dark ? UIColor(red: 32.0/255.0, green: 30.0/255.0, blue: 28.0/255.0, alpha: 1) : UIColor(red: 246.0/255.0, green: 241.0/255.0, blue: 234.0/255.0, alpha: 1)
    } }
    /// 上锁日记码墨色（2026-12-17 三方打磨定版，暖墨／暖白不用纯黑白）：
    /// 锁屏美术专用例外 token，色值与原字面量逐一相同。
    static func lockMaskInk(dark: Bool) -> UIColor {
        dark ? UIColor(red: 243.0 / 255.0, green: 238.0 / 255.0, blue: 230.0 / 255.0, alpha: 1)
             : UIColor(red: 42.0 / 255.0, green: 38.0 / 255.0, blue: 34.0 / 255.0, alpha: 1)
    }
    /// 上锁日记图片码降饱和暖色板（锁屏美术专用例外 token，色值不变）。
    static var lockMaskPalette: [UIColor] { [
        UIColor(red: 196.0 / 255.0, green: 150.0 / 255.0, blue: 128.0 / 255.0, alpha: 1),
        UIColor(red: 152.0 / 255.0, green: 164.0 / 255.0, blue: 146.0 / 255.0, alpha: 1),
        UIColor(red: 146.0 / 255.0, green: 160.0 / 255.0, blue: 176.0 / 255.0, alpha: 1),
        UIColor(red: 203.0 / 255.0, green: 182.0 / 255.0, blue: 148.0 / 255.0, alpha: 1),
        UIColor(red: 176.0 / 255.0, green: 152.0 / 255.0, blue: 164.0 / 255.0, alpha: 1),
        UIColor(red: 160.0 / 255.0, green: 156.0 / 255.0, blue: 150.0 / 255.0, alpha: 1),
    ] }
    static var surface2: UIColor { UIColor { t in
        if t.accessibilityContrast == .high {
            return t.userInterfaceStyle == .dark ? UIColor(red: 50.0/255.0, green: 50.0/255.0, blue: 57.0/255.0, alpha: 1) : UIColor(red: 212.0/255.0, green: 212.0/255.0, blue: 212.0/255.0, alpha: 1)
        }
        return t.userInterfaceStyle == .dark ? UIColor(red: 36.0/255.0, green: 36.0/255.0, blue: 41.0/255.0, alpha: 1) : UIColor(red: 234.0/255.0, green: 234.0/255.0, blue: 234.0/255.0, alpha: 1)
    } }
    static var surface3: UIColor { UIColor { t in
        if t.accessibilityContrast == .high {
            // 浅色高对比仍纯白：与加深后的 surface1 阶差反而拉大，不再压灰。
            return t.userInterfaceStyle == .dark ? UIColor(red: 62.0/255.0, green: 62.0/255.0, blue: 71.0/255.0, alpha: 1) : .white
        }
        return t.userInterfaceStyle == .dark ? UIColor(red: 36.0/255.0, green: 36.0/255.0, blue: 42.0/255.0, alpha: 1) : UIColor(red: 242.0/255.0, green: 242.0/255.0, blue: 247.0/255.0, alpha: 1)
    } }
    /// 弹窗内卡片底（2026-12-16 Li 定贴合主体）：浅 surface1
    /// #F2F2F7（页面卡）／深 surface2 #242429，与弹窗底错开一档。
    /// 直接 resolved 跟随两档 token（含高对比分支），
    /// 不再写死数值。卡片无描边（2026-12-06 Li 定：分层只用颜色
    /// 微明度区分，不加描边框）；边界靠底色差＋圆角剪影＋16pt 边距认出。
    static var sheetCard: UIColor { UIColor { t in
        t.userInterfaceStyle == .dark ? BearyColors.surface2.resolvedColor(with: t) : BearyColors.surface1.resolvedColor(with: t)
    } }
    /// 全弹窗统一底（2026-12-16 Li 定贴合主体，推翻 12-14 调暗：
    /// 旧分组底浅 #E5E5EB 比页面卡还深一档、层级与主体反了）：
    /// 浅纯白（页面底）／深 surface1 #1C1C20（页面卡），
    /// 卡走 sheetCard（浅 #F2F2F7／深 #242429），与页面同一套层级。
    /// 深色 resolved 跟随 surface1（含高对比分支）。
    static var sheetBackground: UIColor { UIColor { t in
        t.userInterfaceStyle == .dark ? BearyColors.surface1.resolvedColor(with: t) : .white
    } }
    /// 分组弹窗底与普通弹窗同值（旧调用点保留此名，勿再分叉两套）。
    static var groupedSheetBackground: UIColor { UIColor { t in
        BearyColors.sheetBackground.resolvedColor(with: t)
    } }
    /// 时间线可见性裸图标灰（2026-12-15 灰字统一）：深浅都跟 gray
    /// 同值——旧浅色 #8E8E93 白底仅 3.26:1、surface1 上 2.92:1，
    /// 地址／天气等元信息图标与同行灰字明暗两档不一致；统一后图标
    /// 与文字同明度、对比同达标（含高对比分支随 gray 走）。
    static var timelineIconGray: UIColor { UIColor { t in
        BearyColors.gray.resolvedColor(with: t)
    } }
    /// 跨月日期文字（2026-12-05 三套审查 L-09）：浅 #666666（白底约 5.74:1）；
    /// 深色 #A1A1A6（浅色值在深底上不足 4.5:1，故深色另取亮灰）。
    static var timelineOffMonthText: UIColor { UIColor { t in t.userInterfaceStyle == .dark ? UIColor(red: 161.0/255.0, green: 161.0/255.0, blue: 166.0/255.0, alpha: 1) : UIColor(red: 102.0/255.0, green: 102.0/255.0, blue: 102.0/255.0, alpha: 1) } }
    /// 网页 --hov：浅 rgba(17,17,20,.06) / 深 rgba(244,244,248,.08)（悬停/按压底色）。
    static var hov: UIColor { UIColor { t in t.userInterfaceStyle == .dark ? UIColor(red: 244.0/255.0, green: 244.0/255.0, blue: 248.0/255.0, alpha: 0.08) : UIColor(red: 17.0/255.0, green: 17.0/255.0, blue: 20.0/255.0, alpha: 0.06) } }
    /// 欢迎页信塔信封面三色（2026-12-17 视觉续查收 token，值不变，
    /// 原手写在 BearyWelcomeViewController 信封位图）：正面两档交替
    /// fillA／fillB 与顶部厚度面 topFill。位图按 dark 入参绘制，调用方
    /// 须以对应 trait resolvedColor 解析，不得直接 setFill 动态色。
    static var welcomeEnvelopeFillA: UIColor { UIColor { t in t.userInterfaceStyle == .dark ? UIColor(red: 24.0/255.0, green: 24.0/255.0, blue: 28.0/255.0, alpha: 1) : .white } }
    static var welcomeEnvelopeFillB: UIColor { UIColor { t in t.userInterfaceStyle == .dark ? UIColor(red: 32.0/255.0, green: 32.0/255.0, blue: 39.0/255.0, alpha: 1) : UIColor(red: 241.0/255.0, green: 241.0/255.0, blue: 244.0/255.0, alpha: 1) } }
    static var welcomeEnvelopeTopFill: UIColor { UIColor { t in t.userInterfaceStyle == .dark ? UIColor(red: 35.0/255.0, green: 35.0/255.0, blue: 42.0/255.0, alpha: 1) : UIColor(red: 252.0/255.0, green: 252.0/255.0, blue: 253.0/255.0, alpha: 1) } }
    /// 我的页主题氛围两档底色（2026-12-17 视觉续查收 token，值不变，
    /// 原手写在 BearyProfileThemeTint）：暖橙／静蓝，选色 UI 未开通、
    /// 默认 ink 走 bg；只用于我的页页头氛围底，不作通用表面色。
    static var profileThemeWarmBackground: UIColor { UIColor { t in t.userInterfaceStyle == .dark ? UIColor(red: 42.0/255.0, green: 23.0/255.0, blue: 0, alpha: 1) : UIColor(red: 1, green: 0.945, blue: 0.878, alpha: 1) } }
    static var profileThemeCalmBackground: UIColor { UIColor { t in t.userInterfaceStyle == .dark ? UIColor(red: 10.0/255.0, green: 26.0/255.0, blue: 46.0/255.0, alpha: 1) : UIColor(red: 0.918, green: 0.953, blue: 1, alpha: 1) } }
    /// C6：按当前 trait 重解 base 色再降透明度的动态色。0.13 透明底
    /// （私密 pill 蓝底、草稿 chip 灰底、图片未保存红底等）一律走这里，
    /// 不得对动态色直接 withAlphaComponent——后者会在生成时固化当前
    /// trait 的解析值，深浅切换后不再跟随。固定色（橙/红/绿）重解后不变，
    /// 同样可走本方法。

    static func alpha(_ color: UIColor, _ alpha: CGFloat) -> UIColor {
        return UIColor { trait in
            color.resolvedColor(with: trait).withAlphaComponent(alpha)
        }
    }
}

/// 圆角档（规格附录第 6 项已定，#790 立档）：普通卡片／容器／按钮 12，分组卡另走 groupedCard。
/// 例外（不在此档内）：高度一半的药丸／圆形（公式或等值字面量）、999 全圆角、
/// 0 方角、微元素（点／线／抓手／复选框小角）、引用卡走 small 8、
/// 底 sheet 悬浮圆角上 28／下同心走 BearySheetChrome（不在此档）。
/// 放本文件不放 BearyNativeCommon.swift：本文件双 target 共用（见文件头 #555 注释），
/// BearyCoreTests target 内的双 target 文件用它，#790 修红（test 找不到 BearyCorners）。
enum BearyCorners {
    static let diaryLeaf: CGFloat = 4
    static let blankNote: CGFloat = 6
    static let paperControl: CGFloat = 23
    /// Approved annual keepsake photo print corner; fixed paper coordinate.
    static let annualPrint: CGFloat = 7
    /// 小圆角（2026-12-14 批1补档）：引用卡／小缩略图等 8 档，
    /// 此前无 token 是裸 8/9.5/10/11 散写的主因；新代码走本值，
    /// 存量散写随各页批次收口，本支不逐处迁。
    static let small: CGFloat = 8
    static let single: CGFloat = 12
    /// 微明度分组卡圆角：16（弹窗 2026-12-14 Li 定；设置页及同类行分组 2026-12-28 Li 定）。
    static let groupedCard: CGFloat = 16
}

/// 间距 token（视觉清单 Grok 项 1.1）：页面只引用 token，不再写散落数字。
/// xs 组内间距 / sm 相关间距 / md 卡片内边距 / lg 页边距 / xxl 组间距 / xxxl 大间距（2026-12-15 Li 定删 20 档：页边距归 lg、组间距归 xxl）。
/// 按钮内边距（图标-文字间距 6、横向内边距 12、chip 内边距、宽横向内边距 16）
/// 同收本枚举，不另立 BearySpacing。原在 BearyNativeCommon.swift，
/// R3-23 P3-01 移入本文件（双 target 共用，与 BearyCorners 同因）。
enum BearySpace {
    static let attachmentStatusGap: CGFloat = 2
    static let weekPrintGap: CGFloat = 18
    static let todayDateGap: CGFloat = 5
    // Annual accessible-reader inset, distinct from the paper scene geometry.
    static let annualReaderHorizontalInset: CGFloat = 20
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

/// 分割线视图唯一工厂（收口第 6 项）：divider 色＋dividerHeight 粗细
/// 一处定，手搭 UIView＋backgroundColor＋粗细约束三件套全收进来；
/// 缩进／位置／显隐仍归各页（左缩 49 的行间线由调用方约束决定）。
/// 年报/Fancy 暖色装饰线为例外，不走本工厂。触摸拦截不替调用方定：
/// 盖在可点行上的线，各页原有 isUserInteractionEnabled 口径保留。
/// 放本文件：与 divider/dividerHeight 同家，且本文件双 target 共用、
/// 只依赖 UIKit（见文件头），工厂不引 App 内其他类型。
enum BearyDividerView {
    /// 横线：高 dividerHeight，宽由调用方约束。
    static func make() -> UIView {
        let view = UIView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.backgroundColor = BearyColors.divider
        view.heightAnchor.constraint(equalToConstant: BearyColors.dividerHeight).isActive = true
        return view
    }

    /// 竖线：宽 dividerHeight，高由调用方约束（分栏分界线）。
    static func makeVertical() -> UIView {
        let view = UIView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.backgroundColor = BearyColors.divider
        view.widthAnchor.constraint(equalToConstant: BearyColors.dividerHeight).isActive = true
        return view
    }
}

extension String {
    /// URL 路径段转义唯一入口：此前 API id／图片 key／导出文件名
    /// 等 24 处各写 addingPercentEncoding(.urlPathAllowed) ?? 原值。
    /// 语义逐字一致（转义失败回原值）；标签搜索的 .alphanumerics
    /// 严转义口径不同，不走这里。
    var urlPathEscaped: String {
        addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? self
    }
}

/// 文件路径唯一入口：沙盒根目录只剩这里说了算。
///
/// 此前根目录散在各处手写：Application Support 一半走旧入口
/// FileManager.appSupportDirectory、一半仍手写 urls(for:) 全式，
/// Caches／Documents／Library／Temporary 全是手写，目录一旦换位置
/// （如迁 group container）要逐处改。现全部改走本枚举，旧入口已删。
/// 取不到目录时返回 nil，各调用点保留自己的 else 分支
/// （return nil／return），不一刀切；Temporary 系统保证存在、非可选。
/// 两处日志文件用 urls(for: .documentDirectory)[0] 下标取非可选值，
/// 与 documents 的 nil 语义不等价，保留原样未迁。
/// 放本文件不放 BearyNativeCommon.swift：后者不在 BearyCoreTests
/// 与 BearyWidget target 内，测试与小组件两处编不过（#790 同款处理）；
/// 本文件三 target 共编，路径与原子写入口随之三处可用。
/// Shared, read-only recording path and file naming contract. The UIKit
/// recorder and Foundation diary-store checks must use identical names.
enum BearyVoiceFileNaming {
    static let supportedExtensions: Set<String> = ["m4a", "m4b", "mp3", "wav", "aac", "caf", "aiff", "aif", "flac"]

    static var directory: URL? {
        BearyPaths.restoredStoreRoot?.appendingPathComponent("beary_voice_-1", isDirectory: true)
    }

    static func sanitizedId(_ id: String) -> String {
        id.sanitizedFileStem(replacingWith: "-")
    }
}

// A read barrier for the single physical bucket. Only an existing intent
// closes it. It grants no write permission and never waits for authentication.
final class BearyRestoreAdmission {
    private let lock = NSLock()
    private let url: URL?
    private var pending: Bool
    init(url: URL?) {
        self.url = url
        pending = !Self.absent(url)
    }
    private static func absent(_ url: URL?) -> Bool {
        guard let url else { return false }
        var info = stat()
        return Darwin.lstat(url.path, &info) != 0 && errno == ENOENT
    }
    // The shared admission gate survives a process restart via the cut file.
    // A synchronous worker explicitly carries the capability across queue hops.
    private let davContext = UUID().uuidString
    private var davWorker:UUID?
    private var davURL:URL? { url?.deletingLastPathComponent().appendingPathComponent(".dav-publication-v2") }
    var davPermit:UUID? { Thread.current.threadDictionary[davContext] as? UUID }
    private func deniesDAV() -> Bool {
        if let davWorker { return davPermit != davWorker }
        return davURL.map { !Self.absent($0) } ?? false
    }
    func carryingDAV<T>(_ permit:UUID?,_ body:() throws -> T) rethrows -> T {
        guard let permit else { return try body() }
        let dict = Thread.current.threadDictionary,prior = dict[davContext]
        dict[davContext] = permit
        defer { if let prior { dict[davContext] = prior } else { dict.removeObject(forKey:davContext) } }
        return try body()
    }
    func withDAVPublication<T>(_ body:() throws -> T) throws -> T {
        let token = UUID()
        guard lock.withLock({ () -> Bool in
            guard !pending,active == nil,davWorker == nil,attachmentReaders == 0,Self.absent(url) else { return false }
            davWorker = token;attachmentRevision = UUID();return true
        }) else { throw CocoaError(.fileWriteNoPermission) }
        defer { lock.withLock { davWorker = nil;attachmentRevision = UUID() } }
        return try carryingDAV(token,body)
    }
    private var active: UUID?

    // Reserve before resolving paths. Never wait for a reader under a writer
    // lock or hold this mutex over I/O. A busy restore fails before intent.
    private var attachmentReaders = 0
    private var attachmentRevision = UUID()
    var needsRecovery: Bool { lock.withLock { pending && active == nil } }

    func withAttachmentRead<T>(matching revision: UUID? = nil, _ body: (UUID) -> T) -> T? {
        guard let current = beginAttachmentRead(matching: revision) else { return nil }
        defer { endAttachmentRead() }
        return body(current)
    }

    func beginAttachmentRead(matching expected: UUID? = nil) -> UUID? {
        lock.withLock {
            guard !pending, active == nil,!deniesDAV(),
                  expected == nil || expected == attachmentRevision else { return nil }
            attachmentReaders += 1
            return attachmentRevision
        }
    }

    func endAttachmentRead() {
        lock.withLock { attachmentReaders -= 1 }
    }
    var blocked: Bool { lock.withLock { pending || active != nil || deniesDAV() } }
    // Only the journal's own final CAS can see its original publication.
    // A token never opens a path or admits a queued ordinary writer.
    func permitsPublication(_ token: UUID?) -> Bool {
        lock.withLock { !pending && active == token && !deniesDAV() }
    }
    func enter(_ token: UUID) -> Bool {
        lock.withLock {
            guard !pending, active == nil, davWorker == nil,!deniesDAV(),attachmentReaders == 0 else { return false }
            guard Self.absent(url) else { pending = true; return false }
            attachmentRevision = UUID()
            active = token
            return true
        }
    }
    func leave(_ token: UUID) {
        lock.withLock {
            guard active == token else { return }
            pending = !Self.absent(url)
            active = nil
        }
    }
    func resolve(_ root: URL?) -> URL? { blocked ? nil : root }
    // Only the serial restore worker or a completed explicit clear reconciles.
    @discardableResult
    func reconcile() -> Bool {
        lock.withLock {
            guard active == nil, attachmentReaders == 0 else { return false }
            let prior = pending
            pending = !Self.absent(url)
            if prior && !pending { attachmentRevision = UUID() }
            return prior && !pending
        }
    }
}

enum BearyPaths {
    static let restoreIntent = appSupport?.appendingPathComponent("beary_entry_attachments_-1.restore-intent")
    static let restoreAdmission = BearyRestoreAdmission(url: restoreIntent)
    static var restoredStoreRoot: URL? { restoreAdmission.resolve(appSupport) }
    static let retryRestore = Notification.Name("beary.retryInterruptedRestore")

    /// Application Support：本地库、草稿、附件等用户数据根目录。
    static var appSupport: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
    }

    /// Caches：可重建缓存根目录，系统可在存储紧张时清掉。
    static var caches: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
    }

    /// Documents：文稿目录。
    static var documents: URL? {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
    }

    /// Library：偏好设置等系统目录的父目录。
    static var library: URL? {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first
    }

    /// Temporary：临时文件目录，系统保证存在。
    static var temporary: URL {
        FileManager.default.temporaryDirectory
    }
}

extension Data {
    /// 原子写唯一入口：先写临时文件再改名替换，读侧不会读到半截文件。
    /// 此前 93 处各写 write(to:options:.atomic)（含 [.atomic] 写法），
    /// 落盘口径（文件保护、备份排除、刷盘）将来要统一只改这里。
    /// 抛错语义与原 write 一致，调用点 try／try? 原样保留。
    /// 带 .completeFileProtection 的一处（加密设置）与 String 的
    /// atomically 写两处配置不等价，保留原样未迁。
    func writeAtomically(to url: URL) throws {
        try write(to: url, options: .atomic)
    }
}

/// Shared pixel budget for retained picker previews. Check actual backing
/// pixels, not UIKit points; a 3x or rotated photo must not bypass the cap.
enum BearyPickerPreviewBudget {
    static let maxSide = 1600
    static func accepts(_ image: UIImage) -> Bool {
        if let cg = image.cgImage {
            return cg.width > 0 && cg.height > 0 && max(cg.width, cg.height) <= maxSide
        }
        let width = image.size.width * image.scale
        let height = image.size.height * image.scale
        return width > 0 && height > 0 && max(width, height) <= CGFloat(maxSide)
    }

    /// Decode only the already prepared compressed JPEG, never keep the
    /// original UIImage/CIImage/CGImage backing (even for small or cropped
    /// inputs). Transform EXIF orientation and eagerly decode bounded pixels.
    static func decodePreparedJPEG(_ data: Data) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return decodePreparedJPEG(source: source)
    }

    static func decodePreparedJPEG(at url: URL) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return decodePreparedJPEG(source: source)
    }

    static func decodePreparedPair(full: URL, thumb: URL) -> UIImage? {
        decodePreparedJPEG(at: full) ?? decodePreparedJPEG(at: thumb)
    }

    private static func decodePreparedJPEG(source: CGImageSource) -> UIImage? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, max(width, height) <= maxSide else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                       kCGImageSourceCreateThumbnailWithTransform: true,
                       kCGImageSourceThumbnailMaxPixelSize: maxSide,
                       kCGImageSourceShouldCacheImmediately: true]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let image = UIImage(cgImage: cg, scale: 1, orientation: .up)
        return accepts(image) ? image : nil
    }

}

/// One verified temporary resource stream. A PhotoKit callback can deliver
/// bytes before returning its request ID; a cancellation requested early is
/// replayed once on registration. Native write/close errors never produce data.
final class BearyResourceWriteSink {
    enum Outcome {
        case data(Data)
        case readFailed
        case oversize
    }
    private enum Failure: Equatable { case write, limit }
    private let lock = NSLock()
    private let url: URL
    private let handle: FileHandle
    private let maxBytes: Int?
    private let writeChunk: (FileHandle, Data) throws -> Void
    private let closeHandle: (FileHandle) throws -> Void
    private var byteCount = 0
    private var failure: Failure?
    private var finished = false
    private var cancel: (() -> Void)?
    private var cancellationDelivered = false

    init?(url: URL, maxBytes: Int?,
          writeChunk: @escaping (FileHandle, Data) throws -> Void = { try $0.write(contentsOf: $1) },
          closeHandle: @escaping (FileHandle) throws -> Void = { try $0.close() }) {
        guard !FileManager.default.fileExists(atPath: url.path),
              FileManager.default.createFile(atPath: url.path, contents: nil) else { return nil }
        guard let handle = try? FileHandle(forWritingTo: url) else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        self.url = url
        self.handle = handle
        self.maxBytes = maxBytes
        self.writeChunk = writeChunk
        self.closeHandle = closeHandle
    }

    deinit {
        if !finished {
            try? handle.close()
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// The handler runs outside the lock: PhotoKit may deliver its
    /// cancellation completion immediately and reenter finish.
    func setCancellation(_ action: @escaping () -> Void) {
        lock.lock()
        guard !finished, !cancellationDelivered else { lock.unlock(); return }
        if failure != nil {
            cancellationDelivered = true
            lock.unlock()
            action()
        } else {
            cancel = action
            lock.unlock()
        }
    }

    func append(_ chunk: Data) {
        lock.lock()
        guard !finished, failure == nil else { lock.unlock(); return }
        let (next, overflow) = byteCount.addingReportingOverflow(chunk.count)
        if overflow || maxBytes.map({ next > $0 }) == true {
            failure = .limit
        } else {
            do {
                try writeChunk(handle, chunk)
                byteCount = next
            } catch {
                failure = .write
            }
        }
        var cancelNow: (() -> Void)?
        if failure != nil, let action = cancel, !cancellationDelivered {
            cancellationDelivered = true
            cancel = nil
            cancelNow = action
        }
        lock.unlock()
        cancelNow?()
    }

    /// Completion settles once after all in-flight writes drain. A short
    /// write, failed close, empty data, or resource error cannot be success.
    func finish(resourceSucceeded: Bool) -> Outcome? {
        lock.lock()
        guard !finished else { lock.unlock(); return nil }
        finished = true
        let failed = failure
        let expectedBytes = byteCount
        cancel = nil
        lock.unlock()
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            try closeHandle(handle)
        } catch {
            try? handle.close()
            return failed == .limit ? .oversize : .readFailed
        }
        if failed == .limit { return .oversize }
        guard failed == nil, resourceSucceeded, expectedBytes > 0,
              FileManager.default.fileSize(at: url) == Int64(expectedBytes),
              let data = try? Data(contentsOf: url), data.count == expectedBytes else { return .readFailed }
        return .data(data)
    }
}

extension FileManager {
    /// 文件字节数唯一入口：此前 20 处各写 attributesOfItem
    /// 取 [.size] 再转 NSNumber/Int。取不到（文件不存在/无权限）
    /// 回 nil，调用方原有 ?? 0／guard 语义保留。
    func fileSize(at url: URL) -> Int64? {
        (try? attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
    }

    /// 目录内文件名列表唯一入口：此前 23 处各写
    /// (try? contentsOfDirectory(atPath:)) ?? []。读不到目录
    /// （不存在/无权限）回空表，与原样板逐字一致；需要区分
    /// 读不到与空目录的 guard let 处不走这里。
    func fileNames(in directory: URL) -> [String] {
        (try? contentsOfDirectory(atPath: directory.path)) ?? []
    }

    /// 拷／移覆盖目标：目标已存在先删再拷／移。原先 8 处各写
    /// 「fileExists → removeItem → copyItem／moveItem」三件套，
    /// 收这里一处；抛错原样上抛，调用方各自的 catch／清理不变。
    /// 注意这不是原子替换（删与拷之间目标缺席），要原子换位走
    /// replaceItemOrMove；源与目标同路时调用方仍须自己先判等
    /// （语音 adopt 即如此），本入口不做同路保护、与原样板一致。
    static func copyItemReplacing(at source: URL, to destination: URL) throws {
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.copyItem(at: source, to: destination)
    }

    static func moveItemReplacing(at source: URL, to destination: URL) throws {
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.moveItem(at: source, to: destination)
    }

    /// 临时文件换到目标位：目标存在走 replaceItemAt 原子替换
    /// （读路径不见缺文件窗口），不存在直接 move（replaceItemAt
    /// 对不存在目标必失败）。原先 8 处各写这段 if／else，收这里
    /// 一处；抛错原样上抛，临时文件失败清理归调用方（各处口径
    /// 不同）。带 backupItemName 的回收站换盘不等价、不走这里。
    static func replaceItemOrMove(at temporary: URL, to destination: URL) throws {
        if FileManager.default.fileExists(atPath: destination.path) {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: temporary)
        } else {
            try FileManager.default.moveItem(at: temporary, to: destination)
        }
    }

    /// 建目录共享入口：原先 77 处各写
    /// `createDirectory(at:withIntermediateDirectories:true)`（17 处多带
    /// attributes: nil，与省略同义），中间目录一律建、属性一律默认，
    /// 收这里一处。抛错原样上抛，调用方保留各自的 try／try?，
    /// 失败语义不变；要建父目录的调用方自己传 deletingLastPathComponent()。
    static func ensureDirectory(at url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    /// 可重建缓存/索引不进设备备份（专家第三轮第 16 项）：详情/搜索/
    /// 相册/统计缓存与本人 FTS 索引都含正文副本，源头在本地日记归档，
    /// 丢了能重建，进备份只是多一份明文副本。日记正文、草稿、附件、
    /// 语音、本人媒体、快照等用户数据不走这里——同步可关、只留本机篇
    /// 永不同步，排除正文等于换机恢复丢日记。
    /// 原子写换新文件后属性可能丢，调用方每次写后都要重设，不做
    /// 一次性标记；失败不抛，下次写或启动 sweep 再补。
    static func excludeFromBackup(_ url: URL) {
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutable = url
        try? mutable.setResourceValues(values)
    }

    /// 启动 sweep：存量缓存文件不重写就不会被写路径设上排除，冷启动
    /// 按前缀枚举补设（月历是目录，目录与内含文件都设，不假设继承）。
    /// 旧个人页缓存读写已删、无读者，存量直接删，不等退出/401 清桶。
    static func excludeRebuildableCachesFromBackup() {
        guard let base = BearyPaths.appSupport,
              let names = try? FileManager.default.contentsOfDirectory(atPath: base.path) else { return }
        let cachePrefixes = [
            "beary_detail_cache_", "beary_search_cache_",
            "beary_profile_photos_cache_", "beary_profile_stats_cache_",
            "beary_mine_search_",
        ]
        for name in names {
            let url = base.appendingPathComponent(name)
            if name.hasPrefix("beary_profile_cache_") {
                try? FileManager.default.removeItem(at: url)
            } else if cachePrefixes.contains(where: { name.hasPrefix($0) }) {
                excludeFromBackup(url)
            } else if name.hasPrefix("beary_calendar_snapshot_") {
                excludeFromBackup(url)
                let inner = FileManager.default.fileNames(in: url)
                for file in inner {
                    excludeFromBackup(url.appendingPathComponent(file))
                }
            }
        }
    }
}

/// Keychain 通用密码项唯一入口：原先账号保管库／登出队列／许愿墙
/// 设备 id／同步路由清理各手写 query 字典＋SecItem 调用（15 处），
/// 收这里一处。只覆盖本机项口径（accessibleAfterFirstUnlock
/// ThisDeviceOnly、不走 iCloud 钥匙串同步）；旧同步主密钥的
/// synchronizable 变体与局域网配对记录暂不走这里（分别等 #4092／
/// #4073 落地后迁，免同文件冲突）。状态码原样返回，调用方各自的
/// 分支（仅 duplicate 才 update／任意 add 失败都 update／失败日志）
/// 一律保留、不在本入口里统一，行为与原样板逐字一致。
/// 放本文件：三 target 共编，同步路由在测试 target 里也要用；
/// 账号保管库只在 App target，放那里测试 target 编不过。
enum BearyKeychain {
    private static func identity(service: String, account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    /// 读一项的 data；不存在／读失败一律 nil（与原各处 guard 同口径）。
    static func data(service: String, account: String) -> Data? {
        var query = identity(service: service, account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else {
            return nil
        }
        return data
    }

    /// 某 service 下全部项的 (account, data)；读失败回空表。
    /// account／data 缺失的项跳过，顺序与 SecItem 返回一致。
    static func items(service: String) -> [(account: String, data: Data)] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnAttributes as String: true,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]
        var items: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &items) == errSecSuccess,
              let list = items as? [[String: Any]] else {
            return []
        }
        return list.compactMap { item in
            guard let account = item[kSecAttrAccount as String] as? String,
                  let data = item[kSecValueData as String] as? Data else {
                return nil
            }
            return (account: account, data: data)
        }
    }

    /// 新增一项（本机、首次解锁后可读）；已存在回 errSecDuplicateItem，
    /// 要不要接着 update 由调用方定。
    @discardableResult
    static func add(_ data: Data, service: String, account: String) -> OSStatus {
        var query = identity(service: service, account: account)
        query[kSecValueData as String] = data
        query[kSecAttrAccessible as String] =
            kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(query as CFDictionary, nil)
    }

    /// 更新一项的 data。refreshAccessible 为真时连 accessible 一并
    /// 写（add 失败转 update 的各处原口径）；为假时只写 data
    /// （标记不可恢复／删不掉覆写空数组两处原口径）。
    @discardableResult
    static func update(_ data: Data, service: String, account: String,
                       refreshAccessible: Bool = true) -> OSStatus {
        var attributes: [String: Any] = [kSecValueData as String: data]
        if refreshAccessible {
            attributes[kSecAttrAccessible as String] =
                kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        }
        return SecItemUpdate(identity(service: service, account: account) as CFDictionary,
                             attributes as CFDictionary)
    }

    /// 删一项；不存在回 errSecItemNotFound，算不算成功由调用方定。
    @discardableResult
    static func delete(service: String, account: String) -> OSStatus {
        SecItemDelete(identity(service: service, account: account) as CFDictionary)
    }
}

extension String {
    /// 文件名消毒唯一入口：只留字母/数字/-/_，其余标量换成
    /// replacement。此前 7 处各写一遍同一 CharacterSet 循环，
    /// 分两档口径不可混：详情/快照缓存换 "_"，语音/检查点/
    /// 冲突快照换 "-"（存量文件名按各自口径落盘，换档即找不到
    /// 旧文件），故替换字符由调用方显式传。
    func sanitizedFileStem(replacingWith replacement: Character) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        return String(unicodeScalars.map { allowed.contains($0) ? Character($0) : replacement })
    }
}

// MARK: - 字符串去空白（共享入口）

extension StringProtocol {
    /// 去首尾空白与换行：原先 224 处各写
    /// `trimmingCharacters(in: .whitespacesAndNewlines)`，收这里一处。
    /// 字符集口径不变（.whitespacesAndNewlines）。
    var trimmed: String {
        trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 只去首尾空白（空格／制表等）、不去换行：原先 79 处各写
    /// `trimmingCharacters(in: .whitespaces)`（多为单行文本／逐行处理），
    /// 与 trimmed 的区别就在换行，勿混用。
    var trimmedWhitespace: String {
        trimmingCharacters(in: .whitespaces)
    }

    /// 去空白后非空才有值：服务端/同步字段空串与纯空白同等对待，
    /// 显示回退与入库过滤统一走这里，不再各写 isEmpty 漏纯空格。
    /// 只用于显示/边界判断，不写回同步原值。
    var nonBlank: String? {
        let t = trimmed
        return t.isEmpty ? nil : t
    }
}

extension String {
    /// 标签归一唯一入口：去空白、剥开头 #、1–20 字，不合格回 nil。
    /// 本地新建/导入/MCP 入库与卡面显示共用，脏标签不显「##」chip。
    var normalizedTag: String? {
        let t = trimmed
            .replacingOccurrences(of: "^#+", with: "", options: .regularExpression)
            .trimmed
        guard !t.isEmpty, t.count <= 20 else { return nil }
        return t
    }

    /// 仅日记卡片、详情与搜索结果的标签标题；净名仍用于查询及存储。
    /// 先沿用归一入口，确保旧导入的前导井号不会重复展示。
    var diaryTagDisplayTitle: String? {
        normalizedTag.map { "#" + $0 }
    }
}

extension Array where Element == String {
    /// 标签列归一：逐个 normalizedTag 后按小写去重（保首现序与原大小写）。
    var normalizedTags: [String] {
        var seen = Set<String>()
        return compactMap { $0.normalizedTag }.filter { seen.insert($0.lowercased()).inserted }
    }
}

extension Optional where Wrapped == String {
    /// 可选串的 nonBlank：nil/空串/纯空白一律回 nil。
    var nonBlank: String? { self?.nonBlank }
}

extension Double {
    /// 秒→毫秒安全换算：非有限/负数归 0，上限钳到 2100 年毫秒。
    var clampedMsFromSeconds: Int64 {
        guard isFinite else { return 0 }
        return Int64(min(max(self * 1000, 0), 4_102_444_800_000))
    }

    /// Double→Int64 安全换算：非有限/超域回 nil。
    var safeInt64: Int64? {
        guard isFinite, self >= Double(Int64.min), self < Double(Int64.max) else { return nil }
        return Int64(self)
    }
}

extension Int64 {
    /// 秒级时间戳放大到毫秒：<=0 回 nil（无效），秒级才 ×1000 不溢出。
    var normalizedMsFromSecondsIfNeeded: Int64? {
        guard self > 0 else { return nil }
        return self < 100_000_000_000 ? self * 1000 : self
    }
}

extension Int {
    /// 饱和加减：外部计数（服务端/同步）极值下乐观 ±1 不崩。
    func saturatingAdd(_ other: Int) -> Int {
        let (v, overflow) = addingReportingOverflow(other)
        return overflow ? (other >= 0 ? Int.max : Int.min) : v
    }

    /// 饱和减：外部计数极值乐观减一不溢出崩（钳在 Int.min）。
    func saturatingSubtract(_ other: Int) -> Int {
        let (v, overflow) = subtractingReportingOverflow(other)
        return overflow ? (other >= 0 ? Int.min : Int.max) : v
    }
}

extension UserDefaults {
    /// 带默认值的布尔开关读取唯一入口：此前 8 处各写
    /// object(forKey:) as? Bool ?? 默认值（系统 bool(forKey:)
    /// 缺键恒 false，默认开的开关只能这样写）。语义逐字一致：
    /// 存了非 Bool 值时也回默认值。
    func bool(forKey key: String, defaultValue: Bool) -> Bool {
        object(forKey: key) as? Bool ?? defaultValue
    }
}

extension FloatingPoint {
    /// 钳到 [0, 1] 唯一入口：此前进度/透明度/阻尼等 23 处
    /// 各写 min(max(x, 0), 1)。实现即原表达式，NaN 等边界
    /// 语义逐字一致。
    var clampedToUnit: Self { min(max(self, 0), 1) }
}

extension String {
    /// 超长截断加省略号唯一入口：此前 7 处各写
    /// count > N ? prefix(N) + "…" : 原文。按 Character 计数，
    /// 与原样板逐字一致。
    func truncated(to limit: Int) -> String {
        count > limit ? String(prefix(limit)) + "…" : self
    }
}

extension Collection {
    /// 空集合转 nil 唯一入口：此前 44 处各写 x.isEmpty ? nil : x
    /// （标题/地点名/签名/liveVideos/imgDims 等空即不存）。
    /// 语义逐字一致；DiaryLocation 等非 Collection 的 isEmpty 不走这里。
    var nilIfEmpty: Self? { isEmpty ? nil : self }
}

extension FileManager {
    /// 文件修改时间唯一入口：此前 8 处各写
    /// (try? attributesOfItem)?[.modificationDate] as? Date。
    /// 读不到回 nil，与原样板逐字一致。
    func modificationDate(at url: URL) -> Date? {
        (try? attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }
}

extension String {
    /// 去掉 .json 后缀唯一入口：此前 11 处各写
    /// String(name.dropLast(".json".count))，调用方均已先筛
    /// hasSuffix(".json")。实现即原表达式，不另做校验。
    var droppingJSONSuffix: String { String(dropLast(".json".count)) }
}
