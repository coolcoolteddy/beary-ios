import Foundation

// ===== WebDAV 旧 dav-<uuid> id 映射：只剩读侧 =====
//
// WebDAV／Dropbox 同步路已于 #3931 删除，写侧（notePublished／
// noteCloudId／davId 生成／localDavEntries）全仓零调用，已随
// 2026-12-20 收口第5项删除；实现并入 BearyPlaceholderIdMap
// 参数化核心（前缀 dav-、文件 webdav_id_map.json，契约见
// BearyLANIdMap.swift 头注释），本文件只留读侧门面。
//
// 保留理由：旧 dav 副本可能还挂在本地／对端拉取结果里，拉取点
// （BearyEntrySyncRoad 三处）靠 resolved* 把已有云端 id 的 dav
// 副本归一到云端 id，防与云端副本重复。
// 退役条件：确认存量设备本地归档与 webdav_id_map.json 里已无
// dav- 条目（或最低支持版本越过最后一个带 WebDAV 写侧的版本、
// 且该版本用户已完成一轮 iCloud／LAN 对账）后，连同拉取点三处
// resolved* 调用与本文件一并删除。

enum BearyWebDAVIdMap {

    private static let core = BearyPlaceholderIdMap(prefix: "dav-", fileName: "webdav_id_map.json")

    /// 拉到的某篇：它的 dav id 已有云端 id 即改写成云端 id；没映射即原样过。
    static func resolvedEntry(_ entry: Entry, accountId: Int) -> Entry {
        core.resolvedEntry(entry, accountId: accountId)
    }

    /// 整页同款：拉取后、合并前调，旧 dav 副本合到云端 id 上，不重复。
    static func resolvedEntries(_ entries: [Entry], accountId: Int) -> [Entry] {
        core.resolvedEntries(entries, accountId: accountId)
    }

    /// 回收站同款（TrashItem.id 是 var）。
    static func resolvedTrashItems(_ items: [TrashItem], accountId: Int) -> [TrashItem] {
        core.resolvedTrashItems(items, accountId: accountId)
    }
}
