#!/usr/bin/env python3
"""Run the timeline entry point, prefetcher and budget with a stepped synthetic queue.
Counters measure loadDetailed calls. No production network or image cache is used.
"""
from pathlib import Path
import subprocess
import tempfile

app = Path(__file__).resolve().parents[1] / 'ios/App/App'


def section(file, first, end):
    text = (app / ('Beary' + file + '.swift')).read_text()
    start = text.index(first)
    return text[start:text.index(end, start)]


path = section('NativeConnectivity', 'final class BearyReachability {', '    private init() {}')
snapshot = path[path.index('    var pathSnapshot:'):] if '    var pathSnapshot:' in path else ''
swift = r'''
import Foundation
struct Entry {
    var images:[String]?
    var imgDims:[String:[Int]]? = nil
    var isFaceLocked = false, placeholder:Bool? = nil, isMine:Bool? = nil
    var authorId = 7, isPublic:Bool? = nil
}
enum UIScreen { static let main = Screen(); struct Screen { let scale:CGFloat = 2 } }
class SessionManager {
    static let shared = SessionManager(), localAccountId = -1
    struct User { var id = 7 }
    var currentUser: User? = User()
}
class BearyReachability:NSObject {
    static let shared = BearyReachability()
    let lock = NSLock()
    var isPathKnown = true, isOnline = true, isConstrained = false, isWiFi = true
    func start() {}
''' + snapshot + r'''
}
extension Notification.Name { static let bearyReachabilityDidChange = Notification.Name("path") }
extension Double { static func now() -> Double { 0 } }
class DispatchQueue {
    enum Q { case utility }
    static let main = DispatchQueue(label:"test",qos:.utility)
    static var tasks:[()->Void] = []
    init(label:String,qos:Q) {}
    func asyncAfter(deadline:Double,execute:@escaping ()->Void) { Self.tasks.append(execute) }
    func async(execute:@escaping ()->Void) { Self.tasks.append(execute) }
    static func step(_ count:Int) { for _ in 0..<count { tasks.removeFirst()() } }
    static func drain() { while !tasks.isEmpty { step(1) } }
}
enum BearyImageURLs {
    static func imageURL(key:String,thumb:Bool) -> URL? {
        precondition(!thumb)
        return key == "bundle" ? nil : URL(fileURLWithPath:"/fixture/" + key)
    }
}
class URLSessionDataTask {
    var cancelled = false
    func cancel() { cancelled = true }
}
class BearyImageLoader {
    static let shared = BearyImageLoader(), diskCacheMaxAge:TimeInterval = 86400
    var currentAccountId:Int? = 7
    var calls:[String] = [], callbacks:[(Result<Int,NSError>)->Void] = [], tasks:[URLSessionDataTask] = []
    var cacheHit = false
    var cancelDuringCollection = false
    func isUnsyncedLocalImage(url:URL)->Bool {
        if cancelDuringCollection { cancelDuringCollection = false; BearyImagePrefetcher.shared.cancel() }
        return url.lastPathComponent == "absent"
    }
    func loadDetailed(url:URL, downsampleToWidth:CGFloat, completion:@escaping(Result<Int,NSError>)->Void) -> URLSessionDataTask? {
        calls.append(url.lastPathComponent)
        callbacks.append(completion)
        if cacheHit { return nil }
        let task = URLSessionDataTask()
        tasks.append(task)
        return task
    }
    func reset() { calls = []; callbacks = []; tasks = []; cacheHit = false; currentAccountId = 7 }
}
''' + section('ImageStrip','func bearyStripWidth(forImageSize','/// 图片条捏合') + section(
    'NativeImagePrefetch','struct BearyImagePrefetchBudget {','private var bearyImageTaskKey:') + r'''
struct Section { let entries:[Entry] }
struct Table { var indexPathsForVisibleRows:[IndexPath]? = [IndexPath(indexes:[0,0])] }
struct Timeline {
    let tableView = Table()
    let sections:[Section]
    func currentSections() -> [Section] { sections }
    func tableIndexPath(forEntryRow row:Int,section:Int) -> IndexPath { IndexPath(indexes:[section,row]) }
''' + section('TimelineViewController','    func prefetchNextScreen() {','    /// 动画批 11 号离屏') + r'''
}
let p = BearyImagePrefetcher.shared, net = BearyReachability.shared, loader = BearyImageLoader.shared
let queue = DispatchQueue.self
var errors = 0
func check(_ condition:Bool,_ label:String) {
    if !condition { errors += 1; print("FAIL",label,loader.calls) }
}
func update(_ wifi:Bool = true, online:Bool = true, limited:Bool = false, known:Bool = true, notify:Bool = true) {
    net.isWiFi = wifi; net.isPathKnown = known; net.isOnline = online; net.isConstrained = limited
    if notify { NotificationCenter.default.post(name:.bearyReachabilityDidChange,object:net) }
}
let rows = (0..<12).map { Entry(images:["a\($0)","b\($0)"]) }
let wifiKeys = rows.prefix(8).flatMap { $0.images! }
let cellKeys = ["a0","a1","a2","a3"]
func send(_ rows:[Entry]) {
    Timeline(sections:[Section(entries:[Entry(images:["visible"])]),Section(entries:rows)]).prefetchNextScreen()
}
func reset() {
    p.cancel(); queue.drain(); loader.reset(); update()
}
for count in [0,1,4,8] {
    reset()
    send(rows)
    queue.step(count)
    let prior = loader.tasks
    update(false)
    queue.drain()
    let expected = count < 4 ? cellKeys : Array(wifiKeys.prefix(count))
    print("Wi-Fi → cellular after",count,"new calls",loader.calls.count-count,"total",loader.calls.count)
    check(loader.calls == expected,"switch \(count)")
    check(prior.allSatisfy { !$0.cancelled },"keep started")
}
reset(); send(rows); update(false,notify:false); queue.drain()
check(loader.calls == cellKeys,"monitor updated before main notification")
reset(); send(rows); queue.drain(); check(loader.calls == wifiKeys,"stable Wi-Fi")
reset(); update(false); send(rows); queue.drain(); check(loader.calls == cellKeys,"stable cellular")
reset(); send(rows); queue.step(1); update(limited:true); queue.drain()
check(loader.calls == ["a0"],"constrained")
reset(); send(rows); update(online:false); queue.drain(); check(loader.calls.isEmpty,"offline")
update(false); send(rows); queue.drain(); check(loader.calls == cellKeys,"dropped items requeue")
reset(); update(known:false); send(rows); queue.drain(); check(loader.calls.isEmpty,"unknown")
update(false); queue.drain(); check(loader.calls == cellKeys,"first report")
reset(); send(rows); queue.step(2); update(false); queue.drain()
check(loader.calls == ["a0","b0","a1","a2"],"two admitted leave two")
reset(); loader.cacheHit = true; send(rows); queue.step(4)
for callback in loader.callbacks { callback(.failure(NSError(domain:"fixture",code:1))) }
update(false); queue.drain(); check(loader.calls.count == 4,"nil task or completed still counts")
reset()
send([Entry(images:["locked"],isFaceLocked:true),Entry(images:["placeholder"],placeholder:true),
      Entry(images:["private"],authorId:99),Entry(images:["absent","extra"]),Entry(images:["late"])])
update(false); queue.drain(); check(loader.calls.isEmpty,"row and first slot before filtering")
reset(); send([Entry(images:["","b"]),Entry(images:["bundle","c"]),Entry(images:["public"],authorId:99,isPublic:true),
               Entry(images:["local"],authorId:-1),Entry(images:["past"])])
update(false); queue.drain(); check(loader.calls == ["public","local"],"URL and owner gates")
reset()
let repeated = [Entry(images:["x","z"]), Entry(images:["y","x"]), Entry(images:["z"]), Entry(images:["z"])]
send(repeated); update(false); queue.drain(); check(loader.calls == ["x","y","z"],"later valid duplicate")
reset(); send(repeated); queue.drain(); check(loader.calls == ["x","z","y"],"same-batch duplicate")
reset(); send(rows); p.cancel(); queue.drain(); check(loader.calls.isEmpty,"cancel queued")
reset(); send(rows); loader.currentAccountId = 8; queue.drain(); check(loader.calls.isEmpty,"changed account")
reset()
let one = [Entry(images:["repeat"])]
send(one); queue.drain()
let old = loader.callbacks[0]
p.cancel(); send(one); old(.success(1)); send(one); queue.drain()
check(loader.calls.count == 2,"stale callback cannot remove replacement")
loader.callbacks.last?(.failure(NSError(domain:"fixture",code:2)))
send(one); queue.drain(); check(loader.calls.count == 3,"stale success cannot warm")
loader.callbacks.last?(.success(1))
send(one); queue.drain(); check(loader.calls.count == 3,"current success warms")
reset()
let batch = Array(rows.prefix(8))
send(batch); p.cancel(); send(batch); queue.step(16); send(batch)
check(queue.tasks.count == 16,"stale queued work cannot remove pending")
queue.drain(); check(loader.calls == wifiKeys,"replacement starts once")
reset(); loader.cancelDuringCollection = true; send(rows); queue.drain()
check(loader.calls.isEmpty,"cancel during collection")
print("failed assertions",errors)
exit(errors == 0 ? 0 : 1)
'''
with tempfile.TemporaryDirectory() as tmp:
    Path(tmp, 'main.swift').write_text(swift)
    subprocess.run(['swiftc','-swift-version','5','main.swift','-o','probe'],cwd=tmp,check=True)
    raise SystemExit(subprocess.run(['./probe'],cwd=tmp,timeout=30).returncode)
