import UIKit
import Vision
import UserNotifications
import PhotosUI
import UniformTypeIdentifiers

// 人物页：手动档案与可撤回的本地 @ 提及档案，照片认人为内置功能、
// 只扫日记内照片、本机 Vision 聚组，暗格/上锁永不参与，特征只存本机。
// 入口回顾页照片下无卡片模块；编辑器输入 @ 弹人物选择，插入 @名字，
// 档案提及时间线按正文 @名字 派生关联。

extension Notification.Name {
    static let bearyPeopleExposureDidChange = Notification.Name("bearyPeopleExposureDidChange")
    static let bearyPeopleGroupsDidChange = Notification.Name("bearyPeopleGroupsDidChange")
    static let bearyPeopleNamesDidChange = Notification.Name("bearyPeopleNamesDidChange")
}

enum BearyPeopleStore {
    static let verifiedExposurePublicationKey = "beary.people.verifiedExposurePublication"
    private static let peopleKey = "beary.people.v1"
    private static let dismissedKey = "beary.people.dismissed.v1"
    private static let queue = DispatchQueue(label: "beary.people.store")
    private static let peopleNameLock = NSLock()
    private static var peopleNameRevision = 0

    static var currentPeopleNameRevision: Int {
        peopleNameLock.withLock { peopleNameRevision }
    }

    static func peopleForNamedMemory(expectedRevision: Int, scope: ExposureScope) -> [BearyPerson]? {
        guard currentPeopleNameRevision == expectedRevision, scope.isCurrentInProcess() else { return nil }
        let directory = BearyPeopleDirectory.read(scope.accountId) { snapshot in
            try JSONDecoder().decode([BearyPerson].self, from: snapshot)
        }
        guard currentPeopleNameRevision == expectedRevision, scope.isCurrentInProcess() else { return nil }
        return directory?.visible
    }

    private static func notifyPeopleNamesChanged() {
        DispatchQueue.main.async {
            BearyBroadcast.post(name: .bearyPeopleNamesDidChange)
            BearyBroadcast.post(name: .bearyPeopleExposureDidChange)
        }
    }
    /// 人脸组代次：关认人开关／全删时递增。在途扫描开扫时拍下
    /// 代次、写回时比对，过期写整笔丢弃——清除后在途扫描的
    /// saveGroups 不许把已清的组写回来（与检查点 clearEpoch
    /// 同口径）。代次读写经锁，扫描在后台队列、开关在主线程。
    private static let generationLock = NSLock()
    private static var groupsGeneration = 0
    private static var groupsRevision = 0

    static var currentGroupsRevision: Int {
        generationLock.withLock { groupsRevision }
    }

    static var currentGroupsGeneration: Int {
        generationLock.withLock { groupsGeneration }
    }

    // Visibility proof is independently invalidated by primary archive
    // changes. Stored face groups never confer permission to display a photo.
    private static var exposureGeneration = 0
    private static let exposureQueue = DispatchQueue(label: "beary.people.exposure", qos: .utility)
    private static var cachedExposure: Exposure?
    private static var pendingExposure: ExposureScope?

    struct ExposureScope: Equatable {
        let accountId: Int
        let authEpoch: Int
        let sessionGeneration: Int
        let ownerGeneration: UInt64
        let archiveRevision: Int
        let trashSequence: Int
        let tombstoneRevision: Int
        let publicationGeneration: Int
        let generation: Int

        /// Covers primary/trash publications, including failed marker writes.
        /// The UI may use this only after a worker verifies the full archive proof.
        func isCurrentInProcess() -> Bool {
            !BearyLocalClearDurableState.hasUnresolved
                && (SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId) == accountId
                && SessionManager.shared.currentAuthEpoch == authEpoch
                && SessionManager.shared.currentSessionGeneration == sessionGeneration
                && BearyPeoplePublicationFence.shared.rowOwnerGeneration == ownerGeneration
                && BearyTrashSyncStore.currentWriteSequence() == trashSequence
                && BearyTombstoneStore.currentPeopleExposureRevision() == tombstoneRevision
                && BearyPeoplePublicationFence.shared.current() == publicationGeneration
                && BearyPeopleStore.generationLock.withLock { BearyPeopleStore.exposureGeneration == generation }
        }

        func isCurrent() -> Bool {
            isCurrentInProcess()
                && BearyEntrySyncStore.archiveRevision(accountId: accountId) == archiveRevision
                && isCurrentInProcess()
        }
    }

    struct Exposure {
        let scope: ExposureScope
        let entries: [Entry]
        let allowed: Set<BearyFacePhotoRef>
        let sourceVerified: Bool
        let index: BearyMentionIndex
        let ownedPhotos: Set<BearyFacePhotoRef>

        func allows(_ ref: BearyFacePhotoRef) -> Bool {
            scope.isCurrent() && allowed.contains(ref)
        }
    }

