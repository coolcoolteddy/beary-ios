import UIKit
import MapKit
import CoreLocation

// O-2 拆分：容器扇入：编辑／删除／恢复（自 BearyDiaryMapViewController.swift 纯搬移，零行为变化）

extension BearyDiaryMapViewController {

    /// C4 详情往返只传变化：编辑/可见性变化按 id 原地更新，不重拉网络。
    /// 只改标题/正文等非地点字段 → 只换模型里的条目、刷表（地点组键与
    /// 计数不动，地图视角与选中组接着用）；地点变了 → 本地重算地点组
    /// （不发网络，地理编码缓存复用、已缩过放的视角不抢）。只读返回不调本方法。
    func applyEditedEntry(_ entry: Entry) {
        // 移入暗格即摘行重组，地图不留暗格篇（2026-12-20 专家 S1 残留）。
        if entry.isArchived {
            if let entryId = entry.id { _ = removeDeletedEntry(entryId: entryId) }
            return
        }
        guard let entryId = entry.id,
              let index = allEntries.firstIndex(where: { $0.id == entryId }) else { return }
        let old = allEntries[index]
        applyEditedFields(to: &allEntries[index], from: entry)
        let updated = allEntries[index]
        // 审计 #30：位置行缓存以日记 id 为键，编辑后旧行文即失效——
        // 无论地点变没变都先清掉，否则列表行优先用缓存旧值、解析守卫
        // 又拦住新解析，旧行文被锁死到切组／切账号才清。
        selectedEntryDisplayLines.removeValue(forKey: entryId)
        let locationChanged = DiaryLocation(entry: old) != DiaryLocation(entry: updated)
        guard locationChanged else {
            patchEntryInGroups(entryId: entryId, updated: updated)
            tableView.reloadData()
            refreshListSheetSizing()
            return
        }
        regroupAndGeocode()
    }

    /// C4 删除按 id 退场：本地摘篇、重算地点组，不重拉网络。
    /// 乐观删除（本批 ①）：返回摘行前的原位供失败回滚；调用方忽略返回值时行为不变。
    @discardableResult
    func removeDeletedEntry(entryId: String) -> MapDeleteRemoval {
        guard let index = allEntries.firstIndex(where: { $0.id == entryId }) else { return MapDeleteRemoval(index: nil) }
        allEntries.removeAll { $0.id == entryId }
        regroupAndGeocode()
        return MapDeleteRemoval(index: index)
    }

    /// 乐观删除失败回滚（本批 ①）：按原位插回（已在时不动，防重复恢复），再重算地点组。
    func restoreDeletedEntry(_ entry: Entry, removal: MapDeleteRemoval) {
        guard let entryId = entry.id, let index = removal.index,
              !allEntries.contains(where: { $0.id == entryId }) else { return }
        allEntries.insert(entry.mapSafeProjection, at: min(index, allEntries.count))
        regroupAndGeocode()
    }

    /// 编辑回传字段拷贝（广场 applyEditedFields 同款 + 标题/地点/可见性档）：
    /// 标题与地点是地图列表的显示字段，必须跟上；其余未列字段沿用旧值，
    /// 不拿详情侧可能滞后的副本覆盖。
    func applyEditedFields(to target: inout Entry, from updated: Entry) {
        target.title = updated.title
        target.content = updated.content
        target.images = updated.images
        target.weather = updated.weather
        target.locationName = updated.locationName
        target.locationDistrict = updated.locationDistrict
        target.locationLatitude = updated.locationLatitude
        target.locationLongitude = updated.locationLongitude
        target.quoteId = updated.quoteId
        target.quote = updated.quote
        target.faceLocked = updated.faceLocked
        target.faceLockedAt = updated.faceLockedAt
        target.archived = updated.archived
        target.archivedAt = updated.archivedAt
        // 刚上锁：当场剥成安全投影，已渲染行不留原文（专家 S1 残留）。
        if target.isFaceLocked { target = target.mapSafeProjection }
        if let v = updated.publishedAt { target.publishedAt = v }
        if let v = updated.editDeadline { target.editDeadline = v }
        if let v = updated.isPublic { target.isPublic = v }
        if let v = updated.visibility { target.visibility = v }
    }

    /// 轻量分支：地点组键与计数不动时，只把更新后的条目换进各组快照
    /// （地点组/未定位组/暂时失败组/已选组皆为值拷贝，须逐组换）。
    func patchEntryInGroups(entryId: String, updated: Entry) {
        func patched(_ list: [BearyLocationMapGroup]) -> [BearyLocationMapGroup] {
            list.map { group in
                guard group.entries.contains(where: { $0.id == entryId }) else { return group }
                let entries = group.entries.map { $0.id == entryId ? updated : $0 }
                return BearyLocationMapGroup(id: group.id, key: group.key, entries: entries, isDistrictOnly: group.isDistrictOnly)
            }
        }
        groups = patched(groups)
        unlocatedGroups = patched(unlocatedGroups)
        transientFailedGroups = patched(transientFailedGroups)
        if let selected = selectedGroup {
            selectedGroup = patched([selected]).first
        }
    }
}
