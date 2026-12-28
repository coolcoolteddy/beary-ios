"""Synthetic FIFO traces. With Swift installed also run the production submit body."""
from pathlib import Path
import json
import shutil
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
src = (root / "ios/App/App/BearyEmotePickerSheet.swift").read_text(encoding="utf8")
body = src[src.index("    private static var submitBusy"):src.index("\n}\n\nfinal class BearyEmotePickerSheet")]
keys = src[src.index("    static func currentKey("):src.index("    static let chipPopDuration")]
assert "generationByEntry" not in body and "pendingByEntry" not in body and "confirmedMineByEntry" not in body
assert body.index("completion(nil)") < body.index("state.latest === ticket") < body.index("alignments.removeValue")
assert "alignments[entryId] === state, state.owner.active" in body
assert "guard !delivered" in body and "precondition(Thread.isMainThread)" in body
assert "BearySyncRouter.allowsBearyServerSync" in body and "SessionManager.shared.isLoggedIn" in body
assert "owner: intent.owner" in src
lock = (root / "ios/App/App/BearyDiaryLock.swift").read_text(encoding="utf8")
identity = lock.split("struct MutationIdentity", 1)[1].split("final class MutationPage", 1)[0]
for predicate in ("manager.currentUser?.id == accountId", "manager.currentSessionGeneration == session",
                  "manager.currentAuthEpoch == auth", "acceptsLocalMutation(clear)",
                  "currentClearEpoch == cloud", "rowOwnerGeneration == ownerGeneration"):
    assert predicate in identity
assert body.count("alignments[entryId] === state, state.owner.active") == 2

swift = """
import Foundation
struct EmoteCount { let emote: String?; let count: Int; let mine: Bool? }
struct Entry { let id: String?; var emotes: [EmoteCount]? }
var epoch = 0
enum BearyDiaryLock {
    struct MutationIdentity {
        let captured = epoch
        var active: Bool { captured == epoch }
    }
}
class SessionManager { static let shared = SessionManager(); var isLoggedIn = true }
enum BearySyncRouter { static var cloud = false; static func allowsBearyServerSync(accountId: Int) -> Bool { cloud } }
enum BearyDiaryPin { static func pinAccountId(for entry: Entry) -> Int { 1 } }
enum BearyConnectivity { static var isOffline = false }
var events = [String]()
enum BearyOfflineOutbox {
    static func enqueueEmote(entryId: String, mineKeys: [String]) {
        events.append("retry " + entryId + " " + mineKeys.joined())
    }
}
enum Reply { case success, failure }
var replies = [(Reply) -> Void]()
class BearyAPI {
    static let shared = BearyAPI()
    func postEmote(id: String, emote: String, completion: @escaping (Reply) -> Void) {
        events.append("send " + id + " " + emote)
        replies.append(completion)
    }
}
enum BearyBearResponse {
    static let validKeys: Set<String> = ["hug", "love", "agree"]
""" + keys + body + """
    static func check(_ count: Int) {
        precondition(alignments.count == count && alignments[""] == nil)
        if count == 0 { precondition(!submitBusy && submitQueue.isEmpty) }
    }
}
func pick(_ id: String, _ key: String, _ prior: String = "", then: @escaping () -> Void = {}) {
    let old = Entry(id: id, emotes: prior.isEmpty ? [] : [EmoteCount(emote: prior, count: 1, mine: true)])
    let saved = BearyBearResponse.applying(key: key, to: old)
    BearyBearResponse.submit(previous: old, updated: saved, owner: .init()) { rollback in
        precondition(rollback == nil)
        events.append("done " + id)
        then()
    }
}
func reply(_ i: Int, _ result: Reply) {
    var finished = false
    replies[i](result)
    DispatchQueue.main.async { finished = true }
    let limit = Date().addingTimeInterval(2)
    while !finished && Date() < limit { RunLoop.main.run(until: Date().addingTimeInterval(0.001)) }
    precondition(finished)
}
for i in 0..<1000 {
    pick(String(i), "hug")
    BearyBearResponse.check(0)
}
precondition(events.count == 1000)
events.removeAll()
"""

# Reference model for hosts without Swift. Compare both implementations to
# explicit event sequences, including absence of stale sends and retries.
slots, queue, replies, events = {}, [], [], []
epoch = 0
busy = cloud = offline = False
logged_in = True

