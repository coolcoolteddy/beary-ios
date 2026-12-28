import UIKit
import MessageUI
import PhotosUI
import UniformTypeIdentifiers

// ===== 反馈与改进（2026-10-28 反馈 v3，路线 A：不做后端，走邮件附件）=====
// 界面按 v4 预览（与 v3 差异仅底部）：子页全屏 modal + fadeRise，左上文字
// 「关闭」15pt 墨字、标题 17；顶部状态行「反馈数据已准备就绪」+ beary 绿勾；
// 主路径自上而下连续：问题描述区（系统 UISegmentedControl 问题反馈 /
// 优化建议，选中段墨底 + 反色字，既定样式，不自造分段控件）+ 编辑器正文
// 同款 UITextView → 图片或视频（可选，最多 5 个）添加卡（手绘 icon_image）
// → 墨底主钮「撰写反馈邮件」＋钮旁附件说明；设备信息卡 5 行与分享诊断
// 日志／仅发送日志收进提交钮下方的「诊断信息」折叠（默认收起，点按展开，
// 展开动效走局部状态 0.18s、箭头旋转指示，设置页折叠同款）；发送说明收进
// 提交提示旁的帮助入口（info 图标，点按底部弹窗展示，不常驻页底）。
// 组件规矩（2026-10-28 Li 定，长期有效）：组件一律走 iOS 系统组件
// （UIButton / UITextView / PHPicker / MFMailCompose / UIActivityViewController），
// 图标只用手绘官方包（icon_image、icon_share 均取 89 包 xcassets；资产缺失时
// 只显示文字，不自绘、不混 SF Symbol 做主图标，系统组件自带的除外）。
// 部署目标 iOS 15.0、Swift 5.0：只用闭包回调，不用 async/await，不用 if-let 简写。

// MARK: - 设备信息（卡片 5 行与邮件正文同值；2026-12-20 收紧：不带精确型号与电量，
// 只留系统／App 版本与内存／磁盘。反馈包是另一条路径，见 BearyFeedbackPackage 白名单）

enum BearyFeedbackDeviceInfo {
    static func rows() -> [(key: String, value: String)] {
        let device = UIDevice.current
        let memoryText = String(format: "%.2f GB", Double(ProcessInfo.processInfo.physicalMemory) / 1_000_000_000.0)
        let diskText: String
        if let attrs = try? FileManager.default.attributesOfFileSystem(forPath: NSHomeDirectory()),
           let free = attrs[.systemFreeSize] as? NSNumber {
            diskText = String(format: "%.1f GB", free.doubleValue / 1_000_000_000.0)
        } else {
            diskText = NSLocalizedString("feedback.unknown", comment: "")
        }
        let appVersionShort = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "–"
        let appVersionBuild = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "–"
        // 补缺 P3-34：设备信息补构建号（设置页脚注同款两值）；补缺 P3-35：设备名称行删除（用户自定名称进附件属隐私）。
        let appVersion = String(format: NSLocalizedString("feedback.app_version_format", comment: ""), appVersionShort, appVersionBuild)
        return [
            (NSLocalizedString("feedback.system_name", comment: ""), device.systemName),
            (NSLocalizedString("feedback.system_version", comment: ""), device.systemVersion),
            (NSLocalizedString("feedback.app_version", comment: ""), appVersion),
            (NSLocalizedString("feedback.total_memory", comment: ""), memoryText),
            (NSLocalizedString("feedback.free_disk_space", comment: ""), diskText),
        ]
    }

    static func text() -> String {
        return rows().map { "\($0.key)：\($0.value)" }.joined(separator: "\n")
    }

}

// MARK: - 最小 zip（stored 条目，不引新依赖）

/// zip 选择（2026-10-28 汇报用）：工程已有 SPM 但只接了 Lottie；为这一个
/// 功能新增 ZIPFoundation 远端依赖会给每次 CI 构建加一次远端拉取与版本解析，
/// 且 zip 内容很小（日志上限 1MB + 设备信息 + 诊断日志 200 行），stored 条目
/// 足够；故不用 Compression 的 deflate（ZIP 要 raw deflate，Compression 给的
/// 是 zlib 包裹格式，剥头剥尾易碎），也不引新库，手写 stored zip（本地头 +
/// 中央目录 + 结束记录，CRC32 表驱动，ASCII 文件名，macOS 解包器可读）。
enum BearyZipBuilder {
    private static let crcTable: [UInt32] = {
        var table = [UInt32](repeating: 0, count: 256)
        for i in 0..<256 {
            var c = UInt32(i)
            for _ in 0..<8 {
                if c & 1 != 0 {
                    c = 0xEDB88320 ^ (c >> 1)
                } else {
                    c = c >> 1
                }
            }
            table[i] = c
        }
        return table
    }()

    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        for byte in data {
            crc = crcTable[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
        }
        return crc ^ 0xFFFFFFFF
    }

    private static func append16(_ value: UInt16, to data: inout Data) {
        var v = value.littleEndian
        withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
    }

    private static func append32(_ value: UInt32, to data: inout Data) {
        var v = value.littleEndian
        withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
    }

    /// files：(文件名，内容)。文件名须 ASCII 且单文件 < 4GB（日志包远小于此）。
    static func build(files: [(name: String, data: Data)]) -> Data? {
        guard files.count < 65536 else { return nil }
        var out = Data()
        var central = Data()
        var offset: UInt32 = 0
        for file in files {
            guard let nameData = file.name.data(using: .utf8),
                  nameData.count < 65536,
                  file.data.count <= Int(UInt32.max) else { return nil }
            let crc = crc32(file.data)
            let size = UInt32(file.data.count)
            var local = Data()
            append32(0x04034b50, to: &local)
            append16(20, to: &local)
            append16(0, to: &local)
            append16(0, to: &local)
            append16(0, to: &local)
            append16(0, to: &local)
            append32(crc, to: &local)
            append32(size, to: &local)
            append32(size, to: &local)
            append16(UInt16(nameData.count), to: &local)
            append16(0, to: &local)
            local.append(nameData)
            local.append(file.data)
            append32(0x02014b50, to: &central)
            append16(20, to: &central)
            append16(20, to: &central)
            append16(0, to: &central)
            append16(0, to: &central)
            append16(0, to: &central)
            append16(0, to: &central)
            append32(crc, to: &central)
            append32(size, to: &central)
            append32(size, to: &central)
            append16(UInt16(nameData.count), to: &central)
            append16(0, to: &central)
            append16(0, to: &central)
            append16(0, to: &central)
            append16(0, to: &central)
            append32(0, to: &central)
            append32(offset, to: &central)
            central.append(nameData)
            out.append(local)
            offset += UInt32(local.count)
        }
        let centralSize = UInt32(central.count)
        let centralOffset = offset
        out.append(central)
        append32(0x06054b50, to: &out)
        append16(0, to: &out)
        append16(0, to: &out)
        append16(UInt16(files.count), to: &out)
        append16(UInt16(files.count), to: &out)
        append32(centralSize, to: &out)
        append32(centralOffset, to: &out)
        append16(0, to: &out)
        return out
    }
}

// MARK: - 反馈页

final class BearyFeedbackViewController: UIViewController, UITextViewDelegate, PHPickerViewControllerDelegate, MFMailComposeViewControllerDelegate {

    private enum PendingMailKind {
        case submit
        case logOnly
    }

    private struct Attachment {
        let data: Data
        let mimeType: String
        let fileName: String
    }

    private typealias ExportAuthority = BearyFeedbackExportAuthority

    private struct FeedbackSnapshot {
        let body: String
        /// 正文末尾的非敏感上下文行（版本+构建／系统／机型类别），
        /// 与用户正文分开冻结：无邮箱分享的「正文未被改」校验仍只
        /// 比 body，出口拼装统一走 outgoingBody。
        let contextLine: String
        let subjectPrefix: String
        let attachments: [Attachment]
        let attachmentGeneration: Int

        var outgoingBody: String { body + "\n\n" + contextLine }
    }

    private func currentFeedbackOwner() -> ExportAuthority.Owner {
        ExportAuthority.Owner(accountId: SessionManager.shared.currentUser?.id,
            sessionGeneration: SessionManager.shared.currentSessionGeneration,
            authEpoch: BearyAPI.shared.authEpoch) // local-first: allow read-only local auth epoch; no request
    }

    private var delivery = ExportAuthority()
    private var renderedOrdinaryOutlet: ExportAuthority.Outlet?
    private var presentedMailReceipt: ExportAuthority.Receipt?

    private var deliveryPresenterAvailable: Bool {
        viewIfLoaded?.window != nil && presentedViewController == nil
            && !isBeingDismissed && !isMovingFromParent
    }

    /// 预填（导入适配联系入口）：类型与正文开页即填好，用户补名字就能发。
    private let prefillText: String?
    private let prefillIsSuggestion: Bool

    init(prefillText: String? = nil, isSuggestion: Bool = false) {
        self.prefillText = prefillText
        self.prefillIsSuggestion = isSuggestion
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        self.prefillText = nil
        self.prefillIsSuggestion = false
        super.init(coder: coder)
    }

    private let scrollView = UIScrollView()
    private let contentStack = UIStackView()
    /// 116 子页空白守卫（同 BearySettingsSubpages.swift 守卫说明）。
    private let subpageLayoutGuard = BearySubpageLayoutGuard()
    private var topBarView: UIView?
    /// 审计五轮第 1 项（R2）：821 断点——600 上限只在宽屏激活，窄屏靠 750 等式取全宽减 32。
    private var contentWidthCap: NSLayoutConstraint?
    private var feedbackColumnIsWide = false
    private let statusLabel = UILabel()
    private let statusBadge = UIView()
    // 审查批3条62：视觉保系统分段器现行（与 Plus pill 分段统一待预览），只换 Hit44 版扩热区到 44。
    private let typeSegmented = BearyHit44SegmentedControl(items: [NSLocalizedString("feedback.type_problem", comment: ""), NSLocalizedString("feedback.type_suggestion", comment: "")])
    private let textView = UITextView()
    private let placeholderLabel = UILabel()
    private let attachLabelButton = UIButton(type: .custom)
    // B6 附件读取进度（原位、附件卡内）：转圈 +「正在读取 N 个附件」，
    // 初始隐藏且高度约束为 0，不占卡片高度。
    private let attachProgressSpinner = UIActivityIndicatorView(style: .medium)
    private let attachProgressLabel = UILabel()
    private let attachProgressRow = UIStackView()
    private var attachProgressHeight: NSLayoutConstraint?
    private var attachProgressTopConstraint: NSLayoutConstraint?
    // Hit44：行高由左钮 44 钉死、居中对齐，清除钮纵向扩区恰填满行高；横向各扩约 7，不及左间距 8 与右 inset 14，不抢左钮热区。
    private let attachClearButton = BearyHit44Button(type: .system)
    private let submitButton = BearyButton.make(style: .primaryPill(.ink), title: NSLocalizedString("feedback.compose_email", comment: ""))
    private let submitHintLabel = UILabel()
    private let shareButton = BearyButton.make(style: .secondaryOutline(.regular), title: NSLocalizedString("feedback.share_diagnostics", comment: ""))
    private let logOnlyButton = BearyButton.make(style: .secondaryOutline(.regular), title: NSLocalizedString("feedback.send_log_only", comment: ""))
    /// 「诊断信息」折叠（任务 8）：设备信息与日志操作收进提交钮下方的可展开
    /// 区，默认收起；标题行 + 体栈，设置页折叠同款（icon_chevron_down 16 灰、
    /// 展开动效走局部状态 0.18s、箭头旋转 π）。
    private let diagnosticsHeaderButton = UIButton(type: .custom)
    private let diagnosticsChevron = UIImageView()
    private let diagnosticsBodyStack = UIStackView()
    private var diagnosticsExpanded = false

