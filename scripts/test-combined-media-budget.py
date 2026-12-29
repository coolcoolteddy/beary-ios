"""Production cache entry points with disposable files. --check only assembles Swift."""
from pathlib import Path
import subprocess
import sys
import tempfile

app = Path(__file__).resolve().parents[1] / 'ios/App/App'
image, live, clear = [(app / (name + '.swift')).read_text(encoding='utf8')
                      for name in ('BearyNativeImageLoading', 'BearyLivePhoto', 'BearyDraftStore')]


def section(text, start, end):
    i = text.index(start)
    return text[i:text.index(end, i)]


budget = section(image, 'enum BearyDiskCacheBudget {', '\n}') + '\n}\n'
write = section(image, '    private func writeDisk(', '    /// 内存键：账号隔离')
materialize = section(live, '    private func materialize(', '    func bind(')
for source in (image, live):
    assert 'BearyDiskCacheBudget.tracker' in source, 'separate disk budget trackers'
    assert 'diskCacheTracker.reset()' in source
assert 'swept.imageTotal + swept.liveTotal' in budget
assert 'generation == self.generation(for: bucket)' in write
assert 'authority' not in write and 'withLocalMutation' not in write
queued = image[image.index('let writeGeneration = self.generation(for: bucket)'):]
assert queued.index('Self.diskAndDecodeQueue.async') < queued.index('generation: writeGeneration)')
# This pre-existing path still reaches both persistent calls after a rejected cache write (B057).
assert (queued.index('generation: writeGeneration)') < queued.index('BearyCloudKitSync.cacheMediaData(data)')
        < queued.index('BearyOwnMediaStore.store('))
assert 'scheduleSweep(generation: request.generation)' in materialize
assert 'self.generation == stamp' in materialize
assert 'let bucket = BearyDiskCacheBudget.bucket' in live and 'static let bucket = "local"' in budget
assert 'static let totalCapBytes: Int64 = 200 * 1024 * 1024' in budget
assert 'let file = pin(cached, request: request)' in live
assert 'freshFile(file)' in materialize and 'diskWriteLock.withLock({' in live
for source in (write, materialize):
    assert source.index('try data.writeAtomically') < source.index('diskCacheTracker.noteWritten')
for source in (image, live):
    purge = section(source, '    func purgeAccount(_ id: Int)', '\n    }')
    assert purge.index('diskWriteLock.lock()') < purge.index('removeItem') < purge.index('diskCacheTracker.reset()')
assert budget.index('guard revision == start') < budget.index('total = swept.ok')
assert budget.index('let scanned = enumerate') < budget.index('tracker.imageWriteLock.withLock')
assert budget.index('writer.lock()') < budget.index('guard tracker.stamp == start') < budget.index('removeItem')
assert 'appendingPathComponent("inflight-v1")' in live
assert 'guard type == .typeRegular' in budget and 'guard bucket == self.bucket' in budget

