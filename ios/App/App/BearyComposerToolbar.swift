import UIKit
import CoreLocation
import Photos
import PhotosUI
import UniformTypeIdentifiers
import CoreText

// O-2 拆分：编辑器工具栏／底部元信息行／状态行（自 BearyComposerViewController.swift 纯搬移，零行为变化）

extension BearyComposerViewController {

    // MARK: - 工具栏（C1：左 [图片][引用][定位][@][标签][表情]、右 [字数圆环]；

    // 草稿 pill 已随编辑器改版（2026-10-29）移到顶栏发布钮左边，不再在此处；
    // 容器贴键盘上方、不在内容栈里，见 buildLayout；本函数只布容器内部，
    // 分隔线 + 工具行约束不变，工具行左右仍与内容栈边距同宽 16）

    /// 工具栏图标钮五件套（图 → 无障碍名 → 墨色 → 点按 → 按压反馈），8 钮共用；
    /// 图标由调用方按各自取图口径解好传入（定位钮走 BearyLocationIcon，其余走 BearyIconImages）。
    func configureToolButton(button: UIButton, icon: UIImage?, label: String, action: Selector) {
        button.setImage(icon, for: .normal)
        button.accessibilityLabel = label
        button.tintColor = BearyColors.ink
        button.addTarget(self, action: action, for: .touchUpInside)
        button.bearyAddPressFeedback()
    }

