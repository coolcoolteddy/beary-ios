import UIKit

// O-2 拆分：点赞／收藏／公开行（自 BearyDiaryCardCell.swift 纯搬移，零行为变化）

extension BearyDiaryCardCell {

    // MARK: - 点赞 / 收藏 / 公开行（两模式各保语义）

    /// D1（审计五轮第 6 项，规范 §6）：点赞数变化时 0.18s opacity 交叉淡变
    /// （BearyMotion.localStateDuration，站内 contentLabel 同款 transitionCrossDissolve）；
    /// 数字未变、减动效开、或按钮未进窗口时直设终值；宽度与数字同 0.18s 走——
    /// 约束先改终值，再在同 dur 的 animate 里 layoutIfNeeded，栈内邻钮
    /// （收藏/分享）平滑滑到终位，不再瞬间横移；0 仍走现行分支
    /// （setTitle(nil)＋宽只剩图标宽），语义不动。
    func setLikeTitle(_ title: String?, width: CGFloat) {
        let oldWidth = likeButtonWidthConstraint?.constant ?? width
        likeButtonWidthConstraint?.constant = width
        guard likeButton.title(for: .normal) != title,
              !UIAccessibility.isReduceMotionEnabled,
              likeButton.window != nil else {
            likeButton.setTitle(title, for: .normal)
            return
        }
        UIView.transition(with: likeButton, duration: BearyMotion.localStateDuration, options: .transitionCrossDissolve, animations: {
            self.likeButton.setTitle(title, for: .normal)
        })
        // 宽度变化与数字淡变同 0.18s：约束已是终值，layoutIfNeeded 把栈内
        // 邻钮平滑推到终位；宽未变（同位数）时不另启动画。
        if oldWidth != width, let stackView = likeButton.superview {
            UIView.animate(withDuration: BearyMotion.localStateDuration, animations: {
                stackView.layoutIfNeeded()
            })
        }
    }


    func updateLikeButton() {
        let liked = currentEntry?.likedByMe ?? false
        let heartImage = BearyFeedIconCache.image(named: liked ? "icon_heart_fill" : "icon_heart", pointSize: 24) ?? BearyFeedIconCache.image(named: "icon_heart", pointSize: 24)
        likeButton.setImage(heartImage, for: .normal)
        // 2026-12-06 本地优先收窄：点赞计数全删，只留爱心开关——
        // 数字位整个去掉，按钮宽恒为图标宽，不留数字位。
        let imageWidth = heartImage?.size.width ?? 22
        setLikeTitle(nil, width: imageWidth)
        // 2026-10-29 100 包反馈第 6 项：卡片脚三钮未点亮统一为同一灰
        // （此前爱心未赞为墨色 ink、收藏/分享为灰，三钮色不一致；旧 fixall-cell
        // 8-9 的“未赞爱心墨色”网页口径就此作废）。
        // 点亮态爱心为点赞亮红（BearyColors.likeRed = #ff3b30）。
        likeButton.tintColor = liked ? BearyColors.likeRed : BearyColors.gray
        likeButton.setTitleColor(liked ? BearyColors.destructiveText : BearyColors.gray, for: .normal)
        likeButton.imageView?.transform = .identity
        refreshActionAccessibility()
    }

    /// 点赞钮渲染（个人主页模式；configure 与就地同步共用；同步侧先调它
    /// 再播爆点，爆点不被 transform 复位打断）。
    /// 2026-10-29 100 包反馈第 6 项：未赞态两模式统一——爱心与计数同灰
    /// （旧 fixall-cell 8-9 的未赞爱心墨色口径作废）。
    /// 2026-12-06 本地优先收窄：点赞计数全删，只留爱心开关，count 参数
    /// 只留签名兼容（调用方照常传，内部不再使用）。
    func applyLikeButtonState(liked: Bool, count: Int) {
        _ = count
        let likedImageName = liked ? "icon_heart_fill" : "icon_heart"
        let likedImage = BearyFeedIconCache.image(named: likedImageName, pointSize: 24)
        likeButton.setImage(likedImage, for: .normal)
        let imageWidth = likedImage?.size.width ?? 22
        setLikeTitle(nil, width: imageWidth)
        likeButton.tintColor = liked ? BearyColors.likeRed : BearyColors.gray
        likeButton.setTitleColor(liked ? BearyColors.destructiveText : BearyColors.gray, for: .normal)
        likeButton.imageView?.transform = .identity
        refreshActionAccessibility()
    }


