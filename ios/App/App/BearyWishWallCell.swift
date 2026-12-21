import UIKit

/// 许愿墙愿望卡片行（原生版，2026-12-08）：App 干净风——surface1 卡片＋圆角 12＋
/// 微明度分层，不描边；手绘波浪圆角／微倾不做（Li 2026-12-08 定：手绘只在图标和 logo）。
/// 行为与网页版 1:1：标题＋已完成 pill、done 结果行、详情 3 行＋展开／收起、meta 行、
/// 赞成／反对投票＋净赞成。投票按钮走 BearyButton.applyVoteSelected（选中 ink 底＋bg 字）。
final class BearyWishWallCell: UITableViewCell {

    /// 卡片左右边距（与页边距同值）与卡片内边距。
    private static let cardMargin: CGFloat = BearySpace.lg
    private static let cardPadding: CGFloat = BearySpace.lg
    /// 详情截断行数（网页版 -webkit-line-clamp: 3 同款）。
    private static let detailMaxLines = 3
    /// 请求中投票钮置灰（网页版 :disabled opacity .45 同款）。
    private static let voteBusyAlpha: CGFloat = 0.45

    /// 点赞成／反对（传 1／-1；再点同票由调用方算成取消 0）。
    var onVote: ((Int) -> Void)?
    var onToggleExpand: (() -> Void)?
    /// 点右上 •••（举报／拉黑菜单；自己的愿望不显 •••）。
    var onMore: (() -> Void)?

    private let cardView = UIView()
    private let titleLabel = UILabel()
    private let donePill = BearyStatusPill(
        text: NSLocalizedString("wishwall.done", comment: ""),
        style: .done,
        textColor: BearyColors.deepOrangeText,
        borderColor: BearyColors.deepOrangeText
    )
    private let resultLabel = UILabel()
    private let detailLabel = UILabel()
    private let expandButton = BearyButton.inlineText()
    private let metaLabel = UILabel()
    private let upButton = BearyButton(style: .secondaryOutline(.regular))
    private let downButton = BearyButton(style: .secondaryOutline(.regular))
    private let netLabel = UILabel()
    /// 右上 ••• 菜单钮（日记卡片同款：icon_more 24pt 灰、28 帧、44 热区）。
    private let moreButton = BearyHit44Button(type: .custom)

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        backgroundColor = .clear

        cardView.translatesAutoresizingMaskIntoConstraints = false
        cardView.backgroundColor = BearyColors.surface1
        cardView.layer.cornerRadius = BearyCorners.single
        contentView.addSubview(cardView)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = BearyDynamicType.smallActionFont()
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = BearyColors.ink
        titleLabel.numberOfLines = 0
        cardView.addSubview(titleLabel)

        donePill.translatesAutoresizingMaskIntoConstraints = false
        cardView.addSubview(donePill)

        resultLabel.translatesAutoresizingMaskIntoConstraints = false
        resultLabel.font = BearyDynamicType.captionFont()
        resultLabel.adjustsFontForContentSizeCategory = true
        resultLabel.textColor = BearyColors.gray
        resultLabel.numberOfLines = 0
        cardView.addSubview(resultLabel)

        detailLabel.translatesAutoresizingMaskIntoConstraints = false
        detailLabel.font = BearyDynamicType.secondaryFont()
        detailLabel.adjustsFontForContentSizeCategory = true
        detailLabel.textColor = BearyColors.ink
        detailLabel.numberOfLines = Self.detailMaxLines
        cardView.addSubview(detailLabel)