def pick(id, key, prior="", then=lambda: None):
    ticket = object()
    if id:
        if id not in slots or slots[id][0] != epoch:
            slots[id] = [epoch, {prior} if prior else set(), ticket]
        slots[id][2] = ticket
    state = slots.get(id)
    target = set() if prior == key else {key}

    def finish():
        global busy
        events.append("done " + id)
        then()
        if state and slots.get(id) is state and state[2] is ticket:
            del slots[id]
        busy = False
        if queue:
            queue.pop(0)()

    def step():
        global busy
        busy = True
        if not state or state[0] != epoch or not logged_in or not cloud:
            return finish()
        if offline:
            events.append("retry " + id + " " + "".join(target))
            return finish()
        diff = sorted(state[1] - target) + sorted(target - state[1])
        if not diff:
            return finish()
        toggle = diff[0]
        events.append("send " + id + " " + toggle)
        consumed = False

        def receive(ok):
            nonlocal consumed
            if consumed:
                return
            consumed = True
            if state[0] != epoch:
                return finish()
            if ok:
                state[1].symmetric_difference_update({toggle})
                return step()
            if state[2] is ticket:
                events.append("retry " + id + " " + "".join(target))
            finish()
        replies.append(receive)
    if busy:
        queue.append(step)
    else:
        step()

for i in range(1000):
    pick(str(i), "hug")
    assert not slots and not busy
assert len(events) == 1000
events.clear()

def check(count, expected):
    global swift
    assert events == expected, events
    assert len(slots) == count and "" not in slots
    assert count or (not busy and not queue)
    swift += f"BearyBearResponse.check({count})\nprecondition(events == {json.dumps(expected)})\nevents.removeAll()\n"
    events.clear()

cloud = True
swift += """
BearySyncRouter.cloud = true
pick("a", "hug", then: { pick("a", "love", "hug") })
pick("b", "agree")
pick("", "hug")
reply(0, .success)
"""
pick("a", "hug", then=lambda: pick("a", "love", "hug"))
pick("b", "agree")
pick("", "hug")
replies[0](True)
check(2, ["send a hug", "done a", "send b agree"])
swift += "reply(1, .success)\nreply(2, .success)\nreply(3, .success)\n"
for i in (1, 2, 3):
    replies[i](True)
check(0, ["done b", "done ", "send a hug", "send a love", "done a"])

swift += """
pick("a", "love", "hug")
pick("a", "agree", "love")
reply(0, .failure)
reply(4, .success)
reply(5, .failure)
reply(6, .failure)
"""
pick("a", "love", "hug")
pick("a", "agree", "love")
for i in (0, 4, 5, 6):
    replies[i](i == 4)
check(0, ["send a hug", "send a love", "done a", "send a agree", "retry a agree", "done a"])

for reason in ("account", "session", "clear"):
    i = len(replies)
    swift += f"""
pick("a", "love", "hug")
pick("b", "hug")
epoch += 1
pick("a", "agree")
reply({i}, .{'failure' if reason == 'session' else 'success'})
reply({i+1}, .success)
"""
    pick("a", "love", "hug")
    pick("b", "hug")
    epoch += 1
    pick("a", "agree")
    replies[i](reason != "session")
    replies[i+1](True)
    check(0, ["send a hug", "done a", "done b", "send a agree", "done a"])

offline = True
swift += 'BearyConnectivity.isOffline = true\npick("a", "hug")\npick("b", "love", "love")\n'
pick("a", "hug")
pick("b", "love", "love")
check(0, ["retry a hug", "done a", "retry b ", "done b"])
swift += 'SessionManager.shared.isLoggedIn = false\npick("guest", "agree")\n'
logged_in = False
pick("guest", "agree")
check(0, ["done guest"])
print("PASS source checks + synthetic model (1000 local, FIFO, reentry, stale replies, revocation, offline)")
if shutil.which("swift"):
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "main.swift"
        path.write_text(swift, encoding="utf8")
        subprocess.run(["swift", "-swift-version", "5", str(path)], check=True)
    print("PASS extracted Swift applying + submit")
else:
    print("SKIP extracted Swift: swift unavailable")
