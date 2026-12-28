#!/usr/bin/env python3
"""Exercise actual viewer/overlay/loader Swift with synthetic files and framework doubles.

Run with Swift 6 on Linux (libcrypto) or macOS. No project, credentials or
network required. Pass --xctest on macOS to run in a disposable Swift package,
--emit PATH for the CLI source or --emit-xctest NEW_DIR for the same tests
as a portable package, including an iOS viewport probe. No real PH decoding.
"""
from pathlib import Path
import json
import subprocess
import tempfile
import sys

root = Path(__file__).resolve().parents[1] / 'ios/App/App'
source = (root / 'BearyLivePhoto.swift').read_text()
card = (root / 'BearyDiaryCardCellImages.swift').read_text()
viewer = (root / 'BearyEntryImageViewerViewControllerUI.swift').read_text()
cloud = (root / 'BearyCloudKitSync.swift').read_text()
catalog = json.loads((root / 'Localizable.xcstrings').read_text())['strings']
for key in ('live_photo.waiting', 'live_photo.waiting_hint'):
    for language in ('en', 'zh-Hans'):
        assert catalog[key]['localizations'][language]['stringUnit']['value']
assert 'BearyCloudKitSync.localMediaData(' not in source
assert 'try? stamped.write' not in source
assert 'removeItem(at: videoFile)' not in source
assert 'CGImageDestinationAddAuxiliaryDataInfo' in source
assert 'stamped["17"] as? String == id' in source
assert 'guard acceptsStillIdentifier(maker["17"], movieID: id)' in source
assert 'let maxVideoBytes = 10 * 1024 * 1024' in source
assert 'BearyCloudKitSync.notePhotoCacheMiss' not in source
assert 'name: .bearySyncDidComplete' not in source
assert 'BearyLocalClearDurableState.didBeginNotification' in source

def section(text, start, end):
    a = text.index(start)
    return text[a:text.index(end, a)]

# These checks also run under --emit. The doubles deliberately replace these
# platform boundaries, so verify the adapters actually feed the tested paths.
loader = section(source, 'final class BearyLivePhotoLoader {', 'enum BearyLiveLongPress')
assert 'DispatchSemaphore' not in loader and '.wait(' not in loader
assert 'static let livePhotoLoadTimeout: TimeInterval = 5' in source
assert 'var photoID: PHLivePhotoRequestID?' in loader
assert 'PHLivePhoto.cancelRequest(withRequestID:' in loader
assert 'occupied.count < 2' in loader and 'BearyLivePhoto.livePhotoLoadTimeout' in loader
assert 'completion(await task.value)' in loader
assert 'occupied.remove' not in section(loader, '    private func cancelRead(', '    private func endRead(')
assert 'let file = pin(cached,' in loader and '[pinnedStill, movie]' in loader
for call in ('asset.load(.tracks)', 'asset.load(.metadata)', 'track.load(.metadata)',
             'item.load(.stringValue)', 'task.cancel()', 'asset.cancelLoading()'):
    assert call in loader, call
assert 'request.flight' in loader and 'loads[request.key] === request.flight' in loader
viewport = section(source, '    override func didMoveToWindow()', '    /// staticKey/liveKey')
for hook in ('observeViewport()', r'scroll.observe(\.contentOffset)', 'window.bounds',
             'view.convert(view.bounds, to: window)', 'refreshVisibility()'):
    assert hook in viewport, hook
assert r'view.observe(\.isHidden)' in viewport and 'view === superview ||' not in viewport
# Exercise production enumeration and eviction with a deterministic test-only
# cap override. No path from command-line arguments may enter this fixture.
budget = section((root / 'BearyNativeImageLoading.swift').read_text(),
                 'enum BearyDiskCacheBudget {', '\n}') + '\n}\n'
budget = budget.replace('func enforceCombined(bucket: String)',
                        'func enforceCombined(bucket: String, totalCapBytes: Int64 = BearyDiskCacheBudget.totalCapBytes)')
grid = (root / 'BearyInlineImageGridView.swift').read_text()
for path in (section(grid, 'func configure(imageKeys:', 'collectionView.reloadData()'),
             section(grid, 'cellForItemAt indexPath:', 'let key = imageKeys[indexPath.item]')):
    assert path.index('live.clear()') < path.index('live.removeFromSuperview()')

# Verify actual entry points, including rejected wiring. Only the disposable
# namespace belongs to this change. Never turn a failed-clear marker into a sweep.
launch = (root / 'AppDelegate.swift').read_text()
settings = (root / 'BearySettingsViewControllerDelete.swift').read_text()
sync = (root / 'BearySyncSettingsViewController.swift').read_text()
draft = (root / 'BearyDraftStore.swift').read_text()
startup = 'BearyLivePhotoLoader.scheduleInputCleanupAtLaunch()'
clear_call = 'failures += BearyLivePhotoLoader.clearInputsForLocalDataClear()'
drain = 'BearyLocalClearDurableState.drainAdmittedLocalMutations()'

def check_routes(app, delete, entry):
    cold = section(app, 'didFinishLaunchingWithOptions', 'return true')
    assert cold.splitlines().count('        ' + startup) == 1
    assert 'BearyLivePhotoLoader.shared' not in cold
    assert cold.index('resumeClearLocalDataIfNeeded()') < cold.index(startup)
    assert 'clearInputsForLocalDataClear' not in cold
    resume = section(delete, 'static func resumeClearLocalDataIfNeeded()', '/// 清后刷新')
    assert 'BearyLivePhotoLoader' not in resume
    route = section(entry, 'private func clearLocalData(intent:', '@objc private func iCloudSwitchChanged')
    assert 'BearySettingsViewController.performClearLocalDataShared(intent: intent' in route
    worker = section(delete, 'static func performClearLocalDataShared', 'private static func clearSingleBucketLocalData')
    assert worker.index('guard isCurrentLocalClearIntent') < worker.index('markUnresolved()') < worker.index(drain)
    assert worker.index(drain) < worker.index('let failures = clearSingleBucketLocalData()') < worker.index('if failures == 0')
    assert worker.index('markFailed()') < worker.index('completion(failures)')
    body = section(delete, 'private static func clearSingleBucketLocalData()', 'return failures')
    assert body.splitlines().count('        ' + clear_call) == 1
    assert delete.count('clearInputsForLocalDataClear()') == 1

assert loader.count('try FileManager.default.removeItem(at: url)') == 1
assert 'Self.scheduleInputCleanupAtLaunch()' in section(loader, '    private init()', '    private func retire()')
for start, end in [('private func materialize(', 'private func pin('),
                   ('private func pin(', 'private func discardInputs(')]:
    writer = section(loader, start, end)
    assert writer.index('withLocalMutation(request.ticket)') < writer.index('guard current(request)') < writer.index('ensureDirectory')
check_routes(launch, settings, sync)
for wrong in [(launch.replace(startup, ''), settings, sync),
              (launch.replace(startup, 'BearyLivePhotoLoader.shared'), settings, sync),
              (launch, settings.replace(clear_call, clear_call.replace('failures +=', '_ =')), sync),
              (launch, settings.replace(drain, ''), sync),
              (launch, settings, sync.replace('performClearLocalDataShared', 'missing'))]:
    try:
        check_routes(*wrong)
    except (AssertionError, ValueError):
        continue
    raise AssertionError('broken startup/clear route was accepted')
