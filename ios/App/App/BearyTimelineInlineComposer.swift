import UIKit

// O-2 拆分：时间线写一笔速写器（自 BearyTimelineViewController.swift 纯搬移，零行为变化）

// MARK: - 写一笔速写器（v14 改版）

/// 写一笔交 VC 的草稿（点发布瞬间定格）：正文、图片、引用、标签、位置。
/// 日期在点发布瞬间随草稿定格（opt-A11），VC 不再现取 selectedDayKey，
/// 写一半换日不会把这篇静默发到另一天。
struct BearyInlineComposerDraft {
    var text: String
    /// 这篇所属的选中日（yyyy-MM-dd）；nil 时 VC 按今天走旧口径。
    var dayKey: String? = nil
    /// 点发布时的草稿账号（发布在途换号时，成功收尾只删这个账号的草稿）。
    var accountId: Int? = nil
    /// 本次发布幂等键：失败后原样重发复用同一键（见
    /// BearyInlineComposerPublishGate.clientReq），本地
    /// upsert 同 id 替换、不重复两篇。
    var clientReq: String
    var images: [BearyPublishImage]
    var imageLocalFiles: [String]
    var quoteId: String?
    var tags: [String]
    var location: DiaryLocation?
}

/// 写一笔速写器：写选中那天的日记（今天 nil 日期走旧口径，过去某天带 date）。
/// 2026-12-01 改版后放在当日面板第 0 行（分组标题正下方）；编辑器页不动。
/// 轻量化（2026-11-30）：只留输入框＋发布钮，不带工具；要发图、定位、
/// 表情、标签的去完整编辑器里做；粘贴图片拦截同 #2090 口径，toast 指去写日记页。
/// 2026-12-06 Li 定：发布钮改图标（icon_send 纸飞机，跟 #3061 评论发送钮
/// 同一个），默认不显示；有字才在输入框右侧出现、挤占输入框，字删光即消失、
/// 输入框恢复满宽（搜索框清空钮同款做法）。
/// 2026-12-06 22:32 Li 发 Threads 录屏定：输入框多行自动长高（字少 48 高
/// 一行，约 5 行封顶、再多框内滚动），钮贴输入框底部右边对齐，不跟着跑。
final class BearyInlineComposerView: UIView, UITextViewDelegate {

    weak var presenter: UIViewController?
    var onPublish: ((BearyInlineComposerDraft) -> Void)?
    var onFocusChanged: ((Bool) -> Void)?
    var onHeightChanged: (() -> Void)?
    var onRequireLogin: (() -> Void)?
    var onToast: ((String) -> Void)?

    /// 正文长到约 120pt 后内部滚动（与编辑器同口径的上限感）。
    private static let maxTextHeight: CGFloat = 120
    private static let minTextHeight: CGFloat = 48

    private let boxView = UIView()
    private let focusedBackgroundView = UIView()
    private let dashedBorderView = BearyDashedBorderView()
    private let textView = UITextView()
    private let placeholderLabel = UILabel()
    private let chipsScrollView = UIScrollView()
    private let chipsStack = UIStackView()
    private let publishButton = BearyHit44Button(type: .custom)
    private var textViewHeightConstraint: NSLayoutConstraint?
    private var lastTextViewWidth: CGFloat = 0

    private var composerFocused = false
    /// 发布在途（发布中心 pill 负责失败重试；成功回包后 VC 调 reset 清掉）。
    /// 首次发布与旧任务重试共用同一标记：按 publishToken 记集合
    /// （BearyInlineComposerPublishGate），重试起跑经 onStarted 置位、
    /// 任一终态只摘自己那枚，防重试在途再点发布重复发、也防灰死。
    var isPublishing = false { didSet { updatePublishButton() } }
    private var publishGate = BearyInlineComposerPublishGate()

    /// 任务起跑（首次／重试同路）：记在途，发布钮灰、点按被拦。
    func beginPublishing(token: UUID) {
        publishGate.begin(token)
        isPublishing = publishGate.isPublishing
    }

