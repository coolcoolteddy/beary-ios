import UIKit

// ===== 节日飘落（2026-12-15 Li 定版，同日减量）=====
// 节日当天首次进时间线飘一次：现有节日 Lottie 表情从顶栏底部像下雪
// 一样慢慢飘落（表情自身动画停掉、只停安静完成帧；8 枚、峰值透明度
// 0.85，不盖正文），顶栏下整幅宽度洒下节日主题色光（由强变弱、
// 长约屏高一半、极轻呼吸），光里有少量微尘粒子慢沉，约 7 秒后全部
// 移除。点按穿透，滑动或点一下整体淡出。Reduce Motion 下整套不挂载
// （飘落、光、微尘全关，不做静态散布）；播放中打开 Reduce Motion、
// 旋转改尺寸或切深浅色时直接收尾，不留过期轨迹。设置个性化组有
// 开关（默认开）；开发者模式可指定某个节日反复看
// （见 BearyFestivalFallDevOverride）。
// 现有节日壁纸代码（BearyFestivalWallpaperView）只有壁纸渲染、没有
// 节日日期判定，故日期判定在本文件新写：公历节日按月日，春节/元宵/
// 七夕/中秋走系统农历（Calendar chinese，闰月不算），复活节走
// Computus 算法，亡灵节 11/1–11/2 且只用花烛类表情、不用骷髅。

/// 十六组节日，rawValue 与表情选择器节日组 id 一致（名称文案复用
/// emote_picker.festival.<id>，不另加 key）。
enum BearyFestival: String, CaseIterable {
    case newyear
    case eve
    case spring
    case lantern
    case easter
    case children
    case qixi
    case midautumn
    case halloween
    case dayofthedead
    case christmas
    case qingming
    case dongzhi
    case valentine
    case duanwu
    case chongyang

    /// 节日名文案 key（复用选择器现成 key）。
    var titleKey: String { "emote_picker.festival.\(rawValue)" }

    /// 每组 8 个代表表情 key（辨识度优先；亡灵节只挑花烛类）。
    var representativeKeys: [String] {
        switch self {
        case .newyear:
            return ["clockstrikesmidnight", "partypopper", "newyearclink", "sparklerstar",
                    "countdownskyburst", "balloonpair", "firstnewyearsunrise", "starwishjar"]
        case .eve:
            return ["evecouplet", "evepapercut", "evehomecoming", "everedlantern",
                    "evedumplingblessing", "evereunionseat", "evefirecrackers", "evelitwindow"]
        case .spring:
            return ["lantern", "redenvelope", "firecracker", "liondance",
                    "ingot", "mandarinoranges", "chineseknot", "newyearfirework"]
        case .lantern:
            return ["revolvinglantern", "yuanxiaoinspoon", "rabbitpaperlantern", "goldfishlantern",
                    "lotuslampopens", "lanternsonwire", "rollyuanxiao", "floatinglanternreflection"]
        case .easter:
            return ["chickhatching", "eggdyedip", "easterbasket", "rabbitbehindfence",
                    "carrottug", "paintedeasteregg", "daffodilopens", "littlespringlamb"]
        case .children:
            return ["paperplanebanks", "blowandpopbubbles", "fourbladepinwheel", "kitepullsline",
                    "balloondog", "playgroundswing", "toytrainrolls", "windupduck"]
        case .qixi:
            return ["magpiesbuildbridge", "milkywaytwoshores", "threadtheneedle", "weavingshuttle",
                    "qiaoguoonplate", "weaverhairpin", "cowherdstrawhat", "qixistarmap"]
        case .midautumn:
            return ["moonbehindcloud", "splitmooncake", "jaderabbitpestle", "osmanthusinbreeze",
                    "rabbithugsmoon", "bridgeundermoon", "mooncakedrawer", "moonindiary"]
        case .halloween:
            return ["pumpkin", "ghost", "bat", "witchhat",
                    "candy", "spider", "hauntedcandle", "blackcat"]
        case .dayofthedead:
            return ["marigoldbloom", "pathofpetals", "marigoldarch", "ofrendacandles",
                    "papelpicadogarland", "basketofmarigolds", "marigoldflowercrown", "flowersonofrenda"]
        case .christmas:
            return ["christmastree", "snowglobe", "surprisegift", "jinglereindeer",
                    "snowflakecrystal", "twinchristmasbells", "candycanes", "christmasstocking"]
        case .qingming:
            return ["qingmingrainumbrella", "qingmingwillowbreeze", "qingmingstonebridge", "qingmingwhitechrysanthemum", "qingmingqingtuan", "qingmingspringtea", "qingmingkite", "qingmingreturningboat"]
        case .dongzhi:
            return ["dongzhidumplingsvinegar", "dongzhisweetpotatoballs", "dongzhininenineplum", "dongzhifamilyhotpot", "dongzhiredbeanrice", "dongzhisnowpine", "dongzhiflyingscarf", "dongzhiwontons"]
        case .valentine:
            return ["valentineheartarrow", "valentinesinglerose", "valentinelipstickkiss", "valentinechocolatedippedstrawberry", "valentinedessertsfortwo", "valentinecandlelitdinner", "valentineheartballoon", "valentineflyingmessage"]
        case .duanwu:
            return ["duanwuwrapzongzi", "duanwueggyolkzongzi", "duanwudragonboat", "duanwudrumming", "duanwudoorartemisia", "duanwusachet", "duanwucolorfulcord", "duanwupomegranateflower"]
        case .chongyang:
            return ["chongyangmountainview", "chongyangsteppingstones", "chongyangpottedchrysanthemum", "chongyangchrysanthemumwine", "chongyangcornel", "chongyangchongyangcake", "chongyangsouthboundgeese", "chongyanglongevitynoodles"]
        }
    }

    /// 主题光三层：主色全幅、左侧辅色、右侧辅色（RGB 0–255 与 alpha
    /// 上限 0–255；圣诞为定版值，其余节日同结构同上限）。
    var lightColors: [(red: Double, green: Double, blue: Double, alpha: Double)] {
        switch self {
        case .newyear:
            return [(255, 205, 110, 150), (230, 80, 90, 40), (90, 140, 255, 34)]
        case .eve, .spring:
            return [(245, 120, 70, 150), (220, 50, 50, 40), (255, 190, 80, 34)]
        case .lantern, .duanwu:
            return [(255, 170, 80, 150), (230, 70, 60, 40), (255, 210, 110, 34)]
        case .easter, .qingming:
            return [(255, 180, 200, 150), (140, 230, 180, 40), (150, 200, 255, 34)]
        case .children:
            return [(130, 200, 255, 150), (255, 160, 190, 40), (255, 220, 110, 34)]
        case .qixi, .valentine:
            return [(255, 160, 200, 150), (110, 150, 255, 40), (180, 140, 255, 34)]
        case .midautumn, .chongyang:
            return [(255, 214, 140, 150), (240, 170, 80, 40), (170, 200, 240, 34)]
        case .halloween:
            return [(255, 140, 50, 150), (150, 90, 220, 40), (110, 220, 140, 34)]
        case .dayofthedead:
            return [(255, 170, 60, 150), (230, 90, 160, 40), (80, 200, 190, 34)]
        case .christmas, .dongzhi:
            return [(255, 196, 107, 150), (229, 72, 77, 40), (46, 139, 87, 34)]
        }
    }

