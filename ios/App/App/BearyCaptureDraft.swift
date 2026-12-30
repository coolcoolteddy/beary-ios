import Foundation
import UIKit

// ===== 分享／文字意图队列排空预填（2026-12-22 第一批 1/3）=====
// Li 2026-12-22 22:19 定：捕捉直达编辑器、分享也进 App，不画
// 新界面。分享扩展官方不支持打开宿主 App（NSExtensionContext
// .open 仅 Today／iMessage 扩展点），故分享件先入 App Group
// 队列，App 打开／回前台／解锁后排空建草稿并预填进编辑器，
// 用户确认保存；不走 responder chain 非官方跳转（iOS 18 起
// 已被系统封堵，且有 Guideline 2.5.1 审核风险）。草稿复用
// 现有系统与同步（BearyDraftStore.save 自带同步记账，
// iCloud／LAN 随既有草稿同步路走）。游客同样可用、不走
// Plus 门。暗格／上锁篇从不进捕捉队列、不进小组件预览。

enum BearyCaptureDraft {
    /// 排空完成广播（小组件快照／草稿数刷新听它）。
    static let didDrainNotification = Notification.Name("beary.capture.didDrain")

    private static var draining = false
    private static let drainLock = NSLock()

    static var accountId: Int {
        SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId
    }

    /// 排空队列：逐件建草稿，成功删件，失败留件下轮重试（不丢）。
    /// App 回前台／解锁／分享回来时调；并发调用合并为一轮。
    static func drain(prefill: ((BearyDraft, BearyHandoffDraftTarget, UInt64) -> Void)? = nil) {
        drainLock.lock()
        if draining {
            drainLock.unlock()
            return
        }
        draining = true
        drainLock.unlock()
        let target = prefill == nil ? nil : BearyCaptureQueue.pendingItems().first.flatMap {
            BearyHandoffDraftTarget.current(draftId: $0.id)
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let account = accountId
            var saved: BearyDraft?
            var landed = 0
            for item in BearyCaptureQueue.pendingItems() {
                let success = land(item, accountId: account) { draft in
                    if let target, target.accountId == account, target.draftId == draft.draftId,
                       target.isRevisionCurrent { saved = draft }
                }
                if success {
                    BearyCaptureQueue.remove(item)
                    landed += 1
                }
            }
            let version = BearyDraftStore.currentCommittedVersion()
            let verified = saved.flatMap { draft in
                target?.capturePrefill(saved: draft, rows: BearyDraftStore.completeExportDrafts(
                    forAccount: account, requireOwnedFile: true))
            }
            drainLock.lock()
            draining = false
            drainLock.unlock()
            DispatchQueue.main.async {
                if landed > 0 {
                    BearyWidgetSnapshotWriter.refresh()
                    BearyBroadcast.post(
                        name: didDrainNotification, object: nil)
                }
                guard let verified, let target, target.isCurrent,
                      version == BearyDraftStore.currentCommittedVersion() else { return }
                prefill?(verified, target, version)
            }
        }
    }

    // MARK: - 队列件落草稿

    private static func land(_ item: BearyCaptureItem, accountId: Int,
                             onSaved: (BearyDraft) -> Void) -> Bool {
        // 幂等：同件重排（上轮建草稿成功、删件前被杀）不重复建。
        if BearyDraftStore.loadAll(forAccount: accountId)
            .contains(where: { $0.draftId == item.id }) {
            return true
        }
        var text = item.text
        var images: [BearyDraftImageItem] = []
        switch item.kind {
        case .text:
            guard let body = text, !body.isEmpty else { return true }
        case .url:
            guard let urlString = item.urlString, !urlString.isEmpty else { return true }
            text = [text, urlString].compactMap { $0 }
                .filter { !$0.isEmpty }.joined(separator: "\n")
        case .image:
            guard let data = BearyCaptureQueue.imageData(for: item),
                  !data.isEmpty,
                  let items = ingestImages([data], accountId: accountId)
            else { return false }
            images = items
        }
        let draft = makeDraft(id: item.id, text: text, images: images,
                              voice: nil, createdAtMs: item.createdAtMs)
        guard BearyDraftStore.save(draft, forAccount: accountId) else { return false }
        onSaved(draft)
        return true
    }

    private static func makeDraft(id: String, text: String?,
                                  images: [BearyDraftImageItem],
                                  voice: BearyDraftVoiceItem?,
                                  createdAtMs: Int) -> BearyDraft {
        let tzName = TimeZone.current.identifier
        // 日记日期按捕捉时刻计：晚上打开草稿补完，日期仍是
        // 捕捉那天，不漂到补完那天。
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: tzName)
        formatter.dateFormat = "yyyy-MM-dd"
        let diaryDate = formatter.string(
            from: Date(timeIntervalSince1970: TimeInterval(createdAtMs) / 1000))
        return BearyDraft(
            draftId: id,
            content: text ?? "",
            title: nil,
            images: images,
            video: nil,
            voice: voice,
            attachments: nil,
            clientReq: id,
            updatedAt: TimeInterval(createdAtMs) / 1000,
            weather: nil,
            visibilitySegmentIndex: 0,
            tags: nil,
            recipientId: nil,
            recipientName: nil,
            recipientAvatar: nil,
            quoteId: nil,
            quoteAuthorName: nil,
            quoteAuthorAvatar: nil,
            quoteCreatedAt: nil,
            quoteContent: nil,
            quoteImages: [],
            quoteIsPublic: nil,
            quoteDeleted: false,
            tzName: tzName,
            diaryDate: diaryDate)
    }

    /// 照片进草稿图库：剥 GPS 后原图＋缩略图落盘（同编辑器
    /// 选图口径，不压缩原图、不降画质）；任一失败整组失败，
    /// 调用方保留队列件重试，不建缺图草稿。
    private static func ingestImages(
        _ dataList: [Data], accountId: Int) -> [BearyDraftImageItem]? {
        var items: [BearyDraftImageItem] = []
        for data in dataList {
            guard let stripped = BearyImagePrep.strippedGPSData(data),
                  BearyImagePrep.mimeType(of: stripped) != nil,
                  let image = UIImage(data: stripped),
                  let thumb = BearyImagePrep.thumbData(image),
                  let localFile = BearyDraftImageStore.save(
                    fullData: stripped, thumbData: thumb,
                    forAccount: accountId)
            else { return nil }
            items.append(BearyDraftImageItem(
                localFile: localFile, serverKey: nil, state: .pending))
        }
        return items
    }
}