    private static let exposureObservers: [NSObjectProtocol] = ([
        .bearyLocalEntriesDidChange, .bearyLocalDataDidClear, .bearyUserDidChange, BearyAPI.authEpochDidChange, // local-first: allow Observe identity changes only.
        .bearyPeoplePrivacySourcesDidChange, BearyLocalClearDurableState.didBeginNotification,
        UIApplication.willEnterForegroundNotification,
    ] as [Notification.Name]).map { name in
        NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
            invalidateExposure()
            if name == .bearyUserDidChange || name == BearyAPI.authEpochDidChange { // local-first: allow Retire outdated notifications locally.
                reconcileBirthdayPrivacy()
            }
        }
    }

    /// Main-thread cache access; stale or unproved archive is an empty
    /// projection until the background primary read has been revalidated.
    private static var hasBoundLocalOwner: Bool {
        let session = SessionManager.shared
        guard let id = session.currentUser?.id else { return session.isConfirmedLocalGuest }
        return id > 0 && (session.currentSessionToken() == nil || session.handoffLocalOwner() == id)
    }

    static func currentExposure() -> Exposure? {
        _ = exposureObservers
        guard hasBoundLocalOwner, let cachedExposure, cachedExposure.scope.isCurrent(),
              SessionManager.shared.currentUser != nil || SessionManager.shared.isConfirmedLocalGuest else { return nil }
        return cachedExposure
    }

    /// Read the immutable cached exposure on main without another archive
    /// marker read. A named-memory worker must verify the full proof twice;
    /// only its final in-process fence may be checked again on publication.
    static func currentNamedMemoryExposure() -> Exposure? {
        _ = exposureObservers
        guard hasBoundLocalOwner, let cachedExposure, cachedExposure.sourceVerified,
              cachedExposure.scope.isCurrentInProcess() else { return nil }
        return cachedExposure
    }

    static func requestExposure() {
        _ = exposureObservers
        guard !BearyLocalClearDurableState.hasUnresolved, currentExposure() == nil,
              let publicationGeneration = BearyPeoplePublicationFence.shared.current() else { return }
        guard hasBoundLocalOwner else { return }
        let accountId = SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId
        let scope = ExposureScope(accountId: accountId, authEpoch: SessionManager.shared.currentAuthEpoch,
            sessionGeneration: SessionManager.shared.currentSessionGeneration,
            ownerGeneration: BearyPeoplePublicationFence.shared.rowOwnerGeneration,
            archiveRevision: BearyEntrySyncStore.archiveRevision(accountId: accountId),
            trashSequence: BearyTrashSyncStore.currentWriteSequence(),
            tombstoneRevision: BearyTombstoneStore.currentPeopleExposureRevision(),
            publicationGeneration: publicationGeneration,
            generation: generationLock.withLock { exposureGeneration })
        guard pendingExposure != scope else { return }
        pendingExposure = scope
        exposureQueue.async {
            let entries: [Entry]
            let sourceVerified: Bool
            if let raw = BearyEntrySyncStore.strictPeopleProjectionEntries(accountId: accountId, expectedPublication: scope.publicationGeneration),
               let trash = BearyTrashSyncStore.strictPeopleTrashIds(accountId: accountId,
                    expectedSequence: scope.trashSequence, expectedPublication: scope.publicationGeneration),
               let tombstones = BearyTombstoneStore.strictPeopleBlockedIds(accountId: accountId) {
                entries = BearyPeopleExposurePolicy.visibleEntries(raw, blockedIds: trash.union(tombstones))
                    .filter { $0.authorId == accountId && $0.isMine != false }
                sourceVerified = true
            } else {
                entries = []
                sourceVerified = false
            }
            let projection = Exposure(scope: scope, entries: entries,
                allowed: BearyPeopleExposurePolicy.allowedRefs(entries: entries), sourceVerified: sourceVerified,
                index: BearyMentionIndex(entries: entries, owner: accountId),
                ownedPhotos: BearyPeopleExposurePolicy.allowedRefs(entries: entries.filter {
                    $0.authorId == accountId && $0.isMine != false
                }))
            DispatchQueue.main.async {
                guard pendingExposure == scope else { return }
                pendingExposure = nil
                guard hasBoundLocalOwner, scope.isCurrent(),
                      SessionManager.shared.currentUser != nil || SessionManager.shared.isConfirmedLocalGuest
                else { requestExposure(); return }
                cachedExposure = projection
                let info: [AnyHashable: Any]? = projection.sourceVerified
                    ? [verifiedExposurePublicationKey: true] : nil
                BearyBroadcast.post(name: .bearyPeopleExposureDidChange, userInfo: info)
            }
        }
    }

    private static func invalidateExposure() {
        generationLock.withLock { exposureGeneration += 1 }
        cachedExposure = nil
        pendingExposure = nil
        // Already on main. Retire visible portraits before the next frame.
        BearyBroadcast.post(name: .bearyPeopleExposureDidChange)
    }

    static func visibleGroups(in exposure: Exposure?) -> [BearyFaceGroup] {
        detailGroupProjection(in: exposure)?.portraits.visible ?? []
    }

    struct DetailGroupProjection {
        let portraits: BearyPortraitGroups
        let groups: [BearyFaceGroup]
        let mergeableCount: Int
        let generation: Int
        let revision: Int

        var canMerge: Bool {
            mergeableCount > 1 && BearyPeopleStore.photoRecognitionOn
                && BearyPeopleStore.currentGroupsGeneration == generation
                && BearyPeopleStore.currentGroupsRevision == revision
        }
    }

    /// The list, detail, Review and editor all read one strict snapshot.
    /// Only the photo deck and merge actions may narrow it to a person.
    static func detailGroupProjection(in exposure: Exposure?, personId: String? = nil) -> DetailGroupProjection? {
        let generation = currentGroupsGeneration
        let revision = currentGroupsRevision
        guard photoRecognitionOn, let exposure, exposure.sourceVerified, exposure.scope.isCurrent(),
              let raw = strictGroups() else { return nil }
        let portraits = BearyPortraitGroups(raw: raw, owner: exposure.scope.accountId,
                                            allowed: exposure.ownedPhotos)
        let groups: [BearyFaceGroup]
        let mergeableCount: Int
        if let personId {
            groups = portraits.detail(for: personId)
            mergeableCount = BearyPeopleExposurePolicy.mergeableGroups(raw, personId: personId,
                                                                       allowed: exposure.allowed).count
        } else {
            groups = portraits.visible
            mergeableCount = 0
        }
        guard exposure.scope.isCurrent(), generation == currentGroupsGeneration,
              revision == currentGroupsRevision, photoRecognitionOn else { return nil }
        return DetailGroupProjection(portraits: portraits, groups: groups, mergeableCount: mergeableCount,
                                     generation: generation, revision: revision)
    }

    /// Li 定版：照片认人为内置功能。历史偏好键保留原值但不再
    /// 参与判定；不写默认值，也不因升级清空已有合法组。
    static var photoRecognitionOn: Bool { true }

    struct Edit {
        let scope: ExposureScope
        let identity: BearyDiaryLock.MutationIdentity
        let before: BearyPeopleDirectory
        let revision: Int

        init?(_ proof: Exposure?) {
            self.init(reading: proof)
            guard active, revision == currentPeopleNameRevision else { return nil }
        }

        private init?(reading proof: Exposure?) {
            guard let proof, proof.sourceVerified, let owner = BearyDiaryLock.MutationIdentity(),
                  owner.accountId == proof.scope.accountId else { return nil }
            scope = proof.scope
            identity = owner
            revision = currentPeopleNameRevision
            guard let record = BearyPeopleDirectory.read(owner.accountId) else { return nil }
            before = record
        }

        /// Only for preparing detached chips on this turn. The caller must
        /// check active and the name revision immediately before installation.
        @MainActor
        static func mentionCandidates() -> (proof: Exposure, edit: Edit, people: [BearyPerson])? {
            guard let proof = currentExposure(), let edit = Edit(reading: proof),
                  edit.identity.active, proof.scope.isCurrentInProcess(),
                  edit.revision == currentPeopleNameRevision else { return nil }
            return (proof, edit, displayedPeople(in: proof, directory: edit.before))
        }

        var active: Bool {
            identity.active && scope.isCurrent() && currentExposure()?.scope == scope
        }
    }

    static func people() -> [BearyPerson] {
        guard let proof = currentExposure(), proof.sourceVerified else { return [] }
        return peopleForNamedMemory(expectedRevision: currentPeopleNameRevision, scope: proof.scope) ?? []
    }

    static func displayedPeople(in proof: Exposure?) -> [BearyPerson] {
        guard let proof, proof.sourceVerified, proof.scope.isCurrentInProcess(), currentExposure()?.scope == proof.scope,
              let record = BearyPeopleDirectory.read(proof.scope.accountId),
              proof.scope.isCurrentInProcess() else { return [] }
        return displayedPeople(in: proof, directory: record)
    }

    private static func displayedPeople(in proof: Exposure, directory record: BearyPeopleDirectory) -> [BearyPerson] {
        let manual = record.visible
        let extra = proof.index.candidates(manualNames: Set(manual.map(\.name)), dismissed: record.dismissed)
        return manual + extra.map {
            BearyPerson(id: $0.id, name: $0.name, reminderOn: false, createdAt: $0.entries.first?.createdAt ?? 0)
        }.sorted { $0.id < $1.id }
    }

    struct Receipt {
        let edit: Edit
        let after: BearyPeopleDirectory
        let revision: Int
    }

    private static func savePeople(_ next: BearyPeopleDirectory, edit: Edit, undo: Receipt? = nil) -> Receipt? {
        let expected = undo?.after ?? edit.before
        let revision = undo?.revision ?? edit.revision
        guard Thread.isMainThread, edit.active, next.owner == edit.scope.accountId else { return nil }
        let result = BearyLocalClearDurableState.withLocalMutation(edit.identity.clear) { () -> Bool in
            guard edit.active else { return false }
            return peopleNameLock.withLock {
                guard peopleNameRevision == revision,
                      next.install(replacing: expected, admitted: { edit.identity.active }, write: {
                          UserDefaults.standard.set($0, forKey: $1)
                      }) else { return false }
                peopleNameRevision &+= 1
                return true
            }
        }
        guard result == true else { return nil }
        notifyPeopleNamesChanged()
        return Receipt(edit: edit, after: next, revision: revision &+ 1)
    }

    @discardableResult
    static func addPerson(name: String, edit: Edit, retaining evidence: BearyPerson? = nil) -> BearyPerson? {
        guard edit.active, edit.revision == currentPeopleNameRevision else { return nil }
        var next = edit.before
        if let evidence, !displayedPeople(in: currentExposure()).contains(evidence) { return nil }
        guard let person = next.add(name, now: Int(Date().timeIntervalSince1970 * 1000), retaining: evidence) else { return nil }
        guard next != edit.before else { return person }
        return savePeople(next, edit: edit) == nil ? nil : person
    }

    static func rollbackUnusedNewPerson(_ person: BearyPerson, generation: Int, edit: Edit) {
        guard edit.active, generation == currentGroupsGeneration,
              queue.sync(execute: { strictGroups()?.contains(where: { $0.personId == person.id }) == false }),
              !edit.before.people.contains(person) else { return }
        var expected = edit.before
        expected.people.append(person)
        let receipt = Receipt(edit: edit, after: expected, revision: edit.revision &+ 1)
        _ = savePeople(edit.before, edit: edit, undo: receipt)
    }

    static func updatePerson(_ person: BearyPerson, replacing old: BearyPerson, edit: Edit) -> Bool {
        var next = edit.before
        guard person.id == old.id, person.name == old.name, next.visible.contains(old),
              let idx = next.people.firstIndex(of: old) else { return false }
        next.people[idx] = person
        guard savePeople(next, edit: edit) != nil else { return false }
        scheduleBirthdayReminder(person, edit: edit)
        return true
    }

    static func hide(_ person: BearyPerson, edit: Edit) -> Receipt? {
        var next = edit.before
        guard edit.active, displayedPeople(in: currentExposure()).contains(person),
              next.hide(person), let receipt = savePeople(next, edit: edit) else { return nil }
        cancelBirthdays([person.id])
        return receipt
    }

    static func undoHide(_ person: BearyPerson, receipt: Receipt) -> Bool {
        let edit = receipt.edit
        guard savePeople(edit.before, edit: edit, undo: receipt) != nil else { return false }
        if !person.isDerived { scheduleBirthdayReminder(person, edit: edit) }
        return true
    }

    // 人脸组与特征只存本机 Application Support，不同步。
    private static var groupsURL: URL? {
        guard let dir = BearyPaths.appSupport else { return nil }
        return dir.appendingPathComponent("beary-people-face-groups.json")
    }

    private static func strictGroups() -> [BearyFaceGroup]? {
        guard let url = groupsURL else { return nil }
        do {
            let data = try Data(contentsOf: url)
            return try JSONDecoder().decode([BearyFaceGroup].self, from: data)
        } catch let error as NSError
            where error.domain == NSCocoaErrorDomain
            && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) {
            return []
        } catch {
            return nil
        }
    }

    static func groups() -> [BearyFaceGroup] { strictGroups() ?? [] }

    /// Commit the exact read revision, not an asynchronously stale whole
    /// group list. Never overwrite a damaged raw group file. Report success
    /// and refresh only on verified publication, retaining old data on failure.
    static func saveGroups(_ list: [BearyFaceGroup], expectedRevision: Int,
                           generation: Int? = nil, exposure: ExposureScope? = nil,
                           notifyChange: Bool = true,
                           scanLease: BearyFaceScanner.PublicationLease? = nil,
                           completion: @escaping (Bool) -> Void = { _ in }) {
        let expected = generation ?? currentGroupsGeneration
        queue.async {
            let authorizedStorage = {
                expected == currentGroupsGeneration && expectedRevision == currentGroupsRevision
                    && (exposure?.isCurrent() ?? true)
            }
            let authorized = { (scanLease?.isCurrent ?? true) && authorizedStorage() }
            var committed = false
            var attemptedPublication = false
            if authorized(), let url = groupsURL, let data = try? JSONEncoder().encode(list) {
                let readable: Bool
                do {
                    let previous = try Data(contentsOf: url)
                    readable = (try? JSONDecoder().decode([BearyFaceGroup].self, from: previous)) != nil
                } catch let error as NSError
                    where error.domain == NSCocoaErrorDomain
                    && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) {
                    readable = true
                } catch {
                    readable = false
                }
                if readable, authorized() {
                    // The final storage gate precedes a short linearized
                    // claim. Once claimed, the existing atomic write has
                    // begun; cancellation blocks future claims but does not
                    // hold the main thread until disk write/readback finish.
                    if authorizedStorage(), scanLease?.claimPublication() ?? true {
                        attemptedPublication = true
                        do {
                            try data.write(to: url, options: .atomic)
                            committed = (try? Data(contentsOf: url)) == data
                        } catch {
                            committed = false
                        }
                    }
                }
            }
            if attemptedPublication { generationLock.withLock { groupsRevision += 1 } }
            let verified = committed
            let changed = attemptedPublication
            DispatchQueue.main.async {
                if changed && notifyChange { BearyBroadcast.post(name: .bearyPeopleGroupsDidChange) }
                completion(verified && expected == currentGroupsGeneration && (exposure?.isCurrent() ?? true)
                    && (scanLease?.isCurrent ?? true))
            }
        }
    }

    /// 清人脸组（关认人开关／全删共用）：先递增代次作废在途
    /// 写，再经同一串行队列同步删文件——排在前面的写先落盘
    /// 再被删、排在后面的过期写被代次挡下，两种时序都不残留。
    /// 文件本就不存在算清净；删失败回 false 给调用方计数。
    @discardableResult
    static func clearGroups() -> Bool {
        generationLock.withLock { groupsGeneration += 1 }
        let cleared = queue.sync {
            guard let url = groupsURL else { return false }
            defer { generationLock.withLock { groupsRevision += 1 } }
            guard FileManager.default.fileExists(atPath: url.path) else { return true }
            do {
                try FileManager.default.removeItem(at: url)
                return true
            } catch {
                return false
            }
        }
        BearyBroadcast.post(name: .bearyPeopleGroupsDidChange)
        return cleared
    }

    private static let birthdayPrefix = "beary.people.birthday."

    private static func cancelBirthdays(_ ids: [String]) {
        let keys = ids.map { birthdayPrefix + $0 }
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: keys)
        center.removeDeliveredNotifications(withIdentifiers: keys)
    }

    /// Legacy reminders have no provable owner. Leave the source array untouched.
    static func reconcileBirthdayPrivacy() {
        _ = exposureObservers
        func retire(_ ids: [String]) {
            DispatchQueue.main.async {
                let owner = SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId
                let allowed = hasBoundLocalOwner && !BearyLocalClearDurableState.hasUnresolved
                    ? BearyPeopleDirectory.read(owner)?.visible.filter(\.reminderOn) ?? [] : []
                let keep = Set(allowed.map { birthdayPrefix + $0.id })
                let stale = ids.filter { $0.hasPrefix(birthdayPrefix) && !keep.contains($0) }
                guard !stale.isEmpty else { return }
                UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: stale)
                UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: stale)
            }
        }
        let center = UNUserNotificationCenter.current()
        center.getPendingNotificationRequests { retire($0.map(\.identifier)) }
        center.getDeliveredNotifications { retire($0.map { $0.request.identifier }) }
    }

    /// 清除本机数据时的人物全删：人脸组文件＋人物档案键＋生日
    /// 提醒（标题含人名）一并清。历史认人设置键不动；
    /// 回 false 表示组文件没删掉，调用方计入失败数。
    @discardableResult
    static func clearAllLocalData() -> Bool {
        let defaults = UserDefaults.standard
        let cleared = generationLock.withLock {
            groupsGeneration += 1
            return peopleNameLock.withLock {
                let ownersCleared = BearyPeopleDirectory.clearOwners(defaults: defaults)
                defaults.removeObject(forKey: peopleKey)
                defaults.removeObject(forKey: dismissedKey)
                peopleNameRevision &+= 1
                return ownersCleared && [peopleKey, dismissedKey].allSatisfy { defaults.object(forKey: $0) == nil }
            }
        }
        DispatchQueue.main.async { reconcileBirthdayPrivacy() }
        notifyPeopleNamesChanged()
        let groupsCleared = clearGroups()
        guard let avatarFiles else { return false }
        do {
            try avatarFiles.clear()
            generationLock.withLock { avatarRevision &+= 1 }
            return groupsCleared && cleared
        } catch { return false }
    }

    static func scheduleBirthdayReminder(_ person: BearyPerson, edit: Edit) {
        let center = UNUserNotificationCenter.current()
        let identifier = "beary.people.birthday.\(person.id)"
        cancelBirthdays([person.id])
        guard person.reminderOn, let month = person.birthdayMonth, let day = person.birthdayDay else { return }
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            var comps = DateComponents()
            comps.month = month
            comps.day = day
            comps.hour = 9
            // 提前一天：触发日减一天由日历组件表达，跨月由系统处理不准时
            // 退回生日当天 9 点（轻版口径，档案页明示提前一天提醒）。
            if day > 1 { comps.day = day - 1 }
            let content = UNMutableNotificationContent()
            content.title = person.name
            content.body = Self.birthdayReminderBody(name: person.name, birthdayDay: day)
            let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: true)
            DispatchQueue.main.async {
                guard edit.active, people().contains(person) else { return }
                center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)) { _ in
                    DispatchQueue.main.async { reconcileBirthdayPrivacy() }
                }
            }
        }
    }

    /// 提前一天提醒用「明天是%@的生日」；月初无法提前时仍用当天文案。
    /// `%@` 一律由调用方传入的实际姓名填充。
    static func birthdayReminderBody(name: String, birthdayDay: Int) -> String {
        let key = birthdayDay > 1
            ? "people.birthday.reminder_tomorrow"
            : "people.birthday.reminder_body"
        return String(format: NSLocalizedString(key, comment: ""), name)
    }

    /// 提及派生：正文含 @名字（编辑器插入）或姓名命中，均算提及；
    /// 只认内容可露档（暗格/上锁/示例/占位不进时间线与照片墙）。
    static func mentionSourceText(for entry: Entry) -> String {
        (entry.title ?? "") + "\n" + (entry.content ?? "")
    }

    static func mentions(_ name: String, inSourceText body: String) -> Bool {
        body.contains("@" + name) || body.contains(name)
    }

    static func mentions(of person: BearyPerson, in entries: [Entry]) -> [Entry] {
        entries.filter { entry in
            guard entry.isContentExposable else { return false }
            return mentions(person.name, inSourceText: mentionSourceText(for: entry))
        }.sorted { ($0.createdAt ?? 0) > ($1.createdAt ?? 0) }
    }

    /// Once-per-generation presentation work. Full disk proof is checked
    /// before and after the worker, and once at publication. The in-process
    /// fence covers all primary/trash publications (including failed marker
    /// writes), and the remaining counters revoke displayed snapshots without
    /// another archive.marker read from each cell/layout/photo callback.
    struct PresentationStamp: Equatable {
        let scope: ExposureScope
        let groupsGeneration: Int
        let groupsRevision: Int
        let recognition: Bool
        let avatarRevision: Int
        let namesRevision: Int

        init?(exposure: Exposure) {
            guard exposure.sourceVerified else { return nil }
            self.scope = exposure.scope
            groupsGeneration = BearyPeopleStore.currentGroupsGeneration
            groupsRevision = BearyPeopleStore.currentGroupsRevision
            avatarRevision = BearyPeopleStore.currentAvatarRevision
            namesRevision = BearyPeopleStore.currentPeopleNameRevision
            recognition = BearyPeopleStore.photoRecognitionOn
        }

        func isCurrentForPresentation() -> Bool {
            !BearyLocalClearDurableState.hasUnresolved
                && (SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId) == scope.accountId
                && SessionManager.shared.currentAuthEpoch == scope.authEpoch
                && SessionManager.shared.currentSessionGeneration == scope.sessionGeneration
                && BearyPeoplePublicationFence.shared.rowOwnerGeneration == scope.ownerGeneration
                && BearyTrashSyncStore.currentWriteSequence() == scope.trashSequence
                && BearyTombstoneStore.currentPeopleExposureRevision() == scope.tombstoneRevision
                && BearyPeoplePublicationFence.shared.current() == scope.publicationGeneration
                && BearyPeopleStore.generationLock.withLock { BearyPeopleStore.exposureGeneration == scope.generation }
                && groupsGeneration == BearyPeopleStore.currentGroupsGeneration
                && groupsRevision == BearyPeopleStore.currentGroupsRevision
                && avatarRevision == BearyPeopleStore.currentAvatarRevision
                && namesRevision == BearyPeopleStore.currentPeopleNameRevision
                && recognition == BearyPeopleStore.photoRecognitionOn
        }

        func isFullyCurrent() -> Bool {
            isCurrentForPresentation() && scope.isCurrent()
        }
    }

    static let presentationQueue = DispatchQueue(label: "beary.people.presentation", qos: .userInitiated)

    private static var avatarFiles: BearyPersonAvatarFiles? {
        BearyPaths.appSupport.map {
            BearyPersonAvatarFiles(directory: $0.appendingPathComponent("beary-people-avatars", isDirectory: true))
        }
    }

    /// All edits come from the main-thread People actions. The original
    /// clear authority drains admitted edits before deleting this directory.
    static func editAvatar(_ value: BearyPersonAvatar?, replacing previous: BearyPersonAvatar?,
                           person: BearyPerson, in proof: Exposure, stamp: PresentationStamp,
                           content: PersonPresentation, portraits: BearyPortraitGroups?, edit: Edit) -> Bool {
        guard Thread.isMainThread, let avatarFiles, stamp.scope == proof.scope, edit.scope == proof.scope,
              authorized(value, for: person, proof: proof, mentions: content.mentions, portraits: portraits)
        else { return false }
        return BearyLocalClearDurableState.withLocalMutation(edit.identity.clear) {
            guard currentExposure()?.scope == proof.scope, stamp.isFullyCurrent(),
                  displayedPeople(in: proof).contains(person) else { return false }
            do {
                let committed = try avatarFiles.commit(value, replacing: previous,
                    owner: proof.scope.accountId, id: person.portraitID) {
                    edit.active && edit.revision == currentPeopleNameRevision && stamp.isFullyCurrent()
                }
                guard committed else { return false }
                generationLock.withLock { avatarRevision &+= 1 }
                return true
            } catch { return false }
        } == true
    }

    static func authorized(_ choice: BearyPersonAvatar?, for person: BearyPerson, proof: Exposure,
                           mentions: [Entry], portraits: BearyPortraitGroups?) -> Bool {
        guard let choice else { return true }
        switch choice {
        case let .linked(ref, _), let .manualLink(ref, _):
            guard let portraits, portraits.owner == proof.scope.accountId, portraits.permits(ref) else { return false }
        case .neutral, .picked: break
        }
        return choice.authorized(for: person, owner: proof.scope.accountId, index: proof.index,
                                 mentions: mentions, owned: proof.ownedPhotos, groups: portraits?.visible ?? [])
    }

    private static var avatarRevision = 0
    static var currentAvatarRevision: Int { generationLock.withLock { avatarRevision } }

    /// Worker only. A missing thumbnail or lost membership resolves to initials.
    static func avatarImage(for person: BearyPerson, in proof: Exposure, mentions: [Entry],
                            portraits: BearyPortraitGroups?) -> UIImage? {
        guard let files = avatarFiles, proof.sourceVerified, proof.scope.isCurrent() else { return nil }
        let stored: BearyPersonAvatar?
        do { stored = try files.read(owner: proof.scope.accountId, id: person.portraitID) }
        catch { return nil }
        guard let choice = stored else {
            guard photoRecognitionOn, let ref = portraits?.confirmedSource(for: person, currentOwner: proof.scope.accountId),
                  proof.allows(ref), let url = BearyImageURLs.imageURL(key: ref.imageKey, thumb: true),
                  let image = BearyImageLoader.shared.cachedImageIncludingDisk(url: url, downsampleToWidth: 640),
                  let source = image.cgImage, proof.allows(ref),
                  let portrait = BearyFaceScanner.singlePortrait(source), proof.allows(ref) else { return nil }
            return portrait
        }
        guard authorized(choice, for: person, proof: proof, mentions: mentions, portraits: portraits) else { return nil }
        switch choice {
        case .neutral: return nil
        case let .picked(data, _): return UIImage(data: data)
        case let .linked(ref, _), let .manualLink(ref, _):
            guard let url = BearyImageURLs.imageURL(key: ref.imageKey, thumb: true) else { return nil }
            return BearyImageLoader.shared.cachedImageIncludingDisk(url: url, downsampleToWidth: 160)
        }
    }

    /// Shared by Review and the editor. Resolve on the existing worker and
    /// discard both stale UI requests and obsolete publication generations.
    static func loadPortrait(for person: BearyPerson, in proof: Exposure, target: UIView,
                             publish: @escaping (UIView, UIImage) -> Void) {
        guard let stamp = PresentationStamp(exposure: proof) else { return }
        presentationQueue.async { [weak target] in
            guard target != nil, stamp.isFullyCurrent() else { return }
            let mentions = person.isDerived ? (proof.index.byName[person.name]?.entries ?? [])
                : BearyPeopleStore.mentions(of: person, in: proof.entries)
            let portraits = detailGroupProjection(in: proof)?.portraits
            guard stamp.isFullyCurrent(), let image = avatarImage(for: person, in: proof,
                  mentions: mentions, portraits: portraits), stamp.isFullyCurrent() else { return }
            DispatchQueue.main.async { [weak target] in
                guard let target, stamp.isFullyCurrent(), currentExposure()?.scope == proof.scope,
                      displayedPeople(in: proof).contains(person) else { return }
                publish(target, image)
            }
        }
    }

    static func previousAvatar(person: BearyPerson, scope: ExposureScope) throws -> BearyPersonAvatar? {
        guard let avatarFiles, scope.isCurrent() else { throw CocoaError(.fileReadNoPermission) }
        return try avatarFiles.read(owner: scope.accountId, id: person.portraitID)
    }

    struct PersonPresentation {
        let mentions: [Entry]
        let photoRefs: [BearyFacePhotoRef]
        var avatar: UIImage? = nil
    }

    /// Only the guarded presentation worker calls this. List and detail use
    /// the same proof, already-sorted corpus and media policy; the list can
    /// stop after three valid references, detail retains the full count.
    static func personPresentation(of person: BearyPerson, in exposure: Exposure,
                                   groups: [BearyFaceGroup], portraits: BearyPortraitGroups?, recognition: Bool,
                                   photoLimit: Int? = nil, keepOccurrences: Bool = false) -> PersonPresentation {
        if person.isDerived {
            guard exposure.sourceVerified, let evidence = exposure.index.byName[person.name], evidence.id == person.id else {
                return PersonPresentation(mentions: [], photoRefs: [])
            }
            var seen = Set<String>()
            var photos: [BearyFacePhotoRef] = []
            outer: for entry in evidence.entries {
                guard let id = entry.id else { continue }
                for key in entry.images ?? [] {
                    let ref = BearyFacePhotoRef(entryId: id, imageKey: key)
                    guard exposure.allowed.contains(ref), keepOccurrences || seen.insert(key).inserted else { continue }
                    photos.append(ref)
                    if let photoLimit, photos.count >= photoLimit { break outer }
                }
            }
            return PersonPresentation(mentions: evidence.entries, photoRefs: photos,
                avatar: avatarImage(for: person, in: exposure, mentions: evidence.entries, portraits: portraits))
        }
        let mentions = mentions(of: person, in: exposure.entries)
        let mentionedIds = Set(mentions.compactMap { $0.id })
        let groupRefs: Set<BearyFacePhotoRef> = recognition
            ? Set(groups.filter { $0.personId == person.id && !$0.ignored }.flatMap { $0.photos })
            : []
        var seenImages = Set<String>()
        var refs: [BearyFacePhotoRef] = []
        photos: for entry in exposure.entries {
            guard entry.isContentExposable, let id = entry.id, !id.isEmpty else { continue }
            for key in entry.images ?? [] {
                let ref = BearyFacePhotoRef(entryId: id, imageKey: key)
                guard exposure.allowed.contains(ref),
                      mentionedIds.contains(id) || groupRefs.contains(ref),
                      keepOccurrences || seenImages.insert(key).inserted else { continue }
                refs.append(ref)
                if let photoLimit, refs.count >= photoLimit { break photos }
            }
        }
        return PersonPresentation(mentions: mentions, photoRefs: refs,
            avatar: avatarImage(for: person, in: exposure, mentions: mentions, portraits: portraits))
    }

    static func visibleEntries() -> [Entry] { currentExposure()?.entries ?? [] }
}