    private var attachments: [Attachment] = []
    /// 审计反馈清除回填：附件选择代次。每轮选择占一个代次，清除或重选时
    /// 代次 +1 使旧轮在途读取失效，旧轮完成时直接丢弃（审计 N5：读取已改
    /// 串行链式，旧轮完成回调到达时同样直接丢弃）。
    private var attachmentGeneration = 0
    /// B6 当前批次读取态：true = 本批附件还在读取，邮件生成暂缓；
    /// total/done 为本批总数与已完成数（成功与失败都算完成）。
    private var attachmentReading = false
    private var attachmentReadingTotal = 0
    private var attachmentReadingDone = 0
    /// 审计 N5 预算（Li 定 50MB）：本轮新选附件累计字节上限。超限项跳过不读／
    /// 不存，已选的不动；单视频 50MiB 上限（P2-26）不动，另行先查。
    private static let feedbackAttachmentBatchBudgetBytes = 50 * 1024 * 1024
    /// 审计 N5：本代次在途附件读取的 Progress。重选/清除时 cancel() 它们，
    /// 使失效批次的读取尽早停下，而不只是等回调跑完再丢弃结果。
    /// Progress.cancel() 是否真能中断 NSItemProvider 的底层读取需真机验证，
    /// 回调内的代次检查仍作第二道防线。
    private var attachmentLoadProgresses: [(generation: Int, progress: Progress)] = []
    private let attachmentLoadLock = NSLock()
    private var zipReceipt: ExportAuthority.Receipt?
    private var zipReady = false
    /// 审计反馈分享防重：zip 生成进行中标记与排队回调。ensureZip 已在途时
    /// 后续调用只排队、不另起生成任务，生成完成时按序回放同一结果。
    private var zipInFlight = false
    private var pendingZipCompletions: [(Bool) -> Void] = []
    private var pendingMailKind: PendingMailKind = .submit

    private static let recipient = "hi@teddyhn.com"
    /// GAP G-M2：一句讲一件事，措辞按 GAP 报告改写（原长句拆三行短句）。
    private static let sendHelpText = NSLocalizedString("feedback.send_help", comment: "")
    private static let descriptionPlaceholder = NSLocalizedString("feedback.description_placeholder", comment: "")