    /// 任务终态（成功／失败／401／放弃）：只摘自己那枚 token，
    /// 其他在途任务仍在时发布钮保持灰。
    func endPublishing(token: UUID) {
        publishGate.end(token)
        isPublishing = publishGate.isPublishing
    }

    /// 当前内容指纹（成功清框判定用，见 publishInlineComposer）。
    var currentFingerprint: BearyInlineComposerPublishGate.Fingerprint {
        BearyInlineComposerPublishGate.Fingerprint(
            text: textView.text,
            imageLocalFiles: imageItems.map { $0.localFile },
            tags: selectedTags,
            quoteId: selectedQuote?.id,
            locationKey: Self.locationKey(selectedLocation))
    }

    /// 发布瞬间草稿的指纹，与 currentFingerprint 同口径组装。
    static func fingerprint(for draft: BearyInlineComposerDraft) -> BearyInlineComposerPublishGate.Fingerprint {
        BearyInlineComposerPublishGate.Fingerprint(
            text: draft.text,
            imageLocalFiles: draft.imageLocalFiles,
            tags: draft.tags,
            quoteId: draft.quoteId,
            locationKey: locationKey(draft.location))
    }

    /// 位置键：地点各字段拼一串供指纹比对；无地点为 nil。
    private static func locationKey(_ location: DiaryLocation?) -> String? {
        guard let location = location else { return nil }
        let parts = [location.name, location.district, location.country,
                     location.region, location.city, location.street]
            .map { $0 ?? "" }
        let coords = [location.latitude, location.longitude]
            .map { $0.map { String($0) } ?? "" }
        return (parts + coords).joined(separator: "|")
    }

    // 选中日状态（VC 每次选日／当日回包后调 updateDay 同步）。
    private(set) var selectedDayKey: String?
    private var dayHasEntries = false
    private var isFutureDay = false

    // opt-A11 速写草稿：按「账号＋选中日」隔离存本地文件。换日时旧日
    // 文字存回旧日、新日只载自己的草稿，发布日期因此恒等于框里文字
    // 所属那天；杀进程后回来仍在。只存正文（轻量化速写无工具，
    // 图片／标签等 chip 无入口产生，不进草稿）。
    private var draftAccountId: Int?
    private var draftsByDay: [String: String] = [:]
    private var draftsLoadedForAccountId: Int?

    // 内容
    private var imageItems: [(localFile: String, image: UIImage)] = []
    private var gifKeys: [String] = []
    private var selectedLocation: DiaryLocation?
    private var selectedTags: [String] = []
    private var selectedQuote: Entry?

    override init(frame: CGRect) {
        super.init(frame: frame)
        buildUI()
    }

    required init?(coder: NSCoder) {
        return nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if abs(textView.bounds.width - lastTextViewWidth) > 0.5 {
            lastTextViewWidth = textView.bounds.width
            updateTextViewHeight()
        }
    }

    // MARK: - 搭建

