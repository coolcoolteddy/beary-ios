import Foundation
import UIKit

/// 圣诞活动本机进度存取：游客零外联，进度只存本机 UserDefaults，
/// 删除或换机不保留（活动页明示）。服务端只在登录领取时发天数。
enum BearyChristmasActivityStore {
    private static let key = "beary_christmas_2026_state"

    static func load() -> BearyChristmasActivityLogic.State {
        guard let data = UserDefaults.standard.data(forKey: key),
              let state = try? JSONDecoder().decode(
                BearyChristmasActivityLogic.State.self, from: data)
        else { return BearyChristmasActivityLogic.State() }
        return state
    }

    static func save(_ state: BearyChristmasActivityLogic.State) {
        guard let data = try? JSONEncoder().encode(state) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }

    /// 真实北京时间年月日（不用开发者假日，写路径认真日期）。
    static func todayBeijing() -> (year: Int, month: Int, day: Int)? {
        BearyBeijingDay.components(ofMs: Date.nowMs)
    }

    static var shouldShowEntry: Bool {
        guard let t = todayBeijing() else { return false }
        let s = load()
        return BearyChristmasActivityLogic.shouldShowEntry(
            year: t.year, month: t.month, day: t.day,
            openedCount: s.opened.count, claimed: s.claimed)
    }
}

/// 集圣诞表情活动页（2026-12-22 Li 定）：点进活动页当天首次给
/// 1 币，1 币开一次礼盒，集齐四款现有圣诞动态表情换 7 天 Plus，
/// 第 5 次重复款再换 1 天。画面按预览 v5（2026-12-22 Li 定）：
/// 彩灯串、冬青、雪地松树加强节日氛围，官方圣诞花环压在礼盒上，
/// 礼盒橙盖红丝带居中对齐（盖身共用同一中轴），不用小熊/logo，
/// 奖品四款官方动态表情原样播放。开盒有动画：盒盖弹开、表情
/// 飞出落进收集行；减动效直达终态。
final class BearyChristmasActivityViewController: UIViewController {
    var onRequireLogin: (() -> Void)?
    var edgeDismiss: BearyEdgeDismissController?

    private var state = BearyChristmasActivityStore.load()
    private var grantedToday = false
    private var claiming = false
    private var opening = false
    private var openingGeneration = 0
    private var flyView: UIView?
    private var pendingOpenMessage: String?
    private let giftBox = BearyChristmasGiftBoxView()
    private weak var scrollView: UIScrollView?