    /// 某天是哪个节日（本地时区口径）；同一天撞两个节日时农历优先。
    private static func legacyFestival(on date: Date, calendar: Calendar) -> BearyFestival? {
        // 农历节日：春节正月初一、元宵正月十五、七夕七月初七、中秋八月十五。
        // 闰月同月同日不算（isLeapMonth 时跳过）。
        // 农历日历默认 GMT 时区，必须钉到本地时区，否则东八区节日
        // 当天凌晨会误判成前一天（Muse/DeepSeek 三方审查指出）。
        var chinese = Calendar(identifier: .chinese)
        chinese.timeZone = calendar.timeZone
        let lunar = chinese.dateComponents([.month, .day, .isLeapMonth], from: date)
        switch BearyBeijingDay.lunarNewYearHoliday(on: date, timeZone: calendar.timeZone, lunarComponents: lunar) {
        case .eve: return .eve
        case .firstDay: return .spring
        case nil: break
        }
        if lunar.isLeapMonth != true, let month = lunar.month, let day = lunar.day {
            switch (month, day) {
            case (1, 15): return .lantern
            case (7, 7): return .qixi
            case (8, 15): return .midautumn
            default: break
            }
        }
        // 公历节日强制 Gregorian（系统日历可能非公历），时区同本地。
        var gregorianCalendar = Calendar(identifier: .gregorian)
        gregorianCalendar.timeZone = calendar.timeZone
        let gregorian = gregorianCalendar.dateComponents([.year, .month, .day], from: date)
        guard let year = gregorian.year, let month = gregorian.month, let day = gregorian.day else {
            return nil
        }
        switch (month, day) {
        case (1, 1): return .newyear
        case (6, 1): return .children
        case (10, 31): return .halloween
        case (11, 1), (11, 2): return .dayofthedead
        // 圣诞装扮整月（2026-12-17 Li 定）：12 月 1–25 日都算圣诞期间，
        // 图标戴帽／顶栏帽／积雪／节日表情栏／飘落同源走这张表。
        case (12, 1...25): return .christmas
        default: break
        }
        let easter = easterSunday(year: year)
        if easter.month == month, easter.day == day { return .easter }
        return nil
    }

    private static func additionalFestivals(on date: Date, calendar: Calendar) -> [BearyFestival] {
        BearyBeijingDay.additionalFestivalHolidays(on: date, timeZone: calendar.timeZone).map { festival in
            switch festival {
            case .qingming: return .qingming
            case .dongzhi: return .dongzhi
            case .valentine: return .valentine
            case .duanwu: return .duanwu
            case .chongyang: return .chongyang
            }
        }
    }

    // Preserve the prior winner on every overlapping date. The picker is additive.
    static func festival(on date: Date, calendar: Calendar = .current) -> BearyFestival? {
        legacyFestival(on: date, calendar: calendar) ?? additionalFestivals(on: date, calendar: calendar).first
    }

    static func eligiblePickerFestivals(on date: Date, calendar: Calendar = .current) -> [BearyFestival] {
        let existing = legacyFestival(on: date, calendar: calendar)
        return (existing.map { [$0] } ?? []) + additionalFestivals(on: date, calendar: calendar)
    }

    /// 复活节（西方教会口径，Anonymous Gregorian Computus）。
    static func easterSunday(year: Int) -> (month: Int, day: Int) {
        let a = year % 19
        let b = year / 100
        let c = year % 100
        let d = b / 4
        let e = b % 4
        let f = (b + 8) / 25
        let g = (b - f + 1) / 3
        let h = (19 * a + b - d - g + 15) % 30
        let i = c / 4
        let k = c % 4
        let l = (32 + 2 * e + 2 * i - h - k) % 7
        let m = (a + 11 * h + 22 * l) / 451
        let month = (h + l - 7 * m + 114) / 31
        let day = ((h + l - 7 * m + 114) % 31) + 1
        return (month, day)
    }
}

extension BearyFestival {
    /// 当前节日期间是哪个节日（小熊回应弹窗底部节日栏用，2026-12-15
    /// Li 定）：真实节日期间按节日表判定；开发者「节日期间」开关打开时
    /// 视为节日期间——优先用节日飘落开发者开关选中的节日，没选时取
    /// 最近的下一个节日，方便 Li 随时测。
    static func currentPeriodFestivals(now: Date = Date()) -> [BearyFestival] {
        if BearyFestivalPeriodDevOverride.isOn {
            if let selected = BearyFestivalFallDevOverride.selected { return [selected] }
            return nextUpcoming(from: now).map { [$0] } ?? []
        }
        return eligiblePickerFestivals(on: now)
    }

    /// 最近的下一个节日（今天起往后逐日查节日表，最多查 400 天）。
    static func nextUpcoming(from date: Date) -> BearyFestival? {
        let calendar = Calendar.current
        for offset in 0...400 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: date) else { continue }
            if let festival = festival(on: day) { return festival }
        }
        return nil
    }
}

/// 开发者模式「节日期间」开关（2026-12-15 Li 定）：打开即视为节日期间，
/// 回应弹窗底部出现节日栏供测试；本机存、不同步，默认关，
/// 开发者模式关着时不生效（与节日飘落覆盖同口径）。
enum BearyFestivalPeriodDevOverride {
    private static let key = "beary_dev_festival_period"

    static var isOn: Bool {
        BearyDeveloperMode.shared.isEnabled && UserDefaults.standard.bool(forKey: key)
    }

    /// 开关行初值用：不看开发者模式总开关，只看存档。
    static var storedIsOn: Bool {
        UserDefaults.standard.bool(forKey: key)
    }

    static func setOn(_ isOn: Bool) {
        UserDefaults.standard.set(isOn, forKey: key)
    }
}

/// 设置开关与当日已飘记录（本机存，不同步）。
enum BearyFestivalFallSettings {
    private static let enabledKey = "beary_festival_fall_enabled"
    private static let lastShownKey = "beary_festival_fall_last_shown"

    /// 默认开；写过档按档走。
    static var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: enabledKey, defaultValue: true)
    }

    static func setEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: enabledKey)
    }

    /// 当天这个节日飘过没有（一天一次；圣诞期间 12 月 1–25 日各算一天）。
    static func hasShown(festival: BearyFestival, on date: Date) -> Bool {
        UserDefaults.standard.string(forKey: lastShownKey) == shownStamp(festival: festival, on: date)
    }

    static func markShown(festival: BearyFestival, on date: Date) {
        UserDefaults.standard.set(shownStamp(festival: festival, on: date), forKey: lastShownKey)
    }

    private static func shownStamp(festival: BearyFestival, on date: Date) -> String {
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return "\(parts.year ?? 0)-\(parts.month ?? 0)-\(parts.day ?? 0)-\(festival.rawValue)"
    }
}

/// 开发者模式指定节日（互斥单选，本机存、不上云；开发者模式关着时
/// 不生效，退出开发者模式后重进恢复选择，与 Plus 覆盖同口径）。
enum BearyFestivalFallDevOverride {
    private static let key = "beary_dev_festival_fall"

    /// 当前指定节日；未指定或开发者模式未开时为 nil。
    static var selected: BearyFestival? {
        guard BearyDeveloperMode.shared.isEnabled,
              let raw = UserDefaults.standard.string(forKey: key) else { return nil }
        return BearyFestival(rawValue: raw)
    }