# Keep the production threshold. The only substituted boundaries are the cache
# root, filename hashing, persistence helpers, and unrelated app/framework state.
ticket = section(clear, 'enum BearyLocalClearDurableState {', '\n}') + '\n}\n'
swift = r'''
import Foundation
import Dispatch
let fm = FileManager.default
let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
enum BearyPaths { static let caches: URL? = root }
enum BearyCrypto {
    static func sha256Hex(_ value: String) -> String { URL(string: value)!.lastPathComponent }
}
final class BearyPeoplePublicationFence {
    static let shared = BearyPeoplePublicationFence()
    func retirePreparedRow() {}
}
final class BearyAPI {
    static let shared = BearyAPI()
    var authEpoch = 0
}
struct Preferences {
    static let standard = Preferences()
    func bool(forKey key: String) -> Bool { false }
    func set(_ value: Bool, forKey key: String) {}
    func removeObject(forKey key: String) {}
}
extension FileManager {
    static func ensureDirectory(at url: URL) throws {
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
    }
    func fileSize(at url: URL) -> Int64? {
        (try? attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
    }
}
extension Data {
    func writeAtomically(to url: URL) throws {
        if url.lastPathComponent.hasPrefix("deny") { throw CocoaError(.fileWriteOutOfSpace) }
        try write(to: url, options: .atomic)
    }
}
''' + ticket.replace('UserDefaults.standard', 'Preferences.standard') + budget + r'''
typealias Clear = BearyLocalClearDurableState
final class BearyImageLoader {
    static let shared = BearyImageLoader()
    var currentAccountId: Int? = 7
    var stamp: UInt64 = 0
    func generation(for bucket: Int?) -> UInt64 { stamp }
''' + section(image, '    private let diskCacheTracker', '\n') + '\n' + section(
    image, '    private let diskWriteLock', '\n') + '\n' + section(
    image, '    private func diskFileURL(', '\n    }') + '\n    }\n' + write + r'''
    func put(_ key: String, _ data: Data, _ gen: UInt64? = nil) {
        writeDisk(data: data, for: URL(string: "fixture://image/" + key)!,
                  bucket: currentAccountId, generation: gen ?? stamp)
    }
}
let images = BearyImageLoader.shared
final class Live {
    private final class InFlight { var inputs: [URL] = [] }
    private struct Request {
        let flight = InFlight()
        let key: NSString = "flight"
        let ticket = Clear.captureLocalMutation()!
        let generation: UInt64 = 0
        let account = images.currentAccountId
        let epoch = BearyAPI.shared.authEpoch
        var currentAdmission: (() -> Bool)? { nil }
        var authorized: Bool {
            Clear.acceptsLocalMutation(ticket) && account == images.currentAccountId && epoch == BearyAPI.shared.authEpoch
        }
    }
    private let req = Request()
    init() { loads[req.key] = req.flight }
''' + section(live, '    private static let diskQueue =', '\n') + '\n' + section(
    live, '    private let diskCacheTracker', '    // Both launch') + section(
    live, '    private func current(_ request:', '    private func discardInputs(') + section(
    live, '    private func scheduleSweep(', '    // Capture scope') + r'''
    func put(_ key: String, _ data: Data) -> URL? {
        Self.diskQueue.sync { materialize(data, key: key, ext: "mov", request: req) }
    }
    func lease(_ url: URL) -> URL? { Self.diskQueue.sync { pin(url, request: req) } }
    func flush() { Self.diskQueue.sync {} }
}
let live = Live()
let mib = 1024 * 1024
let one = Data(repeating: 17, count: mib)
let ten = Data(repeating: 19, count: 10 * mib)
let img = root.appendingPathComponent("BearyImageCache/local")
let mov = root.appendingPathComponent("BearyLiveCache/local")
func size(_ dir: URL) -> Int64 {
    ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
        .reduce(Int64(0)) { $0 + (fm.fileSize(at: $1) ?? 0) }
}
func total() -> Int64 { live.flush(); return size(img) + size(mov) }
func run() throws {
    try FileManager.ensureDirectory(at: root)
    defer { try? fm.removeItem(at: root) }
    let original = root.appendingPathComponent("original")
    try one.write(to: original)
    images.put("first", one)
    let cached = live.put("first", one)!
    let pinned = live.lease(cached)!
    precondition(total() == 2 * mib)
    for old in [cached, img.appendingPathComponent("first")] {
        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: old.path)
    }
    precondition(live.lease(cached) == nil)
    for i in 0..<10 {
        images.put("i\(i)", ten)
        precondition(live.put("l\(i)", ten) != nil)
    }
    precondition(total() == 200 * mib && size(img) == 100 * mib)
    precondition(!fm.fileExists(atPath: cached.path))
    precondition((try? Data(contentsOf: pinned)) == one)
    images.put("deny", one)
    precondition(live.put("deny", one) == nil && total() == 200 * mib)
    images.put("i9", one)
    precondition(total() == 191 * mib)
    for i in 0..<24 {
        images.put("small\(i)", one)
        precondition(total() <= 200 * mib)
    }
    DispatchQueue.concurrentPerform(iterations: 2) { lane in
        for i in 0..<24 {
            if lane == 0 { images.put("image\(i)", one) }
            else { precondition(live.put("movie\(i)", one) != nil) }
        }
    }
    precondition(total() <= 200 * mib)
    for i in 0..<21 { images.put("single\(i)", ten) }
    precondition(total() <= 200 * mib)
    let before = total()
    images.stamp += 1
    images.put("oldGeneration", ten, 0)
    precondition(!fm.fileExists(atPath: img.appendingPathComponent("oldGeneration").path))
    BearyAPI.shared.authEpoch += 1
    precondition(live.put("stale", ten) == nil)
    let login = Live()
    images.currentAccountId = nil
    precondition(login.put("staleLogin", ten) == nil)
    let guest = Live()
    Clear.markUnresolved()
    Clear.drainAdmittedLocalMutations()
    Clear.markCompleted()
    precondition(guest.put("staleGuest", ten) == nil)
    precondition(total() == before)
    images.put("fresh", one)
    precondition(fm.fileSize(at: img.appendingPathComponent("fresh")) == Int64(mib))
    precondition((try? Data(contentsOf: original)) == one && (try? Data(contentsOf: pinned)) == one)
    let tracker = BearyDiskCacheBudget.tracker
    try tracker.imageWriteLock.withLock {
        try fm.removeItem(at: img)
        tracker.reset()
    }
    images.put("postPurge", one)
    precondition(total() == size(mov) + Int64(mib))
    precondition(!tracker.noteWritten(writtenDelta: 0))
    precondition(!BearyDiskCacheBudget.enforceCombined(bucket: "inflight-v1").ok)
    print("PASS production writers, shared sweep, lease, image generation and live ticket")
}
try run()
'''
print('PASS source wiring and Swift fixture assembly')
if sys.argv[1:] == ['--check']:
    sys.exit(0)
if sys.argv[1:2] == ['--emit']:
    Path(sys.argv[2]).write_text(swift, encoding='utf8')
    sys.exit(0)
with tempfile.TemporaryDirectory() as temp:
    path = Path(temp)
    (path / 'main.swift').write_text(swift, encoding='utf8')
    subprocess.run(['swiftc', '-swift-version', '5', 'main.swift', '-o', 'test'], cwd=temp, check=True)
    subprocess.run([str(path / 'test')], cwd=temp, check=True, timeout=120)
