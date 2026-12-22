import UIKit

// 一行状态·心情（2026-12-22 Li 定）：对天不对篇，与小熊回应区分。
// 每天点一个心情，可选填一句，天气自动带（复用回顾页今日天气缓存）。
// 无连续天数、无奖励，设置可关。本地存储，不同步正文。

struct BearyMoodDay: Codable {
    var level: Int // 1...5
    var note: String
    var weatherKey: String?
}

enum BearyMoodStore {
    private static let dataKey = "beary.mood.days"
    private static let enabledKey = "beary.mood.enabled"
    static let didChange = Notification.Name("bearyMoodDidChange")

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    }
    static func setEnabled(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: enabledKey)
        NotificationCenter.default.post(name: didChange, object: nil)
    }

    static func dayKey(_ date: Date = Date()) -> String {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    static func all() -> [String: BearyMoodDay] {
        guard let data = UserDefaults.standard.data(forKey: dataKey),
              let decoded = try? JSONDecoder().decode([String: BearyMoodDay].self, from: data)
        else { return [:] }
        return decoded
    }

    static func today() -> BearyMoodDay? { all()[dayKey()] }

    static func saveToday(level: Int, note: String) {
        var days = all()
        days[dayKey()] = BearyMoodDay(level: level, note: note, weatherKey: cachedWeatherKey())
        if let data = try? JSONEncoder().encode(days) {
            UserDefaults.standard.set(data, forKey: dataKey)
        }
        NotificationCenter.default.post(name: didChange, object: nil)
    }

    /// 天气自动带：读回顾页今日天气缓存（同日才用），不发新请求、不弹定位。
    private static func cachedWeatherKey() -> String? {
        guard UserDefaults.standard.string(forKey: "beary.memory.weather.date") == dayKey() else { return nil }
        let key = UserDefaults.standard.string(forKey: "beary.memory.weather.key") ?? ""
        return key.isEmpty ? nil : key
    }

    static func levelName(_ level: Int) -> String {
        NSLocalizedString("mood.level.\(level)", comment: "")
    }
}

/// 时间线表头一行状态卡：未记显示「今天怎么样？」，已记显示心情与一句。
final class BearyMoodCardView: UIView {
    var onTap: (() -> Void)?
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = BearyColors.surface2
        layer.cornerRadius = BearyCorners.single
        clipsToBounds = true
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = BearyDynamicType.secondaryFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = BearyColors.ink
        label.numberOfLines = 1
        label.lineBreakMode = .byTruncatingTail
        addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: topAnchor, constant: BearySpace.md),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: BearySpace.lg),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -BearySpace.lg),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -BearySpace.md),
            heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
        bearyAddRowPressFeedback()
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        isAccessibilityElement = true
        accessibilityTraits = .button
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func refresh() {
        isHidden = !BearyMoodStore.isEnabled
        if let today = BearyMoodStore.today() {
            var text = BearyMoodStore.levelName(today.level)
            if !today.note.isEmpty { text += " · \(today.note)" }
            label.text = text
        } else {
            label.text = NSLocalizedString("mood.prompt", comment: "")
        }
        accessibilityLabel = label.text
    }

    @objc private func tapped() { onTap?() }
}

/// 回顾页近 30 天心情趋势：点线图，无数据不显示。
final class BearyMoodTrendView: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = BearyColors.surface1
        layer.cornerRadius = BearyCorners.single
        clipsToBounds = true
        heightAnchor.constraint(equalToConstant: 120).isActive = true
        isAccessibilityElement = true
        accessibilityLabel = NSLocalizedString("mood.trend", comment: "")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func refresh() {
        isHidden = !BearyMoodStore.isEnabled || BearyMoodStore.all().isEmpty
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        let days = BearyMoodStore.all()
        let cal = Calendar.current
        var points: [CGPoint] = []
        for offset in stride(from: 29, through: 0, by: -1) {
            guard let date = cal.date(byAdding: .day, value: -offset, to: Date()),
                  let mood = days[BearyMoodStore.dayKey(date)] else { continue }
            let x = rect.minX + BearySpace.lg + (rect.width - BearySpace.lg * 2) * CGFloat(29 - offset) / 29
            let y = rect.maxY - BearySpace.lg - (rect.height - BearySpace.lg * 2) * CGFloat(mood.level - 1) / 4
            points.append(CGPoint(x: x, y: y))
        }
        guard points.count > 1 else {
            if let p = points.first {
                BearyColors.deepOrangeText.setFill()
                UIBezierPath(ovalIn: CGRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6)).fill()
            }
            return
        }
        let path = UIBezierPath()
        path.move(to: points[0])
        for p in points.dropFirst() { path.addLine(to: p) }
        BearyColors.deepOrangeText.withAlphaComponent(0.5).setStroke()
        path.lineWidth = 2
        path.stroke()
        BearyColors.deepOrangeText.setFill()
        for p in points {
            UIBezierPath(ovalIn: CGRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6)).fill()
        }
    }
}