    /// 选中某节日（互斥：新选覆盖旧选）；传 nil 清除、恢复正常逻辑。
    static func setSelected(_ festival: BearyFestival?) {
        if let festival = festival {
            UserDefaults.standard.set(festival.rawValue, forKey: key)
        } else {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    /// 开关行初值用：不看开发者模式总开关，只看存档选择。
    static var storedSelection: BearyFestival? {
        guard let raw = UserDefaults.standard.string(forKey: key) else { return nil }
        return BearyFestival(rawValue: raw)
    }
}

/// 节日飘落覆盖层：光 + 8 枚表情，整体点按穿透。
/// 动画只走 transform/opacity（CAKeyframeAnimation），不占主线程重活；
/// 光是一张预渲染渐变图（解析式平滑，等效大半径模糊）。
final class BearyFestivalFallOverlayView: UIView {

    /// 总时长与单枚飘落时长（定版：总约 7 秒，单枚约 5.6 秒）。
    static let totalDuration: TimeInterval = 7.0
    private static let fallDuration: TimeInterval = 5.6
    private static let lightFadeIn: TimeInterval = 0.6
    private static let lightHoldUntil: TimeInterval = 5.0

    private let festival: BearyFestival
    private let topBarBottom: CGFloat
    private let lightView = UIImageView()
    private var particleLayers: [CALayer] = []
    private var cleanupWorkItem: DispatchWorkItem?
    private var pieceViews: [BearyEmoteView] = []
    private var didStart = false
    private var isDismissing = false
    private var isFinished = false
    /// 开飘时的尺寸与深浅色：轨迹、光图、微尘都按它们算，
    /// 任一变化即收尾。
    private var startedSize: CGSize?
    private var startedDark: Bool?
    private var isFinishScheduled = false

    /// 飘完或被淡出移除时回调（宿主清掉持有引用）。
    var onFinished: (() -> Void)?

    init(festival: BearyFestival, topBarBottom: CGFloat) {
        self.festival = festival
        self.topBarBottom = topBarBottom
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        lightView.contentMode = .scaleToFill
        lightView.alpha = 0
        addSubview(lightView)
        // 播放中打开 Reduce Motion 立即收尾，不等 7 秒走完。
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(reduceMotionStatusChanged),
            name: UIAccessibility.reduceMotionStatusDidChangeNotification,
            object: nil
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(
            self,
            name: UIAccessibility.reduceMotionStatusDidChangeNotification,
            object: nil
        )
    }

    @objc private func reduceMotionStatusChanged() {
        guard UIAccessibility.isReduceMotionEnabled else { return }
        scheduleFinish()
    }

    /// 异步收尾（去重）：避开布局/通知回调中途摘视图。
    private func scheduleFinish() {
        guard !isFinishScheduled, !isFinished else { return }
        isFinishScheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.finish()
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let lightHeight = bounds.height * 0.48
        lightView.frame = CGRect(x: 0, y: topBarBottom, width: bounds.width, height: lightHeight)
        guard bounds.width > 0, bounds.height > 0 else { return }
        if didStart {
            // 旋转/分屏改尺寸后轨迹与光图都过期：直接收尾，
            // 不按旧尺寸继续飘（异步移除，避开布局中途摘视图）。
            if let startedSize,
               abs(startedSize.width - bounds.width) > 0.5
                || abs(startedSize.height - bounds.height) > 0.5 {
                scheduleFinish()
            }
            return
        }
        // 已被 dismiss/finish 的覆盖层不再开飘，防收尾后复活。
        guard !isDismissing, !isFinished else { return }
        start()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        // 切深浅色后光图与微尘颜色过期：直接收尾，不留旧色。
        guard didStart, let startedDark,
              traitCollection.userInterfaceStyle != .unspecified,
              (traitCollection.userInterfaceStyle == .dark) != startedDark
        else { return }
        scheduleFinish()
    }

    /// 一枚的轨迹参数（8 枚横向铺开、正好用满 8 个代表表情，
    /// 尺寸 34–44pt，延迟错开）。
    private struct Piece {
        let xFraction: CGFloat
        let delay: TimeInterval
        let size: CGFloat
        let sway: CGFloat
        let rotationDegrees: CGFloat
        let drift: CGFloat
        let phase: Double
    }

    private static let pieces: [Piece] = [
        Piece(xFraction: 0.16, delay: 0.00, size: 44, sway: 10, rotationDegrees: 4, drift: 12, phase: 0.0),
        Piece(xFraction: 0.40, delay: 0.14, size: 40, sway: 13, rotationDegrees: 5, drift: -8, phase: 1.4),
        Piece(xFraction: 0.64, delay: 0.06, size: 36, sway: 15, rotationDegrees: 5, drift: 7, phase: 2.2),
        Piece(xFraction: 0.85, delay: 0.25, size: 42, sway: 11, rotationDegrees: 4, drift: -11, phase: 0.8),
        Piece(xFraction: 0.28, delay: 0.55, size: 41, sway: 12, rotationDegrees: 4, drift: 10, phase: 2.9),
        Piece(xFraction: 0.56, delay: 0.75, size: 38, sway: 13, rotationDegrees: 5, drift: -7, phase: 1.9),
        Piece(xFraction: 0.78, delay: 0.95, size: 34, sway: 12, rotationDegrees: 5, drift: 8, phase: 3.5),
        Piece(xFraction: 0.13, delay: 1.15, size: 35, sway: 11, rotationDegrees: 4, drift: 11, phase: 1.1),
    ]

    private func start() {
        guard !didStart, !isDismissing, !isFinished else { return }
        didStart = true
        startedSize = bounds.size
        startedDark = traitCollection.userInterfaceStyle == .dark
        // Reduce Motion 整套不播：判定层已拦，这里兜住挂载后
        // 才打开的极小窗口（异步收尾，避开布局中途摘视图）。
        guard !UIAccessibility.isReduceMotionEnabled else {
            scheduleFinish()
            return
        }
        lightView.image = Self.makeLightImage(
            size: lightView.bounds.size,
            colors: festival.lightColors,
            dark: traitCollection.userInterfaceStyle == .dark
        )
        animateLight()
        // 微尘在光之上、表情之下：先加粒子层，再加表情。
        addDustParticles(dark: traitCollection.userInterfaceStyle == .dark)
        let keys = festival.representativeKeys
        for (index, piece) in Self.pieces.enumerated() {
            // 表情自身动画停掉：animated:false 停在完成帧（安静姿势），
            // 只随飘落轨迹动（2026-12-15 Li 定，自身动画太闹）。
            let emote = BearyEmoteView(key: keys[index % keys.count], animated: false)
            emote.isUserInteractionEnabled = false
            emote.isAccessibilityElement = false
            emote.frame = CGRect(x: 0, y: 0, width: piece.size, height: piece.size)
            emote.alpha = 0
            addSubview(emote)
            pieceViews.append(emote)
            animateFall(emote, piece: piece)
        }
        let work = DispatchWorkItem { [weak self] in
            self?.finish()
        }
        cleanupWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.totalDuration, execute: work)
    }

    /// 光：淡入 0.6s、保持到 5.0s、淡出 2.0s（只动 opacity）；
    /// 保持期内极轻呼吸：opacity 在 0.96–1.00 间正弦起伏、周期 4.2s
    /// （Gemini/DeepSeek 共识；不做光纹流动、不摆边缘、不动画 blur）。
    private func animateLight() {
        let samples = 40
        var values: [NSNumber] = []
        var keyTimes: [NSNumber] = []
        for i in 0...samples {
            let t = Self.totalDuration * Double(i) / Double(samples)
            var envelope: Double
            if t < Self.lightFadeIn {
                envelope = t / Self.lightFadeIn
            } else if t > Self.lightHoldUntil {
                envelope = max(0, (Self.totalDuration - t) / (Self.totalDuration - Self.lightHoldUntil))
            } else {
                envelope = 1
            }
            if envelope > 0 {
                let breath = 0.98 + 0.02 * sin((t - Self.lightFadeIn) / 4.2 * 2 * Double.pi)
                envelope *= min(1, breath)
            }
            values.append(NSNumber(value: envelope))
            keyTimes.append(NSNumber(value: Double(i) / Double(samples)))
        }
        let animation = CAKeyframeAnimation(keyPath: "opacity")
        animation.values = values
        animation.keyTimes = keyTimes
        animation.duration = Self.totalDuration
        animation.fillMode = .both
        animation.isRemovedOnCompletion = false
        lightView.layer.add(animation, forKey: "festivalFallLight")
    }

    /// 微尘粒子（Gemini/DeepSeek 共识，2026-12-15）：深色约 20 枚、
    /// 浅色约 12 枚柔边圆点（1–3pt 芯），很淡，集中在光强上半段，
    /// 下沉慢于表情，约四成微微闪烁。少量 CALayer 手工动画 +
    /// 预渲染柔边 sprite，不用 CAEmitterLayer；5 秒后不再生新粒子
    /// （出生窗口 0.2–2.6s 天然满足），随光淡出、7 秒全移除。
    private func addDustParticles(dark: Bool) {
        let count = dark ? 20 : 12
        let lightHeight = bounds.height * 0.48
        let sprite = Self.makeDustSprite(color: dustColor(dark: dark))
        var rng = DustRNG(seed: 0xB3A5_1215)
        for index in 0..<count {
            // 横向避开左右 12% 渐隐区；纵向按光强 (1-y)^2.2 加权采样
            // （逆 CDF：y = 1-(1-u)^(1/3.2)），封顶光高 75%。
            let x = bounds.width * (0.12 + 0.76 * rng.next())
            let yFraction = min(0.75, 1 - pow(1 - rng.next(), 1 / 3.2))
            let startY = topBarBottom + lightHeight * CGFloat(yFraction)
            let core = 1 + 2 * rng.next()          // 芯直径 1–3pt
            let diameter = core * 2.4              // 含柔边光晕
            let sinkSpeed = 8 + 12 * rng.next()    // 8–20pt/s，慢于表情
            let drift = (rng.next() - 0.5) * 8     // 横漂 ±4pt
            let birth = 0.2 + 2.4 * rng.next()     // 出生 0.2–2.6s
            let life = 2.6 + 1.4 * rng.next()      // 生命周期 2.6–4.0s
            let end = min(Self.totalDuration, birth + life)
            let peakAlpha = dark ? 0.12 + 0.20 * rng.next() : 0.06 + 0.08 * rng.next()
            let twinkles = index % 5 < 2           // 约四成闪烁
            let twinklePeriod = 1.8 + 1.6 * rng.next()
            let twinklePhase = rng.next() * 2 * Double.pi

            let layer = CALayer()
            layer.contents = sprite?.cgImage
            layer.contentsScale = traitCollection.displayScale
            layer.bounds = CGRect(x: 0, y: 0, width: diameter, height: diameter)
            layer.position = CGPoint(x: x, y: startY)
            layer.opacity = 0
            self.layer.addSublayer(layer)
            particleLayers.append(layer)

            // 位置：出生前停在起点（透明），之后慢沉 + 轻横漂。
            let samples = 24
            var positions: [NSValue] = []
            var opacities: [NSNumber] = []
            var keyTimes: [NSNumber] = []
            for i in 0...samples {
                let t = Self.totalDuration * Double(i) / Double(samples)
                let age = max(0, t - birth)
                let px = x + CGFloat(drift) * CGFloat(min(1, age / max(0.1, end - birth)))
                    + CGFloat(sin(age * 0.9 + twinklePhase) * 1.5)
                let py = startY + CGFloat(sinkSpeed * age)
                positions.append(NSValue(cgPoint: CGPoint(x: px, y: py)))
                var alpha = 0.0
                if t >= birth, t <= end {
                    let fadeIn = min(1, (t - birth) / 0.5)
                    let fadeOut = min(1, (end - t) / 1.0)
                    // 随光一起淡出：5 秒后整体收。
                    let lightFade = t > Self.lightHoldUntil
                        ? max(0, (Self.totalDuration - t) / (Self.totalDuration - Self.lightHoldUntil))
                        : 1
                    alpha = peakAlpha * fadeIn * fadeOut * lightFade
                    if twinkles {
                        alpha *= 1 + 0.25 * sin((t - birth) / twinklePeriod * 2 * Double.pi + twinklePhase)
                    }
                }
                opacities.append(NSNumber(value: max(0, alpha)))
                keyTimes.append(NSNumber(value: Double(i) / Double(samples)))
            }
            let position = CAKeyframeAnimation(keyPath: "position")
            position.values = positions
            position.keyTimes = keyTimes
            position.duration = Self.totalDuration
            position.fillMode = .both
            position.isRemovedOnCompletion = false
            layer.add(position, forKey: "festivalFallDustPosition")
            let opacity = CAKeyframeAnimation(keyPath: "opacity")
            opacity.values = opacities
            opacity.keyTimes = keyTimes
            opacity.duration = Self.totalDuration
            opacity.fillMode = .both
            opacity.isRemovedOnCompletion = false
            layer.add(opacity, forKey: "festivalFallDustOpacity")
        }
    }

    /// 微尘颜色：深色主题色提亮混白，浅色主题色压暗（不用白点）。
    private func dustColor(dark: Bool) -> UIColor {
        let main = festival.lightColors[0]
        if dark {
            return UIColor(
                red: CGFloat((main.red * 0.3 + 255 * 0.7) / 255),
                green: CGFloat((main.green * 0.3 + 255 * 0.7) / 255),
                blue: CGFloat((main.blue * 0.3 + 255 * 0.7) / 255),
                alpha: 1
            )
        }
        return UIColor(
            red: CGFloat(main.red * 0.62 / 255),
            green: CGFloat(main.green * 0.62 / 255),
            blue: CGFloat(main.blue * 0.62 / 255),
            alpha: 1
        )
    }

    /// 柔边圆点 sprite 预渲染（径向渐变，中心实、边缘虚）。
    private static func makeDustSprite(color: UIColor) -> UIImage? {
        let side: CGFloat = 24
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: side, height: side))
        return renderer.image { context in
            let cg = context.cgContext
            var red: CGFloat = 0
            var green: CGFloat = 0
            var blue: CGFloat = 0
            var alpha: CGFloat = 0
            color.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
            let colors = [
                UIColor(red: red, green: green, blue: blue, alpha: 1).cgColor,
                UIColor(red: red, green: green, blue: blue, alpha: 0).cgColor,
            ] as CFArray
            guard let gradient = CGGradient(
                colorsSpace: CGColorSpaceCreateDeviceRGB(),
                colors: colors,
                locations: [0, 1]
            ) else { return }
            cg.drawRadialGradient(
                gradient,
                startCenter: CGPoint(x: side / 2, y: side / 2),
                startRadius: 0,
                endCenter: CGPoint(x: side / 2, y: side / 2),
                endRadius: side / 2,
                options: []
            )
        }
    }

    /// 确定性伪随机（微尘布局稳定，不用系统随机源）。
    private struct DustRNG {
        private var state: UInt64
        init(seed: UInt64) { state = seed }
        mutating func next() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Double(state >> 11) / Double(1 << 53)
        }
    }

    /// 单枚飘落：位置/旋转/透明度关键帧（下雪式慢落轻晃）。
    private func animateFall(_ emote: BearyEmoteView, piece: Piece) {
        let startY = topBarBottom + piece.size * 0.2
        let endY = bounds.height * 0.84
        let baseX = bounds.width * piece.xFraction
        emote.center = CGPoint(x: baseX, y: startY)

        let samples = 28
        var positions: [NSValue] = []
        var rotations: [NSNumber] = []
        for i in 0...samples {
            let local = Double(i) / Double(samples)
            let swayX = sin(local * Double.pi * 3 + piece.phase) * Double(piece.sway)
            let x = Double(baseX) + Double(piece.drift) * local + swayX
            let y = Double(startY) + Double(endY - startY) * local
            positions.append(NSValue(cgPoint: CGPoint(x: x, y: y)))
            let degrees = sin(local * Double.pi * 3 + piece.phase) * Double(piece.rotationDegrees)
            rotations.append(NSNumber(value: degrees * Double.pi / 180))
        }

        let begin = CACurrentMediaTime() + piece.delay
        let position = CAKeyframeAnimation(keyPath: "position")
        position.values = positions
        position.duration = Self.fallDuration
        position.beginTime = begin
        position.fillMode = .both
        position.isRemovedOnCompletion = false
        emote.layer.add(position, forKey: "festivalFallPosition")

        let rotation = CAKeyframeAnimation(keyPath: "transform.rotation.z")
        rotation.values = rotations
        rotation.duration = Self.fallDuration
        rotation.beginTime = begin
        rotation.fillMode = .both
        rotation.isRemovedOnCompletion = false
        emote.layer.add(rotation, forKey: "festivalFallRotation")

        // 峰值 0.85：飘过正文时不完全盖住字。
        let opacity = CAKeyframeAnimation(keyPath: "opacity")
        opacity.values = [0, 0.85, 0.85, 0]
        opacity.keyTimes = [0, 0.1, 0.78, 1]
        opacity.duration = Self.fallDuration
        opacity.beginTime = begin
        opacity.fillMode = .both
        opacity.isRemovedOnCompletion = false
        emote.layer.add(opacity, forKey: "festivalFallOpacity")
    }

    /// 滑动或点一下：整体淡出并移除（幂等）。
    func dismiss() {
        guard !isDismissing, !isFinished else { return }
        isDismissing = true
        cleanupWorkItem?.cancel()
        cleanupWorkItem = nil
        // 还没开飘就被收掉：直接 finish，不走淡出动画，
        // 免得布局随后把已收尾的覆盖层又开飘起来。
        guard didStart else {
            finish()
            return
        }
        UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.curveEaseOut]) {
            self.alpha = 0
        } completion: { [weak self] _ in
            self?.finish()
        }
    }

    private func finish() {
        guard !isFinished else { return }
        isFinished = true
        NotificationCenter.default.removeObserver(
            self,
            name: UIAccessibility.reduceMotionStatusDidChangeNotification,
            object: nil
        )
        cleanupWorkItem?.cancel()
        cleanupWorkItem = nil
        for layer in particleLayers {
            layer.removeAllAnimations()
            layer.removeFromSuperlayer()
        }
        particleLayers = []
        for emote in pieceViews {
            emote.stop()
            emote.removeFromSuperview()
        }
        pieceViews = []
        removeFromSuperview()
        onFinished?()
        onFinished = nil
    }

    /// 光图预渲染：整幅宽、(1-y)^2.2 由强变弱、左右各 12% smoothstep
    /// 渐隐、三层主题色叠加；浅色模式 alpha 收到约 45% 保正文可读。
    /// 半分辨率渲染 + 解析式平滑，等效定版的大半径模糊。
    private static func makeLightImage(
        size: CGSize,
        colors: [(red: Double, green: Double, blue: Double, alpha: Double)],
        dark: Bool
    ) -> UIImage? {
        let width = max(2, Int(size.width / 2))
        let height = max(2, Int(size.height / 2))
        let alphaScale = dark ? 1.0 : 0.45
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let edge = Double(width) * 0.12
        for row in 0..<height {
            let y = Double(row) / Double(height)
            // 顶部 4.5% 小斜坡，避免顶栏下出现硬边（预览同款）。
            let topRamp = min(1.0, y / 0.045)
            let vertical = pow(1 - y, 2.2) * topRamp
            for col in 0..<width {
                let x = Double(col) / Double(width)
                let edgeDistance = min(Double(col), Double(width - 1 - col))
                var horizontal = min(1.0, edgeDistance / edge)
                horizontal = horizontal * horizontal * (3 - 2 * horizontal)
                // 三层叠加：主层全幅、左辅色靠左、右辅色靠右。
                let weights = [1.0, 1 - x, x]
                var alpha = 0.0
                var red = 0.0
                var green = 0.0
                var blue = 0.0
                for (index, color) in colors.enumerated() {
                    let layerAlpha = color.alpha / 255 * alphaScale * vertical * horizontal * weights[index]
                    let contribution = layerAlpha * (1 - alpha)
                    red += color.red * contribution
                    green += color.green * contribution
                    blue += color.blue * contribution
                    alpha += contribution
                }
                let offset = (row * width + col) * 4
                // 预乘 alpha 写回（CGImage premultipliedLast 口径）。
                pixels[offset] = UInt8(min(255, red))
                pixels[offset + 1] = UInt8(min(255, green))
                pixels[offset + 2] = UInt8(min(255, blue))
                pixels[offset + 3] = UInt8(min(255, alpha * 255))
            }
        }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let cgImage = context.makeImage() else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }
}

