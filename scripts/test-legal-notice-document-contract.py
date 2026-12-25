#!/usr/bin/env python3
"""Source/target contract and synthetic receipt model (not UIKit or Swift runtime)."""
from pathlib import Path
from dataclasses import dataclass

root = Path(__file__).resolve().parents[1]
app = root / "ios/App/App"
vc = (app / "BearyLegalTextViewController.swift").read_text()
server = (app / "BearyLegalServerText.swift").read_text()
store = (app / "BearyLegalNoticeStore.swift").read_text()
pbx = (root / "ios/App/App.xcodeproj/project.pbxproj").read_text()
for file in ("BearySettingsViewControllerFeedback.swift", "BearyEmailLoginViewController.swift", "BearyWelcomeViewController.swift"):
    assert "BearyLegalTextViewController(pageTitle: title, document: doc)" in (app / file).read_text()
assert 'BearyLegalTextViewController(pageTitle: NSLocalizedString("plus.legal_privacy", comment: ""), document: .privacy)' in (app / "BearyPlusPageViewController.swift").read_text()
assert "BearyLegalTextViewController(pageTitle: entry.name, pageText: entry.licenseText)" in (app / "BearyAcknowledgementsViewController.swift").read_text()
assert "legalDoc: nil" in vc
assert "consumeAnyChangeNotice" not in vc + server
assert "guard let doc = legalDoc, let language = legalLanguage" in vc
assert "pendingChangeNotice(for: doc, language: language)" in vc
assert "message: notice.message" in vc
assert "BearySystemSheet.present(sheet, from: self)" in vc
completion = vc.split("let started = BearySystemSheet.present", 1)[1].split("if !started", 1)[0]
assert "completed: true" in completion
assert "self.showingChangeNotice === sheet" in completion
assert "self.presentedViewController === sheet && sheet.presentingViewController === self" in completion
assert "self.viewIfLoaded?.window != nil && sheet.viewIfLoaded?.window != nil" in completion
assert "self.legalDoc == doc && self.legalLanguage == language" in completion
assert "self.isBeingDismissed || sheet.isBeingDismissed" in completion
assert completion.count("acknowledgeDisplayedChangeNotice(notice, evidence: evidence)") == 1
assert vc.count("acknowledgeDisplayedChangeNotice") == 1
assert "noticeStore.record(doc: doc, language: requestLang, version: version, message: notice)" in server
assert "resp.doc == doc.rawValue" in server and "resp.lang == nil || resp.lang == requestLang" in server
assert 'beary_legal_change_notice_\\(doc.rawValue)_\\(language)' in store
assert 'candidate["message"] == message' in store
assert "alternate.version == version" in store and "alternate.language != primary.language" in store
assert "guard evidence.permitsReceipt else { return }" in store
assert "guard read(snapshot.doc, item.language) == item else { continue }" in store
assert store.count("Self.lock.lock()") == 3
assert "retainedDisplayedVersions = 16" in store and "retainedMessagesPerLanguage = 4" in store
assert "maxReceiptLedgerBytes = 64 * 1024" in store
assert "SHA256.hash(data: Data(message.utf8))" in store
assert "guard let version = item.version, version.utf8.count <= Self.maxReceiptVersionBytes" in store
assert "guard let version = version," in store and "records.lastIndex(where: { $0.version == version })" in store
assert "if let known = records[index].knownMessageDigests[language]" in store
assert "return known.contains(digest)" in store
assert "records[index].knownMessageDigests[language] = [digest]" in store
assert "guard records[index].allowsUnseenTranslationDedup else { return false }" in store
assert "Set(decoded.map(\\.version)).count == decoded.count" in store
assert "let loadedRecords = displayedVersions(doc)" in store
assert "!records.contains(where: { $0.version == version })" in store
assert "ledgerTrustedAtCapture: loadedRecords != nil" in store
assert "snapshot.ledgerTrustedAtCapture && loadedRecords != nil" in store
assert "let alternate = ledgerTrusted && !alreadyProvedVersion ? snapshot.sameVersionAlternate : nil" in store
assert store.count("recordDisplayed(item, records: &records,") == 1
assert "guard evidence.permitsReceipt else { return }" in store.split("func acknowledgeDisplayed", 1)[1]
assert "if isAlreadyDisplayed(version: version" in store.split("func record(doc:", 1)[1].split("private func read", 1)[0]
assert "if isAlreadyDisplayed(version: item.version" in store.split("func pending(doc:", 1)[1].split("func acknowledgeDisplayed", 1)[0]
assert pbx.count("BearyLegalNoticeStore.swift in Sources */ =") == 2
assert pbx.count("BearyLegalNoticeStoreTests.swift in Sources */ =") == 1

@dataclass(frozen=True)
class Item:
    doc: str
    language: str
    message: str
    version: str | None
    token: int | None

# Mirrors typed snapshots/conditional receipt on synthetic keys only.
pending = {}
def record(item):
    pending[(item.doc, item.language)] = item

def capture(doc, preferred):
    other = "zh" if preferred == "en" else "en"
    first = pending.get((doc, preferred))
    second = pending.get((doc, other))
    shown = first or second
    if shown is None:
        return []
    return [shown] + ([second] if shown is first and second and shown.version is not None and shown.version == second.version else [])

def receipt(items, completed, same, visible, current, leaving):
    if not all((completed, same, visible, current, not leaving)):
        return
    for item in items:
        key = (item.doc, item.language)
        if pending.get(key) == item:
            del pending[key]