// MARK: - 照片认人（内置，只扫本机合法日记照片）

enum BearyFaceScanner {
    // Single main-thread coordinator for both Review and People list. The
    // lease linearizes the claim for the existing final group publication
    // against cancellation. The lock never covers disk I/O or Vision.
    final class PublicationLease {
        private let lock = NSLock()
        private var current = true
        var isCurrent: Bool { lock.withLock { current } }
        func cancel() { lock.withLock { current = false } }
        func claimPublication() -> Bool { lock.withLock { current } }
    }

    private struct ScanWork: Hashable {
        let ref: BearyFacePhotoRef
        let rederiveGroupId: String?

        var orderedKey: (String, String, String) {
            (ref.entryId, ref.imageKey, rederiveGroupId ?? "")
        }
    }

    private struct Request {
        let owner: UUID
        let exposure: BearyPeopleStore.Exposure
        let mayContinue: () -> Bool
        let completion: () -> Void
    }

    private final class Run {
        let request: Request
        let lease = PublicationLease()
        let generation = BearyPeopleStore.currentGroupsGeneration
        let startingRevision = BearyPeopleStore.currentGroupsRevision
        var lastNotifiedRevision = BearyPeopleStore.currentGroupsRevision
        var work: [ScanWork] = []
        var index = 0
        init(_ request: Request) { self.request = request }
    }

    private struct FairState {
        let scope: BearyPeopleStore.ExposureScope
        let generation: Int
        var revision: Int
        var last: ScanWork?
        var noFace = Set<BearyFacePhotoRef>()
    }

    private enum ScanOutcome {
        case attempted
        case verifiedNoFace
        case committed(expectedRevision: Int)
    }

    private static var active: Run?
    private static var pending: Request?
    private static var fair: FairState?
    private static let batchSize = 200
    private static let noFaceLimit = 4096

    @discardableResult
    static func scanIfEnabled(exposure: BearyPeopleStore.Exposure?, owner: UUID,
                              mayContinue: @escaping () -> Bool,
                              completion: @escaping () -> Void) -> Bool {
        guard Thread.isMainThread, BearyPeopleStore.photoRecognitionOn, mayContinue(),
              let exposure, exposure.sourceVerified else { completion(); return false }
        let request = Request(owner: owner, exposure: exposure, mayContinue: mayContinue, completion: completion)
        if let run = active {
            if run.lease.isCurrent && run.request.owner == owner && run.request.exposure.scope == exposure.scope {
                return true
            }
            // A newer visible owner/scope is remembered even if the previous
            // scan finds no groups and therefore produces no group notification.
            run.lease.cancel()
            pending = request
            return true
        }
        start(request)
        return true
    }

    static func cancel(owner: UUID) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { cancel(owner: owner) }
            return
        }
        if pending?.owner == owner { pending = nil }
        if active?.request.owner == owner { active?.lease.cancel() }
    }

    private static func start(_ request: Request) {
        guard request.mayContinue(), request.exposure.sourceVerified else { request.completion(); return }
        let run = Run(request)
        active = run
        let scope = request.exposure.scope
        if fair?.scope != scope || fair?.generation != run.generation || fair?.revision != run.startingRevision {
            fair = FairState(scope: scope, generation: run.generation, revision: run.startingRevision)
        }
        let cursor = fair?.last
        let cachedNoFace = fair?.noFace ?? []
        DispatchQueue.global(qos: .utility).async {
            let exposure = request.exposure
            guard run.lease.isCurrent, exposure.scope.isCurrent(),
                  run.generation == BearyPeopleStore.currentGroupsGeneration else {
                DispatchQueue.main.async { finish(run) }
                return
            }
            let refs = Set(exposure.entries.filter { $0.isContentExposable }.flatMap { entry in
                (entry.images ?? []).map { BearyFacePhotoRef(entryId: entry.id ?? "", imageKey: $0) }
            }).intersection(exposure.allowed)
            let groupRevision = BearyPeopleStore.currentGroupsRevision
            let groups = BearyPeopleStore.groups()
            let projected = BearyPeopleExposurePolicy.visibleGroups(groups, allowed: exposure.allowed)
            let known = Set(projected.flatMap { $0.photos })
            let rederive = groups.compactMap { group -> ScanWork? in
                guard !group.ignored,
                      !BearyPeopleExposurePolicy.hasAuthorizedFeatureSource(group, allowed: exposure.allowed),
                      let ref = group.photos.first(where: { exposure.allowed.contains($0) }) else { return nil }
                return ScanWork(ref: ref, rederiveGroupId: group.id)
            }
            let sameGroupSource = groupRevision == run.startingRevision
                && groupRevision == BearyPeopleStore.currentGroupsRevision
            let fresh = refs.subtracting(known).subtracting(sameGroupSource ? cachedNoFace : [])
                .map { ScanWork(ref: $0, rederiveGroupId: nil) }
            let ordered = Set(rederive + fresh).sorted { $0.orderedKey < $1.orderedKey }
            // Locate the next stable identity even if the previous item was
            // successfully grouped/removed. Missing bytes never hold the cursor.
            let pivot = (sameGroupSource ? cursor : nil).flatMap { previous in
                ordered.firstIndex { $0.orderedKey > previous.orderedKey }
            } ?? 0
            let rotated = Array(ordered[pivot...]) + Array(ordered[..<pivot])
            DispatchQueue.main.async {
                guard active === run, run.lease.isCurrent, request.mayContinue() else { finish(run); return }
                if !sameGroupSource || groupRevision != BearyPeopleStore.currentGroupsRevision {
                    fair = FairState(scope: exposure.scope, generation: run.generation,
                                     revision: BearyPeopleStore.currentGroupsRevision)
                }
                run.work = rotated
                nextBatch(run)
            }
        }
    }

    private static func finish(_ run: Run) {
        guard active === run else { return }
        run.lease.cancel()
        active = nil
        // Drain remembered work before any completion or notification can
        // reenter the coordinator. It does not rely on a face being found.
        let queued = pending
        pending = nil
        if let queued { start(queued) }
        reportGroupChanges(run)
        run.request.completion()
    }

    private static func reportGroupChanges(_ run: Run) {
        let revision = BearyPeopleStore.currentGroupsRevision
        guard run.lastNotifiedRevision != revision else { return }
        run.lastNotifiedRevision = revision
        BearyBroadcast.post(name: .bearyPeopleGroupsDidChange)
    }

    private static func nextBatch(_ run: Run) {
        guard active === run, run.lease.isCurrent, run.request.mayContinue(),
              run.generation == BearyPeopleStore.currentGroupsGeneration else { finish(run); return }
        guard run.index < run.work.count else { finish(run); return }
        let end = min(run.index + batchSize, run.work.count)
        next(run, batchEnd: end)
    }

    private static func next(_ run: Run, batchEnd: Int) {
        guard active === run, run.lease.isCurrent, run.request.mayContinue(),
              run.generation == BearyPeopleStore.currentGroupsGeneration else { finish(run); return }
        if run.index == batchEnd {
            // First valid unnamed group may make the hidden module visible
            // long before a whole library has finished scanning.
            reportGroupChanges(run)
            // Yield between bounded batches. Each work identity is attempted
            // at most once in this visit; unavailable images retry next visit.
            DispatchQueue.main.async { nextBatch(run) }
            return
        }
        let work = run.work[run.index]
        let ref = work.ref
        run.index += 1
        if fair?.scope == run.request.exposure.scope && fair?.generation == run.generation {
            fair?.last = work
        }
        let exposure = run.request.exposure
        DispatchQueue.global(qos: .utility).async {
            let completed: (ScanOutcome) -> Void = { outcome in
                DispatchQueue.main.async {
                    guard active === run, run.lease.isCurrent else { finish(run); return }
                    if fair?.scope == exposure.scope && fair?.generation == run.generation {
                        let revision = BearyPeopleStore.currentGroupsRevision
                        if case .committed(let expected) = outcome, revision == expected {
                            fair?.revision = revision
                        } else if fair?.revision != revision {
                            // A different writer changed groups; discard cached
                            // negatives/cursor rather than borrowing old proof.
                            fair = FairState(scope: exposure.scope, generation: run.generation, revision: revision)
                        } else if case .verifiedNoFace = outcome, work.rederiveGroupId == nil,
                                  (fair?.noFace.count ?? 0) < noFaceLimit {
                            fair?.noFace.insert(ref)
                        }
                    }
                    next(run, batchEnd: batchEnd)
                }
            }
            guard run.lease.isCurrent, exposure.scope.isCurrent(),
                  run.generation == BearyPeopleStore.currentGroupsGeneration else {
                DispatchQueue.main.async { finish(run) }
                return
            }
            guard exposure.allowed.contains(ref),
                  let url = BearyImageURLs.imageURL(key: ref.imageKey, thumb: true),
                  let image = BearyImageLoader.shared.cachedImageIncludingDisk(url: url, downsampleToWidth: 640),
                  let cg = image.cgImage else { completed(.attempted); return }
            process(cgImage: cg, work: work, generation: run.generation,
                    exposure: exposure, lease: run.lease, completion: completed)
        }
    }

    /// The confirmed group already identifies the source. For a portrait we
    /// also require a unique face. Never choose among people in a group shot.
    static func singlePortrait(_ image: CGImage) -> UIImage? {
        let request = VNDetectFaceRectanglesRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        guard (try? handler.perform([request])) != nil, let faces = request.results,
              faces.count == 1, let face = faces.first, let portrait = crop(image, face: face) else { return nil }
        return UIImage(cgImage: portrait)
    }

    private static func crop(_ cgImage: CGImage, face: VNFaceObservation) -> CGImage? {
        let w = CGFloat(cgImage.width), h = CGFloat(cgImage.height)
        let box = face.boundingBox
        let cropRect = CGRect(x: box.minX * w, y: (1 - box.maxY) * h,
                              width: box.width * w, height: box.height * h)
            .insetBy(dx: -box.width * w * 0.25, dy: -box.height * h * 0.25)
            .intersection(CGRect(x: 0, y: 0, width: w, height: h))
        guard cropRect.width > 24, cropRect.height > 24,
              let cropped = cgImage.cropping(to: cropRect) else { return nil }
        return cropped
    }

    private static func process(cgImage: CGImage, work: ScanWork, generation: Int,
                                exposure: BearyPeopleStore.Exposure, lease: PublicationLease,
                                completion: @escaping (ScanOutcome) -> Void) {
        let ref = work.ref
        var submitted = false
        var outcome: ScanOutcome = .attempted
        defer { if !submitted { completion(outcome) } }
        guard lease.isCurrent, exposure.allows(ref), BearyPeopleStore.photoRecognitionOn,
              generation == BearyPeopleStore.currentGroupsGeneration else { return }
        let request = VNDetectFaceRectanglesRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        guard (try? handler.perform([request])) != nil,
              let faces = request.results else { return }
        if faces.isEmpty {
            // Only immutable content-hashed local bytes that completed Vision
            // can be remembered as negative. Missing/failed/legacy files retry.
            if lease.isCurrent, exposure.allows(ref), BearyCloudKitSync.isContentHash(ref.imageKey),
               let local = BearyCloudKitSync.localMediaFileURL(forKey: ref.imageKey),
               BearyCloudKitSync.verifyMediaFile(at: local, expectedHash: ref.imageKey),
               lease.isCurrent, exposure.allows(ref) {
                outcome = .verifiedNoFace
            }
            return
        }
        // 一张照片多人：只取最大脸进组（轻版，宁拆不并）。
        guard let face = faces.max(by: { $0.boundingBox.width < $1.boundingBox.width }) else { return }
        guard let cropped = crop(cgImage, face: face) else { return }
        guard lease.isCurrent, exposure.allows(ref), BearyPeopleStore.photoRecognitionOn,
              generation == BearyPeopleStore.currentGroupsGeneration else { return }
        let printRequest = VNGenerateImageFeaturePrintRequest()
        let printHandler = VNImageRequestHandler(cgImage: cropped, options: [:])
        guard (try? printHandler.perform([printRequest])) != nil,
              let print = printRequest.results?.first as? VNFeaturePrintObservation else { return }
        guard let data = try? NSKeyedArchiver.archivedData(withRootObject: print, requiringSecureCoding: true),
              lease.isCurrent, exposure.allows(ref), BearyPeopleStore.photoRecognitionOn else { return }
        let revision = BearyPeopleStore.currentGroupsRevision
        var groups = BearyPeopleStore.groups()
        if let groupId = work.rederiveGroupId {
            guard let idx = groups.firstIndex(where: { $0.id == groupId && !$0.ignored && $0.photos.contains(ref) }),
                  !BearyPeopleExposurePolicy.hasAuthorizedFeatureSource(groups[idx], allowed: exposure.allowed) else { return }
            // Preserve manually named groups, rederive only a current photo.
            groups[idx].featureData = data
            groups[idx].featureSource = ref
        } else {
            if groups.contains(where: { $0.photos.contains(ref) }) { return }
            var bestIndex: Int?
            var bestDistance: Float = 0.72
            for (i, group) in groups.enumerated() where !group.ignored {
                guard BearyPeopleExposurePolicy.canMatchFeature(group, allowed: exposure.allowed),
                      let stored = group.featureData,
                      let other = try? NSKeyedUnarchiver.unarchivedObject(
                        ofClass: VNFeaturePrintObservation.self, from: stored) else { continue }
                var distance: Float = 0
                if (try? print.computeDistance(&distance, to: other)) != nil, distance < bestDistance {
                    bestDistance = distance
                    bestIndex = i
                }
            }
            if let idx = bestIndex {
                groups[idx].photos.append(ref)
            } else {
                groups.append(BearyFaceGroup(id: UUID().uuidString, personId: nil,
                    photos: [ref], featureData: data, ignored: false, featureSource: ref))
            }
        }
        guard lease.isCurrent, exposure.allows(ref), BearyPeopleStore.photoRecognitionOn else { return }
        submitted = true
        BearyPeopleStore.saveGroups(groups, expectedRevision: revision, generation: generation,
                                    exposure: exposure.scope, notifyChange: false, scanLease: lease) { ok in
            completion(ok ? .committed(expectedRevision: revision + 1) : .attempted)
        }
    }
}

// MARK: - 回顾页人物模块（无卡片：标题+箭头，内容露出来）

enum BearyPeopleModule {
    /// 空态：没有人物、也没有未命名照片组时整块不展示。
    static func isVisible(people: [BearyPerson], groups: [BearyFaceGroup]) -> Bool {
        if !people.isEmpty { return true }
        return groups.contains { $0.personId == nil && !$0.ignored }
    }