    private func buildUI() {
        // 闲置态虚线框（现成 BearyDashedBorderView：1.5pt、[4,3]、圆角 16、line 色）；
        // 聚焦时切微明度底（surface 系），虚线框不动。
        focusedBackgroundView.translatesAutoresizingMaskIntoConstraints = false
        focusedBackgroundView.backgroundColor = BearyColors.surface1
        focusedBackgroundView.layer.cornerRadius = BearyCorners.single
        focusedBackgroundView.alpha = 0
        dashedBorderView.translatesAutoresizingMaskIntoConstraints = false
        textView.translatesAutoresizingMaskIntoConstraints = false
        textView.delegate = self
        textView.font = BearyDynamicType.smallBodyFont()
        textView.adjustsFontForContentSizeCategory = true
        textView.textColor = BearyColors.ink
        textView.backgroundColor = .clear
        textView.textContainerInset = UIEdgeInsets(top: BearySpace.md, left: BearySpace.md, bottom: BearySpace.md, right: BearySpace.md)
        textView.textContainer.lineFragmentPadding = 0
        textView.isScrollEnabled = false
        textView.returnKeyType = .default
        placeholderLabel.translatesAutoresizingMaskIntoConstraints = false
        placeholderLabel.font = BearyDynamicType.smallBodyFont()
        placeholderLabel.adjustsFontForContentSizeCategory = true
        placeholderLabel.textColor = BearyColors.gray
        placeholderLabel.isUserInteractionEnabled = false
        // 占位文字并入输入框的读屏提示（见 updatePlaceholder），不单独朗读。
        placeholderLabel.isAccessibilityElement = false
        textView.accessibilityLabel = NSLocalizedString("timeline.composer.accessibility_label", comment: "")
        boxView.translatesAutoresizingMaskIntoConstraints = false
        boxView.addSubview(focusedBackgroundView)
        boxView.addSubview(dashedBorderView)
        boxView.addSubview(textView)
        boxView.addSubview(placeholderLabel)
        let heightConstraint = textView.heightAnchor.constraint(equalToConstant: Self.minTextHeight)
        heightConstraint.isActive = true
        textViewHeightConstraint = heightConstraint
        NSLayoutConstraint.activate([
            focusedBackgroundView.topAnchor.constraint(equalTo: boxView.topAnchor),
            focusedBackgroundView.leadingAnchor.constraint(equalTo: boxView.leadingAnchor),
            focusedBackgroundView.trailingAnchor.constraint(equalTo: boxView.trailingAnchor),
            focusedBackgroundView.bottomAnchor.constraint(equalTo: boxView.bottomAnchor),
            dashedBorderView.topAnchor.constraint(equalTo: boxView.topAnchor),
            dashedBorderView.leadingAnchor.constraint(equalTo: boxView.leadingAnchor),
            dashedBorderView.trailingAnchor.constraint(equalTo: boxView.trailingAnchor),
            dashedBorderView.bottomAnchor.constraint(equalTo: boxView.bottomAnchor),
            textView.topAnchor.constraint(equalTo: boxView.topAnchor),
            textView.leadingAnchor.constraint(equalTo: boxView.leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: boxView.trailingAnchor),
            textView.bottomAnchor.constraint(equalTo: boxView.bottomAnchor),
            placeholderLabel.leadingAnchor.constraint(equalTo: boxView.leadingAnchor, constant: 12),
            placeholderLabel.topAnchor.constraint(equalTo: boxView.topAnchor, constant: 12),
            placeholderLabel.trailingAnchor.constraint(lessThanOrEqualTo: boxView.trailingAnchor, constant: -12),
        ])

        chipsScrollView.translatesAutoresizingMaskIntoConstraints = false
        chipsScrollView.showsHorizontalScrollIndicator = false
        chipsStack.translatesAutoresizingMaskIntoConstraints = false
        chipsStack.axis = .horizontal
        chipsStack.spacing = BearySpace.sm
        chipsStack.alignment = .center
        chipsScrollView.addSubview(chipsStack)
        NSLayoutConstraint.activate([
            chipsStack.topAnchor.constraint(equalTo: chipsScrollView.topAnchor),
            chipsStack.leadingAnchor.constraint(equalTo: chipsScrollView.leadingAnchor),
            chipsStack.trailingAnchor.constraint(equalTo: chipsScrollView.trailingAnchor),
            chipsStack.bottomAnchor.constraint(equalTo: chipsScrollView.bottomAnchor),
            chipsStack.heightAnchor.constraint(equalToConstant: 48),
        ])
        chipsScrollView.isHidden = true

        // 2026-12-06 Li 定：发布钮改图标（icon_send 纸飞机，跟 #3061 评论
        // 发送钮同一个），默认不显示；有字才在输入框右侧出现、挤占输入框，
        // 字删光即消失、输入框恢复满宽（搜索框清空钮同款做法）。
        // 顶行横栈：输入框伸缩、发布钮定宽；UIStackView 会把 isHidden 的
        // 子视图移出布局，输入框自动占满整行。钮框 44×48（图标 24 居中），
        // 底对齐（2026-12-06 22:32 Li 定，Threads 回复框同款）：图标中心
        // 落在末行文字附近，输入框长高时钮贴着底边走，不跟着跑。
        publishButton.translatesAutoresizingMaskIntoConstraints = false
        publishButton.setImage(BearyFeedIconCache.image(named: "icon_send", pointSize: 24), for: .normal)
        publishButton.tintColor = BearyColors.ink
        publishButton.accessibilityLabel = NSLocalizedString("timeline.composer.publish", comment: "")
        publishButton.addTarget(self, action: #selector(didTapPublish), for: .touchUpInside)
        publishButton.bearyAddPressFeedback()
        publishButton.isHidden = true
        let topRow = UIStackView(arrangedSubviews: [boxView, publishButton])
        topRow.translatesAutoresizingMaskIntoConstraints = false
        topRow.axis = .horizontal
        topRow.spacing = BearySpace.sm
        topRow.alignment = .bottom
        NSLayoutConstraint.activate([
            publishButton.widthAnchor.constraint(equalToConstant: 44),
            publishButton.heightAnchor.constraint(equalToConstant: Self.minTextHeight),
        ])
        updatePublishButton()

        let stack = UIStackView(arrangedSubviews: [topRow, chipsScrollView])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = BearySpace.sm
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        updatePlaceholder()
    }

    // MARK: - 选中日同步（VC 调）

    /// 选中日变化时同步提示语与可写态（未来日锁住写不了）；日期行已删，
    /// 日期只在当日面板组头出现。
    func updateDay(selectedDayKey: String?, hasEntries: Bool, isFuture: Bool) {
        if Self.currentDraftAccountId() != draftAccountId || selectedDayKey != self.selectedDayKey {
            // 换日／换号：当前文字先存回它所属的账号＋日（须在切账号前），
            // 再载新日草稿，不把这一天的文字带到另一天发布（opt-A11）。
            saveCurrentDraft()
            syncDraftAccount()
            self.selectedDayKey = selectedDayKey
            loadDraftForCurrentDay()
        }
        self.dayHasEntries = hasEntries
        self.isFutureDay = isFuture
        textView.isEditable = !isFuture
        if isFuture {
            textView.resignFirstResponder()
        }
        updatePlaceholder()
        updatePublishButton()
        updateTextViewHeight()
    }

    /// 账号变化（登录／退出／切号，VC handleUserChanged 转调）：旧账号
    /// 草稿存回旧账号，框里换成新账号同一天的草稿，不串号露字。
    func handleAccountChanged() {
        guard Self.currentDraftAccountId() != draftAccountId else { return }
        saveCurrentDraft()
        syncDraftAccount()
        loadDraftForCurrentDay()
        updatePlaceholder()
        updatePublishButton()
        updateTextViewHeight()
    }

    /// 草稿归属账号：登录态取用户 id；游客取 -1 桶（与本地发布同口径）；
    /// 身份未证实（authUnknown）不认游客桶，返回 nil 时只走内存隔离、
    /// 不落盘，避免把登录用户的字写进游客草稿。
    private static func currentDraftAccountId() -> Int? {
        if let userId = SessionManager.shared.currentUser?.id { return userId }
        return SessionManager.shared.authUnknown ? nil : -1
    }

    /// 同步草稿账号；变化时先把内存草稿表切到新账号（旧表已在
    /// saveCurrentDraft 时落盘）。返回账号是否变化。
    @discardableResult
    private func syncDraftAccount() -> Bool {
        let accountId = Self.currentDraftAccountId()
        guard accountId != draftAccountId else { return false }
        draftAccountId = accountId
        return true
    }

    private func ensureDraftsLoaded() {
        guard draftsLoadedForAccountId != draftAccountId else { return }
        let previousAccountId = draftsLoadedForAccountId
        draftsLoadedForAccountId = draftAccountId
        // 身份未证实期间只存内存；证实后把内存草稿并入该账号（文件里
        // 已有同日草稿时以文件为准）。真换号（旧账号非 nil）不并，
        // 防旧账号文字串进新账号。
        let memoryDrafts = previousAccountId == nil ? draftsByDay : [:]
        draftsByDay = [:]
        if let accountId = draftAccountId,
           let url = Self.draftFileURL(accountId: accountId),
           let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
            draftsByDay = decoded
        }
        for (dayKey, text) in memoryDrafts where draftsByDay[dayKey] == nil {
            draftsByDay[dayKey] = text
        }
    }

