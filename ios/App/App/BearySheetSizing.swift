import UIKit

/// 底部 sheet 量高纯核（2026-12-20 高度扫查轻修）：安全区只计一次、
/// extra 封顶、整 view fitting 去双计、弹性 spacer 量高时归零，
/// 收一处供 BearySystemSheet 与各页共用，并编入 BearyCoreTests
/// 做量高探针断言（每形态 preferred 与内容实测差 <=2pt）。
/// 本文件只依赖 UIKit，不引用 App 其他类型，免测试 target 拉全链。
enum BearySheetSizing {

    /// 悬浮卡片内有效安全区底（口径见 BearySystemSheet）。
    static let floatingBottomSafeArea: CGFloat = 16

    /// 量高底安全区只计一次：真实安全区与进场前 extra 是同一份的
    /// 进场前／后写法，取大不相加；两边都封顶 floatingBottomSafeArea
    /// ——压区未生效时真实安全区仍为窗口值（34）不多算，iPad 进场前
    /// extra 传窗口安全区原值也不多算，进场前后量高一致。
    static func bottomSafeAreaInset(safeBottom: CGFloat, extraBottomInset: CGFloat = 0) -> CGFloat {
        max(min(safeBottom, floatingBottomSafeArea), min(extraBottomInset, floatingBottomSafeArea))
    }

    /// 分段量高合成：各段 fitting 高逐段 ceil 相加＋底边距＋底安全区
    /// （只计一次）；includesBottomSafeArea=false 只给内容底距已含在
    /// fitting 里的 sheet。minimumHeight 给状态过渡期防塌陷下限
    /// （语音录好了），正常内容高超过下限时以下限不生效。
    static func composedHeight(
        fittingHeights: [CGFloat],
        bottomPadding: CGFloat,
        safeBottom: CGFloat,
        extraBottomInset: CGFloat = 0,
        includesBottomSafeArea: Bool = true,
        minimumHeight: CGFloat = 0
    ) -> CGFloat {
        var height: CGFloat = 0
        for fittingHeight in fittingHeights {
            height += ceil(fittingHeight)
        }
        height += bottomPadding
        if includesBottomSafeArea {
            height += bottomSafeAreaInset(safeBottom: safeBottom, extraBottomInset: extraBottomInset)
        }
        return max(height, minimumHeight)
    }

    /// Minimum height for one or more actual text lines, preserving the component's
    /// existing spacing and vertical insets. Use the same measured height for the
    /// visible row and the enclosing sheet instead of calculating separate estimates.
    static func adaptiveRowHeight(
        lineHeights: [CGFloat],
        spacing: CGFloat,
        verticalInset: CGFloat,
        minimumHeight: CGFloat
    ) -> CGFloat {
        let interline = CGFloat(max(0, lineHeights.count - 1)) * spacing
        return max(minimumHeight, ceil(lineHeights.reduce(0, +) + interline + 2 * verticalInset))
    }

    /// 整 view fitting 去双计：整 view 的底锚已把「底边距＋当前
    /// 安全区」含进 fitting 高，再加一份 padding+safe 即双计
    /// （选择日期实测多约 55 的一源）。只补差额：目标安全区
    /// （封顶口径）减 fitting 已含的当前安全区——进场前安全区 0
    /// 补 extra、进窗口压区生效补 0、压区未生效（34）减 18、
    /// iPad 安全区超封顶减超出部分，四种情形底空白同口径。
    static func wholeViewHeight(
        fittingHeight: CGFloat,
        safeBottom: CGFloat,
        extraBottomInset: CGFloat = 0
    ) -> CGFloat {
        ceil(fittingHeight)
            + bottomSafeAreaInset(safeBottom: safeBottom, extraBottomInset: extraBottomInset)
            - safeBottom
    }

    /// 纵栈逐子视图量高：每段单独 fitting 后加段间距，不整栈
    /// 在位 fitting。整栈在位时已被宿主拉伸（present 预排宿主
    /// 800 高），第一段的弹性 spacer 已吃满余高，整栈 fitting
    /// 会把拉伸自锁进结果（确认弹窗多约 32pt，2026-12-21 Li
    /// 真机编辑内容卡过高）；逐段 fitting 时每段 spacer 归零钉
    /// 生效。隐藏段不占高、间距只算可见段之间。
    static func stackedFittingHeight(
        arrangedSubviews: [UIView],
        spacing: CGFloat,
        width: CGFloat
    ) -> CGFloat {
        let visible = arrangedSubviews.filter { !$0.isHidden }
        guard !visible.isEmpty else { return 0 }
        let heights = visible.reduce(CGFloat(0)) { sum, subview in
            sum + ceil(subview.systemLayoutSizeFitting(
                CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
                withHorizontalFittingPriority: .required,
                verticalFittingPriority: .fittingSizeLevel
            ).height)
        }
        return heights + spacing * CGFloat(visible.count - 1)
    }

    /// 弹性 spacer 量高归零（高度扫查 A 类消欠定核心）：spacer
    /// hugging=1 本应被 fitting 优先级 50 压到 0，但卡无固有高、
    /// 在位 fitting 时余高全进 spacer 且自锁。加 height==0
    /// 优先级 200——高于 fitting 50，量高时 spacer 必为 0；
    /// 低于行内容，detent 真偏高时余高先走卡外弹性出口（确认
    /// 弹窗 bottomSpacer／MCP 密钥卡同款），出口缺席时才断本条
    /// 进 spacer，行高与组间隙不动。
    static func pinSpacerHeightToZeroForFitting(_ spacer: UIView) {
        let zeroHeight = spacer.heightAnchor.constraint(equalToConstant: 0)
        zeroHeight.priority = UILayoutPriority(rawValue: 200)
        zeroHeight.isActive = true
    }
}

extension NSLayoutConstraint {
    /// 降到 998：藏进 UIStackView 时让 required 塌高约束胜出，
    /// 隐藏区内部定高/最小高不再参与 fitting 撑高容器；可见时
    /// 998 仍高于 hugging，尺寸不变。返回自身便于写进 activate 数组。
    /// 定义放本文件（双 target、只依赖 UIKit）：调用方双 target
    /// 编译，定义若放仅 App target 的 BearyButton，
    /// BearyCoreTests 编译时报无此成员（#4161 CI 实证）。
    func bearyPriority998() -> NSLayoutConstraint {
        priority = UILayoutPriority(rawValue: 998)
        return self
    }
}