        expandButton.addTarget(self, action: #selector(expandTapped), for: .touchUpInside)
        expandButton.bearyAddPressFeedback()
        cardView.addSubview(expandButton)

        metaLabel.translatesAutoresizingMaskIntoConstraints = false
        metaLabel.font = BearyDynamicType.captionFont()
        metaLabel.adjustsFontForContentSizeCategory = true
        metaLabel.textColor = BearyColors.gray
        metaLabel.numberOfLines = 0
        cardView.addSubview(metaLabel)

        for button in [upButton, downButton] {
            button.translatesAutoresizingMaskIntoConstraints = false
            button.contentEdgeInsets = UIEdgeInsets(top: 0, left: BearySpace.md, bottom: 0, right: BearySpace.md)
            button.bearyAddPressFeedback()
            cardView.addSubview(button)
        }
        upButton.addTarget(self, action: #selector(upTapped), for: .touchUpInside)
        downButton.addTarget(self, action: #selector(downTapped), for: .touchUpInside)

        netLabel.translatesAutoresizingMaskIntoConstraints = false
        netLabel.font = BearyDynamicType.buttonFont()
        netLabel.adjustsFontForContentSizeCategory = true
        netLabel.textColor = BearyColors.ink
        netLabel.setContentHuggingPriority(.required, for: .horizontal)
        cardView.addSubview(netLabel)

        moreButton.translatesAutoresizingMaskIntoConstraints = false
        moreButton.setImage(BearyFeedIconCache.image(named: "icon_more", pointSize: 24), for: .normal)
        moreButton.tintColor = BearyColors.gray
        moreButton.accessibilityLabel = NSLocalizedString("detail.more_actions", comment: "")
        moreButton.addTarget(self, action: #selector(moreTapped), for: .touchUpInside)
        moreButton.bearyAddPressFeedback()
        cardView.addSubview(moreButton)

        NSLayoutConstraint.activate([
            cardView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: BearySpace.sm),
            cardView.leadingAnchor.constraint(equalTo: contentView.safeAreaLayoutGuide.leadingAnchor, constant: Self.cardMargin),
            cardView.trailingAnchor.constraint(equalTo: contentView.safeAreaLayoutGuide.trailingAnchor, constant: -Self.cardMargin),
            cardView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -BearySpace.sm),

            titleLabel.topAnchor.constraint(equalTo: cardView.topAnchor, constant: Self.cardPadding),
            titleLabel.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: Self.cardPadding),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: moreButton.leadingAnchor, constant: -BearySpace.sm),

            moreButton.topAnchor.constraint(equalTo: cardView.topAnchor, constant: BearySpace.md),
            moreButton.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -BearySpace.sm),
            moreButton.widthAnchor.constraint(equalToConstant: 28),
            moreButton.heightAnchor.constraint(equalToConstant: 28),

            // donePill 约束单独存组（见 updateDonePillConstraints）：隐藏时整组禁用，
            // 标题拿回整行宽，不被隐藏 pill 的固有宽挤窄（UI 审查二轮第 23 项）。

            resultLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: BearySpace.sm),
            resultLabel.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: Self.cardPadding),
            resultLabel.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -Self.cardPadding),

            detailLabel.topAnchor.constraint(equalTo: resultLabel.bottomAnchor, constant: BearySpace.sm),
            detailLabel.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: Self.cardPadding),
            detailLabel.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -Self.cardPadding),

            expandButton.topAnchor.constraint(equalTo: detailLabel.bottomAnchor, constant: BearySpace.xs),
            expandButton.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: Self.cardPadding),
            expandButton.trailingAnchor.constraint(lessThanOrEqualTo: cardView.trailingAnchor, constant: -Self.cardPadding),

            metaLabel.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: Self.cardPadding),
            metaLabel.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -Self.cardPadding),

            upButton.topAnchor.constraint(equalTo: metaLabel.bottomAnchor, constant: BearySpace.md),
            upButton.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: Self.cardPadding),

            downButton.centerYAnchor.constraint(equalTo: upButton.centerYAnchor),
            downButton.leadingAnchor.constraint(equalTo: upButton.trailingAnchor, constant: BearySpace.sm),

            netLabel.centerYAnchor.constraint(equalTo: upButton.centerYAnchor),
            netLabel.leadingAnchor.constraint(greaterThanOrEqualTo: downButton.trailingAnchor, constant: BearySpace.sm),
            netLabel.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -Self.cardPadding),
        ])
        // 初始隐藏态：约束组禁用，configure 按 done 态再开（第 23 项）。
        updateDonePillConstraints(isDone: false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func prepareForReuse() {
        super.prepareForReuse()
        onVote = nil
        onToggleExpand = nil
        onMore = nil
        detailLabel.numberOfLines = Self.detailMaxLines
        // 复用重置：pill 回隐藏态且约束组禁用，configure 再按 done 态开关。
        updateDonePillConstraints(isDone: false)
    }

    private var donePillConstraints: [NSLayoutConstraint] = []

    /// 第 23 项：donePill 显隐与约束组同步——显示时挂 centerY/leading/trailing，
    /// 隐藏时整组禁用（hidden 视图约束照常占位，标题会被挤窄）。
    private func updateDonePillConstraints(isDone: Bool) {
        donePill.isHidden = !isDone
        if donePillConstraints.isEmpty {
            donePillConstraints = [
                donePill.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
                donePill.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: BearySpace.sm),
                donePill.trailingAnchor.constraint(lessThanOrEqualTo: moreButton.leadingAnchor, constant: -BearySpace.sm),
            ]
        }
        if isDone {
            NSLayoutConstraint.activate(donePillConstraints)
        } else {
            NSLayoutConstraint.deactivate(donePillConstraints)
        }
    }

    /// tableWidth：列表宽（cell 满宽），用来算详情是否溢出 3 行。
    func configure(with wish: BearyWish, isExpanded: Bool, isVoteBusy: Bool, tableWidth: CGFloat) {
        titleLabel.text = wish.title.nonBlank ?? wish.detail.nonBlank ?? NSLocalizedString("wishwall.anonymous", comment: "")
        // 自己的愿望不给举报／拉黑入口（认不出时服务端兜底拦自举报）。
        moreButton.isHidden = wish.isMine

        updateDonePillConstraints(isDone: wish.isDone)
        if wish.isDone {
            resultLabel.isHidden = false
            resultLabel.text = String(
                format: NSLocalizedString("wishwall.done_result_format", comment: ""),
                max(0, wish.upCount), max(0, wish.downCount), signedNet(wish.netVotes)
            )
        } else {
            resultLabel.isHidden = true
            resultLabel.text = nil
        }

        if let detail = wish.detail.nonBlank, wish.title.nonBlank != nil {
            detailLabel.isHidden = false
            detailLabel.text = detail
            detailLabel.numberOfLines = isExpanded ? 0 : Self.detailMaxLines
        } else {
            detailLabel.isHidden = true
            detailLabel.text = nil
        }
        // 溢出判定（网页版 scrollHeight 对比同款）：详情放得下 3 行就不出展开钮。
        let textWidth = tableWidth - Self.cardMargin * 2 - Self.cardPadding * 2
        expandButton.isHidden = wish.title.nonBlank == nil || !detailOverflows(wish.detail.nonBlank, textWidth: textWidth)
        expandButton.setTitle(
            NSLocalizedString(isExpanded ? "wishwall.collapse" : "wishwall.expand", comment: ""),
            for: .normal
        )

        metaLabel.text = wish.createdAt > 0
            ? NSLocalizedString("wishwall.anonymous", comment: "")
                + " · " + BearyLocalizedDate.yearMonthDayTimeString(from: Date(millisecondsSince1970: wish.createdAt))
            : NSLocalizedString("wishwall.anonymous", comment: "")

        // done 态无投票行（网页版同款）；投票行只在未完成时出现。
        let showVoteRow = !wish.isDone
        upButton.isHidden = !showVoteRow
        downButton.isHidden = !showVoteRow
        netLabel.isHidden = !showVoteRow
        if showVoteRow {
            upButton.setTitle(String(format: NSLocalizedString("wishwall.upvote_format", comment: ""), max(0, wish.upCount)), for: .normal)
            downButton.setTitle(String(format: NSLocalizedString("wishwall.downvote_format", comment: ""), max(0, wish.downCount)), for: .normal)
            upButton.applyVoteSelected(wish.myVote == 1)
            downButton.applyVoteSelected(wish.myVote == -1)
            upButton.accessibilityTraits = wish.myVote == 1 ? [.button, .selected] : [.button]
            downButton.accessibilityTraits = wish.myVote == -1 ? [.button, .selected] : [.button]
            upButton.isEnabled = !isVoteBusy
            downButton.isEnabled = !isVoteBusy
            upButton.alpha = isVoteBusy ? Self.voteBusyAlpha : 1
            downButton.alpha = isVoteBusy ? Self.voteBusyAlpha : 1
        }
        netLabel.text = String(format: NSLocalizedString("wishwall.net_format", comment: ""), signedNet(wish.netVotes))
        netLabel.font = BearyDynamicType.buttonFont()
        netLabel.textColor = BearyColors.ink

        // 详情空时 meta 顶到结果行／标题行：detailLabel 与 expandButton 隐藏后，
        // 约束链仍经它俩走（hidden 视图约束照常占位会留空）。把 meta 的顶锚改挂到
        // 最后一个可见视图上，避免空详情卡片多出一段空白。
        updateMetaTopAnchor(detailHidden: detailLabel.isHidden, expandHidden: expandButton.isHidden)
        // done 态无投票行：投票钮 hidden 后仍占高约束，卡片底不能再挂
        // upButton，否则已完成卡片底部多出一段空白。卡片底改挂最后一个可见视图。
        updateCardBottomAnchor(showVoteRow: showVoteRow)
    }

    private func signedNet(_ net: Int) -> String {
        net >= 0 ? "+\(net)" : "\(net)"
    }

    private func detailOverflows(_ detail: String?, textWidth: CGFloat) -> Bool {
        guard let detail, !detail.isEmpty, textWidth > 0 else { return false }
        let font = BearyDynamicType.secondaryFont()
        let size = (detail as NSString).boundingRect(
            with: CGSize(width: textWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font],
            context: nil
        ).size
        return size.height > font.lineHeight * CGFloat(Self.detailMaxLines) + 1
    }

    private var metaTopConstraint: NSLayoutConstraint?
    private var cardBottomConstraint: NSLayoutConstraint?

    private func updateMetaTopAnchor(detailHidden: Bool, expandHidden: Bool) {
        metaTopConstraint?.isActive = false
        let anchor: NSLayoutYAxisAnchor
        if !detailHidden, !expandHidden {
            anchor = expandButton.bottomAnchor
        } else if !detailHidden {
            anchor = detailLabel.bottomAnchor
        } else if !resultLabel.isHidden {
            anchor = resultLabel.bottomAnchor
        } else {
            anchor = titleLabel.bottomAnchor
        }
        let constraint = metaLabel.topAnchor.constraint(equalTo: anchor, constant: BearySpace.sm)
        constraint.isActive = true
        metaTopConstraint = constraint
    }

    private func updateCardBottomAnchor(showVoteRow: Bool) {
        cardBottomConstraint?.isActive = false
        let anchor: NSLayoutYAxisAnchor = showVoteRow ? upButton.bottomAnchor : metaLabel.bottomAnchor
        let constraint = cardView.bottomAnchor.constraint(equalTo: anchor, constant: Self.cardPadding)
        constraint.isActive = true
        cardBottomConstraint = constraint
    }

    @objc private func moreTapped() { onMore?() }
    @objc private func upTapped() { onVote?(1) }
    @objc private func downTapped() { onVote?(-1) }
    @objc private func expandTapped() { onToggleExpand?() }
}

