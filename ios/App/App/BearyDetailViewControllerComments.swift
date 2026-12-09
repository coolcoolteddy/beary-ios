import UIKit

// O-2 拆分：评论区搭建＋加载/渲染/发送/键盘（自 BearyDetailViewController.swift 纯搬移，零行为变化）

extension BearyDetailViewController {

    // MARK: - 详情页评论（2026-12-06 Li 定：只给自己写，不做社交评论；v1 不做编辑）

    func buildComments() {
        commentsSectionStack.translatesAutoresizingMaskIntoConstraints = false
        commentsSectionStack.axis = .vertical
        commentsSectionStack.spacing = BearySpace.md
        commentsSectionStack.alignment = .fill
        commentsTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        commentsTitleLabel.font = BearyDynamicType.sectionTitleFont()
        commentsTitleLabel.textColor = BearyColors.ink
        commentsTitleLabel.text = NSLocalizedString("detail.comments.title", comment: "")
        commentsListStack.translatesAutoresizingMaskIntoConstraints = false
        commentsListStack.axis = .vertical
        commentsListStack.spacing = BearySpace.md
        commentsEmptyLabel.translatesAutoresizingMaskIntoConstraints = false
        commentsEmptyLabel.font = BearyDynamicType.secondaryFont()
        commentsEmptyLabel.textColor = BearyColors.gray
        commentsEmptyLabel.text = NSLocalizedString("detail.comments.empty", comment: "")
        commentsSectionStack.addArrangedSubview(commentsTitleLabel)
        commentsSectionStack.addArrangedSubview(commentsEmptyLabel)
        commentsSectionStack.addArrangedSubview(commentsListStack)
        bodyStack.addArrangedSubview(commentsSectionStack)
        buildCommentReplyBar()
    }

