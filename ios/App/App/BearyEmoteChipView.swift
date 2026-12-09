import UIKit

// O-2 拆分：回应 chip（自 BearyDiaryCardCell.swift 纯搬移，零行为变化）


// MARK: - 回应 chip（A 批小修：边框深浅切换不跟随）

/// 两页原 chip 都是 UIView 容器 + 内层横排（播放器 24 + 计数）+ 透明点击层；
/// 本组件收敛为一处，并自带 traitCollectionDidChange 重刷边框（CGColor
/// 赋值时固化，不重赋即停留在旧主题色）——个人主页 chip 边框深浅切换不
/// 跟随的问题由此根治，cell 侧不再另起一套遍历重刷（二选一，只此一套）。
/// 点击层为 BearyHit44Button（视觉仍为整 chip 尺寸，只扩热区）；mine 态：
/// 底色 hov、边框 ink；非 mine：底色 surface2、边框 line。
/// 2026-12-06 本地优先收窄：chip 去计数改圆——只留一只熊脸（24pt 播放器，
/// 上下左右各 5pt 内边距，34×34 圆），计数不再显示、不再读屏；
/// render 的 count 参数只留签名兼容（调用方照常传，内部不再使用）。
final class BearyEmoteChipView: UIView {

    private let row = UIStackView()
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
        row.spacing = 6 // beary-lint: allow
        row.alignment = .center
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        overlayButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(overlayButton)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 5),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -5),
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

    /// pill 形兜底：圆角恒取高的一半，任何高度下都是圆形（34 高时即 17）；
    /// 即使某路残留 transform 使 bounds 翻倍，显示圆角仍为显示高的一半。
    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.height > 0 {
            layer.cornerRadius = bounds.height / 2
        }
    }
    /// 池化渲染：样式/tag 由调用方随后写 overlayButton；key 不变且已在播时
    /// 不重播（每次渲染都 play() 会从 0 帧重画描线）、停播时恢复播放；key 变了
    /// 才换播放器；不重建容器与约束。count 只留签名兼容，不再显示、不再读屏。
    func render(key: String, count: Int, mine: Bool) {
        _ = count
        mineFlag = mine
        // 无障碍名（v28 §八）：表情名进 label，已贴／未贴进 value，
        // 读屏连读如「抱抱，已贴」。名字走 BearyText.moodNames（32 熊脸名
        // 已进 String Catalog mood.*，跟随系统语言）；已贴／未贴走
        // String Catalog（diary_card.emote_chip_posted 等）。标签挂在
        // 整 chip 的点击层上（可交互元素）。
        let emoteName = BearyText.moodNames[key] ?? key
        let postedState = NSLocalizedString(
            mine ? "diary_card.emote_chip_posted" : "diary_card.emote_chip_not_posted", comment: "")
        overlayButton.accessibilityLabel = emoteName
        overlayButton.accessibilityValue = postedState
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
