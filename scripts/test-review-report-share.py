"""Synthetic late-destination schedules plus mutations of actual annual Swift routes.
Run BearyReviewTransitTests on iOS for the real UIActivityItemSource callbacks.
"""
from itertools import product
from pathlib import Path
import re

app = Path(__file__).resolve().parents[1] / "ios/App/App"
def read(name):
    return (app / ("Beary" + name + ".swift")).read_text("utf8")

def block(s, start):
    return s.split(start, 1)[1].split("\n    }", 1)[0]

def ordered(s, *parts):
    for part in parts:
        assert part in s, part
        s = s.split(part, 1)[1]

report = read("AnnualReportViewController")
book = read("YearReviewFancyViewController")
presentation = read("ReviewPresentation")
ticket = read("ProfilePhotosViewControllerPermissions").split("extension BearyProfilePhotos", 1)[0]
item = read("ReviewTransit").split("final class BearyReviewReportItem", 1)[1].split("\n}", 1)[0]
rows = read("EntrySyncStore").split("struct RowSnapshot {", 1)[1].split("\n    }", 1)[0]
owner = block(read("BookmarkStore"), "static func currentOwner()")

def route(report, item, presentation, ticket, rows, owner, book):
    assert "BearyReviewPresentation(self, source: source, annual: true)" in book
    ordered(book, "report.reviewSource = reviewSource", "reviewSource?.onReportRetire",
            "report?.withdrawAnnualReport()", "present(report,")
    ordered(block(report, "func withdrawAnnualReport"), "reportShareItem?.retire()", "guard isViewLoaded")
    tap = block(report, "func shareTapped")
    ordered(tap, "guard let source = reviewSource, source.canShareAnnualReport", "guard !isPlusLocked",
            "shareTextFallback(from: sender, source: source)", "makeAnnualShareCard()", "guard let cgImage",
            "shareTextFallback(from: sender, source: source)", "deliver(image", "self.reviewSource === source",
            "source.canShareAnnualReport", "presentReportShare(.image(card), source: source, from: sender)")
    ordered(block(report, "func shareTextFallback"), "shareSummaryText()", "deliver(summary",
            "self.reviewSource === source", "source.canShareAnnualReport",
            "presentReportShare(.text(text), source: source, from: sender)")
    assert re.findall(r"activityItems:\s*\[([^\]]+)\]", report) == ["item"]
    ordered(block(report, "func presentReportShare"), "BearyReviewReportItem(payload)",
            "[weak self, weak source]", "guard let self, let source, self.reviewSource === source",
            "!self.isBeingDismissed", "self.presentedViewController === sheet else { return false }",
            "return source.canShareAnnualReport", "activityItems: [item]", "guard reviewSource === source",
            "source.canShareAnnualReport", "sender.isDescendant(of: view)", "item.finish(); return",
            "reportShareItem?.retire()", "reportShareItem = item", "item.bind(activity)",
            "BearyShareSheet.present(activity", "sourceView: sender", "item?.finish()")
    ordered(block(presentation, "var canShareAnnualReport:"), "annual &&", "applicationState == .active",
            "&& !BearyAppLockManager.shared.isLocked && current")
    assert "!retired && ticket.isCurrent && (!annual || ticket.proof?.annualRows != nil)" in presentation
    ordered(presentation, "BearyProfilePhotoSource.invalidations", "guard current else", "retired = true",
            "onReportRetire?()", "parent.dismiss(animated: false)")
    ordered(ticket, "owner == BearyBookmarkStore.currentOwner()", "&& !BearyLocalClearDurableState.hasUnresolved",
            "&& BearyLocalClearDurableState.acceptsLocalMutation(clear)", "ownerIsCurrent && rows?.current() == true")
    ordered(rows, "func current(at", "currentWriteSequence() == trash",
            "currentPeopleExposureRevision() == tombstones", "shared.current() == (installed ?? publication)")
    ordered(owner, "accountId: accountId", "currentSessionGeneration", "authEpoch: BearyAPI.shared.authEpoch")
    assert "didEnterBackgroundNotification" in item and "selector: #selector(retire)" in item
    assert block(item, "func activityViewControllerPlaceholderItem").split("-> Any {")[1].strip() == (
        'if imagePlaceholder { return UIImage() }\n        return ""')
    assert block(item, "func activityViewControllerLinkMetadata").split("LPLinkMetadata? {")[1].strip() == "nil"
    assert "thumbnailImageForActivityType" not in item and "subjectForActivityType" not in item
    assert ".sync" not in item
    ordered(block(item, "func finish()"), "payload = nil", "sheet = nil")
    ordered(block(item, "func retire()"), "let activity = sheet", "finish()", "activity.dismiss(animated: false)")
    callback = block(item, "nonisolated func activityViewController(")
    ordered(callback, "guard activityType != nil, Thread.isMainThread else { return nil }",
            "MainActor.assumeIsolated", "guard self.sheet === activityViewController, self.payload != nil else { return nil }",
            "guard self.allowed(activityViewController) else", "self.retire()", "return nil", "return self.payload",
            "case .image(let image): return image", "case .text(let summary): return summary", "case nil: return nil")

