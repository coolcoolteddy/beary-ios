import UIKit
import PhotosUI

// O-2 拆分：评论区搭建＋加载/渲染/发送/键盘（自 BearyDetailViewController.swift 纯搬移，零行为变化）

/// 评论配图无障碍元素：与图内重试钮并列暴露（图本身作元素会把重试钮
/// 吞掉）；激活与点按手势走同一开灯箱入口。
private final class BearyCommentImageAccessibilityElement: UIAccessibilityElement {
    var onActivate: (() -> Void)?
    override func accessibilityActivate() -> Bool {
        guard let onActivate = onActivate else { return false }
        onActivate()
        return true
    }
}

private final class BearyCommentImageView: UIImageView {
    private var imageAccessibilityElement: BearyCommentImageAccessibilityElement?
    var onActivate: (() -> Void)? {
        didSet { imageAccessibilityElement?.onActivate = onActivate }
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        imageAccessibilityElement?.accessibilityFrameInContainerSpace = bounds
    }
    func configureAccessibility(retryButton: UIView?) {
        let element = BearyCommentImageAccessibilityElement(accessibilityContainer: self)
        element.accessibilityTraits = [.button, .image]
        element.accessibilityLabel = NSLocalizedString("detail.comments.image_accessibility_label", comment: "")
        element.onActivate = onActivate
        element.accessibilityFrameInContainerSpace = bounds
        imageAccessibilityElement = element
        accessibilityElements = retryButton.map { [element, $0] } ?? [element]
    }
}

