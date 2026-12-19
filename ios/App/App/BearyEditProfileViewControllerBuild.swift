import UIKit

// O-2 拆分：表单小组件＋buildLayout（自 BearyEditProfileViewController.swift 纯搬移，零行为变化）

extension BearyEditProfileViewController {

    func updateDynamicLayerColors() {
        // 头像圈色与个人主页同款（bg；动态色，深浅切换时重赋）。
        avatarImageView.layer.bearyDynamicBorderColor = BearyColors.bg
    }

    /// F15：表单标签（网页 ed-rlabel 口径：宽 58、15/600）。
    func makeFormLabel(_ text: String) -> UILabel {
        let labelValue = UILabel()
        labelValue.translatesAutoresizingMaskIntoConstraints = false
        labelValue.font = BearyDynamicType.smallSemiboldFont()
        labelValue.textColor = BearyColors.ink
        labelValue.text = text
        NSLayoutConstraint.activate([
            labelValue.widthAnchor.constraint(equalToConstant: 58),
        ])
        return labelValue
    }

    /// F15：表单行包容器（上下 7 内边距＋输入容器最小高 44，行总高 58
    /// 与原 15＋28＋15 同值，命中区由 28 补到 44）。
    /// 字段内联提示行（数据同步审阅 #10）：位置与上下边距走表单行同款
    /// （文案左缘 86 = 标签 58＋间隙 14＋容器内边距 14，与输入文字左缘对齐）；默认隐藏，
    /// stack 会收起。约束只用 constant，不走 stack spacing（lint 口径）。
    func makeFieldHintWrap(label: UILabel) -> UIView {
        let wrap = UIView()
        wrap.translatesAutoresizingMaskIntoConstraints = false
        wrap.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: 86),
            label.trailingAnchor.constraint(equalTo: wrap.trailingAnchor),
            label.topAnchor.constraint(equalTo: wrap.topAnchor, constant: 8),
            label.bottomAnchor.constraint(equalTo: wrap.bottomAnchor, constant: -8),
        ])
        wrap.isHidden = true
        return wrap
    }

    func makeFormRowWrap(_ inner: UIView) -> UIView {
        let wrap = UIView()
        wrap.translatesAutoresizingMaskIntoConstraints = false
        inner.translatesAutoresizingMaskIntoConstraints = false
        wrap.addSubview(inner)
        NSLayoutConstraint.activate([
            inner.topAnchor.constraint(equalTo: wrap.topAnchor, constant: 7),
            inner.leadingAnchor.constraint(equalTo: wrap.leadingAnchor),
            inner.trailingAnchor.constraint(equalTo: wrap.trailingAnchor),
            inner.bottomAnchor.constraint(equalTo: wrap.bottomAnchor, constant: -7),
        ])
        return wrap
    }

    func makeFormSeparator() -> UIView {
        let separator = UIView()
        separator.translatesAutoresizingMaskIntoConstraints = false
        separator.backgroundColor = BearyColors.divider
        NSLayoutConstraint.activate([
            separator.heightAnchor.constraint(equalToConstant: BearyColors.dividerHeight),
        ])
        return separator
    }

    func buildLayout() {
        view.addSubview(scrollView)
        scrollView.addSubview(contentStack)
        let topRow = UIStackView(arrangedSubviews: [closeButton, titleLabel, saveButton])
        topRow.translatesAutoresizingMaskIntoConstraints = false
        topRow.axis = .horizontal
        topRow.alignment = .center
        // F14：头像包容器（80 头像 + 相机角标）；头像点按钮
        // 改为 scrollView 级覆盖层（见本函数末尾），不放在 wrap 内。
        avatarWrap.translatesAutoresizingMaskIntoConstraints = false
        avatarWrap.addSubview(avatarImageView)
        avatarWrap.addSubview(avatarCamBadge)
        // F9：头像上传进度条——贴头像圆底边（上 1pt 压圆、下 2pt 伸进与表单
        // 间的 16pt 空隙，不撑高 wrap、不动静置布局）；插在相机角标之下，
        // 条的右端藏进角标后，不横穿角标。平时隐藏（isHidden），不占位。
        avatarWrap.insertSubview(avatarUploadProgressView, belowSubview: avatarCamBadge)
        NSLayoutConstraint.activate([
            avatarUploadProgressView.topAnchor.constraint(equalTo: avatarImageView.bottomAnchor, constant: -1),
            avatarUploadProgressView.leadingAnchor.constraint(equalTo: avatarImageView.leadingAnchor),
            avatarUploadProgressView.trailingAnchor.constraint(equalTo: avatarImageView.trailingAnchor),
            avatarUploadProgressView.heightAnchor.constraint(equalToConstant: 3),
        ])
        NSLayoutConstraint.activate([
            avatarImageView.topAnchor.constraint(equalTo: avatarWrap.topAnchor),
            avatarImageView.leadingAnchor.constraint(equalTo: avatarWrap.leadingAnchor),
            avatarImageView.widthAnchor.constraint(equalToConstant: 80),
            avatarImageView.heightAnchor.constraint(equalToConstant: 80),
            avatarImageView.bottomAnchor.constraint(equalTo: avatarWrap.bottomAnchor),
            avatarCamBadge.widthAnchor.constraint(equalToConstant: 27),
            avatarCamBadge.heightAnchor.constraint(equalToConstant: 27),
            avatarCamBadge.trailingAnchor.constraint(equalTo: avatarWrap.leadingAnchor, constant: 80 + 2),
            avatarCamBadge.bottomAnchor.constraint(equalTo: avatarWrap.bottomAnchor, constant: 2),
        ])
        // F15：表单（网页 ed-form 口径：顶边线 + 58 标签行 + 行分隔线）。
        // 输入走共享容器：surface2 底、行内最小高 44、聚焦阴影、错误红边。
        let nameContainer = BearyInputContainer(content: nameField, fixedHeight: BearyInputMetrics.inlineRowHeight)
        nameFieldContainer = nameContainer
        let signatureContainer = BearyInputContainer(content: signatureField, fixedHeight: BearyInputMetrics.inlineRowHeight)
        signatureFieldContainer = signatureContainer
        let nameRow = UIStackView(arrangedSubviews: [makeFormLabel(NSLocalizedString("editprofile.name_label", comment: "")), nameContainer])
        nameRow.translatesAutoresizingMaskIntoConstraints = false
        nameRow.axis = .horizontal
        nameRow.spacing = 14 // beary-lint: allow
        nameRow.alignment = .center
        let handleInner = UIStackView(arrangedSubviews: [handlePrefixLabel, handleField])
        handleInner.translatesAutoresizingMaskIntoConstraints = false
        handleInner.axis = .horizontal
        handleInner.spacing = 0
        handleInner.alignment = .center
        let handleContainer = BearyInputContainer(content: handleInner, fixedHeight: BearyInputMetrics.inlineRowHeight)
        let handleRow = UIStackView(arrangedSubviews: [makeFormLabel(NSLocalizedString("editprofile.handle_label", comment: "")), handleContainer])
        handleRow.translatesAutoresizingMaskIntoConstraints = false
        handleRow.axis = .horizontal
        handleRow.spacing = 14 // beary-lint: allow
        handleRow.alignment = .center
        // 批 D 签名行：位置在名字行下方（与个人页名字下方签名行对应）、
        // 用户名行上方；与名字/用户名行同款 58 标签 + 输入框结构。
        let signatureRow = UIStackView(arrangedSubviews: [makeFormLabel(NSLocalizedString("editprofile.signature_label", comment: "")), signatureContainer])
        signatureRow.translatesAutoresizingMaskIntoConstraints = false
        signatureRow.axis = .horizontal
        signatureRow.spacing = 14 // beary-lint: allow
        signatureRow.alignment = .center
        // C4：只读邮箱行已删除（标签 + 灰值 + 「不在这里修改」整行移除；
        // 邮箱仍在设置页 ID 卡呈现，不在这里改）。
        // 改昵称／签名内联提示行（数据同步审阅 #10）：各贴在自己行下方，
        // 与表单行同款“行＋提示行＋分隔线”结构。
        let nameHintWrapValue = makeFieldHintWrap(label: nameHintLabel)
        nameHintWrap = nameHintWrapValue
        let signatureHintWrapValue = makeFieldHintWrap(label: signatureHintLabel)
        signatureHintWrap = signatureHintWrapValue
        let formStack = UIStackView()
        formStack.translatesAutoresizingMaskIntoConstraints = false
        formStack.axis = .vertical
        formStack.spacing = 0
        formStack.alignment = .fill
        formStack.addArrangedSubview(makeFormSeparator())
        formStack.addArrangedSubview(makeFormRowWrap(nameRow))
        formStack.addArrangedSubview(nameHintWrapValue)
        formStack.addArrangedSubview(makeFormSeparator())
        formStack.addArrangedSubview(makeFormRowWrap(signatureRow))
        formStack.addArrangedSubview(signatureHintWrapValue)
        formStack.addArrangedSubview(makeFormSeparator())
        // UID 挪设置页底部（2026-12-17 Li 定）：编辑资料不再显 UID 行。
        // 加入日期只读行（2026-12-14 Li 定）：表单底部，58 标签＋灰值，
        // 只到月；值未拉到前整行隐藏（stack 收起），不显占位。
        let joinedRow = UIStackView(arrangedSubviews: [makeFormLabel(NSLocalizedString("editprofile.joined_label", comment: "")), joinedValueLabel])
        joinedRow.translatesAutoresizingMaskIntoConstraints = false
        joinedRow.axis = .horizontal
        joinedRow.spacing = 14 // beary-lint: allow
        joinedRow.alignment = .center
        let joinedWrapValue = makeFormRowWrap(joinedRow)
        joinedWrapValue.isHidden = true
        joinedRowWrap = joinedWrapValue
        formStack.addArrangedSubview(joinedWrapValue)
        let joinedSeparator = makeFormSeparator()
        joinedSeparator.isHidden = true
        joinedSeparatorView = joinedSeparator
        formStack.addArrangedSubview(joinedSeparator)
        contentStack.addArrangedSubview(topRow)
        // 1-8：圈转贴在保存钮左侧钮外空隙（不挤占 44 宽标题）。
        // 保存处理转圈与下拉/加载同款 icon_refresh（#224 误用 icon_restore 已回退）。
        savingSpinner.image = BearyIconImages.image(named: "icon_refresh", pointSize: 32)
        saveButton.addSubview(savingSpinner)
        NSLayoutConstraint.activate([
            savingSpinner.widthAnchor.constraint(equalToConstant: 20),
            savingSpinner.heightAnchor.constraint(equalToConstant: 20),
            savingSpinner.centerYAnchor.constraint(equalTo: saveButton.centerYAnchor),
            savingSpinner.centerXAnchor.constraint(equalTo: saveButton.leadingAnchor, constant: -12),
        ])
        contentStack.addArrangedSubview(avatarWrap)
        // 游客只开头像：昵称／用户名／签名表单整组不出现。
        formStack.isHidden = isGuestProfile
        contentStack.addArrangedSubview(formStack)
        // 顶行后留 16 间距再放头像（2026-12-09 Li 定：封面带已拿掉，
        // 旧 168 间距是给 180 高封面留的半压位，不再需要）。
        contentStack.setCustomSpacing(16, after: topRow)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            // L2：底边改走安全区。
            scrollView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            // 2026-12-14 键盘批：内容钉 contentLayoutGuide 等价收口，数值不变。
            contentStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 12),
            // L2：内容列最大宽 600 居中——窄屏时宽 = 屏宽 - 32（750 优先级），
            // 宽 ≥821 时被 600 上限压住并居中（P2-1 开关），宽 ≤820 时上限停用、列宽 = 屏宽 -32 撑满。
            contentStack.centerXAnchor.constraint(equalTo: scrollView.frameLayoutGuide.centerXAnchor),
            contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: scrollView.frameLayoutGuide.leadingAnchor, constant: 16),
            contentStack.trailingAnchor.constraint(lessThanOrEqualTo: scrollView.frameLayoutGuide.trailingAnchor, constant: -16),
            contentStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -20),
            closeButton.widthAnchor.constraint(equalToConstant: 44),
            closeButton.heightAnchor.constraint(equalToConstant: 44),
            saveButton.widthAnchor.constraint(equalToConstant: 44),
            saveButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            // 输入高度由容器最小高 44 定（BearyInputMetrics.inlineRowHeight），大字号随字长高。
        ])
        // 头像点按钮后加（层级最上），换头像点按不受影响。
        scrollView.addSubview(avatarTapButton)
        NSLayoutConstraint.activate([
            avatarTapButton.topAnchor.constraint(equalTo: avatarImageView.topAnchor),
            avatarTapButton.leadingAnchor.constraint(equalTo: avatarImageView.leadingAnchor),
            avatarTapButton.trailingAnchor.constraint(equalTo: avatarImageView.trailingAnchor),
            avatarTapButton.bottomAnchor.constraint(equalTo: avatarImageView.bottomAnchor),
        ])
        // L2（续）：窄屏时内容列宽 = 屏宽 - 32（999 钉常态宽，750 与标签
        // 压缩阻力同级会塌宽；宽 ≥821 时 required 的 600 上限仍压住）。
        let columnWidth = contentStack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -32)
        columnWidth.priority = UILayoutPriority(999)
        columnWidth.isActive = true
        // P2-1：600 上限改为可开关约束（初始激活，viewDidLayoutSubviews 按实际宽度纠正）。
        contentColumnWidthCap = contentStack.widthAnchor.constraint(lessThanOrEqualToConstant: BearyDesktop.columnWidth)
        contentColumnWidthCap?.isActive = true
    }
}