/// 触发判定与挂载（时间线进页时调）。
enum BearyFestivalFall {
    /// 该不该飘、飘哪个：Reduce Motion 下整套不挂载（飘落、光、
    /// 微尘全关，开发者指定也不绕过；不记当日已飘，关掉减动效后
    /// 当天仍可飘）。其余开发者指定优先（每次进时间线都飘，绕过
    /// 设置开关与低电量，方便反复看）；否则设置开关开、非低电量、
    /// 今天是节日且当天还没飘过才飘。
    static func festivalToShow(now: Date = Date()) -> BearyFestival? {
        guard !UIAccessibility.isReduceMotionEnabled else { return nil }
        if let override = BearyFestivalFallDevOverride.selected {
            return override
        }
        guard BearyFestivalFallSettings.isEnabled else { return nil }
        guard !ProcessInfo.processInfo.isLowPowerModeEnabled else { return nil }
        let today = effectiveToday(now: now)
        guard let festival = BearyFestival.festival(on: today) else { return nil }
        guard !BearyFestivalFallSettings.hasShown(festival: festival, on: today) else { return nil }
        return festival
    }

    /// 真正挂载并开始飘；正常节日逻辑在此记当日已飘。
    @discardableResult
    static func showIfNeeded(in host: UIView, topBarBottom: CGFloat) -> BearyFestivalFallOverlayView? {
        guard host.bounds.width > 0, host.bounds.height > 0 else { return nil }
        guard let festival = festivalToShow() else { return nil }
        if BearyFestivalFallDevOverride.selected == nil {
            BearyFestivalFallSettings.markShown(festival: festival, on: effectiveToday(now: Date()))
        }
        let overlay = BearyFestivalFallOverlayView(festival: festival, topBarBottom: topBarBottom)
        overlay.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(overlay)
        NSLayoutConstraint.activate([
            overlay.topAnchor.constraint(equalTo: host.topAnchor),
            overlay.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            overlay.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            overlay.bottomAnchor.constraint(equalTo: host.bottomAnchor),
        ])
        return overlay
    }