    @MainActor
    static func make(proof: BearyPeopleStore.Exposure?, stamp: BearyPeopleStore.PresentationStamp?,
                     people: [BearyPerson], width: CGFloat, contentSizeCategory: UIContentSizeCategory,
                     onResize: @escaping (UIView) -> Void,
                     onOpen: @escaping (BearyPerson?) -> Void) -> UIView? {
        guard let proof, let stamp, stamp.scope == proof.scope, stamp.isCurrentForPresentation() else { return nil }
        let shelf = BearyReviewPeopleShelf(frame: CGRect(x: 0, y: 0, width: width, height: 0))
        shelf.configure(people: people, proof: proof, stamp: stamp,
                        contentSizeCategory: contentSizeCategory, onResize: onResize, onOpen: onOpen)
        return shelf
    }
    static func makeAvatarChip(person: BearyPerson, proof: BearyPeopleStore.Exposure?) -> UIView {
        let name = person.name
        let chip = UIView()
        let circle = UIView()
        circle.backgroundColor = BearyColors.surface2
        circle.frame = CGRect(x: 4, y: 0, width: 44, height: 44)
        circle.layer.cornerRadius = circle.bounds.height / 2
        chip.addSubview(circle)
        let initial = UILabel()
        initial.font = BearyDynamicType.cardTitleFont()
        initial.adjustsFontForContentSizeCategory = true
        initial.textColor = BearyColors.ink
        initial.textAlignment = .center
        initial.text = String(name.prefix(1))
        initial.frame = circle.bounds
        circle.addSubview(initial)
        if let proof {
            BearyPeopleStore.loadPortrait(for: person, in: proof, target: circle) { [weak initial] circle, image in
                let portrait = UIImageView(frame: circle.bounds)
                portrait.contentMode = .scaleAspectFill
                portrait.image = image
                circle.clipsToBounds = true
                initial?.isHidden = true
                circle.addSubview(portrait)
            }
        }
        let label = UILabel()
        label.font = BearyDynamicType.captionFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = BearyColors.gray
        label.textAlignment = .center
        label.text = name
        label.frame = CGRect(x: 0, y: 46, width: 52, height: 16)
        chip.addSubview(label)
        return chip
    }
}

/// Root excerpt of the existing paper list. Same source, identity, photo limit and gesture as the full list.
@MainActor
private final class BearyReviewPeopleShelf: UIView {
    private var rows: [BearyPersonListCell] = []
    private var stamp: BearyPeopleStore.PresentationStamp?
    private var hint: UIButton?
    private var titleHeight: CGFloat = 44

    func configure(people: [BearyPerson], proof: BearyPeopleStore.Exposure,
                   stamp: BearyPeopleStore.PresentationStamp, contentSizeCategory: UIContentSizeCategory,
                   onResize: @escaping (UIView) -> Void,
                   onOpen: @escaping (BearyPerson?) -> Void) {
        isHidden = true
        accessibilityElementsHidden = true
        let heading = UIButton(type: .custom)
        heading.setTitle(NSLocalizedString("people.title", comment: ""), for: .normal)
        heading.setTitleColor(BearyColors.ink, for: .normal)
        heading.titleLabel?.font = BearyDynamicType.titleBoldFont()
        heading.titleLabel?.adjustsFontForContentSizeCategory = true
        heading.titleLabel?.numberOfLines = 0
        heading.contentHorizontalAlignment = .leading
        heading.tintColor = BearyColors.ink
        heading.setImage(BearyReviewPaper.TitleGlyph.people.image, for: .normal)
        heading.titleEdgeInsets.left = BearySpace.sm
        heading.accessibilityTraits.insert(.header)
        heading.addAction(UIAction { _ in onOpen(nil) }, for: .touchUpInside)
        heading.bearyAddPressFeedback()
        addSubview(heading)
        titleHeight = max(44, BearyDynamicType.titleBoldFont().lineHeight.rounded(.up) + BearySpace.sm)
        heading.frame = CGRect(x: BearySpace.lg, y: 0, width: max(0, bounds.width - 2 * BearySpace.lg), height: titleHeight)
        let arrow = BearyReviewPaper.glyph("icon_chevron_right")
        heading.addSubview(arrow)
        NSLayoutConstraint.activate([
            arrow.centerYAnchor.constraint(equalTo: heading.centerYAnchor),
            arrow.trailingAnchor.constraint(equalTo: heading.trailingAnchor),
        ])
        self.stamp = stamp
        for event in BearyProfilePhotoSource.invalidations + [.bearyPeopleExposureDidChange, .bearyPeopleGroupsDidChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(checkStamp), name: event, object: nil)
        }
        let entries = proof.entries
        BearyPeopleStore.presentationQueue.async { [weak self] in
            guard stamp.isFullyCurrent() else { return }
            let ranked = people.map { person -> (BearyPerson, Int) in
                let date = person.isDerived ? person.createdAt
                    : (BearyPeopleStore.mentions(of: person, in: entries).first?.createdAt ?? person.createdAt)
                return (person, date)
            }.sorted { $0.1 > $1.1 }.prefix(3)
            // Never pair a freshly sampled stamp/portrait with links from a previous scan.
            let projection = BearyPeopleStore.detailGroupProjection(in: proof)
            let scan = BearyReviewScanRevision(generation: stamp.groupsGeneration, revision: stamp.groupsRevision)
            if let projection, !scan.accepts(projection.generation, projection.revision) { return }
            guard stamp.isFullyCurrent() else { return }
            // Unknown group file: manual and explicit mention evidence only.
            let groups = projection?.groups ?? []
            let portraits = projection?.portraits
            guard BearyPeopleModule.isVisible(people: people, groups: groups) else { return }
            let snapshots = ranked.map { person, _ in
                (person, BearyPeopleStore.personPresentation(of: person, in: proof,
                    groups: groups, portraits: portraits, recognition: stamp.recognition, photoLimit: 3))
            }
            guard stamp.isFullyCurrent() else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.stamp == stamp, stamp.isFullyCurrent(),
                      BearyPeopleStore.displayedPeople(in: proof) == people else { return }
                let unnamed = groups.filter { $0.personId == nil && !$0.ignored }.count
                if unnamed > 0 {
                    let button = UIButton(type: .custom)
                    button.titleLabel?.numberOfLines = 0
                    button.titleLabel?.font = BearyDynamicType.secondaryFont()
                    button.titleLabel?.adjustsFontForContentSizeCategory = true
                    button.contentHorizontalAlignment = .leading
                    button.setTitleColor(BearyColors.gray, for: .normal)
                    button.setTitle(String(format: NSLocalizedString("people.module.unnamed_format", comment: ""), unnamed), for: .normal)
                    button.addAction(UIAction { [weak self] _ in
                        guard self?.stamp?.isFullyCurrent() == true else { return }
                        onOpen(nil)
                    }, for: .touchUpInside)
                    button.bearyAddPressFeedback()
                    self.hint = button
                    self.addSubview(button)
                }
                for (person, content) in snapshots {
                    let cell = BearyPersonListCell(style: .default, reuseIdentifier: nil)
                    cell.useReviewShelf(width: self.bounds.width, contentSizeCategory: contentSizeCategory)
                    let count = content.mentions.count
                    let number = count == 0 ? "" : NSString.localizedStringWithFormat(
                        NSLocalizedString("profile.heatmap.day_count_format", comment: "") as NSString, count) as String
                    cell.configure(person: person, countText: number, photoRefs: content.photoRefs,
                                   initialPhoto: nil, proof: proof,
                                   isCurrent: { [weak self] in self?.stamp == stamp && stamp.isCurrentForPresentation() },
                                   avatar: content.avatar, onOpen: { [weak self] in
                        guard self?.stamp == stamp, stamp.isFullyCurrent() else { return }
                        onOpen(person)
                    }, onPage: { _ in })
                    self.rows.append(cell)
                    self.addSubview(cell)
                }
                guard stamp.isCurrentForPresentation() else { self.clearExpiredRows(); return }
                self.accessibilityElementsHidden = false
                self.isHidden = false
                self.measure()
                onResize(self)
            }
        }
    }

    @objc nonisolated private func checkStamp() {
        if Thread.isMainThread {
            MainActor.assumeIsolated { clearExpiredRows() }
        } else {
            DispatchQueue.main.async { [weak self] in self?.clearExpiredRows() }
        }
    }

    private func clearExpiredRows() {
        guard stamp?.isCurrentForPresentation() != true else { return }
        isHidden = true
        accessibilityElementsHidden = true
        stamp = nil
        rows.forEach { $0.revokePhotos(); $0.removeFromSuperview() }
        rows.removeAll()
        hint?.setTitle(nil, for: .normal)
        hint?.isHidden = true
    }

    private func measure() {
        var y = titleHeight
        for cell in rows {
            let fit = cell.contentView.systemLayoutSizeFitting(CGSize(width: bounds.width, height: 0),
                withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
            cell.frame = CGRect(x: 0, y: y, width: bounds.width, height: ceil(fit.height))
            y = cell.frame.maxY
        }
        if let hint {
            let width = max(0, bounds.width - 2 * BearySpace.lg)
            let size = hint.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
            hint.frame = CGRect(x: BearySpace.lg, y: y, width: width, height: max(44, ceil(size.height)))
            y = hint.frame.maxY
        }
        frame.size.height = y
    }
}

// MARK: - 人物列表

/// 人物页纸叠：最多三张合法近照。每一页同一个纸叠，原生分页让
/// 横向手势跟手；竖向滚动仍交列表。底图只是缩略图，不用于认人。
private final class BearyPersonDeckScrollView: UIScrollView {
    var reviewHorizontalOnly = false

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if reviewHorizontalOnly, gestureRecognizer === panGestureRecognizer {
            let velocity = panGestureRecognizer.velocity(in: self)
            guard abs(velocity.x) > abs(velocity.y) else { return false }
        }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }
}

private final class BearyPersonPaperDeck: UIView, UIScrollViewDelegate {
    private static let photoSide: CGFloat = 64
    private static let maxPhotos = 3
    static let deckHeight = photoSide + BearySpace.lg
    // F: three separate real photographs, no duplicated paper layers.
    private static let reviewPhotoWidth: CGFloat = 62
    private static let reviewPhotoHeight: CGFloat = 68
    static let reviewStripHeight: CGFloat = 76
    private static var reviewStep: CGFloat { reviewPhotoWidth + BearySpace.xs }
    private var usesReviewStrip = false
    private let scroll = BearyPersonDeckScrollView()
    private var pages: [UIView] = []
    private var imageViews: [BearyFacePhotoRef: [UIImageView]] = [:]
    private(set) var refs: [BearyFacePhotoRef] = []
    private var pageIndex = 0
    private var needsInitialOffset = false
    private var lastPageWidth: CGFloat = 0
    var onPageChange: ((BearyFacePhotoRef) -> Void)?
    var onOpen: (() -> Void)?

    static func width(for count: Int) -> CGFloat {
        photoSide + CGFloat(max(0, min(maxPhotos, count) - 1)) * BearySpace.md + BearySpace.sm
    }

    static func reviewWidth(for count: Int) -> CGFloat {
        let count = min(maxPhotos, max(0, count))
        guard count > 0 else { return 0 }
        return CGFloat(count) * reviewPhotoWidth + CGFloat(count - 1) * BearySpace.xs + 2 * BearySpace.xs
    }

    func useReviewStrip() {
        usesReviewStrip = true
        scroll.reviewHorizontalOnly = true
        scroll.isPagingEnabled = false
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        scroll.isPagingEnabled = true
        scroll.isDirectionalLockEnabled = true
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.alwaysBounceHorizontal = false
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.delegate = self
        scroll.accessibilityElementsHidden = true
        scroll.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(openPerson)))
        addSubview(scroll)
        isAccessibilityElement = true
        accessibilityLabel = NSLocalizedString("people.detail.photos", comment: "")
    }

    required init?(coder: NSCoder) { nil }

    func configure(_ refs: [BearyFacePhotoRef], initial: BearyFacePhotoRef?) {
        revoke()
        self.refs = Array(refs.prefix(Self.maxPhotos))
        pageIndex = initial.flatMap { self.refs.firstIndex(of: $0) } ?? 0
        scroll.isScrollEnabled = self.refs.count > 1
        accessibilityTraits = self.refs.count > 1 ? .adjustable : .button
        if usesReviewStrip {
            for ref in self.refs {
                let paper = UIView()
                paper.isUserInteractionEnabled = false
                let image = UIImageView()
                image.contentMode = .scaleAspectFill
                image.backgroundColor = BearyColors.surface2
                image.layer.cornerRadius = BearyCorners.small / 2
                image.clipsToBounds = true
                image.accessibilityIgnoresInvertColors = true
                image.isAccessibilityElement = false
                paper.addSubview(image)
                scroll.addSubview(paper)
                pages.append(paper)
                imageViews[ref, default: []].append(image)
            }
            needsInitialOffset = true
            setNeedsLayout()
            updateAccessibility()
            return
        }
        for pageIndex in self.refs.indices {
            let page = UIView()
            page.isUserInteractionEnabled = false
            scroll.addSubview(page)
            pages.append(page)
            // 背纸后加前卡，露出背后的图；各页共用一次读取的图像。
            for rank in self.refs.indices.reversed() {
                let ref = self.refs[(pageIndex + rank) % self.refs.count]
                let paper = UIView()
                paper.backgroundColor = BearyColors.surface1
                paper.layer.cornerRadius = BearyCorners.small
                paper.clipsToBounds = true
                let image = UIImageView()
                image.contentMode = .scaleAspectFill
                image.backgroundColor = BearyColors.surface2
                image.layer.cornerRadius = BearyCorners.small
                image.clipsToBounds = true
                image.accessibilityIgnoresInvertColors = true
                paper.addSubview(image)
                page.addSubview(paper)
                imageViews[ref, default: []].append(image)
            }
        }
        needsInitialOffset = true
        setNeedsLayout()
        updateAccessibility()
    }

    /// 立即撤销全部旧位图、页面及可访问值；复用／曝光失效均走此处。
    func revoke() {
        pages.forEach { $0.removeFromSuperview() }
        pages.removeAll()
        imageViews.removeAll()
        refs.removeAll()
        pageIndex = 0
        needsInitialOffset = true
        scroll.setContentOffset(.zero, animated: false)
        scroll.contentSize = .zero
        accessibilityValue = nil
    }

    func applyImage(_ image: UIImage, to ref: BearyFacePhotoRef) {
        imageViews[ref]?.forEach { $0.image = image }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        scroll.frame = bounds
        guard bounds.width > 0 else { return }
        if usesReviewStrip {
            layoutReviewStrip()
            return
        }
        let size = min(Self.photoSide,
                       bounds.width - BearySpace.sm - CGFloat(max(0, refs.count - 1)) * BearySpace.md)
        guard size > 0 else { return }
        for (index, page) in pages.enumerated() {
            page.frame = CGRect(x: CGFloat(index) * bounds.width, y: 0, width: bounds.width, height: bounds.height)
            for (index, paper) in page.subviews.enumerated() {
                let rank = refs.count - 1 - index
                paper.frame = CGRect(x: BearySpace.xs + CGFloat(rank) * BearySpace.md,
                                     y: BearySpace.xs + CGFloat(rank) * BearySpace.xs,
                                     width: size, height: size)
                paper.subviews.first?.frame = paper.bounds.insetBy(dx: BearySpace.xs, dy: BearySpace.xs)
            }
        }
        scroll.contentSize = CGSize(width: bounds.width * CGFloat(pages.count), height: bounds.height)
        if needsInitialOffset || bounds.width != lastPageWidth {
            scroll.setContentOffset(CGPoint(x: CGFloat(pageIndex) * bounds.width, y: 0), animated: false)
            needsInitialOffset = false
            lastPageWidth = bounds.width
        }
    }

    private var reviewMaximumOffset: CGFloat {
        guard bounds.width > 0 else { return 0 }
        return max(0, Self.reviewWidth(for: refs.count) - bounds.width)
    }

    private var reviewLastIndex: Int {
        min(max(0, refs.count - 1), Int(ceil(reviewMaximumOffset / Self.reviewStep)))
    }

    private func layoutReviewStrip() {
        let width = Self.reviewWidth(for: refs.count)
        for (index, paper) in pages.enumerated() {
            paper.bounds = CGRect(x: 0, y: 0, width: Self.reviewPhotoWidth, height: Self.reviewPhotoHeight)
            paper.center = CGPoint(x: BearySpace.xs + Self.reviewPhotoWidth / 2 + CGFloat(index) * Self.reviewStep,
                                   y: bounds.midY)
            let angle: CGFloat = index == 0 ? -.pi / 90 : (index == 2 ? .pi / 90 : 0)
            paper.transform = CGAffineTransform(rotationAngle: angle)
            paper.subviews.first?.frame = paper.bounds
        }
        scroll.contentSize = CGSize(width: max(bounds.width, width), height: bounds.height)
        scroll.isScrollEnabled = reviewMaximumOffset > 0
        accessibilityTraits = reviewLastIndex > 0 ? .adjustable : .button
        if needsInitialOffset || bounds.width != lastPageWidth {
            pageIndex = min(pageIndex, reviewLastIndex)
            scroll.setContentOffset(CGPoint(x: min(CGFloat(pageIndex) * Self.reviewStep, reviewMaximumOffset),
                                            y: 0), animated: false)
            needsInitialOffset = false
            lastPageWidth = bounds.width
        }
        updateAccessibility()
    }

    @objc private func openPerson() { onOpen?() }

    private func updateAccessibility() {
        if usesReviewStrip {
            accessibilityValue = refs.isEmpty ? nil : (reviewLastIndex > 0
                ? "\(pageIndex + 1) / \(reviewLastIndex + 1)" : String(refs.count))
            return
        }
        accessibilityValue = refs.isEmpty ? nil : "\(pageIndex + 1) / \(refs.count)"
    }

    private func setPage(_ index: Int, scrollToPage: Bool) {
        guard refs.indices.contains(index), pageIndex != index,
              !usesReviewStrip || index <= reviewLastIndex else { return }
        pageIndex = index
        if scrollToPage && bounds.width > 0 {
            let offset = usesReviewStrip ? min(CGFloat(index) * Self.reviewStep, reviewMaximumOffset)
                : CGFloat(index) * bounds.width
            scroll.setContentOffset(CGPoint(x: offset, y: 0),
                                    animated: BearyMotion.animated(true))
        }
        updateAccessibility()
        onPageChange?(refs[index])
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { settlePage() }
    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { settlePage() }
    }
    private func settlePage() {
        guard bounds.width > 0, !refs.isEmpty else { return }
        if usesReviewStrip {
            let index = scroll.contentOffset.x >= reviewMaximumOffset - 1 ? reviewLastIndex
                : min(reviewLastIndex, max(0, Int((scroll.contentOffset.x / Self.reviewStep).rounded())))
            setPage(index, scrollToPage: false)
            return
        }
        setPage(min(refs.count - 1, max(0, Int((scroll.contentOffset.x / bounds.width).rounded()))),
                scrollToPage: false)
    }
    override func accessibilityIncrement() { setPage(pageIndex + 1, scrollToPage: true) }
    override func accessibilityDecrement() { setPage(pageIndex - 1, scrollToPage: true) }
    override func accessibilityActivate() -> Bool { openPerson(); return true }
}