    /// 取消点赞 pre-unlike（首页模式；网页 .pre-unlike 同款：心形缩 .8 + 填充先清），
    /// 失败由完成回调调 updateLikeButton 恢复。未赞色与第 6 项统一为灰。
    func applyPreUnlike() {
        let outlineImage = BearyFeedIconCache.image(named: "icon_heart", pointSize: 24) ?? BearyFeedIconCache.image(named: "icon_heart", pointSize: 24)
        likeButton.setImage(outlineImage, for: .normal)
        likeButton.tintColor = BearyColors.gray
        likeButton.setTitleColor(BearyColors.gray, for: .normal)
        BearyIconMotion.animateIconScale(on: likeButton, to: 0.8)
    }

    /// 取消赞预态（个人主页模式；首页 applyPreUnlike 同款，未赞色与第 6 项统一为灰）：
    /// 先换空心图 + 灰色 + 缩 .8，失败由控制器 reload 复原。
    func applyCellPreUnlike() {
        likeButton.setImage(BearyFeedIconCache.image(named: "icon_heart", pointSize: 24), for: .normal)
        likeButton.tintColor = BearyColors.gray
        likeButton.setTitleColor(BearyColors.gray, for: .normal)
        BearyIconMotion.animateIconScale(on: likeButton, to: 0.8)
    }


    /// 作者本人判定（现行口径复用，不新造：isMine 为 true，或 authorId == 当前登录用户 id；
    /// 详情 BearyDetailViewController.init 与本文件引用卡 viewerIsAuthor 同款 OR 口径）。
    func isEntryAuthor(_ entry: Entry) -> Bool {
        if entry.isMine == true { return true }
        if let aid = entry.authorId, let uid = SessionManager.shared.currentUser?.id { return aid == uid }
        return false
    }

    /// 2026-10-31 私密自互动口径：点赞门控为“有效公开 或 作者本人”（详情同口径），
    /// 自己的私密日记上也可点（服务端已放行作者本人点自己私密篇）；
    /// 分享不动，仍仅有效公开才有。
    /// F7/F8（首页模式）：首页与详情互动门控统一为上述口径。
    func updateActionInteractivity() {
        // 审计 P0-4：公开态门控（私密篇不放行点赞/分享；作者本人例外只放行点赞）。
        // 2026-10-29 及时性口径：在途请求不再禁用按钮——快连点每次都必须立即
        // 落地，防重入只靠代次守卫，不靠按钮禁用。2026-12-06 点赞是给自己的个人标记：
        // 自己的私密日记上点赞／收藏与公开篇同款可用（服务端已放行作者本人点自己
        // 私密篇），作者私密不再是例外。
        let publicOK = currentEntry.map({ $0.isPublic == true }) ?? false
        let interactOK = publicOK || (currentEntry.map(isEntryAuthor) ?? false)
        likeButton.isEnabled = interactOK
        likeButton.alpha = interactOK ? 1.0 : 0.4
    }

    /// 拒绝动效（首页模式；网页 .deny shakeX .4s 同口径）：左右小幅抖动，reduced-motion 时跳过。
    /// 摇头 + warning 震动（playDenyShake 内含），控制器回滚本地态后调用，toast 由控制器发。
    func playPublishDenyShake() {
        playDenyShake(on: moreButton)
    }

    /// 审计 P2-23：个人页控制器侧门控拒绝动效（与详情页同口径：摇头＋warning 震动）。
    func playLikeDenyShake() {
        playDenyShake(on: likeButton)
    }


    func playDenyShake(on button: UIButton) {
        // 拒绝震动不拿减动效门控：减动效只跳过视觉抖动，震动照常给。
        BearyIconMotion.playDenyShake(on: button, key: "bearyDenyShake")
    }

    /// 2026-10-31 卡片 ⋯ 显隐（时间线风格）：本人卡或他人公开卡显，其余藏；
    /// 头行右缩进恒 −16，⋯ 留位走标题行末 titleMoreSpacer。
    func refreshPublishRow() {
        refreshMoreRow()
    }
    /// 卡片底线：只在“更多日记”行衔接时塌掉（suppressBottomSeparator），
    /// 其余一律显。
    func refreshSeparator() {
        separatorView.isHidden = suppressBottomSeparator
        separatorHeightConstraint?.constant = suppressBottomSeparator ? 0 : 0.5
        setNeedsLayout()
    }

    func refreshMoreRow() {
        guard let entry = currentEntry else {
            moreButton.isHidden = true
            titleMoreSpacer.isHidden = true
            return
        }
        // ⋯ 常驻条件：本人卡（编辑／删除）或他人公开卡（举报）；
        // 他人私密卡无菜单项，钮与垫片同藏，标题行恢复满宽。
        let show = entry.isMine == true || entry.isPublic == true
        moreButton.isHidden = !show
        titleMoreSpacer.isHidden = !show
        headerStackTrailingConstraint?.constant = -16
    }