    private let coinLabel = UILabel()
    private let coinPill = UIView()
    private let statusLabel = UILabel()
    private let actionButton = UIButton(type: .system)
    private let costLabel = UILabel()
    private var collectionViews: [UIView] = []

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = BearyColors.bg
        // 点进即给币：当天首次进入活动页给 1 币，同日再进不给。
        if let t = BearyChristmasActivityStore.todayBeijing() {
            let dayKey = BearyBeijingDay.dayKey(year: t.year, month: t.month, day: t.day)
            grantedToday = BearyChristmasActivityLogic.grantDailyCoin(
                state: &state, dayKey: dayKey, year: t.year, month: t.month, day: t.day)
            if grantedToday { BearyChristmasActivityStore.save(state) }
        }
        buildUI()
        refresh()
        NotificationCenter.default.addObserver(
            self, selector: #selector(refresh),
            name: .bearyPlusStatusChanged, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(refresh),
            name: UIApplication.willEnterForegroundNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(snapOpening),
            name: UIApplication.willResignActiveNotification, object: nil)
    }

    private func label(_ text: String, font: UIFont, color: UIColor) -> UILabel {
        let l = UILabel()
        l.text = text
        l.font = font
        l.textColor = color
        l.adjustsFontForContentSizeCategory = true
        l.numberOfLines = 0
        l.textAlignment = .center
        l.translatesAutoresizingMaskIntoConstraints = false
        return l
    }

    private func buildUI() {
        let scroll = UIScrollView()
        scrollView = scroll
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)

        // 关闭钮走官方液态玻璃圆工厂（与 Plus/年度报告/登录页同款），
        // 且必须在 scroll 之后入树：旧写法先加关闭钮、后加全屏 scroll，
        // scroll 盖住关闭钮，图标透过透明底看得见却点不到（2026-12-23 真机）。
        let close = BearyButton.closeButton()
        close.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        close.bearyAddPressFeedback()
        close.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(close)
        let content = UIView()
        content.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(content)

        let title = label(NSLocalizedString("christmas.title", comment: ""),
                          font: BearyDynamicType.heroNameFont(), color: BearyColors.ink)
        let subtitle = label(NSLocalizedString("christmas.subtitle", comment: ""),
                             font: BearyDynamicType.secondaryFont(), color: BearyColors.gray)
        // v5：副标题下彩灯串，四款奖品表情挂在灯串下。
        let garland = BearyChristmasDecorView(kind: .garland)
        let hanging = UIStackView()
        hanging.axis = .horizontal
        hanging.distribution = .fillEqually
        hanging.spacing = BearySpace.sm
        hanging.translatesAutoresizingMaskIntoConstraints = false
        hanging.isAccessibilityElement = false
        for key in BearyChristmasActivityLogic.emoteKeys {
            // 灯串下四款只作静态展示，避免与收集行+花环九个 Lottie 同播。
            let emote = BearyEmoteView(key: key, animated: false)
            emote.translatesAutoresizingMaskIntoConstraints = false
            emote.isAccessibilityElement = false
            emote.widthAnchor.constraint(equalToConstant: 56).isActive = true
            emote.heightAnchor.constraint(equalToConstant: 56).isActive = true
            let holder = UIView()
            holder.addSubview(emote)
            emote.centerXAnchor.constraint(equalTo: holder.centerXAnchor).isActive = true
            emote.centerYAnchor.constraint(equalTo: holder.centerYAnchor).isActive = true
            hanging.addArrangedSubview(holder)
        }
        // v5 主视觉：暖光晕/雪花/松树/雪地打底，花环压礼盒。
        let hero = UIView()
        hero.translatesAutoresizingMaskIntoConstraints = false
        hero.isAccessibilityElement = false
        let heroDecor = BearyChristmasDecorView(kind: .hero)
        hero.addSubview(heroDecor)
        let wreath = BearyEmoteView(key: "christmaswreath", animated: true)
        wreath.translatesAutoresizingMaskIntoConstraints = false
        wreath.isAccessibilityElement = false
        hero.addSubview(wreath)
        giftBox.translatesAutoresizingMaskIntoConstraints = false
        giftBox.isAccessibilityElement = false
        hero.addSubview(giftBox)
        let collectionGarland = BearyChristmasDecorView(kind: .garland)

        coinLabel.font = BearyDynamicType.secondarySemiboldFont()
        coinLabel.textColor = BearyColors.ink
        coinLabel.adjustsFontForContentSizeCategory = true
        coinLabel.textAlignment = .center
        coinLabel.translatesAutoresizingMaskIntoConstraints = false
        // 圆角只能按高度一半（999 会把底色/边框裁空，活动币胶囊真机只剩字）。
        coinPill.backgroundColor = BearyColors.surface1
        coinPill.layer.borderWidth = 1.5
        coinPill.layer.borderColor = BearyChristmasPalette.gold.cgColor
        coinPill.translatesAutoresizingMaskIntoConstraints = false
        coinPill.addSubview(coinLabel)

        let collection = UIStackView()
        collection.axis = .horizontal
        collection.distribution = .fillEqually
        collection.spacing = BearySpace.sm
        collection.translatesAutoresizingMaskIntoConstraints = false
        for key in BearyChristmasActivityLogic.emoteKeys {
            collection.addArrangedSubview(makeCollectionItem(key: key))
        }

        statusLabel.font = BearyDynamicType.secondaryFont()
        statusLabel.textColor = BearyColors.gray
        statusLabel.adjustsFontForContentSizeCategory = true
        statusLabel.numberOfLines = 0
        statusLabel.textAlignment = .center
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        actionButton.titleLabel?.font = BearyDynamicType.buttonFont()
        actionButton.titleLabel?.adjustsFontForContentSizeCategory = true
        actionButton.backgroundColor = BearyColors.ink
        actionButton.setTitleColor(BearyColors.bg, for: .normal)
        actionButton.setTitleColor(BearyColors.bg, for: .disabled)
        // 圆角按高度一半同步 + 统一按钮规则（hugging 防拉伸）：
        // 旧 999 圆角把墨底裁空，白字压白底，币 0 禁用态整钮看不见。
        BearyPillButton.applyHalfHeightRadius(actionButton)
        actionButton.bearyApplyUnifiedButtonRules(minimumHeight: 52)
        actionButton.layer.borderWidth = 1.5
        actionButton.layer.borderColor = BearyChristmasPalette.gold.cgColor
        actionButton.addTarget(self, action: #selector(actionTapped), for: .touchUpInside)
        actionButton.bearyAddPressFeedback()
        actionButton.translatesAutoresizingMaskIntoConstraints = false

        costLabel.font = BearyDynamicType.captionFont()
        costLabel.textColor = BearyColors.gray
        costLabel.adjustsFontForContentSizeCategory = true
        costLabel.numberOfLines = 0
        costLabel.textAlignment = .center
        costLabel.translatesAutoresizingMaskIntoConstraints = false

        let rules = label(NSLocalizedString("christmas.rules", comment: ""),
                          font: BearyDynamicType.captionFont(), color: BearyColors.gray)
        rules.textAlignment = .left

        let stack = UIStackView(arrangedSubviews: [
            title, subtitle, garland, hanging, hero, coinPill,
            collectionGarland, collection,
            statusLabel, actionButton, costLabel, rules,
        ])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = BearySpace.lg
        stack.setCustomSpacing(BearySpace.sm, after: title)
        stack.setCustomSpacing(BearySpace.xs, after: subtitle)
        stack.setCustomSpacing(BearySpace.xs, after: garland)
        stack.setCustomSpacing(BearySpace.sm, after: hanging)
        stack.setCustomSpacing(BearySpace.sm, after: hero)
        stack.setCustomSpacing(BearySpace.sm, after: coinPill)
        stack.setCustomSpacing(BearySpace.xs, after: collectionGarland)
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)

        NSLayoutConstraint.activate([
            close.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: BearySpace.sm),
            close.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: BearySpace.sm),
            close.widthAnchor.constraint(equalToConstant: 44),
            close.heightAnchor.constraint(equalToConstant: 44),
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            content.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            content.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            content.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            content.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: BearySpace.lg),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: BearySpace.lg),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -BearySpace.lg),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -BearySpace.lg),
            stack.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualToConstant: 600),
            garland.widthAnchor.constraint(equalTo: stack.widthAnchor),
            garland.heightAnchor.constraint(equalToConstant: 28),
            hanging.widthAnchor.constraint(equalTo: stack.widthAnchor),
            hanging.heightAnchor.constraint(equalToConstant: 60),
            hero.widthAnchor.constraint(equalTo: stack.widthAnchor),
            hero.heightAnchor.constraint(equalToConstant: 252),
            heroDecor.topAnchor.constraint(equalTo: hero.topAnchor),
            heroDecor.leadingAnchor.constraint(equalTo: hero.leadingAnchor),
            heroDecor.trailingAnchor.constraint(equalTo: hero.trailingAnchor),
            heroDecor.bottomAnchor.constraint(equalTo: hero.bottomAnchor),
            wreath.widthAnchor.constraint(equalToConstant: 118),
            wreath.heightAnchor.constraint(equalToConstant: 118),
            wreath.centerXAnchor.constraint(equalTo: hero.centerXAnchor),
            wreath.topAnchor.constraint(equalTo: hero.topAnchor),
            giftBox.widthAnchor.constraint(equalToConstant: 232),
            giftBox.heightAnchor.constraint(equalToConstant: 132),
            giftBox.centerXAnchor.constraint(equalTo: hero.centerXAnchor),
            giftBox.bottomAnchor.constraint(equalTo: hero.bottomAnchor, constant: -BearySpace.sm),
            collectionGarland.widthAnchor.constraint(equalTo: stack.widthAnchor),
            collectionGarland.heightAnchor.constraint(equalToConstant: 24),
            coinLabel.topAnchor.constraint(equalTo: coinPill.topAnchor, constant: BearySpace.sm),
            coinLabel.bottomAnchor.constraint(equalTo: coinPill.bottomAnchor, constant: -BearySpace.sm),
            coinLabel.leadingAnchor.constraint(equalTo: coinPill.leadingAnchor, constant: BearySpace.lg),
            coinLabel.trailingAnchor.constraint(equalTo: coinPill.trailingAnchor, constant: -BearySpace.lg),
            collection.widthAnchor.constraint(equalTo: stack.widthAnchor),
            actionButton.widthAnchor.constraint(equalTo: stack.widthAnchor),
            rules.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
    }

    private func makeCollectionItem(key: String) -> UIView {
        let emote = BearyEmoteView(key: key, animated: true)
        emote.translatesAutoresizingMaskIntoConstraints = false
        emote.isAccessibilityElement = false
        let name = label(NSLocalizedString("mood.\(key)", comment: ""),
                         font: BearyDynamicType.captionFont(), color: BearyColors.ink)
        let count = label("", font: BearyDynamicType.captionFont(), color: BearyColors.gray)
        count.tag = 1
        let item = UIStackView(arrangedSubviews: [emote, name, count])
        item.axis = .vertical
        item.alignment = .center
        item.spacing = BearySpace.xs
        emote.widthAnchor.constraint(equalToConstant: 64).isActive = true
        emote.heightAnchor.constraint(equalToConstant: 64).isActive = true
        item.isAccessibilityElement = true
        collectionViews.append(item)
        return item
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        coinPill.layer.cornerRadius = min(coinPill.bounds.height, coinPill.bounds.width) / 2
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        // 页面消失直接吸附终态：结果已落盘，不在已消失页面续播动画。
        snapOpening()
    }

    /// 开盒动画幂等收口：正常落位、页面消失、切后台都走这里，
    /// generation 防旧动画迟到 completion 二次收口。
    @objc private func snapOpening() {
        guard opening else { return }
        openingGeneration += 1
        opening = false
        flyView?.removeFromSuperview()
        flyView = nil
        pendingOpenMessage = nil
        giftBox.transform = .identity
        giftBox.setLidOpen(false)
        refresh()
    }

    @objc private func closeTapped() {
        dismiss(animated: BearyMotion.animated(true))
    }

    private var isPermanentPlus: Bool {
        (SessionManager.shared.currentUser?.plusUntil ?? 0)
            >= BearyPlusGate.permanentPlusUntilMs
    }

    private var claimExpired: Bool {
        guard let t = BearyChristmasActivityStore.todayBeijing() else { return false }
        return !BearyChristmasActivityLogic.isClaimDay(year: t.year, month: t.month, day: t.day)
    }

    @objc private func refresh() {
        // 开盒动画中不刷新：收集行/状态等表情落位后再一次更新，
        // 避免动画没播完结果先剧透（状态已先落盘，不怕中途退出）。
        guard !opening else { return }
        state = BearyChristmasActivityStore.load()
        let coinText = String(
            format: NSLocalizedString("christmas.coin_balance", comment: ""), state.coins)
        if grantedToday {
            coinLabel.text = NSLocalizedString("christmas.today_coin", comment: "")
                + " · " + coinText
        } else {
            coinLabel.text = coinText
        }
        for (index, key) in BearyChristmasActivityLogic.emoteKeys.enumerated() {
            guard index < collectionViews.count,
                  let item = collectionViews[index] as? UIStackView else { continue }
            let count = state.opened.filter { $0 == key }.count
            item.arrangedSubviews.first?.alpha = count > 0 ? 1 : 0.18
            if let emote = item.arrangedSubviews.first as? BearyEmoteView {
                if count > 0 { emote.play() } else { emote.stop() }
            }
            if let countLabel = item.viewWithTag(1) as? UILabel {
                countLabel.text = count > 0 ? "× \(count)" : "?"
            }
            item.accessibilityLabel = NSLocalizedString("mood.\(key)", comment: "")
                + " × \(count)"
        }
        let missing = BearyChristmasActivityLogic.emoteKeys.first {
            !state.opened.contains($0)
        }
        if state.keepsakeClaimed {
            statusLabel.text = NSLocalizedString("christmas.permanent", comment: "")
        } else if state.claimed {
            statusLabel.text = NSString.localizedStringWithFormat(
                NSLocalizedString("christmas.claimed", comment: "") as NSString,
                state.claimedDays) as String
        } else if state.isCollected {
            statusLabel.text = NSLocalizedString("christmas.all_collected", comment: "")
        } else if let missing {
            statusLabel.text = String(
                format: NSLocalizedString("christmas.missing", comment: ""),
                NSLocalizedString("mood.\(missing)", comment: ""))
        }
        updateAction()
    }

    private func updateAction() {
        actionButton.isEnabled = true
        actionButton.alpha = 1
        if state.claimed {
            actionButton.setTitle(state.keepsakeClaimed
                ? NSLocalizedString("christmas.all_collected", comment: "")
                : NSString.localizedStringWithFormat(
                    NSLocalizedString("christmas.claimed", comment: "") as NSString,
                    state.claimedDays) as String,
                for: .normal)
            actionButton.isEnabled = false
            actionButton.alpha = 0.45
            costLabel.text = nil
        } else if state.isCollected && claimExpired {
            actionButton.setTitle(NSLocalizedString("christmas.claim_expired", comment: ""), for: .normal)
            actionButton.isEnabled = false
            actionButton.alpha = 0.45
            costLabel.text = nil
        } else if state.isCollected && isPermanentPlus {
            // 永久 Plus 只留纪念：点按本地确认集齐即闭环撤入口，
            // 不发天数、不调领取接口。
            actionButton.setTitle(NSLocalizedString("christmas.all_collected", comment: ""), for: .normal)
            costLabel.text = NSLocalizedString("christmas.permanent", comment: "")
        } else if canOpenFifth {
            // 集齐后手里还有币：先开第 5 次拿满 8 天再领，
            // 否则第 5 次永远没入口（文案承诺落空）。
            actionButton.setTitle(NSLocalizedString("christmas.open", comment: ""), for: .normal)
            costLabel.text = NSLocalizedString("christmas.claim_settles", comment: "")
        } else if state.isCollected {
            let key = "christmas.claim"
            actionButton.setTitle(NSString.localizedStringWithFormat(
                NSLocalizedString(key, comment: "") as NSString,
                state.claimableDays) as String, for: .normal)
            costLabel.text = state.opened.count >= 5
                ? nil : NSLocalizedString("christmas.claim_settles", comment: "")
        } else if state.coins > 0 {
            actionButton.setTitle(NSLocalizedString("christmas.open", comment: ""), for: .normal)
            costLabel.text = NSLocalizedString("christmas.open_cost", comment: "")
        } else {
            actionButton.setTitle(NSLocalizedString("christmas.no_coin", comment: ""), for: .normal)
            actionButton.isEnabled = false
            actionButton.alpha = 0.45
            costLabel.text = NSLocalizedString("christmas.today_claimed", comment: "")
        }
        if claiming || opening {
            actionButton.isEnabled = false
            actionButton.alpha = 0.45
        }
    }

    private var canOpenFifth: Bool {
        state.isCollected && state.opened.count < 5 && state.coins > 0
            && !state.claimed && !isPermanentPlus && !claimExpired
    }

    @objc private func actionTapped() {
        if state.isCollected && isPermanentPlus && !state.claimed {
            state.keepsakeClaimed = true
            BearyChristmasActivityStore.save(state)
            refresh()
            return
        }
        if state.isCollected && !state.claimed && !canOpenFifth {
            claim()
            return
        }
        guard !opening,
              let key = BearyChristmasActivityLogic.openBox(state: &state) else { return }
        // 真相先落盘再播动画：动画中退出/杀进程，币与开盒结果都不丢。
        BearyChristmasActivityStore.save(state)
        grantedToday = false
        let message = String(
            format: NSLocalizedString("christmas.opened_got", comment: ""),
            NSLocalizedString("mood.\(key)", comment: ""))
        // 减动效直达终态，不播飞行动画。
        guard BearyMotion.animated(true) else {
            refresh()
            BearyToast.show(in: view, message: message)
            return
        }
        opening = true
        openingGeneration += 1
        let generation = openingGeneration
        pendingOpenMessage = message
        // 扣币即时诚实显示，收集格等表情落位再点亮。
        coinLabel.text = String(
            format: NSLocalizedString("christmas.coin_balance", comment: ""), state.coins)
        actionButton.isEnabled = false
        actionButton.alpha = 0.45
        playOpenAnimation(key: key, generation: generation) { [weak self] in
            guard let self, self.opening, generation == self.openingGeneration else { return }
            self.opening = false
            self.flyView = nil
            self.pendingOpenMessage = nil
            self.refresh()
            BearyToast.show(in: self.view, message: message)
        }
    }

    /// 开礼盒动画：盒身先压一下，盒盖弹开上翻，表情从盒口飞出
    /// 放大停一拍，再落进收集行对应格，盒盖合回。只动 transform
    /// 与 alpha；落点按收集格当前帧换算，滚动/大字号下都对位。
    private func playOpenAnimation(key: String, generation: Int,
                                   completion: @escaping () -> Void) {
        view.layoutIfNeeded()
        // 礼盒与收集行不在同屏时先滚到能同时看见，避免表情飞向屏外。
        if let scrollView {
            let giftRect = giftBox.convert(giftBox.bounds, to: scrollView)
            let visible = CGRect(x: 0, y: scrollView.contentOffset.y,
                                 width: scrollView.bounds.width,
                                 height: scrollView.bounds.height)
            if !visible.contains(giftRect) {
                scrollView.scrollRectToVisible(giftRect, animated: false)
                view.layoutIfNeeded()
            }
        }
        // 飞出物用静态帧图：新建 Lottie 会重播描线开场、未命中还换图。
        let fly: UIView
        if let image = BearyEmoteView.renderedStaticImage(
            for: key, dark: traitCollection.userInterfaceStyle == .dark,
            size: CGSize(width: 76, height: 76)) {
            let imageView = UIImageView(image: image)
            imageView.contentMode = .scaleAspectFit
            fly = imageView
        } else {
            fly = BearyEmoteView(key: key, animated: false)
        }
        fly.isAccessibilityElement = false
        fly.isUserInteractionEnabled = false
        let start = giftBox.convert(
            CGPoint(x: giftBox.bounds.midX, y: giftBox.bounds.minY + 30), to: view)
        fly.frame = CGRect(x: 0, y: 0, width: 76, height: 76)
        fly.center = start
        fly.alpha = 0
        fly.transform = CGAffineTransform(scaleX: 0.35, y: 0.35)
        view.addSubview(fly)
        flyView = fly
        BearyHaptics.medium()
        UIView.animate(withDuration: BearyMotion.micro, delay: 0,
                       options: [.curveEaseOut]) {
            self.giftBox.transform = CGAffineTransform(scaleX: 0.96, y: 0.94)
        } completion: { _ in
            guard self.opening, generation == self.openingGeneration else { return }
            UIView.animate(withDuration: BearyMotion.normal, delay: 0,
                           usingSpringWithDamping: 0.62, initialSpringVelocity: 0.9,
                           options: [.curveEaseOut]) {
                self.giftBox.transform = .identity
                self.giftBox.setLidOpen(true)
                fly.alpha = 1
                fly.center = CGPoint(x: start.x, y: start.y - 86)
                fly.transform = CGAffineTransform(scaleX: 1.12, y: 1.12)
            } completion: { _ in
                guard self.opening, generation == self.openingGeneration else { return }
                BearyHaptics.selection()
                let target = self.collectionTargetCenter(for: key) ?? start
                UIView.animate(withDuration: BearyMotion.screen, delay: BearyMotion.micro,
                               options: [.curveEaseInOut]) {
                    fly.center = target
                    fly.transform = CGAffineTransform(scaleX: 64.0 / 76.0, y: 64.0 / 76.0)
                } completion: { _ in
                    guard self.opening, generation == self.openingGeneration else { return }
                    fly.removeFromSuperview()
                    UIView.animate(withDuration: BearyMotion.normal, delay: 0,
                                   usingSpringWithDamping: 0.8, initialSpringVelocity: 0.4,
                                   options: [.curveEaseOut]) {
                        self.giftBox.setLidOpen(false)
                    } completion: { _ in completion() }
                }
            }
        }
    }

    private func collectionTargetCenter(for key: String) -> CGPoint? {
        guard let index = BearyChristmasActivityLogic.emoteKeys.firstIndex(of: key),
              index < collectionViews.count,
              let item = collectionViews[index] as? UIStackView,
              let emote = item.arrangedSubviews.first else { return nil }
        return emote.convert(
            CGPoint(x: emote.bounds.midX, y: emote.bounds.midY), to: view)
    }

    private func claim() {
        guard SessionManager.shared.currentUser != nil else {
            // Preserve the collection and existing claim authorization. Never open a login gate.
            onRequireLogin?()
            return
        }
        guard !claiming else { return }
        claiming = true
        updateAction()
        BearyAPI.shared.claimChristmas2026(boxesOpened: state.opened.count) { [weak self] resp in // local-first: allow 集齐后用户点领取才联网发Plus天数，游客参加活动零外联
            DispatchQueue.main.async {
                guard let self else { return }
                self.claiming = false
                if let resp, resp.ok == true, let days = resp.days, days > 0 {
                    self.state.claimedDays = days
                    BearyChristmasActivityStore.save(self.state)
                    SessionManager.shared.refreshMe()
                } else if let resp, resp.status == "already_claimed",
                          let days = resp.days, days > 0 {
                    self.state.claimedDays = days
                    BearyChristmasActivityStore.save(self.state)
                    SessionManager.shared.refreshMe()
                } else {
                    BearyToast.show(in: self.view, message:
                        NSLocalizedString("christmas.claim_failed", comment: ""))
                }
                self.refresh()
            }
        }
    }
}

