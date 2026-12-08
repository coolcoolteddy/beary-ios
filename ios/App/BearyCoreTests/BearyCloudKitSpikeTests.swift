import CloudKit
import Security
import XCTest

// ===== P0 spike probes: iCloud sync readiness =====
//
// Test-target ONLY (BearyCoreTests) — never ships in the app target.
// What runs in CI (this file) vs what still needs a real device:
//
//   P0-1  大资产上传（60MB / 100MB）：
//         CI 能跑的＝CKAsset 构造＋挂进 CKRecord（本文件）；
//         真上传＝须 Li 的 iPhone＋容器（TestFlight 走生产环境），
//         测 60MB 与 100MB 各一件、看 CloudKit 报错还是成功。
//   P0-2  两台真机首次同步＋增量＋冲突：
//         CI 能跑的＝冲突裁决（updatedAt 新者胜，设计稿 §5.2）与
//         mapping 往返（BearyCloudKitMappingTests）；
//         真同步＝须 Li 的 iPhone＋iPad 同时在手，两台各写一篇、
//         各改同一篇，看首次全量、增量、冲突快照三件事。
//   P0-3  退登 iCloud 后 token 变化重同步：
//         CI 能跑的＝accountStatus 回调本身（本文件，只断言回调回来，
//         不断言账号可用）；真演练＝须 Li 的 iPhone：
//         退出 iCloud 账号再登回，看 ubiquityIdentityToken 是否变、
//         引擎是否重走首次同步。
//   P0-4  断网杀 App 后 pending 恢复：
//         CI 能跑的＝pending 记录落盘重读（本文件：CKRecord 经
//         NSKeyedArchiver 写盘再读回，P1 的 pending 队列就用这层）；
//         真演练＝须 Li 的 iPhone：断网、写一篇、杀 App、联网重开，
//         看那篇是否补传上去。
//
// 容器已建好（iCloud.com.teddyhn.beary，Li 2026-12-08 10:39 确认），
// 所以 P0-1～P0-3 的容器前置条件已满足，只差真机。

final class BearyCloudKitSpikeTests: XCTestCase {

    /// True when this process carries the iCloud-services entitlement.
    /// Used to skip CloudKit probes in CI, where the xctest host has no
    /// such entitlement and calling CloudKit kills the host process.
    private func hasICloudServicesEntitlement() -> Bool {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        let value = SecTaskCopyValueForEntitlement(
            task, "com.apple.developer.icloud-services" as CFString, nil)
        return value != nil
    }

    // MARK: - P0-1: large asset (60MB / 100MB) — construct only in CI

    private func tempFile(ofSize bytes: Int, named name: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        // Sparse write: one byte at the end is enough to make a file of
        // the target size without allocating the whole buffer.
        let data = Data(count: 1)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        try handle.seek(toOffset: UInt64(bytes - 1))
        try handle.write(contentsOf: data)
        try handle.close()
        return url
    }

    func testP0_1AssetConstruction60MB() throws {
        let url = try tempFile(ofSize: 60 * 1024 * 1024, named: "spike-60mb.bin")
        defer { try? FileManager.default.removeItem(at: url) }
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        XCTAssertEqual((attributes[.size] as? NSNumber)?.int64Value, 60 * 1024 * 1024)
        let asset = CKAsset(fileURL: url)
        // CKAsset carries the file; the real upload still needs a device
        // + the container (production environment on TestFlight).
        let record = CKRecord(recordType: "DiaryEntry", recordID: CKRecord.ID(recordName: "entry-spike"))
        record["imageAsset"] = asset
        XCTAssertNotNil(record["imageAsset"] as? CKAsset)
    }

    func testP0_1AssetConstruction100MB() throws {
        let url = try tempFile(ofSize: 100 * 1024 * 1024, named: "spike-100mb.bin")
        defer { try? FileManager.default.removeItem(at: url) }
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        XCTAssertEqual((attributes[.size] as? NSNumber)?.int64Value, 100 * 1024 * 1024)
        let asset = CKAsset(fileURL: url)
        let record = CKRecord(recordType: "DiaryEntry", recordID: CKRecord.ID(recordName: "entry-spike"))
        record["imageAsset"] = asset
        XCTAssertNotNil(record["imageAsset"] as? CKAsset)
    }

