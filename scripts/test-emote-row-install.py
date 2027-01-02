"""Production wiring checks. The Swift fixtures exercise the actual row installer."""
from pathlib import Path
import unittest

app = Path(__file__).resolve().parents[1] / "ios/App/App"


def read(name):
    return (app / ("Beary" + name + ".swift")).read_text(encoding="utf8")


class ResponseTests(unittest.TestCase):
    def ordered(self, text, *steps):
        for step in steps:
            self.assertIn(step, text)
            text = text.split(step, 1)[1]

    def test_tap_precedes_auth_and_survives_only_original_presenter(self):
        self.ordered(read("TimelineCell"), "func responseTapped()", "responsePicker?.begin(entry)",
                     "guardLockAccessThen", "intent.matches(current)", "onResponseTapped?(intent)")
        for tap in ("emoteChipTapped", "emoteAddTapped"):
            self.ordered(read("DiaryCardCellEmote").split("func " + tap)[1].split("@objc")[0],
                         "responsePicker?.begin(entry)", "guardLockAccessThen", "intent.matches(current)",
                         "onEmoteAddRequested?(intent)")
        self.ordered(read("DetailViewControllerEmotes"), "responsePicker.begin(entry, vault: responseVaultAccess)",
                     "requestAccessIfLocked(entry: intent.entry", "responsePicker.present(intent",
                     "intent.matches(self.entry)", "self?.entry = saved")
        for host in ("Timeline", "Detail", "DiaryBookEntries", "TagEntries"):
            source = read(host + "ViewController")
            self.ordered(source, "func viewWillDisappear", "responsePicker.presenterWillDisappear()")
            if host in ("DiaryBookEntries", "TagEntries"):
                self.ordered(source, "cell.responsePicker = responsePicker", "responsePicker.present(intent",
                             "intent.matches($0)", "apply(intent.entry, saved)")
        self.ordered(read("TimelineViewController"), "func pageDidLeave()", "responsePicker.leave()")
        self.ordered(read("TimelineTableView"), "responsePicker.present(intent", "intent.matches($0)",
                     "applyTimelineResponse(original: intent.entry, entry: saved)")

    def test_archived_detail_does_not_create_an_ordinary_reveal(self):
        self.ordered(read("DetailViewController"), "self.responseVaultAccess = BearyDiaryVaultGate.detailAccess(for: entry)")
        self.ordered(read("DiaryVaultGate"), "struct DetailAccess", "entry.id == id", "entry.archivedAt == archivedAt",
                     "entry.faceLockedAt == lockRevision", "owner.active", "func detailAccess", "verifiedOwner.active")
        self.ordered(read("DiaryLock"), "class ResponseIntent", "vault?.permits(entry) == true",
                     "class ResponsePage", "intent.entry.isFaceLocked && !intent.entry.isArchived",
                     "vault.permits(intent.entry)")
        self.assertIn("intent.entry.isFaceLocked && !intent.entry.isArchived", read("DetailViewControllerEmotes"))
        self.ordered(read("TimelineTableView"), "func applyTimelineResponse(", "var sections = currentSections()",
                     "timelineEntries[index] = entry", "sections[sectionIndex].entries[row] = entry",
                     "cachedSections = sections", "tableView.reloadRows")

    def test_old_cell_cannot_borrow_rebound_picker(self):
        self.ordered(read("EmotePickerSheet"), "private let owner:", "private let clear:",
                     "func bound(to original:", "owner != original || clear != ticket", "leave()",
                     "return Picker(owner: original, clear: ticket)")
        for name in ("TimelineCell", "DiaryCardCell"):
            self.assertIn("weak var responsePicker", read(name))
        self.ordered(read("TimelineCell"), "func responseTapped()", "footerRenderedOwner ==",
                     "responsePicker?.begin(entry)")
        self.ordered(read("TagEntriesViewController"), "func handleTagUserChanged", "entries = []",
                     "responsePicker.leave()", "responsePicker = BearyBearResponse.Picker()")

    def test_filter_replacement_retires_both_authorities(self):
        timeline = read("TimelineViewController")
        for prop in ("selectedDayKey", "selectedTagFilter", "selectedBookScope"):
            self.ordered(timeline, "var " + prop, "if oldValue != " + prop,
                         "lockMenu.leave()", "responsePicker.leave()")
        tag = read("TagEntriesViewController")
        self.ordered(tag, "var tag:", "if oldValue != tag",
                     "lockMenu.leave()", "responsePicker.leave()")
        self.ordered(tag, "func loadFirstPage", "let paintOwner",
                     "let paintMenu = lockMenu.bound(to: paintOwner)",
                     "let paintResponse = responsePicker.bound(to: paintOwner)",
                     "self.tagCacheBucket == paintBucket",
                     "self.responsePicker !== paintResponse",
                     "self.lockMenu = paintMenu", "self.responsePicker = paintResponse",
                     "guard ownerChanged ||", "self.reloadDataPreservingScrollPosition(")

    def test_only_receipt_publishes(self):
        sheet = read("EmotePickerSheet")
        self.ordered(sheet, "func begin(", "acceptsLocalMutation(clear)", "ResponseIntent(entry:",
                     "pending === intent", "ResponsePage(intent)", "sheet.onLeaving", "page?.invalidate()",
                     "sheet.onPick", "self.page === page", "page.active", "matches()", "page.commit(",
                     "self.sheet === sheet", "self.page === page", "page.active", "matches()",
                     "let saved = result", "RecentStore.record", "BearyHaptics.selection()",
                     "submit(previous: intent.entry, updated: saved, owner: intent.owner)", "apply(saved)")
        self.ordered(sheet, "func viewWillDisappear", "onLeaving?()", "func accessibilityPerformEscape", "onLeaving?()")
        for forbidden in ("func persist(", "upsertEntry(", "patchEmotes(", "saveDay("):
            self.assertNotIn(forbidden, sheet)
        for path in app.glob("*.swift"):
            src = path.read_text(encoding="utf8")
            self.assertNotIn("BearyBearResponse.persist(", src, path)
            if path.stem != "BearyEmotePickerSheet":
                self.assertNotIn("BearyEmotePickerSheetViewController()", src, path)

    def test_issuance_and_original_claim(self):
        lock = read("DiaryLock")
        self.ordered(lock, "func markRevealed", "retirePreparedRow()", "revealedEntryIds.insert(key)", "revealInstances[key] = UUID()",
                     "class ResponseIntent", "MutationIdentity()", "RowSnapshot.capture()",
                     "class ResponsePage", "intent.priorReveal == issued", "func invalidate()", "retirePreparedRow()",
                     "live = false", "intent.owner.active", "revealedEntryIds.contains(reveal)", "revealInstances[reveal] == issuance",
                     "func commit(mine:", "intent.source.current()", "runDiaryDiskWriteResult",
                     "withLocalMutation(owner.clear)", "commitResponse(", "original: self.intent.entry",
                     "source: self.intent.source", "authorized: { self.active }", "self.active",
                     "self.intent.source.current(at: receipt.publication)", "completion(receipt.entry)")
        # #4551 now uses one retirement path for both permanent unlock
        # and lock; prove that the actual paths call it and it fences old reveals.
        self.ordered(lock, "commitUnlock(", "finishLockChange(id: self.key.entryId",
                     "private static func lock(entry:", "saveDay(", "finishLockChange(id: id",
                     "private static func finishLockChange(", "retirePreparedRow()",
                     "revealInstances = revealInstances.filter", "revealedEntryIds.filter")

    def test_reconciled_comment_and_response_use_same_reveal_lifetime(self):
        lock = read("DiaryLock")
        self.assertEqual(lock.count("private static var revealInstances:"), 1)
        self.ordered(lock, "class CommentAccess", "revealInstances[captured]", "source.admitsCommentCallback",
                     "revealedEntryIds.contains(key)", "revealInstances[key] == instance")
        self.ordered(lock, "class ResponseIntent", "revealInstances[key]", "class ResponsePage",
                     "revealInstances[key]", "intent.priorReveal == issued",
                     "revealedEntryIds.contains(reveal)", "revealInstances[reveal] == issuance")
        self.ordered(lock, "func invalidateReveals()", "retirePreparedRow()", "revealedEntryIds.removeAll()",
                     "revealInstances.removeAll()")
        table = read("TimelineTableView")
        self.ordered(table, "LockCardProof(configured", "cell.onMoreEntry =", "consumeMenuPress()",
                     "currentCard(cell", "proof?.resolve(", "source = exact",
                     "presentTimelineMoreMenu(entry: source", "cell.responsePicker = responsePicker",
                     "cell.onResponseTapped")
        self.assertNotIn("sourceForCard(", table.split("cell.onMoreEntry =", 1)[1]
                         .split("cell.responsePicker =", 1)[0])
        timeline = read("TimelineCell").split("private func configureSealedCard(", 1)[1].split("func guardLockAccessThen", 1)[0]
        self.assertIn("footStack.isHidden = true", timeline)
        diary = read("DiaryCardCellConfigure").split("private func configureSealedCard(", 1)[1]
        self.assertIn("emoteFlowView.isHidden = true", diary)

    def test_existing_primary_only(self):
        store = read("EntrySyncStore")
        self.ordered(store, "func commitResponse(", "admittedDirectory(", "installChange(.response(mine)",
                     "authorized() && source.current()", "func changedBytes", "case .response",
                     "prior[$0].mine != true", "objects[$0]", "func installChange",
                     "strictReceiptEntries(", "sameModels([displayed], [original])", "case .response",
                     "changedBytes(", "guard authorized()", "fence.installRow(", "actual == intended",
                     "sameModels(readback, rows)", "fence.current() == installed", "RowReceipt(entry: result")


if __name__ == "__main__":
    unittest.main()