/// 圣诞活动专用色（v5 预览）：只在本页用，不进全局 token。
enum BearyChristmasPalette {
    static let red = UIColor(red: 0.82, green: 0.13, blue: 0.16, alpha: 1)
    static let orange = UIColor(red: 0.95, green: 0.47, blue: 0.05, alpha: 1)
    static let gold = UIColor(red: 0.85, green: 0.62, blue: 0.10, alpha: 1)
    static let green = UIColor(red: 0.13, green: 0.48, blue: 0.28, alpha: 1)
    static let cream = UIColor(red: 1.0, green: 0.97, blue: 0.91, alpha: 1)
    static let snow = UIColor(red: 0.86, green: 0.92, blue: 0.98, alpha: 1)
    static let bulbColors: [UIColor] = [red, gold, green, orange]
}

/// v5 礼盒：橙盖、奶油盒身、红丝带。盖与身的丝带同宽同中轴
/// （都钉 centerX），绳子与盒子永远对齐；盒盖是独立子视图，
/// 开盒时整盖上翻弹开，合回走同一 transform。
final class BearyChristmasGiftBoxView: UIView {
    private let lid = UIView()
    private let body = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        body.backgroundColor = BearyChristmasPalette.cream
        body.layer.cornerRadius = BearyCorners.small
        body.layer.borderWidth = 2
        body.layer.borderColor = BearyColors.ink.cgColor
        body.clipsToBounds = true
        body.translatesAutoresizingMaskIntoConstraints = false
        addSubview(body)
        let bodyRibbon = UIView()
        bodyRibbon.backgroundColor = BearyChristmasPalette.red
        bodyRibbon.translatesAutoresizingMaskIntoConstraints = false
        body.addSubview(bodyRibbon)
        lid.backgroundColor = BearyChristmasPalette.orange
        lid.layer.cornerRadius = BearyCorners.small
        lid.layer.borderWidth = 2
        lid.layer.borderColor = BearyColors.ink.cgColor
        lid.clipsToBounds = true
        lid.translatesAutoresizingMaskIntoConstraints = false
        addSubview(lid)
        let lidRibbon = UIView()
        lidRibbon.backgroundColor = BearyChristmasPalette.red
        lidRibbon.translatesAutoresizingMaskIntoConstraints = false
        lid.addSubview(lidRibbon)
        let knot = UIView()
        knot.backgroundColor = BearyChristmasPalette.gold
        knot.layer.cornerRadius = 22 / 2 // beary-lint: allow（22 圆半高，999 会裁空）
        knot.layer.borderWidth = 1.5
        knot.layer.borderColor = BearyColors.ink.cgColor
        knot.translatesAutoresizingMaskIntoConstraints = false
        lid.addSubview(knot)
        NSLayoutConstraint.activate([
            body.leadingAnchor.constraint(equalTo: leadingAnchor, constant: BearySpace.lg),
            body.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -BearySpace.lg),
            body.topAnchor.constraint(equalTo: topAnchor, constant: 40),
            body.bottomAnchor.constraint(equalTo: bottomAnchor),
            bodyRibbon.centerXAnchor.constraint(equalTo: body.centerXAnchor),
            bodyRibbon.widthAnchor.constraint(equalToConstant: 34),
            bodyRibbon.topAnchor.constraint(equalTo: body.topAnchor),
            bodyRibbon.bottomAnchor.constraint(equalTo: body.bottomAnchor),
            lid.leadingAnchor.constraint(equalTo: leadingAnchor),
            lid.trailingAnchor.constraint(equalTo: trailingAnchor),
            lid.topAnchor.constraint(equalTo: topAnchor),
            lid.heightAnchor.constraint(equalToConstant: 44),
            lidRibbon.centerXAnchor.constraint(equalTo: lid.centerXAnchor),
            lidRibbon.widthAnchor.constraint(equalToConstant: 34),
            lidRibbon.topAnchor.constraint(equalTo: lid.topAnchor),
            lidRibbon.bottomAnchor.constraint(equalTo: lid.bottomAnchor),
            knot.centerXAnchor.constraint(equalTo: lid.centerXAnchor),
            knot.centerYAnchor.constraint(equalTo: lid.bottomAnchor),
            knot.widthAnchor.constraint(equalToConstant: 22),
            knot.heightAnchor.constraint(equalToConstant: 22),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 盒盖开合只动 transform（上移+微转），调用方负责动画事务。
    func setLidOpen(_ open: Bool) {
        lid.transform = open
            ? CGAffineTransform(translationX: -18, y: -52)
                .rotated(by: -0.20)
            : .identity
    }
}

/// v5 氛围层：彩灯串（garland）与主视觉底（hero：暖光晕、雪花、
/// 金星、雪地松树、雪地）。纯绘制、不拦截触摸、不进无障碍树；
/// 位置用固定种子伪随机，深浅色都只用节日色+透明度。
final class BearyChristmasDecorView: UIView {
    enum Kind { case garland, hero }
    private let kind: Kind