p = Item("privacy", "en", "synthetic p", "2", 1)
t = Item("terms", "en", "synthetic t", "2", 2)
record(p); record(t)
assert capture("license", "en") == []
assert capture("terms", "en") == [t]
for invalid in ((False, True, True, True, False), (True, False, True, True, False),
                (True, True, False, True, False), (True, True, True, False, False),
                (True, True, True, True, True)):
    receipt(capture("terms", "en"), *invalid)
    assert capture("terms", "en") == [t]
receipt(capture("terms", "en"), True, True, True, True, False)
assert not capture("terms", "en") and capture("privacy", "en") == [p]
old = capture("privacy", "en")
new = Item("privacy", "en", p.message, "3", 3)
record(new)
receipt(old, True, True, True, True, False)
assert capture("privacy", "en") == [new]
legacy = Item("privacy", "zh", "synthetic legacy", None, None)
record(legacy)
assert capture("privacy", "en") == [new]
receipt(capture("privacy", "en"), True, True, True, True, False)
assert capture("privacy", "zh") == [legacy]
record(new)
translated = Item("privacy", "zh", "synthetic current", "3", 4)
record(translated)
old = capture("privacy", "en")
assert old == [new, translated]
record(Item("privacy", "zh", "synthetic newer", "4", 5))
receipt(old, True, True, True, True, False)
assert capture("privacy", "zh")[0].version == "4"
print("legal notice document source/target and synthetic exact display receipt contract passed")

# New bounded, document-specific displayed receipt semantics; no ledger is
# created by record/peek alone and exact same-language changed content survives.
from hashlib import sha256
from collections import OrderedDict

ledger = {}
events = {}
def fingerprint(item):
    return sha256(item.message.encode()).hexdigest()
def duplicate(item):
    if item.version is None:
        return False
    versions = ledger.get(item.doc, {})
    known = versions.get(item.version)
    if known is None:
        return False
    if item.language in known:
        return fingerprint(item) in known[item.language]
    known[item.language] = [fingerprint(item)]
    return True
def record_version(item):
    if not duplicate(item):
        events[(item.doc, item.language)] = item
def acknowledge_version(items, allowed):
    if not allowed:
        return
    for item in items:
        if item.version is not None:
            versions = ledger.setdefault(item.doc, OrderedDict())
            known = versions.pop(item.version, {})
            digests = [h for h in known.get(item.language, []) if h != fingerprint(item)]
            known[item.language] = (digests + [fingerprint(item)])[-4:]
            versions[item.version] = known
            while len(versions) > 16:
                versions.popitem(last=False)
        key = (item.doc, item.language)
        if events.get(key) == item:
            del events[key]
def pending_version(doc, language):
    item = events.get((doc, language))
    return None if item is None or duplicate(item) else item

old = Item("privacy", "en", "synthetic v2", "2", 10)
record_version(old)
assert not ledger
acknowledge_version([old], False)
assert not ledger and pending_version("privacy", "en") == old
late_translation = Item("privacy", "zh", "synthetic zh", "2", 11)
record_version(late_translation)
acknowledge_version([old], True)
assert pending_version("privacy", "zh") is None and events[("privacy", "zh")] == late_translation
record_version(old)
assert pending_version("privacy", "en") is None
changed = Item("privacy", "zh", "synthetic changed", "2", 12)
record_version(changed)
record_version(late_translation)
assert pending_version("privacy", "zh") == changed
acknowledge_version([changed], True)
newest = Item("privacy", "zh", "synthetic newer", "3", 13)
record_version(newest)
record_version(changed)
assert pending_version("privacy", "zh") == newest
assert ledger["privacy"]["2"]
other_doc = Item("terms", "en", "synthetic v2", "2", 14)
record_version(other_doc)
assert pending_version("terms", "en") == other_doc
assert "terms" not in ledger
for n in range(4, 21):
    item = Item("privacy", "en", "synthetic", str(n), n + 20)
    record_version(item)
    acknowledge_version([item], True)
assert len(ledger["privacy"]) == 16
assert "2" not in ledger["privacy"]
record_version(old)
assert pending_version("privacy", "en") == old
print("legal notice late same-version translation/response, changed content, bounded actual display receipt model passed")

# R3: a reused version string is not proof that two genuinely changed
# languages are the same event. Only first display with a trusted absent
# receipt may coalesce the known initial version translations.
def choose_alternate(primary, alternate, versions, trusted):
    if not trusted or primary.version is None or primary.version in versions:
        return None
    return alternate if alternate and alternate.doc == primary.doc and alternate.version == primary.version else None
first_en = Item("privacy", "en", "synthetic first en", "v2", 40)
first_zh = Item("privacy", "zh", "synthetic first zh", "v2", 41)
assert choose_alternate(first_en, first_zh, set(), True) == first_zh
new_en = Item("privacy", "en", "synthetic changed en", "v2", 42)
new_zh = Item("privacy", "zh", "synthetic changed zh", "v2", 43)
assert choose_alternate(new_en, new_zh, {"v2"}, True) is None
record(new_en); record(new_zh)
receipt([new_en], True, True, True, True, False)
assert pending[("privacy", "zh")] == new_zh
assert choose_alternate(first_en, first_zh, set(), False) is None
assert len(set(["v2", "v2"])) != 2  # duplicate decoded version IDs: unknown ledger
print("legal notice changed bilingual events and uncertain ledger source/model contract passed")