    /// 状态文案变化只淡入文字；徽标的显隐、透明度和栈布局交给
    /// BearyMotion 的单一状态机，重复渲染不重播。
    private func setStatusTextFaded(_ text: String) {
        BearyLabelFade.setText(text, on: statusLabel, duration: BearyMotion.micro)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = BearyColors.bg
        BearyAppLog.event("feedback open")
        buildChrome()
        buildContent()
        if prefillIsSuggestion {
            typeSegmented.selectedSegmentIndex = 1
        }
        if let prefillText = prefillText, !prefillText.isEmpty {
            textView.text = prefillText
            placeholderLabel.isHidden = true
        }
        updateSubmitEnabled()
        refreshAttachUI()
        // r24-#6：首次生成统一走 ensureZip，与显式诊断操作按需生成共享同一
        // 在途标记 zipInFlight；在途时点分享只排队，不另起重复生成。
        // ensureZip 回调内已更新 zipReceipt / zipReady 与状态文案（含失败态），
        // 与此前直接调 generateZip 的终态一致。
        ensureZip { _ in }
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardWillShow(_:)), name: UIResponder.keyboardWillShowNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardWillShow(_:)), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardWillHide(_:)), name: UIResponder.keyboardWillHideNotification, object: nil)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        cancelInFlightAttachmentLoads()
        cleanupZip()
    }

    /// 审计 N5：保存一项附件读取的 Progress，供重选/清除时取消。
    private func trackAttachmentLoad(_ progress: Progress, generation: Int) {
        attachmentLoadLock.lock()
        attachmentLoadProgresses.append((generation: generation, progress: progress))
        attachmentLoadLock.unlock()
    }

    /// 审计 N5：清掉指定代次已完成的读取记录（只清该代次，不碰新代次）。
    private func clearTrackedAttachmentLoads(for generation: Int) {
        attachmentLoadLock.lock()
        attachmentLoadProgresses.removeAll { $0.generation == generation }
        attachmentLoadLock.unlock()
    }

    /// 审计 N5：取消全部在途附件读取（重选/清除/页面释放时调用）。
    private func cancelInFlightAttachmentLoads() {
        attachmentLoadLock.lock()
        let progresses = attachmentLoadProgresses
        attachmentLoadProgresses = []
        attachmentLoadLock.unlock()
        progresses.forEach { $0.progress.cancel() }
    }

    /// 审计 16 项第 3 项：大小未知时的有上限读取——最多读 maxBytes 字节，
    /// 不把整文件读进内存；调用方以“读满上限”判定文件超出剩余预算。
    private static func boundedData(contentsOf url: URL, maxBytes: Int) -> Data? {
        guard maxBytes > 0, let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        return handle.readData(ofLength: maxBytes)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        subpageLayoutGuard.resetForAppearance()
        // 邮箱配置可能在切出期间改动，回前台重算动态提示。
        refreshSubmitHint()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // 审计五轮第 1 项（R2）：821 断点——仅 iPad 且宽 ≥821 时内容列 600 居中，
        // 其余（iPhone 横屏 932/852pt 也 ≥821）走全宽减 32；600 上限只在宽屏激活
        // （窄屏 750 等式已定宽，旧常驻上限会把 820 宽压成 600）。
        // 顶栏已换共用件 BearyTopBar（全宽，见 buildChrome），不再跟内容列
        // 一起居中收窄，返回钮左缘由屏左 32 变 16（预期效果）。
        // 状态不变不开关，避免布局循环（详情页同款）。
        let wide = BearyDesktop.isWide(view.bounds.width)
        if wide != feedbackColumnIsWide {
            feedbackColumnIsWide = wide
            contentWidthCap?.isActive = wide
        }
        subpageLayoutGuard.applyIfNeeded(page: "反馈与改进", view: view, topView: topBarView, contentViews: [scrollView, contentStack], presentation: "fullScreen+fadeRise")
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // 117 终态偏离兜底：动画结束后的最终帧再校一次。
        subpageLayoutGuard.applyAfterAppearance(page: "反馈与改进", view: view, topView: topBarView, contentViews: [scrollView, contentStack], presentation: "fullScreen+fadeRise")
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        // 审计五轮第 1 项（R9 残余）：字号档变了重设分段器 attributes——setTitleTextAttributes
        // 里的字体只在赋值时解析一次，不跟随 Dynamic Type（搜索框同款，见 #1301）。
        if previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            typeSegmented.setTitleTextAttributes([.font: BearyDynamicType.secondaryFont()], for: .normal)
            typeSegmented.setTitleTextAttributes([.font: BearyDynamicType.smallSemiboldFont(), .foregroundColor: BearyColors.bg], for: .selected)
        }
    }

    // MARK: - 顶栏（共用件 BearyTopBar：内容等式栏高、返回＋标题；全宽，
    // 返回钮左缘屏左 16，原居中列顶栏是屏左 32）

    private func buildChrome() {
        // 共用件 BearyTopBar：栏高内容等式（常规 60）——件内 60 等式关掉，
        // 改走 BearySubpageTopBarHeight（见下）。
        let topBar = BearyTopBar(title: NSLocalizedString("feedback.title", comment: ""), onBack: { [weak self] in
            self?.closeTapped()
        })
        topBar.heightConstraint.isActive = false
        view.addSubview(topBar)
        topBarView = topBar
        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            topBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ] + BearySubpageTopBarHeight.constraints(for: topBar, titleLabel: topBar.titleLabel))

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        // 116 后扫查：与广场/个人页同口径——关掉 delaysContentTouches，滚动容器里的点按立即响应，不等滚动判定。
        scrollView.delaysContentTouches = false
        scrollView.keyboardDismissMode = .interactive
        view.bearyInstallTapToDismissKeyboard()
        view.addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
        ])
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.axis = .vertical
        contentStack.spacing = 0
        contentStack.alignment = .fill
        scrollView.addSubview(contentStack)
        // 审计五轮第 1 项（R2）：iPad 600 居中（详情页同款，含 999 宽度等式钉常态宽防压塌，750 与标签压缩阻力同级；
        // 600 上限只在宽屏激活，见 viewDidLayoutSubviews）。
        let contentWidthEquality = contentStack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -32)
        contentWidthEquality.priority = UILayoutPriority(999)
        contentWidthCap = contentStack.widthAnchor.constraint(lessThanOrEqualToConstant: BearyDesktop.columnWidth)
        contentWidthCap?.isActive = false
        NSLayoutConstraint.activate([
            // 2026-12-14 键盘批：内容钉 contentLayoutGuide 等价收口，数值不变。
            contentStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 12),
            contentStack.centerXAnchor.constraint(equalTo: scrollView.frameLayoutGuide.centerXAnchor),
            contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: scrollView.frameLayoutGuide.leadingAnchor, constant: 16),
            contentStack.trailingAnchor.constraint(lessThanOrEqualTo: scrollView.frameLayoutGuide.trailingAnchor, constant: -16),
            contentStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -20),
            contentWidthEquality,
        ])
    }

    // MARK: - 内容（自上而下：状态卡 → 描述 → 附件 → 提交 → 「诊断信息」折叠）

    private func buildContent() {
        let statusCard = BearySettingsUI.makeCardView()
        let statusRow = UIStackView()
        statusRow.translatesAutoresizingMaskIntoConstraints = false
        statusRow.axis = .horizontal
        statusRow.alignment = .center
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 16, weight: .medium))
        statusLabel.adjustsFontForContentSizeCategory = true
        statusLabel.textColor = BearyColors.ink
        statusLabel.text = NSLocalizedString("feedback.preparing", comment: "")
        // 补缺 P3-34：绿勾走官方包 icon_check，不用“✓”文本。
        let badgeCheck = UIImageView(image: BearyIconImages.image(named: "icon_check", pointSize: 16))
        badgeCheck.translatesAutoresizingMaskIntoConstraints = false
        // 绿底压暗 #1F9D63（unslop 28），深浅同值；勾固定深墨 onBrand（不用 ink：深色下 ink 变近白，白勾/绿底仅约 3.5:1；黑勾约 6.1:1）。
        badgeCheck.tintColor = BearyColors.onBrand
        badgeCheck.contentMode = .scaleAspectFit
        statusBadge.translatesAutoresizingMaskIntoConstraints = false
        statusBadge.backgroundColor = BearyColors.deepGreen
        statusBadge.layer.cornerRadius = 13
        statusBadge.clipsToBounds = true
        BearyMotion.setHidden(true, on: statusBadge)
        statusBadge.addSubview(badgeCheck)
        NSLayoutConstraint.activate([
            statusBadge.widthAnchor.constraint(equalToConstant: 26),
            statusBadge.heightAnchor.constraint(equalToConstant: 26),
            badgeCheck.centerXAnchor.constraint(equalTo: statusBadge.centerXAnchor),
            badgeCheck.centerYAnchor.constraint(equalTo: statusBadge.centerYAnchor),
            badgeCheck.widthAnchor.constraint(equalToConstant: 16),
            badgeCheck.heightAnchor.constraint(equalToConstant: 16),
        ])
        statusRow.addArrangedSubview(statusLabel)
        statusRow.addArrangedSubview(UIView())
        statusRow.addArrangedSubview(statusBadge)
        statusCard.addSubview(statusRow)
        NSLayoutConstraint.activate([
            statusRow.topAnchor.constraint(equalTo: statusCard.topAnchor, constant: BearySpace.cardInset),
            statusRow.leadingAnchor.constraint(equalTo: statusCard.leadingAnchor, constant: BearySpace.cardInset),
            statusRow.trailingAnchor.constraint(equalTo: statusCard.trailingAnchor, constant: -BearySpace.cardInset),
            statusRow.bottomAnchor.constraint(equalTo: statusCard.bottomAnchor, constant: -BearySpace.cardInset),
        ])

        let descLabel = BearySettingsUI.makeSectionTitle(NSLocalizedString("feedback.description_label", comment: ""), font: BearyDynamicType.secondaryFont(), kern: nil, lines: 1)
        let descCard = BearySettingsUI.makeCardView()
        typeSegmented.translatesAutoresizingMaskIntoConstraints = false
        typeSegmented.selectedSegmentIndex = 0
        typeSegmented.selectedSegmentTintColor = BearyColors.ink
        typeSegmented.setTitleTextAttributes([.font: BearyDynamicType.secondaryFont()], for: .normal)
        typeSegmented.setTitleTextAttributes([.font: BearyDynamicType.smallSemiboldFont(), .foregroundColor: BearyColors.bg], for: .selected)
        // 输入区走共享容器：surface2 底（与 descCard 的 surface1 分层）、
        // 聚焦阴影，与通用输入框同口径；多行框最小高 160、随内容长高
        // （textView 关内滚，固有高驱动容器，整页滚动承接）。
        let textContainer = BearyInputContainer(
            content: textView,
            insets: UIEdgeInsets(top: BearySpace.sm, left: BearySpace.md, bottom: BearySpace.sm, right: BearySpace.md))
        textView.translatesAutoresizingMaskIntoConstraints = false
        textView.delegate = self
        textView.isScrollEnabled = false
        textView.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 16))
        textView.adjustsFontForContentSizeCategory = true
        textView.textColor = BearyColors.ink
        textView.backgroundColor = .clear
        textView.textContainerInset = UIEdgeInsets(top: 8, left: 0, bottom: 8, right: 0)
        textView.textContainer.lineFragmentPadding = 0
        textView.accessibilityLabel = NSLocalizedString("feedback.description_label", comment: "")
        placeholderLabel.translatesAutoresizingMaskIntoConstraints = false
        placeholderLabel.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 16))
        placeholderLabel.adjustsFontForContentSizeCategory = true
        placeholderLabel.textColor = BearyColors.gray
        placeholderLabel.numberOfLines = 0
        placeholderLabel.text = Self.descriptionPlaceholder
        // 占位只作视觉提示：语义名已挂 textView，读屏不重复停占位句。
        placeholderLabel.isAccessibilityElement = false
        textContainer.addSubview(placeholderLabel)
        NSLayoutConstraint.activate([
            // 占位与正文首字对齐：容器内边距 12＋textView 内边距上 8＋容器上 8。
            placeholderLabel.topAnchor.constraint(equalTo: textContainer.topAnchor, constant: 16),
            placeholderLabel.leadingAnchor.constraint(equalTo: textContainer.leadingAnchor, constant: 12),
            placeholderLabel.trailingAnchor.constraint(equalTo: textContainer.trailingAnchor, constant: -12),
        ])
        let descInner = UIStackView(arrangedSubviews: [typeSegmented, textContainer])
        descInner.translatesAutoresizingMaskIntoConstraints = false
        descInner.axis = .vertical
        descInner.spacing = BearySpace.md
        descCard.addSubview(descInner)
        NSLayoutConstraint.activate([
            // UI 审查二轮第 35 项：分段器最小 36，大字号随字长高（字号档变化已有 attributes 重设）。
            typeSegmented.heightAnchor.constraint(greaterThanOrEqualToConstant: 36),
            textContainer.heightAnchor.constraint(greaterThanOrEqualToConstant: 160),
            descInner.topAnchor.constraint(equalTo: descCard.topAnchor, constant: 12),
            descInner.leadingAnchor.constraint(equalTo: descCard.leadingAnchor, constant: 12),
            descInner.trailingAnchor.constraint(equalTo: descCard.trailingAnchor, constant: -12),
            descInner.bottomAnchor.constraint(equalTo: descCard.bottomAnchor, constant: -12),
        ])

        let mediaLabel = BearySettingsUI.makeSectionTitle(NSLocalizedString("feedback.media_label", comment: ""), font: BearyDynamicType.secondaryFont(), kern: nil, lines: 1)
        let attachCard = BearySettingsUI.makeCardView()
        attachLabelButton.translatesAutoresizingMaskIntoConstraints = false
        attachLabelButton.setTitle(NSLocalizedString("feedback.add_media", comment: ""), for: .normal)
        attachLabelButton.setTitleColor(BearyColors.ink, for: .normal)
        // 按钮普查：裸 16pt medium 改 scaledFont，跟随系统字号（行高 44，最大档不裁剪）。
        attachLabelButton.titleLabel?.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 16, weight: .medium))
        attachLabelButton.titleLabel?.adjustsFontForContentSizeCategory = true
        if let attachIcon = BearyIconImages.image(named: "icon_image", pointSize: 16) {
            attachLabelButton.setImage(attachIcon, for: .normal)
        }
        attachLabelButton.tintColor = BearyColors.gray
        attachLabelButton.titleEdgeInsets = UIEdgeInsets(top: 0, left: 8, bottom: 0, right: 0)
        attachLabelButton.accessibilityLabel = NSLocalizedString("feedback.add_media", comment: "")
        attachLabelButton.addTarget(self, action: #selector(pickTapped), for: .touchUpInside)
        attachLabelButton.bearyAddPressFeedback()
        attachClearButton.translatesAutoresizingMaskIntoConstraints = false
        attachClearButton.setTitle(NSLocalizedString("common.clear", comment: ""), for: .normal)
        attachClearButton.setTitleColor(BearyColors.gray, for: .normal)
        // 按钮普查：裸 15pt 改 scaledFont，跟随系统字号（与左钮同行高 44）。
        attachClearButton.titleLabel?.font = BearyDynamicType.secondaryFont()
        attachClearButton.titleLabel?.adjustsFontForContentSizeCategory = true
        attachClearButton.accessibilityLabel = NSLocalizedString("feedback.clear_attachments_accessibility", comment: "")
        attachClearButton.addTarget(self, action: #selector(clearAttachmentsTapped), for: .touchUpInside)
        attachClearButton.bearyAddPressFeedback()
        BearyMotion.setHidden(true, on: attachClearButton)
        let attachRow = UIStackView(arrangedSubviews: [attachLabelButton, attachClearButton])
        attachRow.translatesAutoresizingMaskIntoConstraints = false
        attachRow.axis = .horizontal
        attachRow.alignment = .center
        attachRow.spacing = BearySpace.sm
        attachCard.addSubview(attachRow)
        NSLayoutConstraint.activate([
            attachRow.topAnchor.constraint(equalTo: attachCard.topAnchor, constant: 8),
            attachRow.leadingAnchor.constraint(equalTo: attachCard.leadingAnchor, constant: BearySpace.cardInset),
            attachRow.trailingAnchor.constraint(equalTo: attachCard.trailingAnchor, constant: -BearySpace.cardInset),
            attachLabelButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            attachClearButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
        // B6：附件读取进度行（原位、附件卡内）：默认隐藏、高度 0；
        // 选择器关闭即显，读完原位淡出。
        attachProgressSpinner.translatesAutoresizingMaskIntoConstraints = false
        attachProgressSpinner.color = BearyColors.gray
        attachProgressLabel.translatesAutoresizingMaskIntoConstraints = false
        // 审计 r2 ①-2：裸 14pt 改 scaled（规范 §11 footNoteFont 同值 14 regular；
        // 代码侧尚无 footNoteFont 入口，本处用等值 scaledFont，不另开入口）。
        attachProgressLabel.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 14))
        attachProgressLabel.adjustsFontForContentSizeCategory = true
        attachProgressLabel.textColor = BearyColors.gray
        attachProgressRow.translatesAutoresizingMaskIntoConstraints = false
        attachProgressRow.axis = .horizontal
        attachProgressRow.alignment = .center
        attachProgressRow.spacing = BearySpace.sm
        attachProgressRow.isHidden = true
        attachProgressRow.addArrangedSubview(attachProgressSpinner)
        attachProgressRow.addArrangedSubview(attachProgressLabel)
        attachCard.addSubview(attachProgressRow)
        let attachProgressHeightValue = attachProgressRow.heightAnchor.constraint(equalToConstant: 0)
        attachProgressHeight = attachProgressHeightValue
        let attachProgressTopValue = attachProgressRow.topAnchor.constraint(equalTo: attachRow.bottomAnchor, constant: 4)
        attachProgressTopConstraint = attachProgressTopValue
        NSLayoutConstraint.activate([
            attachProgressTopValue,
            attachProgressRow.leadingAnchor.constraint(equalTo: attachCard.leadingAnchor, constant: BearySpace.cardInset),
            attachProgressRow.trailingAnchor.constraint(equalTo: attachCard.trailingAnchor, constant: -BearySpace.cardInset),
            attachProgressRow.bottomAnchor.constraint(equalTo: attachCard.bottomAnchor, constant: -8),
            attachProgressHeightValue,
        ])

        let deviceLabel = BearySettingsUI.makeSectionTitle(NSLocalizedString("feedback.device_info", comment: ""), font: BearyDynamicType.secondaryFont(), kern: nil, lines: 1)
        let deviceCard = BearySettingsUI.makeCardView()
        let deviceStack = UIStackView()
        deviceStack.translatesAutoresizingMaskIntoConstraints = false
        deviceStack.axis = .vertical
        deviceStack.spacing = 0
        let deviceRows = BearyFeedbackDeviceInfo.rows()
        for (index, row) in deviceRows.enumerated() {
            let keyLabel = UILabel()
            keyLabel.translatesAutoresizingMaskIntoConstraints = false
            keyLabel.font = BearyDynamicType.secondaryFont()
            keyLabel.adjustsFontForContentSizeCategory = true
            keyLabel.textColor = BearyColors.gray
            keyLabel.text = row.key
            let valueLabel = UILabel()
            valueLabel.translatesAutoresizingMaskIntoConstraints = false
            valueLabel.font = BearyDynamicType.secondaryFont()
            valueLabel.adjustsFontForContentSizeCategory = true
            valueLabel.textColor = BearyColors.ink
            valueLabel.textAlignment = .right
            valueLabel.text = row.value
            let kvRow = UIStackView(arrangedSubviews: [keyLabel, valueLabel])
            kvRow.translatesAutoresizingMaskIntoConstraints = false
            kvRow.axis = .horizontal
            kvRow.alignment = .center
            deviceStack.addArrangedSubview(kvRow)
            NSLayoutConstraint.activate([
                // 审计 r2 ①-2：42 改为最小 42，大字号下随内容撑高。
                kvRow.heightAnchor.constraint(greaterThanOrEqualToConstant: 42),
            ])
            if index < deviceRows.count - 1 {
                deviceStack.addArrangedSubview(BearyDividerView.make())
            }
        }
        deviceCard.addSubview(deviceStack)
        NSLayoutConstraint.activate([
            deviceStack.topAnchor.constraint(equalTo: deviceCard.topAnchor),
            deviceStack.leadingAnchor.constraint(equalTo: deviceCard.leadingAnchor, constant: BearySpace.cardInset),
            deviceStack.trailingAnchor.constraint(equalTo: deviceCard.trailingAnchor, constant: -BearySpace.cardInset),
            deviceStack.bottomAnchor.constraint(equalTo: deviceCard.bottomAnchor),
        ])

        submitButton.translatesAutoresizingMaskIntoConstraints = false
        submitButton.addTarget(self, action: #selector(submitTapped), for: .touchUpInside)
        submitButton.bearyAddPressFeedback()
        // 主按钮只打开邮件撰写框、本身不完成提交：按钮下只显示
        // 「这次会发生什么」（第十轮审计 dsh II-3 动态一行）：目的地、
        // 本次附件种类与数量（图片或视频 N 个＋日志包 1 个）、还需在邮件
        // 里再按一次发送；未配邮箱时说明只复制文字、不含附件、不用发邮件
        // （见 refreshSubmitHint）；三句完整说明仍在旁边的帮助入口里。
        submitHintLabel.translatesAutoresizingMaskIntoConstraints = false
        submitHintLabel.font = BearyDynamicType.secondaryFont()
        submitHintLabel.adjustsFontForContentSizeCategory = true
        submitHintLabel.textColor = BearyColors.gray
        submitHintLabel.numberOfLines = 0
        submitHintLabel.textAlignment = .center
        refreshSubmitHint()
        // 审计 r2 D4：帮助入口（info 图标，点按底部弹窗展示发送说明全文）。
        let helpButton = BearyHit44Button(type: .system)
        helpButton.translatesAutoresizingMaskIntoConstraints = false
        helpButton.setImage(BearyIconImages.image(named: "icon_info", pointSize: 24), for: .normal)
        helpButton.tintColor = BearyColors.gray
        helpButton.accessibilityLabel = NSLocalizedString("feedback.send_help_title", comment: "")
        helpButton.addTarget(self, action: #selector(helpTapped), for: .touchUpInside)
        helpButton.bearyAddPressFeedback()
        let submitHintRow = UIStackView(arrangedSubviews: [submitHintLabel, helpButton])
        submitHintRow.translatesAutoresizingMaskIntoConstraints = false
        submitHintRow.axis = .horizontal
        submitHintRow.alignment = .center
        submitHintRow.spacing = BearySpace.xs
        shareButton.translatesAutoresizingMaskIntoConstraints = false
        if let shareIcon = BearyIconImages.image(named: "icon_share", pointSize: 16) {
            shareButton.setImage(shareIcon, for: .normal)
        }
        shareButton.titleEdgeInsets = UIEdgeInsets(top: 0, left: 8, bottom: 0, right: 0)
        shareButton.addTarget(self, action: #selector(shareTapped), for: .touchUpInside)
        shareButton.bearyAddPressFeedback()
        logOnlyButton.translatesAutoresizingMaskIntoConstraints = false
        logOnlyButton.addTarget(self, action: #selector(logOnlyTapped), for: .touchUpInside)
        logOnlyButton.bearyAddPressFeedback()

        // 「诊断信息」折叠（任务 8）：标题行 + 体栈，设置页折叠同款。
        // 标题行走共享组标题口径（BearySettingsUI.makeSectionTitle，13pt 无 kern）+ 行尾下箭头（官方包
        // icon_chevron_down 16 灰）；体默认收起（isHidden，栈自动归零高度），
        // 内含设备信息（标题 + 5 行卡）与两个日志操作钮。
        let diagnosticsTitleLabel = BearySettingsUI.makeSectionTitle(NSLocalizedString("feedback.diagnostics_label", comment: ""), font: BearyDynamicType.secondaryFont(), kern: nil, lines: 1)
        diagnosticsChevron.translatesAutoresizingMaskIntoConstraints = false
        diagnosticsChevron.image = BearyIconImages.image(named: "icon_chevron_down", pointSize: 16)
        diagnosticsChevron.tintColor = BearyColors.gray
        diagnosticsChevron.contentMode = .scaleAspectFit
        NSLayoutConstraint.activate([
            diagnosticsChevron.widthAnchor.constraint(equalToConstant: 16),
            diagnosticsChevron.heightAnchor.constraint(equalToConstant: 16),
        ])
        let diagnosticsHeaderContent = UIStackView(arrangedSubviews: [diagnosticsTitleLabel, UIView(), diagnosticsChevron])
        diagnosticsHeaderContent.translatesAutoresizingMaskIntoConstraints = false
        diagnosticsHeaderContent.axis = .horizontal
        diagnosticsHeaderContent.spacing = BearySpace.md
        diagnosticsHeaderContent.alignment = .center
        let diagnosticsHeaderWrap = UIView()
        diagnosticsHeaderWrap.translatesAutoresizingMaskIntoConstraints = false
        diagnosticsHeaderWrap.addSubview(diagnosticsHeaderContent)
        diagnosticsHeaderButton.translatesAutoresizingMaskIntoConstraints = false
        diagnosticsHeaderButton.accessibilityLabel = NSLocalizedString("feedback.diagnostics_label", comment: "")
        diagnosticsHeaderButton.accessibilityValue = NSLocalizedString("settings.faq.collapsed", comment: "")
        diagnosticsHeaderButton.addTarget(self, action: #selector(diagnosticsToggleTapped), for: .touchUpInside)
        diagnosticsHeaderButton.bearyAddPressFeedback()
        diagnosticsHeaderWrap.addSubview(diagnosticsHeaderButton)
        NSLayoutConstraint.activate([
            diagnosticsHeaderContent.topAnchor.constraint(equalTo: diagnosticsHeaderWrap.topAnchor, constant: BearySpace.cardInset),
            diagnosticsHeaderContent.leadingAnchor.constraint(equalTo: diagnosticsHeaderWrap.leadingAnchor, constant: 16),
            diagnosticsHeaderContent.trailingAnchor.constraint(equalTo: diagnosticsHeaderWrap.trailingAnchor, constant: -16),
            diagnosticsHeaderContent.bottomAnchor.constraint(equalTo: diagnosticsHeaderWrap.bottomAnchor, constant: -BearySpace.cardInset),
            diagnosticsHeaderButton.topAnchor.constraint(equalTo: diagnosticsHeaderWrap.topAnchor),
            diagnosticsHeaderButton.leadingAnchor.constraint(equalTo: diagnosticsHeaderWrap.leadingAnchor),
            diagnosticsHeaderButton.trailingAnchor.constraint(equalTo: diagnosticsHeaderWrap.trailingAnchor),
            diagnosticsHeaderButton.bottomAnchor.constraint(equalTo: diagnosticsHeaderWrap.bottomAnchor),
        ])
        diagnosticsBodyStack.translatesAutoresizingMaskIntoConstraints = false
        diagnosticsBodyStack.axis = .vertical
        diagnosticsBodyStack.spacing = 20 // beary-lint: allow（诊断区内部栈密度，非组间距，保留现行值）
        diagnosticsBodyStack.alignment = .fill
        diagnosticsBodyStack.isHidden = true
        diagnosticsBodyStack.addArrangedSubview(deviceLabel)
        diagnosticsBodyStack.addArrangedSubview(deviceCard)
        diagnosticsBodyStack.addArrangedSubview(shareButton)
        diagnosticsBodyStack.addArrangedSubview(logOnlyButton)
        diagnosticsBodyStack.setCustomSpacing(8, after: deviceLabel)

        // 审计 r2 D4：页底 footnote 已移入 submitHintLabel 旁的帮助入口（见 helpTapped），
        // 此处不再常驻显示；fallback 与附件限制句是移入、不是删除。
        // 主路径连续：描述 → 附件 → 提交，设备与日志操作收进提交钮下方的折叠，不再插在中间。
        let views: [UIView] = [statusCard, descLabel, descCard, mediaLabel, attachCard, submitButton, submitHintRow, diagnosticsHeaderWrap, diagnosticsBodyStack]
        for viewItem in views {
            contentStack.addArrangedSubview(viewItem)
        }
        contentStack.setCustomSpacing(BearySpace.xxl, after: statusCard)
        contentStack.setCustomSpacing(8, after: descLabel)
        contentStack.setCustomSpacing(BearySpace.xxl, after: descCard)
        contentStack.setCustomSpacing(8, after: mediaLabel)
        contentStack.setCustomSpacing(BearySpace.xxl, after: attachCard)
        contentStack.setCustomSpacing(8, after: submitButton)
        contentStack.setCustomSpacing(BearySpace.xxl, after: submitHintRow)
        contentStack.setCustomSpacing(8, after: diagnosticsHeaderWrap)
        NSLayoutConstraint.activate([
        ])
    }


    private func updateSubmitEnabled() {
        // 提交钮常开：空输入点按由 submitTapped 报「请先填写问题
        // 描述」（此前预禁用把这句解释挡死，用户不知差什么）。
        submitButton.isEnabled = true
        submitButton.alpha = 1.0
    }

    /// 第十轮审计 dsh II-3：提交钮下的动态一行，只说「这次会发生什么」。
    /// 普通反馈只描述用户选中的媒体；诊断包不随普通提交发送。
    /// 收件人与系统分享是不同出口，提示与实际按钮保持一致。
    private func refreshSubmitHint() {
        // 密钥勿贴提示常驻提交钮下，三分支都带（恢复码已随
        // 云端加密去掉，提示改指 MCP 密钥等凭据）。
        let noRecoveryCode = NSLocalizedString("feedback.no_secret_hint", comment: "Feedback: never paste keys")
        let outlet = ExportAuthority.Outlet.ordinary(canSendMail: MFMailComposeViewController.canSendMail())
        renderedOrdinaryOutlet = outlet
        guard outlet == .feedbackMail else {
            // 未配置邮件时，用户点的是系统分享，而不是固定收件人的邮件。
            submitButton.setTitle(NSLocalizedString("feedback.share_feedback", comment: ""), for: .normal)
            submitHintLabel.text = NSLocalizedString("feedback.hint_no_mail", comment: "") + "\n" + noRecoveryCode
            return
        }
        submitButton.setTitle(NSLocalizedString("feedback.compose_email", comment: ""), for: .normal)
        var parts: [String] = []
        if !attachments.isEmpty {
            parts.append(NSString.localizedStringWithFormat(NSLocalizedString("feedback.media_count", comment: "") as NSString, attachments.count) as String)
        }
        guard !parts.isEmpty else {
            submitHintLabel.text = NSLocalizedString("feedback.hint_send", comment: "") + "\n" + noRecoveryCode
            return
        }
        submitHintLabel.text = String(format: NSLocalizedString("feedback.hint_send_attachments", comment: ""), parts.joined(separator: NSLocalizedString("common.plus_separator", comment: ""))) + "\n" + noRecoveryCode
    }

    /// 「诊断信息」折叠翻转——体显隐 + 箭头旋转 π 同在局部状态 0.18s 内
    /// 完成；减动效时直落终态（设置页 setDisclosureExpanded 同款）。
    @objc private func diagnosticsToggleTapped() {
        diagnosticsExpanded.toggle()
        diagnosticsHeaderButton.accessibilityValue = diagnosticsExpanded ? NSLocalizedString("settings.faq.expanded", comment: "") : NSLocalizedString("settings.faq.collapsed", comment: "")
        let apply = {
            self.diagnosticsBodyStack.isHidden = !self.diagnosticsExpanded
            self.diagnosticsChevron.transform = self.diagnosticsExpanded ? CGAffineTransform(rotationAngle: CGFloat.pi) : CGAffineTransform.identity
        }
        guard BearyMotion.animated(true) else {
            apply()
            view.layoutIfNeeded()
            return
        }
        UIView.animate(withDuration: BearyMotion.micro, delay: 0, options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction], animations: {
            apply()
            self.view.layoutIfNeeded()
        })
    }

    private func refreshAttachUI() {
        if attachments.isEmpty {
            attachLabelButton.setTitle(NSLocalizedString("feedback.add_media", comment: ""), for: .normal)
            attachLabelButton.accessibilityLabel = NSLocalizedString("feedback.add_media", comment: "")
            BearyMotion.setHidden(true, on: attachClearButton)
        } else {
            // 审计 r2 D3：可见标题只留「已选 N 个」，点按重选的说明仍在无障碍名称里。
            attachLabelButton.setTitle(String(format: NSLocalizedString("feedback.selected_count", comment: ""), attachments.count), for: .normal)
            attachLabelButton.accessibilityLabel = String(format: NSLocalizedString("feedback.selected_count_accessibility", comment: ""), attachments.count)
            BearyMotion.setHidden(false, on: attachClearButton)
        }
        refreshSubmitHint()
    }

    /// B6：附件读取进度（原位、附件卡内）。选择器关闭即显「正在读取 N 个附件」，
    /// 每完成一项按实际完成数更新「已读取 k/N」（成功与失败都算完成）。
    /// 只在主线程调用；代次已变的旧轮调用一律忽略。
    private func showAttachmentProgress(total: Int) {
        attachmentReading = true
        attachmentReadingTotal = total
        attachmentReadingDone = 0
        let text = NSString.localizedStringWithFormat(NSLocalizedString("feedback.reading_attachments", comment: "") as NSString, total) as String
        attachProgressLabel.text = text
        attachProgressLabel.accessibilityLabel = text
        attachProgressRow.alpha = 1
        attachProgressRow.isHidden = false
        attachProgressTopConstraint?.constant = 4
        attachProgressHeight?.constant = 24
        attachProgressSpinner.startAnimating()
    }

    private func noteAttachmentReadFinished(generation: Int) {
        guard attachmentReading, generation == attachmentGeneration else { return }
        attachmentReadingDone += 1
        let done = attachmentReadingDone
        let total = attachmentReadingTotal
        let text = String(format: NSLocalizedString("feedback.read_attachments_progress", comment: ""), done, total)
        attachProgressLabel.text = text
        attachProgressLabel.accessibilityLabel = text
    }

    /// B6：本批就绪后进度在原位淡出，同时卡片收高（减动效时直接隐藏）；
    /// 淡出完成时若已有新一批在读，不碰新批的进度行（见 attachmentReading 守卫）。
    /// 审计 26-6：约束归零与 layoutIfNeeded() 须在淡出动画块内完成，
    /// 使进度行边淡边收起；完成回调只负责隐藏，否则下面的表单会在
    /// 淡出结束后才上跳 28 pt（24 pt 行高＋4 pt 间距）。
    private func hideAttachmentProgress() {
        attachmentReading = false
        attachProgressSpinner.stopAnimating()
        guard !UIAccessibility.isReduceMotionEnabled else {
            attachProgressRow.isHidden = true
            attachProgressTopConstraint?.constant = 0
            attachProgressHeight?.constant = 0
            return
        }
        UIView.animate(withDuration: BearyMotion.micro, delay: 0, options: [.curveEaseOut, .beginFromCurrentState], animations: {
            self.attachProgressRow.alpha = 0
            self.attachProgressTopConstraint?.constant = 0
            self.attachProgressHeight?.constant = 0
            self.view.layoutIfNeeded()
        }, completion: { [weak self] _ in
            guard let self = self, !self.attachmentReading else { return }
            self.attachProgressRow.isHidden = true
            self.attachProgressRow.alpha = 1
        })
    }

    private func typePrefix() -> String {
        return typeSegmented.selectedSegmentIndex == 1 ? NSLocalizedString("feedback.subject_suggestion", comment: "") : NSLocalizedString("feedback.subject_problem", comment: "")
    }

    // MARK: - zip 生成（进页时生成一次；分享 / 仅发送日志按需重生成）

    private func generateZip(completion: @escaping (ExportAuthority.Receipt?) -> Void) {
        let owner = currentFeedbackOwner()
        // 权益布尔在主线程定格；组装在后台只读篇数标记与本地诊断记录。
        let isPlus = BearyPlusGate.isRealPlus(user: SessionManager.shared.currentUser)
        DispatchQueue.global(qos: .utility).async { [weak self] in
            // 第 13 条白名单：只含诊断文本与脱敏 MetricKit，不打包旧日志
            // （含条目 / 账号标识与路径）、数据库与照片。
            let files = BearyFeedbackPackage.files(isPlus: isPlus)
            let manifest = files.map { $0.name }
            guard let zipData = BearyZipBuilder.build(files: files) else {
                DispatchQueue.main.async { completion(nil) }
                return
            }
            // 第七轮审计 04：每次生成用唯一文件名。固定名会被串行的下一次
            // 生成覆盖，两个反馈页实例也会互相干扰；UUID 后缀保证各次生成
            // 互不覆盖。邮件附件名仍是 beary-feedback-logs.zip（那是附件
            // 显示名，与磁盘路径无关，不动）。
            let url = BearyPaths.temporary.appendingPathComponent("beary-feedback-logs-\(UUID().uuidString).zip")
            do {
                try zipData.writeAtomically(to: url)
                let receipt = ExportAuthority.Receipt(owner: owner, url: url, manifest: manifest, data: zipData)
                DispatchQueue.main.async { [weak self] in
                    guard let self = self, self.currentFeedbackOwner() == owner else {
                        // 页面已在生成中途释放：本次生成的文件无人持有，立即
                        // 删掉，否则它会以孤儿形态留在 tmp（此前固定名 +
                        // zipURL 未保存正是孤儿来源；退页取消生成没有现成
                        // 取消句柄——打包是 utility 队列上一次同步 build，
                        // 完成后清理是等价的兜底）。
                        try? FileManager.default.removeItem(at: url)
                        completion(nil)
                        return
                    }
                    completion(receipt)
                }
            } catch {
                DispatchQueue.main.async { completion(nil) }
            }
        }
    }

    /// 补缺 P3-34：tmp zip 清理（发送/分享完成与页面关闭时删；文件已删则 zipReady 视为失效，下次 ensureZip 重生成）。
    private func cleanupZip(expected: ExportAuthority.Receipt? = nil) {
        if let expected, zipReceipt != expected { return }
        if let receipt = zipReceipt {
            try? FileManager.default.removeItem(at: receipt.url)
        }
        zipReceipt = nil
        zipReady = false
        refreshSubmitHint()
    }

    /// Every generated package has its own immutable receipt. Replacing a
    /// package retires its previous staging URL, not an authorized share copy.
    private func replaceZipReceipt(_ receipt: ExportAuthority.Receipt) {
        if let old = zipReceipt, old.url != receipt.url {
            try? FileManager.default.removeItem(at: old.url)
        }
        zipReceipt = receipt
        zipReady = true
    }

    private func ensureZip(completion: @escaping (Bool) -> Void) {
        if zipReady, let receipt = zipReceipt, receipt.owner == currentFeedbackOwner(),
           FileManager.default.fileExists(atPath: receipt.url.path) {
            completion(true)
            return
        }
        zipReady = false
        // 审计反馈分享防重：生成已在途时只排队，不另起重复任务。
        if zipInFlight {
            pendingZipCompletions.append(completion)
            return
        }
        zipInFlight = true
        pendingZipCompletions.append(completion)
        generateZip { [weak self] receipt in
            guard let self = self else { return }
            let ready: Bool
            if let receipt {
                self.replaceZipReceipt(receipt)
                self.setStatusTextFaded(NSLocalizedString("feedback.data_ready", comment: ""))
                BearyMotion.setHidden(false, on: self.statusBadge)
                ready = true
            } else {
                self.zipReady = false
                self.setStatusTextFaded(NSLocalizedString("feedback.prepare_failed", comment: ""))
                BearyMotion.setHidden(true, on: self.statusBadge)
                BearyAppLog.event("feedback zip failed")
                ready = false
            }
            self.zipInFlight = false
            // The diagnostics status is independent of ordinary attachment scope.
            self.refreshSubmitHint()
            let pending = self.pendingZipCompletions
            self.pendingZipCompletions = []
            for pendingCompletion in pending {
                pendingCompletion(ready)
            }
        }
    }

    /// 审计反馈分享防重：zip 生成等待期间，分享与仅发送日志两钮同置忙碌
    /// 外观（沿用提交钮已有的 isEnabled + alpha 0.4 口径），不改文案与选项。
    private func setShareButtonsBusy(_ busy: Bool) {
        shareButton.isEnabled = !busy
        BearyMotion.animateAlpha(shareButton, to: busy ? 0.4 : 1.0)
        logOnlyButton.isEnabled = !busy
        BearyMotion.animateAlpha(logOnlyButton, to: busy ? 0.4 : 1.0)
    }

    // MARK: - 操作

    /// 编辑资料页 hasUnsavedChanges／requestExit 口径的反馈页照抄版
    /// （只抄口径，不跨页调用）：有内容 = 描述去空白后非空（与
    /// updateSubmitEnabled 的 hasText 同算式），或附件非空。反馈页
    /// 只有顶栏关闭钮；左缘右滑由设置页 presentSettingsPage 的 EdgeDismiss
    /// 守卫拦（本函数自身无 interactive 分支）。
    /// 注意：internal 而非 private——设置页 presentSettingsPage 的 EdgeDismiss
    /// 守卫要读它（有内容时拒绝左缘右滑，改走顶栏关闭钮的放弃确认）。
    var hasFeedbackContent: Bool {
        let hasText = !textView.text.trimmed.isEmpty
        return hasText || !attachments.isEmpty
    }

    /// 退出前准备态守卫（关闭钮与右滑共用）：zip 生成在途时拦截退出并
    /// 提示“正在准备附件，请稍候”，返回 false；不在途时返回 true，调用方
    /// 再按有无内容决定直接退出或弹放弃确认。准备完成后退出走关闭钮
    /// 同一路径（有内容弹确认、无内容直接退出）。
    /// 注意：internal 而非 private——设置页 presentSettingsPage 的
    /// EdgeDismiss 守卫要读它（与 hasFeedbackContent 同口径）。
    /// 第 19 轮审计 A3：此前只有关闭钮拦准备态，右滑只读有无内容；
    /// 空描述、无附件时准备期间右滑可离页，分享／仅发送日志流程中断。
    func guardZipInFlightForExit() -> Bool {
        if zipInFlight {
            if presentedViewController == nil {
                BearyToast.show(in: view, message: NSLocalizedString("feedback.preparing_attachments", comment: ""))
            }
            return false
        }
        // A close/edge-dismiss attempt revokes a pending outbound action
        // before any async read can finish and present a system outlet.
        delivery.reset()
        setShareButtonsBusy(false)
        return true
    }

    @objc private func closeTapped() {
        // zip 生成在途（首次生成与按需重生成共用同一 zipInFlight 标记，
        // 见 r24-#6）时先拦：与编辑资料页“保存中拦截、不弹放弃确认”
        // 同口径；提示走本页已有的 BearyToast，不另起 alert。已有弹层时不叠弹。
        // 第 19 轮审计 A3：该守卫与右滑共用（见 guardZipInFlightForExit）。
        guard guardZipInFlightForExit() else { return }
        guard hasFeedbackContent else {
            delivery.reset()
            dismiss(animated: BearyMotion.animated(true))
            return
        }
        guard presentedViewController == nil else { return }
        // 第四轮审计 12：居中 Alert 改底部弹窗（文案不变；点“放弃反馈”
        // 先关 sheet 再关反馈页，不叠层）。
        BearyConfirmSheet.show(from: self, title: NSLocalizedString("feedback.discard_title", comment: ""), message: nil, actions: [
            BearyConfirmSheet.Action(title: NSLocalizedString("feedback.discard_action", comment: ""), style: .destructive, handler: { [weak self] in
                self?.delivery.reset()
                self?.dismiss(animated: BearyMotion.animated(true))
            }),
            BearyConfirmSheet.Action(title: NSLocalizedString("composer.discard.keep_editing", comment: ""), style: .cancel),
        ])
    }

    /// 审计 r2 D4：帮助入口——以本页已用的底部弹窗样式展示发送说明全文。
    @objc private func helpTapped() {
        guard presentedViewController == nil else { return }
        BearyConfirmSheet.show(from: self, title: NSLocalizedString("feedback.send_help_title", comment: ""), message: Self.sendHelpText, actions: [
            BearyConfirmSheet.Action(title: NSLocalizedString("common.got_it", comment: ""), style: .cancel),
        ])
    }

    @objc private func pickTapped() {
        delivery.cancelOrdinaryFeedback()
        var config = PHPickerConfiguration()
        config.filter = .any(of: [.images, .videos])
        config.selectionLimit = 5
        config.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = self
        view.endEditing(true)
        present(picker, animated: BearyMotion.animated(true))
    }

    @objc private func clearAttachmentsTapped() {
        // 审计反馈清除回填：代次 +1 使在途读取失效，旧轮结果不再回填。
        // 审计 N5：先 cancel() 在途读取，再递增代次。
        cancelInFlightAttachmentLoads()
        attachmentGeneration += 1
        attachments = []
        // Clearing a selection revokes any pending ordinary feedback action.
        delivery.cancelOrdinaryFeedback()
        if attachmentReading {
            hideAttachmentProgress()
        }
        refreshAttachUI()
    }

    @objc private func submitTapped() {
        let description = textView.text.trimmed
        guard !description.isEmpty else {
            BearyToast.show(in: view, message: NSLocalizedString("feedback.description_required", comment: ""))
            BearyHaptics.rejectionWarning()
            return
        }
        // Let the user see the actual completed selection before authorizing
        // an export. A background completion must not initiate a send.
        if attachmentReading {
            BearyToast.show(in: view, message: NSLocalizedString("feedback.attachments_reading_wait", comment: ""))
            return
        }
        proceedWithSubmit()
    }

    /// Freeze the visible form on the tap; ordinary feedback never adds
    /// the diagnostics package, even if one becomes ready during
    /// preparation — only the one non-sensitive context line (version,
    /// system, device category) rides at the end of the body.
    private func proceedWithSubmit() {
        guard deliveryPresenterAvailable, !attachmentReading else { return }
        let body = textView.text.trimmed
        guard !body.isEmpty else { return }
        let canSendMail = MFMailComposeViewController.canSendMail()
        guard ExportAuthority.Outlet.matchesRenderedOrdinary(renderedOrdinaryOutlet, canSendMail: canSendMail),
              let outlet = renderedOrdinaryOutlet else {
            // The visible button promised a different destination. Refresh
            // it and wait for a new explicit tap, rather than switch routes.
            delivery.cancelOrdinaryFeedback()
            refreshSubmitHint()
            return
        }
        let snapshot = FeedbackSnapshot(body: body,
            contextLine: BearyFeedbackPackage.contextLine(),
            subjectPrefix: typePrefix(),
            attachments: attachments, attachmentGeneration: attachmentGeneration)
        let ticket = delivery.begin(outlet: outlet, owner: currentFeedbackOwner())
        if outlet == .feedbackMail {
            guard MFMailComposeViewController.canSendMail(),
                  delivery.consume(ticket, outlet: .feedbackMail, owner: currentFeedbackOwner(), receipt: nil) else {
                delivery.cancel(ticket)
                refreshSubmitHint()
                return
            }
            presentFeedbackComposer(snapshot)
        } else {
            presentNoMailShare(snapshot: snapshot, ticket: ticket)
        }
    }

    /// Confirm the manifest of precisely the package transported on the
    /// originally chosen route. Cancel, dismiss or a replaced receipt cannot
    /// transfer an approval to another package or channel.
    private func confirmPackageExport(ticket: ExportAuthority.Ticket, receipt: ExportAuthority.Receipt,
                                      actionTitle: String, sourceView: UIButton) {
        guard deliveryPresenterAvailable, delivery.pending == ticket,
              zipReceipt == receipt, receipt.owner == currentFeedbackOwner() else {
            delivery.cancel(ticket)
            return
        }
        let fileLines = receipt.manifest.map { name -> String in
            if name == BearyFeedbackPackage.metricKitFileName {
                return NSLocalizedString("feedback.package_file_metrickit", comment: "")
            }
            if name == BearyFeedbackPackage.appLogFileName {
                return NSLocalizedString("feedback.package_file_app_log", comment: "")
            }
            return NSLocalizedString("feedback.package_file_diagnostics", comment: "")
        }
        let message = String(format: NSLocalizedString("feedback.package_preview_message_format", comment: ""),
            fileLines.joined(separator: "\n"))
        BearyConfirmSheet.show(from: self, title: NSLocalizedString("feedback.package_preview_title", comment: ""),
            message: message, actions: [
            BearyConfirmSheet.Action(title: actionTitle, style: .default, handler: { [weak self] in
                guard let self, self.deliveryPresenterAvailable, self.zipReceipt == receipt,
                      self.delivery.confirm(ticket, receipt: receipt, owner: self.currentFeedbackOwner()) else {
                    self?.delivery.cancel(ticket)
                    return
                }
                self.prepareConfirmedDiagnostics(ticket: ticket, receipt: receipt, from: sourceView)
            }),
            BearyConfirmSheet.Action(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel,
                handler: { [weak self] in self?.delivery.cancel(ticket) }),
        ], onDismissWithoutAction: { [weak self] in self?.delivery.cancel(ticket) })
    }

    @objc private func shareTapped() {
        requestDiagnostics(outlet: .diagnosticsShare, from: shareButton)
    }

    @objc private func logOnlyTapped() {
        let outlet: ExportAuthority.Outlet = MFMailComposeViewController.canSendMail() ? .diagnosticsMail : .diagnosticsShare
        requestDiagnostics(outlet: outlet, from: logOnlyButton)
    }

    private func requestDiagnostics(outlet: ExportAuthority.Outlet, from sourceView: UIButton) {
        guard deliveryPresenterAvailable else { return }
        let ticket = delivery.begin(outlet: outlet, owner: currentFeedbackOwner())
        setShareButtonsBusy(true)
        ensureZip { [weak self] ready in
            guard let self else { return }
            self.setShareButtonsBusy(false)
            guard self.delivery.pending == ticket else { return }
            guard self.deliveryPresenterAvailable,
                  ticket.owner == self.currentFeedbackOwner() else {
                self.delivery.cancel(ticket)
                return
            }
            guard ready, let receipt = self.zipReceipt, receipt.owner == ticket.owner else {
                self.delivery.cancel(ticket)
                BearyToast.show(in: self.view, message: NSLocalizedString("feedback.log_prepare_failed_retry", comment: ""))
                self.playDenyShake(on: sourceView)
                return
            }
            let actionTitle = outlet == .diagnosticsMail
                ? NSLocalizedString("feedback.send_log_only", comment: "")
                : NSLocalizedString("feedback.share_diagnostics", comment: "")
            self.confirmPackageExport(ticket: ticket, receipt: receipt, actionTitle: actionTitle, sourceView: sourceView)
        }
    }

    private func prepareConfirmedDiagnostics(ticket: ExportAuthority.Ticket, receipt: ExportAuthority.Receipt,
                                             from sourceView: UIButton) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let verified = (try? Data(contentsOf: receipt.url)).flatMap { receipt.verifies($0) ? $0 : nil }
            var sharedFile: URL?
            var shareDir: URL?
            if ticket.outlet == .diagnosticsShare, let verified {
                let dir = FileManager.default.temporaryDirectory
                    .appendingPathComponent("beary-feedback-confirmed-\(UUID().uuidString)", isDirectory: true)
                do {
                    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
                    shareDir = dir
                    let url = dir.appendingPathComponent("beary-feedback-logs.zip")
                    try verified.write(to: url, options: .withoutOverwriting)
                    guard receipt.verifies(try Data(contentsOf: url)) else { throw CocoaError(.fileWriteUnknown) }
                    sharedFile = url
                } catch {
                    if let shareDir { try? FileManager.default.removeItem(at: shareDir) }
                    shareDir = nil
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.delivery.pending == ticket,
                      self.deliveryPresenterAvailable, self.zipReceipt == receipt,
                      ticket.owner == self.currentFeedbackOwner() else {
                    if let shareDir { try? FileManager.default.removeItem(at: shareDir) }
                    self?.delivery.cancel(ticket)
                    return
                }
                guard let verified, ticket.outlet == .diagnosticsMail || sharedFile != nil else {
                    if let shareDir { try? FileManager.default.removeItem(at: shareDir) }
                    self.delivery.cancel(ticket)
                    self.cleanupZip(expected: receipt)
                    BearyToast.show(in: self.view, message: NSLocalizedString("feedback.log_read_failed_retry", comment: ""))
                    return
                }
                if ticket.outlet == .diagnosticsMail {
                    guard MFMailComposeViewController.canSendMail(),
                          self.delivery.consume(ticket, outlet: .diagnosticsMail,
                              owner: self.currentFeedbackOwner(), receipt: receipt) else {
                        self.delivery.cancel(ticket)
                        self.refreshSubmitHint()
                        BearyToast.show(in: self.view, message: NSLocalizedString("feedback.log_prepare_failed_retry", comment: ""))
                        return
                    }
                    self.presentLogOnlyComposer(withZipData: verified, receipt: receipt)
                } else if let sharedFile, let shareDir,
                          self.delivery.consume(ticket, outlet: .diagnosticsShare,
                              owner: self.currentFeedbackOwner(), receipt: receipt) {
                    // Only the verified, isolated copy leaves this view.
                    let sheet = UIActivityViewController(activityItems: [sharedFile], applicationActivities: nil)
                    BearyShareSheet.present(sheet, from: self, sourceView: sourceView, sourceRect: sourceView.bounds) { [weak self] _, completed, _, _ in
                        try? FileManager.default.removeItem(at: shareDir)
                        BearyAppLog.event(completed ? "feedback share completed" : "feedback share cancelled")
                        self?.cleanupZip(expected: receipt)
                    }
                } else {
                    if let shareDir { try? FileManager.default.removeItem(at: shareDir) }
                    self.delivery.cancel(ticket)
                }
            }
        }
    }

    /// 分享失败拒绝动效（设置页同款：摇头＋warning 震动＋拒绝音效；
    /// 减动效时只跳过视觉抖动，震动与音效照常给）。
    private func playDenyShake(on button: UIButton) {
        BearyIconMotion.playDenyShake(on: button, key: "bearyFeedbackDenyShake")
    }

    // MARK: - 邮件（系统 MFMailCompose；未配邮箱时按种类分流）

    /// System sharing contains exactly the frozen ordinary form. If a
    /// selected attachment cannot be staged/read back, export nothing rather
    /// than sharing a silently incomplete subset.
    private func presentNoMailShare(snapshot: FeedbackSnapshot, ticket: ExportAuthority.Ticket) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var items: [Any] = [snapshot.outgoingBody]
            var tempDir: URL?
            var complete = true
            if !snapshot.attachments.isEmpty {
                let dir = FileManager.default.temporaryDirectory
                    .appendingPathComponent("beary-feedback-share-\(UUID().uuidString)", isDirectory: true)
                do {
                    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
                    tempDir = dir
                    for (index, attachment) in snapshot.attachments.enumerated() {
                        let name = (attachment.fileName as NSString).lastPathComponent
                        let url = dir.appendingPathComponent("\(index + 1)-\(name.isEmpty ? "attachment" : name)")
                        try attachment.data.write(to: url, options: .withoutOverwriting)
                        guard try Data(contentsOf: url) == attachment.data else { throw CocoaError(.fileWriteUnknown) }
                        items.append(url)
                    }
                } catch {
                    complete = false
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.delivery.pending == ticket, self.deliveryPresenterAvailable,
                      self.attachmentGeneration == snapshot.attachmentGeneration,
                      !self.attachmentReading, self.textView.text.trimmed == snapshot.body,
                      self.typePrefix() == snapshot.subjectPrefix,
                      ticket.owner == self.currentFeedbackOwner() else {
                    if let tempDir { try? FileManager.default.removeItem(at: tempDir) }
                    self?.delivery.cancel(ticket)
                    return
                }
                guard complete, !MFMailComposeViewController.canSendMail(),
                      self.delivery.consume(ticket, outlet: .feedbackShare,
                          owner: self.currentFeedbackOwner(), receipt: nil) else {
                    if let tempDir { try? FileManager.default.removeItem(at: tempDir) }
                    self.delivery.cancel(ticket)
                    self.refreshSubmitHint()
                    BearyToast.show(in: self.view, message: NSLocalizedString("feedback.prepare_failed", comment: ""))
                    return
                }
                BearyAppLog.event("feedback mail no account share fallback")
                let sheet = UIActivityViewController(activityItems: items, applicationActivities: nil)
                BearyShareSheet.present(sheet, from: self, sourceView: self.submitButton, sourceRect: self.submitButton.bounds) { [weak self] _, completed, _, _ in
                    if let tempDir { try? FileManager.default.removeItem(at: tempDir) }
                    guard let self, completed else { return }
                    BearyToast.show(in: self.view, message: NSLocalizedString("feedback.shared", comment: ""))
                }
            }
        }
    }

    private func presentFeedbackComposer(_ snapshot: FeedbackSnapshot) {
        pendingMailKind = .submit
        presentedMailReceipt = nil
        let composer = MFMailComposeViewController()
        composer.mailComposeDelegate = self
        composer.setToRecipients([Self.recipient])
        composer.setSubject(String(format: NSLocalizedString("feedback.mail_subject_format", comment: ""), snapshot.subjectPrefix))
        composer.setMessageBody(snapshot.outgoingBody, isHTML: false)
        for attachment in snapshot.attachments {
            composer.addAttachmentData(attachment.data, mimeType: attachment.mimeType, fileName: attachment.fileName)
        }
        view.endEditing(true)
        present(composer, animated: BearyMotion.animated(true))
    }

    private func presentLogOnlyComposer(withZipData zipData: Data, receipt: ExportAuthority.Receipt) {
        pendingMailKind = .logOnly
        presentedMailReceipt = receipt
        let composer = MFMailComposeViewController()
        composer.mailComposeDelegate = self
        composer.setToRecipients([Self.recipient])
        composer.setSubject(NSLocalizedString("feedback.log_mail_subject", comment: ""))
        composer.setMessageBody(NSLocalizedString("feedback.log_mail_body", comment: ""), isHTML: false)
        composer.addAttachmentData(zipData, mimeType: "application/zip", fileName: "beary-feedback-logs.zip")
        view.endEditing(true)
        present(composer, animated: BearyMotion.animated(true))
    }

    func mailComposeController(_ controller: MFMailComposeViewController, didFinishWith result: MFMailComposeResult, error: Error?) {
        let kind = pendingMailKind
        let receipt = presentedMailReceipt
        presentedMailReceipt = nil
        controller.dismiss(animated: BearyMotion.animated(true)) { [weak self] in
            guard let self = self else { return }
            // Only retire the diagnostic package actually used by this mail.
            if let receipt { self.cleanupZip(expected: receipt) }
            let noun = kind == .logOnly ? NSLocalizedString("feedback.noun_log", comment: "") : NSLocalizedString("feedback.noun_feedback", comment: "")
            switch result {
            case .sent:
                BearyToast.show(in: self.view, message: String(format: NSLocalizedString("feedback.sent_format", comment: ""), noun))
                BearyHaptics.publishSuccess()
                BearyAppLog.event(kind == .logOnly ? "feedback log mail sent" : "feedback mail sent")
            case .saved:
                BearyToast.show(in: self.view, message: String(format: NSLocalizedString("feedback.saved_draft_format", comment: ""), noun))
                BearyAppLog.event(kind == .logOnly ? "feedback log mail saved" : "feedback mail saved")
            case .cancelled:
                BearyToast.show(in: self.view, message: NSLocalizedString("feedback.cancelled", comment: ""))
                BearyAppLog.event(kind == .logOnly ? "feedback log mail cancelled" : "feedback mail cancelled")
            case .failed:
                BearyToast.show(in: self.view, message: String(format: NSLocalizedString("feedback.send_failed_format", comment: ""), noun))
                BearyHaptics.rejectionWarning()
                BearyAppLog.event(kind == .logOnly ? "feedback log mail failed" : "feedback mail failed")
            @unknown default:
                BearyToast.show(in: self.view, message: String(format: NSLocalizedString("feedback.send_failed_format", comment: ""), noun))
                BearyHaptics.rejectionWarning()
            }
        }
    }

    // MARK: - 图片 / 视频选择（系统 PHPicker，最多 5 个）

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: BearyMotion.animated(true))
        guard !results.isEmpty else { return }
        // 审计 N5：先取消旧轮在途读取，再占新代次。Progress.cancel() 是否真能
        // 中断 NSItemProvider 的底层读取需真机验证，代次丢弃仍作第二道防线。
        cancelInFlightAttachmentLoads()
        // 审计反馈清除回填：本轮选择占一个新代次，旧轮在途读取即失效。
        attachmentGeneration += 1
        delivery.cancelOrdinaryFeedback()
        let generation = attachmentGeneration
        // B6：选择器关闭即显读取进度（原位），每完成一项更新已读数。
        showAttachmentProgress(total: results.count)
        let lock = NSLock()
        var loaded: [Attachment?] = Array(repeating: nil, count: results.count)
        var failedCount = 0
        /// 审计 P2-26：超限视频计数（单视频上限 50MB，见 movie 分支先查大小再读）。
        var oversizedCount = 0
        /// 审计 N5 预算：本轮已接受附件累计字节数；超预算被拒的项数（只拒新项）。
        var loadedBytes = 0
        var budgetRejectedCount = 0
        var nextIndex = 0
        // 审计 N5：有界读取——一次只读一个附件，读完再读下一个，避免 5 个大视频
        // 同时在途、同时分配 Data 冲高峰值内存。整批预算见
        // feedbackAttachmentBatchBudgetBytes（Li 定 50MB），超限项跳过不存。
        var loadNext: (() -> Void)?
        loadNext = { [weak self] in
            // 审计 16 项第 2 项：链路终点即断开自引用环（loadNext 置 nil），
            // 释放闭包捕获的整批 loaded 数据；代次失效、页面释放同样是终点。
            guard let self = self else {
                loadNext = nil
                return
            }
            lock.lock()
            guard nextIndex < results.count else {
                lock.unlock()
                // 全部读完：代次已失效则直接丢弃，不回填、不弹失败提示。
                let finished = loaded
                let failures = failedCount
                let oversized = oversizedCount
                let budgetRejected = budgetRejectedCount
                // 审计 16 项第 2 项：本批读完，断开 loadNext 自引用环。
                loadNext = nil
                self.clearTrackedAttachmentLoads(for: generation)
                DispatchQueue.main.async { [weak self] in
                    guard let self = self, self.attachmentGeneration == generation else { return }
                    self.attachments = finished.compactMap { $0 }
                    self.refreshAttachUI()
                    // B6：本批就绪，进度在原位淡出。
                    self.hideAttachmentProgress()
                    if failures > 0 || budgetRejected > 0 {
                        var parts: [String] = []
                        if failures > 0 {
                            parts.append(oversized > 0
                                ? NSString.localizedStringWithFormat(NSLocalizedString("feedback.attachments_failed_with_oversized", comment: "") as NSString, failures, oversized) as String
                                : NSString.localizedStringWithFormat(NSLocalizedString("feedback.attachments_failed", comment: "") as NSString, failures) as String)
                        }
                        if budgetRejected > 0 {
                            parts.append(String(format: NSLocalizedString("feedback.attachments_over_budget", comment: ""), budgetRejected))
                        }
                        BearyToast.show(in: self.view, message: parts.joined(separator: NSLocalizedString("common.semicolon_separator", comment: "")))
                    }
                    // The next explicit submit tap owns this now-visible selection.
                }
                return
            }
            let index = nextIndex
            nextIndex += 1
            lock.unlock()
            // 代次已失效时不再发起新的读取；在途的那一项由回调内的代次检查拦截。
            // 审计 16 项第 2 项：代次失效即链路终点，断开自引用环。
            guard self.attachmentGeneration == generation else {
                loadNext = nil
                return
            }
            let provider = results[index].itemProvider
            if provider.canLoadObject(ofClass: UIImage.self) {
                let progress = provider.loadObject(ofClass: UIImage.self) { [weak self] object, _ in
                    defer { loadNext?() }
                    // B6：每完成一项（成功与失败都算）回主线程计一次已读数；
                    // 派发在 defer 的 loadNext 之前，计数一定先于整批就绪回调。
                    DispatchQueue.main.async { [weak self] in self?.noteAttachmentReadFinished(generation: generation) }
                    // 审计 N5：代次已失效时不做 jpeg 转换，避免为已丢弃的批次分配内存。
                    guard let self = self, self.attachmentGeneration == generation else { return }
                    guard let image = object as? UIImage,
                          let jpeg = BearyImagePrep.jpegData(image) else {
                        lock.lock()
                        failedCount += 1
                        lock.unlock()
                        return
                    }
                    lock.lock()
                    // 审计 N5 预算：本项加入后超 50MB 则跳过不存，已接受的不动。
                    if loadedBytes + jpeg.data.count > Self.feedbackAttachmentBatchBudgetBytes {
                        budgetRejectedCount += 1
                    } else {
                        loadedBytes += jpeg.data.count
                        loaded[index] = Attachment(data: jpeg.data, mimeType: "image/jpeg", fileName: "feedback-image-\(index + 1).jpg")
                    }
                    lock.unlock()
                }
                self.trackAttachmentLoad(progress, generation: generation)
            } else if provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier) {
                let progress = provider.loadFileRepresentation(forTypeIdentifier: UTType.movie.identifier) { [weak self] url, _ in
                    defer { loadNext?() }
                    // B6：同图片分支，每完成一项回主线程计一次已读数。
                    DispatchQueue.main.async { [weak self] in self?.noteAttachmentReadFinished(generation: generation) }
                    guard let self = self, self.attachmentGeneration == generation else { return }
                    guard let urlValue = url else {
                        lock.lock()
                        failedCount += 1
                        lock.unlock()
                        return
                    }
                    // 审计 P2-26：视频先查大小再读——超过 50MB 不读入内存（邮箱附件与
                    // 内存双重保护），计失败并在汇总提示里单独说明超限个数。
                    if let attrs = try? FileManager.default.attributesOfItem(atPath: urlValue.path),
                       let size = attrs[.size] as? NSNumber, size.intValue > 50 * 1024 * 1024 {
                        lock.lock()
                        failedCount += 1
                        oversizedCount += 1
                        lock.unlock()
                        return
                    }
                    // 审计 16 项第 3 项：预算按实际字节数结算——已知大小只做读前预判
                    // （已超剩余预算则不读不存），不提前扣账；读失败不占预算；
                    // 大小未知时有上限读取（最多读剩余预算 + 1 字节），超了按预算拒绝。
                    var knownSize: Int?
                    if let attrs = try? FileManager.default.attributesOfItem(atPath: urlValue.path),
                       let size = attrs[.size] as? NSNumber {
                        knownSize = size.intValue
                    }
                    lock.lock()
                    if let knownSize = knownSize,
                       loadedBytes + knownSize > Self.feedbackAttachmentBatchBudgetBytes {
                        budgetRejectedCount += 1
                        lock.unlock()
                        return
                    }
                    let remainingBudget = Self.feedbackAttachmentBatchBudgetBytes - loadedBytes
                    lock.unlock()
                    // 审计 N5：读文件前再查一次代次，避免为已失效批次分配 Data。
                    guard self.attachmentGeneration == generation else { return }
                    let data: Data?
                    if knownSize != nil {
                        data = try? Data(contentsOf: urlValue)
                    } else {
                        // 大小未知：有上限读取；剩余预算已空时直接按预算拒绝。
                        guard remainingBudget >= 0 else {
                            lock.lock()
                            budgetRejectedCount += 1
                            lock.unlock()
                            return
                        }
                        data = Self.boundedData(contentsOf: urlValue, maxBytes: remainingBudget + 1)
                    }
                    guard let data = data else {
                        lock.lock()
                        failedCount += 1
                        lock.unlock()
                        return
                    }
                    let ext = urlValue.pathExtension.lowercased()
                    let mime: String
                    if ext == "mov" {
                        mime = "video/quicktime"
                    } else if ext == "mp4" {
                        mime = "video/mp4"
                    } else {
                        mime = "application/octet-stream"
                    }
                    let name = urlValue.lastPathComponent.isEmpty ? "feedback-video-\(index + 1).mov" : urlValue.lastPathComponent
                    lock.lock()
                    // 实际字节数结算：查大小后文件变大、或大小未知时读满上限的，
                    // 都按预算拒绝、不存。
                    if loadedBytes + data.count > Self.feedbackAttachmentBatchBudgetBytes {
                        budgetRejectedCount += 1
                        lock.unlock()
                        return
                    }
                    loadedBytes += data.count
                    loaded[index] = Attachment(data: data, mimeType: mime, fileName: name)
                    lock.unlock()
                }
                self.trackAttachmentLoad(progress, generation: generation)
            } else {
                // B6：不支持的类型也算完成一项（先派发计数，再 loadNext，
                // 计数一定先于整批就绪回调）。
                DispatchQueue.main.async { [weak self] in self?.noteAttachmentReadFinished(generation: generation) }
                lock.lock()
                failedCount += 1
                lock.unlock()
                loadNext?()
            }
        }
        loadNext?()
    }

    // MARK: - UITextViewDelegate / 键盘

    func textViewDidChange(_ textView: UITextView) {
        delivery.cancelOrdinaryFeedback()
        placeholderLabel.isHidden = !textView.text.isEmpty
        // 关内滚后固有高随内容变，显式失效确保容器同帧长高／回缩。
        textView.invalidateIntrinsicContentSize()
        updateSubmitEnabled()
    }

    // 审计 15 项第 10 项：与编辑器同口径——键盘帧转窗口坐标后算与滚动区
    // （底锚安全区）的实际遮挡，跟随系统时长与曲线；浮动键盘、分屏、
    // 高度变化只发 WillChangeFrame 时同样跟上，不再按屏幕高度全量垫。
    @objc private func keyboardWillShow(_ note: Notification) {
        guard let value = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue else { return }
        let frameInView = view.convert(value.cgRectValue, from: nil)
        // 浮动键盘停在中部未贴底时不垫 inset（helper 内判贴底），
        // 只把光标滚到键盘上方；贴底键盘按遮挡 + 12 垫。
        view.layoutIfNeeded()
        // 2026-12-14 键盘批统一口径：inset = 遮挡 + 12（helper 内算，不再
        // 只在键盘与输入框相交时垫）；光标滚到距键盘顶 ≥24——取光标矩形
        // 而非整框，框高时不整框上顶。
        let caretRect: CGRect
        if let range = textView.selectedTextRange {
            caretRect = view.convert(textView.caretRect(for: range.start), from: textView)
        } else {
            caretRect = view.convert(textView.bounds, from: textView)
        }
        KeyboardInset.apply(to: scrollView, keyboardFrame: frameInView, focusedRect: caretRect, in: view, note: note)
    }

    @objc private func keyboardWillHide(_ note: Notification) {
        KeyboardInset.reset(scrollView, note: note)
    }
}
