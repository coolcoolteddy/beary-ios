#!/usr/bin/env python3
"""Exercise actual viewer/overlay/loader Swift with synthetic files and framework doubles.

Run with Swift 6 on Linux (libcrypto) or macOS. No project, credentials or
network required. This does not validate real UIKit layout or PhotoKit decoding.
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
let dir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory:true)
enum BearyPaths { static let caches: URL? = dir }
enum BearyCloudKitSync {
    static func recoveredMediaInstallToken(key: String) -> UUID? { nil }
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
enum BearyLocalClearDurableState {
    typealias LocalMutationTicket = Int
    static var ticket: Int? = 1
    static let didBeginNotification = Notification.Name("clear")
    static func captureLocalMutation() -> Int? { ticket }
    static func acceptsLocalMutation(_ t:Int?) -> Bool { t != nil && t == ticket }
    static func withLocalMutation<T>(_ t:Int?,_ work:()->T) -> T? { t == ticket ? work() : nil }
}
enum BearyDiskCacheBudget {
    static let maxAge:Double = 86400
    final class Tracker {
        func reset(bucket:String) {}
        func noteWritten(bucket:String,writtenDelta:Int64) -> (needsScan:Bool,total:Int) { (true,0) }
        func recordSwept(bucket:String,total:Int64) {}
    }
    static func enforceCombined(bucket:String) -> (ok:Bool,liveTotal:Int64) { (true,0) }
}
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
    static func makeSession(maxConnectionsPerHost:Int) -> FakeSession { FakeSession() }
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
final class FakeTask: URLSessionDataTask, @unchecked Sendable {
    let run:()->Void
    init(_ work:@escaping()->Void) { run = work; super.init() }
    override func resume() { run() }
    override func cancel() {}
}
enum PHImageContentMode:Int { case aspectFit, aspectFill }
let PHLivePhotoInfoCancelledKey = "cancel"
let PHLivePhotoInfoIsDegradedKey = "degraded"
let PHLivePhotoInfoErrorKey = "error"
final class PHLivePhoto {
    typealias Handler = (PHLivePhoto?,[String:Any])->Void
    static var requests = [([URL], Handler)]()
    static func request(withResourceFileURLs urls:[URL],placeholderImage:UIImage,targetSize:CGSize,
                        contentMode:PHImageContentMode,resultHandler:@escaping Handler) -> Int {
        precondition(urls.allSatisfy { FileManager.default.fileExists(atPath:$0.path) })
        DispatchQueue.main.async { requests.append((urls,resultHandler)) }
        return 1
    }
}
struct AVMetadataKey { let rawValue:String; static let quickTimeMetadataKeyContentIdentifier = AVMetadataKey(rawValue:"raw") }
enum FixtureID { case quickTimeMetadataContentIdentifier, other }
struct AVMetadataItem { let identifier:FixtureID?; let key:Any?; let stringValue:String? }
struct Track { let metadata:[AVMetadataItem] }
struct AVAsset { let metadata:[AVMetadataItem]; let tracks:[Track] }
enum BearyLivePhoto {
''' + section(source,'    static func contentIdentifier(of asset:', '    /// timed metadata') + '''
}
''' + section(source,'final class BearyLivePhotoLoader {','    private static func movieIdentifier(') + section(source, '    private static func acceptsStillIdentifier', '    /// Keep a matching original') + r'''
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

    private static func movieIdentifier(_ file:URL) -> String? {
        guard let bytes = try? Data(contentsOf:file), bytes.starts(with:Data("MOV:".utf8)) else { return nil }
        return String(decoding:bytes.dropFirst(4),as:UTF8.self)
    }
    private static func pairedStill(_ data:Data,id:String) -> (data:Data,ext:String)? {
        guard data.starts(with:Data("PHOTO".utf8)) else { return nil }
        return (data + Data(id.utf8),"heic")
    }
}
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
func waitFor(_ reason:String,_ done:()->Bool) {
    let limit = Date().addingTimeInterval(3)
    while !done() && Date() < limit { RunLoop.main.run(until:Date().addingTimeInterval(0.005)) }
    precondition(done(),reason)
}
func settle() { RunLoop.main.run(until:Date().addingTimeInterval(0.035)) }
func store(_ text:String) -> String {
    let key = BearyCrypto.sha256Hex(text)
    try! Data(text.utf8).write(to:dir.appendingPathComponent(key))
    return key
}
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
third.1(nil,["error":true])
waitFor("failure badge") { overlay.label == "live_photo.badge_load_failed" }
precondition(FileManager.default.fileExists(atPath:third.0[1].path) && overlay.retry())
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
try Data("bad-cache".utf8).write(to:third.0[1])
precondition(overlay.startPlayback())
waitFor("corrupt cache recovered") { PHLivePhoto.requests.count == 5 }
precondition(BearyCloudKitSync.verifyMediaFile(at:third.0[1],expectedHash:movie))
precondition(try! Data(contentsOf:dir.appendingPathComponent(movie)) == Data("encrypted".utf8))
precondition(try! Data(contentsOf:dir.appendingPathComponent(a)) == Data("PHOTO1".utf8))
BearyLocalClearDurableState.ticket = nil
NotificationCenter.default.post(name:BearyLocalClearDurableState.didBeginNotification,object:nil)
BearyLocalClearDurableState.ticket = 2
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
print("PASS viewer + diary card → overlay → loader (synthetic files, fake UI, metadata, transport & PhotoKit)")
'''
with tempfile.TemporaryDirectory() as temp:
    path = Path(temp)
    (path/'main.swift').write_text(swift)
    libs = ['-lcrypto'] if sys.platform.startswith('linux') else []
    subprocess.run(['swiftc','-swift-version','5','main.swift','-o','test',*libs],cwd=temp,check=True)
    subprocess.run([str(path/'test'),str(path)],cwd=temp,check=True,timeout=30)