    /// 开发者模式时间旅行时按假今天判节日，与时间线日期口径一致。
    private static func effectiveToday(now: Date) -> Date {
        if BearyDeveloperMode.shared.isEnabled,
           let fake = BearyDevPreviewState.fakeTodayDate() {
            return fake
        }
        return now
    }
}

/// 节日飘落点按淡出的手势代理：与列表等手势同时识别，不抢触摸。
final class BearyFestivalFallTapDelegate: NSObject, UIGestureRecognizerDelegate {
    static let shared = BearyFestivalFallTapDelegate()

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }
}

/// 圣诞帽（2026-12-16 Li 定 v3）：圣诞节日期间 App 内 logo 与 App
/// 图标自动戴帽，过后自动摘。判定走节日表（12 月 1–25 日）；
/// 开发者「节日期间」开关打开时同样戴，方便随时测。图标切换走
/// 系统 alternate icon，系统确认弹窗删不掉，故只在真正需要切换
/// 时调：只要当前是默认图标，节日期间就戴帽（2026-12-18 Li 定），
/// 不被历史记账挡住，戴失败下次回前台重试；用户自选的自定义
/// 图标不覆盖、不打架，之后切回默认季节内照样戴上。
enum BearyChristmasHat {
    static let alternateIconName = "AppIconChristmas"
    private static let autoAppliedKey = "beary_christmas_icon_auto"
    private static let handledSeasonKey = "beary_christmas_icon_season"

    /// 现在是不是圣诞节日期间（真实日期或开发者强制）。
    static var isChristmasPeriod: Bool {
        // 开发者「节日期间」开关开即模拟圣诞（积雪／帽子测试入口），
        // 不受节日飘落选中残留影响（2026-12-16 145 真机没积雪）。
        BearyFestivalPeriodDevOverride.isOn || isRealChristmas
    }

    /// 积雪层显隐：开发者积雪强制优先，其余跟随圣诞期间。
    static var isSnowCapVisible: Bool {
        BearyDevPreviewState.snowCapForce ?? isChristmasPeriod
    }

    /// 真实圣诞期间（不含开发者强制）：当季只自动切换一次的记账
    /// 只认真实日期，开发者测试不占用当季名额。
    private static var isRealChristmas: Bool {
        // 独立按 12/1–25 判（圣诞装扮期定版），不走 festival 单值。
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = Calendar.current.timeZone
        let parts = gregorian.dateComponents([.month, .day], from: Date())
        return parts.month == 12 && (1...25).contains(parts.day ?? 0)
    }

    /// 回前台时对齐图标：该戴戴、该摘摘，已是目标态直接返回，
    /// 不反复弹系统弹窗。默认图标季节内无条件戴帽（2026-12-18
    /// Li 定）：不看 handledSeason 历史记账，成功才记账，失败
    /// 下次回前台重试；自定义图标不覆盖、也不写已处理记账，
    /// 切回默认后季节内仍能戴上。
    static func applyIconIfNeeded() {
        let app = UIApplication.shared
        guard app.supportsAlternateIcons else { return }
        let defaults = UserDefaults.standard
        if isChristmasPeriod {
            // 已戴帽或用户自选自定义图标：不动。
            guard app.alternateIconName == nil else { return }
            app.setAlternateIconName(alternateIconName) { error in
                if error == nil {
                    defaults.set(true, forKey: autoAppliedKey)
                    if isRealChristmas {
                        defaults.set(Calendar.current.component(.year, from: Date()),
                                     forKey: handledSeasonKey)
                    }
                } else {
                    defaults.set(false, forKey: autoAppliedKey)
                }
            }
        } else {
            // 节后一律摘帽（2026-12-17 Li 定）：存量手动选了圣诞款的
            // 也切回默认，圣诞不再是手动常驻状态。
            guard app.alternateIconName == alternateIconName else { return }
            defaults.set(false, forKey: autoAppliedKey)
            app.setAlternateIconName(nil) { _ in }
        }
    }

    /// 设置页手动选图标成功后记账：手动选的不算自动戴。只清
    /// autoApplied，不写当季已处理——之后切回默认图标，季节内
    /// 仍要戴帽（2026-12-18 Li 定，节后摘帽也不看这个记账）。
    static func noteManualIconSelection() {
        UserDefaults.standard.set(false, forKey: autoAppliedKey)
    }
}

