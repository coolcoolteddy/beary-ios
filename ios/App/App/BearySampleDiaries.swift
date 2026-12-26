import Foundation
import UIKit

/// 默认示例日记（新手教程，feature/sample-diaries）。
///
/// 只在第一次打开、且本地游客桶（−1）一篇日记都没有时出现，老用户不受影响。
/// 3 篇日期错开在首次打开当天／前一天／前两天，时间线上自然排开。
/// 播种完就是普通本地日记：不打示例标记、不进统计／同步另册、不走一键清空，
/// 要删走正常删除进回收站；局域网同步按普通本地日记走。
/// SessionManager and UI stay in the app target. The shared store also
/// builds in BearyCoreTests so the installation path can run on fixtures.
enum BearySampleDiaries {

    /// 只跑一次的标记：置位后不再播种；示例删掉后也不再重建。
    static let seededKey = BearyEntrySyncStore.sampleSeededKey

    /// 游客本地桶 id（编辑器／草稿同款：未登录时 currentUser?.id ?? -1）。
    static let guestAccountId = -1

    /// 第二篇配图的本地 key 前缀：bundle: 后跟 main bundle 里的图片名。
    /// 卡片／详情／九宫格／灯箱渲染处遇此前缀直接读 bundle 图，不走服务端 URL。
    static let bundleImagePrefix = "bundle:"
    static let bundleImageKey = "bundle:sample-diary-photo"

    /// bundle 图缓存：松散 jpg 直读无系统缓存，滚动反复调用不重复读盘解码。
    private static var bundledImageCache: [String: UIImage] = [:]

    /// bundle: key → 本地图；非此前缀返回 nil。
    static func bundledImage(forKey key: String) -> UIImage? {
        guard key.hasPrefix(bundleImagePrefix) else { return nil }
        let name = String(key.dropFirst(bundleImagePrefix.count))
        guard !name.isEmpty, !name.contains("/") else { return nil }
        if let cached = bundledImageCache[name] { return cached }
        var image = UIImage(named: name)
        if image == nil {
            // 图是 bundle 根目录的松散 jpg（非 asset catalog）：named 查不到时
            // 按文件名直读兜底，不让示例图因查找口径恒空。
            let resource = name.hasSuffix(".jpg") ? String(name.dropLast(4)) : name
            if let url = Bundle.main.url(forResource: resource, withExtension: "jpg") {
                image = UIImage(contentsOfFile: url.path)
            }
        }
        if let image = image { bundledImageCache[name] = image }
        return image
    }

    // Capture the actual owner and archive before leaving the caller.
    // Even a refused or retired attempt must resume the timeline load.
    static func ensureSeededIfNeeded(completion: @escaping () -> Void) {
        guard !UserDefaults.standard.bool(forKey: seededKey),
              SessionManager.shared.isConfirmedLocalGuest else { completion(); return }
        seed(force: false) { _ in completion() }
    }

    static func devSeedSamples(completion: @escaping (Bool) -> Void) {
        seed(force: true, completion: completion)
    }

    private static func seed(force: Bool, completion: @escaping (Bool) -> Void) {
        guard let owner = BearyDiaryLock.MutationIdentity(),
              force || owner.accountId == guestAccountId,
              let source = BearyEntrySyncStore.RowSnapshot.capture(),
              let samples = makeSamples() else { completion(false); return }
        BearyEntrySync.shared.runDiaryDiskWriteResult(accountId: owner.accountId,
            work: { () -> Int? in
                BearyLocalClearDurableState.withLocalMutation(owner.clear) {
                    BearyEntrySyncStore.commitSamples(accountId: owner.accountId, samples: samples,
                        force: force, source: source, authorized: {
                            owner.active && (force || !UserDefaults.standard.bool(forKey: seededKey))
                        })
                } ?? nil
            }, completion: { result in
                DispatchQueue.main.async {
                    guard let publication = result ?? nil,
                          BearyEntrySyncStore.finishSampleSeed(owner.clear, authorized: {
                              source.current(at: publication) && owner.active
                          }) else { completion(false); return }
                    completion(true)
                }
            })
    }