private final class BearyPersonListCell: UITableViewCell {
    static let reuseID = "BearyPersonListCell"
    private static let avatarDiameter: CGFloat = 44
    private let openButton = UIButton(type: .custom)
    private let initial = UILabel()
    private let portrait = UIImageView()
    private let nameLabel = UILabel()
    private let countLabel = UILabel()
    private let deck = BearyPersonPaperDeck()
    private var rowStack: UIStackView?
    private var deckWidth: NSLayoutConstraint?
    private var deckHeight: NSLayoutConstraint?
    private var rowTop: NSLayoutConstraint?
    private var rowBottom: NSLayoutConstraint?
    private var reviewShelfWidth: CGFloat?
    private var reviewShelfVertical = false
    private var binding = UUID()
    private var onOpen: (() -> Void)?
    private var proofIsCurrent: (() -> Bool)?
    private(set) var representedPersonID: String?
    /// 上屏回包严格验证代表身份；冷图仅后台读本地现有缓存/媒体，
    /// 不为人物预览引入网络请求或新的头像数据。
    private static let imageQueue = DispatchQueue(label: "beary.people.list.photos", qos: .userInitiated)

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = BearyReviewPaper.page
        selectionStyle = .default
        isAccessibilityElement = false
        openButton.translatesAutoresizingMaskIntoConstraints = false
        openButton.addTarget(self, action: #selector(openPerson), for: .touchUpInside)
        openButton.bearyAddPressFeedback()
        initial.translatesAutoresizingMaskIntoConstraints = false
        initial.font = BearyDynamicType.cardTitleFont()
        initial.adjustsFontForContentSizeCategory = true
        initial.adjustsFontSizeToFitWidth = true
        initial.textColor = BearyColors.ink
        initial.backgroundColor = BearyColors.surface2
        initial.textAlignment = .center
        initial.layer.cornerRadius = Self.avatarDiameter / 2
        initial.clipsToBounds = true
        portrait.frame = CGRect(x: 0, y: 0, width: Self.avatarDiameter, height: Self.avatarDiameter)
        portrait.contentMode = .scaleAspectFill
        initial.addSubview(portrait)
        nameLabel.font = BearyDynamicType.cardTitleFont()
        nameLabel.adjustsFontForContentSizeCategory = true
        nameLabel.textColor = BearyColors.ink
        nameLabel.numberOfLines = 0
        countLabel.font = BearyDynamicType.captionFont()
        countLabel.adjustsFontForContentSizeCategory = true
        countLabel.textColor = BearyColors.gray
        countLabel.numberOfLines = 0
        let labels = UIStackView(arrangedSubviews: [nameLabel, countLabel])
        labels.axis = .vertical
        labels.spacing = BearySpace.xs
        let identity = UIStackView(arrangedSubviews: [initial, labels])
        identity.alignment = .center
        identity.spacing = BearySpace.md
        identity.translatesAutoresizingMaskIntoConstraints = false
        identity.isUserInteractionEnabled = false
        identity.accessibilityElementsHidden = true
        openButton.addSubview(identity)
        NSLayoutConstraint.activate([
            initial.widthAnchor.constraint(equalToConstant: Self.avatarDiameter),
            initial.heightAnchor.constraint(equalToConstant: Self.avatarDiameter),
            identity.leadingAnchor.constraint(equalTo: openButton.leadingAnchor),
            identity.trailingAnchor.constraint(equalTo: openButton.trailingAnchor),
            identity.topAnchor.constraint(equalTo: openButton.topAnchor),
            identity.bottomAnchor.constraint(equalTo: openButton.bottomAnchor),
        ])
        deck.translatesAutoresizingMaskIntoConstraints = false
        deck.onOpen = { [weak self] in self?.openPerson() }
        let row = UIStackView(arrangedSubviews: [openButton, deck])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = BearySpace.md
        row.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(row)
        rowStack = row
        let width = deck.widthAnchor.constraint(equalToConstant: BearyPersonPaperDeck.width(for: 3))
        width.priority = .defaultHigh
        deckWidth = width
        let height = deck.heightAnchor.constraint(equalToConstant: BearyPersonPaperDeck.deckHeight)
        deckHeight = height
        let top = row.topAnchor.constraint(equalTo: contentView.topAnchor, constant: BearySpace.md)
        let bottom = row.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -BearySpace.md)
        rowTop = top
        rowBottom = bottom
        NSLayoutConstraint.activate([
            width,
            height,
            openButton.heightAnchor.constraint(greaterThanOrEqualToConstant: Self.avatarDiameter),
            top,
            bottom,
            row.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: BearySpace.lg),
            row.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -BearySpace.lg),
        ])
    }

    required init?(coder: NSCoder) { nil }

    /// This opt-in is called only by the Review root excerpt, not the full list.
    func useReviewShelf(width: CGFloat, contentSizeCategory: UIContentSizeCategory) {
        reviewShelfWidth = width
        deck.useReviewStrip()
        deckHeight?.constant = BearyPersonPaperDeck.reviewStripHeight
        rowTop?.constant = BearySpace.xs
        rowBottom?.constant = -BearySpace.xs
        nameLabel.lineBreakMode = .byCharWrapping
        initial.font = BearyDynamicType.titleBoldFont()
        initial.minimumScaleFactor = 0.5
        initial.layer.cornerRadius = 0
        let size = Self.avatarDiameter
        let chip = UIBezierPath()
        chip.move(to: CGPoint(x: size * 0.13, y: size * 0.10))
        chip.addQuadCurve(to: CGPoint(x: size * 0.66, y: size * 0.03), controlPoint: CGPoint(x: size * 0.43, y: size * 0.07))
        chip.addQuadCurve(to: CGPoint(x: size * 0.96, y: size * 0.42), controlPoint: CGPoint(x: size * 0.88, y: size * 0.10))
        chip.addQuadCurve(to: CGPoint(x: size * 0.82, y: size * 0.88), controlPoint: CGPoint(x: size, y: size * 0.74))
        chip.addQuadCurve(to: CGPoint(x: size * 0.23, y: size * 0.97), controlPoint: CGPoint(x: size * 0.54, y: size * 0.94))
        chip.addQuadCurve(to: CGPoint(x: size * 0.03, y: size * 0.40), controlPoint: CGPoint(x: size * 0.05, y: size * 0.82))
        chip.addQuadCurve(to: CGPoint(x: size * 0.13, y: size * 0.10), controlPoint: CGPoint(x: 0, y: size * 0.20))
        chip.close()
        let mask = CAShapeLayer()
        mask.frame = CGRect(x: 0, y: 0, width: size, height: size)
        mask.path = chip.cgPath
        initial.layer.mask = mask

        // At accessibility sizes a logical person row can grow vertically,
        // without squeezing its identity to make space for photos.
        reviewShelfVertical = contentSizeCategory.isAccessibilityCategory || width < 300
        if reviewShelfVertical, let row = rowStack {
            // UIStackView collapses a hidden arranged view along its axis.
            // A nonrequired deck height lets a no-photo row collapse cleanly.
            deckHeight?.isActive = false
            deckHeight?.priority = UILayoutPriority(999)
            deckHeight?.isActive = true
            row.axis = .vertical
            row.alignment = .trailing
            openButton.widthAnchor.constraint(equalTo: row.widthAnchor).isActive = true
        }
    }

    private static func reviewInitial(for name: String) -> String {
        let letter = name.drop(while: { $0 == "@" }).prefix(1)
        return String(letter.isEmpty ? name.prefix(1) : letter)
    }

    private static func reviewChipColor(for id: String) -> UIColor {
        let index = id.utf8.reduce(0) { ($0 + Int($1)) % 3 }
        return UIColor { traits in
            let dark = traits.userInterfaceStyle == .dark
            switch index {
            case 0: return dark ? UIColor(red: 24 / 255, green: 39 / 255, blue: 35 / 255, alpha: 1)
                : UIColor(red: 214 / 255, green: 226 / 255, blue: 222 / 255, alpha: 1)
            case 1: return dark ? UIColor(red: 47 / 255, green: 35 / 255, blue: 25 / 255, alpha: 1)
                : UIColor(red: 236 / 255, green: 224 / 255, blue: 212 / 255, alpha: 1)
            default: return dark ? UIColor(red: 34 / 255, green: 35 / 255, blue: 43 / 255, alpha: 1)
                : UIColor(red: 224 / 255, green: 224 / 255, blue: 230 / 255, alpha: 1)
            }
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        revokePhotos()
        representedPersonID = nil
        onOpen = nil
    }

    func revokePhotos() {
        binding = UUID()
        proofIsCurrent = nil
        portrait.image = nil
        if let name = nameLabel.text {
            initial.text = reviewShelfWidth != nil ? Self.reviewInitial(for: name) : String(name.prefix(1))
        }
        if representedPersonID?.hasPrefix("mention.") == true {
            initial.text = nil
            nameLabel.text = nil
            countLabel.text = nil
            openButton.accessibilityLabel = nil
            openButton.accessibilityValue = nil
            onOpen = nil
        }
        deck.revoke()
        deck.onPageChange = nil
        deck.isHidden = true
        accessibilityElements = [openButton]
    }

    func validateVisibleProof() {
        if proofIsCurrent?() != true { revokePhotos() }
    }

    func configure(person: BearyPerson, countText: String,
                   photoRefs: [BearyFacePhotoRef], initialPhoto: BearyFacePhotoRef?,
                   proof: BearyPeopleStore.Exposure?, isCurrent: @escaping () -> Bool, avatar: UIImage?,
                   onOpen: @escaping () -> Void, onPage: @escaping (BearyFacePhotoRef) -> Void) {
        revokePhotos()
        representedPersonID = person.id
        self.onOpen = onOpen
        initial.text = String(person.name.prefix(1))
        nameLabel.text = person.name
        if reviewShelfWidth != nil {
            initial.text = Self.reviewInitial(for: person.name)
            nameLabel.text = person.name.hasPrefix("@") ? person.name : "@" + person.name
            initial.backgroundColor = Self.reviewChipColor(for: person.id)
        }
        countLabel.text = countText
        countLabel.isHidden = countText.isEmpty
        openButton.accessibilityLabel = person.name
        openButton.accessibilityValue = countText.isEmpty ? nil : countText
        guard let proof, isCurrent() else { return }
        let refs = Array(photoRefs.prefix(3).filter { proof.allowed.contains($0) })
        proofIsCurrent = isCurrent
        portrait.image = avatar
        if avatar != nil { initial.text = nil }
        guard !refs.isEmpty else { return }
        let token = binding
        if let width = reviewShelfWidth {
            let contentWidth = max(0, width - 2 * BearySpace.lg)
            let available = reviewShelfVertical ? contentWidth : max(Self.avatarDiameter, contentWidth - BearySpace.md - 124)
            deckWidth?.constant = min(available, BearyPersonPaperDeck.reviewWidth(for: refs.count))
        } else {
            deckWidth?.constant = BearyPersonPaperDeck.width(for: refs.count)
        }
        deck.configure(refs, initial: initialPhoto)
        deck.isHidden = false
        accessibilityElements = [openButton, deck]
        deck.onPageChange = { [weak self] ref in
            guard let self, self.binding == token, isCurrent(), proof.allowed.contains(ref) else { return }
            onPage(ref)
        }
        let width = BearyPersonPaperDeck.deckHeight * UIScreen.main.scale
        for ref in refs {
            guard proof.allowed.contains(ref), let url = BearyImageURLs.imageURL(key: ref.imageKey, thumb: true) else { continue }
            Self.imageQueue.async { [weak self] in
                guard proof.scope.isCurrent(), proof.allowed.contains(ref) else { return }
                let image = BearyImageLoader.shared.cachedImageIncludingDisk(url: url, downsampleToWidth: width)
                guard proof.scope.isCurrent() else { return }
                DispatchQueue.main.async {
                    guard let self, self.binding == token, self.representedPersonID == person.id,
                          isCurrent(), proof.allowed.contains(ref), self.deck.refs.contains(ref) else { return }
                    if let image { self.deck.applyImage(image, to: ref) }
                }
            }
        }
    }

    @objc private func openPerson() { onOpen?() }
}