    init(kind: Kind) {
        self.kind = kind
        super.init(frame: .zero)
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        switch kind {
        case .garland: drawGarland(in: rect, ctx: ctx)
        case .hero: drawHero(in: rect, ctx: ctx)
        }
    }

    private func drawGarland(in rect: CGRect, ctx: CGContext) {
        let wire = UIBezierPath()
        wire.move(to: CGPoint(x: rect.minX, y: rect.minY + 4))
        wire.addQuadCurve(
            to: CGPoint(x: rect.maxX, y: rect.minY + 4),
            controlPoint: CGPoint(x: rect.midX, y: rect.minY + rect.height * 0.9))
        BearyColors.gray.withAlphaComponent(0.55).setStroke()
        wire.lineWidth = 1.2
        wire.stroke()
        let count = 13
        for i in 0..<count {
            let t = CGFloat(i) / CGFloat(count - 1)
            let x = rect.minX + rect.width * t
            // 二次贝塞尔同式取 y，灯泡钉在电线上。
            let y = (1 - t) * (1 - t) * (rect.minY + 4)
                + 2 * (1 - t) * t * (rect.minY + rect.height * 0.9)
                + t * t * (rect.minY + 4)
            let color = BearyChristmasPalette.bulbColors[i % 4]
            color.withAlphaComponent(0.30).setFill()
            ctx.fillEllipse(in: CGRect(x: x - 7, y: y + 1, width: 14, height: 14))
            color.setFill()
            ctx.fillEllipse(in: CGRect(x: x - 3.5, y: y + 4.5, width: 7, height: 7))
        }
    }