    private static func makeSamples() -> [Entry]? {
        let now = Date()
        let calendar = Calendar.current
        let tzName = TimeZone.current.identifier
        let specs: [(id: String, daysAgo: Int, titleKey: String, bodyKey: String, tagsKey: String?, images: [String]?, locationKey: String?)] = [
            ("sample-1", 0, "sample.1.title", "sample.1.body", nil, nil, nil),
            ("sample-2", 1, "sample.2.title", "sample.2.body", "sample.2.tags", [bundleImageKey], "sample.2.location"),
            ("sample-3", 2, "sample.3.title", "sample.3.body", "sample.3.tags", nil, nil),
        ]
        var samples: [Entry] = []
        for spec in specs {
            guard let day = calendar.date(byAdding: .day, value: -spec.daysAgo, to: now) else { return nil }
            let ms = Int(day.timeIntervalSince1970 * 1000)
            // 标签／地点／作者名同样走 catalog（i18n-guard：新增行中文一律进 xcstrings，
            // 标签以 | 分隔存一条 key、按 | 拆回数组）。
            let tags = spec.tagsKey.map { NSLocalizedString($0, comment: "").split(separator: "|").map(String.init) }
            let locationName = spec.locationKey.map { NSLocalizedString($0, comment: "") }
            guard let entry = makeEntry(
                id: spec.id,
                authorName: NSLocalizedString("sample.author.name", comment: ""),
                title: NSLocalizedString(spec.titleKey, comment: ""),
                body: NSLocalizedString(spec.bodyKey, comment: ""),
                createdAtMs: ms,
                tzName: tzName,
                tags: tags,
                images: spec.images,
                locationName: locationName
            ) else { return nil }
            samples.append(entry)
        }
        return samples
    }

    /// 开发者模式清理：只删 sample-1/2/3，真日记不动；置已播种
    /// 标记防下次启动自动重播。返回实际删掉的篇数。
    @discardableResult
    static func devClearSamples() -> Int {
        // Retire queued seeds even if there is no file to remove.
        BearyPeoplePublicationFence.shared.begin()
        defer { BearyPeoplePublicationFence.shared.end() }
        var removed = 0
        for id in Entry.sampleEntryIds.sorted() {
            if BearyEntrySyncStore.removeEntry(accountId: guestAccountId, entryId: id) {
                removed += 1
            }
        }
        UserDefaults.standard.set(true, forKey: seededKey)
        return removed
    }

    /// 本地 −1 桶里的日记（按创建时间倒序）；无日记时返回空数组。
    static func localGuestEntries() -> [Entry] {
        let all = BearyEntrySyncStore.loadReadableEntries(accountId: guestAccountId) ?? []
        return all.sorted { ($0.createdAt ?? 0) > ($1.createdAt ?? 0) }
    }

    /// 用服务端同款 snake_case 解码造一篇示例（字段缺失即 nil，与旧行同款）。
    /// is_mine: true——示例篇就是本人的日记，作者判定（isMine／authorId）与
    /// 正常自有日记走同一套门，删除／编辑／回应都不另开特例。
    private static func makeEntry(
        id: String,
        authorName: String,
        title: String,
        body: String,
        createdAtMs: Int,
        tzName: String,
        tags: [String]?,
        images: [String]?,
        locationName: String?
    ) -> Entry? {
        var dict: [String: Any] = [
            "id": id,
            "author_id": guestAccountId,
            "author_name": authorName,
            "title": title,
            "content": body,
            "created_at": createdAtMs,
            "publish_at": createdAtMs,
            "tz_name": tzName,
            "visibility": "private",
            "is_mine": true,
        ]
        if let tags = tags { dict["tags"] = tags }
        if let images = images { dict["images"] = images }
        if let locationName = locationName { dict["location_name"] = locationName }
        guard let data = try? JSONSerialization.data(withJSONObject: dict, options: []) else { return nil }
        return try? BearyJSON.decoder.decode(Entry.self, from: data)
    }
}
