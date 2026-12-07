import Foundation

// ===== 同步存储两份单测的共享 helper =====
//
// 原先 BearyEntrySyncStoreTests / BearyEntrySyncIncrementalTests
// 各写一份的 makeEntry / makeTrashItem /
// setUp-tearDown 清桶逻辑逐字相同，用参数化收掉。
// 只引用测试 target 已编的符号（Entry / TrashItem / 两个 Store），
// 不引测试 target 清单外的符号（见 #938 教训：新文件须进测试 target
// 文件清单，见 project.pbxproj 的 BearyCoreTests Sources）。

enum BearySyncTestHelpers {

    /// 造一篇测试日记：与两文件原先的 JSON 口径一致
    ///（snake_case 解码；content 缺省为 "test \(id)"，updatedAtMs／title／
    /// content 传了才写键／改正文，不传沿用旧口径）。
    static func makeEntry(id: String, createdAtMs: Int, updatedAtMs: Int? = nil, title: String? = nil, content: String? = nil) -> Entry {
        let updatedAtJSON = updatedAtMs.map { ", \"updated_at\": \($0)" } ?? ""
        let titleJSON = title.map { ", \"title\": \"\($0)\"" } ?? ""
        let body = content ?? "test \(id)"
        let json = """
        {"id": "\(id)", "created_at": \(createdAtMs), "content": "\(body)"\(updatedAtJSON)\(titleJSON)}
        """
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try! decoder.decode(Entry.self, from: Data(json.utf8))
    }

    /// 造一个回收站测试项：与 EntrySync 两份原先的构造一致。
    static func makeTrashItem(id: String, deletedAtMs: Int) -> TrashItem {
        TrashItem(id: id, content: "trash \(id)", createdAt: nil, publishAt: nil,
                  deletedAt: deletedAtMs, daysLeft: 30)
    }

    /// 清一个账号的日记同步桶与回收站同步桶（EntrySync 两份的 setUp-tearDown 原样）。
    static func purgeSyncStores(accountId: Int) {
        BearyEntrySyncStore.purgeAccount(accountId: accountId)
        BearyTrashSyncStore.purgeAccount(accountId: accountId)
    }
}