/// polish-p2-15: comment row carrying identity + content signature for reuse.
private final class BearyCommentRowView: UIStackView {
    var noteId: Int = 0
    var signature: String = ""
}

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
        BearyButton.configureRetryInline(commentsRetryButton,
                                         title: NSLocalizedString("profile.modules.load_failed_retry", comment: ""),
                                         font: BearyDynamicType.secondaryFont(),
                                         color: BearyColors.gray,
                                         alignment: .leading)
        commentsRetryButton.isHidden = true
        commentsRetryButton.addTarget(self, action: #selector(commentsRetryTapped), for: .touchUpInside)
        commentsRetryButton.bearyAddPressFeedback()
        commentsSectionStack.addArrangedSubview(commentsTitleLabel)
        commentsSectionStack.addArrangedSubview(commentsEmptyLabel)
        commentsSectionStack.addArrangedSubview(commentsRetryButton)
        commentsSectionStack.addArrangedSubview(commentsListStack)
        // 评论区与日记间的分割线：回应行下方、评论标题上方，App 标准 line 色、
        // 0.5pt hairline（2026-12-11 Li 定变细；位置靠回应行高占满一行保证不穿加号）。
        commentSectionDividerView.translatesAutoresizingMaskIntoConstraints = false
        commentSectionDividerView.backgroundColor = BearyColors.line
        bodyStack.addArrangedSubview(commentSectionDividerView)
        NSLayoutConstraint.activate([
            commentSectionDividerView.heightAnchor.constraint(equalToConstant: 0.5),
        ])
        bodyStack.setCustomSpacing(BearySpace.xl, after: commentSectionDividerView)
        bodyStack.addArrangedSubview(commentsSectionStack)
        buildCommentReplyBar()
    }

    /// 底部悬浮回复条：输入框＋发送箭头，不加头像（2026-12-06 Li 定）。
    /// 发图钮（2026-12-09 Li 定加上；2026-12-11 Li 定收进输入框里）：编辑器图片钮
    /// 同款 icon_image 24pt，收进输入胶囊左侧、与发送钮同款贴输入框底部对齐；
    /// 文字从图标后开始；单张，选完先在输入框上方出 72 高预览（可移除），点发送时
    /// 先上传拿 key 再建评论；GIF 钮仍不加。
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
        BearyCapsuleTextInput.configure(textView: commentInputTextView,
                                        placeholderLabel: commentPlaceholderLabel,
                                        placeholder: NSLocalizedString("detail.comments.placeholder", comment: ""),
                                        font: commentFont,
                                        verticalPad: commentInputVerticalPad,
                                        leftInset: commentInputTextLeftInset)
        commentInputTextView.delegate = self
        commentInputTextView.isScrollEnabled = true
        commentInputTextView.returnKeyType = .default
        commentInputTextView.accessibilityLabel = NSLocalizedString("detail.comments.input_accessibility_label", comment: "")
        commentPlaceholderTopConstraint = commentPlaceholderLabel.topAnchor.constraint(equalTo: commentInputTextView.topAnchor, constant: commentInputVerticalPad)
        NSLayoutConstraint.activate([
            commentPlaceholderTopConstraint,
            commentPlaceholderLabel.leadingAnchor.constraint(equalTo: commentInputTextView.leadingAnchor, constant: commentInputTextLeftInset),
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
        // 发图钮：编辑器图片钮同款 icon_image 24pt＋Hit44＋按压反馈，钉输入框左侧。
        commentImageButton.translatesAutoresizingMaskIntoConstraints = false
        commentImageButton.setImage(BearyFeedIconCache.image(named: "icon_image", pointSize: 24), for: .normal)
        commentImageButton.tintColor = BearyColors.ink
        commentImageButton.accessibilityLabel = NSLocalizedString("detail.comments.add_image", comment: "")
        commentImageButton.addTarget(self, action: #selector(commentImageTapped), for: .touchUpInside)
        commentImageButton.bearyAddPressFeedback()
        // 待发配图预览行：72 高缩略图＋移除钮；无图时高 0、间距 0，不占位（见
        // updateCommentImagePreview）。
        commentImagePreviewContainer.translatesAutoresizingMaskIntoConstraints = false
        commentImagePreviewContainer.isHidden = true
        commentImagePreviewImageView.translatesAutoresizingMaskIntoConstraints = false
        commentImagePreviewImageView.contentMode = .scaleAspectFill
        commentImagePreviewImageView.clipsToBounds = true
        commentImagePreviewImageView.layer.cornerRadius = BearyCorners.single
        commentImageRemoveButton.translatesAutoresizingMaskIntoConstraints = false
        commentImageRemoveButton.setImage(BearyFeedIconCache.image(named: "icon_close", pointSize: 20), for: .normal)
        commentImageRemoveButton.tintColor = BearyColors.ink
        commentImageRemoveButton.accessibilityLabel = NSLocalizedString("detail.comments.remove_image", comment: "")
        commentImageRemoveButton.addTarget(self, action: #selector(commentImageRemoveTapped), for: .touchUpInside)
        commentImageRemoveButton.bearyAddPressFeedback()
        commentImagePreviewContainer.addSubview(commentImagePreviewImageView)
        commentImagePreviewContainer.addSubview(commentImageRemoveButton)
        commentImagePreviewHeightConstraint = commentImagePreviewContainer.heightAnchor.constraint(equalToConstant: 0)
        commentImagePreviewSpacingConstraint = commentImagePreviewContainer.bottomAnchor.constraint(equalTo: commentInputTextView.topAnchor, constant: 0)
        commentReplyBar.addSubview(commentImagePreviewContainer)
        commentReplyBar.addSubview(commentImageButton)
        commentReplyBar.addSubview(commentInputTextView)
        commentReplyBar.addSubview(commentSendButton)
        // 发图钮叠在输入框上层：输入框后加，框会盖住收进胶囊里的图标。
        commentReplyBar.bringSubviewToFront(commentImageButton)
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
            // 发图钮收进输入胶囊左侧（图标左 12，文字从图标后开始，见
            // commentInputTextLeftInset），与发送钮同款贴输入框底部对齐。
            commentImageButton.widthAnchor.constraint(equalToConstant: 24),
            commentImageButton.heightAnchor.constraint(equalToConstant: 24),
            commentImageButton.leadingAnchor.constraint(equalTo: commentInputTextView.leadingAnchor, constant: BearySpace.md),
            commentImageButton.bottomAnchor.constraint(equalTo: commentInputTextView.bottomAnchor, constant: -13),
            // 预览行钉条顶（无图时高 0、与输入框间距 0，不占位）；输入框顶改钉
            // 预览行底（间距约束见 commentImagePreviewSpacingConstraint）。
            commentImagePreviewContainer.topAnchor.constraint(equalTo: commentReplyBar.topAnchor, constant: BearySpace.sm),
            commentImagePreviewContainer.leadingAnchor.constraint(equalTo: commentReplyBar.leadingAnchor, constant: BearySpace.md),
            commentImagePreviewContainer.trailingAnchor.constraint(equalTo: commentReplyBar.trailingAnchor, constant: -BearySpace.md),
            commentImagePreviewHeightConstraint,
            commentImagePreviewSpacingConstraint,
            commentImagePreviewImageView.topAnchor.constraint(equalTo: commentImagePreviewContainer.topAnchor),
            commentImagePreviewImageView.bottomAnchor.constraint(equalTo: commentImagePreviewContainer.bottomAnchor),
            commentImagePreviewImageView.leadingAnchor.constraint(equalTo: commentImagePreviewContainer.leadingAnchor),
            commentImagePreviewImageView.widthAnchor.constraint(equalTo: commentImagePreviewImageView.heightAnchor),
            commentImageRemoveButton.widthAnchor.constraint(equalToConstant: 24),
            commentImageRemoveButton.heightAnchor.constraint(equalToConstant: 24),
            commentImageRemoveButton.leadingAnchor.constraint(equalTo: commentImagePreviewImageView.trailingAnchor, constant: BearySpace.sm),
            commentImageRemoveButton.centerYAnchor.constraint(equalTo: commentImagePreviewContainer.centerYAnchor),
            // 输入胶囊满宽：左缘钉条左缘，图标叠在胶囊里面（见上，钮在框上层）。
            commentInputTextView.leadingAnchor.constraint(equalTo: commentReplyBar.leadingAnchor, constant: BearySpace.md),
            commentInputTextView.bottomAnchor.constraint(equalTo: commentReplyBar.bottomAnchor, constant: -BearySpace.sm),
            commentReplyBarBottomConstraint,
            commentReplyBarNarrowLeading,
            commentReplyBarNarrowTrailing,
        ].compactMap { $0 })
        commentReplyBar.isHidden = true
        restoreCommentDraft()
        updateCommentSendButton()
        updateCommentInputHeight()
    }

    // MARK: - 评论草稿（opt-A19：离开详情再回来，输入条文字还在）

    private var commentDraftKey: String? {
        guard let entryId = entry.id, !entryId.isEmpty else { return nil }
        return "beary.commentDraft." + entryId
    }

    /// 输入变化即存本机（按篇）；清空即删存档，发送成功不复活。
    func persistCommentDraft() {
        guard let key = commentDraftKey else { return }
        let text = commentInputTextView.text ?? ""
        if text.isEmpty {
            UserDefaults.standard.removeObject(forKey: key)
        } else {
            UserDefaults.standard.set(text, forKey: key)
        }
    }

    private func restoreCommentDraft() {
        guard let key = commentDraftKey,
              let draft = UserDefaults.standard.string(forKey: key), !draft.isEmpty else { return }
        commentInputTextView.text = draft
    }

    /// 评论区显隐与加载：仅作者本人可见；别人不拉数据、整区隐藏不占位。
    /// 加载键含看者 id，账号切换后同一篇要重拉。游客本地篇除外：评论是
    /// 服务端笔记，本地篇在服务端无此 id，不拉、不显回复条（免假空态）。
    func updateCommentsSection() {
        // opt-A15：只留本机篇整区隐藏、不拉不发——评论是服务端笔记，
        // 在只留本机篇下继续走服务端违该开关的隐私承诺（游客本地篇同理）。
        guard isAuthor, !isGuestLocalEntry, !entry.isDeviceOnly, let entryId = entry.id else {
            commentsSectionStack.isHidden = true
            commentSectionDividerView.isHidden = true
            commentReplyBar.isHidden = true
            commentKeyboardInset = 0
            commentReplyBarBottomConstraint?.constant = 0
            applyCommentBottomInsets()
            return
        }
        commentsSectionStack.isHidden = false
        commentSectionDividerView.isHidden = false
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
        // opt-A16：带代次＋篇目＋看者复核回包（详情 retryFetchDetail 同口径），
        // 换号或连点重试时旧回包后到不覆盖新结果。
        commentsLoadSeq += 1
        let seq = commentsLoadSeq
        let viewerId = SessionManager.shared.currentUser?.id ?? -1
        commentsLoading = true
        renderComments()
        BearyAPI.shared.fetchDiaryNotes(entryId: entryId) { [weak self] result in
            guard let self = self else { return }
            guard seq == self.commentsLoadSeq,
                  self.entry.id == entryId,
                  (SessionManager.shared.currentUser?.id ?? -1) == viewerId else { return }
            self.commentsLoading = false
            switch result {
            case .success(let resp):
                self.commentsLoadFailed = false
                self.comments = resp.notes ?? []
                self.renderComments()
            case .failure:
                // 失败亮常驻重试行替代空态，不再只 toast 一次就装作没评论；
                // commentsLoadedKey 已写入防自动重拉，重试走重试行点按。
                self.commentsLoadFailed = true
                self.renderComments()
            }
        }
    }

    /// polish-p2-15: signature of everything a row renders; equal means reuse.
    private func commentRowSignature(note: BearyAPI.DiaryNote) -> String {
        let local = commentLocalImages[note.id].map { String(describing: ObjectIdentifier($0)) } ?? ""
        // Signed URLs rotate per fetch; with a key they do not change the image.
        let urlPart = (note.imageKey?.isEmpty ?? true) ? (note.imageUrl ?? "") + (note.thumbUrl ?? "") : ""
        return [note.content, String(note.createdAt), note.imageKey ?? "", urlPart, local,
                entry.diaryTimeZone.identifier, traitCollection.preferredContentSizeCategory.rawValue,
                String(traitCollection.userInterfaceStyle.rawValue)].joined(separator: "\u{1}")
    }

    func renderComments() {
        // polish-p2-15: reuse rows by id when signature unchanged; only
        // added/changed rows are built, removed rows leave the stack.
        var existing: [Int: BearyCommentRowView] = [:]
        for view in commentsListStack.arrangedSubviews {
            if let row = view as? BearyCommentRowView, existing[row.noteId] == nil {
                existing[row.noteId] = row
            }
        }
        var desired: [UIView] = []
        var used: Set<ObjectIdentifier> = []
        for note in comments {
            if let row = existing[note.id], row.signature == commentRowSignature(note: note),
               !used.contains(ObjectIdentifier(row)) {
                desired.append(row)
                used.insert(ObjectIdentifier(row))
            } else {
                desired.append(makeCommentRow(note: note))
            }
        }
        let desiredIds = Set(desired.map { ObjectIdentifier($0) })
        for view in commentsListStack.arrangedSubviews where !desiredIds.contains(ObjectIdentifier(view)) {
            commentsListStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        for (index, row) in desired.enumerated() {
            if index < commentsListStack.arrangedSubviews.count,
               commentsListStack.arrangedSubviews[index] === row {
                continue
            }
            commentsListStack.insertArrangedSubview(row, at: index)
        }
        commentsListStack.isHidden = comments.isEmpty
        commentsEmptyLabel.isHidden = !comments.isEmpty || commentsLoadFailed
        commentsRetryButton.isHidden = !commentsLoadFailed
        commentsRetryButton.isEnabled = !commentsLoading
    }

    @objc func commentsRetryTapped() {
        guard let entryId = entry.id else { return }
        commentsLoadFailed = false
        renderComments()
        loadComments(entryId: entryId)
    }

    /// 评论配图 URL：优先服务端回包的签名链接（image_url／thumb_url，23–24 小时有效），
    /// 弱网只取缩略图时 thumb 优先，否则原图优先；无签名链接时退回 key 现算
    ///（BearyImageURLs.imageURL，同日记图口径）。
    private func commentImageURL(for note: BearyAPI.DiaryNote) -> URL? {
        if BearyConnectivity.shouldLoadThumbnailOnly {
            if let thumb = note.thumbUrl, let url = URL(string: thumb) { return url }
            if let full = note.imageUrl, let url = URL(string: full) { return url }
        } else {
            if let full = note.imageUrl, let url = URL(string: full) { return url }
            if let thumb = note.thumbUrl, let url = URL(string: thumb) { return url }
        }
        guard let key = note.imageKey, !key.isEmpty else { return nil }
        return BearyImageURLs.imageURL(key: key, thumb: BearyConnectivity.shouldLoadThumbnailOnly)
    }

    func makeCommentRow(note: BearyAPI.DiaryNote) -> UIView {
        let row = BearyCommentRowView()
        row.noteId = note.id
        row.signature = commentRowSignature(note: note)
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
        let commentParagraph = NSMutableParagraphStyle()
        commentParagraph.lineHeightMultiple = 1.36
        contentLabel.attributedText = NSAttributedString(string: note.content, attributes: [
            .font: BearyDynamicType.diaryBodyFont(),
            .foregroundColor: BearyColors.ink,
            .paragraphStyle: commentParagraph,
        ])
        let timeLabel = UILabel()
        timeLabel.font = BearyDynamicType.secondaryFont()
        timeLabel.textColor = BearyColors.gray
        timeLabel.text = BearyLocalizedDate.slashDateTimeString(from: Date(timeIntervalSince1970: TimeInterval(note.createdAt) / 1000.0), timeZone: entry.diaryTimeZone)
        textStack.addArrangedSubview(contentLabel)
        // 配图（2026-12-09 Li 定）：单张，日记图片条同款——模糊占位＋淡入
        // （bearyFeedLoadImage blurUp）、失败亮重试钮；乐观行先画本地原图，
        // 服务端回包带签名链接（image_url／thumb_url）后改走 URL 加载，
        // 无签名链接时退回 key 现算（BearyImageURLs.imageURL，同日记图口径）。
        let hasImage = !(note.imageKey?.isEmpty ?? true) || !(note.imageUrl?.isEmpty ?? true) || !(note.thumbUrl?.isEmpty ?? true)
        if hasImage || commentLocalImages[note.id] != nil {
            let imageView = BearyCommentImageView()
            imageView.translatesAutoresizingMaskIntoConstraints = false
            imageView.contentMode = .scaleAspectFill
            imageView.clipsToBounds = true
            imageView.layer.cornerRadius = BearyCorners.single
            imageView.isUserInteractionEnabled = true
            imageView.tag = note.id
            imageView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(commentAttachedImageTapped(_:))))
            imageView.onActivate = { [weak self, weak imageView] in
                self?.openCommentImage(note: note, imageView: imageView)
            }
            NSLayoutConstraint.activate([
                imageView.heightAnchor.constraint(equalToConstant: BearyImageStrip.height),
            ])
            textStack.addArrangedSubview(imageView)
            var commentRetryButton: UIView?
            if let localImage = commentLocalImages[note.id] {
                imageView.image = localImage
            } else if let url = commentImageURL(for: note) {
                let retryButton = bearyFeedRetryButton(target: self, action: #selector(commentImageRetryTapped(_:)))
                commentRetryButton = retryButton
                imageView.addSubview(retryButton)
                NSLayoutConstraint.activate([
                    retryButton.centerXAnchor.constraint(equalTo: imageView.centerXAnchor),
                    retryButton.centerYAnchor.constraint(equalTo: imageView.centerYAnchor),
                ])
                bearyFeedLoadImage(into: imageView, url: url, retryButton: retryButton, blurUp: !BearyConnectivity.shouldLoadThumbnailOnly)
            }
            imageView.configureAccessibility(retryButton: commentRetryButton)
        }
        textStack.addArrangedSubview(timeLabel)
        let deleteButton = BearyHit44Button(type: .custom)
        deleteButton.setImage(BearyFeedIconCache.image(named: "icon_trash", pointSize: 20), for: .normal)
        deleteButton.tintColor = BearyColors.destructiveText
        let commentSummary = note.content.trimmingCharacters(in: .whitespacesAndNewlines)
        deleteButton.accessibilityLabel = commentSummary.isEmpty
            ? NSLocalizedString("detail.comments.delete", comment: "")
            : String(format: NSLocalizedString("detail.comments.delete_accessibility_label", comment: ""), String(commentSummary.prefix(30)))
        deleteButton.tag = note.id
        // opt-A14：乐观临时行（负 id）不给删除钮——服务端无此 id，删除必
        // 失败插回、创建成功后评论复活；等真行替换后删除钮自然出现。
        deleteButton.isHidden = note.id < 0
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
    /// 没字且没图时发送钮藏、输入框钉条右缘满宽；有字或有图时发送钮出现、输入框
    /// 钉发送钮左缘收窄让位。占位只跟文字走：只选了图没写字时占位仍显示。
    /// polish-p2-12：评论浮栏布局变化走微弹簧过渡（发送钮显隐挤压、
    /// 预览行出入、输入长高同口径）；减动效/未进窗口直设终值。
    func animateCommentBarLayout(_ changes: @escaping () -> Void) {
        guard !UIAccessibility.isReduceMotionEnabled, view.window != nil else {
            changes()
            view.layoutIfNeeded()
            return
        }
        BearyMotion.springAnimate(duration: BearyMotion.micro, options: [.beginFromCurrentState, .allowUserInteraction], animations: {
            changes()
            self.view.layoutIfNeeded()
        })
    }

    func updateCommentSendButton() {
        let hasText = !(commentInputTextView.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasImage = commentPendingImage != nil
        let canSend = hasText || hasImage
        let sendVisibilityChanged = commentSendButton.isHidden == canSend
        commentSendButton.isHidden = !canSend
        // opt-A13：带图上传在途时发送钮禁用降透明，忙碌态可见、连点无效。
        commentSendButton.isEnabled = !commentSending
        commentSendButton.alpha = commentSending ? 0.4 : 1
        commentPlaceholderLabel.isHidden = hasText
        commentInputToBarTrailing?.isActive = !canSend
        commentInputToSendLeading?.isActive = canSend
        if sendVisibilityChanged {
            animateCommentBarLayout {}
        }
    }

    /// 待发配图预览行显隐：有图时 72 高缩略图＋与输入框 8 间距，无图时高 0、
    /// 间距 0，回复条回到无图时的高度（见 buildCommentReplyBar）。
    func updateCommentImagePreview() {
        let hasImage = commentPendingImage != nil
        let previewVisibilityChanged = commentImagePreviewContainer.isHidden == hasImage
        commentImagePreviewImageView.image = commentPendingImage
        commentImagePreviewContainer.isHidden = !hasImage
        commentImagePreviewHeightConstraint?.constant = hasImage ? 72 : 0
        commentImagePreviewSpacingConstraint?.constant = hasImage ? -BearySpace.sm : 0
        if previewVisibilityChanged {
            animateCommentBarLayout {}
        }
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
            commentInputTextView.textContainerInset = UIEdgeInsets(top: verticalPad, left: commentInputTextLeftInset, bottom: verticalPad, right: BearySpace.lg)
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
        // polish-p2-12：长高走微弹簧；底内边距与贴底 offset 同动画块落位，
        // 最后一行不跳。减动效直设终值（animateCommentBarLayout 内门控）。
        animateCommentBarLayout {
            // 底内边距按条高增量同步（动画中 bounds 仍是旧帧，
            // applyCommentBottomInsets 读实测高会滞后一拍）。
            if !self.commentReplyBar.isHidden {
                self.scrollView.contentInset.bottom += delta
                self.scrollView.verticalScrollIndicatorInsets.bottom += delta
            }
            if atBottom {
                self.scrollView.contentOffset.y += delta
            }
        }
    }

    @objc func commentSendTapped() {
        sendComment()
    }

    /// 发送：有图时先走现行日记图片上传口径（BearyImageUploadAttempt：压缩图
    /// 长边 1600＋480 缩略图）拿 R2 key，成功后再建评论；上传失败只 toast、文字
    /// 与待发图都留在条里（行还没落下，无可回滚），点发送可重试。无图时直发。
    /// 纯图评论（没写字只有图）也放行，content 发空串——须服务端放行
    /// content 为空＋image_key 有值的创建（见 createDiaryNote）。
    func sendComment() {
        // opt-A13 在途守卫＋opt-A15 只留本机不发服务端（显隐已藏整区，
        // 此处再守一道，防状态变化间隙漏发）。
        guard !commentSending, !entry.isDeviceOnly, let entryId = entry.id else { return }
        let text = (commentInputTextView.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let pendingImage = commentPendingImage
        guard !text.isEmpty || pendingImage != nil else { return }
        guard let image = pendingImage else {
            postComment(entryId: entryId, text: text, imageKey: nil, localImage: nil)
            return
        }
        guard let full = BearyImagePrep.jpegData(image), let thumb = BearyImagePrep.thumbData(image) else {
            BearyToast.show(in: view, message: NSLocalizedString("detail.comments.image_read_failed", comment: ""))
            return
        }
        commentSending = true
        updateCommentSendButton()
        BearyImageUploadAttempt.upload(full: full, thumbData: thumb) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.commentSending = false
                switch result {
                case .success(let ok):
                    self.postComment(entryId: entryId, text: text, imageKey: ok.key, localImage: image)
                case .failure:
                    self.updateCommentSendButton()
                    BearyToast.show(in: self.view, message: NSLocalizedString("detail.comments.image_upload_failed", comment: ""))
                }
            }
        }
    }

    /// 建评论本体：先清条（文字＋待发图＋预览），再乐观落行，失败回滚＋toast
    /// （与点赞同款口径）；成功时服务端回包替换临时行、本地图改走 URL 加载。
    func postComment(entryId: String, text: String, imageKey: String?, localImage: UIImage?) {
        commentInputTextView.text = ""
        persistCommentDraft()
        commentPendingImage = nil
        updateCommentImagePreview()
        updateCommentSendButton()
        updateCommentInputHeight()
        // polish-p2-16：发送不收键盘、保持焦点可连写（Threads 同款），
        // 新行落下后滚到回复条上方可见（见下方 scrollCommentsToBottom）。
        // 乐观更新：先落行，失败回滚（与点赞同款口径）。
        commentTempId -= 1
        let temp = BearyAPI.DiaryNote(id: commentTempId, content: text, imageKey: imageKey, imageUrl: nil, thumbUrl: nil, createdAt: Int(Date().timeIntervalSince1970 * 1000))
        comments.append(temp)
        if let localImage { commentLocalImages[temp.id] = localImage }
        renderComments()
        scrollCommentsToBottom()
        BearyAPI.shared.createDiaryNote(entryId: entryId, content: text, imageKey: imageKey) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success(let resp):
                self.commentLocalImages.removeValue(forKey: temp.id)
                if let note = resp.note, let idx = self.comments.firstIndex(where: { $0.id == temp.id }) {
                    self.comments[idx] = note
                    self.renderComments()
                }
            case .failure:
                self.commentLocalImages.removeValue(forKey: temp.id)
                self.comments.removeAll(where: { $0.id == temp.id })
                self.renderComments()
                // 原文与待发图还回输入条（与配图上传失败同口径），长评论不用重打；
                // 用户已在写新一条时不覆盖新输入。
                if (self.commentInputTextView.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    self.commentInputTextView.text = text
                    self.persistCommentDraft()
                }
                if self.commentPendingImage == nil, let localImage {
                    self.commentPendingImage = localImage
                    self.updateCommentImagePreview()
                }
                self.updateCommentSendButton()
                self.updateCommentInputHeight()
                BearyToast.show(in: self.view, message: NSLocalizedString("common.operation_failed_retry", comment: ""))
            }
        }
    }

    @objc func commentImageTapped() {
        guard !commentSending else { return }
        var config = PHPickerConfiguration()
        config.selectionLimit = 1
        config.filter = .images
        config.selection = .ordered
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = self
        present(picker, animated: BearyMotion.animated(true))
    }

    @objc func commentImageRemoveTapped() {
        guard !commentSending else { return }
        commentPendingImage = nil
        updateCommentImagePreview()
        updateCommentSendButton()
    }

    @objc func commentImageRetryTapped(_ sender: BearyFeedRetryButton) {
        bearyFeedPerformRetry(sender)
    }

    @objc func commentAttachedImageTapped(_ gesture: UITapGestureRecognizer) {
        guard let imageView = gesture.view as? BearyCommentImageView else { return }
        // 图内重试钮可见时，点在钮上只重试、不开灯箱。
        let location = gesture.location(in: imageView)
        if imageView.subviews.contains(where: { $0 is UIControl && !$0.isHidden && $0.frame.contains(location) }) { return }
        guard let note = comments.first(where: { $0.id == imageView.tag }) else { return }
        openCommentImage(note: note, imageView: imageView)
    }

    /// 评论配图开灯箱（点按手势与 VoiceOver 双击共用）：有服务端 key 走
    /// key 灯箱（原图），只有本地图／已加载图走本地图模式；关闭后焦点回配图。
    func openCommentImage(note: BearyAPI.DiaryNote, imageView: UIImageView?) {
        let originFrame = imageView.map { $0.convert($0.bounds, to: nil) }
        if let key = note.imageKey, !key.isEmpty {
            presentImageViewer(imageKeys: [key], startIndex: 0, thumbnail: imageView?.image, originFrame: originFrame) { viewer in
                viewer.focusReturnElement = imageView
            }
        } else if let image = commentLocalImages[note.id] ?? imageView?.image {
            presentImageViewer(startIndex: 0, localImages: [image], thumbnail: image, originFrame: originFrame) { viewer in
                viewer.focusReturnElement = imageView
            }
        }
    }

    /// polish-p2-17：乐观删除保留（Li 定版），但给撤销 toast——误触红桶
    /// 数秒内可恢复。删除立即发服务端；撤销时若删除已成功，按原文＋原图
    /// key 重建（新 id、时间更新）；删除还在途只记意图、成功后重建；
    /// 删除失败行已插回，撤销不重建防重复。
    @objc func commentDeleteTapped(_ sender: UIButton) {
        let noteId = sender.tag
        // opt-A14：乐观临时行不走删除（删除钮已藏，此处再守一道）。
        guard noteId >= 0, let idx = comments.firstIndex(where: { $0.id == noteId }) else { return }
        let removed = comments[idx]
        comments.remove(at: idx)
        renderComments()
        commentDeletesInFlight.insert(noteId)
        BearyToast.show(in: view,
                        message: NSLocalizedString("detail.comments.deleted", comment: ""),
                        actionTitle: NSLocalizedString("common.undo", comment: "")) { [weak self] in
            guard let self = self else { return }
            if self.commentDeletesInFlight.contains(noteId) {
                self.commentUndoRequested.insert(noteId)
            } else if !self.comments.contains(where: { $0.id == noteId }) {
                self.restoreDeletedComment(removed, at: idx)
            }
        }
        BearyAPI.shared.deleteDiaryNote(noteId: noteId) { [weak self] result in
            guard let self = self else { return }
            self.commentDeletesInFlight.remove(noteId)
            let undo = self.commentUndoRequested.remove(noteId) != nil
            switch result {
            case .success:
                if undo { self.restoreDeletedComment(removed, at: idx) }
            case .failure:
                if !self.comments.contains(where: { $0.id == noteId }) {
                    self.comments.insert(removed, at: min(idx, self.comments.count))
                    self.renderComments()
                }
                if !undo {
                    BearyToast.show(in: self.view, message: NSLocalizedString("common.operation_failed_retry", comment: ""))
                }
            }
        }
    }

    /// 撤销删除：按原文＋原图 key 重建评论，成功后插回原位；失败 toast，
    /// 原文还回输入条（与发送失败同口径，不覆盖正在写的新输入）。
    private func restoreDeletedComment(_ removed: BearyAPI.DiaryNote, at idx: Int) {
        guard let entryId = entry.id else { return }
        BearyAPI.shared.createDiaryNote(entryId: entryId, content: removed.content, imageKey: removed.imageKey) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success(let resp):
                if let note = resp.note {
                    self.comments.insert(note, at: min(idx, self.comments.count))
                    self.renderComments()
                }
            case .failure:
                if (self.commentInputTextView.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    self.commentInputTextView.text = removed.content
                    self.persistCommentDraft()
                    self.updateCommentSendButton()
                    self.updateCommentInputHeight()
                }
                BearyToast.show(in: self.view, message: NSLocalizedString("common.operation_failed_retry", comment: ""))
            }
        }
    }

    /// polish-p2-16：新评论落行后滚到底，最后一行露在回复条上方；
    /// 减动效时直落终值不动画。
    private func scrollCommentsToBottom() {
        view.layoutIfNeeded()
        let bottomOffset = max(0, scrollView.contentSize.height - scrollView.bounds.height + scrollView.adjustedContentInset.bottom)
        scrollView.setContentOffset(CGPoint(x: 0, y: bottomOffset), animated: BearyMotion.animated(true))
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

// MARK: - PHPickerViewControllerDelegate（评论发图：单张静态图，编辑器选图同款）

extension BearyDetailViewController: PHPickerViewControllerDelegate {
    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: BearyMotion.animated(true))
        guard let result = results.first else { return }
        let provider = result.itemProvider
        guard provider.canLoadObject(ofClass: UIImage.self) else {
            BearyToast.show(in: view, message: NSLocalizedString("detail.comments.image_read_failed", comment: ""))
            return
        }
        provider.loadObject(ofClass: UIImage.self) { [weak self] object, _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                guard let image = object as? UIImage else {
                    BearyToast.show(in: self.view, message: NSLocalizedString("detail.comments.image_read_failed", comment: ""))
                    return
                }
                self.commentPendingImage = image
                self.updateCommentImagePreview()
                self.updateCommentSendButton()
            }
        }
    }
}