    private func drawHero(in rect: CGRect, ctx: CGContext) {
        // 暖光晕
        let center = CGPoint(x: rect.midX, y: rect.midY + 6)
        let colors = [
            BearyChristmasPalette.orange.withAlphaComponent(0.20).cgColor,
            BearyChristmasPalette.orange.withAlphaComponent(0).cgColor,
        ] as CFArray
        if let gradient = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
            ctx.drawRadialGradient(
                gradient, startCenter: center, startRadius: 0,
                endCenter: center, endRadius: rect.width * 0.52, options: [])
        }
        // 雪点与彩点（固定种子，帧间不跳）
        for i in 0..<42 {
            let fx = fract(sin(Double(i) * 12.9898) * 43758.5453)
            let fy = fract(sin(Double(i) * 78.233) * 12543.123)
            let x = rect.minX + rect.width * CGFloat(fx)
            let y = rect.minY + rect.height * CGFloat(fy) * 0.92
            let r: CGFloat = i % 5 == 0 ? 2.6 : 1.6
            let color = i % 7 == 0
                ? BearyChristmasPalette.bulbColors[i % 4].withAlphaComponent(0.75)
                : BearyChristmasPalette.snow.withAlphaComponent(0.9)
            color.setFill()
            ctx.fillEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
        }
        // 金星与雪花
        for (fx, fy) in [(0.16, 0.30), (0.84, 0.26), (0.24, 0.62), (0.78, 0.58)] {
            drawStar(at: CGPoint(x: rect.minX + rect.width * fx,
                                 y: rect.minY + rect.height * fy), radius: 7)
        }
        for (fx, fy) in [(0.08, 0.48), (0.92, 0.44), (0.12, 0.78), (0.88, 0.76)] {
            drawSnowflake(at: CGPoint(x: rect.minX + rect.width * fx,
                                      y: rect.minY + rect.height * fy), radius: 8)
        }
        // 雪地松树（礼盒两侧）
        drawTree(base: CGPoint(x: rect.minX + 34, y: rect.maxY - 14), height: 92)
        drawTree(base: CGPoint(x: rect.maxX - 34, y: rect.maxY - 14), height: 92)
        // 雪地波浪
        let ground = UIBezierPath()
        ground.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        ground.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - 16))
        ground.addQuadCurve(
            to: CGPoint(x: rect.midX, y: rect.maxY - 22),
            controlPoint: CGPoint(x: rect.minX + rect.width * 0.25, y: rect.maxY - 34))
        ground.addQuadCurve(
            to: CGPoint(x: rect.maxX, y: rect.maxY - 16),
            controlPoint: CGPoint(x: rect.minX + rect.width * 0.75, y: rect.maxY - 34))
        ground.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        ground.close()
        BearyChristmasPalette.snow.withAlphaComponent(0.85).setFill()
        ground.fill()
    }

    private func fract(_ v: Double) -> Double { v - floor(v) }

    private func drawStar(at center: CGPoint, radius: CGFloat) {
        let path = UIBezierPath()
        for i in 0..<8 {
            let angle = CGFloat(i) * .pi / 4
            let r = i % 2 == 0 ? radius : radius * 0.32
            let point = CGPoint(x: center.x + cos(angle) * r,
                                y: center.y + sin(angle) * r)
            if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        path.close()
        BearyChristmasPalette.gold.setFill()
        path.fill()
    }

    private func drawSnowflake(at center: CGPoint, radius: CGFloat) {
        let path = UIBezierPath()
        for i in 0..<6 {
            let angle = CGFloat(i) * .pi / 3
            path.move(to: center)
            path.addLine(to: CGPoint(x: center.x + cos(angle) * radius,
                                     y: center.y + sin(angle) * radius))
        }
        BearyChristmasPalette.snow.setStroke()
        path.lineWidth = 1.6
        path.lineCapStyle = .round
        path.stroke()
    }

    private func drawTree(base: CGPoint, height: CGFloat) {
        let tiers: [(CGFloat, CGFloat)] = [(0.52, 0), (0.40, 0.34), (0.27, 0.64)]
        for (halfWidthRatio, liftRatio) in tiers {
            let half = height * halfWidthRatio * 0.5
            let bottomY = base.y - height * liftRatio
            let topY = bottomY - height * 0.46
            let path = UIBezierPath()
            path.move(to: CGPoint(x: base.x, y: topY))
            path.addLine(to: CGPoint(x: base.x + half, y: bottomY))
            path.addLine(to: CGPoint(x: base.x - half, y: bottomY))
            path.close()
            BearyChristmasPalette.green.setFill()
            path.fill()
        }
        BearyChristmasPalette.red.setFill()
        for (dx, dy) in [(-8.0, -18.0), (7.0, -34.0), (-4.0, -52.0), (3.0, -70.0)] {
            let p = CGPoint(x: base.x + dx, y: base.y + dy)
            UIBezierPath(ovalIn: CGRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6)).fill()
        }
        drawStar(at: CGPoint(x: base.x, y: base.y - height - 2), radius: 6)
    }
}
