#!/usr/bin/env python3
"""Run the Swift settings -> sheet -> row actions with synthetic UI, defaults and transport."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1] / 'ios/App/App'


def source(name):
    return (root / ('Beary' + name + '.swift')).read_text(encoding='utf8')


def part(s, a, b):
    start = s.index(a)
    return s[start:s.index(b, start)]


settings = source('SettingsViewControllerFeedback')
vc = source('WishWallViewController')
cell = source('WishWallCell')
api = source('WishWallAPI')
assert 'button: wishButton' in settings and 'action: #selector(openWishWallPage)' in settings
assert 'action: #selector(moreTapped)' in cell and 'moreButton.isHidden = wish.isMine' in cell
assert 'config.httpCookieStorage = nil' in api and 'config.httpShouldSetCookies = false' in api
assert 'anonymousSession.dataTask(with: request)' in api and 'SessionManager' not in api

swift = r'''
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
enum BearyAPI { static let baseURL = URL(string: "https://wall.invalid")! }
enum BearyWishWallDeviceID { static var shared = "fixture-device" }
enum SessionManager { static var mockAccount = 1 }
// Fixed SHA-256 fixture prefixes. Run the actual device-key conversion without CryptoKit.
enum SHA256 {
    static func hash(data:Data) -> [UInt8] {
        switch String(decoding:data,as:UTF8.self) {
        case "fixture-device": return [0x80,0xb2,0xf8,0x97,0xe9,0x3e,0x81,0xf7]
        case "another-device": return [0x52,0x57,0x94,0x5e,0xfc,0x1e,0x16,0x7b]
        default: fatalError("unknown synthetic scope")
        }
    }
}
class UserDefaults {
    static let standard = UserDefaults()
    var values: [String:Any] = [:]
    var reads = 0
    func array(forKey key:String) -> [Any]? { reads += 1; return values[key] as? [Any] }
    func stringArray(forKey key:String) -> [String]? { reads += 1; return values[key] as? [String] }
    func set(_ value:Any, forKey key:String) { values[key] = value }
}
enum DispatchQueue {
    static let main = Jobs()
    class Jobs {
        var jobs: [() -> Void] = []
        func async(_ job: @escaping () -> Void) { jobs.append(job) }
        func drain() { while !jobs.isEmpty { jobs.removeFirst()() } }
    }
}
class URLSessionConfiguration {
    static var ephemeral: URLSessionConfiguration { .init() }
    var httpCookieStorage: Int? = 1, urlCredentialStorage: Int? = 1
    var httpShouldSetCookies = true, waitsForConnectivity = true
    var timeoutIntervalForResource = 0, timeoutIntervalForRequest = 0
}
class URLSession {
    typealias Reply = (Data?, URLResponse?, Error?) -> Void
    static var requests: [(URLSession, URLRequest, Reply)] = []
    var cancelled = false
    init(configuration c: URLSessionConfiguration) {
        precondition(c.httpCookieStorage == nil && !c.httpShouldSetCookies && c.urlCredentialStorage == nil)
    }
    func invalidateAndCancel() { cancelled = true }
    func dataTask(with request:URLRequest, completionHandler: @escaping Reply) -> Task {
        precondition(!cancelled && request.url?.host == "wall.invalid" && request.url?.query == nil)
        precondition(request.value(forHTTPHeaderField: "Cookie") == nil)
        precondition(request.value(forHTTPHeaderField: "Authorization") == nil)
        return Task { Self.requests.append((self,request,completionHandler)) }
    }
    struct Task { let resume: () -> Void }
}
''' + source('Broadcast') + part(source('JSON'), 'enum BearyJSON', '// MARK:') + part(
    source('Colors'), 'extension Int {\n    /// 饱和', 'extension UserDefaults') + api[api.index('struct BearyWish:'):] + r'''
enum BearyToast {
    static var messages: [String] = []
    static func show(in view: Field, message:String) { messages.append(message) }
}
enum BearyConfirmSheet {
    struct Action {
        enum Style { case `default`, cancel, destructive }
        var title:String, style:Style, handler:(() -> Void)? = nil, iconName:String? = nil
    }
    static var options: [Action] = []
    static func showGrouped(from: Screen,title:String,message:String?,groups:[[Action]]) {
        options = groups.flatMap { $0 }
    }
    static func show(from: Screen,title:String,message:String?,actions:[Action]) { options = actions }
    static func tap(_ key:String) { options.first { $0.title == key }!.handler!() }
}
enum UIApplication { static let didBecomeActiveNotification = Notification.Name("SyntheticDidBecomeActive") }
class Screen {
    var isBeingDismissed = false
    let view = Field()
    func viewDidLoad() {}
    func viewWillAppear(_ animated:Bool) {}
    func viewWillDisappear(_ animated:Bool) {}
    func viewDidDisappear(_ animated:Bool) {}
}
class Field {
    func startAnimating() {}
    func stopAnimating() {}
    var reloads = 0
    func reloadData() { reloads += 1 }
    func layoutIfNeeded() {}
}
class UITableViewCell {}
class BearyWishWallCell: UITableViewCell {
    var onMore: (() -> Void)?, onVote: ((Int) -> Void)?, onToggleExpand: (() -> Void)?
    var id = 0
    func configure(with wish:BearyWish,isExpanded:Bool,isVoteBusy:Bool,tableWidth:Int) { id = wish.id }
''' + part(cell, '    @objc private func moreTapped', '    @objc private func downTapped').replace('@objc private ', '') + r'''
}
struct IndexPath { let row:Int, section:Int }
class UITableView: Field {
    enum Animation { case none }
    let bounds = (width:375,height:800)
    func reloadRows(at:[IndexPath],with:Animation) {}
    func dequeueReusableCell(withIdentifier:String,for:IndexPath) -> UITableViewCell { BearyWishWallCell() }
}
enum BearySystemSheet {
    static var wall: BearyWishWallViewController!
    static func present(_ vc:BearyWishWallViewController, from:Settings) {
        wall = vc
        vc.viewDidLoad()
        vc.viewWillAppear(false)
    }
}
class Settings {
    func topmostViewController() -> Settings { self }
''' + part(source('ChromePages'), '    func presentWishWall()', '    /// 占位页懒建') + part(settings, '    @objc func openWishWallPage()', '    /// 常见问题子页').replace('@objc ', '') + r'''
}
final class BearyWishWallViewController: Screen {
    let tableView = UITableView(), loadingIndicator = Field()
    func refreshEmptyState() {}
    var sizes = 0
    func updatePreferredContentSize() { sizes += 1 }
    func missConfirmationEvents() { NotificationCenter.default.removeObserver(moderationObservers[0]) }
    struct WishSubmission {
        var id = UUID(), pageID = UUID()
        var session = (isCurrent:true, dummy:0)
    }
    func finishSubmission() {}
    func verifySubmission(_ request:WishSubmission,rowID:Int,rows:[BearyWish]?) {}
    func row(_ i:Int) -> BearyWishWallCell {
        tableView(tableView,cellForRowAt:IndexPath(row:i,section:0)) as! BearyWishWallCell
    }
    var ids:[Int] { (0..<tableView(tableView, numberOfRowsInSection:0)).map { row($0).id } }
    override func viewDidLoad() {
''' + part(vc,'        for name in [BearyWishWallModeration.didConfirm','    override func viewDidLayoutSubviews') + part(
    vc, '    private var wishes:', '    // 仅在本控制器') + part(
    vc, '    private var expandedWishIds', '    private let tableView') + part(
    vc, '    @objc private func retryTapped', '    @objc private func startTapped').replace('@objc private ', '') + part(
    vc, '    private func loadWishes(', '    private func refreshEmptyState') + part(
    vc, '    private func vote(', '    /// 停靠键盘') + part(
    vc, '    func tableView(_ tableView: UITableView, numberOfRows', '    func tableView(_ tableView: UITableView, didHighlight') + r'''
}
let db = UserDefaults.standard
let queue = DispatchQueue.main
typealias Sheet = BearyConfirmSheet
func reply(_ status:Int, _ body:String, index:Int = 0, error:Error? = nil, drain:Bool = true) {
    let (_,request,callback) = URLSession.requests.remove(at:index)
    callback(Data(body.utf8),HTTPURLResponse(url:request.url!,statusCode:status,httpVersion:nil,headerFields:nil),error)
    if drain { queue.drain() }
}
func list(_ order:[Int] = [1,2,3,4], override:[Int:String] = [:]) {
    let request = URLSession.requests.last!.1
    precondition(request.httpMethod == "GET" && request.url?.path == "/beary/api/wishes")
    precondition(request.value(forHTTPHeaderField:"X-Beary-Device-Id") == BearyWishWallDeviceID.shared)
    let rows = order.map { id -> [String:Any] in
        var row:[String:Any] = ["id":id,"title":"fixture","status":"active","created_at":10,"up_count":1,"down_count":0]
        if id < 4 { row["author_key"] = id == 2 ? "u123" : "d0123456789abcdef" }
        else { row["author_id"] = 123 }
        if let key = override[id] { row["author_key"] = key }
        return row
    }
    reply(200,String(decoding: try! JSONSerialization.data(withJSONObject:["wishes":rows]),as:UTF8.self),
          index:URLSession.requests.count - 1)
}
func openWall() -> BearyWishWallViewController {
    precondition(URLSession.requests.isEmpty)
    BearyToast.messages = []
    Settings().openWishWallPage()
    precondition(URLSession.requests.count == 1)
    list()
    return BearySystemSheet.wall
}
func tap(_ cell:BearyWishWallCell, _ reason:String? = nil) {
    Sheet.options = []
    cell.moreTapped()
    if Sheet.options.isEmpty { return }
    if let reason {
        Sheet.tap("wishwall.report")
        precondition(Sheet.options.count == 5)
        Sheet.tap("wishwall.report_reason_" + reason)
    } else {
        Sheet.tap("wishwall.block_author")
        Sheet.tap("wishwall.block_author")
    }
}
func checkPost(_ path:String,_ fields:[String:Any]) {
    let request = URLSession.requests.last!.1
    precondition(request.httpMethod == "POST" && request.url?.path == "/beary/api/wishes/" + path)
    var body = fields
    body["device_id"] = "fixture-device"
    let actual = try! JSONSerialization.jsonObject(with:request.httpBody!)
    let canonical = { (object:Any) in try! JSONSerialization.data(withJSONObject:object,options:.sortedKeys) }
    precondition(canonical(actual) == canonical(body), path)
}
let all = [1,2,3,4]
let pending = "wishwall.pendingBlockWishIds", keys = "wishwall.blockedAuthorKeys", hidden = "wishwall.hiddenWishIds"
let scope = "d80b2f897e93e81f7"
precondition(BearyWishWallModeration.ownAuthorKey == scope)
let reports = hidden + ".confirmed." + scope
let blocks = keys + ".confirmed." + scope
let reportOK = #"{"ok":true,"duplicate":false}"#
let duplicateOK = #"{"ok":true,"duplicate":true}"#
let failed = "common.operation_failed_retry", slow = "repeated.too_frequent_retry_later"
let blocked = "wishwall.toast_blocked", reported = "wishwall.toast_reported"
let okA = #"{"ok":true,"author_key":"d0123456789abcdef"}"#
let okB = #"{"ok":true,"author_key":"u123"}"#
let invalid = [(200,""),(200,"<html>"),(200,"{}"),(200,#"{"ok":false}"#),
               (200,#"{"ok":true,"error":"denied"}"#),(400,#"{"error":"already_reported"}"#),
               (401,okA),(403,okA),(429,okA),(500,okA)]
precondition(URLSession.requests.isEmpty)
db.values = [pending:[99], keys:["historic"], hidden:[71]]
let wall = openWall()
precondition(wall.ids == all && (db.array(forKey:pending) as? [Int]) == [99])
for (status,body) in invalid + [(200,okA),(200,#"{"ok":true}"#),(200,#"{"ok":true,"duplicate":"true"}"#),
                                (200,#"{"ok":true,"duplicate":false,"error":"bad"}"#),(404,reportOK)] {
    for reason in ["spam","other","harassment","violation"] {
        let item = wall.row(0)
        tap(item,reason)
        tap(item,"other")
        precondition(URLSession.requests.count == 1)
        checkPost("1/report",["reason":reason])
        reply(status,body)
        precondition(wall.ids == all && BearyToast.messages.last == (status == 429 ? slow : "wishwall.toast_report_failed"))
    }
}
tap(wall.row(0),"spam")
reply(403,#"{"error":"cannot report own"}"#)
precondition(BearyToast.messages.last == "wishwall.toast_own_wish" && wall.ids == all)
precondition((db.array(forKey:hidden) as? [Int]) == [71])
print("PASS settings -> list -> more -> report, 4 reasons, duplicate taps, rejected replies, retry")
for (status,body) in invalid + [(200,reportOK),(200,#"{"ok":true,"duplicate":false,"author_key":"d0123456789abcdef"}"#),
                               (200,okB),(200,#"{"ok":true}"#),(200,#"{"author_key":"d0123456789abcdef"}"#),
                               (200,#"{"ok":false,"author_key":"d0123456789abcdef"}"#)] {
    BearyToast.messages = []
    let item = wall.row(0)
    tap(item)
    tap(item)
    precondition(URLSession.requests.count == 1 && wall.ids == [2,4] && BearyToast.messages.isEmpty)
    checkPost("1/block",[:])
    reply(status,body)
    precondition(wall.ids == all && BearyToast.messages == [status == 429 ? slow : failed])
    precondition(db.stringArray(forKey:keys) == ["historic"] && (db.array(forKey:pending) as? [Int]) == [99])
}
for key in ["u123","u1","d0123456789abcdef","dAABBCCDDEEFF0011"] {
    precondition(BearyWish.opaqueKey(key) == key)
}
let badKeys = ["", " ", "u0","u01","u-1","u+1","u１２","u1.0","ufoo","123","dnot-hash",
               "d0123456789abcde","d0123456789abcdef0","d0123456789abcdeg","d0123456789abcdef\n",
               "fixture-self","00000000-0000-0000-0000-000000000000"]
for key in badKeys + [scope, "d0123456789ABCDEF"] {
    if badKeys.contains(key) { precondition(BearyWish.opaqueKey(key) == nil) }
    tap(wall.row(0))
    precondition(wall.ids == [2,4])
    checkPost("1/block",[:])
    let body = try! JSONSerialization.data(withJSONObject:["ok":true,"author_key":key])
    reply(200,String(decoding:body,as:UTF8.self))
    precondition(wall.ids == all && BearyToast.messages.last == failed)
}
// Old deployments may return author_id only. Never manufacture u123 or post to an unknown author.
tap(wall.row(3))
precondition(URLSession.requests.isEmpty && wall.ids == all && BearyToast.messages.last == failed)
for key in badKeys {
    wall.retryTapped()
    list(override:[4:key])
    tap(wall.row(3))
    precondition(URLSession.requests.isEmpty && wall.ids == all && BearyToast.messages.last == failed)
}
wall.retryTapped()
list()
precondition(db.values.count == 3 && db.array(forKey:blocks) == nil && db.array(forKey:reports) == nil)
precondition(db.stringArray(forKey:keys) == ["historic"])
print("PASS optimistic block, no early success, rollback, unknown or conflicting target, legacy data")
let a = wall.row(0)
a.upTapped()
a.upTapped()
precondition(URLSession.requests.count == 1)
checkPost("1/vote",["vote":1])
tap(a)
reply(200,#"{"ok":true,"up":2,"down":0,"my_vote":1}"#)
wall.row(0).upTapped()
checkPost("2/vote",["vote":1])
reply(429,"{}",index:1)
wall.retryTapped()
list([3,4,2,1])
precondition(wall.ids == [4,2])
tap(wall.row(1))
precondition(wall.ids == [4])
reply(200,okB,index:1)
precondition(BearyToast.messages.last == blocked)
reply(0,"",error:URLError(.timedOut))
precondition(wall.ids == [3,4,1] && db.stringArray(forKey:blocks) == ["u123"] && db.stringArray(forKey:keys) == ["historic"])
print("PASS vote while filtered, reordered refresh, concurrent authors, timeout restores only pending rows")
let next = openWall()
precondition(next.ids == [1,3,4])
tap(next.row(0),"spam")
tap(next.row(0))
reply(200,reportOK)
precondition(BearyToast.messages.last == reported)
reply(503,okA)
precondition(next.ids == [3,4])
tap(next.row(0))
reply(200,okA)
precondition(next.ids == [4] && BearyToast.messages.last == blocked)
next.retryTapped()
list(override:[4:"u456"])
tap(next.row(0))
reply(200,#"{"ok":true,"author_key":"u456"}"#)
precondition(next.ids.isEmpty)
let reopened = openWall()
reopened.retryTapped()
list(override:[4:"u456"])
precondition(reopened.ids.isEmpty)
precondition((db.array(forKey:hidden) as? [Int]) == [71] && (db.array(forKey:reports) as? [Int]) == [1])
precondition(db.stringArray(forKey:keys) == ["historic"] && db.stringArray(forKey:blocks) == ["u123","d0123456789abcdef","u456"])
print("PASS report retained through block failure, confirmed keys and individual hides survive reopening")
db.values = [:]
let old = openWall()
tap(old.row(1),"other")
tap(old.row(0))
old.viewWillDisappear(false)
old.viewWillAppear(false)
precondition(!URLSession.requests[0].0.cancelled)
Settings().openWishWallPage()
let newWall = BearySystemSheet.wall!
old.isBeingDismissed = true
old.viewWillDisappear(false)
old.viewDidDisappear(false)
precondition(URLSession.requests[0].0.cancelled && URLSession.requests[1].0.cancelled && !URLSession.requests[2].0.cancelled)
reply(200,reportOK,error:URLError(.cancelled))
reply(200,okA,error:URLError(.cancelled))
list()
precondition(db.values.isEmpty && newWall.ids == all && BearyToast.messages.isEmpty && URLSession.requests.isEmpty)
print("PASS dismissal cancels only this sheet, no ACK on cancellation, no toasts or replay")

// Queue a valid ACK, then dismiss and release the entire wall before running the main jobs.
func dismiss(_ screen:BearyWishWallViewController) {
    screen.isBeingDismissed = true
    screen.viewWillDisappear(false)
    screen.viewDidDisappear(false)
    BearySystemSheet.wall = nil
}
weak var released:BearyWishWallViewController?
do {
    let transient = openWall()
    released = transient
    tap(transient.row(1),"violation")
    tap(transient.row(0))
    reply(200,duplicateOK,drain:false)
    reply(200,okA,drain:false)
    precondition(db.values.isEmpty && queue.jobs.count == 2)
    dismiss(transient)
}
precondition(released == nil)
SessionManager.mockAccount += 1
queue.drain()
precondition(BearyToast.messages.isEmpty && (db.array(forKey:reports) as? [Int]) == [2])
precondition(db.stringArray(forKey:blocks) == ["d0123456789abcdef"])
precondition(openWall().ids == [4])
BearyWishWallDeviceID.shared = "another-device"
precondition(openWall().ids == all)
BearyWishWallDeviceID.shared = "fixture-device"
precondition(openWall().ids == [4])
print("PASS queued ACK survives dismissal and deinit, duplicate report, same device after account change, isolated other device")

db.values = [:]
let changed = openWall()
tap(changed.row(0),"spam")
tap(changed.row(1))
reply(200,reportOK,drain:false)
reply(200,okB,drain:false)
BearyWishWallDeviceID.shared = "another-device"
queue.drain()
precondition(changed.ids == all && db.values.isEmpty && BearyToast.messages.isEmpty)
tap(changed.row(1))
queue.drain()
precondition(URLSession.requests.isEmpty && db.values.isEmpty && changed.ids == all)
BearyWishWallDeviceID.shared = "fixture-device"
let late = openWall()
tap(late.row(0),"other")
tap(late.row(1))
dismiss(late)
reply(200,reportOK)
reply(200,okB)
precondition((db.array(forKey:reports) as? [Int]) == [1] && db.stringArray(forKey:blocks) == ["u123"])
precondition(BearyToast.messages.isEmpty)
print("PASS device replacement rejects stale completion and submission, valid ACK after close commits without UI")

db.values = [:]
let fresh = openWall()
fresh.retryTapped()
reply(200,#"{"ok":false,"wishes":[]}"#)
precondition(fresh.ids == all && db.values.isEmpty)
fresh.retryTapped()
list([1,1])
precondition(fresh.ids == all && db.values.isEmpty)
tap(fresh.row(0),"other")
tap(fresh.row(1))
fresh.retryTapped()
list([])
precondition(db.values.isEmpty && fresh.ids.isEmpty)
fresh.retryTapped()
list([4])
precondition(db.values.isEmpty && fresh.ids == [4])
reply(0,"",error:URLError(.timedOut))
reply(200,#"{"ok":false,"author_key":"u123"}"#)
precondition(db.values.isEmpty && !BearyToast.messages.contains(reported) && !BearyToast.messages.contains(blocked))
fresh.retryTapped()
list()
precondition(fresh.ids == all)
tap(fresh.row(0))
fresh.retryTapped()
list(override:[1:"u789"])
reply(200,okA)
precondition(fresh.ids == all && db.values.isEmpty && BearyToast.messages.last == failed)
print("PASS fresh empty or partial GET creates no ACK, refresh target conflict rejected")

fresh.retryTapped()
BearyWishWallDeviceID.shared = "another-device"
reply(200,#"{"wishes":[]}"#)
precondition(db.values.isEmpty && fresh.ids.isEmpty)
BearyWishWallDeviceID.shared = "fixture-device"
let original:[String:Any] = [pending:[3,99],keys:["u123","historical-only"],hidden:[71]]
db.values = original
let legacy = openWall()
precondition(legacy.ids == [1] && BearyWishWallModeration.unconfirmedLegacyBlockIDs == [3,99])
legacy.retryTapped()
list([1,2,3,4,71,99],override:[4:"historical-only"])
precondition(legacy.ids == [1] && URLSession.requests.isEmpty && BearyToast.messages.isEmpty)
legacy.retryTapped()
list([])
precondition(BearyWishWallModeration.unconfirmedLegacyBlockIDs == [3,99] && db.values.count == 3)
legacy.retryTapped()
list()
tap(legacy.row(0),"other")
reply(200,duplicateOK)
precondition(legacy.ids.isEmpty && URLSession.requests.isEmpty)
for (key,value) in original {
    let bytes = { (v:Any) in try! JSONSerialization.data(withJSONObject:v) }
    precondition(bytes(value) == bytes(db.values[key]!))
}
precondition(db.values.count == 4 && (db.array(forKey:reports) as? [Int]) == [1])
precondition(openWall().ids.isEmpty && URLSession.requests.isEmpty && BearyToast.messages.isEmpty)
print("PASS legacy u keys, old rows, hidden IDs and unconfirmed IDs remain read-only, no replay or inferred success")

// Reopen before the old sheet receives its ACK. Exercise real store writes and Foundation notifications.
typealias Store = BearyWishWallModeration
final class Events { var count = 0 }
let events = Events()
let token = NotificationCenter.default.addObserver(forName: Store.didConfirm,object:nil,queue:nil) { event in
    precondition(Thread.isMainThread && event.object == nil && event.userInfo == nil)
    events.count += 1
}
func reopen(_ screenshot:Bool = false) -> BearyWishWallViewController {
    if screenshot { Settings().presentWishWall() } else { Settings().openWishWallPage() }
    list()
    return BearySystemSheet.wall
}
func prepared(_ cell:BearyWishWallCell, report:Bool) -> () -> Void {
    cell.moreTapped()
    Sheet.tap(report ? "wishwall.report" : "wishwall.block_author")
    return Sheet.options.first { $0.title == (report ? "wishwall.report_reason_spam" : "wishwall.block_author") }!.handler!
}
db.values = [:]
do {
    let sender = openWall()
    tap(sender.row(1),"spam")
    tap(sender.row(0))
    dismiss(sender)
}
let cached = reopen()
let screenshot = reopen(true)
let obsolete = [cached.row(0),cached.row(1),cached.row(2)]
let actions = obsolete.flatMap { [prepared($0,report:true),prepared($0,report:false)] }
let before = cached.sizes
let first = Store.revision
precondition(cached.ids == all && screenshot.ids == all && URLSession.requests.count == 2)
reply(200,reportOK)
precondition(cached.ids == [1,3,4] && screenshot.ids == cached.ids && events.count == 1)
reply(200,okA)
precondition(cached.ids == [4] && screenshot.ids == [4] && cached.sizes == before+2)
precondition(cached.tableView.reloads == cached.sizes && Store.revision == first+2 && events.count == 2)
let reads = db.reads
for _ in 0..<5 { precondition(cached.ids == [4]) }
for cell in obsolete {
    cell.upTapped()
    cell.onToggleExpand?()
    Sheet.options = []
    cell.moreTapped()
    precondition(Sheet.options.isEmpty)
}
for action in actions { action() }
precondition(db.reads == reads && BearyToast.messages.isEmpty && URLSession.requests.isEmpty)
print("PASS A closes, B and screenshot sheet load stale GET, A report/block ACKs immediately resize both; stale cells and queued actions rejected, no per-row defaults reads")

db.values = [:]
do {
    let sender = openWall()
    tap(sender.row(1),"other")
    tap(sender.row(0))
    dismiss(sender)
    let b = reopen()
    let n = b.sizes
    precondition(b.ids == all && events.count == 2)
    reply(429,reportOK)
    reply(0,"",error:URLError(.cancelled))
    precondition(events.count == 2 && db.values.isEmpty && b.ids == all && b.sizes == n)
    precondition(BearyToast.messages.isEmpty && URLSession.requests.isEmpty)
}
print("PASS no ACK, 429 and cancellation leave the already reopened sheet untouched")

db.values = [:]
do {
    let a = openWall()
    tap(a.row(1),"other")
    tap(a.row(0))
    dismiss(a)
    let b = reopen()
    tap(b.row(1),"other")
    tap(b.row(0))
    dismiss(b)
    let c = reopen()
    c.retryTapped()
    let n = events.count
    reply(200,reportOK)
    reply(200,okA)
    precondition(c.ids == [4] && events.count == n+2)
    let sizes = c.sizes
    reply(200,duplicateOK)
    reply(200,okA)
    precondition(c.sizes == sizes && events.count == n+2 && URLSession.requests.count == 1)
    list()
    precondition(c.ids == [4] && events.count == n+2 && URLSession.requests.isEmpty && BearyToast.messages.isEmpty)
}
print("PASS fast reopen, duplicate ACKs emit no extra change; GET arriving after ACK cannot restore hidden rows")

db.values = [:]
do {
    let a = openWall()
    tap(a.row(1),"spam")
    dismiss(a)
    let b = reopen()
    tap(b.row(0))
    reply(200,reportOK)
    precondition(b.ids == [4])
    reply(429,"{}")
    precondition(b.ids == [1,3,4] && BearyToast.messages.last == slow && URLSession.requests.isEmpty)
}
print("PASS another sheet's report survives rollback of the current temporary block")

db.values = [:]
do {
    let a = openWall()
    tap(a.row(1),"spam")
    dismiss(a)
    let sameScope = reopen()
    BearyWishWallDeviceID.shared = "another-device"
    let other = reopen()
    let n = other.sizes, count = events.count
    tap(other.row(0))
    reply(200,reportOK)
    precondition(events.count == count && db.values.isEmpty && sameScope.ids == all)
    reply(200,okA)
    precondition(events.count == count+1 && other.ids == [2,4] && sameScope.ids == all)
    sameScope.row(0).upTapped()
    precondition(other.sizes > n && URLSession.requests.isEmpty)
    BearyWishWallDeviceID.shared = "fixture-device"
    precondition(openWall().ids == all)
}
print("PASS actual device scope changed, stale sender ACK ignored and other device confirmations isolated")

// Simulate a missed event without modifying the store, revision or the production action path.
for mode in ["appear","resume","vote","report","block"] {
    db.values = [:]
    let a = openWall()
    tap(a.row(0))
    dismiss(a)
    let b = reopen()
    let cell = b.row(0)
    let action = prepared(cell,report:mode == "report")
    b.missConfirmationEvents()
    reply(200,okA)
    precondition(b.ids == all)
    switch mode {
    case "appear": b.viewWillAppear(false)
    case "resume": NotificationCenter.default.post(name:UIApplication.didBecomeActiveNotification,object:nil)
    case "vote": cell.upTapped()
    default: action()
    }
    precondition(b.ids == [2,4] && URLSession.requests.isEmpty && BearyToast.messages.isEmpty)
    dismiss(b)
}
NotificationCenter.default.removeObserver(token)
print("PASS entry, resume and each individual action reconcile a missed notification from the existing store")
'''
with tempfile.TemporaryDirectory() as directory:
    entry = Path(directory) / 'main.swift'
    entry.write_text(swift, encoding='utf8')
    subprocess.run(['swift', '-swift-version', '5', str(entry)], check=True)