/// 圣诞积雪（2026-12-16 Li 定，2026-12-19 改实时计算）：节日期间
/// 日期标题块、本月篇数、底栏胶囊与右下「+」顶一层薄雪，雪花飘
/// 7 秒停。判定与圣诞帽同源（BearyChristmasHat.isChristmasPeriod，
/// 含开发者「节日期间」开关）；过期自动恢复。雪不再用资产图贴：
/// 静态图底边波浪与目标轮廓无关会悬空，贴上会形变的玻璃「+」钮
/// 还会盖住按钮。改 UIView＋三层 CAShapeLayer（雪面填充、底部
/// 浅蓝影带、描边）按当前 bounds 现算——顶边脊线 7 个归一化控制
/// 点 Catmull-Rom 采样（四处各一套固定种子、峰位偏置、两端收尖，
/// 不对称、不用随机），底边贴目标轮廓（「+」贴圆顶弧、横条贴顶
/// 边线且两端垂边包端头），几何上不悬空、不盖钮。雪色取自原批准
/// 资产取样（浅：白面／#D3E8F6 影带／#83B3D5 描边；深：#EEF6FC
/// 面／#B9D4EA 影带），深浅色按 trait 现取。减动效只留静态贴合
/// 积雪、不飘雪花、也不演形变。积雪层不挡触摸、回前台／跨天重算。
enum BearySnowCapStyle {
    case title
    case stats
    case capsule
    case fab

    /// 脊线控制点（横向位置、雪厚占比，均归一化）：单脊缓起伏、
    /// 峰位偏置、两端收尖垂边；四套固定种子互不对称。
    var controlPoints: [(x: CGFloat, thickness: CGFloat)] {
        switch self {
        case .title:
            return [(0, 0.12), (0.18, 0.62), (0.36, 1.0), (0.55, 0.88),
                    (0.72, 0.78), (0.88, 0.46), (1, 0.10)]
        case .stats:
            return [(0, 0.10), (0.15, 0.42), (0.32, 0.66), (0.50, 0.78),
                    (0.68, 1.0), (0.86, 0.56), (1, 0.12)]
        case .capsule:
            return [(0, 0.12), (0.17, 0.58), (0.35, 0.95), (0.52, 0.86),
                    (0.70, 0.76), (0.87, 0.44), (1, 0.10)]
        case .fab:
            return [(0, 0.16), (0.16, 0.55), (0.34, 0.82), (0.52, 0.92),
                    (0.68, 1.0), (0.85, 0.62), (1, 0.18)]
        }
    }
}

final class BearyChristmasSnowCapView: UIView {
    private let style: BearySnowCapStyle
    /// 底边压进目标的量：横条为顶边线下垂边深度，「+」为圆顶
    /// 埋进本视图底边的量，几何由此反推目标轮廓位置。
    private let overlap: CGFloat
    /// 「+」圆直径（仅 fab 样式用），圆顶弧半径取其一半。
    private let targetDiameter: CGFloat
    private var fabWidthPadding: CGFloat?

    private let fillLayer = CAShapeLayer()
    private let shadowBandLayer = CAShapeLayer()
    private let strokeLayer = CAShapeLayer()
    private var lastLayoutSize: CGSize = .zero

    // 「+」形变状态：squash 按下 0→0.3（峰压矮、雪随玻璃胀宽），
    // lag 为拖动时峰位滞后偏移（±3pt 内）；松手弹簧回 0、阻尼
    // 0.7，雪全程贴住圆面、不滞空（2026-12-19 Li 定版）。
    private var squash: CGFloat = 0
    private var squashVelocity: CGFloat = 0
    private var squashTarget: CGFloat = 0
    private var lag: CGFloat = 0
    private var lagVelocity: CGFloat = 0
    private var lagTarget: CGFloat = 0
    private var displayLink: CADisplayLink?
    private var lastTickTime: CFTimeInterval = 0