print('PASS source wiring: actual launch, Settings and receipt + five broken-route controls')

# Use the production resource selection, ticket checks, cache, callbacks,
# accessibility actions, long-press and reuse logic. Only stub framework edges.
swift = r'''
import Foundation
#if os(Linux)
import FoundationNetworking
@_silgen_name("SHA256") func digest(_ input: UnsafeRawPointer?, _ size: Int, _ output: UnsafeMutableRawPointer) -> UnsafeMutableRawPointer?
#else
import CryptoKit
#endif
enum BearyCrypto {
    static func sha256Hex(_ text: String) -> String { sha256Hex(Data(text.utf8)) }
    static func sha256Hex(_ data: Data) -> String {
        #if os(Linux)
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = data.withUnsafeBytes { digest($0.baseAddress, data.count, &bytes) }
        #else
        let bytes = SHA256.hash(data: data)
        #endif
        return bytes.map { String(format:"%02x", $0) }.joined()
    }
}
let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory:true)
enum BearyPaths { static let caches: URL? = dir }
enum BearyCloudKitSync {
    static var installed = [String: UUID]()
    static func recoveredMediaInstallToken(key: String) -> UUID? { installed[key] }
''' + section(cloud,'    static func isContentHash(', '\n    }') + '\n    }\n' + section(cloud,'    static func firstVerifiedMediaData(', '\n    }') + r'''
    }
    static func localMediaCandidates(forKey key:String,createDirectories:Bool) -> [URL] {
        [dir.appendingPathComponent(key), dir.appendingPathComponent("rescue-" + key)]
    }
    static func verifyMediaFile(at url:URL, expectedHash:String) -> Bool {
        firstVerifiedMediaData(candidates:[url],expectedHash:expectedHash) != nil
    }
    static func contentHashKey(forImageURL url:URL) -> String? {
        isContentHash(url.lastPathComponent) ? url.lastPathComponent : nil
    }
}
// The actual durable ticket, intent, drain and receipt code uses in-memory
// preferences here. Only the new line of the multi-store sweep may execute.
enum BearyLog { static func debug(tag:String,message:String) {} }
final class FixtureDefaults {
    static let standard = FixtureDefaults()
    private var marker = false
    func bool(forKey key:String) -> Bool { marker }
    func set(_ value:Bool, forKey key:String) { marker = value }
    func removeObject(forKey key:String) { marker = false }
}
final class BearyPeoplePublicationFence {
    static let shared = BearyPeoplePublicationFence()
    func retirePreparedRow() {}
}
enum BearySpotlightIndex { static func refreshIfNeeded() {} }
enum BearyBroadcast {
    static func post(name:Notification.Name) { NotificationCenter.default.post(name:name,object:nil) }
}
enum FixtureRemoval {
    static var deny = false
    static var leaveBehind = false
    static func removeItem(at url:URL) throws {
        precondition(url.pathComponents.contains("inflight-v1"))
        if deny { throw NSError(domain:NSCocoaErrorDomain,code:NSFileWriteNoPermissionError) }
        if !leaveBehind { try FileManager.default.removeItem(at:url) }
    }
}
''' + section(draft, 'enum BearyLocalClearDurableState {', '\n}').replace('UserDefaults.standard','FixtureDefaults.standard') + '\n}\n' + section(settings, 'private enum BearyClearLocalDataState {', 'struct BearyLocalClearIntent {') + section(settings, 'struct BearyLocalClearIntent {', '\n}') + r'''
}
enum FixtureSettings {
    static var receipts = [Int]()
    static func broadcastAfterClearLocalData(failures:Int) { receipts.append(failures) }
''' + section(settings,'    static var hasUnresolvedLocalClear:', '    /// 清后刷新') + section(settings,'    static func performClearLocalDataShared(', '    /// 单桶（-1）全部日记数据') + r'''
    private static func clearSingleBucketLocalData() -> Int {
        var failures = 0
        ''' + clear_call + r'''
        return failures
    }
}
''' + budget + r'''
extension FileManager {
    static func ensureDirectory(at url:URL) throws { try FileManager.default.createDirectory(at:url,withIntermediateDirectories:true) }
    func fileSize(at url:URL) -> Int64? { (try? attributesOfItem(atPath:url.path)[.size] as? NSNumber)?.int64Value }
}
var failExtension = ""
extension Data {
    func writeAtomically(to url:URL) throws {
        if url.pathExtension == failExtension { throw CocoaError(.fileWriteOutOfSpace) }
        try write(to:url,options:.atomic)
    }
}
final class BearyAPI {
    static let shared = BearyAPI()
    static let authEpochDidChange = Notification.Name("auth")
    var authEpoch = 1
    var authAccountId:Int? = nil
}
final class SessionManager {
    static let shared = SessionManager()
    static let localAccountId = -1
    var currentAuthEpoch:Int { BearyAPI.shared.authEpoch }
    struct User { let id:Int }
    var currentUser:User?
}
enum BearyImageLoadError:Error { case notSynced, cancelled, invalid }
class BearyImageLoader {
    static let shared = BearyImageLoader()
    var currentAccountId:Int? = -1
    var generation:UInt64 = 1
    struct LocalPhotoRetryToken { let generation:UInt64 }
    func localPhotoRetryToken(url:URL?) -> LocalPhotoRetryToken? {
        guard let url, BearyCloudKitSync.isContentHash(url.lastPathComponent) else { return nil }
        return LocalPhotoRetryToken(generation:generation)
    }
    func isLocalPhotoRetryCurrent(_ t:LocalPhotoRetryToken) -> Bool { t.generation == generation }
    func loadImageData(url:URL,completion:(Result<Data,BearyImageLoadError>)->Void) {
        precondition(BearyCloudKitSync.isContentHash(url.lastPathComponent))
        completion(.failure(.notSynced))
    }
}
enum BearyImageURLs {
    static func imageURL(key:String,thumb:Bool) -> URL? { URL(string:"https://fixture.invalid/" + key) }
    static func liveVideoURL(liveKey:String) -> URL? { imageURL(key:liveKey,thumb:false) }
    static func allowedMediaURL(_ s:String) -> URL? { URL(string:s) }
}
enum BearyPrivateImageSession {
    static var creations = 0
    static func makeSession(maxConnectionsPerHost:Int) -> FakeSession {
        creations += 1
        return FakeSession()
    }
}
final class FakeSession {
    static var calls = 0
    static var mime = "video/quicktime"
    func dataTask(with url:URL,completionHandler:@escaping(Data?,URLResponse?,Error?)->Void) -> URLSessionDataTask {
        precondition(url.lastPathComponent == "legacy")
        FakeSession.calls += 1
        let http = HTTPURLResponse(url:url,statusCode:200,httpVersion:nil,headerFields:["Content-Type":FakeSession.mime])
        return FakeTask { completionHandler(Data("MOV:A".utf8),http,nil) }
    }
}
typealias URLSessionDataTask = FakeTask
final class FakeTask {
    let run:()->Void
    static var hold = false
    static var started = [FakeTask]()
    static var cancelled = [FakeTask]()
    init(_ work:@escaping()->Void) { run = work }
    func resume() {
        DispatchQueue.main.async {
            if Self.hold { Self.started.append(self) } else { self.run() }
        }
    }
    func cancel() { DispatchQueue.main.async { Self.cancelled.append(self) } }
}
enum PHImageContentMode:Int { case aspectFit, aspectFill }
let PHLivePhotoInfoCancelledKey = "cancel"
let PHLivePhotoInfoIsDegradedKey = "degraded"
let PHLivePhotoInfoErrorKey = "error"
typealias PHLivePhotoRequestID = Int32
final class PHLivePhoto {
    typealias Handler = (PHLivePhoto?,[String:Any])->Void
    static var requests = [([URL], Handler)]()
    static var modes = [PHImageContentMode]()
    static var cancelled = [PHLivePhotoRequestID]()
    static var beforeReturn: ((Handler) -> Void)?
    static func cancelRequest(withRequestID id: PHLivePhotoRequestID) {
        DispatchQueue.main.async { cancelled.append(id) }
    }
    static func request(withResourceFileURLs urls:[URL],placeholderImage:UIImage,targetSize:CGSize,
                        contentMode:PHImageContentMode,resultHandler:@escaping Handler) -> PHLivePhotoRequestID {
        precondition(urls.allSatisfy { FileManager.default.fileExists(atPath:$0.path) })
        // Only the disk worker enters this double. Force withdrawal or
        // completion before request() can hand its ID back to the loader.
        return DispatchQueue.main.sync {
            requests.append((urls,resultHandler))
            modes.append(contentMode)
            let hook = beforeReturn
            beforeReturn = nil
            hook?(resultHandler)
            return PHLivePhotoRequestID(requests.count)
        }
    }
}
struct AVMetadataKey { let rawValue:String; static let quickTimeMetadataKeyContentIdentifier = AVMetadataKey(rawValue:"raw") }
enum FixtureID { case quickTimeMetadataContentIdentifier, other }
struct AVMetadataItem { let identifier:FixtureID?; let key:Any?; let stringValue:String? }
struct Track { let metadata:[AVMetadataItem] }
struct AVAsset { let metadata:[AVMetadataItem]; let tracks:[Track] }
enum Metadata {
    static var hold = Set<String>()
    static var starts = [String]()
    static var files = [String: [URL]]()
    static var active = Set<UUID>()
    static var cancelled = [String]()
    static var held = [String: [(String?) -> Void]]()
}
enum BearyLivePhoto {
''' + section(source,'    static let livePhotoLoadTimeout:', '\n') + r'''
''' + section(source,'    static func contentIdentifier(of asset:', '    /// timed metadata') + '''
}
''' + section(source,'final class BearyLivePhotoLoader {','    private static func movieIdentifier(').replace(
    'try FileManager.default.removeItem(at: url)', 'try FixtureRemoval.removeItem(at: url)') + section(source, '    private static func acceptsStillIdentifier', '    /// Keep a matching original') + r'''
    static func checkPairing() {
        let full = AVMetadataItem(identifier:.quickTimeMetadataContentIdentifier,key:nil,stringValue:"A")
        let raw = AVMetadataItem(identifier:nil,key:"raw",stringValue:"A")
        let conflict = AVMetadataItem(identifier:nil,key:"raw",stringValue:"B")
        precondition(BearyLivePhoto.contentIdentifier(of:AVAsset(metadata:[],tracks:[Track(metadata:[raw])])) == "A")
        precondition(BearyLivePhoto.contentIdentifier(of:AVAsset(metadata:[full],tracks:[Track(metadata:[raw])])) == "A")
        precondition(BearyLivePhoto.contentIdentifier(of:AVAsset(metadata:[full],tracks:[Track(metadata:[conflict])])) == nil)
        precondition(BearyLivePhoto.contentIdentifier(of:AVAsset(metadata:[],tracks:[])) == nil)
        precondition(acceptsStillIdentifier(nil,movieID:"A") && acceptsStillIdentifier("A",movieID:"A"))
        precondition(!acceptsStillIdentifier("B",movieID:"A") && !acceptsStillIdentifier(17,movieID:"A"))
    }

    static func launchAndDrain() {
        ''' + startup + r'''
        var done = false
        diskQueue.async { DispatchQueue.main.async { done = true } }
        waitFor("launch cleanup") { done }
    }
    func fence() {
        var done = false
        Self.diskQueue.async {
            self.metadataQueue.async { DispatchQueue.main.async { done = true } }
        }
        waitFor("queue fence") { done }
    }
    private static func movieIdentifier(_ file:URL, completion:@escaping (String?) -> Void) -> () -> Void {
        let bytes = (try? Data(contentsOf:file)) ?? Data()
        let id = String(decoding:bytes.dropFirst(4),as:UTF8.self)
        DispatchQueue.main.async {
            Metadata.starts.append(id)
            Metadata.files[id, default: []].append(file)
            let physical = UUID()
            Metadata.active.insert(physical)
            precondition(Metadata.active.count <= 2, "cancel was mistaken for reader exit")
            let exit: (String?) -> Void = { result in
                Metadata.active.remove(physical)
                completion(result)
            }
            if Metadata.hold.contains(id) {
                Metadata.held[id, default: []].append(exit)
            } else {
                exit(bytes.starts(with:Data("MOV:".utf8)) ? id : nil)
            }
        }
        return { DispatchQueue.main.async { Metadata.cancelled.append(id) } }
    }
    private static func pairedStill(_ data:Data,id:String) -> (data:Data,ext:String)? {
        guard data.starts(with:Data("PHOTO".utf8)) else { return nil }
        return (data + Data(id.utf8),"heic")
    }
}
class NSKeyValueObservation {}
class Layer { func removeAllAnimations() {} }
class UIView {
    let layer = Layer()
    var window:UIView?
    var isHidden = false, alpha = 1.0
    static func animate(withDuration:Double,delay:Double,options:Set<Option>,animations:()->Void,completion:((Bool)->Void)? = nil) { animations(); completion?(true) }
    enum Option { case curveEaseOut, beginFromCurrentState, allowUserInteraction }
}
class UIImage { init?(data:Data) {} }
class UILabel:UIView {
    var text:String?, accessibilityLabel:String?, accessibilityHint:String?
    var accessibilityCustomActions:[UIAccessibilityCustomAction]?
}
struct UIAccessibilityCustomAction {
    let name:String
    let handler:(Int)->Bool
}
enum UIAccessibility { static let isReduceMotionEnabled = false }
enum BearyLivePhotoAutoplay { static let shouldAutoplay = false }
enum BearyMotion {
    static let micro = 0.1
    static func animated(_ flag:Bool)->Bool { false }
    static func setHidden(_ flag:Bool,on view:UIView) { view.isHidden = flag }
}
enum BearyHaptics { static func selection() {} }
class UIActivityIndicatorView:UIView {
    enum Style { case medium }
    init(style:Style) {}
    var spinning = false
    func startAnimating() { spinning = true }
    func stopAnimating() { spinning = false }
}
class PHLivePhotoView {
    enum Style { case full }
    var livePhoto:PHLivePhoto?, isMuted = true, plays = 0
    func startPlayback(with:Style) { plays += 1 }
    func stopPlayback() {}
}
''' + section(source, 'final class BearyLivePhotoView:', '    /// 轮播完整显示') + '''
    override init() {
        photoContentMode = .aspectFit
        autoplayWithSound = false
        super.init()
        _ = NotificationCenter.default.addObserver(forName:BearyLocalClearDurableState.didBeginNotification,
            object:nil,queue:nil) { [weak self] _ in self?.retireOverlay() }
    }
    var inViewport = true
    private func observeViewport() { refreshVisibility() }
    func display(_ visible: Bool) { inViewport = visible; refreshVisibility() }
    var label:String? { badgeLabel.text }
    var busy:Bool { spinner.spinning }
    var photo:PHLivePhoto? { liveView.livePhoto }
    var plays:Int { liveView.plays }
    func retry() -> Bool { badgeLabel.accessibilityCustomActions!.first!.handler(0) }
''' + section(source, '    @objc private func retireOverlay','    override func layoutSubviews').replace('@objc ', '') + section(source, '    /// staticKey/liveKey', '/// 自然播完') + '''
class UILongPressGestureRecognizer {
    enum State { case began, ended, cancelled }
    var view: UIImageView?
    var state = State.began
    var minimumPressDuration = 0.0
    init(target: Any?, action: Selector) {}
}
typealias Selector = String
class UIImageView: UIView {
    var tag = 0
    func addGestureRecognizer(_ g:UILongPressGestureRecognizer) { g.view = self }
    func removeGestureRecognizer(_ g:UILongPressGestureRecognizer) { g.view = nil }
}
''' + section(source,'enum BearyLiveLongPress {','    /// 点是否落在实况照片区域') + section(source,'    /// 长按处理：','final class BearyLivePhotoView:') + '''
final class Card {
    let imageSlotLiveViews = [BearyLivePhotoView()]
    let imageSlots = [UIImageView()]
    var imageSlotLivePresses:[UILongPressGestureRecognizer?] = [nil]
    var isLockFoamActive = false
    func guardLockAccessThen(_ work:()->Void) {}
''' + section(card, '    func setLiveOverlay(', '    /// 图片重试').replace('@objc ', '').replace('#selector(liveLongPressed(_:))','"press"') + '''
}
class Viewer {
    var liveOverlay:BearyLivePhotoView? = BearyLivePhotoView()
    var localImages = [UIImage](), imageKeys = [String](), liveVideos:[String:String]?
    var currentIndex = 0
''' + section(viewer, '    func updateLiveOverlay()', '    @objc func liveLongPressed') + r'''
    func show(_ still:String,_ mov:String) {
        imageKeys = [still]
        liveVideos = [still:mov]
        updateLiveOverlay()
    }
}
func waitFor(_ reason:String, seconds:Double = 3, _ done:()->Bool) {
    let limit = Date().addingTimeInterval(seconds)
    while !done() && Date() < limit { RunLoop.main.run(until:Date().addingTimeInterval(0.005)) }
    precondition(done(),reason)
}
func settle() { RunLoop.main.run(until:Date().addingTimeInterval(0.035)) }
func store(_ text:String) -> String {
    let key = BearyCrypto.sha256Hex(text)
    try! Data(text.utf8).write(to:dir.appendingPathComponent(key))
    return key
}
func clearFixture(_ acknowledged:Bool = true, intent:BearyLocalClearIntent? = nil) -> Int {
    let chosen = intent ?? FixtureSettings.prepareLocalClearIntent()!
    var result:Int?
    FixtureSettings.performClearLocalDataShared(intent:chosen,acknowledgedUnresolved:acknowledged) { value in
        precondition(Thread.isMainThread && result == nil)
        result = value
    }
    waitFor("clear receipt") { result != nil }
    return result!
}
func exerciseInputCleanup() throws {
    let fm = FileManager.default
    let root = dir.appendingPathComponent("BearyLiveCache")
    let inputs = root.appendingPathComponent("inflight-v1")
    let orphan = inputs.appendingPathComponent("orphan.mov")
    let still = inputs.appendingPathComponent("orphan.heic")
    let bytes = Data("synthetic".utf8)
    let preserved = [dir.appendingPathComponent("original.mov"),
                     root.appendingPathComponent("local/keep.mov"),
                     root.appendingPathComponent("inflight-v10/keep.heic")]
    for file in preserved {
        try fm.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
        try bytes.write(to:file)
    }
    func seed() throws {
        try fm.createDirectory(at:inputs,withIntermediateDirectories:true)
        try bytes.write(to:orphan)
        try bytes.write(to:still)
    }
    try seed()
    let deniedAtLaunch = CommandLine.arguments.contains("--deny-launch")
    FixtureRemoval.deny = deniedAtLaunch
    BearyLivePhotoLoader.launchAndDrain()
    FixtureRemoval.deny = false
    precondition(fm.fileExists(atPath:inputs.path) == deniedAtLaunch)
    precondition(FixtureSettings.receipts.isEmpty && !BearyLocalClearDurableState.hasUnresolved)
    // Test clear before loader initialization, including real leftovers from
    // the denied launch in the second CLI process.
    if !deniedAtLaunch { try seed() }
    let old = BearyLocalClearDurableState.captureLocalMutation()!
    let stale = FixtureSettings.prepareLocalClearIntent()!
    FixtureSettings.cancelLocalClearIntent(stale)
    precondition(clearFixture(intent:stale) == 1 && FixtureSettings.receipts.isEmpty)
    precondition(BearyLivePhotoLoader.clearInputsForLocalDataClear() == 1)
    FixtureRemoval.deny = true
    precondition(clearFixture() == 1 && FixtureSettings.receipts == [1])
    FixtureRemoval.deny = false
    precondition(BearyLocalClearDurableState.hasUnresolved)
    FixtureSettings.resumeClearLocalDataIfNeeded()
    precondition(clearFixture(false) == 1 && FixtureSettings.receipts == [1])
    precondition(try! Data(contentsOf:orphan) == bytes)
    precondition(try! Data(contentsOf:still) == bytes)
    precondition(!BearyLocalClearDurableState.acceptsLocalMutation(old))
    FixtureRemoval.leaveBehind = true
    precondition(clearFixture() == 1 && FixtureSettings.receipts == [1,1])
    FixtureRemoval.leaveBehind = false
    precondition(BearyLocalClearDurableState.hasUnresolved)
    precondition(clearFixture() == 0 && !fm.fileExists(atPath:inputs.path))
    precondition(!BearyLocalClearDurableState.hasUnresolved)
    precondition(clearFixture() == 0 && FixtureSettings.receipts == [1,1,0,0])
    // Admit an in-progress write, start clear, then finish that write before
    // returning admission. The receipt must cover even these last files.
    var receipt:Int?
    let current = BearyLocalClearDurableState.captureLocalMutation()!
    let admitted = BearyLocalClearDurableState.withLocalMutation(current) {
        FixtureSettings.performClearLocalDataShared(intent:FixtureSettings.prepareLocalClearIntent()!,
                                                   acknowledgedUnresolved:false) { count in
            precondition(!fm.fileExists(atPath:inputs.path))
            receipt = count
        }
        precondition(receipt == nil && BearyLocalClearDurableState.captureLocalMutation() == nil)
        try! seed()
        return true
    }
    precondition(admitted == true)
    waitFor("drained clear") { receipt != nil }
    precondition(receipt == 0 && FixtureSettings.receipts == [1,1,0,0,0])
    for ticket in [old,current] {
        let late = BearyLocalClearDurableState.withLocalMutation(ticket) { try! seed(); return true }
        precondition(late == nil && !fm.fileExists(atPath:inputs.path))
    }
    precondition(BearyPrivateImageSession.creations == 0)
    for file in preserved { precondition(try! Data(contentsOf:file) == bytes) }
}
func exercise() throws {
precondition(Thread.isMainThread)
try exerciseInputCleanup()
BearyLivePhotoLoader.checkPairing()
let viewer = Viewer(), overlay = viewer.liveOverlay!
let a = store("PHOTO1"), b = store("PHOTO2"), movie = BearyCrypto.sha256Hex("MOV:A")
viewer.show(a,movie)
waitFor("missing MOV") { !overlay.busy }
precondition(overlay.label == "live_photo.waiting" && FakeSession.calls == 0)
try Data("encrypted".utf8).write(to:dir.appendingPathComponent(movie))
try Data("MOV:A".utf8).write(to:dir.appendingPathComponent("rescue-"+movie))
precondition(!overlay.busy && overlay.retry())
let card = Card()
card.setLiveOverlay(index:0,staticKey:a,liveKey:movie)
waitFor("shared request") { PHLivePhoto.requests.count == 1 }
let first = PHLivePhoto.requests[0]
precondition(first.0[0].pathExtension == "heic")
first.1(nil,["degraded":true])
first.1(PHLivePhoto(),["degraded":true])
settle()
precondition(overlay.busy && overlay.photo == nil && PHLivePhoto.requests.count == 1)
viewer.show(b,movie)
waitFor("same movie new still") { PHLivePhoto.requests.count == 2 }
let second = PHLivePhoto.requests[1]
precondition(first.0[0] != second.0[0])
precondition(try! Data(contentsOf:first.0[0]) == Data("PHOTO1A".utf8))
precondition(try! Data(contentsOf:second.0[0]) == Data("PHOTO2A".utf8))
let p1 = PHLivePhoto(), p2 = PHLivePhoto()
first.1(p1,[:])
first.1(nil,["error":true])
settle()
let cardOverlay = card.imageSlotLiveViews[0]
precondition(overlay.busy && cardOverlay.photo === p1)
let gesture = card.imageSlotLivePresses[0]!
card.isLockFoamActive = true
card.liveLongPressed(gesture)
precondition(cardOverlay.plays == 0)
card.isLockFoamActive = false
card.liveLongPressed(gesture)
precondition(cardOverlay.plays == 1)
gesture.state = .ended
card.liveLongPressed(gesture)
card.setLiveOverlay(index:0,staticKey:nil,liveKey:nil)
precondition(cardOverlay.photo == nil && gesture.view == nil)
second.1(p2,[:])
second.1(nil,[:])
waitFor("final") { overlay.photo === p2 }
precondition(overlay.startPlayback() && overlay.plays == 1)
viewer.show(a,movie)
precondition(overlay.photo === p1)
BearyImageLoader.shared.generation += 1
precondition(!overlay.startPlayback() && overlay.photo == nil)
let c = store("PHOTO3")
viewer.show(c,movie)
waitFor("failure") { PHLivePhoto.requests.count == 3 }
let third = PHLivePhoto.requests[2]
let bucket = dir.appendingPathComponent("BearyLiveCache/local")
let movieCache = bucket.appendingPathComponent(BearyCrypto.sha256Hex(movie) + ".mov")
precondition(third.0[1] != movieCache)
third.1(nil,["error":true])
waitFor("failure badge") { overlay.label == "live_photo.badge_load_failed" }
precondition(FileManager.default.fileExists(atPath:movieCache.path) && overlay.retry())
waitFor("retry") { PHLivePhoto.requests.count == 4 }
third.1(p1,[:])
settle()
precondition(overlay.busy && overlay.photo == nil)
PHLivePhoto.requests[3].1(nil,["cancel":true])
waitFor("cancel") { !overlay.busy }
precondition(overlay.label != "live_photo.badge_load_failed")
let d = BearyCrypto.sha256Hex("PHOTO4")
viewer.show(d,movie)
waitFor("missing still") { !overlay.busy }
precondition(overlay.label == "live_photo.waiting" && FakeSession.calls == 0)
_ = store("PHOTO4")
failExtension = "heic"
precondition(overlay.startPlayback())
waitFor("failed write") { !overlay.busy }
precondition(overlay.label == "live_photo.badge_load_failed" && PHLivePhoto.requests.count == 4)
failExtension = ""
try Data("bad-cache".utf8).write(to:movieCache)
precondition(overlay.startPlayback())
waitFor("corrupt cache recovered") { PHLivePhoto.requests.count == 5 }
precondition(BearyCloudKitSync.verifyMediaFile(at:movieCache,expectedHash:movie))
precondition(try! Data(contentsOf:dir.appendingPathComponent(movie)) == Data("encrypted".utf8))
precondition(try! Data(contentsOf:dir.appendingPathComponent(a)) == Data("PHOTO1".utf8))
precondition(clearFixture() == 0)
viewer.show(d,movie)
waitFor("new after retirement") { PHLivePhoto.requests.count == 6 }
PHLivePhoto.requests[4].1(p1,[:])
settle()
precondition(overlay.busy)
BearyAPI.shared.authEpoch += 1
PHLivePhoto.requests[5].1(p2,[:])
waitFor("stale auth") { !overlay.busy }
precondition(overlay.photo == nil)
viewer.show(a,store("invalid"))
waitFor("invalid MOV") { !overlay.busy }
precondition(overlay.label == "live_photo.badge_load_failed")
viewer.show(a,"legacy")
waitFor("guest") { !overlay.busy }
precondition(overlay.label == "live_photo.waiting" && FakeSession.calls == 0)
BearyImageLoader.shared.currentAccountId = 7
BearyAPI.shared.authAccountId = 7
FakeSession.mime = "text/html"
viewer.show(a,"legacy")
waitFor("bad MIME") { !overlay.busy }
precondition(overlay.label == "live_photo.badge_load_failed" && FakeSession.calls == 1)
FakeSession.mime = "video/quicktime"
precondition(overlay.startPlayback())
waitFor("legacy") { PHLivePhoto.requests.count == 7 }
viewer.imageKeys = []
viewer.updateLiveOverlay()
PHLivePhoto.requests[6].1(p1,[:])
settle()
precondition(overlay.isHidden && overlay.photo == nil && FakeSession.calls == 2)

// An occupied metadata slot must not pin diskQueue. A third job waits for
// capacity, then advances only once the cancelled reader actually exits.
let loader = BearyLivePhotoLoader.shared
let slow = store("MOV:slow"), fast = store("MOV:fast")
let slowView = BearyLivePhotoView(), peer = BearyLivePhotoView(), fastView = BearyLivePhotoView()
Metadata.hold = ["slow", "blocked", "queued"]
slowView.configure(staticKey:a,liveKey:slow)
peer.configure(staticKey:a,liveKey:slow)
waitFor("slow started") { Metadata.held["slow"]?.count == 1 }
slowView.display(false)
fastView.configure(staticKey:b,liveKey:fast)
waitFor("B before A") { PHLivePhoto.requests.count == 8 }
precondition(Metadata.cancelled.isEmpty && peer.busy && !slowView.busy)
PHLivePhoto.requests[7].1(p2,[:])
waitFor("visible B ready while A held") { fastView.photo === p2 }
let blocked = BearyLivePhotoView(), queued = BearyLivePhotoView()
blocked.configure(staticKey:a,liveKey:store("MOV:blocked"))
waitFor("second occupied") { Metadata.held["blocked"] != nil }
queued.configure(staticKey:a,liveKey:store("MOV:queued"))
let missing = BearyLivePhotoView()
missing.configure(staticKey:a,liveKey:BearyCrypto.sha256Hex("MOV:missing"))
waitFor("disk barrier") { missing.isWaitingForLocalPair }
precondition(!Metadata.starts.contains("queued"))
peer.clear()
waitFor("logical cancellation") { Metadata.cancelled == ["slow"] }
loader.fence()
precondition(Metadata.active.count == 2 && !Metadata.starts.contains("queued"))
Metadata.held["slow"]![0]("old")
waitFor("queued starts after reader exit") { Metadata.held["queued"] != nil }
blocked.clear()
queued.clear()
slowView.display(true)
loader.fence()
precondition(Metadata.held["slow"]?.count == 1 && Metadata.active.count == 2)
Metadata.held["blocked"]![0](nil)
Metadata.held["queued"]![0](nil)
waitFor("resumed exact slot") { Metadata.held["slow"]?.count == 2 }
Metadata.held["slow"]![0]("old")
Metadata.held["slow"]![1]("slow")
waitFor("only replacement assembles") { PHLivePhoto.requests.count == 9 }
precondition(try! Data(contentsOf:PHLivePhoto.requests[8].0[0]) == Data("PHOTO1slow".utf8))
slowView.clear()
waitFor("withdrawn PH") { PHLivePhoto.cancelled.contains(9) }
precondition(!PHLivePhoto.cancelled.contains(1) && PHLivePhoto.cancelled.contains(5)
             && PHLivePhoto.cancelled.contains(7))

// Real lease handles, including callbacks during cancellation and retirement.
var events = [String]()
func record(_ label:String) -> (BearyLivePhotoLoader.Outcome) -> Void {
    { result in
        precondition(Thread.isMainThread)
        switch result {
        case .ready: events.append(label + "+")
        case .cancelled: events.append(label + "-")
        default: preconditionFailure("unexpected outcome")
        }
    }
}
let pair = store("MOV:shared")
let start = loader.bind(staticKey:a,liveKey:pair,contentMode:.aspectFit)
let x = start(record("x"))!, y = start(record("y"))!
waitFor("shared PH") { PHLivePhoto.requests.count == 10 }
x.cancel()
x.cancel()
waitFor("exactly one release") { events == ["x-"] }
precondition(!PHLivePhoto.cancelled.contains(10))
PHLivePhoto.requests[9].1(p1,["degraded":true])
y.cancel()
waitFor("last release") { events == ["x-","y-"] && PHLivePhoto.cancelled.contains(10) }
let z = start(record("z"))!
waitFor("new same-key PH") { PHLivePhoto.requests.count == 11 }
PHLivePhoto.requests[9].1(p1,[:])
PHLivePhoto.requests[9].1(nil,["cancel":true])
PHLivePhoto.requests[10].1(p2,[:])
PHLivePhoto.requests[10].1(nil,["error":true])
waitFor("stale ignored") { events.last == "z+" }
z.cancel()
var cachePhoto:PHLivePhoto?
let cached = start { if case .ready(let p) = $0 { cachePhoto = p } }
precondition(cached == nil && cachePhoto === p2)
precondition(PHLivePhoto.cancelled.filter { $0 == 10 }.count == 1)

let fill = loader.bind(staticKey:a,liveKey:pair,contentMode:.aspectFill)
var early:BearyLivePhotoLoader.Lease?
PHLivePhoto.beforeReturn = { _ in early?.cancel() }
early = fill(record("early"))
waitFor("withdraw before PH returns ID") { PHLivePhoto.cancelled.contains(12) && events.last == "early-" }
precondition(PHLivePhoto.modes[11] == .aspectFill)
PHLivePhoto.beforeReturn = { handler in handler(p2,[:]) }
let inline = fill(record("inline"))
waitFor("inline completion") { events.last == "inline+" }
inline?.cancel()
let reentrant = loader.bind(staticKey:b,liveKey:pair,contentMode:.aspectFill)
var last:BearyLivePhotoLoader.Lease?
let firstLease = reentrant { outcome in record("first")(outcome); last?.cancel() }
last = reentrant(record("last"))
waitFor("reentrant") { PHLivePhoto.requests.count == 14 }
PHLivePhoto.requests[13].1(p1,[:])
waitFor("cancel during delivery") { events.last == "last-" }
firstLease?.cancel()
precondition(events == ["x-","y-","z+","early-","inline+","first+","last-"])
precondition(!PHLivePhoto.cancelled.contains(13) && !PHLivePhoto.cancelled.contains(14))

let recycled = BearyLivePhotoView()
recycled.display(false)
recycled.configure(staticKey:a,liveKey:store("MOV:discarded"))
recycled.configure(staticKey:b,liveKey:store("MOV:replacement"))
recycled.display(true)
waitFor("only visible binding starts") { PHLivePhoto.requests.count == 15 }
recycled.display(false)
recycled.configure(staticKey:a,liveKey:store("MOV:private"))
BearyAPI.shared.authEpoch += 1
recycled.display(true)
PHLivePhoto.requests[14].1(p1,[:])
waitFor("old visibility retired") { PHLivePhoto.cancelled.contains(15) }
precondition(recycled.isHidden && recycled.photo == nil && !Metadata.starts.contains("discarded")
             && !Metadata.starts.contains("private"))

// Recovery stays silent, bound to its evidence and original owner.
let recovery = BearyLivePhotoView(), recovered = BearyCrypto.sha256Hex("MOV:recovered")
recovery.configure(staticKey:a,liveKey:recovered)
waitFor("wait for install") { recovery.isWaitingForLocalPair }
_ = store("MOV:recovered")
var owner = true
func replay() {
    recovery.retryRecoveredLocalPair(staticKey:a,liveKey:recovered,localAdmission:{ true },
                                    currentAdmission:{ true },ownerIsCurrent:{ owner })
}
BearyCloudKitSync.installed[recovered] = UUID()
replay()
waitFor("local replay") { PHLivePhoto.requests.count == 16 }
owner = false
PHLivePhoto.requests[15].1(p1,[:])
waitFor("owner stale") { recovery.isWaitingForLocalPair }
owner = true
replay()
precondition(recovery.isWaitingForLocalPair && recovery.photo == nil)
BearyCloudKitSync.installed[recovered] = UUID()
replay()
waitFor("new evidence") { PHLivePhoto.requests.count == 17 }
precondition(!recovery.busy)
PHLivePhoto.requests[16].1(p2,[:])
waitFor("silent delivery") { recovery.photo === p2 }
precondition(recovery.plays == 0 && FakeSession.calls == 2)

// Use a fresh account to avoid a verified legacy cache entry.
BearyImageLoader.shared.currentAccountId = 8
BearyAPI.shared.authAccountId = 8
FakeTask.hold = true
let legacy = loader.bind(staticKey:a,liveKey:"legacy",contentMode:.aspectFit)
let n1 = legacy(record("n1")), n2 = legacy(record("n2"))
waitFor("legacy GET") { FakeTask.started.count == 1 }
n1?.cancel()
waitFor("one network release") { events.last == "n1-" }
precondition(FakeTask.cancelled.isEmpty)
n2?.cancel()
waitFor("last network release") { FakeTask.cancelled.count == 1 && events.last == "n2-" }
FakeTask.started[0].run()
precondition(FakeTask.cancelled[0] === FakeTask.started[0])

Metadata.hold.insert("timeout")
let timeout = BearyLivePhotoView()
timeout.configure(staticKey:a,liveKey:store("MOV:timeout"))
waitFor("timeout armed") { Metadata.held["timeout"] != nil }
let began = ProcessInfo.processInfo.systemUptime
// Neither physical reader exits until explicitly acknowledged. With both
// slots stuck, pending work must time out without starting a third reader.
Metadata.hold.insert("draining")
let draining = BearyLivePhotoView(), pendingView = BearyLivePhotoView()
draining.configure(staticKey:a,liveKey:store("MOV:draining"))
waitFor("second held reader") { Metadata.held["draining"] != nil }
draining.clear()
waitFor("cancel sent without exit") { Metadata.cancelled.contains("draining") }
pendingView.configure(staticKey:b,liveKey:store("MOV:pending"))
loader.fence()
precondition(pendingView.busy && !Metadata.starts.contains("pending"))
waitFor("5 second deadline",seconds:7) { !timeout.busy && Metadata.cancelled.contains("timeout") }
waitFor("pending deadline") { !pendingView.busy }
precondition(pendingView.label == "live_photo.badge_load_failed")
precondition(!Metadata.starts.contains("pending") && Metadata.active.count == 2)
Metadata.held["draining"]![0](nil)
precondition(ProcessInfo.processInfo.systemUptime - began > 4.5)
Metadata.held["timeout"]![0]("timeout")
settle()
precondition(timeout.label == "live_photo.badge_load_failed" && PHLivePhoto.requests.count == 17)
precondition(Metadata.cancelled.filter { $0 == "timeout" }.count == 1)
precondition(try! Data(contentsOf:dir.appendingPathComponent(slow)) == Data("MOV:slow".utf8))

// Two independent pairs share one cache URL. Coalesce the first pair,
// suspend both readers and run the actual budget sweep on a third queue.
let pinnedKey = store("MOV:pinned")
let sharedMovie = bucket.appendingPathComponent(BearyCrypto.sha256Hex(pinnedKey) + ".mov")
let original = dir.appendingPathComponent(pinnedKey)
let bytes = Data("MOV:pinned".utf8)
Metadata.hold.insert("pinned")
let left = loader.bind(staticKey:a,liveKey:pinnedKey,contentMode:.aspectFit)
let right = loader.bind(staticKey:b,liveKey:pinnedKey,contentMode:.aspectFit)
let l1 = left(record("l1"))!, l2 = left(record("l2"))!, r = right(record("r"))!
waitFor("two pairs, two physical reads") { Metadata.held["pinned"]?.count == 2 }
let inputs = Metadata.files["pinned"]!
precondition(Set(inputs + [sharedMovie]).count == 3)
precondition(try! Data(contentsOf:sharedMovie) == bytes)
l1.cancel()
loader.fence()
precondition(events.last == "l1-" && !Metadata.cancelled.contains("pinned"))
func sweep() {
    var swept = false
    DispatchQueue(label:"fixture.combined-sweep").async {
        let result = BearyDiskCacheBudget.enforceCombined(bucket:"local",totalCapBytes:0)
        precondition(result.ok && result.liveTotal == 0)
        DispatchQueue.main.async { swept = true }
    }
    waitFor("combined cache swept") { swept }
}
sweep()
precondition(!FileManager.default.fileExists(atPath:sharedMovie.path))
try Data("MOV:replacement".utf8).write(to:sharedMovie,options:.atomic)
for input in inputs { precondition(try! Data(contentsOf:input) == bytes) }
l2.cancel()
waitFor("only the last left subscriber cancels") { Metadata.cancelled.contains("pinned") }
Metadata.held["pinned"]![0]("old")
Metadata.held["pinned"]![1]("pinned")
waitFor("only right pair assembles") { PHLivePhoto.requests.count == 18 }
let surviving = PHLivePhoto.requests[17]
precondition(surviving.0[1] == inputs[1] && !FileManager.default.fileExists(atPath:inputs[0].path))
precondition(try! Data(contentsOf:sharedMovie) == Data("MOV:replacement".utf8))
sweep()
precondition(try! Data(contentsOf:surviving.0[0]) == Data("PHOTO2pinned".utf8))
precondition(try! Data(contentsOf:surviving.0[1]) == bytes)
try bytes.write(to:sharedMovie,options:.atomic)
surviving.1(p2,[:])
waitFor("surviving subscriber delivered once") { events.last == "r+" }
r.cancel()
loader.fence()
precondition(Array(events.suffix(3)) == ["l1-","l2-","r+"])
precondition(surviving.0.allSatisfy { !FileManager.default.fileExists(atPath:$0.path) })
precondition(try! Data(contentsOf:sharedMovie) == bytes)
precondition(try! Data(contentsOf:original) == bytes)
precondition(Metadata.active.isEmpty && !PHLivePhoto.cancelled.contains(18))
// Retire two generations while the same movie is suspended. Neither
// cancellation may publish a result or mutate the shared cache on late exit.
let scope = store("MOV:scope")
Metadata.hold.insert("scope")
let beforeAuth = loader.bind(staticKey:a,liveKey:scope,contentMode:.aspectFill)
let authLease = beforeAuth(record("auth"))!
waitFor("auth reader") { Metadata.held["scope"]?.count == 1 }
BearyAPI.shared.authEpoch += 1
NotificationCenter.default.post(name:BearyAPI.authEpochDidChange,object:nil)
waitFor("auth retirement") { events.last == "auth-" }
precondition(beforeAuth(record("expired")) == nil && events.last == "expired-")
let beforeClear = loader.bind(staticKey:a,liveKey:scope,contentMode:.aspectFill)
let clearLease = beforeClear(record("clear"))!
waitFor("clear reader") { Metadata.held["scope"]?.count == 2 }
precondition(clearFixture() == 0)
waitFor("clear retirement") { events.last == "clear-" }
precondition(beforeClear(record("revoked")) == nil && events.last == "revoked-")
authLease.cancel()
clearLease.cancel()
loader.fence()
precondition(Metadata.cancelled.filter { $0 == "scope" }.count == 2)
let retiredFiles = Metadata.files["scope"]!
precondition(retiredFiles.allSatisfy { !FileManager.default.fileExists(atPath:$0.path) })
Metadata.held["scope"]![1]("scope")
let fresh = loader.bind(staticKey:a,liveKey:scope,contentMode:.aspectFill)
var freshFailed = false
let freshLease = fresh { outcome in
    guard case .failed = outcome else { preconditionFailure("unexpected fresh result") }
    precondition(!freshFailed)
    freshFailed = true
}!
waitFor("new reader") { Metadata.held["scope"]?.count == 3 }
let freshURL = Metadata.files["scope"]![2]
precondition(!retiredFiles.contains(freshURL))
BearyLivePhotoLoader.launchAndDrain()
Metadata.held["scope"]![0]("scope")
loader.fence()
precondition(!freshFailed && Metadata.active.count == 1)
precondition(try! Data(contentsOf:freshURL) == Data("MOV:scope".utf8))
Metadata.held["scope"]![2](nil)
waitFor("fresh exit") { freshFailed }
freshLease.cancel()
loader.fence()
precondition(Array(events.suffix(4)) == ["auth-","expired-","clear-","revoked-"])
precondition(PHLivePhoto.requests.count == 18 && Metadata.active.isEmpty)
precondition(try! Data(contentsOf:dir.appendingPathComponent(scope)) == Data("MOV:scope".utf8))
let privateInputs = dir.appendingPathComponent("BearyLiveCache/inflight-v1")
precondition(try! FileManager.default.contentsOfDirectory(atPath:privateInputs.path).isEmpty)
}
try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
defer { try? FileManager.default.removeItem(at: dir) }
try exercise()
print("PASS viewer + diary card → overlay → loader (synthetic files, fake UI, metadata, transport & PhotoKit)")
'''
if sys.argv[1:2] == ['--emit']:
    Path(sys.argv[2]).write_text(swift, encoding='utf-8')
    sys.exit(0)
