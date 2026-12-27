import UIKit
import XCTest

/// 底部 sheet 量高探针（2026-12-20 高度扫查保证不再复发）：
/// 每种形态按现行约束结构搭最小子树，断言 preferred 合成高与
/// 内容实测高（各段 fitting＋底空白 24）差 <=2pt。真实 VC 不在
/// 本 target（依赖链过长），探针测的是共用纯核 BearySheetSizing
/// ＋各形态的约束形状（spacer 归零、底锚等式、整 view 去双计）。
final class BearySheetSizingProbeTests: XCTestCase {

    private let width: CGFloat = 390
    /// 标准底空白：contentBottomPadding 8＋有效安全区 16。
    private let bottomBlank: CGFloat = 24

    /// Mirrors the production scope row's explicit child-owned constraints.
    /// The production settings VC itself is app-target only.
    func testDeletionScopeTextAndRadioDoNotCollapseAtLargeFontsOrNarrowWidths() {
        func makeRow(font: UIFont, detail: String) -> (UIControl, UIStackView, UILabel, UILabel, UIView) {
            let row = UIControl()
            row.translatesAutoresizingMaskIntoConstraints = false
            let radio = UIView()
            radio.translatesAutoresizingMaskIntoConstraints = false
            let title = UILabel()
            let fixtureTitle = "This device and cloud"
            title.text = fixtureTitle
            title.font = font
            title.numberOfLines = 0
            title.setContentCompressionResistancePriority(.required, for: .vertical)
            let explanation = UILabel()
            explanation.text = detail
            explanation.font = font
            explanation.numberOfLines = 0
            explanation.setContentCompressionResistancePriority(.required, for: .vertical)
            let stack = UIStackView(arrangedSubviews: [title, explanation])
            stack.translatesAutoresizingMaskIntoConstraints = false
            stack.axis = .vertical
            stack.spacing = 4 // beary-lint: allow （synthetic constraint probe mirrors production xs; app design tokens are not linked into this test target）
            row.addSubview(radio)
            row.addSubview(stack)
            NSLayoutConstraint.activate([
                radio.widthAnchor.constraint(equalToConstant: 22),
                radio.heightAnchor.constraint(equalToConstant: 22),
                radio.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 16),
                radio.topAnchor.constraint(equalTo: row.topAnchor, constant: 16),
                radio.bottomAnchor.constraint(lessThanOrEqualTo: row.bottomAnchor, constant: -16),
                stack.leadingAnchor.constraint(equalTo: radio.trailingAnchor, constant: 12),
                stack.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -16),
                stack.topAnchor.constraint(equalTo: row.topAnchor, constant: 16),
                stack.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -16),
                row.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
            ])
            return (row, stack, title, explanation, radio)
        }
        let detail = "This is a long synthetic explanation. The selected scope must remain fully visible and readable before any destructive action can be chosen."
        for width in [CGFloat(320), CGFloat(390), CGFloat(600)] {
            for category in [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
                let traits = UITraitCollection(preferredContentSizeCategory: category)
                let font = UIFontMetrics(forTextStyle: .body).scaledFont(
                    for: UIFont.systemFont(ofSize: 15), compatibleWith: traits) // beary-lint: allow （synthetic base font in probe; app DynamicType is not linked into test target）
                let (row, stack, title, explanation, radio) = makeRow(font: font, detail: detail)
                let height = fittingHeight(row, width: width - 32)
                XCTAssertGreaterThan(height, 54)
                let host = UIView(frame: CGRect(x: 0, y: 0, width: width - 32, height: ceil(height)))
                host.addSubview(row)
                NSLayoutConstraint.activate([
                    row.topAnchor.constraint(equalTo: host.topAnchor),
                    row.bottomAnchor.constraint(equalTo: host.bottomAnchor),
                    row.leadingAnchor.constraint(equalTo: host.leadingAnchor),
                    row.trailingAnchor.constraint(equalTo: host.trailingAnchor)
                ])
                host.layoutIfNeeded()
                XCTAssertGreaterThan(stack.bounds.width, 0)
                XCTAssertGreaterThanOrEqual(title.bounds.height + 1, font.lineHeight)
                XCTAssertGreaterThanOrEqual(explanation.bounds.height + 1, font.lineHeight)
                XCTAssertGreaterThanOrEqual(explanation.bounds.height + 1,
                    explanation.sizeThatFits(CGSize(width: explanation.bounds.width, height: .greatestFiniteMagnitude)).height)
                XCTAssertGreaterThanOrEqual(row.bounds.maxY + 0.5, radio.frame.maxY + 16)
            }
        }
    }

    /// Mirrors the fixed destructive footer plus scrollable scope viewport;
    /// no deletion action is ever invoked in this synthetic constraint test.
    func testDeletionScopeOverflowScrollsWhileDestructiveFooterStaysDisabledAndFixed() {
        let host = UIView(frame: CGRect(x: 0, y: 0, width: 320, height: 300))
        let scroll = UIScrollView()
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 12 // beary-lint: allow （synthetic probe mirrors production md; tokens absent from test target）
        let footer = UIButton(type: .system)
        footer.isEnabled = false
        for subview in [scroll, stack, footer] as [UIView] { subview.translatesAutoresizingMaskIntoConstraints = false }
        host.addSubview(scroll)
        host.addSubview(footer)
        scroll.addSubview(stack)
        for _ in 0..<3 {
            let option = UILabel()
            option.numberOfLines = 0
            option.font = .systemFont(ofSize: 32) // beary-lint: allow （synthetic accessibility-overflow stress font, not a production style value）
            let fixtureExplanation = "Synthetic selectable scope, with a long consequence which must remain readable."
            option.text = fixtureExplanation
            option.setContentCompressionResistancePriority(.required, for: .vertical)
            stack.addArrangedSubview(option)
        }
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: host.topAnchor, constant: 16),
            scroll.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: 16),
            scroll.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -16),
            scroll.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
            footer.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: host.bottomAnchor, constant: -8),
            footer.heightAnchor.constraint(equalToConstant: 44)
        ])
        host.layoutIfNeeded()
        XCTAssertGreaterThan(scroll.contentSize.height, scroll.bounds.height)
        let footerFrame = footer.frame
        scroll.contentOffset.y = scroll.contentSize.height - scroll.bounds.height
        host.layoutIfNeeded()
        XCTAssertEqual(footer.frame, footerFrame)
        XCTAssertFalse(footer.isEnabled)
        XCTAssertGreaterThanOrEqual(scroll.contentOffset.y + scroll.bounds.height + 1,
            stack.arrangedSubviews.last?.frame.maxY ?? .infinity)
    }

    /// Verify the exact constraint shape used by DiaryBookEntries on narrow/wide pane changes.
    func testBookEntriesColumnAndHeaderStayAlignedAcrossBreakpoints() {
        let host = UIView(frame: CGRect(x: 0, y: 0, width: 820, height: 600))
        let table = UIView()
        let header = UIView()
        for child in [header, table] {
            child.translatesAutoresizingMaskIntoConstraints = false
            host.addSubview(child)
        }
        let full = table.widthAnchor.constraint(equalTo: host.widthAnchor)
        full.priority = UILayoutPriority(999)
        let cap = table.widthAnchor.constraint(lessThanOrEqualToConstant: 600)
        NSLayoutConstraint.activate([
            table.leadingAnchor.constraint(greaterThanOrEqualTo: host.leadingAnchor),
            table.trailingAnchor.constraint(lessThanOrEqualTo: host.trailingAnchor),
            table.centerXAnchor.constraint(equalTo: host.centerXAnchor),
            full,
            header.centerXAnchor.constraint(equalTo: table.centerXAnchor),
            header.widthAnchor.constraint(equalTo: table.widthAnchor),
            header.topAnchor.constraint(equalTo: host.topAnchor),
            header.heightAnchor.constraint(equalToConstant: 80),
            table.topAnchor.constraint(equalTo: header.bottomAnchor),
            table.bottomAnchor.constraint(equalTo: host.bottomAnchor),
        ])
        for (width, expected) in [(CGFloat(820), CGFloat(820)), (821, 600), (1024, 600), (600, 600), (400, 400)] {
            host.frame.size.width = width
            cap.isActive = width >= 821
            host.setNeedsLayout()
            host.layoutIfNeeded()
            XCTAssertEqual(table.frame.width, expected, accuracy: 0.5)
            XCTAssertEqual(table.frame.midX, width / 2, accuracy: 0.5)
            XCTAssertEqual(header.frame.width, table.frame.width, accuracy: 0.5)
            XCTAssertEqual(header.frame.midX, table.frame.midX, accuracy: 0.5)
            XCTAssertFalse(table.hasAmbiguousLayout)
            XCTAssertFalse(header.hasAmbiguousLayout)
        }
    }

    private func fittingHeight(_ view: UIView, width: CGFloat) -> CGFloat {
        view.systemLayoutSizeFitting(
            CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        ).height
    }

    private func fixedRow(height: CGFloat) -> UIView {
        let row = UIView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.heightAnchor.constraint(equalToConstant: height).isActive = true
        row.setContentHuggingPriority(.required, for: .vertical)
        row.setContentCompressionResistancePriority(.required, for: .vertical)
        return row
    }

    /// 分组卡形态（ConfirmSheet 多操作）：行＋弹性 spacer。
    /// 在位 fitting 时宿主先被拉到 800 高（present 预排同款），
    /// spacer 仍须量出 0，卡高只等于行高和。
    func testGroupedCardSpacerMeasuresZeroInPlace() {
        let card = UIView()
        card.translatesAutoresizingMaskIntoConstraints = false
        card.setContentHuggingPriority(.required, for: .vertical)
        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.distribution = .fill
        card.addSubview(stack)
        let spacer = UIView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        spacer.setContentHuggingPriority(UILayoutPriority(rawValue: 1), for: .vertical)
        spacer.setContentCompressionResistancePriority(UILayoutPriority(rawValue: 1), for: .vertical)
        spacer.heightAnchor.constraint(greaterThanOrEqualToConstant: 0).isActive = true
        BearySheetSizing.pinSpacerHeightToZeroForFitting(spacer)
        stack.addArrangedSubview(fixedRow(height: 44))
        stack.addArrangedSubview(fixedRow(height: 44))
        stack.addArrangedSubview(spacer)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: card.topAnchor),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor),
        ])
        let host = UIView(frame: CGRect(x: 0, y: 0, width: width, height: 800))
        host.addSubview(card)
        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: host.topAnchor),
            card.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: 16),
            card.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -16),
            card.bottomAnchor.constraint(equalTo: host.bottomAnchor, constant: -bottomBlank),
        ])
        host.layoutIfNeeded()
        XCTAssertGreaterThan(spacer.bounds.height, 100, "extra height should enter spacer in place")
        let measured = fittingHeight(card, width: width - 32)
        XCTAssertEqual(measured, 88, accuracy: 2, "spacer must measure zero")
        // preferred 合成：说明段 66＋卡 88＋底边距 8＋安全区 16。
        let preferred = BearySheetSizing.composedHeight(
            fittingHeights: [66, measured], bottomPadding: 8, safeBottom: 16
        )
        XCTAssertEqual(preferred, 66 + 88 + bottomBlank, accuracy: 2)
    }

    /// 卡片菜单形态（2026-12-21 Li 真机：编辑内容单行卡约 75pt）：
    /// 五组卡（1/2/2/2/1 行）纵栈＋下方弹性余高出口，宿主比内容
    /// 高 32 时余高全进出口、第一卡仍一行高；逐卡量高只剩行高
    /// 与组间距，不把已拉伸的栈高自锁进量高。
    func testGroupedMenuStackOutletAndPerCardMeasure() {
        func groupedCard(rows: Int) -> UIView {
            let card = UIView()
            card.translatesAutoresizingMaskIntoConstraints = false
            card.setContentHuggingPriority(.required, for: .vertical)
            let stack = UIStackView()
            stack.translatesAutoresizingMaskIntoConstraints = false
            stack.axis = .vertical
            stack.distribution = .fill
            card.addSubview(stack)
            let spacer = UIView()
            spacer.translatesAutoresizingMaskIntoConstraints = false
            spacer.setContentHuggingPriority(UILayoutPriority(rawValue: 1), for: .vertical)
            spacer.setContentCompressionResistancePriority(UILayoutPriority(rawValue: 1), for: .vertical)
            spacer.heightAnchor.constraint(greaterThanOrEqualToConstant: 0).isActive = true
            BearySheetSizing.pinSpacerHeightToZeroForFitting(spacer)
            for _ in 0..<rows {
                stack.addArrangedSubview(fixedRow(height: 44))
            }
            stack.addArrangedSubview(spacer)
            NSLayoutConstraint.activate([
                stack.topAnchor.constraint(equalTo: card.topAnchor),
                stack.leadingAnchor.constraint(equalTo: card.leadingAnchor),
                stack.trailingAnchor.constraint(equalTo: card.trailingAnchor),
                stack.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            ])
            return card
        }
        let cards = [1, 2, 2, 2, 1].map(groupedCard)
        let buttonStack = UIStackView(arrangedSubviews: cards)
        buttonStack.translatesAutoresizingMaskIntoConstraints = false
        buttonStack.axis = .vertical
        buttonStack.spacing = 16 // beary-lint: allow（探针结构间距，模拟确认弹窗组间距 lg）
        buttonStack.distribution = .fill
        let outlet = UIView()
        outlet.translatesAutoresizingMaskIntoConstraints = false
        outlet.setContentHuggingPriority(UILayoutPriority(rawValue: 1), for: .vertical)
        outlet.setContentCompressionResistancePriority(UILayoutPriority(rawValue: 1), for: .vertical)
        outlet.heightAnchor.constraint(greaterThanOrEqualToConstant: 0).isActive = true
        // 内容高：行 8×44＋组间距 4×16＝416；宿主多给 32。
        let host = UIView(frame: CGRect(x: 0, y: 0, width: width, height: 416 + 32 + bottomBlank))
        host.addSubview(buttonStack)
        host.addSubview(outlet)
        NSLayoutConstraint.activate([
            buttonStack.topAnchor.constraint(equalTo: host.topAnchor),
            buttonStack.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: 16),
            buttonStack.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -16),
            outlet.topAnchor.constraint(equalTo: buttonStack.bottomAnchor),
            outlet.leadingAnchor.constraint(equalTo: buttonStack.leadingAnchor),
            outlet.trailingAnchor.constraint(equalTo: buttonStack.trailingAnchor),
            outlet.bottomAnchor.constraint(equalTo: host.bottomAnchor, constant: -bottomBlank),
        ])
        host.layoutIfNeeded()
        XCTAssertEqual(cards[0].bounds.height, 44, accuracy: 2, "extra height must not enter first card")
        XCTAssertEqual(outlet.bounds.height, 32, accuracy: 2, "extra height should land in outlet")
        let measured = BearySheetSizing.stackedFittingHeight(
            arrangedSubviews: buttonStack.arrangedSubviews,
            spacing: buttonStack.spacing,
            width: width - 32
        )
        XCTAssertEqual(measured, 416, accuracy: 2, "per-card measure must not self-lock stretched stack")
    }

    /// 单操作／纯菜单形态：滚动内容段＋单钮段，底空白 24。
    func testSingleActionAndPureMenuHeights() {
        let single = BearySheetSizing.composedHeight(
            fittingHeights: [82, 52], bottomPadding: 8, safeBottom: 16
        )
        XCTAssertEqual(single, 82 + 52 + bottomBlank, accuracy: 2)
        let pureMenu = BearySheetSizing.composedHeight(
            fittingHeights: [30, 88], bottomPadding: 8, safeBottom: 16
        )
        XCTAssertEqual(pureMenu, 30 + 88 + bottomBlank, accuracy: 2)
        // 进场前 extra 与进窗口真实安全区同值，量高一致不跳。
        let preWindow = BearySheetSizing.composedHeight(
            fittingHeights: [82, 52], bottomPadding: 8, safeBottom: 0, extraBottomInset: 16
        )
        XCTAssertEqual(preWindow, single, accuracy: 2)
    }

    /// 选择日期形态：标题＋滚轮＋完成钮分段合成，不再整 view
    /// fitting 后再加 padding+safe 双计。
    func testDatePickerComposedHeight() {
        let preferred = BearySheetSizing.composedHeight(
            fittingHeights: [20, 216, 52],
            bottomPadding: 30 + 8 + 12 + 8,
            safeBottom: 16
        )
        XCTAssertEqual(preferred, 30 + 20 + 8 + 216 + 12 + 52 + bottomBlank, accuracy: 2)
    }

    /// 快照列表／预览形态：整 view fitting 已含底边距＋当前
    /// 安全区，只补差额；四种安全区情形底空白同为 24。
    func testWholeViewFittingDoesNotDoubleCountSafeArea() {
        // 内容 200＋底边距 8，fitting 随当前安全区变。
        let cases: [(safe: CGFloat, extra: CGFloat)] = [
            (0, 16),   // 进场前，extra 补齐
            (16, 0),   // 进窗口压区生效
            (34, 0),   // 压区未生效，减超出
            (20, 20),  // iPad extra 封顶 16
        ]
        for item in cases {
            let fitting = 200 + 8 + item.safe
            let preferred = BearySheetSizing.wholeViewHeight(
                fittingHeight: fitting, safeBottom: item.safe, extraBottomInset: item.extra
            )
            XCTAssertEqual(preferred, 200 + bottomBlank, accuracy: 2, "safe=\(item.safe) extra=\(item.extra)")
        }
    }

    /// 语音三态形态：隐藏段不占高；录好了有防塌下限，
    /// 过渡期量到塌陷值也不把 preferred 压到标题一条。
    func testVoiceStatesAndRecordedFloor() {
        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = 16 // beary-lint: allow（探针结构间距，模拟语音栈 lg）
        let title = fixedRow(height: 24)
        let curve = fixedRow(height: 72)
        let start = fixedRow(height: 52)
        let recorded = fixedRow(height: 120)
        for view in [title, curve, start, recorded] {
            stack.addArrangedSubview(view)
        }
        // 待录：标题＋线＋开始钮。
        recorded.isHidden = true
        let idle = fittingHeight(stack, width: width - 48)
        XCTAssertEqual(idle, 24 + 16 + 72 + 16 + 52, accuracy: 2)
        // 录好了：标题＋播放卡段（线塌 0 隐藏、开始钮隐藏）。
        curve.isHidden = true
        start.isHidden = true
        recorded.isHidden = false
        let recordedHeight = fittingHeight(stack, width: width - 48)
        XCTAssertEqual(recordedHeight, 24 + 16 + 120, accuracy: 2)
        let preferred = BearySheetSizing.composedHeight(
            fittingHeights: [recordedHeight],
            bottomPadding: 32,
            safeBottom: 16,
            minimumHeight: 208
        )
        XCTAssertEqual(preferred, 24 + recordedHeight + bottomBlank, accuracy: 2)
        // 过渡塌陷量测（只剩标题）被下限托住，不自锁成一条。
        let collapsed = BearySheetSizing.composedHeight(
            fittingHeights: [24],
            bottomPadding: 32,
            safeBottom: 16,
            minimumHeight: 208
        )
        XCTAssertEqual(collapsed, 208, accuracy: 2)
    }

    /// 日记本编辑形态：顶距＋内容＋钮上距＋钮高＋钮下距＋安全区，
    /// 不再加 safeAreaInsets.top；底空白 24。
    func testBookEditComposedHeight() {
        let preferred = BearySheetSizing.composedHeight(
            fittingHeights: [400],
            bottomPadding: 16 + 24 + 52 + 8,
            safeBottom: 16
        )
        XCTAssertEqual(preferred, 16 + 400 + 24 + 52 + bottomBlank, accuracy: 2)
    }

    /// extra 封顶：iPad 窗口安全区原值进场前也不多算。
    func testExtraBottomInsetCapped() {
        XCTAssertEqual(BearySheetSizing.bottomSafeAreaInset(safeBottom: 0, extraBottomInset: 34), 16)
        XCTAssertEqual(BearySheetSizing.bottomSafeAreaInset(safeBottom: 34, extraBottomInset: 0), 16)
        XCTAssertEqual(BearySheetSizing.bottomSafeAreaInset(safeBottom: 0, extraBottomInset: 0), 0)
    }
}
