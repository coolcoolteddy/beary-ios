import UIKit

// O-2 拆分：+ 钮（自 BearyDiaryCardCell.swift 纯搬移）


// MARK: - + 钮：34×34、灰色加号，无外框（2026-12-16 Li 定去圆框）

/// 首页原 BearyFeedDashedAddButton，合并时父类由 UIButton 换为
/// BearyHit44Button（视觉 34×34 不变，热区扩到 44）。
final class BearyDiaryCardDashedAddButton: BearyHit44Button {

    /// 回应行末 + 钮共享构造（详情页、卡片 feed、卡片 profile 三处同款）：
    /// 无外框、icon_plus 24、灰色、无障碍名「贴一只小熊」、34×34、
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