final class BearyPeopleListViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    weak var reviewOwner: BearyProfileViewController?

    override func accessibilityPerformEscape() -> Bool {
        guard navigationController?.topViewController === self else { return false }
        dismiss(animated: BearyMotion.animated(true))
        return true
    }
    private let tableView = UITableView(frame: .zero, style: .plain)
    private var people: [BearyPerson] = []
    private var unnamed: [BearyFaceGroup] = []
    private struct RowProjection {
        let person: BearyPerson
        let mentionsCount: Int
        let latestMentionAt: Int
        let photoRefs: [BearyFacePhotoRef]
        let avatar: UIImage?
    }
    private struct ProjectionKey: Equatable {
        let stamp: BearyPeopleStore.PresentationStamp?
        let people: [BearyPerson]
    }
    private var projectionKey: ProjectionKey?
    private var publishedStamp: BearyPeopleStore.PresentationStamp?
    private var rowsByPersonID: [String: RowProjection] = [:]
    private var projectionGeneration = 0
    private var photoPositions: [String: BearyFacePhotoRef] = [:]
    private var exposure: BearyPeopleStore.Exposure?
    private let recognitionScanOwner = UUID()
    private var recognitionScanScope: BearyPeopleStore.ExposureScope?

    deinit {
        BearyFaceScanner.cancel(owner: recognitionScanOwner)
        NotificationCenter.default.removeObserver(self, name: .bearyPeopleExposureDidChange, object: nil)
        NotificationCenter.default.removeObserver(self, name: .bearyPeopleGroupsDidChange, object: nil)
        NotificationCenter.default.removeObserver(self, name: UIApplication.willResignActiveNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: UIApplication.didBecomeActiveNotification, object: nil)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        BearyReviewPaper.apply(to: self)
        title = NSLocalizedString("people.title", comment: "")
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .add, target: self, action: #selector(addPersonTapped))
        // 全屏呈现无下滑关闭：左上玻璃圆关闭钮（无它进了出不来）。
        let closeButton = BearyButton.closeButton()
        closeButton.addAction(UIAction { [weak self] _ in self?.dismiss(animated: true) }, for: .touchUpInside)
        navigationItem.leftBarButtonItem = UIBarButtonItem(customView: closeButton)
        tableView.backgroundColor = BearyReviewPaper.page
        BearyReviewPaper.keepTopClear(tableView)
        tableView.separatorStyle = .none
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(BearyPersonListCell.self, forCellReuseIdentifier: BearyPersonListCell.reuseID)
        tableView.rowHeight = UITableView.automaticDimension
        tableView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(tableView)
        BearyReviewPaper.center(tableView, in: view)
        NotificationCenter.default.addObserver(self, selector: #selector(exposureChanged),
            name: .bearyPeopleExposureDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(groupsChanged),
            name: .bearyPeopleGroupsDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(stopRecognitionVisit),
            name: UIApplication.willResignActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(exposureChanged),
            name: UIApplication.didBecomeActiveNotification, object: nil)
        reload()
    }

    @objc private func exposureChanged() { reload() }
    @objc private func groupsChanged() { refresh() }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        reload()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopRecognitionVisit()
    }

    @objc private func stopRecognitionVisit() {
        recognitionScanScope = nil
        BearyFaceScanner.cancel(owner: recognitionScanOwner)
    }

    /// 只刷数据与表格，不触发扫描。扫描完成回调只能调它：
    /// scanIfEnabled 在拒绝/扫描中时同步回调 completion，
    /// 回调若再调 reload 会 reload→scan→completion→reload 无限递归栈溢出（154 真机闪退）。
    private func refresh() {
        let proof = BearyPeopleStore.currentExposure()
        let rawPeople = BearyPeopleStore.displayedPeople(in: proof)
        if navigationItem.rightBarButtonItems?.count == 2, undoScope == nil || undoScope != proof?.scope {
            undoScope = nil
            navigationItem.rightBarButtonItems = navigationItem.rightBarButtonItems.map { Array($0.prefix(1)) }
        }
        let stamp = proof.flatMap { BearyPeopleStore.PresentationStamp(exposure: $0) }
        let key = ProjectionKey(stamp: stamp, people: rawPeople)
        // viewDidLoad/viewWillAppear and a no-work face scan can report the
        // same generation more than once. No new scan, no row flash.
        if projectionKey == key, stamp?.isCurrentForPresentation() != false { return }

        projectionGeneration += 1
        let generation = projectionGeneration
        projectionKey = key
        publishedStamp = nil
        rowsByPersonID.removeAll()
        unnamed.removeAll()
        // Immediately revoke old screens while the next snapshot is computed.
        tableView.visibleCells.compactMap { $0 as? BearyPersonListCell }.forEach { $0.revokePhotos() }
        let priorScope = exposure?.scope
        exposure = proof
        if priorScope?.accountId != proof?.scope.accountId || priorScope?.authEpoch != proof?.scope.authEpoch
            || priorScope?.sessionGeneration != proof?.scope.sessionGeneration {
            photoPositions.removeAll()
        }
        people = rawPeople.filter { !$0.isDerived }.sorted { $0.createdAt > $1.createdAt }
        tableView.reloadData()
        guard let proof, let stamp else { return }

        BearyPeopleStore.presentationQueue.async { [weak self] in
            let abandon = { [weak self] in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.projectionGeneration == generation, self.projectionKey == key else { return }
                    self.projectionKey = nil
                    self.reload()
                }
            }
            guard stamp.isFullyCurrent() else { abandon(); return }
            let portraits = BearyPeopleStore.detailGroupProjection(in: proof)?.portraits
            let visibleGroups = portraits?.visible ?? []
            let unnamed = visibleGroups.filter { $0.personId == nil && !$0.ignored }
            let named = portraits?.named ?? []
            var projected: [RowProjection] = []
            for person in rawPeople {
                guard stamp.isCurrentForPresentation() else { abandon(); return }
                let content = BearyPeopleStore.personPresentation(of: person, in: proof,
                    groups: named, portraits: portraits, recognition: stamp.recognition, photoLimit: 3)
                projected.append(RowProjection(person: person, mentionsCount: content.mentions.count,
                    latestMentionAt: content.mentions.first?.createdAt ?? person.createdAt,
                    photoRefs: content.photoRefs, avatar: content.avatar))
            }
            projected.sort { $0.latestMentionAt > $1.latestMentionAt }
            guard stamp.isFullyCurrent() else { abandon(); return }
            let result = projected
            DispatchQueue.main.async { [weak self] in
                guard let self, self.projectionGeneration == generation, self.projectionKey == key else { return }
                guard self.exposure?.scope == proof.scope, stamp.isFullyCurrent(),
                      BearyPeopleStore.displayedPeople(in: proof) == rawPeople else { abandon(); return }
                self.publishedStamp = stamp
                self.people = result.map { $0.person }
                self.rowsByPersonID = Dictionary(result.map { ($0.person.id, $0) },
                                                 uniquingKeysWith: { first, _ in first })
                self.unnamed = unnamed
                self.tableView.reloadData()
            }
        }
    }

    private func reload() {
        refresh()
        guard let exposure else {
            stopRecognitionVisit()
            BearyPeopleStore.requestExposure()
            return
        }
        guard exposure.sourceVerified, recognitionScanScope != exposure.scope else { return }
        recognitionScanScope = exposure.scope
        let started = BearyFaceScanner.scanIfEnabled(exposure: exposure, owner: recognitionScanOwner, mayContinue: { [weak self] in
            guard let self else { return false }
            return UIApplication.shared.applicationState == .active
                && self.viewIfLoaded?.window != nil
                && self.navigationController?.topViewController === self
                && !self.isBeingDismissed
        }) { [weak self] in self?.refresh() }
        if !started { recognitionScanScope = nil }
    }

    @objc private func addPersonTapped() {
        guard let edit = BearyPeopleStore.Edit(exposure) else { return }
        promptName(title: NSLocalizedString("people.add.title", comment: "")) { [weak self] name in
            guard let name, BearyPeopleStore.addPerson(name: name, edit: edit) != nil else { return }
            self?.reload()
        }
    }

    func promptName(title: String, done: @escaping (String?) -> Void) {
        let alert = UIAlertController(title: title, message: nil, preferredStyle: .alert)
        alert.addTextField { $0.placeholder = NSLocalizedString("people.name.placeholder", comment: "") }
        alert.addAction(UIAlertAction(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel) { _ in done(nil) })
        alert.addAction(UIAlertAction(title: NSLocalizedString("common.done", comment: ""), style: .default) { _ in
            done(alert.textFields?.first?.text?.trimmingCharacters(in: .whitespaces))
        })
        present(alert, animated: true)
    }

    func numberOfSections(in tableView: UITableView) -> Int { 2 }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch section {
        case 0: return unnamed.count
        case 1:
            if !people.isEmpty { return people.count }
            // A proved unnamed group is content, not the no-people empty row.
            // Pending exposure must not briefly invent a verified empty list.
            return unnamed.isEmpty && publishedStamp?.isCurrentForPresentation() == true ? 1 : 0
        default: return 0
        }
    }

    private func openPerson(id: String) {
        guard let navigation = navigationController, navigation.topViewController === self,
              !isBeingDismissed, !navigation.isBeingDismissed,
              navigation.transitionCoordinator == nil,
              let person = people.first(where: { $0.id == id }) else { return }
        guard let exposure, exposure.scope.isCurrent(), BearyPeopleStore.displayedPeople(in: exposure).contains(person) else { return }
        let detail = BearyPersonDetailViewController(person: person)
        detail.reviewOwner = reviewOwner
        navigation.pushViewController(detail, animated: BearyMotion.animated(true))
    }

    func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        (cell as? BearyPersonListCell)?.validateVisibleProof()
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if indexPath.section == 1, people.indices.contains(indexPath.row),
           let row = tableView.dequeueReusableCell(withIdentifier: BearyPersonListCell.reuseID, for: indexPath) as? BearyPersonListCell {
            let person = people[indexPath.row]
            let proof = exposure
            let stamp = publishedStamp
            let generation = projectionGeneration
            let isCurrent = { [weak self] () -> Bool in
                guard let self, let proof, let stamp,
                      self.exposure?.scope == proof.scope,
                      self.publishedStamp == stamp, self.projectionGeneration == generation,
                      self.rowsByPersonID[person.id]?.person == person,
                      stamp.isCurrentForPresentation() else { return false }
                return true
            }
            let projected = isCurrent() ? rowsByPersonID[person.id] : nil
            if proof?.scope.isCurrentInProcess() != true || (person.isDerived && projected == nil) { row.revokePhotos(); return UITableViewCell() }
            let countText = projected.map { row in
                row.mentionsCount == 0
                    ? ""
                    : NSString.localizedStringWithFormat(NSLocalizedString("people.mentions_format", comment: "") as NSString, row.mentionsCount) as String
            } ?? "" // projection pending: do not invent a zero count
            let refs = projected?.photoRefs ?? []
            row.configure(person: person, countText: countText, photoRefs: refs,
                          initialPhoto: photoPositions[person.id], proof: proof, isCurrent: isCurrent, avatar: projected?.avatar,
                          onOpen: { [weak self] in self?.openPerson(id: person.id) },
                          onPage: { [weak self] ref in self?.photoPositions[person.id] = ref })
            return row
        }
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        cell.backgroundColor = BearyReviewPaper.page
        cell.textLabel?.font = BearyDynamicType.secondaryFont()
        cell.textLabel?.adjustsFontForContentSizeCategory = true
        cell.textLabel?.textColor = BearyColors.ink
        cell.detailTextLabel?.font = BearyDynamicType.captionFont()
        cell.detailTextLabel?.adjustsFontForContentSizeCategory = true
        cell.detailTextLabel?.textColor = BearyColors.gray
        switch indexPath.section {
        case 0:
            guard let exposure, exposure.scope.isCurrent(), unnamed.indices.contains(indexPath.row) else { return cell }
            let group = unnamed[indexPath.row]
            cell.textLabel?.text = NSLocalizedString("people.unnamed.title", comment: "")
            cell.detailTextLabel?.text = NSString.localizedStringWithFormat(
                NSLocalizedString("people.unnamed.photos_format", comment: "") as NSString, group.photos.count) as String
            cell.accessoryType = .disclosureIndicator
            let proof = exposure
            if let ref = group.photos.first, proof.allows(ref),
               let url = BearyImageURLs.imageURL(key: ref.imageKey, thumb: true) {
                let generation = BearyPeopleStore.currentGroupsGeneration
                let revision = BearyPeopleStore.currentGroupsRevision
                DispatchQueue.global(qos: .utility).async { [weak self, weak cell] in
                    guard proof.allows(ref) else { return }
                    let image = BearyImageLoader.shared.cachedImageIncludingDisk(url: url, downsampleToWidth: 120)
                    DispatchQueue.main.async {
                        guard let self, let cell, proof.allows(ref), BearyPeopleStore.photoRecognitionOn,
                              generation == BearyPeopleStore.currentGroupsGeneration,
                              revision == BearyPeopleStore.currentGroupsRevision,
                              self.unnamed.contains(where: { $0.id == group.id && $0.photos.contains(ref) }) else { return }
                        cell.imageView?.image = image
                        cell.setNeedsLayout()
                    }
                }
            }
        case 1:
            cell.textLabel?.text = NSLocalizedString("people.empty", comment: "")
            cell.selectionStyle = .none
        default:
            cell.selectionStyle = .none
        }
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if indexPath.section == 0 {
            guard let proof = exposure, proof.scope.isCurrent(), unnamed.indices.contains(indexPath.row) else { return }
            let group = unnamed[indexPath.row]
            let generation = BearyPeopleStore.currentGroupsGeneration
            guard let edit = BearyPeopleStore.Edit(proof) else { return }
            promptName(title: NSLocalizedString("people.unnamed.name_title", comment: "")) { [weak self] name in
                guard let name = name, !name.isEmpty, proof.scope.isCurrent(),
                      BearyPeopleStore.photoRecognitionOn, generation == BearyPeopleStore.currentGroupsGeneration,
                      group.photos.contains(where: { proof.allows($0) }) else { return }
                let revision = BearyPeopleStore.currentGroupsRevision
                var groups = BearyPeopleStore.groups()
                guard let idx = groups.firstIndex(where: { $0.id == group.id && !$0.ignored
                    && $0.personId == nil && $0.photos.contains(where: { proof.allows($0) }) }) else { return }
                let wasExisting = BearyPeopleStore.people().contains { $0.name == name }
                guard let person = BearyPeopleStore.addPerson(name: name, edit: edit) else { return }
                groups[idx].personId = person.id
                BearyPeopleStore.saveGroups(groups, expectedRevision: revision, generation: generation,
                                            exposure: proof.scope) { ok in
                    if !ok, !wasExisting {
                        BearyPeopleStore.rollbackUnusedNewPerson(person, generation: generation, edit: edit)
                    }
                    self?.refresh()
                }
            }
        } else if indexPath.section == 1, people.indices.contains(indexPath.row) {
            openPerson(id: people[indexPath.row].id)
        }
    }

    private var undoScope: BearyPeopleStore.ExposureScope?
    private func offerUndo(person: BearyPerson, receipt: BearyPeopleStore.Receipt) {
        let scope = receipt.edit.scope
        guard let add = navigationItem.rightBarButtonItems?.first else { return }
        undoScope = scope
        let action = UIAction(title: NSLocalizedString("common.undo", comment: "")) { [weak self] _ in
            guard let self, self.undoScope == scope, scope.isCurrent(),
                  BearyPeopleStore.undoHide(person, receipt: receipt) else {
                self?.undoScope = nil
                self?.refresh()
                return
            }
            self.undoScope = nil
            self.refresh()
            BearyBroadcast.post(name: .bearyPeopleExposureDidChange)
        }
        navigationItem.rightBarButtonItems = [add, UIBarButtonItem(title: action.title, image: nil, primaryAction: action, menu: nil)]
    }

    func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        if indexPath.section == 0 {
            guard let proof = exposure, proof.scope.isCurrent(), unnamed.indices.contains(indexPath.row) else { return nil }
            let group = unnamed[indexPath.row]
            let generation = BearyPeopleStore.currentGroupsGeneration
            let ignore = UIContextualAction(style: .normal, title: NSLocalizedString("people.group.ignore", comment: "")) { [weak self] _, _, done in
                guard proof.scope.isCurrent(), BearyPeopleStore.photoRecognitionOn,
                      generation == BearyPeopleStore.currentGroupsGeneration else { done(false); return }
                let revision = BearyPeopleStore.currentGroupsRevision
                var groups = BearyPeopleStore.groups()
                guard let idx = groups.firstIndex(where: { $0.id == group.id && !$0.ignored
                    && $0.photos.contains(where: { proof.allows($0) }) }) else { done(false); return }
                groups[idx].ignored = true
                BearyPeopleStore.saveGroups(groups, expectedRevision: revision, generation: generation,
                                            exposure: proof.scope) { ok in
                    if ok { self?.refresh() }
                    done(ok)
                }
            }
            return UISwipeActionsConfiguration(actions: [ignore])
        }
        if indexPath.section == 1, people.indices.contains(indexPath.row), let edit = BearyPeopleStore.Edit(exposure) {
            let person = people[indexPath.row]
            let delete = UIContextualAction(style: .destructive, title: NSLocalizedString("people.delete", comment: "")) { [weak self] _, _, done in
                guard let self, self.exposure?.scope == edit.scope,
                      let receipt = BearyPeopleStore.hide(person, edit: edit) else { done(false); return }
                self.offerUndo(person: person, receipt: receipt)
                self.refresh()
                done(true)
            }
            return UISwipeActionsConfiguration(actions: [delete])
        }
        return nil
    }
}

// MARK: - 人物档案