with tempfile.TemporaryDirectory() as temp:
    path = Path(temp)
    emit_package = sys.argv[1:2] == ['--emit-xctest']
    if emit_package:
        path = Path(sys.argv[2])
        path.mkdir()
    if emit_package or sys.argv[1:] == ['--xctest']:
        (path/'Package.swift').write_text('''// swift-tools-version: 5.9
import PackageDescription
let package = Package(name: "LiveChecks", platforms: [.macOS(.v13), .iOS(.v17)], targets: [
    .testTarget(name: "LiveTests"), .testTarget(name: "AssetTests")
])
''')
        fixtures = path/'Tests/LiveTests'
        assets = path/'Tests/AssetTests'
        fixtures.mkdir(parents=True, exist_ok=True)
        assets.mkdir(parents=True, exist_ok=True)
        tests = swift.split('\ntry FileManager.default.createDirectory(at: dir,')[0]
        (fixtures/'LeaseTests.swift').write_text('import XCTest\n' + tests + '''
final class LeaseTests: XCTestCase {
    func testOverlayAndSharedTransport() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        try exercise()
        XCTAssertEqual(PHLivePhoto.requests.count, 18)
        XCTAssertEqual(Metadata.cancelled.sorted(), ["blocked", "draining", "pinned", "queued", "scope", "scope", "slow", "timeout"])
    }
}
''')
        # Compile the actual AVFoundation adapter against the Apple SDK. No
        # photo library permissions, project edits or user media are involved.
        (assets/'AssetTests.swift').write_text('''import XCTest
import AVFoundation
import Photos
enum BearyLivePhoto {
''' + section(source,'    static func isContentIdentifier(', '    /// timed metadata') + '''
}
final class AssetTests: XCTestCase {
''' + section(source, '    private static func movieIdentifier(', '    private static func acceptsStillIdentifier') + '''
    func testSyntheticInvalidAsset() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
        defer { try? FileManager.default.removeItem(at: url) }
        let original = Data("fixture only".utf8)
        try original.write(to: url)
        let done = expectation(description: "invalid fixture completed")
        done.assertForOverFulfill = true
        let cancel = Self.movieIdentifier(url) { value in
            XCTAssertNil(value)
            done.fulfill()
        }
        wait(for: [done], timeout: 7)
        cancel()
        XCTAssertEqual(try Data(contentsOf: url), original)
    }
    private func checkPhotoKitSignature(_ id: PHLivePhotoRequestID) {
        PHLivePhoto.cancelRequest(withRequestID: id)
    }
}
''')
        # Use actual UIKit callbacks and production viewport methods. The
        # counter replaces only the lease, leaving the app target untouched.
        (assets/'ViewportTests.swift').write_text('''#if os(iOS)
import UIKit
import PhotosUI
import XCTest
private final class ProbeLease {
    let cancel: () -> Void
    init(_ cancel: @escaping () -> Void) { self.cancel = cancel }
}
private final class Probe: UIView {
    private var viewportObservers: [NSKeyValueObservation] = []
    private var lease: ProbeLease?
    private var resumeLoad: ((Int) -> ProbeLease?)?
    private var loadToken = 0, waitingForSync = false
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let badgeView = UIView()
    private let liveView = PHLivePhotoView()
    private func stopPlayback() { liveView.stopPlayback() }
    var starts = [Int](), stops = [Int]()
    func bind() {
        resumeLoad = { [weak self] token in
            self?.starts.append(token)
            return ProbeLease { [weak self] in self?.stops.append(token) }
        }
        observeViewport()
    }
''' + section(source, '    override func layoutSubviews()', '    /// staticKey/liveKey') + section(
    source, '    private func refreshVisibility()', '    private func endLoading()') + '''
}
final class ViewportTests: XCTestCase {
    @MainActor func testNestedViewport() {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        let host = UIViewController()
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        let row = UIScrollView(frame: CGRect(x: 0, y: 0, width: 200, height: 100))
        row.contentInsetAdjustmentBehavior = .never
        row.contentSize = CGSize(width: 600, height: 100)
        let page = UIView(frame: host.view.bounds)
        let container = UIView(frame: page.bounds)
        host.view.addSubview(page)
        page.addSubview(container)
        container.addSubview(row)
        let probe = Probe(frame: CGRect(x: 0, y: 0, width: 80, height: 80))
        probe.bind()
        XCTAssertTrue(probe.starts.isEmpty)
        row.addSubview(probe)
        window.layoutIfNeeded()
        XCTAssertEqual(probe.starts.count, 1)
        row.contentOffset.x = 79
        XCTAssertTrue(probe.stops.isEmpty)
        row.contentOffset.x = 100
        XCTAssertEqual(probe.stops.count, 1)
        row.contentOffset.x = 120
        row.contentOffset.x = 0
        XCTAssertEqual(probe.starts.count, 2)
        XCTAssertEqual(Set(probe.starts).count, 2)
        // ChromePages changes isHidden on a visible non-scroll ancestor.
        // No window detach, layout or scroll may be needed to cancel.
        page.isHidden = true
        XCTAssertTrue(probe.window === window)
        XCTAssertEqual(probe.stops, probe.starts)
        container.isHidden = true
        page.isHidden = false
        XCTAssertEqual(probe.starts.count, 2)
        container.isHidden = false
        XCTAssertEqual(probe.starts.count, 3)
        page.isHidden = true
        page.isHidden = false
        XCTAssertEqual(Set(probe.starts).count, 4)
        XCTAssertEqual(probe.stops.count, 3)
        probe.removeFromSuperview()
        XCTAssertEqual(probe.stops, probe.starts)
    }
}
#endif
''')
        if emit_package:
            sys.exit(0)
        subprocess.run(['swift','test'],cwd=temp,check=True,timeout=180)
        sys.exit(0)
    (path/'main.swift').write_text(swift, encoding='utf-8')
    libs = ['-lcrypto'] if sys.platform.startswith('linux') else []
    subprocess.run(['swiftc','-swift-version','5','main.swift','-o','test',*libs],cwd=temp,check=True)
    for args in ([], ['--deny-launch']):
        subprocess.run([str(path/'test'), *args],cwd=temp,check=True,timeout=30)