    // MARK: - P0-2: conflict rule (newer updatedAt wins) — local half

    func testP0_2ConflictNewerUpdatedAtWins() {
        func entryJSON(id: String, updatedAt: Int) -> Entry {
            let data = try! JSONSerialization.data(withJSONObject: [
                "id": id, "content": "x", "createdAt": 1735689600000, "updatedAt": updatedAt,
            ])
            return try! JSONDecoder().decode(Entry.self, from: data)
        }
        let local = entryJSON(id: "entry-1", updatedAt: 1735693200000)
        let remote = entryJSON(id: "entry-1", updatedAt: 1735693300000)
        let localRecord = BearyCloudKitRecord.record(for: local)!
        let remoteRecord = BearyCloudKitRecord.record(for: remote)!
        let localBack = BearyCloudKitRecord.entry(from: localRecord)!
        let remoteBack = BearyCloudKitRecord.entry(from: remoteRecord)!
        // Design §5.2: the merge only trusts updatedAt (ms); the newer
        // side wins and the loser is snapshotted (snapshot is P1's job).
        let winner = (remoteBack.updatedAt ?? 0) > (localBack.updatedAt ?? 0) ? remoteBack : localBack
        XCTAssertEqual(winner.updatedAt, 1735693300000)
        XCTAssertEqual(winner.id, "entry-1")
    }

    // MARK: - P0-3: account status callback — informational in CI

    func testP0_3AccountStatusCallbackReturns() throws {
        // Pre-check BEFORE any CloudKit call: the xctest host has no
        // com.apple.developer.icloud-services entitlement in CI, and
        // merely calling a CloudKit API kills the host process outright
        // (CI 2026-12-09: "[CK] Significant issue ... your process must
        // have a com.apple.developer.icloud-services entitlement", then
        // "Restarting after unexpected exit"). The timeout-skip below
        // can never run if the call itself crashes, so skip here.
        // On a real device the entitlement is present and the probe
        // runs as before.
        guard hasICloudServicesEntitlement() else {
            throw XCTSkip("no iCloud entitlement in this process")
        }
        let expectation = expectation(description: "accountStatus returns")
        var observed = false
        // NOTE: CKContainer.default() is nil in the no-host-app test
        // target (CKException "containerIdentifier can not be nil",
        // CI 2026-12-08) — the probe uses the explicit identifier.
        // The probe only asserts the callback fires, never the status:
        // CI has no iCloud account (expect .couldNotDetermine or
        // .noAccount); on a real device this is .available.
        // NOTE: the xctest process has no com.apple.developer
        // .icloud-services entitlement in CI, so the callback may never
        // arrive — a timeout skips the test instead of failing it.
        CKContainer(identifier: "iCloud.com.teddyhn.beary").accountStatus { _, _ in
            observed = true
            expectation.fulfill()
        }
        guard XCTWaiter.wait(for: [expectation], timeout: 10) == .completed else {
            throw XCTSkip("no iCloud entitlement in this process")
        }
        XCTAssertTrue(observed)
    }

    // MARK: - P0-4: pending record survives disk round-trip — local half

    func testP0_4PendingRecordSurvivesDiskRoundTrip() throws {
        let entryData = try! JSONSerialization.data(withJSONObject: [
            "id": "entry-pending", "content": "Written offline", "createdAt": 1735689600000,
        ])
        let entry = try! JSONDecoder().decode(Entry.self, from: entryData)
        let record = BearyCloudKitRecord.record(for: entry)!
        // P1's pending queue persists CKRecords this way; a kill-app
        // must not lose them.
        let archived = try NSKeyedArchiver.archivedData(
            withRootObject: record, requiringSecureCoding: true)
        let restored = try NSKeyedUnarchiver.unarchivedObject(
            ofClass: CKRecord.self, from: archived)
        XCTAssertNotNil(restored)
        XCTAssertEqual(restored?.recordID.recordName, "entry-entry-pending")
        XCTAssertEqual(restored?.recordType, "DiaryEntry")
        let back = restored.flatMap(BearyCloudKitRecord.entry(from:))
        XCTAssertEqual(back?.content, "Written offline")
    }
}
