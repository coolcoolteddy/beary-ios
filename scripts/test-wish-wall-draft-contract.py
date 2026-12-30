#!/usr/bin/env python3
"""Exercise the Wish Wall Swift submit path with synthetic UI and transport.

python3 scripts/test-wish-wall-draft-contract.py requires Swift 5.9+.
Use --source-only for the wiring checks on machines without Swift.
"""
import argparse
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1] / "ios/App/App"
form = (root / "BearyWishWallFormView.swift").read_text(encoding="utf-8")
vc = (root / "BearyWishWallViewController.swift").read_text(encoding="utf-8")
api = (root / "BearyWishWallAPI.swift").read_text(encoding="utf-8")


def section(source, start, end):
    a = source.index(start)
    return source[a:source.index(end, a)]


for file in ("BearyChromePages", "BearySettingsViewControllerFeedback"):
    assert "BearySystemSheet.present(BearyWishWallViewController()," in (root / (file + ".swift")).read_text(encoding="utf-8")
assert "titleField.addTarget(self, action: #selector(titleChanged), for: .editingChanged)" in form
assert "submitButton.addTarget(self, action: #selector(submitTapped), for: .touchUpInside)" in form
assert "cancelButton.addTarget(self, action: #selector(cancelTapped), for: .touchUpInside)" in form
assert "detailTextView.delegate = self" in form and "delegate: self" in section(form, "BearyFormField.configure(", "titleField.accessibilityLabel")
assert "startButton.addTarget(self, action: #selector(startTapped)" in vc
assert "config.httpCookieStorage = nil" in api and "config.httpShouldSetCookies = false" in api
assert "anonymousSession.dataTask(with: request)" in api
assert vc.count("api.createWish(") == vc.count("formView.reset()") == 1
assert "titleField.markedTextRange == nil, detailTextView.markedTextRange == nil" in form
assert "self.pendingWish == .posting(request.id)" in vc and "pendingWish == .checking(request.id)" in vc
assert "pageID == request.pageID && isFormOpen" in vc and vc.count("guard request.session.isCurrent") == 2
assert "formID == request.formID" in vc and "formView.input == request.input" in vc
assert "BearyLocalClearDurableState.acceptsLocalMutation(clearTicket)" in vc
assert "rows: try? result.get()" in vc and "request.matches($0, rowID: rowID)" in vc
assert "result.request.input == input" in vc and '(row.authorKey ?? "").isEmpty || row.isMine' in vc