    init(frame: CGRect, style: BearySnowCapStyle, overlap: CGFloat,
         targetDiameter: CGFloat = 0) {
        self.style = style
        self.overlap = overlap
        self.targetDiameter = targetDiameter
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        accessibilityElementsHidden = true
        backgroundColor = .clear
        clipsToBounds = false
        for shapeLayer in [fillLayer, shadowBandLayer, strokeLayer] {
            shapeLayer.lineJoin = .round
            shapeLayer.lineCap = .round
            layer.addSublayer(shapeLayer)
        }
        strokeLayer.fillColor = UIColor.clear.cgColor
        strokeLayer.lineWidth = 1
        applyColors()
        refresh()
        NotificationCenter.default.addObserver(
            self, selector: #selector(refresh),
            name: UIApplication.willEnterForegroundNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(refresh),
            name: UIApplication.significantTimeChangeNotification, object: nil)
        // 开发者「节日期间」开关切换当页即刷新，不等回前台。
        NotificationCenter.default.addObserver(
            self, selector: #selector(refresh),
            name: UserDefaults.didChangeNotification, object: nil)
        // 开发者积雪强制只放内存，靠开发者模式广播当页刷新。
        NotificationCenter.default.addObserver(
            self, selector: #selector(refresh),
            name: .bearyDeveloperModeChanged, object: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        displayLink?.invalidate()
        NotificationCenter.default.removeObserver(self)
    }

    /// 节日期间显、过期藏（回前台／跨天由通知重算，不缓存判定）。
    /// UserDefaults.didChangeNotification 在写入方线程同步回调：StoreKit／
    /// RevenueCat 启动时在后台写 defaults 就会非主线程进这里碰 isHidden，
    /// iOS 27 直接 trap（147 启动闪退），故非主线程转投主线程再刷。
    @objc func refresh() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.refresh() }
            return
        }
        isHidden = !BearyChristmasHat.isSnowCapVisible
        if isHidden { resetDeformation() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // 静止零重绘：只在 bounds 真变时重算路径（形变帧另走
        // CADisplayLink，且只在形变约 0.35s 内逐帧）。
        guard bounds.size != lastLayoutSize else { return }
        lastLayoutSize = bounds.size
        rebuildPaths()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.userInterfaceStyle != previousTraitCollection?.userInterfaceStyle {
            applyColors()
        }
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil { resetDeformation() }
    }

    /// 贴到目标顶边：左右与目标对齐（可内缩），底边压进目标
    /// overlap pt 顺轮廓垂边；宿主须是目标的祖先且不裁剪顶边。
    /// topOffset 是目标顶边与实际贴合顶边的距离（如 tab bar
    /// 框顶与系统胶囊顶之间的内缩），只移位、不改 overlap 雪形。
    /// fab 样式另挂目标的 touchDown／drag／up 自己演形变——玻璃
    /// interactive 形变在钮内部、bounds 不变，雪只能靠触摸事件
    /// 同步跟随，挂法不拦截钮自身 target。
    @discardableResult
    static func install(on target: UIView, in host: UIView,
                        height: CGFloat, overlap: CGFloat,
                        horizontalInset: CGFloat = 0,
                        topOffset: CGFloat = 0,
                        style: BearySnowCapStyle,
                        fixedWidth: CGFloat? = nil,
                        targetDiameter: CGFloat = 0) -> BearyChristmasSnowCapView {
        let cap = BearyChristmasSnowCapView(frame: .zero, style: style,
                                            overlap: overlap,
                                            targetDiameter: targetDiameter)
        cap.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(cap)
        var constraints = [
            cap.bottomAnchor.constraint(equalTo: target.topAnchor, constant: overlap + topOffset),
            cap.heightAnchor.constraint(equalToConstant: height),
        ]
        if let fixedWidth {
            if style == .fab && targetDiameter > 0 { cap.fabWidthPadding = fixedWidth - targetDiameter }
            constraints += [
                cap.centerXAnchor.constraint(equalTo: target.centerXAnchor),
                style == .fab && targetDiameter > 0
                    ? cap.widthAnchor.constraint(equalTo: target.widthAnchor, constant: fixedWidth - targetDiameter)
                    : cap.widthAnchor.constraint(equalToConstant: fixedWidth),
            ]
        } else {
            constraints += [
                cap.leadingAnchor.constraint(equalTo: target.leadingAnchor, constant: horizontalInset),
                cap.trailingAnchor.constraint(equalTo: target.trailingAnchor, constant: -horizontalInset),
            ]
        }
        NSLayoutConstraint.activate(constraints)
        if style == .fab, let control = target as? UIControl {
            control.addTarget(cap, action: #selector(fabTouchDown(_:event:)),
                              for: .touchDown)
            control.addTarget(cap, action: #selector(fabTouchDrag(_:event:)),
                              for: [.touchDragInside, .touchDragOutside])
            control.addTarget(cap, action: #selector(fabTouchEnd(_:event:)),
                              for: [.touchUpInside, .touchUpOutside, .touchCancel])
        }
        return cap
    }

    // MARK: - 颜色（深浅色按 trait 现取）

    private func applyColors() {
        let dark = traitCollection.userInterfaceStyle == .dark
        fillLayer.fillColor = (dark
            ? UIColor(red: 238 / 255, green: 246 / 255, blue: 252 / 255, alpha: 1)
            : UIColor.white).cgColor
        shadowBandLayer.fillColor = (dark
            ? UIColor(red: 185 / 255, green: 212 / 255, blue: 234 / 255, alpha: 1)
            : UIColor(red: 211 / 255, green: 232 / 255, blue: 246 / 255, alpha: 1)).cgColor
        strokeLayer.strokeColor = UIColor(red: 131 / 255, green: 179 / 255,
                                          blue: 213 / 255, alpha: 1).cgColor
    }

    // MARK: - 几何（脊线采样＋底边贴轮廓）

    /// 7 控制点 Catmull-Rom 采样出脊线雪厚剖面（归一化）。
    private func ridgeSamples() -> [(x: CGFloat, thickness: CGFloat)] {
        let points = style.controlPoints
        let subdivisions = 10
        var samples: [(x: CGFloat, thickness: CGFloat)] = []
        for index in 0..<(points.count - 1) {
            let p0 = points[max(index - 1, 0)]
            let p1 = points[index]
            let p2 = points[index + 1]
            let p3 = points[min(index + 2, points.count - 1)]
            for step in 0..<subdivisions {
                let t = CGFloat(step) / CGFloat(subdivisions)
                let t2 = t * t
                let t3 = t2 * t
                func catmullRom(_ a: CGFloat, _ b: CGFloat,
                                _ c: CGFloat, _ d: CGFloat) -> CGFloat {
                    0.5 * (2 * b + (-a + c) * t
                           + (2 * a - 5 * b + 4 * c - d) * t2
                           + (-a + 3 * b - 3 * c + d) * t3)
                }
                samples.append((x: catmullRom(p0.x, p1.x, p2.x, p3.x),
                                thickness: max(catmullRom(p0.thickness, p1.thickness,
                                                          p2.thickness, p3.thickness), 0.02)))
            }
        }
        if let last = points.last { samples.append(last) }
        return samples
    }

    private func rebuildPaths() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 2
        for shapeLayer in [fillLayer, shadowBandLayer, strokeLayer] {
            shapeLayer.frame = bounds
            shapeLayer.contentsScale = scale
        }
        if style == .fab {
            rebuildFabPaths()
        } else {
            rebuildBarPaths()
        }
    }

    /// 横条（标题块／篇数／底栏胶囊）：底边贴目标顶边线，两端
    /// 垂边下探包住端头，脊线在底边之上按雪厚剖面隆起。
    private func rebuildBarPaths() {
        let width = bounds.width
        let baseY = bounds.height - overlap
        // 底栏胶囊雪峰约 12、两端只顺弧收尖不垂线（Li 2026-12-20
        // 预览批准）；标题/篇数横条保持原垂边包端头。
        let maxThickness = style == .capsule
            ? min(max(baseY - 2.5, 6), 12)
            : max(baseY - 2.5, 6)
        let droopMax = style == .capsule ? 2 : max(overlap - 1, 0)
        var ridge: [CGPoint] = []
        var bottom: [CGPoint] = []
        var bandTop: [CGPoint] = []
        for sample in ridgeSamples() {
            let x = sample.x * width
            // 两端 10% 区间内底边平滑下探垂边，中段严贴顶边线。
            let edgeDistance = min(sample.x, 1 - sample.x)
            let edgeFactor = max(0, (0.10 - edgeDistance) / 0.10)
            let bottomY = baseY + droopMax * edgeFactor * edgeFactor
            let thickness = sample.thickness * maxThickness
            ridge.append(CGPoint(x: x, y: bottomY - thickness))
            bottom.append(CGPoint(x: x, y: bottomY))
            bandTop.append(CGPoint(x: x, y: bottomY - min(thickness * 0.38, 5)))
        }
        applyPaths(ridge: ridge, bottom: bottom, bandTop: bandTop)
    }

    /// 「+」：底边贴圆顶弧（半径＝钮半径，覆盖 ±68°，两端收到钮肩
    /// 圆两侧）；按下时弧随玻璃胀宽（横 +10%／纵 +12%，胀幅须
    /// 真机对）、雪厚被 squash 轻压（只薄约 10%，随钮一起胀不被盖），峰位带 lag 滞后，底边始终
    /// 贴在形变后的轮廓上，不悬空、不盖住「+」。
    private func rebuildFabPaths() {
        let radius = (fabWidthPadding.map { bounds.width - $0 } ?? targetDiameter) / 2
        guard radius > 0 else { return }
        let center = CGPoint(x: bounds.width / 2,
                             y: bounds.height - overlap + radius)
        // 帽峰约 10 贴圆顶（Li 2026-12-20 预览批准），不再按
        // 视图高放大成宽出钮身的厚帽。
        let maxThickness = min(max(bounds.height - overlap - 4, 6), 10)
        let radiusX = radius * (1 + squash * 0.33)
        let radiusY = radius * (1 + squash * 0.40)
        let halfSweep: CGFloat = 68 * .pi / 180
        var ridge: [CGPoint] = []
        var bottom: [CGPoint] = []
        var bandTop: [CGPoint] = []
        for sample in ridgeSamples() {
            let angle = (sample.x * 2 - 1) * halfSweep
            let thickness = sample.thickness * maxThickness * (1 - squash * 0.33)
            let band = min(thickness * 0.38, 5)
            // 峰位滞后：脊线横向偏移在中段最大、两端归零，底边不偏。
            let lagShift = lag * sin(sample.x * .pi)
            bottom.append(CGPoint(x: center.x + radiusX * sin(angle),
                                  y: center.y - radiusY * cos(angle)))
            bandTop.append(CGPoint(x: center.x + (radiusX + band) * sin(angle),
                                   y: center.y - (radiusY + band) * cos(angle)))
            ridge.append(CGPoint(x: center.x + (radiusX + thickness) * sin(angle) + lagShift,
                                 y: center.y - (radiusY + thickness) * cos(angle)))
        }
        applyPaths(ridge: ridge, bottom: bottom, bandTop: bandTop)
    }

    private func applyPaths(ridge: [CGPoint], bottom: [CGPoint], bandTop: [CGPoint]) {
        let outline = UIBezierPath()
        outline.move(to: ridge[0])
        for point in ridge.dropFirst() { outline.addLine(to: point) }
        for point in bottom.reversed() { outline.addLine(to: point) }
        outline.close()
        fillLayer.path = outline.cgPath
        strokeLayer.path = outline.cgPath

        let band = UIBezierPath()
        band.move(to: bottom[0])
        for point in bottom.dropFirst() { band.addLine(to: point) }
        for point in bandTop.reversed() { band.addLine(to: point) }
        band.close()
        shadowBandLayer.path = band.cgPath
    }

    // MARK: - 「+」形变（触摸驱动＋弹簧积分）

    @objc private func fabTouchDown(_ sender: UIControl, event: UIEvent) {
        guard !isHidden, !UIAccessibility.isReduceMotionEnabled else { return }
        squashTarget = 0.3
        updateLagTarget(sender, event: event)
        startDisplayLink()
    }

    @objc private func fabTouchDrag(_ sender: UIControl, event: UIEvent) {
        guard !isHidden, !UIAccessibility.isReduceMotionEnabled else { return }
        updateLagTarget(sender, event: event)
        startDisplayLink()
    }

    @objc private func fabTouchEnd(_ sender: UIControl, event: UIEvent) {
        squashTarget = 0
        lagTarget = 0
        if !UIAccessibility.isReduceMotionEnabled { startDisplayLink() }
    }

    /// 手指偏离钮心越远峰位滞后越多（反向、±3pt 封顶），像雪
    /// 被拖着走慢半拍；松手 lag 随弹簧回 0。
    private func updateLagTarget(_ sender: UIControl, event: UIEvent) {
        guard let touch = event.touches(for: sender)?.first else { return }
        let location = touch.location(in: sender)
        let offset = (location.x - sender.bounds.midX) / max(sender.bounds.width / 2, 1)
        lagTarget = -min(max(offset, -1), 1) * 3
    }

    private func startDisplayLink() {
        guard displayLink == nil else { return }
        lastTickTime = 0
        let link = CADisplayLink(target: SnowCapDisplayLinkProxy(cap: self),
                                 selector: #selector(SnowCapDisplayLinkProxy.tick(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
    }

    private func resetDeformation() {
        stopDisplayLink()
        squash = 0
        squashVelocity = 0
        squashTarget = 0
        lag = 0
        lagVelocity = 0
        lagTarget = 0
        if bounds.width > 0 { rebuildPaths() }
    }

    fileprivate func displayLinkTick(_ link: CADisplayLink) {
        if UIAccessibility.isReduceMotionEnabled {
            resetDeformation()
            return
        }
        let dt: CGFloat
        if lastTickTime > 0 {
            dt = min(CGFloat(link.timestamp - lastTickTime), 1.0 / 30.0)
        } else {
            dt = 1.0 / 60.0
        }
        lastTickTime = link.timestamp
        // 半隐式欧拉弹簧积分：squash 角频 16、lag 角频 12（滞后
        // 更软），阻尼比同为 0.7，形变约 0.35s 收稳后停表。
        func spring(value: inout CGFloat, velocity: inout CGFloat,
                    target: CGFloat, omega: CGFloat) {
            let acceleration = omega * omega * (target - value)
                - 2 * 0.7 * omega * velocity
            velocity += acceleration * dt
            value += velocity * dt
        }
        spring(value: &squash, velocity: &squashVelocity, target: squashTarget, omega: 16)
        spring(value: &lag, velocity: &lagVelocity, target: lagTarget, omega: 12)
        squash = min(max(squash, -0.05), 0.38)
        lag = min(max(lag, -3.5), 3.5)
        rebuildPaths()
        let settled = abs(squash - squashTarget) < 0.001 && abs(squashVelocity) < 0.01
            && abs(lag - lagTarget) < 0.01 && abs(lagVelocity) < 0.05
        if settled {
            squash = squashTarget
            lag = lagTarget
            squashVelocity = 0
            lagVelocity = 0
            rebuildPaths()
            stopDisplayLink()
        }
    }
}