final class BearyPersonDetailViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    private typealias AvatarStamp = BearyPeopleStore.PresentationStamp
    private struct AvatarEdit {
        let stamp: AvatarStamp
        let personID: String
        let origin: BearyPeopleStore.Edit
        let expected: BearyPersonAvatar?
        var ticket: BearyLocalClearDurableState.LocalMutationTicket { origin.identity.clear }
    }
    private var undoAvatar: (edit: AvatarEdit, value: BearyPersonAvatar?)?
    private var avatarRequest = BearyAvatarRequest()
    private var avatarLoad: Progress?
    private weak var avatarPicker: PHPickerViewController?
    private var picking: (edit: AvatarEdit, token: UUID)?

    weak var reviewOwner: BearyProfileViewController?
    weak var reviewViewer: BearyEntryImageViewerViewController?
    private(set) var reviewBook: BearyReviewPeoplePages?
    private weak var reviewStrip: UIScrollView?

    func withdrawReviewPrints() {
        guard reviewBook != nil else { return }
        reviewBook = nil
        reviewStrip?.accessibilityElementsHidden = true
        reviewStrip?.isHidden = true
        for case let image as UIImageView in reviewStrip?.subviews ?? [] {
            image.image = nil
            image.subviews.forEach { $0.removeFromSuperview() }
        }
    }

    func reviewPhotosChanged() {
        guard isViewLoaded, reviewOwner != nil else { return }
        presentationIdentity = nil
        refreshExposure()
    }

    func acceptsReviewPrint(_ id: BearyProfilePhotoID, stamp: BearyPeopleStore.PresentationStamp) -> Bool {
        let ref = BearyFacePhotoRef(entryId: id.entryId, imageKey: id.imageKey)
        guard let owner = reviewOwner, let book = reviewBook, owner.photoSourceIsCurrent,
              book.revision == owner.reviewPhotoRevision, owner.reviewIndex?.offsets[id] != nil,
              book.pages.index(of: id) != nil, book.links.contains(ref) else { return false }
        return currentTarget && presentationStamp == stamp && stamp.isCurrentForPresentation()
            && exposure?.allowed.contains(ref) == true
    }

    private var person: BearyPerson
    private var groupProjection: BearyPeopleStore.DetailGroupProjection?
    private var presentationStamp: BearyPeopleStore.PresentationStamp?
    private var pendingStamp: BearyPeopleStore.PresentationStamp?
    /// Birthdays/reminders do not affect the mention corpus or photo authority.
    private struct PresentationIdentity: Equatable {
        let id: String
        let name: String
        init(_ person: BearyPerson) { id = person.id; name = person.name }
    }
    private var currentTarget = false
    private var presentationIdentity: PresentationIdentity?
    private var presentationGeneration = 0
    private var cachedPresentation: BearyPeopleStore.PersonPresentation?
    private var groups: [BearyFaceGroup] {
        guard presentationStamp?.isCurrentForPresentation() == true else { return [] }
        return groupProjection?.groups ?? []
    }
    private var canMergeGroups: Bool {
        exposure?.scope.isCurrent() == true && groupProjection?.canMerge == true
    }
    private var hasPublishedContent: Bool {
        presentationStamp?.isCurrentForPresentation() == true && cachedPresentation != nil
    }
    private var canRenderMerge: Bool {
        hasPublishedContent && groupProjection?.canMerge == true
    }
    private var exposure: BearyPeopleStore.Exposure?
    private let tableView = UITableView(frame: .zero, style: .plain)
    private let bookmarkSourceOwner: BearyBookmarkProjection.Owner
    private var bookmarkPresentationProjection: BearyBookmarkProjection?
    private var bookmarkPresentationObservation: BearyBookmarkStore.Observation?

    private func canDisplayBookmark(_ projection: BearyBookmarkProjection) -> Bool {
        guard let stamp = presentationStamp, stamp.isCurrentForPresentation() else { return false }
        let scope = stamp.scope
        return bookmarkSourceOwner == projection.owner
            && bookmarkSourceOwner == BearyBookmarkStore.currentOwner()
            && scope.accountId == bookmarkSourceOwner.accountId
            && scope.authEpoch == bookmarkSourceOwner.authEpoch
    }

    init(person: BearyPerson) {
        self.person = person
        self.bookmarkSourceOwner = BearyBookmarkStore.currentOwner()
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    private var mentions: [Entry] {
        guard presentationStamp?.isCurrentForPresentation() == true else { return [] }
        return cachedPresentation?.mentions ?? []
    }
    deinit {
        NotificationCenter.default.removeObserver(self, name: .bearyPeopleExposureDidChange, object: nil)
        NotificationCenter.default.removeObserver(self, name: .bearyPeopleGroupsDidChange, object: nil)
    }

    @objc private func refreshExposure() {
        let proof = BearyPeopleStore.currentExposure()
        let stamp = proof.flatMap { BearyPeopleStore.PresentationStamp(exposure: $0) }
        if let picking, picking.edit.stamp != stamp || picking.edit.personID != person.id || !picking.edit.origin.active {
            cancelAvatarRequest()
        }
        if undoAvatar?.edit.stamp != stamp || undoAvatar?.edit.personID != person.id ||
            undoAvatar?.edit.origin.active != true { undoAvatar = nil }
        var validTarget = bookmarkSourceOwner == BearyBookmarkStore.currentOwner()
        let current = validTarget ? BearyPeopleStore.displayedPeople(in: proof).first { $0.id == person.id } : nil
        validTarget = current != nil
        title = current?.name
        if let current { person = current }
        else if proof != nil, navigationController?.topViewController === self {
            navigationController?.popViewController(animated: false)
        }
        if !validTarget { cancelAvatarRequest(); undoAvatar = nil }
        currentTarget = validTarget
        let target = person
        let identity = PresentationIdentity(target)
        if validTarget, let stamp, stamp.isCurrentForPresentation(), presentationIdentity == identity,
           pendingStamp == stamp || presentationStamp == stamp { return }
        reviewViewer?.retireProfilePages()
        reviewViewer = nil
        reviewBook = nil
        reviewOwner?.reviewPeopleDetail = self
        presentationGeneration += 1
        let generation = presentationGeneration
        pendingStamp = validTarget ? stamp : nil
        presentationIdentity = identity
        presentationStamp = nil
        cachedPresentation = nil
        groupProjection = nil
        exposure = proof
        // Revoke rendered content before scheduling the worker, not on its return.
        for cell in tableView.visibleCells { (cell.accessoryView as? UIImageView)?.image = nil }
        tableView.reloadData()
        guard validTarget, let proof, let stamp else {
            BearyPeopleStore.requestExposure()
            return
        }
        let paper = reviewOwner?.photoSourceIsCurrent == true ? reviewOwner?.reviewIndex : nil
        let ownerRevision = reviewOwner?.reviewPhotoRevision
        BearyPeopleStore.presentationQueue.async { [weak self] in
            let abandon = { [weak self] in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.presentationGeneration == generation, self.pendingStamp == stamp else { return }
                    // Failed/stale workers clear only their own pending slot.
                    self.pendingStamp = nil
                    self.refreshExposure()
                }
            }
            guard stamp.isFullyCurrent() else { abandon(); return }
            let groupProjection = BearyPeopleStore.detailGroupProjection(in: proof, personId: target.id)
            let scan = BearyReviewScanRevision(generation: stamp.groupsGeneration, revision: stamp.groupsRevision)
            if let groupProjection, !scan.accepts(groupProjection.generation, groupProjection.revision) {
                abandon()
                return
            }
            let content = BearyPeopleStore.personPresentation(of: target, in: proof,
                groups: groupProjection?.groups ?? [], portraits: groupProjection?.portraits,
                recognition: stamp.recognition, keepOccurrences: paper != nil)
            let book = paper.map { BearyReviewPeoplePages(revision: $0.revision, items: $0.items,
                                                         permitted: content.photoRefs) }
            guard stamp.isFullyCurrent() else { abandon(); return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.presentationGeneration == generation, self.pendingStamp == stamp else { return }
                guard self.exposure?.scope == proof.scope,
                      PresentationIdentity(self.person) == identity,
                      stamp.isFullyCurrent(), BearyPeopleStore.displayedPeople(in: proof).contains(target)
                else { abandon(); return }
                self.pendingStamp = nil
                self.presentationStamp = stamp
                self.cachedPresentation = content
                self.reviewBook = self.reviewOwner?.reviewPhotoRevision == ownerRevision
                    && self.reviewOwner?.photoSourceIsCurrent == true ? book : nil
                self.groupProjection = groupProjection
                self.tableView.reloadData()
            }
        }
    }
    private var photoRefs: [BearyFacePhotoRef] {
        guard reviewOwner == nil || reviewBook != nil,
              presentationStamp?.isCurrentForPresentation() == true else { return [] }
        return cachedPresentation?.photoRefs ?? []
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        BearyReviewPaper.apply(to: self)
        title = nil
        bookmarkPresentationProjection = BearyBookmarkStore.currentProjection()
        bookmarkPresentationObservation = BearyBookmarkStore.Observation { [weak self] projection in
            guard let self else { return }
            self.bookmarkPresentationProjection = projection
            for cell in self.tableView.visibleCells {
                guard let marker = cell.accessoryView as? BearyBookmarkMarkerView else { continue }
                if self.canDisplayBookmark(projection) { marker.refresh(projection) }
                else { marker.clearBinding() }
                marker.updateAccessibilityValue(on: cell)
            }
        }
        tableView.backgroundColor = BearyReviewPaper.page
        BearyReviewPaper.keepTopClear(tableView)
        tableView.separatorStyle = .none
        tableView.dataSource = self
        tableView.delegate = self
        tableView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(tableView)
        BearyReviewPaper.center(tableView, in: view)
        NotificationCenter.default.addObserver(self, selector: #selector(refreshExposure),
            name: .bearyPeopleExposureDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(refreshExposure),
            name: .bearyPeopleGroupsDidChange, object: nil)
        refreshExposure()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refreshExposure()
    }

    func numberOfSections(in tableView: UITableView) -> Int { 5 }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch section {
        case 0: return !currentTarget || (person.isDerived && !hasPublishedContent) ? 0 : 1
        case 4: return !currentTarget || (person.isDerived && !hasPublishedContent) ? 0 : 2
        case 1: return hasPublishedContent ? 1 : 0
        case 2: return hasPublishedContent ? mentions.count : 0
        default: return hasPublishedContent ? (groups.isEmpty ? 1 : 3) : 0
        }
    }

    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        guard hasPublishedContent else { return nil }
        switch section {
        case 1: return NSLocalizedString("people.detail.photos", comment: "")
        case 2: return mentions.isEmpty ? nil : NSLocalizedString("people.detail.timeline", comment: "")
        default: return nil
        }
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        cell.backgroundColor = BearyReviewPaper.page
        cell.textLabel?.font = BearyDynamicType.secondaryFont()
        cell.textLabel?.adjustsFontForContentSizeCategory = true
        cell.textLabel?.textColor = BearyColors.ink
        cell.detailTextLabel?.font = BearyDynamicType.captionFont()
        cell.detailTextLabel?.adjustsFontForContentSizeCategory = true
        cell.detailTextLabel?.textColor = BearyColors.gray
        cell.selectionStyle = .none
        if person.isDerived && !hasPublishedContent { return cell }
        if indexPath.section != 0, !hasPublishedContent, indexPath.section != 4 { return cell }
        switch (indexPath.section, indexPath.row) {
        case (0, 0):
            cell.textLabel?.text = person.name
            cell.textLabel?.font = BearyDynamicType.titleBoldFont()
            cell.textLabel?.numberOfLines = 0
            cell.detailTextLabel?.numberOfLines = 0
            if hasPublishedContent {
                cell.selectionStyle = .default
                cell.accessibilityTraits.insert(.button)
                cell.accessibilityHint = NSLocalizedString("editprofile.change_avatar_accessibility", comment: "")
                if let avatar = cachedPresentation?.avatar {
                    let portrait = UIImageView(frame: CGRect(x: 0, y: 0, width: 40, height: 40))
                    portrait.layer.cornerRadius = portrait.bounds.height / 2
                    portrait.clipsToBounds = true
                    portrait.contentMode = .scaleAspectFill
                    portrait.image = avatar
                    cell.accessoryView = portrait
                }
                cell.detailTextLabel?.text = mentions.first.map {
                    String(format: NSLocalizedString("people.detail.last_mention_format", comment: ""),
                           Self.dateText($0.createdAt))
                }
            }
        case (4, 0):
            cell.textLabel?.text = NSLocalizedString("people.birthday.title", comment: "")
            if let m = person.birthdayMonth, let d = person.birthdayDay,
               let birthdayText = BearyLanguageResolver.monthDayText(month: m, day: d) {
                cell.detailTextLabel?.text = birthdayText
            } else {
                cell.detailTextLabel?.text = NSLocalizedString("people.birthday.unset", comment: "")
            }
            cell.accessoryType = .disclosureIndicator
            cell.selectionStyle = .default
        case (4, 1):
            cell.textLabel?.text = NSLocalizedString("people.birthday.reminder", comment: "")
            let toggle = UISwitch()
            toggle.isOn = person.reminderOn
            toggle.addTarget(self, action: #selector(reminderToggled(_:)), for: .valueChanged)
            cell.accessoryView = toggle
        case (1, _):
            if photoRefs.isEmpty {
                cell.textLabel?.text = NSLocalizedString("people.detail.no_photos", comment: "")
            } else {
                let count = UILabel()
                count.text = NSString.localizedStringWithFormat(
                    NSLocalizedString("people.detail.photos_format", comment: "") as NSString, photoRefs.count) as String
                count.numberOfLines = 0
                count.font = BearyDynamicType.captionFont()
                count.adjustsFontForContentSizeCategory = true
                count.textColor = BearyColors.gray
                let strip = makePhotoStrip()
                let stack = UIStackView(arrangedSubviews: [strip, count])
                stack.axis = .vertical
                stack.spacing = BearySpace.sm
                stack.translatesAutoresizingMaskIntoConstraints = false
                cell.contentView.addSubview(stack)
                cell.isAccessibilityElement = false
                NSLayoutConstraint.activate([
                    strip.heightAnchor.constraint(equalToConstant: Self.printHeight).bearyPriority998(),
                    stack.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: BearySpace.sm),
                    stack.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -BearySpace.lg),
                    stack.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor, constant: BearySpace.lg),
                    stack.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor, constant: -BearySpace.lg),
                ])
            }
        case (2, _):
            let currentMentions = mentions
            if currentMentions.indices.contains(indexPath.row) {
                let entry = currentMentions[indexPath.row]
                guard entry.isContentExposable else { return cell }
                cell.textLabel?.font = BearyDynamicType.captionFont()
                cell.textLabel?.textColor = BearyColors.gray
                if let time = entry.createdAt {
                    cell.textLabel?.text = BearyLocalizedDate.yearMonthDayString(
                        from: Date(millisecondsSince1970: time), timeZone: entry.diaryCalendar.timeZone)
                }
                cell.detailTextLabel?.font = BearyDynamicType.reviewExcerptTitleFont()
                cell.detailTextLabel?.textColor = BearyColors.ink
                cell.detailTextLabel?.text = entry.title?.isEmpty == false ? entry.title : entry.content
                cell.detailTextLabel?.numberOfLines = traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? 0 : 3
                if reviewOwner != nil {
                    cell.accessibilityIdentifier = entry.id
                    cell.accessibilityTraits.insert(.button)
                    cell.selectionStyle = .default
                }
                let marker = BearyBookmarkMarkerView(frame: .zero)
                if let projection = bookmarkPresentationProjection,
                   canDisplayBookmark(projection) {
                    marker.bind(entryId: entry.id, projection: projection)
                }
                marker.updateAccessibilityValue(on: cell)
                cell.accessoryView = marker
            }
        case (3, 0) where groups.isEmpty:
            cell.textLabel?.text = NSLocalizedString("people.group.none", comment: "")
        case (3, 0):
            cell.textLabel?.text = NSLocalizedString("people.group.merge", comment: "")
            if canRenderMerge {
                cell.selectionStyle = .default
            } else {
                cell.textLabel?.textColor = BearyColors.gray
                cell.accessibilityTraits.insert(.notEnabled)
            }
        case (3, 1):
            cell.textLabel?.text = NSLocalizedString("people.group.split", comment: "")
            cell.selectionStyle = .default
        default:
            cell.textLabel?.text = NSLocalizedString("people.group.not_this_person", comment: "")
            cell.selectionStyle = .default
        }
        return cell
    }

    private static let printHeight: CGFloat = 132
    private static let printWidth: CGFloat = 108

    func tableView(_ tableView: UITableView, willDisplayHeaderView view: UIView, forSection section: Int) {
        guard let header = view as? UITableViewHeaderFooterView else { return }
        var background = UIBackgroundConfiguration.clear()
        background.backgroundColor = BearyReviewPaper.page
        header.backgroundConfiguration = background
        header.textLabel?.textColor = BearyColors.ink
        header.textLabel?.font = BearyDynamicType.sectionTitleFont()
    }

    private func makePhotoStrip() -> UIView {
        let scroll = UIScrollView()
        scroll.showsHorizontalScrollIndicator = false
        var x: CGFloat = 0
        let revision = reviewBook?.revision
        if revision != nil { reviewStrip = scroll }
        var occurrences = BearyReviewPeoplePages.Ordinals()
        for (position, ref) in photoRefs.prefix(12).enumerated() {
            let id = occurrences.next(ref)
            let imageView = UIImageView()
            imageView.contentMode = .scaleAspectFill
            imageView.clipsToBounds = true
            imageView.layer.cornerRadius = BearyCorners.small
            imageView.backgroundColor = BearyColors.surface2
            imageView.frame = CGRect(x: x, y: 0, width: Self.printWidth, height: Self.printHeight)
            scroll.addSubview(imageView)
            if let proof = exposure, let stamp = presentationStamp,
               stamp.isCurrentForPresentation(), proof.allowed.contains(ref),
               let url = BearyImageURLs.imageURL(key: ref.imageKey, thumb: true) {
                let generation = presentationGeneration
                DispatchQueue.global(qos: .utility).async { [weak self, weak imageView] in
                    guard stamp.isFullyCurrent(), proof.allowed.contains(ref),
                          let image = BearyImageLoader.shared.cachedImageIncludingDisk(url: url, downsampleToWidth: 240),
                          stamp.isFullyCurrent() else { return }
                    DispatchQueue.main.async {
                        guard let self, let imageView, self.presentationGeneration == generation,
                              self.presentationStamp == stamp, stamp.isCurrentForPresentation(),
                              self.cachedPresentation?.photoRefs.indices.contains(position) == true,
                              self.cachedPresentation?.photoRefs[position] == ref,
                              self.reviewBook?.revision == revision else { return }
                        let mayOpen = self.acceptsReviewPrint(id, stamp: stamp)
                        guard revision == nil || mayOpen else { return }
                        imageView.image = image
                        let mayEdit = proof.ownedPhotos.contains(ref)
                        guard mayOpen || mayEdit else { return }
                        let button = UIButton(type: .custom)
                        button.frame = imageView.bounds
                        let editLabel = NSLocalizedString("editprofile.change_avatar_accessibility", comment: "")
                        button.accessibilityLabel = mayOpen
                            ? String(format: NSLocalizedString("detail.image_counter_accessibility", comment: ""),
                                     position + 1, self.photoRefs.count) : editLabel
                        if mayOpen && mayEdit {
                            button.menu = UIMenu(children: [UIAction(title: editLabel) { [weak self] _ in
                                self?.confirmAvatar(ref, stamp: stamp)
                            }])
                            button.accessibilityCustomActions = [UIAccessibilityCustomAction(name: editLabel) { [weak self] _ in
                                guard let self, stamp.isFullyCurrent() else { return false }
                                self.confirmAvatar(ref, stamp: stamp)
                                return true
                            }]
                        }
                        button.addAction(UIAction { [weak self, weak imageView] _ in
                            guard let self, let imageView, stamp.isFullyCurrent(),
                                  self.reviewBook?.revision == revision else { return }
                            if mayOpen { self.openReviewPrint(id, imageView: imageView, stamp: stamp) }
                            else { self.confirmAvatar(ref, stamp: stamp) }
                        }, for: .touchUpInside)
                        imageView.isUserInteractionEnabled = true
                        imageView.addSubview(button)
                    }
                }
            }
            x += Self.printWidth + BearySpace.xs
        }
        scroll.contentSize = CGSize(width: max(0, x - BearySpace.xs), height: Self.printHeight)
        return scroll
    }

    @objc private func reminderToggled(_ sender: UISwitch) {
        if person.isDerived {
            sender.setOn(false, animated: false)
            confirmManualProfile()
            return
        }
        guard bookmarkSourceOwner == BearyBookmarkStore.currentOwner(), exposure?.scope.isCurrent() == true,
              let edit = BearyPeopleStore.Edit(exposure) else { sender.isOn = person.reminderOn; return }
        var changed = person
        changed.reminderOn = sender.isOn
        guard BearyPeopleStore.updatePerson(changed, replacing: person, edit: edit) else {
            sender.isOn = person.reminderOn
            return
        }
        person = changed
    }

    func tableView(_ tableView: UITableView, willSelectRowAt indexPath: IndexPath) -> IndexPath? {
        if indexPath.section == 3, indexPath.row == 0, !canMergeGroups { return nil }
        return indexPath
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if indexPath.section == 0, indexPath.row == 0 {
            if let cell = tableView.cellForRow(at: indexPath) { showAvatarOptions(from: cell) }
        } else if indexPath.section == 2 {
            let current = mentions
            guard current.indices.contains(indexPath.row), let id = current[indexPath.row].id,
                  let cell = tableView.cellForRow(at: indexPath), cell.accessibilityIdentifier == id,
                  let owner = reviewOwner, let stamp = presentationStamp, stamp.isFullyCurrent(),
                  let proof = owner.liveLeafExposure, proof.scope == stamp.scope,
                  let row = proof.entries.first(where: { $0.id == id && $0.isContentExposable }),
                  current[indexPath.row].isContentExposable, stamp.isFullyCurrent(),
                  navigationController?.topViewController === self, presentedViewController == nil else { return }
            owner.onOpenEntry?(row)
        } else if indexPath.section == 4, indexPath.row == 0 {
            if person.isDerived { confirmManualProfile() } else { pickBirthday() }
        } else if indexPath.section == 3, !groups.isEmpty {
            switch indexPath.row {
            case 0:
                guard canMergeGroups else { return }
                mergeGroups()
            case 1: splitGroups()
            default: removeFirstPhotoFromGroups()
            }
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if isMovingFromParent || isBeingDismissed || navigationController?.isBeingDismissed == true {
            cancelAvatarRequest()
            undoAvatar = nil
        }
    }

    private func cancelAvatarRequest() {
        avatarRequest.cancel()
        avatarLoad?.cancel()
        avatarLoad = nil
        picking = nil
        avatarPicker?.dismiss(animated: false)
        avatarPicker = nil
    }

    private func accepts(_ edit: AvatarEdit) -> Bool {
        hasPublishedContent && currentTarget && presentationStamp == edit.stamp
            && person.id == edit.personID && edit.stamp.isFullyCurrent()
            && bookmarkSourceOwner == BearyBookmarkStore.currentOwner()
            && navigationController?.topViewController === self && !isMovingFromParent && !isBeingDismissed
            && edit.origin.active && edit.origin.revision == BearyPeopleStore.currentPeopleNameRevision
            && BearyLocalClearDurableState.acceptsLocalMutation(edit.ticket)
    }

    private func beginAvatarEdit() -> AvatarEdit? {
        guard let stamp = presentationStamp, let origin = BearyPeopleStore.Edit(exposure),
              origin.scope == stamp.scope, stamp.isFullyCurrent() else { return nil }
        let previous: BearyPersonAvatar?
        do { previous = try BearyPeopleStore.previousAvatar(person: person, scope: origin.scope) }
        catch { avatarFailure(); return nil }
        let edit = AvatarEdit(stamp: stamp, personID: person.id, origin: origin, expected: previous)
        guard accepts(edit) else { return nil }
        cancelAvatarRequest()
        return edit
    }

    private func showAvatarOptions(from anchor: UIView) {
        guard let edit = beginAvatarEdit() else { return }
        let sheet = UIAlertController(title: NSLocalizedString("editprofile.change_avatar_accessibility", comment: ""),
                                      message: nil, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: NSLocalizedString("books.cover_custom_photo_pick", comment: ""),
                                      style: .default) { [weak self] _ in
            guard let self, self.accepts(edit) else { return }
            var configuration = PHPickerConfiguration()
            configuration.selectionLimit = 1
            configuration.filter = .images
            let picker = PHPickerViewController(configuration: configuration)
            picker.delegate = self
            self.avatarPicker = picker
            self.picking = (edit, self.avatarRequest.begin())
            self.present(picker, animated: true)
        })
        if let undoAvatar, accepts(undoAvatar.edit) {
            sheet.addAction(UIAlertAction(title: NSLocalizedString("common.undo", comment: ""), style: .default) { [weak self] _ in
                self?.applyAvatar(undoAvatar.value, edit: undoAvatar.edit, undo: true)
            })
        }
        sheet.addAction(UIAlertAction(title: NSLocalizedString("editprofile.default_avatar", comment: ""),
                                      style: .destructive) { [weak self] _ in
            self?.applyAvatar(.neutral, edit: edit)
        })
        sheet.addAction(UIAlertAction(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel))
        sheet.popoverPresentationController?.sourceView = anchor
        sheet.popoverPresentationController?.sourceRect = anchor.bounds
        present(sheet, animated: true)
    }

    private func confirmAvatar(_ ref: BearyFacePhotoRef, stamp: AvatarStamp) {
        guard let edit = beginAvatarEdit(), stamp == edit.stamp, photoRefs.contains(ref),
              exposure?.ownedPhotos.contains(ref) == true else { return }
        let groupID = groups.first { $0.photos.contains(ref) }?.id
        let alert = UIAlertController(title: NSLocalizedString("editprofile.change_avatar_accessibility", comment: ""),
                                      message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel))
        alert.addAction(UIAlertAction(title: NSLocalizedString("common.done", comment: ""), style: .default) { [weak self] _ in
            guard let self, self.photoRefs.contains(ref) else { return }
            self.applyAvatar(.selection(ref, for: self.person, groupID: groupID), edit: edit)
        })
        present(alert, animated: true)
    }

    private func avatarFailure() {
        guard presentedViewController == nil else { return }
        let alert = UIAlertController(title: NSLocalizedString("editprofile.avatar_save_failed", comment: ""),
                                      message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: NSLocalizedString("common.done", comment: ""), style: .default))
        present(alert, animated: true)
    }

    private func applyAvatar(_ value: BearyPersonAvatar?, edit: AvatarEdit, undo: Bool = false) {
        guard accepts(edit), let proof = exposure, let content = cachedPresentation else { return }
        let previous = edit.expected
        guard previous != value else { return }
        guard BearyPeopleStore.editAvatar(value, replacing: previous, person: person, in: proof, stamp: edit.stamp,
                  content: content, portraits: groupProjection?.portraits, edit: edit.origin) else { avatarFailure(); return }
        undoAvatar = nil
        if !undo, let stamp = AvatarStamp(exposure: proof),
           BearyPeopleStore.authorized(previous, for: person, proof: proof, mentions: content.mentions,
                                       portraits: groupProjection?.portraits) {
            undoAvatar = (AvatarEdit(stamp: stamp, personID: person.id, origin: edit.origin, expected: value), previous)
        }
        BearyBroadcast.post(name: .bearyPeopleExposureDidChange)
    }

    /// Birthdays and notification titles require an explicitly retained profile.
    private func confirmManualProfile() {
        guard let edit = BearyPeopleStore.Edit(exposure) else { return }
        guard let stamp = presentationStamp, stamp.isFullyCurrent() else { return }
        let alert = UIAlertController(title: NSLocalizedString("people.add.title", comment: ""),
                                      message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel))
        alert.addAction(UIAlertAction(title: NSLocalizedString("common.done", comment: ""), style: .default) { [weak self] _ in
            guard let self, self.presentationStamp == stamp, stamp.isFullyCurrent(),
                  BearyPeopleStore.displayedPeople(in: self.exposure).contains(self.person),
                  let saved = BearyPeopleStore.addPerson(name: self.person.name, edit: edit, retaining: self.person) else { return }
            self.person = saved
            self.refreshExposure()
            BearyBroadcast.post(name: .bearyPeopleExposureDidChange)
        })
        present(alert, animated: true)
    }

    private func pickBirthday() {
        guard let edit = BearyPeopleStore.Edit(exposure) else { return }
        guard bookmarkSourceOwner == BearyBookmarkStore.currentOwner(),
              let scope = exposure?.scope, scope.isCurrent() else { return }
        let picker = UIDatePicker()
        picker.datePickerMode = .date
        picker.preferredDatePickerStyle = .wheels
        let alert = UIAlertController(title: NSLocalizedString("people.birthday.title", comment: ""),
                                      message: Array(repeating: "", count: 9).joined(separator: "\n"), preferredStyle: .actionSheet)
        picker.frame = CGRect(x: 0, y: 44, width: alert.view.bounds.width - 16, height: 180)
        alert.view.addSubview(picker)
        alert.addAction(UIAlertAction(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel))
        alert.addAction(UIAlertAction(title: NSLocalizedString("common.done", comment: ""), style: .default) { [weak self] _ in
            guard let self, scope.isCurrent(), self.exposure?.scope == scope,
                  BearyPeopleStore.people().contains(self.person) else { return }
            let comps = Calendar.current.dateComponents([.year, .month, .day], from: picker.date)
            var changed = self.person
            changed.birthdayYear = comps.year
            changed.birthdayMonth = comps.month
            changed.birthdayDay = comps.day
            guard BearyPeopleStore.updatePerson(changed, replacing: self.person, edit: edit) else { return }
            self.person = changed
            self.tableView.reloadData()
        })
        if let pop = alert.popoverPresentationController {
            pop.sourceView = view
            pop.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 0, height: 0)
        }
        present(alert, animated: true)
    }

    private func mergeGroups() {
        guard canMergeGroups, let projection = groupProjection, let proof = exposure,
              proof.scope.isCurrent(), projection.canMerge else { return }
        let generation = projection.generation
        let revision = projection.revision
        var all = BearyPeopleStore.groups()
        let mine = BearyPeopleExposurePolicy.mergeableGroups(all, personId: person.id, allowed: proof.allowed)
        guard projection.canMerge, proof.scope.isCurrent(), mine.count > 1, let first = mine.first else { return }
        var merged = first
        for group in mine.dropFirst() {
            for photo in group.photos where !merged.photos.contains(photo) { merged.photos.append(photo) }
        }
        let mergedIds = Set(mine.map { $0.id })
        all.removeAll { mergedIds.contains($0.id) }
        all.append(merged)
        BearyPeopleStore.saveGroups(all, expectedRevision: revision, generation: generation,
                                    exposure: proof.scope)
    }

    private func splitGroups() {
        guard let proof = exposure, proof.scope.isCurrent(), BearyPeopleStore.photoRecognitionOn else { return }
        let generation = BearyPeopleStore.currentGroupsGeneration
        let revision = BearyPeopleStore.currentGroupsRevision
        var all = BearyPeopleStore.groups()
        let mine = all.filter { $0.personId == person.id && !$0.ignored
            && !$0.photos.isEmpty && $0.photos.allSatisfy { proof.allowed.contains($0) } }
        let splitIds = Set(mine.map { $0.id })
        all.removeAll { splitIds.contains($0.id) }
        for group in mine {
            for photo in group.photos {
                all.append(BearyPeopleExposurePolicy.splitGroup(group, photo: photo, id: UUID().uuidString))
            }
        }
        BearyPeopleStore.saveGroups(all, expectedRevision: revision, generation: generation,
                                    exposure: proof.scope)
    }

    private func removeFirstPhotoFromGroups() {
        guard let proof = exposure, proof.scope.isCurrent(), BearyPeopleStore.photoRecognitionOn else { return }
        let generation = BearyPeopleStore.currentGroupsGeneration
        let revision = BearyPeopleStore.currentGroupsRevision
        var all = BearyPeopleStore.groups()
        guard let idx = all.firstIndex(where: { $0.personId == person.id && !$0.ignored
            && $0.photos.contains(where: { proof.allowed.contains($0) }) }),
              let photoIndex = all[idx].photos.firstIndex(where: { proof.allowed.contains($0) }) else { return }
        let removed = all[idx].photos.remove(at: photoIndex)
        all[idx].featureData = nil
        all[idx].featureSource = nil
        all.append(BearyFaceGroup(id: UUID().uuidString, personId: nil,
                                  photos: [removed], featureData: nil, ignored: false))
        BearyPeopleStore.saveGroups(all, expectedRevision: revision, generation: generation,
                                    exposure: proof.scope)
    }

    static func dateText(_ millis: Int?) -> String {
        guard let millis = millis else { return "" }
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(millis) / 1000))
    }
}

extension BearyPersonDetailViewController: PHPickerViewControllerDelegate {
    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        guard avatarPicker === picker, let request = picking else { return }
        avatarPicker = nil
        guard accepts(request.edit), let provider = results.first?.itemProvider else {
            cancelAvatarRequest()
            return
        }
        let type = UTType.image.identifier
        guard provider.hasItemConformingToTypeIdentifier(type) else { cancelAvatarRequest(); return }
        avatarLoad = provider.loadFileRepresentation(forTypeIdentifier: type) { [weak self] url, error in
            // The provider owns the URL and removes it on return. Never copy the source.
            let data = error == nil ? url.flatMap(BearyPickedPortrait.jpeg) : nil
            DispatchQueue.main.async {
                guard let self, self.avatarRequest.consume(request.token) else { return }
                self.avatarLoad = nil
                self.picking = nil
                guard self.accepts(request.edit) else { return }
                guard let data else { self.avatarFailure(); return }
                let anchor = self.person.isDerived ? self.mentions.first?.id : nil
                self.applyAvatar(.picked(data, anchor: anchor), edit: request.edit)
            }
        }
    }
}