inputs = [report, item, presentation, ticket, rows, owner, book]
route(*inputs)
mutations = [
    (0, "activityItems: [item]", "activityItems: [image]"),
    (0, "presentReportShare(.text(text)", "skip(.text(text)"),
    (0, "reportShareItem?.retire()", "/* no retire */"),
    (0, "self.reviewSource === source, !self.isBeingDismissed", "true, !self.isBeingDismissed"),
    (0, "return source.canShareAnnualReport", "return true"),
    (0, "item?.finish()", "return"),
    (1, "activityType != nil, ", ""), (1, "Thread.isMainThread", "true"),
    (1, "return UIImage()", "return payload"), (1, 'return ""', 'return "summary"'),
    (1, "LPLinkMetadata? {\n        nil", "LPLinkMetadata? {\n        metadata"),
    (1, "self.sheet === activityViewController", "true"),
    (1, "guard self.allowed(activityViewController)", "guard true"), (1, "payload = nil", "return"),
    (1, "self.retire()", "/* keep */"), (1, "activity.dismiss(animated: false)", "return"),
    (2, "!BearyAppLockManager.shared.isLocked", "true"), (2, "ticket.isCurrent", "true"),
    (2, "ticket.proof?.annualRows != nil", "true"), (2, "onReportRetire?()", "return"),
    (3, "owner == BearyBookmarkStore.currentOwner()", "true"),
    (3, "acceptsLocalMutation(clear)", "bypass(clear)"), (3, "rows?.current() == true", "true"),
    (4, "installed ?? publication", "installed ?? latest"), (4, "== trash", "== latest"),
    (4, "== tombstones", "== latest"), (5, "currentSessionGeneration", "cached"),
    (5, "authEpoch: BearyAPI.shared.authEpoch", "authEpoch: 1"), (6, "report?.withdrawAnnualReport()", "return"),
]
for index, before, after in mutations:
    altered = list(inputs)
    assert before in altered[index]
    altered[index] = altered[index].replace(before, after)
    try:
        route(*altered)
    except (AssertionError, IndexError):
        continue
    raise AssertionError("surviving Swift route mutation: " + before)

# Independent oracle. Keep the original sheet and source live while the destination asks
# multiple times. Delayed invalidation is deliberately *after* the first stale request.
changes = ("owner", "auth", "session", "report", "proof", "clear", "appLock", "diaryLock",
           "row", "trash", "tombstone", "inactive", "withdraw", "background", "completion", "unchanged")
def schedule(kind, change, prior, notify_first, off_main_first, fault=""):
    original = dict.fromkeys(changes, 0)
    live = original.copy()
    payload = kind
    checks = 0
    def request(target=True, main=True, correct_sheet=True):
        nonlocal payload, checks
        if not (target and main and correct_sheet and payload):
            return None
        checks += 1
        if fault != "cached" and live != original:
            if fault != "recover":
                payload = None
            return None
        return payload
    assert request(target=False) is None and request(correct_sheet=False) is None and checks == 0
    for _ in range(prior):
        assert request() == kind
    if change in ("withdraw", "background", "completion"):
        payload = None
    elif change != "unchanged":
        live[change] += 1
        if notify_first:
            payload = None
    if off_main_first:
        assert request(main=False) is None and checks == prior
    allowed = kind if change == "unchanged" else None
    assert request() == allowed
    live = original.copy()
    assert request() == allowed  # no A -> B -> A resurrection
    payload = None
    assert request() is None

cases = list(product(("image", "text"), changes, (0, 1, 3), (False, True), (False, True)))
for case in cases:
    schedule(*case)
for error in ("cached", "recover"):
    try:
        schedule("text", "clear", 2, False, True, error)
    except AssertionError:
        continue
    raise AssertionError(error)
print(f"Report share: {len(cases)} synthetic schedules, {len(mutations)} Swift route mutations + 2 oracle faults rejected.")