/// CADisplayLink 强引用 target：经弱引用代理转发，积雪层可正常
/// 释放、不成环。
private final class SnowCapDisplayLinkProxy: NSObject {
    private weak var cap: BearyChristmasSnowCapView?

    init(cap: BearyChristmasSnowCapView) {
        self.cap = cap
        super.init()
    }

    @objc func tick(_ link: CADisplayLink) {
        cap?.displayLinkTick(link)
    }
}

/// 雪花覆盖层：26 片官方雪花静帧慢落轻晃，持续飘、全屏覆盖
/// （2026-12-19 Li 定：不播一轮就停，下半屏也要有雪）。
/// 不挡触摸；离页由宿主 dismiss，减动效不挂载（判定层拦）。
final class BearyChristmasSnowOverlayView: UIView {
    private var flakeViews: [BearyEmoteView] = []
    private var didStart = false
    private var isFinished = false
    var onFinished: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        for name in BearyMotion.persistentAnimationGateNotifications {
            NotificationCenter.default.addObserver(
                self, selector: #selector(persistentAnimationGateChanged),
                name: name, object: nil)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    /// 播放中开减动效／低电量立即收雪，不等离页。
    @objc private func persistentAnimationGateChanged() {
        if !BearyMotion.allowsPersistentAnimation { finish() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.height > 0, !didStart, !isFinished else { return }
        start()
    }

    private func start() {
        didStart = true
        guard BearyMotion.allowsPersistentAnimation else {
            finish()
            return
        }
        // 确定性布局：横向铺开、大小错落、延迟错开，不用随机源。
        let fractions: [CGFloat] = [0.08, 0.2, 0.33, 0.46, 0.58, 0.7, 0.82, 0.92,
                                    0.14, 0.39, 0.52, 0.76, 0.27, 0.64,
                                    0.05, 0.17, 0.3, 0.43, 0.55, 0.67, 0.79, 0.89,
                                    0.11, 0.36, 0.49, 0.73]
        for (index, fraction) in fractions.enumerated() {
            let size: CGFloat = index % 3 == 0 ? 26 : (index % 3 == 1 ? 19 : 15)
            let flake = BearyEmoteView(key: "snowflakecrystal", animated: false)
            flake.isUserInteractionEnabled = false
            flake.isAccessibilityElement = false
            flake.frame = CGRect(x: 0, y: 0, width: size, height: size)
            flake.alpha = 0
            addSubview(flake)
            flakeViews.append(flake)
            animateFlake(flake, fraction: fraction, index: index)
        }
    }

    private func animateFlake(_ flake: BearyEmoteView, fraction: CGFloat, index: Int) {
        // 全屏：从屏顶上方落到屏底下方，含底栏上方区域。
        let startY: CGFloat = -30
        let endY = bounds.height + 30
        let baseX = bounds.width * fraction
        let sway: CGFloat = index % 2 == 0 ? 9 : -7
        let samples = 24
        var positions: [NSValue] = []
        for i in 0...samples {
            let local = Double(i) / Double(samples)
            let x = Double(baseX) + sin(local * Double.pi * 2.5 + Double(index)) * Double(sway)
            let y = Double(startY) + Double(endY - startY) * local
            positions.append(NSValue(cgPoint: CGPoint(x: x, y: y)))
        }
        flake.center = CGPoint(x: baseX, y: startY)
        // 持续循环：每片 9–14 秒落一程，无限重复；beginTime 往前错相位，
        // 挂载瞬间雪花已均匀分布全屏（含下半屏），不等从顶慢慢落满。
        let flakeDuration = 9.0 + Double(index % 6)
        let phase = Double((index * 37) % 100) / 100.0
        let begin = CACurrentMediaTime() - phase * flakeDuration
        let position = CAKeyframeAnimation(keyPath: "position")
        position.values = positions
        position.duration = flakeDuration
        position.beginTime = begin
        position.fillMode = .both
        position.repeatCount = .infinity
        position.isRemovedOnCompletion = false
        flake.layer.add(position, forKey: "christmasSnowPosition")
        let opacity = CAKeyframeAnimation(keyPath: "opacity")
        opacity.values = [0, 0.9, 0.9, 0]
        opacity.keyTimes = [0, 0.06, 0.94, 1]
        opacity.duration = flakeDuration
        opacity.beginTime = begin
        opacity.fillMode = .both
        opacity.repeatCount = .infinity
        opacity.isRemovedOnCompletion = false
        flake.layer.add(opacity, forKey: "christmasSnowOpacity")
    }

    func dismiss() {
        guard !isFinished else { return }
        UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.curveEaseOut]) {
            self.alpha = 0
        } completion: { [weak self] _ in
            self?.finish()
        }
    }

    private func finish() {
        guard !isFinished else { return }
        isFinished = true
        for flake in flakeViews { flake.stop() }
        flakeViews = []
        removeFromSuperview()
        onFinished?()
        onFinished = nil
    }
}

enum BearyChristmasSnow {
    /// 进时间线持续飘、全屏覆盖（2026-12-19 Li 定），离页收掉，
    /// 回来重新挂载；点按／滑动不收。
    @discardableResult
    static func showSnowIfNeeded(in host: UIView) -> BearyChristmasSnowOverlayView? {
        // 常驻动画统一门控：减动效／低电量不挂持续雪；已挂载时
        // 门关上由覆盖层自己收（persistentAnimationGateChanged）。
        guard BearyChristmasHat.isChristmasPeriod,
              BearyMotion.allowsPersistentAnimation,
              host.bounds.width > 0, host.bounds.height > 0 else { return nil }
        let overlay = BearyChristmasSnowOverlayView(frame: .zero)
        overlay.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(overlay)
        NSLayoutConstraint.activate([
            overlay.topAnchor.constraint(equalTo: host.topAnchor),
            overlay.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            overlay.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            overlay.bottomAnchor.constraint(equalTo: host.bottomAnchor),
        ])
        return overlay
    }
}
