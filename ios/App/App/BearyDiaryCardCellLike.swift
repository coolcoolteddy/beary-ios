import UIKit

// O-2 拆分：公开行（自 BearyDiaryCardCell.swift 纯搬移，零行为变化）

extension BearyDiaryCardCell {

    // MARK: - 公开行（两模式各保语义）

    /// 拒绝动效（首页模式；网页 .deny shakeX .4s 同口径）：左右小幅抖动，reduced-motion 时跳过。
    /// 摇头 + warning 震动（playDenyShake 内含），控制器回滚本地态后调用，toast 由控制器发。
    func playPublishDenyShake() {
        playDenyShake(on: moreButton)
    }

    func playDenyShake(on button: UIButton) {
        // 拒绝震动不拿减动效门控：减动效只跳过视觉抖动，震动照常给。
        BearyIconMotion.playDenyShake(on: button, key: "bearyDenyShake")
    }

    /// 卡片 ⋯ 显隐（与详情 isAuthor 同口径）：本人／本机篇显，其余藏；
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
        // ⋯ 常驻条件：isMine、本地桶（authorId -1）或 authorId 与当前
        // 账号相同；真他人公开篇残留不再凭 isPublic 放行（菜单全是本人
        // 操作），无菜单项时钮与垫片同藏，标题行恢复满宽。
        let show = entry.isMine == true
            || entry.authorId == SessionManager.localAccountId
            || (entry.authorId != nil && entry.authorId == SessionManager.shared.currentUser?.id)
        moreButton.isHidden = !show
        titleMoreSpacer.isHidden = !show
        headerStackTrailingConstraint?.constant = -16
    }

    @objc func moreTapped() {
        guard let entry = currentEntry else { return }
        onMoreRequested?(entry, moreButton)
    }

    /// 互动就地同步（首页模式，卡顿批）：只改回应行控件，不重建图片/
    /// 正文/引用、不重算行高。控制器同步（跨页回传）共用：
    /// 回应先按已显示顺序合并回包（见 BearyEmoteOrder），再判等；
    /// 不可见行不调用（模型已由控制器改好，滑回显示时 configure 自然取新值）。
    func syncInteraction(entryId: String, emotes: [EmoteCount]?) {
        guard cellEntryId == entryId else { return }
        guard !isLockFoamActive else { return }
        if let server = emotes {
            let merged = BearyEmoteOrder.merged(previous: currentEntry?.emotes, server: server)
            if BearyEmoteOrder.signature(merged) != BearyEmoteOrder.signature(currentEntry?.emotes) {
                currentEntry?.emotes = merged
                renderEmotes()
            }
        }
    }

    /// 互动就地同步（个人主页模式，卡顿批）：只改回应行与按钮启用态，
    /// 不重建图片/引用/正文、不重算行高。回应只在显示签名变化时
    /// 重绘 chip 行（签名相等即跳过，避免无谓重启播放器）。
    /// 调用方保证先改模型再调本方法；行不可见时控制器不调（模型已改，
    /// 滑回显示时 configure 自然取新值）。
    func syncInteraction(entry: Entry, interactionDisabled: Bool, animatedEmoteLayout: Bool = false) {
        guard cellEntryId == entry.id else { return }
        if BearyDiaryLock.isLockedUnrevealed(entry: entry) || isLockFoamActive {
            configure(entry: entry, isExpanded: isExpanded, interactionDisabled: interactionDisabled)
            return
        }
        currentEntry = entry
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



}