# Lift the production input, delegates, lifecycle, callbacks, POST and GET.
# Supply synthetic controls, session, clear, device, moderation, dispatch and socket.
swift = r'''
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
enum DispatchQueue {
    static let main = Jobs()
    final class Jobs {
        var jobs: [() -> Void] = []
        func async(_ job: @escaping () -> Void) { jobs.append(job) }
        func drain() { while !jobs.isEmpty { jobs.removeFirst()() } }
    }
}
final class SessionManager {
    static let shared = SessionManager()
    struct User { var id: Int }
    var currentUser: User?
    var currentSessionGeneration = 1
    var currentAuthEpoch = 2
}
enum BearyLocalClearDurableState {
    static var generation: Int? = 1
    static func captureLocalMutation() -> Int? { generation }
    static func acceptsLocalMutation(_ ticket: Int?) -> Bool { ticket != nil && ticket == generation }
}
enum BearyAPI { static let baseURL = URL(string: "https://synthetic.invalid")! }
enum BearyWishWallDeviceID { static let shared = "synthetic" }
''' + section(api, "struct BearyWish: Decodable", "    var netVotes:") + "}\n" + section(
    api, "enum BearyWishWallError:", "/// 投票回包") + section(
    api, "private struct BearyWishErrorBody", "/// 许愿墙原生客户端") + r'''
enum BearyWishWallModeration {
    static let ownAuthorKey = "synthetic-mine"
    static let revision: UInt64 = 0
    static func visibleWishes(in rows: [BearyWish]) -> [BearyWish] { rows }
}
enum BearyToast { static func show(in view: Field, message: String) {} }
final class BearyWishWallAPI {
    typealias Reply = (Data?, Int, Error?) -> Void
    let deviceID = BearyWishWallDeviceID.shared
    var isCurrentDevice: Bool { deviceID == BearyWishWallDeviceID.shared }
    var isClosed = false
    func close() { isClosed = true }
    static var lists: [Reply] = []
    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()
    static var sent: [URLRequest] = []
    static var replies: [Reply] = []
    func perform(_ request: URLRequest, completion: @escaping Reply) {
        precondition(request.url?.host == "synthetic.invalid")
        if request.httpMethod == "GET" {
            precondition(request.value(forHTTPHeaderField: "X-Beary-Device-Id") == "synthetic")
            Self.lists.append(completion)
            return
        }
        Self.sent.append(request)
        Self.replies.append(completion)
    }
''' + section(api, "    func fetchWishes(", "    /// 投票／改投") + section(
    api, "    private static func mapErrorBody(", "\n}\n") + r'''
}
protocol UITextFieldDelegate {}
protocol UITextViewDelegate {}
final class Field {
    var markedTextRange: Int?
    var text: String! = ""
    var isHidden = false
    var isEnabled = true
    func becomeFirstResponder() {}
    func endEditing(_ force: Bool) {}
    func startAnimating() {}
    func stopAnimating() {}
    func reloadData() {}
    func layoutIfNeeded() {}
}
typealias UITextField = Field
typealias UITextView = Field
extension String { var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) } }
final class BearyWishWallFormView {
    let titleField = Field(), detailTextView = Field(), detailPlaceholderLabel = Field(), submitButton = Field()
    var error: String?
    var isHidden = false
    func updateCounts() {}
    func hideError() { error = nil }
    func showError(_ message: String) { error = message }
''' + section(form, "    static let titleMaxLength", "    /// 说明输入区") + section(
    form, "    struct Input:", "    private let titleLabel") + section(
    form, "    var input:", "    func showError") + section(
    form, "    func setSubmitting", "    private func buildViews") + form[
    form.index("    @objc private func titleChanged"):].replace("@objc private func", "func") + r'''
class Screen {
    let view = Field()
    var isBeingDismissed = false
    func viewDidDisappear(_ animated: Bool) {}
    func viewWillAppear(_ animated: Bool) {}
    func viewWillDisappear(_ animated: Bool) {}
}
final class Wall: Screen {
    let api = BearyWishWallAPI()
    var appliedRevision: UInt64?
    var visibleWishes: [BearyWish] { wishes }
    var blocking: [Int: BearyWishBlockTarget] = [:]
    let formView = BearyWishWallFormView()
    let loadingIndicator = Field(), tableView = Field()
    var open: Bool { isFormOpen }
    func refreshEmptyState() {}
    func updatePreferredContentSize() {}
    func initialLoad() { loadWishes() }
    func bind() {
''' + section(vc, "        formView.isHidden = true", "        formView.onHeightChange") + "\n    }\n" + section(
    vc, "    private var wishes", "    private var expandedWishIds") + section(
    vc, "    override func viewWillAppear", "    override func viewDidLayoutSubviews") + section(
    vc, "    @objc private func startTapped", "        startButton.setTitle(").replace("@objc private func", "func") + "\n    }\n" + section(
    vc, "    private func loadWishes(", "    private func refreshEmptyState") + section(
    vc, "    private func submitWish(", "    /// 投票：") + section(
    vc, "    private func reconcileModeration(", "    /// 停靠键盘") + r'''
}
typealias API = BearyWishWallAPI
let session = SessionManager.shared
let queue = DispatchQueue.main
func fixture(_ title: String = " A ", _ detail: String = " old\n") -> Wall {
    API.sent = []
    API.replies = []
    API.lists = []
    let wall = Wall()
    wall.bind()
    wall.viewWillAppear(false)
    wall.startTapped()
    wall.formView.titleField.text = title
    wall.formView.detailTextView.text = detail
    return wall
}
func submit(_ wall: Wall) {
    let form = wall.formView
    form.submitTapped()
    form.submitTapped()
    precondition(API.sent.count == 1 && !form.submitButton.isEnabled)
}
func reply(_ body: String = #"{"id":3}"#, status: Int = 200, error: Error? = nil, index: Int = 0) {
    API.replies[index](Data(body.utf8), status, error)
    queue.drain()
}
func row(id: Int = 3, title: String = "A", detail: String = " old\n",
         key: String? = "synthetic-mine", author: Int = 0) -> [String: Any] {
    var result: [String: Any] = ["id": id, "title": title, "detail": detail, "author_id": author,
                               "status": "active", "created_at": 42, "up_count": 0, "down_count": 0]
    result["author_key"] = key
    return result
}
func list(_ rows: [[String: Any]] = [row()], index: Int = 0) {
    API.lists[index](try! JSONSerialization.data(withJSONObject: ["wishes": rows]), 200, nil)
    queue.drain()
}

do {
    let wall = fixture()
    submit(wall)
    let sent = API.sent[0]
    let fields = try! JSONSerialization.jsonObject(with: sent.httpBody!) as! [String: String]
    precondition(fields == ["title":"A", "detail":" old\n", "device_id":"synthetic"])
    precondition(sent.httpMethod == "POST" && sent.url?.path == "/beary/api/wishes")
    precondition(wall.formView.titleField.text == " A " && wall.open)
    reply()
    precondition(wall.open && !wall.formView.submitButton.isEnabled)
    list()
    precondition(!wall.open && wall.formView.titleField.text.isEmpty && wall.formView.detailTextView.text.isEmpty)
    precondition(API.lists.count == 1 && wall.formView.submitButton.isEnabled)
}
do {
    let wall = fixture(" \n")
    let f = wall.formView
    f.submitTapped()
    precondition(API.sent.isEmpty && f.error == "wishwall.error_empty_title" && wall.open)
    f.titleField.text = String(repeating: "a", count: 101)
    f.submitTapped()
    precondition(API.sent.isEmpty && f.error == "wishwall.error_length")
    f.titleField.text = "A"
    f.detailTextView.text = String(repeating: "d", count: 2001)
    f.submitTapped()
    precondition(API.sent.isEmpty && f.error == "wishwall.error_length")
}
for title in [true, false] {
    let wall = fixture()
    let form = wall.formView
    let field = title ? form.titleField : form.detailTextView
    field.markedTextRange = 1
    form.submitTapped()
    precondition(API.sent.isEmpty)
    field.markedTextRange = nil
    submit(wall)
    reply()
    field.markedTextRange = 2
    list()
    precondition(wall.open && form.titleField.text == " A " && form.detailTextView.text == " old\n")
}
typealias Change = (Wall, BearyWishWallFormView) -> Void
let edits: [(String, Change)] = [
    ("append", { _, f in f.titleField.text = " AB"; f.titleChanged() }),
    ("replace", { _, f in f.detailTextView.text = "new"; f.textViewDidChange(f.detailTextView) }),
    ("title ABA", { _, f in f.titleField.text = "B"; f.titleChanged(); f.titleField.text = " A "; f.titleChanged() }),
    ("detail ABA", { _, f in f.detailTextView.text = ""; f.textViewDidChange(f.detailTextView)
        f.detailTextView.text = " old\n"; f.textViewDidChange(f.detailTextView) }),
    ("replace same title", { _, f in _ = f.textField(f.titleField,
        shouldChangeCharactersIn: NSRange(location: 0, length: 3), replacementString: " A ") }),
    ("replace same detail", { _, f in _ = f.textView(f.detailTextView,
        shouldChangeTextIn: NSRange(location: 0, length: 5), replacementText: " old\n") }),
    ("trim collision", { _, f in f.titleField.text = "A" }),
    ("without event", { _, f in f.detailTextView.text = "other" }),
    ("leave", { wall, _ in wall.viewWillDisappear(false) }),
    ("return", { wall, _ in wall.viewWillDisappear(false); wall.viewWillAppear(false) }),
    ("cancel", { _, f in f.cancelTapped() }),
    ("reopen", { wall, f in f.cancelTapped(); wall.startTapped() }),
]
let invalidations: [(String, Change)] = [
    ("user", { _, _ in session.currentUser = .init(id: (session.currentUser?.id ?? 0) + 1) }),
    ("session", { _, _ in session.currentSessionGeneration += 1 }),
    ("auth", { _, _ in session.currentAuthEpoch += 1 }),
    ("clear", { _, _ in BearyLocalClearDurableState.generation = (BearyLocalClearDurableState.generation ?? 0) + 1 }),
]
func preserves(_ cases: [(String, Change)], invalidatesSession: Bool) {
    for (name, change) in cases {
        for duringList in [false, true] {
            let wall = fixture()
            let f = wall.formView
            submit(wall)
            API.replies[0](Data(#"{"id":3}"#.utf8), 200, nil)
            if duringList { queue.drain() }
            precondition(wall.open && !f.submitButton.isEnabled, name)
            change(wall, f)
            f.submitTapped()
            let before = (f.titleField.text!, f.detailTextView.text!, wall.open)
            queue.drain()
            let shouldLoad = duringList || !invalidatesSession
            precondition(API.lists.count == (shouldLoad ? 1 : 0), name)
            if shouldLoad { list() }
            precondition(before == (f.titleField.text!, f.detailTextView.text!, wall.open), name)
            precondition(f.error == nil && f.submitButton.isEnabled && API.sent.count == 1, name)
            if name == "return" || name == "reopen" || name == "leave" || name == "cancel" {
                if name == "leave" { wall.viewWillAppear(false) }
                if name == "cancel" { wall.startTapped() }
                f.submitTapped()
                precondition(f.error == "wishwall.already_submitted" && API.sent.count == 1)
                if name == "return" { f.titleField.text = "B" } else { f.titleChanged() }
                f.submitTapped()
                precondition(API.sent.count == 2)
            }
        }
    }
}
preserves(edits, invalidatesSession: false)
preserves(invalidations, invalidatesSession: true)
do {
    let wall = fixture()
    submit(wall)
    wall.isBeingDismissed = true
    wall.viewWillDisappear(false)
    wall.viewDidDisappear(false)
    reply()
    precondition(wall.api.isClosed && API.lists.isEmpty && wall.formView.titleField.text == " A ")
}

for title in [true, false] {
    let t = String(repeating: "t", count: 100), d = String(repeating: "d", count: 2000)
    let wall = fixture(t, d)
    submit(wall)
    let f = wall.formView
    if title {
        precondition(!f.textField(f.titleField, shouldChangeCharactersIn: NSRange(location: 100, length: 0), replacementString: "!"))
    } else {
        precondition(!f.textView(f.detailTextView, shouldChangeTextIn: NSRange(location: 2000, length: 0), replacementText: "!"))
    }
    reply()
    list([row(title: t, detail: d)])
    precondition(wall.open && f.titleField.text.count == 100 && f.detailTextView.text.count == 2000)
}
for body in ["", "{}", #"{"ok":false,"id":7}"#, #"{"ok":true,"error":"bad wish"}"#, #"{"id":0}"#] {
    let wall = fixture()
    submit(wall)
    reply(body)
    precondition(API.lists.isEmpty && wall.open && wall.formView.error == "wishwall.publish_unconfirmed")
    precondition(wall.formView.titleField.text == " A ")
}
do {
    let wall = fixture()
    let f = wall.formView
    submit(wall)
    f.detailTextView.text = "new"
    f.textViewDidChange(f.detailTextView)
    reply()
    list()
    precondition(wall.open && f.detailTextView.text == "new")
    f.submitTapped()
    reply() // duplicate POST A callback
    list()  // duplicate GET A callback
    precondition(API.sent.count == 2 && !f.submitButton.isEnabled && f.detailTextView.text == "new")
    reply(index: 1)
    list(index: 1) // same title dedup, id 3 is still A
    precondition(wall.open && f.error == "wishwall.publish_unconfirmed" && f.detailTextView.text == "new")
    f.submitTapped()
    reply(#"{"id":4}"#, index: 2)
    list(index: 1) // old list during the new check
    precondition(!f.submitButton.isEnabled)
    list([row(id: 4, detail: "new")], index: 2)
    precondition(API.sent.count == 3 && !wall.open && f.detailTextView.text.isEmpty)
}
do {
    let wall = fixture()
    let f = wall.formView
    submit(wall)
    f.detailTextView.text = "new"
    f.textViewDidChange(f.detailTextView)
    reply(error: URLError(.timedOut))
    precondition(f.detailTextView.text == "new" && f.error == "wishwall.publish_unconfirmed")
    precondition(f.submitButton.isEnabled && API.sent.count == 1 && API.lists.isEmpty)
    f.submitTapped()
    reply(error: URLError(.cancelled), index: 1)
    precondition(wall.open && f.submitButton.isEnabled && f.error != nil && f.detailTextView.text == "new")
    f.submitTapped()
    reply(#"{"ok":true}"#, index: 2)
    list([row(detail: "new", key: "someone-else")])
    precondition(wall.open && f.detailTextView.text == "new" && f.error != nil)
    f.submitTapped()
    reply(#"{"ok":true}"#, index: 3)
    list([row(detail: "new")], index: 1)
    precondition(API.sent.count == 4 && wall.open && f.detailTextView.text == "new") // ok-only
    f.submitTapped()
    reply(#"{"ok":true,"id":3}"#, index: 4)
    list([row(detail: "new", key: nil)], index: 2)
    precondition(API.sent.count == 5 && !wall.open)
}
let mismatches: [[[String: Any]]] = [[], [row(id: 0)], [row(id: 4)], [row(), row()], [row(key: "someone-else")],
             [row(key: "u123")], [row(author: 1)], [row(key: nil, author: 7)], [row(title: "B")], [row(detail: "other")]]
for rows in mismatches {
    let wall = fixture()
    submit(wall)
    reply()
    list(rows)
    precondition(wall.open && wall.formView.error == "wishwall.publish_unconfirmed")
    precondition(wall.formView.titleField.text == " A " && wall.formView.detailTextView.text == " old\n")
}
for duringList in [true, false] {
    let wall = fixture()
    let f = wall.formView
    submit(wall)
    if duringList { reply() }
    f.cancelTapped()
    wall.startTapped()
    if duringList { list([]) } else { reply(error: URLError(.timedOut)) }
    precondition(wall.open && f.error == nil && f.submitButton.isEnabled)
    f.submitTapped()
    precondition(API.sent.count == 1 && f.error == "wishwall.publish_unconfirmed")
    f.submitTapped()
    precondition(API.sent.count == 2)
}
for body in [#"{"error":"bad wish"}"#, #"{"error":"content_blocked"}"#] {
    let wall = fixture()
    submit(wall)
    let f = wall.formView
    f.detailTextView.text = "new"
    f.textViewDidChange(f.detailTextView)
    reply(body, status: 400)
    precondition(wall.open && f.error == "wishwall.error_publish_failed" && f.detailTextView.text == "new")
}
for status in [0, 200, 204, 408, 500] {
    let wall = fixture()
    submit(wall)
    API.replies[0](nil, status, nil)
    queue.drain()
    precondition(wall.open && wall.formView.error == "wishwall.publish_unconfirmed")
    precondition(API.sent.count == 1 && API.lists.isEmpty && wall.formView.titleField.text == " A ")
}
do {
    let wall = fixture()
    submit(wall)
    reply(error: BearyWishWallError.disabled)
    precondition(wall.open && wall.formView.error == "common.feature_maintenance")
    precondition(API.sent.count == 1 && API.lists.isEmpty && wall.formView.titleField.text == " A ")
}
for (status, body, message) in [
    (429, "{}", "repeated.too_frequent_retry_later"), (400, #"{"error":"bad wish"}"#, "wishwall.error_length"),
    (400, #"{"error":"content_blocked"}"#, "wishwall.error_content_blocked"),
    (403, "{}", "wishwall.error_publish_failed"), (503, "{}", "wishwall.publish_unconfirmed")
] {
    let wall = fixture()
    submit(wall)
    reply(body, status: status)
    precondition(wall.open && wall.formView.error == message && wall.formView.titleField.text == " A ")
    wall.formView.submitTapped()
    reply(index: 1)
    list()
    precondition(!wall.open && API.sent.count == 2)
}
for alreadyLoading in [true, false] {
    let wall = fixture()
    if alreadyLoading { wall.initialLoad() }
    submit(wall)
    reply()
    precondition(API.lists.count == 1)
    if alreadyLoading { list() } else { API.lists[0](nil, 503, nil); queue.drain() }
    precondition(wall.open && wall.formView.submitButton.isEnabled && wall.formView.titleField.text == " A ")
    precondition(wall.formView.error == "wishwall.publish_unconfirmed")
}
print("Wish Wall Swift entry checks passed with synthetic dependencies")
'''

if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--source-only", action="store_true")
    args = parser.parse_args()
    print("Wish Wall source checks passed")
    if not args.source_only:
        with tempfile.TemporaryDirectory() as folder:
            entry = Path(folder) / "main.swift"
            entry.write_text(swift, encoding="utf-8")
            subprocess.run(["swift", "-swift-version", "5", str(entry)], check=True)