    @objc func moreTapped() {
        guard let entry = currentEntry else { return }
        onMoreRequested?(entry, moreButton)
    }

    /// 互动就地同步（首页模式，卡顿批）：只改点赞/收藏/回应三处控件，不重建图片/
    /// 正文/引用、不重算行高。控制器同步（跨页回传）与自家回包共用：
    /// 与当前显示相等时跳过——自家回包不再打断正在播的点赞爆点与 chip-in；
    /// 回应先按已显示顺序合并回包（见 BearyEmoteOrder），再判等；
    /// 不可见行不调用（模型已由控制器改好，滑回显示时 configure 自然取新值）。
    func syncInteraction(entryId: String, likeCount: Int?, likedByMe: Bool?, emotes: [EmoteCount]?) {
        guard cellEntryId == entryId else { return }
        var likeChanged = false
        if let v = likeCount, v != (currentEntry?.likeCount ?? 0) {
            currentEntry?.likeCount = v
            likeChanged = true
        }
        if let v = likedByMe, v != (currentEntry?.likedByMe ?? false) {
            currentEntry?.likedByMe = v
            likeChanged = true
        }
        if likeChanged { updateLikeButton() }
        // 控制器经服务端全副本同步的值即确认态：快连点下失败回滚滚到这里，
        // 不滚到控制器旧模型或本次点按前的中间态。
        if let v = likedByMe {
            likeState.adopt(BearyLikeState(liked: v, count: currentEntry?.likeCount ?? 0))
        }
        if let server = emotes {
            let merged = BearyEmoteOrder.merged(previous: currentEntry?.emotes, server: server)
            if BearyEmoteOrder.signature(merged) != BearyEmoteOrder.signature(currentEntry?.emotes) {
                currentEntry?.emotes = merged
                renderEmotes()
            }
        }
    }

    /// 互动就地同步（个人主页模式，卡顿批）：只改点赞/收藏/回应三处与按钮启用态，
    /// 不重建图片/引用/正文、不重算行高。点赞/收藏恒按 entry 重绘
    /// （失败复原靠它把按下预览刷回原态）；回应只在显示签名变化时
    /// 重绘 chip 行（签名相等即跳过，避免无谓重启播放器）。
    /// 调用方保证先改模型再调本方法；行不可见时控制器不调（模型已改，
    /// 滑回显示时 configure 自然取新值）。
    func syncInteraction(entry: Entry, interactionDisabled: Bool, animatedEmoteLayout: Bool = false) {
        guard cellEntryId == entry.id else { return }
        currentEntry = entry
        cellLikedByMe = entry.likedByMe ?? false
        cellLikeCount = entry.likeCount ?? 0
        applyLikeButtonState(liked: cellLikedByMe, count: cellLikeCount)
        // 2026-12-06 点赞是给自己的个人标记：自己的私密日记上点赞
        // 与公开篇同款可用，不再禁用＋置灰；原地翻公开／私密也走这里，
        // 门控须与 configure 同口径。
        likeButton.isEnabled = !interactionDisabled
        likeButton.alpha = 1.0
        refreshMoreRow()
        // 批 E 补漏：就地同步此前不刷位置行——可见行经本方法同步新模型
        // （如详情编辑回传带定位的 entry）后，位置行仍停在旧 configure 态，
        // 直到整行重配才变；此处与 configure 同款刷新，nil 即隐藏不留空行。
        refreshLocationRow(entry: entry)
        profileDisabled = interactionDisabled
        let candidate = BearyEmoteOrder.signature((entry.emotes ?? []).sorted { ($0.count ?? 0) > ($1.count ?? 0) }.filter { ($0.emote ?? "").isEmpty == false })
        if candidate != cellEmoteSignature {
            renderEmotes(animatedLayout: animatedEmoteLayout)
        } else {
            // A1：签名未变时就地同步也须走同一公开门控，否则会把
            // updateEmoteInteractivity 置灰/禁用的 chip 重新放行。
            updateEmoteInteractivity()
        }
    }


    /// 点赞爆点（Li 2026-10-27 新规格）：与填色同起，点按确认时播；
    /// 取消点赞不调用（取消时由调用方清在飞微粒）。
    func playLikeBurst() {
        BearyIconMotion.playLikeBurst(on: likeButton)
        BearyBurstParticles.burstLike(from: likeButton)
    }

    /// 清掉在飞的炸开微粒（取消点赞时，屏幕只反映最新点按态）。
    func clearLikeBurst() {
        BearyIconMotion.clearLikeBurst(on: likeButton)
        BearyBurstParticles.clear(from: likeButton)
    }
}