/// 点心情弹窗：五档 + 可选一句，记下即存。
final class BearyMoodSheetViewController: UIViewController {
    var onSaved: (() -> Void)?
    private var selectedLevel = BearyMoodStore.today()?.level ?? 3
    private var buttons: [UIButton] = []
    private let noteField = UITextField()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = BearyColors.bg
        let title = UILabel()
        title.text = NSLocalizedString("mood.prompt", comment: "")
        title.font = BearyDynamicType.pageTitleFont()
        title.adjustsFontForContentSizeCategory = true
        title.textColor = BearyColors.ink
        title.translatesAutoresizingMaskIntoConstraints = false

        let row = UIStackView()
        row.axis = .horizontal
        row.distribution = .fillEqually
        row.spacing = BearySpace.sm
        row.translatesAutoresizingMaskIntoConstraints = false
        for level in 1...5 {
            let b = UIButton(type: .system)
            b.setTitle(BearyMoodStore.levelName(level), for: .normal)
            b.titleLabel?.font = BearyDynamicType.secondaryFont()
            b.titleLabel?.adjustsFontForContentSizeCategory = true
            b.layer.cornerRadius = BearyCorners.single
            b.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            b.tag = level
            b.addTarget(self, action: #selector(levelTapped(_:)), for: .touchUpInside)
            buttons.append(b)
            row.addArrangedSubview(b)
        }

        noteField.placeholder = NSLocalizedString("mood.note_placeholder", comment: "")
        noteField.text = BearyMoodStore.today()?.note
        noteField.font = BearyDynamicType.secondaryFont()
        noteField.adjustsFontForContentSizeCategory = true
        noteField.backgroundColor = BearyColors.surface2
        noteField.layer.cornerRadius = BearyCorners.single
        noteField.translatesAutoresizingMaskIntoConstraints = false
        noteField.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true

        let save = UIButton(type: .system)
        save.setTitle(NSLocalizedString("mood.save", comment: ""), for: .normal)
        save.setTitleColor(BearyColors.bg, for: .normal)
        save.backgroundColor = BearyColors.ink
        save.layer.cornerRadius = BearyCorners.single
        save.titleLabel?.font = BearyDynamicType.buttonRegularFont()
        save.titleLabel?.adjustsFontForContentSizeCategory = true
        save.translatesAutoresizingMaskIntoConstraints = false
        save.heightAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
        save.addTarget(self, action: #selector(saveTapped), for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [title, row, noteField, save])
        stack.axis = .vertical
        stack.spacing = BearySpace.lg
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: BearySpace.xxl),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: BearySpace.lg),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -BearySpace.lg),
        ])
        refreshButtons()
    }

    private func refreshButtons() {
        for b in buttons {
            let selected = b.tag == selectedLevel
            b.backgroundColor = selected ? BearyColors.surface2 : BearyColors.surface1
            b.setTitleColor(selected ? BearyColors.deepOrangeText : BearyColors.gray, for: .normal)
            b.accessibilityTraits = selected ? [.button, .selected] : .button
        }
    }

    @objc private func levelTapped(_ sender: UIButton) {
        selectedLevel = sender.tag
        refreshButtons()
    }

    @objc private func saveTapped() {
        BearyMoodStore.saveToday(level: selectedLevel, note: noteField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
        onSaved?()
        dismiss(animated: true)
    }
}