    /// 底部悬浮回复条：输入框＋发送箭头，不加头像（2026-12-06 Li 定）。
    /// 输入框按搜索框口径（2026-12-06 Li 定）：50 高、surface2 底、圆角 25
    /// 胶囊、capped 16、灰占位；发送箭头放胶囊外面右边。条本身不另画底色＋
    /// 分隔线——胶囊就是条的主体。
    /// 多行自适应（2026-12-06 Li 定 Threads 式）：字少时 50 高一行，字多了
    /// 框向上抬高、随内容长高，最多 5 行封顶、再多框内滚动；发送钮贴输入框
    /// 底部右边对齐。私信输入框 updateInputTextViewHeight 同款口径。
    /// UITextView 没有 BearySearchField 工厂：字号/颜色/占位按工厂同款手写
    /// （capped 16、墨色字、灰占位），占位用盖在框内的 label（私信同款）；
    /// 回车改换行（单行时回车发送随 UITextField 一起去掉），发送只走纸飞机钮。
    /// 长度行为同搜索框清空钮（2026-12-06 Li 定）：默认满宽，有字时发送钮
    /// 出现、输入框收窄让位，字删光恢复满宽，两条 trailing 约束切换。
    func buildCommentReplyBar() {
        commentReplyBar.translatesAutoresizingMaskIntoConstraints = false
        commentReplyBar.backgroundColor = .clear
        // r7 test05：cappedFont 内部会再走一次 UIFontMetrics.scaledFont——
        // 传已缩放过的字体（fieldFont() 本身就是 scaledFont 的产物）会在
        // scaledFontForFont:maximumPointSize: 里抛异常，详情页打开即崩
        // （SIGABRT，见 r7 xcresult 两份 ips，pid 9988）。
        // 传原始字体（同文件游客提示条同款），capped 16 口径不变。
        let commentFont = BearyDynamicType.cappedFont(for: UIFont.systemFont(ofSize: 16)) // beary-lint: allow（cappedFont 内再缩放，传已缩放字体会崩，须传原始字体）
        commentInputTextView.translatesAutoresizingMaskIntoConstraints = false
        commentInputTextView.font = commentFont
        commentInputTextView.adjustsFontForContentSizeCategory = true
        commentInputTextView.textColor = BearyColors.ink
        commentInputTextView.backgroundColor = BearyColors.surface2
        commentInputTextView.layer.borderWidth = 0
        commentInputTextView.layer.cornerRadius = 25 // beary-lint: allow（搜索框 50 高胶囊半高圆角同款，Li 定）
        commentInputTextView.layer.masksToBounds = false
        commentInputTextView.delegate = self
        commentInputTextView.isScrollEnabled = true
        commentInputTextView.returnKeyType = .default
        commentInputTextView.autocorrectionType = .default
        commentInputTextView.textContainer.lineFragmentPadding = 0
        commentInputTextView.textContainerInset = UIEdgeInsets(top: commentInputVerticalPad, left: BearySpace.lg, bottom: commentInputVerticalPad, right: BearySpace.lg)
        commentPlaceholderLabel.translatesAutoresizingMaskIntoConstraints = false
        commentPlaceholderLabel.font = commentFont
        commentPlaceholderLabel.adjustsFontForContentSizeCategory = true
        commentPlaceholderLabel.textColor = BearyColors.gray
        commentPlaceholderLabel.text = NSLocalizedString("detail.comments.placeholder", comment: "")
        commentInputTextView.addSubview(commentPlaceholderLabel)
        commentPlaceholderTopConstraint = commentPlaceholderLabel.topAnchor.constraint(equalTo: commentInputTextView.topAnchor, constant: commentInputVerticalPad)
        NSLayoutConstraint.activate([
            commentPlaceholderTopConstraint,
            commentPlaceholderLabel.leadingAnchor.constraint(equalTo: commentInputTextView.leadingAnchor, constant: BearySpace.lg),
            commentPlaceholderLabel.trailingAnchor.constraint(lessThanOrEqualTo: commentInputTextView.trailingAnchor, constant: -BearySpace.lg),
        ].compactMap { $0 })
        commentInputHeightConstraint = commentInputTextView.heightAnchor.constraint(equalToConstant: Self.commentInputSingleLineHeight)
        commentInputHeightConstraint?.isActive = true
        commentSendButton.translatesAutoresizingMaskIntoConstraints = false
        commentSendButton.setImage(BearyFeedIconCache.image(named: "icon_send", pointSize: 24), for: .normal)
        commentSendButton.tintColor = BearyColors.ink
        commentSendButton.accessibilityLabel = NSLocalizedString("detail.comments.send", comment: "")
        commentSendButton.addTarget(self, action: #selector(commentSendTapped), for: .touchUpInside)
        commentSendButton.bearyAddPressFeedback()
        commentReplyBar.addSubview(commentInputTextView)
        commentReplyBar.addSubview(commentSendButton)
        view.addSubview(commentReplyBar)
        commentReplyBarBottomConstraint = commentReplyBar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor)
        commentReplyBarNarrowLeading = commentReplyBar.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16)
        commentReplyBarNarrowTrailing = commentReplyBar.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16)
        commentReplyBarWideWidth = commentReplyBar.widthAnchor.constraint(equalToConstant: 600)
        commentReplyBarWideCenterX = commentReplyBar.centerXAnchor.constraint(equalTo: view.centerXAnchor)
        commentReplyBarWideWidth?.isActive = false
        commentReplyBarWideCenterX?.isActive = false
        // 输入框右缘：发送钮出现时贴发送钮左缘−8、无发送钮时贴条右缘−16（两条约束互斥切换，搜索框清空钮同款）。
        commentInputToBarTrailing = commentInputTextView.trailingAnchor.constraint(equalTo: commentReplyBar.trailingAnchor, constant: -BearySpace.md)
        commentInputToSendLeading = commentInputTextView.trailingAnchor.constraint(equalTo: commentSendButton.leadingAnchor, constant: -BearySpace.sm)
        commentInputToBarTrailing?.isActive = true
        commentInputToSendLeading?.isActive = false
        NSLayoutConstraint.activate([
            commentSendButton.widthAnchor.constraint(equalToConstant: 24),
            commentSendButton.heightAnchor.constraint(equalToConstant: 24),
            commentSendButton.trailingAnchor.constraint(equalTo: commentReplyBar.trailingAnchor, constant: -BearySpace.md),
            // 发送钮贴输入框底部右边对齐（多行时跟最后一行走，不居中）：钮高 24、
            // 单行框高 50 时底缘 −13 正好让钮中心落在单行文字中心上。
            commentSendButton.bottomAnchor.constraint(equalTo: commentInputTextView.bottomAnchor, constant: -13),
            commentInputTextView.leadingAnchor.constraint(equalTo: commentReplyBar.leadingAnchor, constant: BearySpace.md),
            commentInputTextView.topAnchor.constraint(equalTo: commentReplyBar.topAnchor, constant: BearySpace.sm),
            commentInputTextView.bottomAnchor.constraint(equalTo: commentReplyBar.bottomAnchor, constant: -BearySpace.sm),
            commentReplyBarBottomConstraint,
            commentReplyBarNarrowLeading,
            commentReplyBarNarrowTrailing,
        ].compactMap { $0 })
        commentReplyBar.isHidden = true
        updateCommentSendButton()
    }

    /// 评论区显隐与加载：仅作者本人可见；别人不拉数据、整区隐藏不占位。
    /// 加载键含看者 id，账号切换后同一篇要重拉。
    func updateCommentsSection() {
        guard isAuthor, let entryId = entry.id else {
            commentsSectionStack.isHidden = true
            commentReplyBar.isHidden = true
            commentKeyboardInset = 0
            commentReplyBarBottomConstraint?.constant = 0
            applyCommentBottomInsets()
            return
        }
        commentsSectionStack.isHidden = false
        commentReplyBar.isHidden = false
        let viewerId = SessionManager.shared.currentUser?.id ?? -1
        let loadKey = entryId + "|" + String(viewerId)
        if commentsLoadedKey != loadKey {
            commentsLoadedKey = loadKey
            loadComments(entryId: entryId)
        }
        renderComments()
        applyCommentBottomInsets()
    }

    func loadComments(entryId: String) {
        BearyAPI.shared.fetchDiaryNotes(entryId: entryId) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success(let resp):
                self.comments = resp.notes ?? []
                self.renderComments()
            case .failure:
                BearyToast.show(in: self.view, message: NSLocalizedString("common.operation_failed_retry", comment: ""))
            }
        }
    }

    func renderComments() {
        for view in commentsListStack.arrangedSubviews {
            commentsListStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        for note in comments {
            commentsListStack.addArrangedSubview(makeCommentRow(note: note))
        }
        commentsListStack.isHidden = comments.isEmpty
        commentsEmptyLabel.isHidden = !comments.isEmpty
    }

    func makeCommentRow(note: BearyAPI.DiaryNote) -> UIView {
        let row = UIStackView()
        row.axis = .horizontal
        row.spacing = BearySpace.sm
        row.alignment = .top
        let textStack = UIStackView()
        textStack.axis = .vertical
        textStack.spacing = BearySpace.xs
        textStack.alignment = .fill
        let contentLabel = UILabel()
        contentLabel.font = BearyDynamicType.diaryBodyFont()
        contentLabel.textColor = BearyColors.ink
        contentLabel.numberOfLines = 0
        contentLabel.text = note.content
        let timeLabel = UILabel()
        timeLabel.font = BearyDynamicType.secondaryFont()
        timeLabel.textColor = BearyColors.gray
        timeLabel.text = BearyLocalizedDate.slashDateTimeString(from: Date(timeIntervalSince1970: TimeInterval(note.createdAt) / 1000.0), timeZone: entry.diaryTimeZone)
        textStack.addArrangedSubview(contentLabel)
        textStack.addArrangedSubview(timeLabel)
        let deleteButton = BearyHit44Button(type: .custom)
        deleteButton.setImage(BearyFeedIconCache.image(named: "icon_trash", pointSize: 20), for: .normal)
        deleteButton.tintColor = BearyColors.destructiveText
        deleteButton.accessibilityLabel = NSLocalizedString("detail.comments.delete", comment: "")
        deleteButton.tag = note.id
        deleteButton.addTarget(self, action: #selector(commentDeleteTapped(_:)), for: .touchUpInside)
        deleteButton.bearyAddPressFeedback()
        NSLayoutConstraint.activate([
            deleteButton.widthAnchor.constraint(equalToConstant: 24),
            deleteButton.heightAnchor.constraint(equalToConstant: 24),
        ])
        row.addArrangedSubview(textStack)
        row.addArrangedSubview(deleteButton)
        return row
    }

    /// 发送钮显隐、占位显隐与输入框右缘约束同步切换（搜索框清空钮同款）：
    /// 没字时发送钮藏、输入框钉条右缘满宽；有字时发送钮出现、输入框钉发送钮
    /// 左缘收窄让位。
    func updateCommentSendButton() {
        let hasText = !(commentInputTextView.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        commentSendButton.isHidden = !hasText
        commentPlaceholderLabel.isHidden = hasText
        commentInputToBarTrailing?.isActive = !hasText
        commentInputToSendLeading?.isActive = hasText
    }

    /// 输入框高度跟内容走（私信输入框 updateInputTextViewHeight 同款口径）：
    /// 空态一行 50，随输入长高，到 5 行封顶后框内滚动（isScrollEnabled 已开）。
    /// 只在高度变化时改约束，避免布局往复；长高时若已滑到底，offset 同量跟进、
    /// 最后一行评论钉在原地（不在底部时不碰 offset，阅读位置保留）。
    /// 框高变化后重算滚动区底内边距，最后一行不被条盖住。
    func updateCommentInputHeight() {
        // 字号变了（Dynamic Type）先刷新上下内边距与占位顶距，再量高。
        let verticalPad = commentInputVerticalPad
        if commentInputTextView.textContainerInset.top != verticalPad || commentInputTextView.textContainerInset.bottom != verticalPad {
            commentInputTextView.textContainerInset = UIEdgeInsets(top: verticalPad, left: BearySpace.lg, bottom: verticalPad, right: BearySpace.lg)
            commentPlaceholderTopConstraint?.constant = verticalPad
        }
        let width = commentInputTextView.bounds.width
        guard width > 0 else { return }
        let font = commentInputTextView.font ?? BearyDynamicType.fieldFont()
        let insets = commentInputTextView.textContainerInset.top + commentInputTextView.textContainerInset.bottom
        let minHeight = Self.commentInputSingleLineHeight
        let maxHeight = font.lineHeight * 5 + insets
        let fitting = commentInputTextView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        let height = min(max(fitting, minHeight), maxHeight)
        guard let constraint = commentInputHeightConstraint, constraint.constant != height else { return }
        let delta = height - constraint.constant
        let maxOffsetBefore = max(0, scrollView.contentSize.height - scrollView.bounds.height + scrollView.adjustedContentInset.bottom)
        let atBottom = scrollView.contentOffset.y >= maxOffsetBefore - 1
        constraint.constant = height
        view.layoutIfNeeded()
        applyCommentBottomInsets()
        if atBottom {
            let maxOffsetAfter = max(0, scrollView.contentSize.height - scrollView.bounds.height + scrollView.adjustedContentInset.bottom)
            scrollView.contentOffset.y = min(max(0, scrollView.contentOffset.y + delta), maxOffsetAfter)
        }
    }

    @objc func commentSendTapped() {
        sendComment()
    }

    func sendComment() {
        guard let entryId = entry.id else { return }
        let text = (commentInputTextView.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        commentInputTextView.text = ""
        updateCommentSendButton()
        updateCommentInputHeight()
        commentInputTextView.resignFirstResponder()
        // 乐观更新：先落行，失败回滚（与点赞同款口径）。
        commentTempId -= 1
        let temp = BearyAPI.DiaryNote(id: commentTempId, content: text, createdAt: Int(Date().timeIntervalSince1970 * 1000))
        comments.append(temp)
        renderComments()
        BearyAPI.shared.createDiaryNote(entryId: entryId, content: text) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success(let resp):
                if let note = resp.note, let idx = self.comments.firstIndex(where: { $0.id == temp.id }) {
                    self.comments[idx] = note
                    self.renderComments()
                }
            case .failure:
                self.comments.removeAll(where: { $0.id == temp.id })
                self.renderComments()
                BearyToast.show(in: self.view, message: NSLocalizedString("common.operation_failed_retry", comment: ""))
            }
        }
    }

    @objc func commentDeleteTapped(_ sender: UIButton) {
        let noteId = sender.tag
        guard let idx = comments.firstIndex(where: { $0.id == noteId }) else { return }
        let removed = comments[idx]
        comments.remove(at: idx)
        renderComments()
        BearyAPI.shared.deleteDiaryNote(noteId: noteId) { [weak self] result in
            guard let self = self else { return }
            if case .failure = result {
                self.comments.insert(removed, at: min(idx, self.comments.count))
                self.renderComments()
                BearyToast.show(in: self.view, message: NSLocalizedString("common.operation_failed_retry", comment: ""))
            }
        }
    }

    // 回复条跟键盘走（编辑资料页同款口径：只算键盘与滚动区底边的实际遮挡）：
    // 条底约束上抬遮挡高；滚动区底内边距 = 遮挡 + 条高 + 16，滑到底最后一行
    // 评论不被条盖住；键盘弹起时滚到底，让最新一条评论露在条上方。
    @objc func commentKeyboardWillShow(_ note: Notification) {
        guard commentInputTextView.isFirstResponder,
              let value = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue else { return }
        applyCommentKeyboard(note: note, keyboardFrame: view.convert(value.cgRectValue, from: nil))
    }

    @objc func commentKeyboardWillChangeFrame(_ note: Notification) {
        guard commentInputTextView.isFirstResponder,
              let value = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue else { return }
        applyCommentKeyboard(note: note, keyboardFrame: view.convert(value.cgRectValue, from: nil))
    }

    func applyCommentKeyboard(note: Notification, keyboardFrame: CGRect) {
        let scrollBottom = scrollView.frame.maxY
        let reachesBottom = keyboardFrame.maxY >= scrollBottom && keyboardFrame.minY < scrollBottom
        commentKeyboardInset = reachesBottom ? max(0, scrollBottom - keyboardFrame.minY) : 0
        let duration = (note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? NSNumber)?.doubleValue ?? BearyMotion.normal
        let curveValue = (note.userInfo?[UIResponder.keyboardAnimationCurveUserInfoKey] as? NSNumber)?.intValue ?? UIView.AnimationCurve.easeInOut.rawValue
        let options = UIView.AnimationOptions(rawValue: UInt(curveValue << 16))
        UIView.animate(withDuration: duration, delay: 0, options: [options, .beginFromCurrentState], animations: {
            self.commentReplyBarBottomConstraint?.constant = -self.commentKeyboardInset
            self.view.layoutIfNeeded()
            self.applyCommentBottomInsets()
            let bottomOffset = max(0, self.scrollView.contentSize.height - self.scrollView.bounds.height + self.scrollView.contentInset.bottom)
            self.scrollView.setContentOffset(CGPoint(x: 0, y: bottomOffset), animated: false)
        })
    }

    @objc func commentKeyboardWillHide(_ note: Notification) {
        commentKeyboardInset = 0
        let duration = (note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? NSNumber)?.doubleValue ?? BearyMotion.normal
        let curveValue = (note.userInfo?[UIResponder.keyboardAnimationCurveUserInfoKey] as? NSNumber)?.intValue ?? UIView.AnimationCurve.easeInOut.rawValue
        let options = UIView.AnimationOptions(rawValue: UInt(curveValue << 16))
        UIView.animate(withDuration: duration, delay: 0, options: [options, .beginFromCurrentState], animations: {
            self.commentReplyBarBottomConstraint?.constant = 0
            self.view.layoutIfNeeded()
            self.applyCommentBottomInsets()
        })
    }

    /// 滚动区底内边距唯一写点：键盘遮挡 + 回复条高 + 16（条可见时）。
    func applyCommentBottomInsets() {
        let barReserve: CGFloat = commentReplyBar.isHidden ? 0 : commentReplyBarHeight + BearySpace.md
        let total = commentKeyboardInset + barReserve
        scrollView.contentInset.bottom = total
        scrollView.verticalScrollIndicatorInsets.bottom = total
    }
}