    func buildToolbarRow() {
        toolbarSeparator.backgroundColor = BearyColors.line
        let toolRow = UIStackView()
        toolRow.axis = .horizontal
        // 第 7 轮属实项 4：八个工具钮均为 24 视觉 + BearyHit44Button（每侧向外扩 10 至 44 热区），
        // 工具间中心距须 ≥44 才零重叠。原间距 16 → 中心距 24+16=40、重叠 44+44−40=4pt，
        // 重叠带按 hitTest 顺序归后一个钮。现间距 20 → 中心距 24+20=44、重叠 44+44−44=0。
        // 只动本行间距：视觉仍 24、Hit44 定义不动、不改全局样式 token、不收进菜单。
        // 109 的 16 是为挤草稿文案微收的旧值；窄屏文案保全改由 applyDraftStatusToolbarFit
        // 只切文案显隐；D4：间距只在 20 装不下容器时自适应收窄（下限 12），
        // cap 随间距同步收，故不重现热区重叠。
        toolRow.spacing = 20 // beary-lint: allow
        toolRow.alignment = .center
        // P1-26：工具栏图标钮按功能命名（图标本身无文字，VoiceOver 否则无读法）。
        // D-G7：网页 .icon-btn 默认墨色（editor-tools 的 .nb 灰规则不适用这三个钮），工具钮灰改墨。
        // 模板钮：工具栏首位（先选模板再写；其余八钮内容顺序不动、表情仍最后）。
        configureToolButton(button: templateToolButton, icon: BearyIconImages.image(named: "icon_file_text", pointSize: 24), label: NSLocalizedString("template.composer.tool_label", comment: ""), action: #selector(didTapTemplateTool))
        configureToolButton(button: imageToolButton, icon: BearyIconImages.image(named: "icon_image", pointSize: 24), label: NSLocalizedString("timeline.composer.add_image", comment: ""), action: #selector(didTapAddImage))
        // 语音日记：图片钮后第 2 位（icon_mic 在官方手绘包内已有），
        // 与图片钮同款 24pt＋Hit44＋按压反馈；点按出「录音／从文件导入」
        // （见 didTapVoice），不走 Plus 门。
        configureToolButton(button: voiceToolButton, icon: BearyIconImages.image(named: "icon_mic", pointSize: 24), label: NSLocalizedString("composer.voice.add", comment: ""), action: #selector(didTapVoice))
        // 文件附件：语音钮后第 3 位（icon_attachment 在官方手绘包内已有），
        // 与图片钮同款 24pt＋Hit44＋按压反馈；只收文档（见 didTapAddFile）。
        configureToolButton(button: fileToolButton, icon: BearyIconImages.image(named: "icon_attachment", pointSize: 24), label: NSLocalizedString("attachment.add", comment: ""), action: #selector(didTapAddFile))
        // 左组顺序：模板 → 图片 → 语音 → 文件 → 引用 → 定位 → 标签 → 表情（2026-11-27 Li 定：工具栏按内容顺序排，表情无对应内容区、放最后；模板是落笔前的选择、放首位；天气钮已删，天气自动显示在底部元信息行）。
        configureToolButton(button: locationToolButton, icon: BearyLocationIcon.image(pointSize: 24), label: NSLocalizedString("timeline.composer.add_location", comment: ""), action: #selector(didTapLocationTool))
        configureToolButton(button: emoteToolButton, icon: BearyIconImages.image(named: "icon_mood", pointSize: 24), label: NSLocalizedString("emote_picker.composer_title", comment: ""), action: #selector(didTapEmoteTool))
        configureToolButton(button: quoteToolButton, icon: BearyIconImages.image(named: "icon_quote", pointSize: 24), label: NSLocalizedString("timeline.composer.quote", comment: ""), action: #selector(didTapQuoteTool))
        configureToolButton(button: tagToolButton, icon: BearyIconImages.image(named: "icon_tag", pointSize: 24), label: NSLocalizedString("timeline.composer.add_tag", comment: ""), action: #selector(didTapTagTool))
        toolbarContainer.translatesAutoresizingMaskIntoConstraints = false
        toolbarSeparator.translatesAutoresizingMaskIntoConstraints = false
        toolRow.translatesAutoresizingMaskIntoConstraints = false
        for button in [templateToolButton, imageToolButton, voiceToolButton, fileToolButton, quoteToolButton, locationToolButton, tagToolButton, emoteToolButton] {
            button.translatesAutoresizingMaskIntoConstraints = false
            button.widthAnchor.constraint(equalToConstant: 24).isActive = true
            button.heightAnchor.constraint(equalToConstant: 24).isActive = true
        }
        // 容器已由 buildLayout 加到 view 顶栏下方（固定），这里不再进内容栈。
        toolbarContainer.addSubview(toolbarSeparator)
        // 窄屏 5 项之 3：草稿状态独立行（工具栏上方、工具行之上）：文案＋重试钮，
        // 平时隐藏＋0 高（见 setDraftStatusBannerVisible）；任务2 改为补位行——
        // 只在工具行文案放不下（窄屏）时补全文案、level 0 时另带重试钮，
        // 工具行能放下文案时本行不重复文案（见 applyDraftStatusToolbarFit）。
        // 文案与 draftStatusLabel 同源（见 updateDraftStatusLabel），重试只重跑
        // saveDraftNow（见 didTapDraftStatusRetry），不另起保存语义；重试钮只在
        // 写盘失败（level 0）时显示，图片未保存（level 1）时隐藏（见
        // applyDraftStatusToolbarFit，P1-8：重跑保存救不回图，失败图点图片重试）。
        draftStatusBanner.axis = .horizontal
        draftStatusBanner.spacing = 8 // beary-lint: allow
        draftStatusBanner.alignment = .center
        draftStatusBanner.translatesAutoresizingMaskIntoConstraints = false
        // P2-12：说明行跟随系统字号（captionFont = 12 regular scaled，规范 §11），
        // 宽度不足时换行、不截尾；横向抗压降到 749（与 draftStatusLabel 同款），
        // 大字号下说明先让宽换行、重试钮（required）另排保全——两者同为 required
        // 时超宽无解、系统任意破一条。横幅高约束显示时即停用（见
        // setDraftStatusBannerVisible），换行可长高。
        draftStatusBannerLabel.font = BearyDynamicType.captionFont()
        draftStatusBannerLabel.adjustsFontForContentSizeCategory = true
        draftStatusBannerLabel.numberOfLines = 0
        draftStatusBannerLabel.lineBreakMode = .byWordWrapping
        draftStatusBannerLabel.setContentCompressionResistancePriority(UILayoutPriority(749), for: .horizontal)
        draftStatusRetryButton.setTitle("重试", for: .normal)
        draftStatusRetryButton.setTitleColor(BearyColors.ink, for: .normal)
        // P2-12：重试钮 13 semibold 跟随系统字号（原字号为默认基准）。
        draftStatusRetryButton.titleLabel?.font = BearyDynamicType.buttonSmallFont()
        draftStatusRetryButton.titleLabel?.adjustsFontForContentSizeCategory = true
        draftStatusRetryButton.contentEdgeInsets = UIEdgeInsets(top: 6, left: 10, bottom: 6, right: 10) // beary-lint: allow
        draftStatusRetryButton.accessibilityLabel = "重试保存草稿"
        draftStatusRetryButton.addTarget(self, action: #selector(didTapDraftStatusRetry), for: .touchUpInside)
        draftStatusRetryButton.bearyAddPressFeedback()
        draftStatusRetryButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        draftStatusBanner.addArrangedSubview(draftStatusBannerLabel)
        draftStatusBanner.addArrangedSubview(UIView())
        draftStatusBanner.addArrangedSubview(draftStatusRetryButton)
        draftStatusBanner.isHidden = true
        toolbarContainer.addSubview(draftStatusBanner)
        toolbarContainer.addSubview(toolRow)
        toolRow.addArrangedSubview(templateToolButton)
        toolRow.addArrangedSubview(imageToolButton)
        toolRow.addArrangedSubview(voiceToolButton)
        toolRow.addArrangedSubview(fileToolButton)
        toolRow.addArrangedSubview(quoteToolButton)
        toolRow.addArrangedSubview(locationToolButton)
        toolRow.addArrangedSubview(tagToolButton)
        toolRow.addArrangedSubview(emoteToolButton)
        // v6-5：字数圆环并进左侧图标组——不再被 spacer 顶到右端；圆环本身不是按钮，
        // 与表情钮之间无热区重叠问题，故表情→圆环用自定义间距 8（见下方 setCustomSpacing），
        // 不占 toolRow.spacing 的 20；数字已隐藏，只留圆环。
        // v6-6：正文区草稿保存文案组（draftStatusGroup，图标＋文案＋级别逻辑全在 buildStatusRow/
        // updateDraftStatusLabel）挪到工具栏右端（spacer 之后）；109：已保存态文案优先保全、
        // 320 宽兜底只留对勾（见 applyDraftStatusToolbarFit），不再先截断。组本身在 buildStatusRow
        // 里才配好轴向与子项，此处只定它在工具栏里的位置。
        charGroupStack.axis = .horizontal
        charGroupStack.spacing = 6 // beary-lint: allow
        charGroupStack.alignment = .center
        charGroupStack.translatesAutoresizingMaskIntoConstraints = false
        charRingView.translatesAutoresizingMaskIntoConstraints = false
        charCountLabel.translatesAutoresizingMaskIntoConstraints = false
        charCountLabel.isHidden = true  // 数字与圆环均已隐藏（正文不限字，见 updateCountLabel）。
        charGroupStack.addArrangedSubview(charRingView)
        charGroupStack.addArrangedSubview(charCountLabel)
        toolRow.addArrangedSubview(charGroupStack)
        let spacer = UIView()
        toolRow.addArrangedSubview(spacer)
        toolRow.addArrangedSubview(draftStatusGroup)
        // 第 7 轮属实项 4：只有 7 段工具钮之间的间距参与热区重叠，正常为 20（toolRow.spacing）。
        // 其余 3 段不夹两个热区，可收窄以保窄屏装得下，spacer 本身吸 slack：
        // 表情→圆环 8（圆环不可点），圆环→spacer 0、spacer→草稿组 0。
        // 按此算：320 宽容器 288 时只留对勾态、字数未超限总宽 = 8×24 + 7×12 + 8 + 18 + 15 = 317 > 288，
        // 间距下限 12 也装不下（超约 14pt）；字数超限（圆环组约 59）时只留对勾也约 358 > 288，
        // 草稿状态改走独立行（见 applyDraftStatusToolbarFit）；320 宽无 iOS 16 设备，
        // 真机上到不了这档，不另做分支。
        toolRow.setCustomSpacing(8, after: emoteToolButton)
        toolRow.setCustomSpacing(0, after: charGroupStack)
        toolRow.setCustomSpacing(0, after: spacer)
        toolbarToolRow = toolRow
        // U3：初始间距 20 同步七钮横向热区 cap（= 间距 / 2 = 10，相邻热区相接不叠）。
        setToolbarToolRowSpacing(toolRow.spacing, in: toolRow)
        // 窄屏 5 项之 3：工具行顶锚两档——独立行隐藏时锚分隔线（原 12 间距），
        // 独立行显示时锚独立行底（8 间距）；两档互斥切换，见
        // setDraftStatusBannerVisible（只在显隐翻转时切换，不成布局环）。
        let toolRowTopToSeparator = toolRow.topAnchor.constraint(equalTo: toolbarSeparator.bottomAnchor, constant: 12)
        toolRowTopToSeparator.isActive = true
        toolbarToolRowTopToSeparatorConstraint = toolRowTopToSeparator
        toolbarToolRowTopToBannerConstraint = toolRow.topAnchor.constraint(equalTo: draftStatusBanner.bottomAnchor, constant: 8)
        let bannerHeight = draftStatusBanner.heightAnchor.constraint(equalToConstant: 0)
        bannerHeight.isActive = true
        draftStatusBannerHeightConstraint = bannerHeight
        NSLayoutConstraint.activate([
            toolbarSeparator.topAnchor.constraint(equalTo: toolbarContainer.topAnchor),
            toolbarSeparator.leadingAnchor.constraint(equalTo: toolbarContainer.leadingAnchor),
            toolbarSeparator.trailingAnchor.constraint(equalTo: toolbarContainer.trailingAnchor),
            toolbarSeparator.heightAnchor.constraint(equalToConstant: 0.5),
            draftStatusBanner.topAnchor.constraint(equalTo: toolbarSeparator.bottomAnchor, constant: 8),
            draftStatusBanner.leadingAnchor.constraint(equalTo: toolbarContainer.leadingAnchor),
            draftStatusBanner.trailingAnchor.constraint(equalTo: toolbarContainer.trailingAnchor),
            toolRow.leadingAnchor.constraint(equalTo: toolbarContainer.leadingAnchor),
            toolRow.trailingAnchor.constraint(equalTo: toolbarContainer.trailingAnchor),
            toolRow.bottomAnchor.constraint(equalTo: toolbarContainer.bottomAnchor, constant: -6),
            // 审计三轮第 1 项：工具行高至少 44——此前行高由 24pt 钮撑着只有 24，
            // Hit44 向外扩的 10pt 超出栈边界、命中测试到不了；行高 44 后扩区全在行内，
            // 图标仍 24；第 7 轮属实项 4：工具间距 16→20（见 buildToolbarRow 开头），
            // 窄屏保全逻辑（applyDraftStatusToolbarFit）只切文案显隐，间距只在装不下时自适应收窄（见 D4）。
            toolRow.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
        // 编辑模式：无草稿流，但 pill 可见（DF-3：网页 openDraftBox 在 editingId 时
        // 直接 return，pill 可见但点开无动作；didTapDraftBox 编辑态已直接 return，
        // 故这里不再隐藏 pill）；引用钮保留（C6：编辑模式引用可改可删）。
        // 工具栏已不在内容栈里，不再设栈间距（旧 setCustomSpacing 已删）。
    }

    /// 审计第 25 项：草稿钮已是纯图标（v6-3），计数不再画在钮上，真实计数
    /// 只在草稿箱内可见、由草稿箱自己读取——编辑器侧不再为 pill 读整库：
    /// updateDraftPillCount（ioQueue 整库读 + loadAll().count）与
    /// setDraftPillCount（参数已不使用、只调宽度刷新）整段删除，
    /// 各调用点直接刷固定按钮规格。草稿保存/读取语义本身一字不动；
    /// saveDraftNow 回读循环仍保留——它用于确认本篇是否落盘成功，
    /// 不是 pill 计数（见该处注释）。
    /// 草稿钮显式宽度（v6 纯图标版）：固定 44，与图标热区一致；旧“按标题算宽”
    /// 口径随文字 pill 一并作废（标题算宽曾把 pill 压成“...”的历史教训不再适用）。
    func refreshDraftPillWidth() {
        draftPillWidthConstraint?.constant = 44
    }

    /// C1：引用入口之一（工具栏引用钮）开关 qp-mode 面板（C6：编辑模式也可改引用，不再早退）。
    @objc func didTapQuoteTool() {
        // P1-14：冻结之外的第二道守卫（按钮禁用本已拦点按，防其他调用路径）。
        if isPublishing {
            showToast(message: isEditMode ? BearyRepeatedCopy.saving : BearyRepeatedCopy.publishing)
            return
        }
        setQuotePanelOpen(!quotePanelOpen)
    }

    /// 标签完整版（2026-11-18）：工具栏 # 钮——弹标签选择器（可挑旧标签、可新建）；
    /// 确定后把选中列记进 selectedTags 并刷新标签 chips 行。
    @objc func didTapTagTool() {
        BearyTagPicker.show(from: self, selected: selectedTags) { [weak self] tags in
            guard let self = self else { return }
            self.selectedTags = tags
            self.refreshTagsRow()
            self.updatePublishState()
        }
    }

    /// 模板钮：弹模板选择底 sheet（预置 5 套＋自定义）；选定后按正文是否为空
    /// 决定直接套用还是先问（保留插入／清空重套）。
    @objc func didTapTemplateTool() {
        // P1-14：冻结之外的第二道守卫（按钮禁用本已拦点按，防其他调用路径）。
        if isPublishing {
            showToast(message: isEditMode ? BearyRepeatedCopy.saving : BearyRepeatedCopy.publishing)
            return
        }
        // 模板桶账号：与 makeBookMenu 同款口径（当前登录 id，游客哨兵 −1），
        // 模板与日记本共用同一账号桶。
        BearyTemplatePicker.show(from: self, accountId: SessionManager.shared.currentUser?.id ?? -1, onSelect: { [weak self] template in
            guard let self = self else { return }
            self.applyTemplate(template)
        }, onSaveAsTemplate: { [weak self] in
            self?.saveCurrentBodyAsTemplate()
        })
    }

    /// 套用模板：正文为空直接套；已有正文先问——保留正文插入，还是清空重套。
    func applyTemplate(_ template: BearyDiaryTemplate) {
        guard !template.body.isEmpty else { return }
        if trimmedContent().isEmpty {
            applyTemplateBody(template.body, replacing: true)
            return
        }
        BearyConfirmSheet.show(from: self, title: NSLocalizedString("template.apply.title", comment: ""), message: NSLocalizedString("template.apply.message", comment: ""), actions: [
            BearyConfirmSheet.Action(title: NSLocalizedString("template.apply.insert", comment: ""), style: .default) { [weak self] in
                guard let self = self else { return }
                self.applyTemplateBody(template.body, replacing: false)
            },
            BearyConfirmSheet.Action(title: NSLocalizedString("template.apply.replace", comment: ""), style: .destructive) { [weak self] in
                guard let self = self else { return }
                self.applyTemplateBody(template.body, replacing: true)
            },
            BearyConfirmSheet.Action(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel),
        ])
    }

    /// 套用模板正文：走 insertText（触发 textViewDidChange，计数／发布态／
    /// 草稿保存／仅表情字号全走现有口径）；清空重套时先全选再插，光标落到
    /// 第一小标题后的空行上、接着写；保留插入时前后缺换行自动补一个，免得
    /// 模板小标题粘在旧文同一行。
    func applyTemplateBody(_ body: String, replacing: Bool) {
        if textView.markedTextRange != nil {
            textView.unmarkText()
        }
        textView.becomeFirstResponder()
        if replacing {
            textView.selectedRange = NSRange(location: 0, length: (textView.attributedText ?? NSAttributedString()).length)
            textView.insertText(body)
            let nsBody = body as NSString
            let firstNewline = nsBody.range(of: "\n")
            if firstNewline.location != NSNotFound {
                textView.selectedRange = NSRange(location: firstNewline.location + 1, length: 0)
            }
            return
        }
        var padded = body
        let raw = textView.text ?? ""
        let nsRaw = raw as NSString
        let cursor = min(max(textView.selectedRange.location, 0), nsRaw.length)
        if cursor > 0 && nsRaw.character(at: cursor - 1) != 10 {
            padded = "\n" + padded
        }
        if cursor < nsRaw.length && nsRaw.character(at: cursor) != 10 {
            padded = padded + "\n"
        }
        textView.insertText(padded)
    }

    /// 存为模板：当前正文（committedContent 口径，含 [mood:]/[gif:] 记号）
    /// 存一份；名字走输入底 sheet，默认取正文首行。
    func saveCurrentBodyAsTemplate() {
        let body = trimmedContent()
        guard !body.isEmpty else {
            showToast(message: NSLocalizedString("template.empty_body.toast", comment: ""))
            return
        }
        let firstLine = body.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.first(where: { !$0.isEmpty }) ?? ""
        let defaultName = String(firstLine.prefix(20))
        BearyInputSheet.show(from: self, title: NSLocalizedString("template.picker.save_title", comment: ""), message: NSLocalizedString("template.picker.save_message", comment: ""), placeholder: NSLocalizedString("template.picker.save_placeholder", comment: ""), initialText: defaultName.isEmpty ? nil : defaultName, keyboardType: .default, emptyTextMessage: NSLocalizedString("template.picker.name_required", comment: ""), onConfirm: { [weak self] raw in
            guard let self = self else { return }
            let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else {
                self.showToast(message: NSLocalizedString("template.picker.name_required", comment: ""))
                return
            }
            let accountId = SessionManager.shared.currentUser?.id ?? -1
            if BearyDiaryTemplateStore.saveTemplate(accountId: accountId, name: name, body: body) != nil {
                self.showToast(message: NSLocalizedString("template.saved.toast", comment: ""))
            } else {
                self.showToast(message: NSLocalizedString("template.picker.save_failed", comment: ""))
            }
        })
    }

    /// 标签完整版（2026-11-18）：标签 chips 行刷新。无标签时整行隐藏、不占位；
    /// 有标签时每枚 chip 显示“#标签 ×”，点按移除该标签（不弹选择器）。
    func refreshTagsRow() {
        for view in tagsStackView.arrangedSubviews {
            tagsStackView.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        guard !selectedTags.isEmpty else {
            tagsScrollView.isHidden = true
            contentStack.setCustomSpacing(0, after: tagsScrollView)
            // 标签行塌掉改内容栈高，正文高滞留则底部留空（同 refreshQuoteSection）。
            updateTextViewHeight()
            updatePreferredContentSize()
            return
        }
        for (index, tag) in selectedTags.enumerated() {
            let chip = BearyTagChip.make(
                tag: tag,
                cornerRadius: 999,
                contentInsets: BearySpacing.chipInsets,
                titleSuffix: " ×",
                target: self,
                action: #selector(didTapTagChip(_:)),
                makeButton: { BearyHit44Button(type: .system) }
            )
            chip.titleLabel?.numberOfLines = 1
            // 展示审计 G5-16：单个标签不截断——本行横向滚动、chip 按内容宽，
            // 不设尾部截断模式（原 byTruncatingTail 是留后患的口径，与规范不一致）。
            chip.titleLabel?.adjustsFontSizeToFitWidth = false
            chip.layer.masksToBounds = true
            chip.tag = index
            chip.bearyAddPressFeedback()
            chip.accessibilityLabel = "移除标签 " + tag
            tagsStackView.addArrangedSubview(chip)
        }
        tagsScrollView.isHidden = false
        // 标签行现为内容栈最末一行（2026-11-27 @ 与标签行挪到底部），
        // 有标签时也不留 after 间距，不在滚动区底留尾巴空白。
        contentStack.setCustomSpacing(0, after: tagsScrollView)
        // 标签行出现改内容栈高，正文高滞留则底部留空（同 refreshQuoteSection）。
        updateTextViewHeight()
        updatePreferredContentSize()
    }

    /// 标签 chip 点按：按下标移除该标签（标题含 × 后缀，不从标题反解析原文）。
    @objc func didTapTagChip(_ sender: UIButton) {
        guard sender.tag < selectedTags.count else { return }
        selectedTags.remove(at: sender.tag)
        refreshTagsRow()
        updatePublishState()
    }

    // MARK: - C1 选择条与已选 Chip 行（替代旧附加选项栏）





    /// 选择条总口：选择条已随 @ 删除而整组拆除，只剩滚动底锚与 chip 行刷新。
    func refreshToolStrip() {
        updateScrollBottomAnchoring()
        refreshSelectedChips()
        updatePreferredContentSize()
    }

    // MARK: - 底部元信息行与选地点面板（2026-11-18 定位重做，预览 v2）


    /// 底部元信息行搭建：进 contentStack 最末（引用卡下方、工具栏上方），
    /// 定位钮（图钉＋地名，点按重开选地点面板）＋天气 chip（图标＋天气名＋
    /// 气温，仅展示、不可点）＋尾部弹性空位（两项左对齐）。无地点时天气
    /// chip 在左下角；有地点时天气 chip 在定位右边（见 refreshMetaRow）。
    func buildMetaRow() {
        metaRowStack.axis = .horizontal
        metaRowStack.spacing = 8 // beary-lint: allow
        metaRowStack.alignment = .center
        metaRowStack.translatesAutoresizingMaskIntoConstraints = false
        locationMetaButton.translatesAutoresizingMaskIntoConstraints = false
        locationMetaButton.tintColor = BearyColors.gray
        // 地址完整显示（2026-12-13 Li 定）：不省略号截断，长地址换行，
        // 天气 chip 排在地址右边同行。图钉＋标签自钉进 UIControl 容器：
        // 容器无 intrinsic，宽由约束链＋标签 intrinsic 推导；用 UIButton
        // 时其 intrinsic 不算自钉子视图，stack 分宽塌陷、地址逐字竖排。
        locationMetaIconView.image = BearyLocationIcon.image(pointSize: 16)
        locationMetaIconView.tintColor = BearyColors.gray
        locationMetaIconView.translatesAutoresizingMaskIntoConstraints = false
        locationMetaIconView.setContentHuggingPriority(.required, for: .horizontal)
        locationMetaIconView.setContentCompressionResistancePriority(.required, for: .horizontal)
        locationMetaLabel.font = BearyDynamicType.secondaryFont()
        locationMetaLabel.adjustsFontForContentSizeCategory = true
        locationMetaLabel.textColor = BearyColors.gray
        locationMetaLabel.numberOfLines = 0
        // 按字换行：长英文/数字 token 也能断行完整显示，不溢出不截断。
        locationMetaLabel.lineBreakMode = .byCharWrapping
        locationMetaLabel.translatesAutoresizingMaskIntoConstraints = false
        locationMetaLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        locationMetaLabel.setContentCompressionResistancePriority(.required, for: .vertical)
        locationMetaIconView.isUserInteractionEnabled = false
        locationMetaLabel.isUserInteractionEnabled = false
        locationMetaButton.isAccessibilityElement = true
        locationMetaButton.accessibilityTraits = .button
        locationMetaButton.addSubview(locationMetaIconView)
        locationMetaButton.addSubview(locationMetaLabel)
        NSLayoutConstraint.activate([
            locationMetaIconView.leadingAnchor.constraint(equalTo: locationMetaButton.leadingAnchor),
            locationMetaIconView.topAnchor.constraint(equalTo: locationMetaLabel.topAnchor),
            locationMetaLabel.leadingAnchor.constraint(equalTo: locationMetaIconView.trailingAnchor, constant: BearySpacing.iconTextGap),
            locationMetaLabel.trailingAnchor.constraint(equalTo: locationMetaButton.trailingAnchor),
            locationMetaLabel.topAnchor.constraint(equalTo: locationMetaButton.topAnchor),
            locationMetaLabel.bottomAnchor.constraint(equalTo: locationMetaButton.bottomAnchor),
        ])
        locationMetaButton.addTarget(self, action: #selector(didTapMetaLocationRow), for: .touchUpInside)
        locationMetaButton.bearyAddPressFeedback()
        locationMetaButton.setContentHuggingPriority(.required, for: .horizontal)
        // 压缩抵抗高于尾部 spacer、低于天气 chip：行宽不够时先压 spacer、
        // 再让地址换行，天气 chip 保持完整宽度排在地址右边。
        locationMetaButton.setContentCompressionResistancePriority(UILayoutPriority(251), for: .horizontal)
        locationMetaButton.setContentCompressionResistancePriority(.required, for: .vertical)
        // 天气 chip：与旧 chip 行同款 pill 样式（圆角 999、surface2 底、
        // 内边距 7/12/7/12、13 号字），移到底部元信息行后平时仅作展示；
        // 取数失败变重试态时才可点按（点按按已选地点坐标重取，见 didTapWeatherChip）。
        BearyPillButton.configureDisplay(weatherChipButton)
        weatherChipButton.isHidden = true
        weatherChipButton.isUserInteractionEnabled = false
        weatherChipButton.addTarget(self, action: #selector(didTapWeatherChip), for: .touchUpInside)
        weatherChipButton.translatesAutoresizingMaskIntoConstraints = false
        weatherChipButton.setContentHuggingPriority(.required, for: .horizontal)
        weatherChipButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        metaRowSpacer.translatesAutoresizingMaskIntoConstraints = false
        metaRowSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        metaRowSpacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        metaRowStack.addArrangedSubview(locationMetaButton)
        metaRowStack.addArrangedSubview(weatherChipButton)
        metaRowStack.addArrangedSubview(metaRowSpacer)
        contentStack.addArrangedSubview(metaRowStack)
        contentStack.setCustomSpacing(0, after: metaRowStack)
        refreshMetaRow()
    }

    /// 底部元信息行刷新：定位钮（有地点才显）＋天气 chip（有天气才显）；
    /// 两者皆无时整行隐藏、不占位。
    /// animated 只在选定/清除地点时传 true：定位钮淡入＋天气 chip 位移
    /// （FLIP：先记 chip 旧帧，再改布局、按帧差反向位移、动画归零），
    /// 取消定位时 chip 滑回左下角；其余刷新直接换字，不带动效。
    /// 天气 chip 图标走 icon_wx_*，9 个天气资产已核齐全、无缺款；
    /// drizzle/hail/overcast 无专属静态图与中文名，就近取 rain/snow/cloudy
    /// 的图与名，不再隐藏。图标只是视觉辅助：accessibilityLabel 一律保留
    /// 完整表述（“天气：晴”），不只靠图标传达信息。
    /// 展示审计 G5-07：天气 chip 只留静态图标＋气温，不再叠加动态 Lottie
    /// 表情（引用面板行的天气 Lottie 不动）；定位切换时的位移保留。
    func refreshMetaRow(animated: Bool = false) {
        // 天气 chip 内容（原 refreshSelectedChips 的天气段，整段移入此处）。
        if let weather = selectedWeather, let name = BearyText.weatherNames[BearyText.weatherStaticKey(for: weather)] {
            weatherChipButton.isHidden = false
            let weatherTitle = selectedTemperature != nil ? "\(name) \(selectedTemperature!)°" : name
            weatherChipButton.setTitle(weatherTitle, for: .normal)
            let icon = BearyIconImages.image(named: "icon_wx_\(BearyText.weatherStaticKey(for: weather))", pointSize: 15)
            if icon == nil {
                BearyLog.debug(tag: "BearyComposer", "selected weather chip icon missing key=%@", weather)
            }
            weatherChipButton.setImage(icon, for: .normal)
            weatherChipButton.tintColor = BearyColors.ink
            weatherChipButton.titleEdgeInsets = UIEdgeInsets(top: 0, left: icon == nil ? 0 : 5, bottom: 0, right: 0) // beary-lint: allow
            weatherChipButton.accessibilityLabel = selectedTemperature != nil ? "天气：\(name) \(selectedTemperature!)°" : "天气：" + name
            weatherChipButton.accessibilityTraits = .staticText
            weatherChipButton.isUserInteractionEnabled = false
        } else if weatherRetryAvailable {
            // 取数失败重试态：只有“重试”两字、无图标，点按按已选地点坐标重取
            // （见 didTapWeatherChip）；无坐标的失败不亮此态，见 noteWeatherFetchFailed。
            weatherChipButton.isHidden = false
            weatherChipButton.setTitle(NSLocalizedString("common.retry", comment: ""), for: .normal)
            weatherChipButton.setImage(nil, for: .normal)
            weatherChipButton.titleEdgeInsets = .zero
            weatherChipButton.accessibilityLabel = NSLocalizedString("common.retry", comment: "")
            weatherChipButton.accessibilityTraits = .button
            weatherChipButton.isUserInteractionEnabled = true
        } else {
            weatherChipButton.isHidden = true
            weatherChipButton.setImage(nil, for: .normal)
            weatherChipButton.isUserInteractionEnabled = false
        }
        let hasLocation: Bool
        let locationName: String?
        if let location = selectedLocation, !location.isEmpty {
            hasLocation = true
            locationName = BearyLocationDisplay.dedupedAddressName(location.name ?? location.district ?? "")
        } else {
            hasLocation = false
            locationName = nil
        }
        // 动画只在定位显隐变化且天气 chip 可见时做：先记 chip 旧帧（未布局时
        // 帧为零，直接跳过位移、只落终态）。
        let hadLocation = !locationMetaButton.isHidden
        let chipFrameBefore = weatherChipButton.frame
        if hasLocation, let name = locationName {
            locationMetaButton.isHidden = false
            locationMetaLabel.text = name
            locationMetaButton.accessibilityLabel = "位置：\(name)，点按可重新选择"
        } else {
            locationMetaButton.isHidden = true
            locationMetaLabel.text = nil
        }
        metaRowStack.isHidden = locationMetaButton.isHidden && weatherChipButton.isHidden
        updatePreferredContentSize()
        // 元信息行在内容栈最底部、其高度计入 updateTextViewHeight 的 othersHeight：
        // 定位选定/清除、天气自动填回都会改它（显隐或 chip 高），却只调本函数、
        // 从不重算正文高，正文高滞留旧值、编辑器底部多一段死空白（定位后打字即见）。
        // 在此统一重算（恢复/重置流程已有各自的重算，本处再算一次只走 0.5pt 防抖门限）。
        updateTextViewHeight()
        guard animated, !UIAccessibility.isReduceMotionEnabled, view.window != nil,
              !weatherChipButton.isHidden, hadLocation != hasLocation,
              chipFrameBefore.width > 0 else {
            locationMetaButton.alpha = 1
            locationMetaButton.transform = .identity
            weatherChipButton.transform = .identity
            return
        }
        // FLIP：chip 从旧帧滑到新帧；定位钮出现时淡入（消失时已直接隐藏，不淡出）。
        view.layoutIfNeeded()
        let deltaX = chipFrameBefore.minX - weatherChipButton.frame.minX
        if deltaX != 0 {
            weatherChipButton.transform = CGAffineTransform(translationX: deltaX, y: 0)
        }
        if hasLocation {
            locationMetaButton.alpha = 0
        }
        UIView.animate(withDuration: BearyMotion.micro, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut], animations: {
            self.weatherChipButton.transform = .identity
            self.locationMetaButton.alpha = 1
        })
    }

    /// 点底部位置行重开选地点面板（重选或清除，与工具栏定位钮同款入口）。
    @objc func didTapMetaLocationRow() {
        presentLocationPickerSheet()
    }

    /// 天气取数失败后 chip 变重试态：点按按已选地点坐标重取（见 weatherRetryCoordinates）。
    @objc func didTapWeatherChip() {
        guard weatherRetryAvailable, let coords = weatherRetryCoordinates else { return }
        weatherRetryAvailable = false
        refreshMetaRow()
        refreshWeatherForLocation(latitude: coords.latitude, longitude: coords.longitude)
    }

    /// 弹出选地点底 sheet（2026-11-18 定位重做）：选定即落定（行显示、草稿
    /// 跟随保存；有坐标时天气跟新地点走）；点卡上 × 即清除（行隐藏、天气滑回左下角）。
    func presentLocationPickerSheet() {
        BearyLocationPicker.show(from: self, currentLocation: selectedLocation) { [weak self] location in
            guard let self = self else { return }
            self.selectedLocation = location
            self.refreshMetaRow(animated: true)
            self.scheduleDraftSave()
            // 有坐标时天气跟新地点走（无坐标的手输地名不改天气）。
            if let latitude = location.latitude, let longitude = location.longitude {
                self.refreshWeatherForLocation(latitude: latitude, longitude: longitude)
            }
        } onClear: { [weak self] in
            guard let self = self else { return }
            self.selectedLocation = nil
            self.weatherRetryAvailable = false
            self.weatherRetryCoordinates = nil
            self.refreshMetaRow(animated: true)
            self.scheduleDraftSave()
        }
    }

    @objc func didTapLocationTool() {
        // 同一时刻只开一个选择器：引用面板开着时不抢（与旧气泡同款守卫）。
        if quotePanelOpen {
            showToast(message: "请先关闭引用面板")
            return
        }
        if isPublishing {
            showToast(message: isEditMode ? BearyRepeatedCopy.saving : BearyRepeatedCopy.publishing)
            return
        }
        presentLocationPickerSheet()
    }

    /// 天气自动显示（2026-11-18 定位重做）：进编辑器即自动取当地天气，不再手动设。
    /// 已有天气时不重取（编辑回填/草稿恢复的已存天气优先）；无天气时按地点坐标
    /// 优先、GPS 其次、IP 回落的顺序取；失败静默（无 toast、不编假数据），有坐标
    /// 可重试时亮重试 chip（见 noteWeatherFetchFailed）。
    /// 多路入口（草稿恢复／编辑回填／草稿箱打开／重置空白／检查点恢复）都走这里，
    /// 代次守卫保证只有最后一次调用的回包落数。
    /// 先走自动填位置（见 autoFillLocationIfNeeded）：新篇无已存位置时先取当前
    /// 位置，位置在途时天气让路、等位置落定后按坐标取天气，不另起一路 GPS。
    func autoFillWeatherIfNeeded() {
        autoFillLocationIfNeeded()
        guard selectedWeather == nil else { return }
        // 选地点取数在途：不抢代次，等它落数（见 refreshWeatherForLocation）。
        guard !pickedLocationWeatherFetchInFlight else { return }
        // 新篇自动填位置在途：位置落定后按坐标取天气，不在此另起 GPS。
        guard !autoLocationFillInFlight else { return }
        weatherFetchGeneration += 1
        let generation = weatherFetchGeneration
        if let location = selectedLocation, location.hasCoordinates,
           let latitude = location.latitude, let longitude = location.longitude {
            fetchWeatherWith(latitude: latitude, longitude: longitude, generation: generation)
            return
        }
        // 开关关了：不发 GPS 请求，天气直接走 IP 回落（见 BearyAutoFetch 的开关口径）。
        guard BearyAutoFetch.isLocationEnabled else {
            fetchWeatherWith(latitude: nil, longitude: nil, generation: generation)
            return
        }
        BearyOneShotLocation.request { [weak self] locationResult in
            DispatchQueue.main.async {
                guard let self = self, self.weatherFetchGeneration == generation else { return }
                switch locationResult {
                case .coordinate(let latitude, let longitude):
                    self.fetchWeatherWith(latitude: latitude, longitude: longitude, generation: generation)
                case .denied, .unavailable:
                    self.fetchWeatherWith(latitude: nil, longitude: nil, generation: generation)
                }
            }
        }
    }

    /// 进新编辑器自动填当前位置（2026-12-08 Li 定）：无已存位置的新篇才填，
    /// 编辑态与已有位置不碰（编辑/草稿恢复/检查点恢复有位置的保持原值）；
    /// 开关关了不发 GPS 请求（见 BearyAutoFetch.isLocationEnabled）。
    /// 位置落定后按坐标走现有天气路径；被拒/失败/逆地理编码失败都静默，
    /// 不留行、不 toast（失败时天气走原有回落）。
    func autoFillLocationIfNeeded() {
        guard !isEditMode, selectedLocation == nil, BearyAutoFetch.isLocationEnabled,
              !autoLocationFillInFlight, !autoLocationFillAttempted else { return }
        autoLocationFillAttempted = true
        autoLocationFillInFlight = true
        // 挂日记地点走精确模式（2026-12-11 定位不准修）：地名要对。
        BearyOneShotLocation.request(mode: .precise) { [weak self] locationResult in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.autoLocationFillInFlight = false
                switch locationResult {
                case .coordinate(let latitude, let longitude):
                    self.reverseGeocodeAndSetCurrentLocation(latitude: latitude, longitude: longitude)
                case .denied, .unavailable:
                    // 失败静默：用户其间没选位置、天气也没落数时，天气直接走 IP
                    // 回落，不再另起一路 GPS（刚失败过）；其间已选位置或已有天气
                    // 时不动，选地点那路取数自己会落数。
                    guard self.selectedLocation == nil, self.selectedWeather == nil else { return }
                    self.weatherFetchGeneration += 1
                    self.fetchWeatherWith(latitude: nil, longitude: nil, generation: self.weatherFetchGeneration)
                }
            }
        }
    }

    /// 当前坐标逆地理编码后落定为已选位置（与选择器当前位置卡片同款派生）；
    /// 解不出地名时不留空位置，天气仍按坐标取。
    func reverseGeocodeAndSetCurrentLocation(latitude: Double, longitude: Double) {
        CLGeocoder().reverseGeocodeLocation(CLLocation(latitude: latitude, longitude: longitude)) { [weak self] placemarks, _ in
            DispatchQueue.main.async {
                guard let self = self, self.selectedLocation == nil else { return }
                guard let placemark = placemarks?.first else {
                    self.refreshWeatherForLocation(latitude: latitude, longitude: longitude)
                    return
                }
                let place = DiaryLocation(name: BearyLocationDisplay.nameForCurrentLocation(from: placemark), district: BearyLocationDisplay.district(from: placemark), latitude: latitude, longitude: longitude)
                guard !place.isEmpty else {
                    self.refreshWeatherForLocation(latitude: latitude, longitude: longitude)
                    return
                }
                self.selectedLocation = place
                self.refreshMetaRow(animated: true)
                self.scheduleDraftSave()
                self.refreshWeatherForLocation(latitude: latitude, longitude: longitude)
            }
        }
    }

    /// 选定新地点后天气跟地点走：按新坐标重取（在途自动填回包过期作废）；
    /// 失败静默（不 toast、不编假数据、不清现有天气），有坐标可重试时亮重试 chip。
    func refreshWeatherForLocation(latitude: Double, longitude: Double) {
        weatherFetchGeneration += 1
        let generation = weatherFetchGeneration
        pickedLocationWeatherFetchInFlight = true
        weatherRetryAvailable = false
        weatherRetryCoordinates = nil
        fetchWeatherWith(latitude: latitude, longitude: longitude, generation: generation)
    }

    /// 表情钮（统一表情入口）：内置 40 只＋自定义组，点选即插正文光标处；
    /// 回应侧的 BearyEmotePickerSheet 不动（本入口只开 composer 模式）。
    /// 引用面板打开时不弹出。
    func presentEmotePickerSheet() {
        if quotePanelOpen { return }
        let sheet = BearyEmotePickerSheetViewController()
        sheet.mode = .composer
        sheet.onPick = { [weak self] key in
            self?.didSelectMoodEmote(key)
        }
        sheet.onPickCustomGIF = { [weak self] key in
            self?.didSelectGIF(key)
        }
        sheet.onUploadCustomGIF = { [weak self] in
            self?.didTapUploadGIF()
        }
        emotePickerSheet = sheet
        BearySystemSheet.present(sheet, from: self)
    }

    /// 内置表情点选：按 [mood:<key>] 记号插进光标处（与手打 [mood:xxx] 同口径；
    /// 8 只物件 key 已进记号集，见 BearyText.bearMoodKeys）。
    func didSelectMoodEmote(_ key: String) {
        guard BearyText.bearMoodKeys.contains(key) else { return }
        insertMoodAttachmentAtCursor(key: key)
    }

    /// 把一个内置表情附件插进指定框当前选区：与 insertGIFAttachmentAtCursor
    /// 同款焦点口径（获焦插该框、两框都没焦点按上次焦点框兜底；选择器正开着
    /// 时不抢焦点，表情落在可见的正文区）。
    func insertMoodAttachmentAtCursor(key: String) {
        let dark = traitCollection.userInterfaceStyle == .dark
        if headlineField.isFirstResponder || lastFocusedComposerInput == .headline {
            if !isEmotePickerOpen, !headlineField.isFirstResponder {
                headlineField.becomeFirstResponder()
                headlineField.selectedRange = NSRange(location: headlineField.attributedText.length, length: 0)
            }
            if headlineField.markedTextRange != nil {
                headlineField.unmarkText()
            }
            insertMoodAttachment(into: headlineField, key: key, font: headlineFont, dark: dark)
            headlineDidChange()
            return
        }
        if textView.isFirstResponder || lastFocusedComposerInput == .body {
            if !isEmotePickerOpen, !textView.isFirstResponder {
                textView.becomeFirstResponder()
            }
            if textView.markedTextRange != nil {
                textView.unmarkText()
            }
            insertMoodAttachment(into: textView, key: key, font: bodyFont, dark: dark)
            textViewDidChange(textView)
            return
        }
        if !isEmotePickerOpen {
            textView.becomeFirstResponder()
        }
        textView.selectedRange = NSRange(location: textView.attributedText.length, length: 0)
        insertMoodAttachment(into: textView, key: key, font: bodyFont, dark: dark)
        textViewDidChange(textView)
    }

    /// 把一个内置表情附件插进指定 UITextView 的当前选区（有选区则替换选区），
    /// 插完光标落在图后 1 格，并把 typingAttributes 复位回该框的正文字体
    /// （与 insertGIFAttachment 同款，免得图后打字跟了附件字体）。
    func insertMoodAttachment(into textView: UITextView, key: String, font: UIFont, dark: Bool) {
        guard let attachment = BearyText.inlineAttachment(for: key, font: font, dark: dark) else { return }
        let range = textView.selectedRange
        let mutable = NSMutableAttributedString(attributedString: textView.attributedText ?? NSAttributedString())
        let safeLocation = min(range.location, mutable.length)
        let safeLength = min(range.length, mutable.length - safeLocation)
        mutable.replaceCharacters(in: NSRange(location: safeLocation, length: safeLength), with: attachment)
        textView.attributedText = mutable
        if textView === headlineField {
            textView.typingAttributes = [.font: headlineFont, .foregroundColor: BearyColors.ink]
        } else {
            textView.typingAttributes = [.font: bodyFont, .foregroundColor: BearyColors.ink, .paragraphStyle: bodyParagraphStyle()]
        }
        textView.selectedRange = NSRange(location: safeLocation + 1, length: 0)
    }

    /// 引用面板行天气图标全部停播并摘掉（行重渲染／面板关闭时调）。
    func clearQuoteWeatherEmotes() {
        for overlay in quoteWeatherEmoteViews {
            overlay.stop()
            overlay.removeFromSuperview()
        }
        quoteWeatherEmoteViews.removeAll()
    }

    func refreshSelectedChips() {
        let anyChipVisible = !selectedTags.isEmpty
        contentStack.setCustomSpacing(anyChipVisible ? 8 : 0, after: selectedChipsRow)
        // chip 行显隐改内容栈高，正文高滞留则底部留空（同 refreshQuoteSection）。
        updateTextViewHeight()
    }

    func buildSelectedChipsRow() {
        // 外层竖栈：首行现无 chip（写给已删）；标签行在下方。
        selectedChipsRow.axis = .vertical
        selectedChipsRow.spacing = 8 // beary-lint: allow
        selectedChipsRow.alignment = .fill
        selectedChipsRow.translatesAutoresizingMaskIntoConstraints = false
        selectedChipsFirstRow.axis = .horizontal
        selectedChipsFirstRow.spacing = 8 // beary-lint: allow
        selectedChipsFirstRow.alignment = .center
        selectedChipsFirstRow.translatesAutoresizingMaskIntoConstraints = false
        selectedChipsRow.addArrangedSubview(selectedChipsFirstRow)
        contentStack.addArrangedSubview(selectedChipsRow)
        contentStack.setCustomSpacing(0, after: selectedChipsRow)
        // 标签完整版（2026-11-18）：标签 chips 横向滚动行（selectedChipsRow 下方），
        // 无标签时隐藏、不占位；chip 点 × 移除该标签（见 refreshTagsRow）。
        tagsScrollView.showsHorizontalScrollIndicator = false
        tagsScrollView.isHidden = true
        tagsScrollView.translatesAutoresizingMaskIntoConstraints = false
        tagsStackView.axis = .horizontal
        tagsStackView.spacing = 8 // beary-lint: allow
        tagsStackView.alignment = .center
        tagsStackView.translatesAutoresizingMaskIntoConstraints = false
        tagsScrollView.addSubview(tagsStackView)
        NSLayoutConstraint.activate([
            tagsStackView.topAnchor.constraint(equalTo: tagsScrollView.topAnchor),
            tagsStackView.bottomAnchor.constraint(equalTo: tagsScrollView.bottomAnchor),
            tagsStackView.leadingAnchor.constraint(equalTo: tagsScrollView.leadingAnchor),
            tagsStackView.trailingAnchor.constraint(equalTo: tagsScrollView.trailingAnchor),
            // polish-p2-7：行高 32→44，chip Hit44 热区不再被容器裁掉；
            // stack alignment center，chip 视觉居中不变。
            tagsStackView.heightAnchor.constraint(equalToConstant: 44),
        ])
        tagsScrollView.heightAnchor.constraint(equalToConstant: 44).isActive = true
        contentStack.addArrangedSubview(tagsScrollView)
        contentStack.setCustomSpacing(0, after: tagsScrollView)
    }

    /// C11：删图撤销条（图片条下方）：文案 + 撤销钮；显隐与间距由 refreshImageUndoBar 管。
    func buildImageUndoBar() {
        imageUndoBar.backgroundColor = BearyColors.surface2
        imageUndoBar.layer.cornerRadius = 12 // beary-lint: allow
        imageUndoBar.layer.masksToBounds = true
        imageUndoLabel.text = "图片已删除"
        imageUndoLabel.font = BearyDynamicType.secondaryFont()
        imageUndoLabel.adjustsFontForContentSizeCategory = true
        imageUndoLabel.textColor = BearyColors.ink
        imageUndoButton.setTitle("撤销", for: .normal)
        imageUndoButton.setTitleColor(BearyColors.ink, for: .normal)
        imageUndoButton.titleLabel?.font = BearyDynamicType.buttonSmallFont()
        imageUndoButton.titleLabel?.adjustsFontForContentSizeCategory = true
        imageUndoButton.contentEdgeInsets = UIEdgeInsets(top: 10, left: 14, bottom: 10, right: 14) // beary-lint: allow
        imageUndoButton.addTarget(self, action: #selector(didTapUndoRemovedImage), for: .touchUpInside)
        imageUndoButton.bearyAddPressFeedback()
        imageUndoBar.translatesAutoresizingMaskIntoConstraints = false
        imageUndoLabel.translatesAutoresizingMaskIntoConstraints = false
        imageUndoButton.translatesAutoresizingMaskIntoConstraints = false
        // 2026-11-27 浮条：撤销条不再进内容栈，改放浮层容器（见 transientBarContainer）。
        transientBarStack.addArrangedSubview(imageUndoBar)
        imageUndoBar.addSubview(imageUndoLabel)
        imageUndoBar.addSubview(imageUndoButton)
        NSLayoutConstraint.activate([
            imageUndoLabel.leadingAnchor.constraint(equalTo: imageUndoBar.leadingAnchor, constant: 14),
            imageUndoLabel.topAnchor.constraint(equalTo: imageUndoBar.topAnchor, constant: 10),
            imageUndoLabel.bottomAnchor.constraint(equalTo: imageUndoBar.bottomAnchor, constant: -10),
            imageUndoButton.trailingAnchor.constraint(equalTo: imageUndoBar.trailingAnchor, constant: -14),
            imageUndoButton.centerYAnchor.constraint(equalTo: imageUndoBar.centerYAnchor),
            imageUndoButton.leadingAnchor.constraint(greaterThanOrEqualTo: imageUndoLabel.trailingAnchor, constant: 8),
        ])
        imageUndoBar.isHidden = true
    }

    @objc func didTapEmoteTool() {
        presentEmotePickerSheet()
    }

    /// 天气取数（GPS 链路与 IP 回落链路共用）：成功填类型与气温、回落成功提示一句；
    /// 失败沿用旧 toast，不编假数据。
    /// 天气取数（地点坐标／GPS／IP 回落三路共用）：成功填类型与气温、刷新底部
    /// 元信息行并保存草稿；失败静默——不再有手动选天气的入口，失败只留空、
    /// 不 toast、不编假数据。weatherKey 为 nil 时整组不写（旧类型配新气温会存进草稿）。
    func fetchWeatherWith(latitude: Double?, longitude: Double?, generation: Int) {
        BearyAPI.shared.fetchLocalWeather(latitude: latitude, longitude: longitude) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self, self.weatherFetchGeneration == generation else { return }
                self.pickedLocationWeatherFetchInFlight = false
                switch result {
                case .success(let fetched):
                    // 审计 26-14：自动填充是一组更新——天气代码认不出（weatherKey
                    // 为 nil）时不只写新气温：旧类型配新气温会存进草稿。整组不写、不保存。
                    // 重试也救不了（同一代码还会回来），不亮重试态。
                    guard let key = fetched.weatherKey else { return }
                    self.weatherRetryAvailable = false
                    self.weatherRetryCoordinates = nil
                    self.selectedWeather = key
                    self.selectedTemperature = fetched.temperature
                    self.refreshMetaRow()
                    self.scheduleDraftSave()
                    self.updatePublishState()
                case .failure:
                    self.noteWeatherFetchFailed(latitude: latitude, longitude: longitude)
                }
            }
        }
    }

    /// 天气取数失败：有坐标可重试时亮重试 chip（点按按该坐标重取）；无坐标
    /// 的 IP 回落失败保持静默（无处可重试，不留行、不 toast）。
    func noteWeatherFetchFailed(latitude: Double?, longitude: Double?) {
        if let latitude = latitude, let longitude = longitude {
            weatherRetryCoordinates = (latitude: latitude, longitude: longitude)
            weatherRetryAvailable = true
        } else {
            weatherRetryAvailable = false
            weatherRetryCoordinates = nil
        }
        refreshMetaRow()
    }

    // MARK: - 状态行（草稿状态；字数圆环已移入工具栏右端）









    func buildStatusRow() {
        // P2-12：工具栏内联状态行同缺陷一并改——captionFont（12 regular scaled，
        // 规范 §11）＋跟随系统字号，宽度不足时换行、不截尾。
        draftStatusLabel.font = BearyDynamicType.captionFont()
        draftStatusLabel.adjustsFontForContentSizeCategory = true
        draftStatusLabel.textColor = BearyColors.blue
        // 单行不换行：旧版 numberOfLines=0 允许换行，工具行一挤就把
        // 「已保存」挤成竖排三行（2026-12-13 Li 真机实测），且挤窄后
        // intrinsicContentSize 跟着缩水、宽度适配误判装得下永不恢复。
        // 放不下时走 applyDraftStatusToolbarFit 只留对勾/独立行，不竖排。
        draftStatusLabel.numberOfLines = 1
        draftStatusLabel.lineBreakMode = .byTruncatingTail
        draftStatusLabel.setContentCompressionResistancePriority(UILayoutPriority(749), for: .horizontal)
        // 草稿状态组：lvl2 时图标 + 文案 gap 5（网页 draft-status：15×15 对勾 + gap 5，蓝色继承）。
        draftStatusIcon.image = BearyIconImages.image(named: "icon_check", pointSize: 15)
        draftStatusIcon.tintColor = BearyColors.blue
        draftStatusIcon.contentMode = .scaleAspectFit
        draftStatusIcon.translatesAutoresizingMaskIntoConstraints = false
        draftStatusGroup.axis = .horizontal
        draftStatusGroup.spacing = 5 // beary-lint: allow
        draftStatusGroup.alignment = .center
        draftStatusGroup.translatesAutoresizingMaskIntoConstraints = false
        draftStatusGroup.addArrangedSubview(draftStatusIcon)
        draftStatusGroup.addArrangedSubview(draftStatusLabel)
        draftStatusGroup.isHidden = true
        charCountLabel.font = BearyDynamicType.numberFont()
        charCountLabel.textColor = BearyColors.gray
        charRingView.translatesAutoresizingMaskIntoConstraints = false
        statusRow.axis = .horizontal
        statusRow.spacing = 10 // beary-lint: allow
        statusRow.alignment = .center
        statusRow.translatesAutoresizingMaskIntoConstraints = false
        contentStack.addArrangedSubview(statusRow)
        statusRow.addArrangedSubview(statusRowSpacer)
        // v6-6：草稿保存文案组已挪到工具栏右端（buildToolbarRow），不再进状态行；
        // 状态行不再有常驻内容。组内图标／文案／级别逻辑（updateDraftStatusLabel）一字不动。
        // C1：字数圆环已移入工具栏左图标组 charGroupStack（数字已隐藏，只留圆环），
        // 圆环尺寸与形层仍在此处创建（视图归属不影响形层）。
        NSLayoutConstraint.activate([
            draftStatusIcon.widthAnchor.constraint(equalToConstant: 15),
            draftStatusIcon.heightAnchor.constraint(equalToConstant: 15),
            charRingView.widthAnchor.constraint(equalToConstant: 18),
            charRingView.heightAnchor.constraint(equalToConstant: 18),
        ])
        // 窄屏 5 项之 4：最低高约束单独存引用——无内容隐藏整行时停用它，
        // 有内容时恢复；不存引用就无法在隐藏态停用，空行塌不掉。
        let statusRowMinHeight = statusRow.heightAnchor.constraint(greaterThanOrEqualToConstant: 18)
        statusRowMinHeight.isActive = true
        statusRowMinHeightConstraint = statusRowMinHeight
        // 圆环：18 框、r 7.5、线宽 2.5，从顶部顺时针画（网页 cc-ring 同款）。
        let center = CGPoint(x: 9, y: 9)
        let path = UIBezierPath(arcCenter: center, radius: 7.5, startAngle: -CGFloat.pi / 2, endAngle: CGFloat.pi * 3 / 2, clockwise: true)
        let track = CAShapeLayer()
        track.path = path.cgPath
        track.fillColor = UIColor.clear.cgColor
        track.strokeColor = BearyColors.line.cgColor
        track.lineWidth = 2.5
        let progress = CAShapeLayer()
        progress.path = path.cgPath
        progress.fillColor = UIColor.clear.cgColor
        progress.strokeColor = BearyColors.blue.cgColor
        progress.lineWidth = 2.5
        progress.lineCap = .round
        progress.strokeEnd = 0
        charRingView.layer.addSublayer(track)
        charRingView.layer.addSublayer(progress)
        charTrackLayer = track
        charProgressLayer = progress
        // 窄屏 5 项之 4：建完即按实际内容定显隐与间距——无实际内容时
        // 整行直接隐藏＋间距清零，不留 18＋8＝26pt 空白；编辑模式下调用本函数恢复显隐。
        refreshStatusRowVisibility()
    }

    /// 窄屏 5 项之 4：状态行显隐的唯一口径。状态行当前无常驻内容
    /// （编辑倒计时已删，草稿组已移工具栏、字数圆环已移工具栏左组），故“有内容”
    /// ＝除弹性 spacer 外有可见 arranged 子项；以后若有新内容进本行，
    /// 本判据自动覆盖，不必再为新项另写显隐。
    /// 无内容：整行隐藏＋最低高约束停用＋后间距清零，三处缺一都会残留空白。
    /// 有内容：整行显示＋最低高恢复＋后间距 8。显隐翻转时重算 sheet 高，
    /// 否则正文区高度不变、空白只是换了位置。引用面板打开时由
    /// setQuotePanelOpen 临时整行隐藏（面板态优先），关闭时经本函数恢复。
    func refreshStatusRowVisibility() {
        let hasVisibleContent = statusRow.arrangedSubviews.contains { $0 !== statusRowSpacer && !$0.isHidden }
        let shouldHide = !hasVisibleContent
        // 间距与最低高约束恒按目标态复核（面板关闭恢复等直接改 isHidden 的
        // 路径可能留下旧间距），显隐本身只在翻转时改、翻转时才重算 sheet 高。
        contentStack.setCustomSpacing(hasVisibleContent ? 8 : 0, after: statusRow)
        statusRowMinHeightConstraint?.isActive = hasVisibleContent
        guard statusRow.isHidden != shouldHide else { return }
        statusRow.isHidden = shouldHide
        updatePreferredContentSize()
    }

    /// 草稿状态文案跟随保存级别：2 草稿已保存 / 1 文字已保存，图片未保存 / 0 失败红字。
    /// 编辑模式不显示（网页编辑态同款：状态行只留字数）。
    /// animated 为真时，图标与文字在原位淡变 0.18s——只在最新一版落盘
    /// 的回包里传真，平时调用不重播。
    func updateDraftStatusLabel(animated: Bool = false) {
        if isEditMode {
            draftStatusGroup.isHidden = true
            draftStatusIcon.isHidden = true
            setDraftStatusBannerVisible(false)
            return
        }
        guard let level = draftStatusLevel else {
            draftStatusGroup.isHidden = true
            draftStatusIcon.isHidden = true
            BearyIconMotion.stopSpin(on: draftStatusIcon, key: "bearyDraftSavingSpin")
            setDraftStatusBannerVisible(false)
            return
        }
        draftStatusGroup.isHidden = false
        // D-G14：落盘后停掉保存中转圈、换回对勾图；仅 lvl2 显示图标（lvl1/失败态网页均无图标）。
        BearyIconMotion.stopSpin(on: draftStatusIcon, key: "bearyDraftSavingSpin")
        draftStatusIcon.image = BearyIconImages.image(named: "icon_check", pointSize: 15)
        draftStatusIcon.tintColor = BearyColors.blue
        draftStatusIcon.isHidden = level != 2
        if level == 2 {
            // 109：文案缩短为「已保存」（对勾图标已在左侧，合起来即「✓ 已保存」，意思不变），
            // 压缩阻力拉到 required，优先保全文案、不再被左侧图标组与字数圆环挤成「草…」。
            draftStatusLabel.text = "已保存"
            draftStatusLabel.textColor = BearyColors.blue
            draftStatusLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        } else if level == 1 {
            draftStatusLabel.text = "已保存，图片还没上传完"
            draftStatusLabel.textColor = BearyColors.blue
            draftStatusLabel.setContentCompressionResistancePriority(UILayoutPriority(749), for: .horizontal)
        } else {
            draftStatusLabel.text = "草稿保存失败"
            draftStatusLabel.textColor = BearyColors.destructiveText
            draftStatusLabel.setContentCompressionResistancePriority(UILayoutPriority(749), for: .horizontal)
        }
        // 窄屏 5 项之 3：独立行文案与工具行组同源（级别逻辑、文案、颜色一处定，
        // 这里只同步显示值；显隐由 applyDraftStatusToolbarFit 按级别统一分流）。
        draftStatusBannerLabel.text = draftStatusLabel.text
        draftStatusBannerLabel.textColor = draftStatusLabel.textColor
        applyDraftStatusToolbarFit()
        if animated {
            // A4：最新一版落盘后，图标与文字原位淡变 0.18s（与 :3820/:3847
            // 同款缓动；beginFromCurrentState 使新输入改写状态行时不与淡入打架）。
            // 减动效门控：减动效开时不播淡入，直接落终值 alpha = 1。
            if BearyMotion.animated(true) {
                draftStatusIcon.alpha = 0
                draftStatusLabel.alpha = 0
                draftStatusBannerLabel.alpha = 0
                UIView.animate(withDuration: BearyMotion.micro, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut], animations: {
                    self.draftStatusIcon.alpha = 1
                    self.draftStatusLabel.alpha = 1
                    self.draftStatusBannerLabel.alpha = 1
                })
            } else {
                draftStatusIcon.alpha = 1
                draftStatusLabel.alpha = 1
                draftStatusBannerLabel.alpha = 1
            }
        }
    }

    /// 窄屏 5 项之 3：独立行显隐＋工具行顶锚两档切换。只在翻转时改约束，
    /// 每轮布局重入（viewDidLayoutSubviews → applyDraftStatusToolbarFit）
    /// 同值不重设、不成环；翻转时工具栏高变了，重算 sheet 高。
    func setDraftStatusBannerVisible(_ visible: Bool) {
        // 守门读法：isHidden == visible 恰是“尚未到达目标态”
        // （要显示时当前正隐藏、要隐藏时当前正显示），已到达则直接返回。
        guard draftStatusBanner.isHidden == visible else { return }
        draftStatusBanner.isHidden = !visible
        draftStatusBannerHeightConstraint?.isActive = !visible
        toolbarToolRowTopToSeparatorConstraint?.isActive = !visible
        toolbarToolRowTopToBannerConstraint?.isActive = visible
        updatePreferredContentSize()
    }

    /// 窄屏 5 项之 3：独立行重试入口。口径与 #495 草稿失败留页＋再点关闭重试
    /// 一致：只重跑同一条 saveDraftNow——draftId／clientReq 不换、不另写落盘
    /// 路径、不绕级别判定；成功后完成回调经 updateDraftStatusLabel 刷新级别
    /// （成功则独立行自动收起、回到工具行已保存态），失败仍留页、独立行与
    /// 文案不变。唯一区别是本钮不关闭页面（用户点的是重试，不是关闭）；
    /// #495 的关闭重试路径本身一字不动。
    /// P1-8：本钮只用于写盘失败（level 0，独立行只在该级别显示本钮）——
    /// 图片未保存（level 1）时重跑 saveDraftNow 也救不回图（保存不上传，
    /// key 为空的图仍未上传完），不声称重传图片；失败图点图片重试上传（见 didTapImageItem）。
    @objc func didTapDraftStatusRetry() {
        saveDraftNow()
    }

    /// D4：工具行间距自适应。fixedWidth 是工具行里除 7 段工具间距外的固定总宽
    /// （8×24 图标 + 表情→圆环 8 + 圆环组 + 尾部草稿组）；containerWidth 是容器宽。
    /// 20 间距装得下就返回 20；装不下时收窄到刚好装下，下限 12——320 宽、字数超限
    /// （圆环组约 59）只留对勾态时固定部分约 274，(288−274)/7 = 2 < 12，装不下，
    /// 走独立行兜底（见 applyDraftStatusToolbarFit）。
    func adaptiveToolbarToolRowSpacing(fixedWidth: CGFloat, containerWidth: CGFloat) -> CGFloat {
        let available = containerWidth - fixedWidth
        guard available < 7 * 20 else { return 20 }
        return max(12, available / 7)
    }

    /// 草稿状态文案实测宽：按当前字体量文字本身，不读
    /// intrinsicContentSize——label 被挤窄过时 intrinsic 会缩水，
    /// 宽度适配据此误判装得下、竖排/截断永不恢复（2026-12-13 实测）。
    func draftStatusLabelTextWidth() -> CGFloat {
        guard let text = draftStatusLabel.text, !text.isEmpty else { return 0 }
        let font = draftStatusLabel.font ?? BearyDynamicType.captionFont()
        return ceil((text as NSString).size(withAttributes: [NSAttributedString.Key.font: font]).width)
    }

    /// D4：尾部草稿组当前实际占宽——隐藏时 0；只留对勾时 15；带文案时 15 + gap 5 + 文案宽。
    func draftStatusGroupWidth() -> CGFloat {
        guard !draftStatusGroup.isHidden else { return 0 }
        if draftStatusLabel.isHidden { return 15 }
        return 15 + 5 + draftStatusLabelTextWidth()
    }

    /// U3：工具行间距与七钮横向热区联动。热区横向扩量 = 间距 / 2 时，
    /// 相邻热区宽 = 24 + 间距 = 中心距，恰好相接、不互叠（间距 20 → 扩 10、
    /// 热区 44；间距 12 → 扩 6、热区 36）。只改热区 cap，不改视觉帧；间距每次变更都经本函数，
    /// cap 与间距同步（cap 赋值不触发布局，可每轮直设）。
    /// D4（2026-11-10，Li 新授权）：间距正常保持 20；仅当工具行在 20 间距下
    /// 装不下容器时才收窄（下限 12），cap 随间距同步收，故不重现第 7 轮的热区重叠。
    func setToolbarToolRowSpacing(_ spacing: CGFloat, in toolRow: UIStackView) {
        if toolRow.spacing != spacing { toolRow.spacing = spacing }
        let cap = max(0, spacing / 2)
        // 热区 cap 只给除末钮外的 7 个钮：末钮右侧是字数圆环（不可点），左侧邻钮已 cap，两边都不叠。
        for button in [templateToolButton, imageToolButton, voiceToolButton, fileToolButton, quoteToolButton, locationToolButton, tagToolButton] {
            button.maxSideExpansion = cap
        }
    }

    /// 109：草稿状态在工具栏里的宽度适配（只动 lvl2 文案显隐，不动图标与圆环）。
    /// D4：工具间距正常 20；仅当 20 间距下装不下容器时自适应收窄（下限 12），
    /// 字数环本身永不隐藏；窄屏仍由文案显隐兜底。
    /// 390 宽：容器 358，8×24 图标 + 7 段工具间距 20 + 表情→圆环 8 + 圆环 18
    /// + 状态组（对勾 15 + gap 5 + 文案约 39）= 约 417，20 间距下装不下；
    /// 自适应收到 12 仍约 361、超 3pt，文案兜底只留对勾（fixed 233，间距约 17.8，
    /// 完整排下「✓」）。
    /// 320 宽：容器 288，只留对勾态、字数未超限 = 8×24 + 7×12 + 8 + 18 + 15 = 317 > 288，
    /// 间距下限 12 也装不下（超约 14pt）；字数超限（圆环组约 59）时只留对勾也需约 358 > 288，
    /// 草稿状态改走工具栏上方独立行（完整文案、不带重试钮），工具行组隐藏；
    /// 组隐藏后仍需 302 > 288——320 宽无 iOS 16 设备（SE 一代最高 iOS 15），
    /// 真机上到不了这档，不另做分支。
    /// 文案排不下时兜底只留对勾（文案隐藏），绝不留半截字加省略号；
    /// 宽回升时文案自动恢复（viewDidLayoutSubviews 每轮重算，同值不重设、不成环）。
    /// 窄屏 5 项之 3：全部状态共用本函数分流，不再只有 level 2 走适配、
    /// level 1／0 直接恢复间距任由截断——level 0／1 改走工具栏上方独立行
    /// （完整文案＋重试钮，工具行组同步隐藏、工具行间距按自适应口径），level 2
    /// 一般走下方原口径，只留对勾在最小间距下仍装不下时也改走独立行；
    /// 编辑态／无级别时独立行隐藏、间距按自适应口径。
    func applyDraftStatusToolbarFit() {
        // 工具行改存引用（buildToolbarRow 赋值）；回退旧查找时须跳过独立行
        // （它也是 toolbarContainer 的 UIStackView 子项，first 会误取它）。
        let toolRow: UIStackView
        if let stored = toolbarToolRow {
            toolRow = stored
        } else if let found = toolbarContainer.subviews.first(where: { $0 is UIStackView && $0 !== draftStatusBanner }) as? UIStackView {
            toolRow = found
        } else {
            return
        }
        let width = toolbarContainer.bounds.width
        guard width > 0 else { return }
        // 109-fix：CGFloat(整数算式) + CGFloat 的混合表达式曾让 CI 编译器报
        // “unable to type-check in reasonable time”——改拆成显式 CGFloat 分步算式。
        // 圆环组实测宽：空文案时圆环与数字双隐藏 → 0；未超限只留圆环 → 18；
        // 超限红字显形 → 18 + 组内 6 + 数字宽。旧口径恒按 18 算，空文案时多估、文案藏得偏早。
        // D4：圆环组宽三路共用——间距自适应按它算固定部分，字数环本身永不隐藏。
        let charGroupWidth: CGFloat
        if charRingView.isHidden && charCountLabel.isHidden {
            charGroupWidth = 0
        } else if charCountLabel.isHidden {
            charGroupWidth = 18
        } else {
            charGroupWidth = 18 + 6 + charCountLabel.intrinsicContentSize.width
        }
        guard let level = draftStatusLevel, !isEditMode else {
            setDraftStatusBannerVisible(false)
            setToolbarToolRowSpacing(adaptiveToolbarToolRowSpacing(fixedWidth: 8 * 24 + 8 + charGroupWidth + draftStatusGroupWidth(), containerWidth: width), in: toolRow)
            return
        }
        if level == 0 || level == 1 {
            // 任务2：草稿保存反馈放固定位置——文案常驻工具行右端
            // （与“保存中…”/“已保存”同一位置），不再随级别跳到独立行；
            // 独立行只在文案放不下（窄屏）时补全文案，level 0 时另带重试钮。
            // 0/1 级图标隐藏（网页同款），尾部只剩文案宽；放不下时工具行只留空位。
            if draftStatusGroup.isHidden { draftStatusGroup.isHidden = false }
            let labelWidth = draftStatusLabelTextWidth()
            // 8 钮口径：8×24 图标＋7 段工具间距 20＋表情→圆环 8＋圆环组。
            let withoutLabel: CGFloat = 8 * 24 + 7 * 20 + 8 + charGroupWidth
            let labelFits = width >= withoutLabel + labelWidth
            draftStatusLabel.isHidden = !labelFits
            draftStatusBannerLabel.isHidden = labelFits
            // P1-8：重试钮只用于写盘失败（level 0）。level 1（文字已保存，图片未保存）
            // 时重跑 saveDraftNow 也救不回图（保存不上传，key 为空的图仍未上传完），不露重试钮；
            // 失败图点图片重试上传（见 didTapImageItem），上传中图等传完自动进下一次保存。
            draftStatusRetryButton.isHidden = (level != 0)
            setDraftStatusBannerVisible(level == 0 || !labelFits)
            setToolbarToolRowSpacing(adaptiveToolbarToolRowSpacing(fixedWidth: 8 * 24 + 8 + charGroupWidth + (labelFits ? labelWidth : 0), containerWidth: width), in: toolRow)
            return
        }
        // level 2：文案显隐与分流按最小间距 12 判定——12 下装得下文案就显文案、
        // 间距自适应收窄兜底；只留对勾在 12 下仍装不下时，草稿状态改走独立行。
        let labelWidth = draftStatusLabelTextWidth()
        // 只留对勾态在最小间距下的定宽：8×24 图标 + 7 段工具间距 12 + 表情→圆环 8
        // + 圆环组 + 对勾 15；spacer 两侧自定义间距为 0、spacer 本身吸 slack，不进算式。
        let withoutLabel: CGFloat = 8 * 24 + 7 * 12 + 8 + charGroupWidth + 15
        if width >= withoutLabel + 5 + labelWidth {
            // 文案在最小间距下装得下：独立行收起，工具行组恢复显示、文案显示，
            // 间距按自适应口径（12…20）收窄兜底。
            setDraftStatusBannerVisible(false)
            if draftStatusGroup.isHidden { draftStatusGroup.isHidden = false }
            if draftStatusLabel.isHidden { draftStatusLabel.isHidden = false }
            setToolbarToolRowSpacing(adaptiveToolbarToolRowSpacing(fixedWidth: 8 * 24 + 8 + charGroupWidth + 15 + 5 + labelWidth, containerWidth: width), in: toolRow)
        } else if width >= withoutLabel {
            // 只留对勾在最小间距下装得下：独立行收起，工具行组恢复显示、文案隐藏，
            // 间距按自适应口径收窄兜底。
            setDraftStatusBannerVisible(false)
            if draftStatusGroup.isHidden { draftStatusGroup.isHidden = false }
            if !draftStatusLabel.isHidden { draftStatusLabel.isHidden = true }
            setToolbarToolRowSpacing(adaptiveToolbarToolRowSpacing(fixedWidth: 8 * 24 + 8 + charGroupWidth + 15, containerWidth: width), in: toolRow)
        } else {
            // 只留对勾在最小间距下仍装不下：草稿状态改走工具栏上方独立行
            // （完整文案、不带重试钮——level 2 不是写盘失败），工具行组隐藏、
            // 不再与图标抢宽；工具行间距仍按自适应口径（只剩图标＋圆环）。
            draftStatusRetryButton.isHidden = true
            if !draftStatusGroup.isHidden { draftStatusGroup.isHidden = true }
            setDraftStatusBannerVisible(true)
            setToolbarToolRowSpacing(adaptiveToolbarToolRowSpacing(fixedWidth: 8 * 24 + 8 + charGroupWidth, containerWidth: width), in: toolRow)
        }
    }
}