    /// 直接删某账号文件里某天的草稿（不经内存表，发布在途换号时用）。
    private static func removePersistedDraft(dayKey: String, accountId: Int) {
        guard let url = draftFileURL(accountId: accountId),
              let data = try? Data(contentsOf: url),
              var decoded = try? JSONDecoder().decode([String: String].self, from: data) else { return }
        decoded.removeValue(forKey: dayKey)
        if let encoded = try? JSONEncoder().encode(decoded) {
            try? encoded.write(to: url, options: .atomic)
        }
    }

    private func persistDrafts() {
        guard let accountId = draftAccountId,
              let url = Self.draftFileURL(accountId: accountId),
              let data = try? JSONEncoder().encode(draftsByDay) else { return }
        try? data.write(to: url, options: .atomic)
    }

    private static func draftFileURL(accountId: Int) -> URL? {
        guard let base = FileManager.appSupportDirectory else { return nil }
        if !FileManager.default.fileExists(atPath: base.path) {
            try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true, attributes: nil)
        }
        return base.appendingPathComponent("beary_inline_draft_\(accountId).json")
    }

    /// 当前框里文字存回所属日（空字即删该日草稿）；账号未定或未选日
    /// 时不落盘。注意换号路径须在 syncDraftAccount 前调用本函数存旧号，
    /// 见 handleAccountChanged／updateDay 的调用顺序说明。
    private func saveCurrentDraft() {
        guard let dayKey = selectedDayKey else { return }
        ensureDraftsLoaded()
        let text = textView.text ?? ""
        if text.isEmpty {
            draftsByDay.removeValue(forKey: dayKey)
        } else {
            draftsByDay[dayKey] = text
        }
        persistDrafts()
    }

    private func loadDraftForCurrentDay() {
        ensureDraftsLoaded()
        textView.text = selectedDayKey.flatMap { draftsByDay[$0] } ?? ""
    }

    /// 发布成功收尾（VC 调）：发布那天仍是当前日且框里仍是发布快照时
    /// 整框 reset；已换到别的日时只删发布那天的草稿，不动当前框。
    func handlePublishSuccess(dayKey: String?, accountId: Int?, publishedFingerprint: BearyInlineComposerPublishGate.Fingerprint) {
        // 发布在途换了号：只删发布账号那天的草稿，不碰当前账号的框与草稿。
        if accountId != draftAccountId {
            if let dayKey = dayKey, let accountId = accountId {
                Self.removePersistedDraft(dayKey: dayKey, accountId: accountId)
            }
            return
        }
        if dayKey == selectedDayKey {
            if BearyInlineComposerPublishGate.shouldClearComposer(
                current: currentFingerprint, published: publishedFingerprint) {
                reset()
            }
            return
        }
        guard let dayKey = dayKey else { return }
        ensureDraftsLoaded()
        draftsByDay.removeValue(forKey: dayKey)
        persistDrafts()
    }

    private func parsedSelectedDay() -> (year: Int, month: Int, day: Int)? {
        guard let key = selectedDayKey else { return nil }
        let parts = key.split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]) else { return nil }
        return (year, month, day)
    }

    /// 提示语随那天变：未来日锁住；那天已有日记提示再补一笔；今天没写
    /// 「今天还没写日记哦」；过去某天没写「这天还没写，补一篇日记？」。
    private func updatePlaceholder() {
        if isFutureDay {
            placeholderLabel.text = NSLocalizedString("timeline.composer.placeholder_future", comment: "")
        } else if dayHasEntries {
            placeholderLabel.text = NSLocalizedString("timeline.composer.placeholder_add", comment: "")
        } else if let today = BearyBeijingDay.todayComponents(),
                  let day = parsedSelectedDay(),
                  today.year == day.year && today.month == day.month && today.day == day.day {
            placeholderLabel.text = NSLocalizedString("timeline.composer.placeholder_empty_today", comment: "")
        } else {
            placeholderLabel.text = NSLocalizedString("timeline.composer.placeholder_empty_day", comment: "")
        }
        placeholderLabel.isHidden = !textView.text.isEmpty
        // 读屏：输入框恒有名（写一笔）；提示随状态走——未来日说明锁住
        // 的原因、游客说明保存在本机、其余用当前占位语。未来日同时标
        // notEnabled，读屏能听出这天写不了（isEditable=false 本身不播报）。
        if isFutureDay {
            textView.accessibilityHint = placeholderLabel.text
            textView.accessibilityTraits.insert(.notEnabled)
        } else {
            textView.accessibilityTraits.remove(.notEnabled)
            textView.accessibilityHint = Self.currentDraftAccountId() == -1
                ? NSLocalizedString("timeline.composer.accessibility_hint_guest", comment: "")
                : placeholderLabel.text
        }
    }

    // MARK: - 发布

    /// 有可发布内容（字／图）：显隐发布钮的依据，与发布在途无关——
    /// 发布中文字仍在，钮留着（灰色、点按由 canPublish 守门）。
    private var hasPublishableContent: Bool {
        if !textView.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        return !imageItems.isEmpty
    }

    private var canPublish: Bool {
        if isPublishing { return false }
        return hasPublishableContent
    }

    private func updatePublishButton() {
        let enabled = canPublish
        publishButton.isEnabled = enabled
        // 图标钮：平时墨色，发布在途灰色（点按由 canPublish 守门）。
        publishButton.tintColor = enabled ? BearyColors.ink : BearyColors.gray
        // 2026-12-06 Li 定：发布钮默认不显示；有内容（字／图）才在输入框
        // 右侧出现、挤占输入框，内容清空即消失、输入框恢复满宽。UIStackView
        // 把 isHidden 的子视图移出布局，与 #3061 评论发送钮同款。
        let shouldShow = hasPublishableContent
        guard publishButton.isHidden == shouldShow else { return }
        publishButton.isHidden = !shouldShow
        // HIG：减弱动效开启时不做位置过渡，直接落位（本文件多处同款口径）。
        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : BearyMotion.micro, animations: {
            self.layoutIfNeeded()
        }) { [weak self] _ in
            self?.updateTextViewHeight()
            self?.onHeightChanged?()
        }
        // 布局已在动画块里跑完，输入框已是新宽，先同步量一次高
        // （多行文字收窄后可能多折一行），动画收尾再量一次。
        updateTextViewHeight()
    }

    @objc private func didTapPublish() {
        guard canPublish else { return }
        let text = textView.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let draft = BearyInlineComposerDraft(
            text: text,
            dayKey: selectedDayKey,
            accountId: draftAccountId,
            clientReq: publishGate.clientReq(for: currentFingerprint) { BearyDraftStore.newClientReq() },
            images: imageItems.map { BearyPublishImage(localFile: $0.localFile, serverKey: nil, liveVideoKey: nil, liveVideoFile: nil, liveVideoData: nil) },
            imageLocalFiles: imageItems.map { $0.localFile },
            quoteId: selectedQuote?.id,
            tags: selectedTags,
            location: selectedLocation
        )
        isPublishing = true
        guard let onPublish = onPublish else {
            // 无交接方时不留发布中灰态（正常接线下不会走到）。
            isPublishing = publishGate.isPublishing
            return
        }
        onPublish(draft)
    }

    /// 发布成功后 VC 调（仅当前内容仍与发布快照一致时，见
    /// publishInlineComposer 的指纹判定）：清空全部内容，恢复闲置态。
    /// 在途标记按门集合走：另有任务在途时不清其发布中状态。
    func reset() {
        publishGate.clearPendingClientReq()
        textView.text = ""
        saveCurrentDraft()
        imageItems = []
        gifKeys = []
        selectedLocation = nil
        selectedTags = []
        selectedQuote = nil
        isPublishing = publishGate.isPublishing
        textView.resignFirstResponder()
        focusedBackgroundView.alpha = 0
        rebuildChips()
        updatePlaceholder()
        updatePublishButton()
        updateTextViewHeight()
        onHeightChanged?()
    }

    // MARK: - UITextViewDelegate

    func textViewShouldBeginEditing(_ textView: UITextView) -> Bool {
        // 游客可直接输入（片1）：发布落本地 -1 桶，不弹登录。
        // 未来日锁定走 updateDay 的 isEditable，不在此拦。
        return true
    }

    func textViewDidBeginEditing(_ textView: UITextView) {
        composerFocused = true
        UIView.animate(withDuration: BearyMotion.micro, animations: {
            self.focusedBackgroundView.alpha = 1
        })
        onFocusChanged?(true)
        onHeightChanged?()
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        composerFocused = false
        // 发布钮显隐由内容驱动（updatePublishButton），失焦不另行收起。
        UIView.animate(withDuration: BearyMotion.micro, animations: {
            self.focusedBackgroundView.alpha = 0
        })
        onFocusChanged?(false)
        onHeightChanged?()
    }

    func textViewDidChange(_ textView: UITextView) {
        // opt-A11：每改一字即落盘当前日草稿，杀进程不丢。
        saveCurrentDraft()
        updatePlaceholder()
        updatePublishButton()
        updateTextViewHeight()
    }

    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        // 粘贴图片拦截（同 #2090 口径）："图片请用图片按钮添加"。
        // 图片粘贴以附件字符 U+FFFC 进来；纯文字粘贴不受影响。
        if text.contains("\u{FFFC}") {
            onToast?(NSLocalizedString("composer.paste_image_use_button", comment: ""))
            return false
        }
        return true
    }

    private func updateTextViewHeight() {
        guard textView.bounds.width > 0 else { return }
        textView.isScrollEnabled = false
        let fitting = textView.sizeThatFits(CGSize(width: textView.bounds.width, height: .greatestFiniteMagnitude))
        let target = min(max(fitting.height, Self.minTextHeight), Self.maxTextHeight)
        textView.isScrollEnabled = fitting.height > Self.maxTextHeight
        guard let constraint = textViewHeightConstraint, abs(constraint.constant - target) > 0.5 else { return }
        constraint.constant = target
        onHeightChanged?()
    }

    private func insertTextAtCursor(_ text: String) {
        if !textView.isFirstResponder {
            textView.becomeFirstResponder()
        }
        textView.insertText(text)
    }


    // MARK: - chips 行

    private func rebuildChips() {
        for view in chipsStack.arrangedSubviews {
            chipsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        for (index, item) in imageItems.enumerated() {
            chipsStack.addArrangedSubview(makeImageChip(item: item, index: index))
        }
        if let location = selectedLocation, !(location.name ?? "").isEmpty {
            chipsStack.addArrangedSubview(makeTextChip(title: location.name ?? "", action: #selector(didTapClearLocationChip)))
        }
        for (index, tag) in selectedTags.enumerated() {
            let chip = makeTextChip(title: "#\(tag)", action: #selector(didTapRemoveTagChip(_:)))
            chip.tag = index
            chipsStack.addArrangedSubview(chip)
        }
        if let quote = selectedQuote {
            let title = (quote.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let label = title.isEmpty ? NSLocalizedString("timeline.quote.quoted", comment: "") : String(format: NSLocalizedString("timeline.quote.with_title", comment: ""), title)
            chipsStack.addArrangedSubview(makeTextChip(title: label, action: #selector(didTapClearQuoteChip)))
        }
        chipsScrollView.isHidden = chipsStack.arrangedSubviews.isEmpty
    }

    private func makeImageChip(item: (localFile: String, image: UIImage), index: Int) -> UIView {
        let container = UIView()
        container.translatesAutoresizingMaskIntoConstraints = false
        let imageView = UIImageView(image: item.image)
        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.layer.cornerRadius = 8
        container.addSubview(imageView)
        let deleteButton = UIButton(type: .system)
        let deleteButtonHeight: CGFloat = 20
        deleteButton.translatesAutoresizingMaskIntoConstraints = false
        deleteButton.setImage(BearyIconImages.image(named: "icon_close", pointSize: 12), for: .normal)
        deleteButton.tintColor = BearyColors.gray
        deleteButton.backgroundColor = BearyColors.surface1
        deleteButton.layer.cornerRadius = deleteButtonHeight / 2
        deleteButton.accessibilityLabel = NSLocalizedString("timeline.image.delete", comment: "")
        deleteButton.tag = index
        deleteButton.addTarget(self, action: #selector(didTapRemoveImageChip(_:)), for: .touchUpInside)
        container.addSubview(deleteButton)
        NSLayoutConstraint.activate([
            container.widthAnchor.constraint(equalToConstant: 48),
            container.heightAnchor.constraint(equalToConstant: 48),
            imageView.topAnchor.constraint(equalTo: container.topAnchor),
            imageView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            imageView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            deleteButton.widthAnchor.constraint(equalToConstant: 20),
            deleteButton.heightAnchor.constraint(equalToConstant: deleteButtonHeight),
            deleteButton.topAnchor.constraint(equalTo: container.topAnchor, constant: -4),
            deleteButton.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: 4),
        ])
        return container
    }

    private func makeTextChip(title: String, action: Selector) -> UIButton {
        let chip = UIButton(type: .system)
        chip.translatesAutoresizingMaskIntoConstraints = false
        chip.setTitle(String(format: NSLocalizedString("timeline.chip.title_format", comment: ""), title), for: .normal)
        chip.titleLabel?.font = BearyDynamicType.secondaryFont()
        chip.titleLabel?.adjustsFontForContentSizeCategory = true
        chip.setTitleColor(BearyColors.ink, for: .normal)
        chip.backgroundColor = BearyColors.surface2
        chip.layer.cornerRadius = BearyCorners.single
        chip.contentEdgeInsets = UIEdgeInsets(top: 0, left: 10, bottom: 0, right: 10) // beary-lint: allow
        chip.addTarget(self, action: action, for: .touchUpInside)
        NSLayoutConstraint.activate([
            chip.heightAnchor.constraint(equalToConstant: 24),
        ])
        return chip
    }

    @objc private func didTapRemoveImageChip(_ sender: UIButton) {
        guard sender.tag < imageItems.count else { return }
        imageItems.remove(at: sender.tag)
        rebuildChips()
        updatePublishButton()
        onHeightChanged?()
    }

    @objc private func didTapClearLocationChip() {
        selectedLocation = nil
        rebuildChips()
        onHeightChanged?()
    }

    @objc private func didTapRemoveTagChip(_ sender: UIButton) {
        guard sender.tag < selectedTags.count else { return }
        selectedTags.remove(at: sender.tag)
        rebuildChips()
        onHeightChanged?()
    }


    @objc private func didTapClearQuoteChip() {
        selectedQuote = nil
        rebuildChips()
        onHeightChanged?()
    }
}
