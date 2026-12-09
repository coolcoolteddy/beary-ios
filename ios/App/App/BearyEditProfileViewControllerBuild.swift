import UIKit

// O-2 拆分：表单小组件＋buildLayout（自 BearyEditProfileViewController.swift 纯搬移，零行为变化）

extension BearyEditProfileViewController {

    func updateDynamicLayerColors() {
        copyLinkButton.layer.bearyDynamicBorderColor = BearyColors.line
        // 头像圈色与个人主页同款（bg；动态色，深浅切换时重赋）。
        avatarImageView.layer.bearyDynamicBorderColor = BearyColors.bg
        updateBannerDim()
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

    /// F15：表单行包容器（网页 ed-row 口径：上下 15 内边距）。
    /// 字段内联提示行（数据同步审阅 #10）：与 handle 行下方的 hintWrap
    /// 同款位置与上下边距（文案左缘 72 = 标签 58＋间隙 14，与输入框左缘
    /// 对齐）；默认隐藏，stack 会收起。约束只用 constant，不走 stack
    /// spacing（lint 口径）。
    func makeFieldHintWrap(label: UILabel) -> UIView {
        let wrap = UIView()
        wrap.translatesAutoresizingMaskIntoConstraints = false
        wrap.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: 72),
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
            inner.topAnchor.constraint(equalTo: wrap.topAnchor, constant: 15),
            inner.leadingAnchor.constraint(equalTo: wrap.leadingAnchor),
            inner.trailingAnchor.constraint(equalTo: wrap.trailingAnchor),
            inner.bottomAnchor.constraint(equalTo: wrap.bottomAnchor, constant: -15),
        ])
        return wrap
    }

    func makeFormSeparator() -> UIView {
        let separator = UIView()
        separator.translatesAutoresizingMaskIntoConstraints = false
        separator.backgroundColor = BearyColors.line
        NSLayoutConstraint.activate([
            separator.heightAnchor.constraint(equalToConstant: 0.5),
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
        // F14：头像包容器（80 头像 + 相机角标），封面下半压 28；头像点按钮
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
        let nameRow = UIStackView(arrangedSubviews: [makeFormLabel("昵称"), nameField])
        nameRow.translatesAutoresizingMaskIntoConstraints = false
        nameRow.axis = .horizontal
        nameRow.spacing = 14 // beary-lint: allow
        nameRow.alignment = .center
        let handleInner = UIStackView(arrangedSubviews: [handlePrefixLabel, handleField])
        handleInner.translatesAutoresizingMaskIntoConstraints = false
        handleInner.axis = .horizontal
        handleInner.spacing = 0
        handleInner.alignment = .center
        let handleRow = UIStackView(arrangedSubviews: [makeFormLabel("用户名"), handleInner])
        handleRow.translatesAutoresizingMaskIntoConstraints = false
        handleRow.axis = .horizontal
        handleRow.spacing = 14 // beary-lint: allow
        handleRow.alignment = .center
        // 批 D 签名行：位置在名字行下方（与个人页名字下方签名行对应）、
        // 用户名行上方；与名字/用户名行同款 58 标签 + 输入框结构。
        let signatureRow = UIStackView(arrangedSubviews: [makeFormLabel("签名"), signatureField])
        signatureRow.translatesAutoresizingMaskIntoConstraints = false
        signatureRow.axis = .horizontal
        signatureRow.spacing = 14 // beary-lint: allow
        signatureRow.alignment = .center
        // 生日行（2026-11-20 服务端同步）：位置在签名行下方、用户名行上方；
        // 与名字/用户名行同款 58 标签 + 输入框结构。
        let birthdayRow = UIStackView(arrangedSubviews: [makeFormLabel(NSLocalizedString("editprofile.birthday", comment: "")), birthdayField])
        birthdayRow.translatesAutoresizingMaskIntoConstraints = false
        birthdayRow.axis = .horizontal
        birthdayRow.spacing = Self.formRowSpacing
        birthdayRow.alignment = .center
        // 城市行（P1：编辑资料页补城市行）：位置在生日行下方、用户名行上方；
        // 与名字/用户名行同款 58 标签 + 按钮结构（按钮只读，点按弹三级级联选择器）。
        let cityRowContent = UIView()
        cityRowContent.translatesAutoresizingMaskIntoConstraints = false
        cityRowContent.addSubview(cityButton)
        cityRowContent.addSubview(cityChevron)
        NSLayoutConstraint.activate([
            cityButton.leadingAnchor.constraint(equalTo: cityRowContent.leadingAnchor),
            cityButton.trailingAnchor.constraint(equalTo: cityRowContent.trailingAnchor),
            cityButton.topAnchor.constraint(equalTo: cityRowContent.topAnchor),
            cityButton.bottomAnchor.constraint(equalTo: cityRowContent.bottomAnchor),
            cityChevron.trailingAnchor.constraint(equalTo: cityRowContent.trailingAnchor),
            cityChevron.centerYAnchor.constraint(equalTo: cityRowContent.centerYAnchor),
            cityChevron.widthAnchor.constraint(equalToConstant: 14),
            cityChevron.heightAnchor.constraint(equalToConstant: 14),
            cityButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 28),
        ])
        let cityRow = UIStackView(arrangedSubviews: [makeFormLabel(NSLocalizedString("editprofile.city", comment: "")), cityRowContent])
        cityRow.translatesAutoresizingMaskIntoConstraints = false
        cityRow.axis = .horizontal
        cityRow.spacing = Self.formRowSpacing
        cityRow.alignment = .center
        // F15：提示行与标签同宽占位（网页 ed-subnote 左 90 = 页边 18 + 标签 58 + 间隙 14；
        // 本页内容列左 20，故占位取 58 + 间隙 14，与标签结构对齐）。
        let hintSpacer = UIView()
        hintSpacer.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            hintSpacer.widthAnchor.constraint(equalToConstant: 58),
        ])
        let hintRow = UIStackView(arrangedSubviews: [hintSpacer, hintLabel])
        hintRow.translatesAutoresizingMaskIntoConstraints = false
        hintRow.axis = .horizontal
        hintRow.spacing = 14 // beary-lint: allow
        hintRow.alignment = .center
        let hintWrap = UIView()
        hintWrap.translatesAutoresizingMaskIntoConstraints = false
        hintRow.translatesAutoresizingMaskIntoConstraints = false
        hintWrap.addSubview(hintRow)
        NSLayoutConstraint.activate([
            hintRow.topAnchor.constraint(equalTo: hintWrap.topAnchor, constant: 8),
            hintRow.leadingAnchor.constraint(equalTo: hintWrap.leadingAnchor),
            hintRow.trailingAnchor.constraint(equalTo: hintWrap.trailingAnchor),
            // 提示行下垫 8pt：文案不再贴着下方的分隔线（原 bottom 0 直贴分隔线）。
            hintRow.bottomAnchor.constraint(equalTo: hintWrap.bottomAnchor, constant: -8),
        ])
        // C4：只读邮箱行已删除（标签 + 灰值 + 「不在这里修改」整行移除；
        // 邮箱仍在设置页 ID 卡呈现，不在这里改）。
        // 改昵称／签名内联提示行（数据同步审阅 #10）：各贴在自己行下方，
        // 与 handle 行下方的 hintWrap 同款“行＋提示行＋分隔线”结构。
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
        formStack.addArrangedSubview(makeFormRowWrap(birthdayRow))
        formStack.addArrangedSubview(makeFormSeparator())
        formStack.addArrangedSubview(makeFormRowWrap(cityRow))
        formStack.addArrangedSubview(makeFormSeparator())
        formStack.addArrangedSubview(makeFormRowWrap(handleRow))
        formStack.addArrangedSubview(hintWrap)
        formStack.addArrangedSubview(makeFormSeparator())
        // F12：主页链接行（网页 ed-linkrow 口径：灰文案 + 复制钮）。
        let linkRow = UIStackView(arrangedSubviews: [linkLabel, copyLinkButton])
        linkRow.translatesAutoresizingMaskIntoConstraints = false
        linkRow.axis = .horizontal
        linkRow.spacing = 10 // beary-lint: allow
        linkRow.alignment = .center
        let linkWrap = UIView()
        linkWrap.translatesAutoresizingMaskIntoConstraints = false
        linkRow.translatesAutoresizingMaskIntoConstraints = false
        linkWrap.addSubview(linkRow)
        NSLayoutConstraint.activate([
            linkRow.topAnchor.constraint(equalTo: linkWrap.topAnchor, constant: 14),
            linkRow.leadingAnchor.constraint(equalTo: linkWrap.leadingAnchor),
            linkRow.trailingAnchor.constraint(equalTo: linkWrap.trailingAnchor),
            linkRow.bottomAnchor.constraint(equalTo: linkWrap.bottomAnchor),
            copyLinkButton.heightAnchor.constraint(equalToConstant: 44),
        ])
        // C4：跳设置页的「账户与安全」行已删除（设置页入口现为个人主页齿轮
        // 直达，不再经编辑页中转；本页只保留 [封面与头像][昵称][用户名 @handle]
        // [主页链接复制]）。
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
        contentStack.addArrangedSubview(formStack)
        contentStack.addArrangedSubview(linkWrap)
        // 封面已移出内容列（scrollView 级通栏，见下方 coverImageView 约束，不再吃
        // 内容列左右 20 内边距）；头像半压封面改由顶行后 168 间距实现
        // （180 封面高 + 16 行距 − 28 半压，与个人主页 -28 同口径）。
        // F14：头像半压封面（网页 ed-ava-row margin-top:-28 口径），
        // 封面已在内容列外，故这里直接给定行后间距。
        contentStack.setCustomSpacing(168, after: topRow)
        // F12：表单→链接行距 0（链接包容器自带 14 上边距 = 网页 margin-top:14）；
        // C4：链接行已为末行，旧「链接行→账户行距 26」随账户行一并删除。
        contentStack.setCustomSpacing(0, after: formStack)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            // L2：底边改走安全区。
            scrollView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            contentStack.topAnchor.constraint(equalTo: scrollView.topAnchor, constant: 12),
            // L2：内容列最大宽 600 居中——窄屏时宽 = 屏宽 - 32（750 优先级），
            // 宽 ≥821 时被 600 上限压住并居中（P2-1 开关），宽 ≤820 时上限停用、列宽 = 屏宽 -32 撑满。
            contentStack.centerXAnchor.constraint(equalTo: scrollView.frameLayoutGuide.centerXAnchor),
            contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: scrollView.leadingAnchor, constant: 16),
            contentStack.trailingAnchor.constraint(lessThanOrEqualTo: scrollView.trailingAnchor, constant: -16),
            contentStack.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor, constant: -20),
            closeButton.widthAnchor.constraint(equalToConstant: 44),
            saveButton.widthAnchor.constraint(equalToConstant: 44),
            coverImageView.heightAnchor.constraint(equalToConstant: BearyProfileCover.height),
            // U7：三输入框高度改最小 28（默认档外观不变），大字号时随字长高、不裁字。
            nameField.heightAnchor.constraint(greaterThanOrEqualToConstant: 28),
            signatureField.heightAnchor.constraint(greaterThanOrEqualToConstant: 28),
            birthdayField.heightAnchor.constraint(greaterThanOrEqualToConstant: 28),
            handleField.heightAnchor.constraint(greaterThanOrEqualToConstant: 28),
        ])
        // 封面通栏 + 点按：封面挂 scrollView、左右贴 frameLayoutGuide（与个人主页
        // 封面同款通栏）；点封面弹选择框（图库／景深背景，见 presentCoverSourcePicker）。
        // 头像按钮后加（层级在封面之上），故头像区点按仍走换头像、不与封面冲突。
        coverImageView.isUserInteractionEnabled = true
        coverImageView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(presentCoverSourcePicker)))
        // F9：封面上传进度条——贴封面底边（coverImageView clipsToBounds，条全宽
        // 可见；封面点按钮是透明覆盖层，条在其下、不挡点按）。平时隐藏，不占位。
        coverImageView.addSubview(coverUploadProgressView)
        NSLayoutConstraint.activate([
            coverUploadProgressView.leadingAnchor.constraint(equalTo: coverImageView.leadingAnchor),
            coverUploadProgressView.trailingAnchor.constraint(equalTo: coverImageView.trailingAnchor),
            coverUploadProgressView.bottomAnchor.constraint(equalTo: coverImageView.bottomAnchor),
            coverUploadProgressView.heightAnchor.constraint(equalToConstant: 3),
        ])
        scrollView.addSubview(coverImageView)
        // 头像半压封面：封面后加会盖住头像的上半 28pt（内容列先加、封面后加，
        // 层级上封面在内容列之上），故内容列须提至封面之上，头像整圆才可见；
        // 点按按钮在其后加入、仍保持最上层，换头像点按不受影响。
        scrollView.bringSubviewToFront(contentStack)
        // 2026-10-29 第 14 项：封面点按钮贴整幅封面、层级在内容列之上、
        // 头像钮之下——间隙区点按走换封面，头像区仍走换头像；封面原手势保留作兜底
        // （按钮盖住整幅封面时手势实际不触发）。
        scrollView.addSubview(coverTapButton)
        scrollView.addSubview(avatarTapButton)
        NSLayoutConstraint.activate([
            coverImageView.topAnchor.constraint(equalTo: topRow.bottomAnchor, constant: 16),
            coverImageView.leadingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.leadingAnchor),
            coverImageView.trailingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.trailingAnchor),
            coverTapButton.topAnchor.constraint(equalTo: coverImageView.topAnchor),
            coverTapButton.leadingAnchor.constraint(equalTo: coverImageView.leadingAnchor),
            coverTapButton.trailingAnchor.constraint(equalTo: coverImageView.trailingAnchor),
            coverTapButton.bottomAnchor.constraint(equalTo: coverImageView.bottomAnchor),
            avatarTapButton.topAnchor.constraint(equalTo: avatarImageView.topAnchor),
            avatarTapButton.leadingAnchor.constraint(equalTo: avatarImageView.leadingAnchor),
            avatarTapButton.trailingAnchor.constraint(equalTo: avatarImageView.trailingAnchor),
            avatarTapButton.bottomAnchor.constraint(equalTo: avatarImageView.bottomAnchor),
        ])
        // L2（续）：窄屏时内容列宽 = 屏宽 - 32（750 优先级；宽 ≥821 时被 600 上限压住）。
        let columnWidth = contentStack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -32)
        columnWidth.priority = UILayoutPriority(750)
        columnWidth.isActive = true
        // P2-1：600 上限改为可开关约束（初始激活，viewDidLayoutSubviews 按实际宽度纠正）。
        contentColumnWidthCap = contentStack.widthAnchor.constraint(lessThanOrEqualToConstant: 600)
        contentColumnWidthCap?.isActive = true
    }
}
