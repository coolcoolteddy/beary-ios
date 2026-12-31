#!/usr/bin/env python3
"""Synthetic photo fixtures and production wiring guards. UIKit requires iOS."""
from collections import Counter
from datetime import datetime, timedelta, timezone
from pathlib import Path
import json
import tempfile
import unittest

APP = Path(__file__).resolve().parents[1] / "ios/App/App"
P = "BearyProfilePhotosViewController"
V = "BearyEntryImageViewerViewController"
WALL = "BearyProfileViewControllerPhotos"


def read(name):
    return (APP / (name + ".swift")).read_text(encoding="utf8")


def month(ts, offset):
    if ts is None or ts <= 0:
        return ""
    return datetime.fromtimestamp(ts, timezone(timedelta(hours=offset))).strftime("%Y-%m")


def project(rows):
    counts = Counter()
    sections = {}
    for entry, keys, ts, tz in rows:
        for key in keys:
            pair = entry, key
            sections.setdefault(month(ts, tz), []).append((*pair, counts[pair]))
            counts[pair] += 1
    return [(m, sections[m]) for m in sorted(sections, reverse=True)]


def flat(sections):
    return [item for _, group in sections for item in group]


def tail(old, new):
    return ([k for k, _ in old] == [k for k, _ in new]
            and all(a == b for a, b in zip(old[:-1], new[:-1]))
            and flat(new)[:len(flat(old))] == flat(old))


def resolve(identity, now, captured, current):
    if not identity[0] or captured != current or now.count(identity) != 1:
        return None
    return now.index(identity)


JAN = ("a", ["same"], 1704067200, 0)
MAR = ("b", ["same"], 1709251200, 0)


class IdentityTests(unittest.TestCase):
    def test_pinned_january_march_grid_opens_march(self):
        raw = [("a", "same", 0), ("b", "same", 0)]
        grid = flat(project([JAN, MAR]))
        self.assertEqual(grid[0][0], "b")
        source = read(P + "Lightbox")
        # Probe the production array chosen for the opening entry IDs.
        if "entryIds: photosValue.map" in source:
            opened = raw
        else:
            self.assertIn("entryIds: pages.entryIds", source)
            opened = grid
        self.assertEqual(opened[0], grid[0])

    def test_second_shared_image_and_retired_entry(self):
        opened = [("a", "same", 0), ("b", "same", 0)]
        source = read(WALL)
        for live, expected in [(opened, 1), (opened[:1], None), (opened[::-1], 0)]:
            if "first(where: { $0.imageKey == tappedKey })" in source:
                index = next((i for i, x in enumerate(live) if x[1] == opened[1][1]), None)
            else:
                self.assertIn("viewer.onViewEntryAtKey", source)
                index = resolve(opened[1], live, 1, 1)
            self.assertEqual(index, expected)
        self.assertNotIn("?? allPhotos[tappedIndex].entry", source)

    def test_original_time_zone_and_unknown_tail(self):
        rows = [("missing", ["n"], None, 0), ("west", ["w"], MAR[2], -12),
                ("east", ["e"], MAR[2], 14), ("zero", ["z"], 0, 0)]
        snap = project(rows)
        self.assertEqual([k for k, _ in snap], ["2024-03", "2024-02", ""])
        self.assertEqual([i[0] for i in flat(snap)], ["east", "west", "missing", "zero"])

    def test_occurrences_anchor_and_late_results(self):
        a, b, c = flat(project([("a", ["k", "k"], 1, 0), ("b", ["k"], 1, 0)]))
        self.assertEqual(resolve(b, [c, a, b], 7, 7), 2)
        for now in ([a, c], [b, b], []):
            self.assertIsNone(resolve(b, now, 7, 7))
        self.assertIsNone(resolve((None, "k", 0), [(None, "k", 0)], 7, 7))
        owner = (7, 1, 2, 3, 4)
        for i in range(len(owner)):  # owner, session ABA, auth, clear, projection
            changed = list(owner)
            changed[i] += 1
            self.assertIsNone(resolve(b, [a, b], owner, tuple(changed)))

    def test_batch_requires_stable_section_and_identity_prefix(self):
        old = project([MAR, JAN])
        self.assertTrue(tail(old, project([MAR, JAN, ("x", ["same"], JAN[2], 0)])))
        for rows in ([MAR, JAN, ("c", ["same"], MAR[2], 0)],
                     [MAR, JAN, ("d", ["d"], None, 0)],
                     [("c", ["same"], MAR[2], 0), JAN],
                     [MAR, ("e", ["e"], JAN[2], 0), JAN]):
            self.assertFalse(tail(old, project(rows)))
        self.assertNotIn("Array(newKeys.prefix(oldPhotoCount)) == oldKeys", read(P + "Paging"))


    def test_dismiss_fetches_only_an_exact_fresh_row(self):
        selected = ("b", "same", 1)
        a = ("a", "same", 0)
        owner = (3, 4, 5, 6, 7)

        def complete(current, rows, *, caller=owner, request=8, generation=8):
            if request != generation:
                return None
            index = resolve(selected, [x for x, _, visible in rows if visible], caller, current)
            if index is not None:
                return [text for _, text, visible in rows if visible][index]
            return None

        rows = [(a, "unrelated", True), (selected, "fresh", True)]
        self.assertEqual(complete(owner, rows[::-1]), "fresh")
        self.assertIsNone(complete(owner, rows[:1]))
        self.assertIsNone(complete(owner, [(selected, "locked", False), rows[0]]))
        self.assertIsNone(complete(owner, rows, generation=9))
        # A -> B -> A, a clear, an auth change and a local-write change.
        for retired in [(3, 6, 5, 6, 7), (3, 4, 5, 7, 7), (3, 4, 6, 6, 7), (3, 4, 5, 6, 8)]:
            self.assertIsNone(complete(retired, rows))

    def test_stale_configuration_cannot_open_same_hash_replacement(self):
        old = flat(project([JAN, MAR]))
        moved = old[::-1]
        tap = old[1]
        self.assertNotEqual(resolve(tap, moved, 9, 9), 1)
        self.assertEqual(resolve(tap, moved, 9, 9), 0)
        self.assertIsNone(resolve(tap, moved, 9, 10))
        self.assertIsNone(resolve(tap, [old[0]], 9, 9))

    def test_paginated_reorder_and_roundtrip(self):
        import itertools
        fixtures = (JAN, MAR, ("middle", ["same", "same"], MAR[2], -12),
                    ("unknown", ["same"], None, 14))
        for order in itertools.permutations(fixtures):
            for n in range(1, len(order)):
                before, after = project(order[:n]), project(order[:n+1])
                if tail(before, after):
                    self.assertEqual(flat(after)[:len(flat(before))], flat(before))
                    self.assertEqual([m for m, _ in before], [m for m, _ in after])
                for original in flat(before):
                    found = resolve(original, flat(after), 1, 1)
                    self.assertEqual(flat(after)[found], original)
                    self.assertEqual(sum(group.count(original) for _, group in after), 1)


class PrimaryFixtures(unittest.TestCase):
    """Tiny disk fixture for comparing the recoverable and strict read paths."""

    def setUp(self):
        root = tempfile.TemporaryDirectory()
        self.addCleanup(root.cleanup)
        self.day = Path(root.name) / "2024-03-01.json"
        self.backup = Path(root.name) / "backup.json"
        self.a = dict(id="a", images=["same", "same"], text="current")
        self.b = dict(id="b", images=["same"], text="other")
        self.old = dict(self.a, text="stale backup")
        self.backup.write_text(json.dumps([self.old]), encoding="utf8")
        self.store(self.a, self.b)

    def store(self, *rows):
        self.day.write_text(json.dumps(rows), encoding="utf8")

    def project(self, *, trash=(), blocked=(), cache=None):
        try:
            raw = json.loads(self.day.read_text(encoding="utf8"))
        except (OSError, ValueError):
            raw = None
        # The general timeline may recover and keep the first copy of each ID.
        recovered = raw if raw is not None else json.loads(self.backup.read_text(encoding="utf8"))
        first = {}
        for row in recovered:
            first.setdefault(row["id"], row)
        rows = list(first.values()) if cache is None else cache

        def visible(row):
            return not any(row.get(k) for k in ("locked", "archived", "sample", "placeholder"))

        if "strictPeopleProjectionEntries(" not in read(ITEM):
            # R1 had no raw primary read and the cursor list was its own authority.
            self.assertIn("local: modulesLocalCorpus", read(REVIEW))
            return [r for r in rows if visible(r)]
        if raw is None or trash is None or blocked is None:
            return []
        ids = Counter(r["id"] for r in raw)
        permit = {r["id"]: r for r in raw if ids[r["id"]] == 1 and visible(r)
                  and r["id"] not in set(trash).union(blocked)}
        return [permit[r["id"]] for r in rows if visible(r) and r["id"] in permit
                and all(permit[r["id"]].get(k) == r.get(k) for k in ("images", "live"))]

    def test_unreadable_main_cannot_recover_backup_or_cached_photo(self):
        self.day.write_bytes(b"{")
        for cache in (None, [self.old]):
            with self.subTest(cache=cache):
                self.assertEqual(self.project(cache=cache), [])
        self.day.unlink()
        self.assertEqual(self.project(cache=[self.old]), [])

    def test_protected_duplicates_do_not_depend_on_order_or_timestamp(self):
        for flag in ("locked", "archived", "placeholder"):
            hidden = dict(self.a, updated=1, **{flag: True})
            newer = dict(self.a, updated=2)
            for mixed in ([newer, hidden], [hidden, newer], [newer, newer]):
                self.store(*mixed, self.b)
                for cache in (None, [self.old, self.b]):
                    with self.subTest(flag=flag, first=mixed[0], cache=cache):
                        self.assertEqual(self.project(cache=cache), [self.b])

    def test_stable_epoch_still_requires_actual_blocked_sets(self):
        for field in ("trash", "blocked"):
            with self.subTest(field=field):
                self.assertEqual(self.project(**{field: ["a"]}), [self.b])
                self.assertEqual(self.project(**{field: None}), [])
        self.assertEqual(self.project(trash=["a"], blocked=["b"]), [])

    def test_current_body_live_and_occurrence_only(self):
        self.assertEqual(self.project(cache=[self.old]), [self.a])
        self.assertEqual(self.project(cache=[dict(self.old, live="different")]), [])
        self.store(dict(self.a, images=["same"]), self.b)
        self.assertEqual(self.project(cache=[self.old]), [])
        self.store(self.b)
        self.assertEqual(self.project(cache=[self.old]), [])

    def test_local_only_and_normal_without_completion_marker(self):
        local = dict(self.a, deviceOnly=True)
        offline = dict(self.b, localOrigin=True)
        normal = dict(self.a, id="normal")
        self.store(local, offline, normal)
        self.assertEqual(self.project(), [local, offline, normal])

    def test_clear_aba_and_delayed_publication(self):
        # No independent session token is manufactured for the returning screen.
        for account in (-1, 19):
            ticket = (account, 8, 20, 1, 30, 40, 50)
            page = ("a", "same", 1)
            snapshot = [("a", "same", 0), page, ("b", "same", 0)]
            self.assertEqual(resolve(page, snapshot, ticket, ticket), 1)
            for i in range(len(ticket)):  # owner, session, auth, erase, primary, trash, tombstone
                retired = list(ticket)
                retired[i] += 1
                self.assertIsNone(resolve(page, snapshot, ticket, tuple(retired)))
            self.assertIsNone(resolve(page, [snapshot[-1]], ticket, ticket))


# Check the actual production functions in execution order. A mutation changes
# only an in-memory string. This is a source contract, not execution of UIKit.
ITEM = "BearyProfilePhotoItem"
CELL = "BearyProfilePhotoCell"
REVIEW = "BearyProfileViewController"
ROUTES = [
    (ITEM, "func resolve(", "sourceIsCurrent, request == current", "let entry = lookup()",
     "entry.id == entryId", "contains(where: { $0.id == self })"),
    (ITEM, "func sourceRows", "ambiguous.contains(id)", "!local.isContentExposable", "local.images != row.images"),
    (ITEM, "func appendPage", "let offset = index[id]", "!row.isContentExposable",
     "entries[offset].images != row.images", "entries[offset].liveVideos != row.liveVideos",
     "entries[offset].images = []", "entries.append(row)"),
    (ITEM, "func items(in", "!entryId.isEmpty", "!ambiguous.contains(entryId)", "entry.isContentExposable",
     "occurrence: counts[key, default: 0]", "counts[key, default: 0] += 1"),
    (ITEM, "struct BearyProfilePhotoPages", "offsets = Dictionary(ids.enumerated()", "uniquingKeysWith: { _, _ in -1 }"),
    (ITEM, "func index(of", "offsets[id]", "index >= 0", "ids.indices.contains(index)", "ids[index] == id"),
    (ITEM, "func extends(", "ids.starts(with: old.ids)", "liveKeys.starts(with: old.liveKeys)"),
    (ITEM, "init(_ source:", "item.entry.diaryCalendar.dateComponents", "groups.keys.sorted(by: >)",
     "ordered.append(contentsOf: group)", "pages = BearyProfilePhotoPages(ordered)"),
    (ITEM, "func canInsertTail", "sections.count == old.sections.count", "pages.extends(old.pages)",
     "new.key == prior.key", "new.start == prior.start"),
    (P, "var photosValue:", "presentation = Self.snapshot(photosValue)"),
    (P + "Collection", "cellForItemAt indexPath:", "guard photoSourceIsCurrent",
     "presentation.items[index]", "photoID: item.id", "self?.photoSourceIsCurrent == true"),
    (P + "Collection", "didSelectItemAt indexPath:", "cell.configuredPhotoID",
     "presentation.pages.matches(id, at: index)", "currentPhotoEntry(id) != nil", "presentLightbox(id: id"),
    (CELL, "func configure(", "configuredPhotoID = photoID", "strongSelf.configuredPhotoID == photoID",
     "strongSelf.sourceIsCurrent?() != false", "strongSelf.configuredPhotoID == photoID",
     "strongSelf.sourceIsCurrent?() != false"),
    (P + "Lightbox", "func currentPhotoEntry", "guard photoSourceIsCurrent",
     "presentation.pages.index(of: id)", "fresh.source.owner == openingSource.owner",
     "guard entries.count == 1", "isProfileDiaryDisplayable", "contains(where: { $0.id == id })"),
    (P + "Lightbox", "func presentLightbox", "let pages = presentation.pages", "pages.index(of: id)",
     "currentPhotoEntry(id) != nil", "imageKeys: pages.imageKeys", "entryIds: pages.entryIds",
     "viewer.profilePages = pages", "viewer.dismissOriginKeyProvider", "viewer.profileID(",
     "self.currentPhotoEntry(id)", "cell.configuredPhotoID == id", "viewer.onViewEntryAtKey",
     "viewer.profileID(", "viewer.dismiss(", "id.resolve(", "current: self.photosGeneration",
     "sourceIsCurrent: source.isCurrent", "self.currentPhotoEntry(id)", "self.onOpenEntry?(entry)"),
    (P + "Detail", "func detailReturnAnchor", "detailPhotoID", "currentPhotoEntry(id)",
     "presentation.pages.index(of: id)", "indexPath(forFlatIndex: index)"),
    (P + "Detail", "func restoreDetailReturnAnchor", "detailPhotoID", "currentPhotoEntry(id)",
     "presentation.pages.index(of: id)", "indexPath(forFlatIndex: index)"),
    (P + "Paging", "func fetchNextPageIfNeeded", "guard photoSourceIsCurrent",
     "allowsBearyServerSync", "let generation = photosGeneration", "strongSelf.photoSourceIsCurrent",
     "generation == strongSelf.photosGeneration", "let old = strongSelf.presentation", "BearyProfilePhotoItem.appendPage(fresh",
     "let next = strongSelf.presentation", "syncProfilePages(next.pages", "if next.canInsertTail(after: old)",
     "performBatchUpdates", "insertItems", "strongSelf.reloadPhotoGrid()"),
    (P + "Load", "func refreshPhotosFromDiaryEntriesIfChanged", "guard photoSourceIsCurrent",
     "old.pages != presentation.pages", "old.sections != presentation.sections",
     "invalidatePhotoRequests()", "syncProfilePages(presentation.pages", "reloadPhotoGrid()"),
    (P + "Permissions", "var ownerIsCurrent", "owner == BearyBookmarkStore.currentOwner()",
     "isConfirmedLocalGuest", "!BearyLocalClearDurableState.hasUnresolved", "acceptsLocalMutation(clear)",
     "rows?.current() == true"),
    (P + "Permissions", "func withdrawPhotos", "retireProfilePages()", "invalidatePhotoRequests()",
     "diaryEntriesValue = []", "photosValue = []", "reloadPhotoGrid()"),
    (P + "Permissions", "func refreshFromPhotoSource", "openingSource.ownerIsCurrent",
     "fresh.source.owner == openingSource.owner", "!parentEntryIDs.contains(id)",
     "photoSource !== fresh.source", "invalidatePhotoRequests()", "fresh.entries + kept"),
    (P + "Snapshot", "func restoreCachedPhotosIfNeeded", "self.photoSourceIsCurrent",
     "generation == self.photosGeneration", "fresh.source.isCurrent", "zip(current, snap.items)",
     "item.id.entryId == saved.entryId && item.imageKey == saved.imageKey", "refreshFromPhotoSource()"),
    (REVIEW, "var photoSourceIsCurrent", "source.isCurrent", "yearReviewCurrentSourceOwner() == source.owner",
     "serverPhotoSource?.isCurrent == true"),
    (REVIEW + "Modules", "func loadLocalModulesCorpus", "let photoTicket = BearyProfilePhotoSource()",
     "generation == strongSelf.modulesGeneration", "strongSelf.photoSource = photoTicket",
     "guard !localRecovery, BearySyncRouter.allowsBearyServerSync"),
    (WALL, "func reviewWall", "projection.items.lazy.filter", "Array(photos.prefix(6))"),
    (WALL, "func makePhotosFooterView", "let wall = reviewWall(in: projection)", "if ids != cachedPhotoIDs",
     "photoButton.photoID = id", "source.isCurrent", "photoButton?.photoID == id", "self?.cachedPhotoIDs == ids"),
    (WALL, "func photosWallButtonTapped", "button.photoID", "button.isDescendant(of: footer)",
     "cachedPhotoIDs[button.tag] == id", "pages.matches(id, at: button.tag)",
     "imageKeys: pages.imageKeys", "entryIds: pages.entryIds", "viewer.profilePages = pages",
     "viewer.dismissOriginKeyProvider", "viewer.profileID(", "self.cachedPhotoIDs[index] == id",
     "button.photoID == id", "viewer.onViewEntryAtKey", "viewer.profileID(", "viewer.dismiss(",
     "id.resolve(", "current: self.modulesGeneration", "source.isCurrent && self.photoSourceIsCurrent",
     "let now = self.reviewIndex", "now.revision == self.reviewPhotoRevision", "now.offsets[id]", "now.pages.matches(id, at: index)", "self.photoSource?.proof?.entry(now.items[index].entry)", "self.onOpenEntry?(entry)"),
    (V, "func profileID(", "profileIsCurrent", "!isNavigating", "displayedImageKey == imageKey",
     "id.entryId == entryId", "id.imageKey == imageKey", "pages.matches(id, at: currentIndex)"),
    (V + "Pages", "func syncProfilePages", "profileIsCurrent", "pages.index(of: old.ids[currentIndex])",
     "retireProfilePages()", "let tail = pages.extends(old)", "guard !isNavigating",
     "Set(old.ids).isSubset(of: Set(pages.ids))", "hideNeighbor()", "imageEntryIds = pages.entryIds",
     "currentIndex = index", "guard tail, from == currentIndex"),
    (V + "Pages", "func retireProfilePages", "profileSourceIsCurrent = { false }",
     "viewIfLoaded?.isHidden = true", "profileTransitionImage?.image = nil", "imageLoadGeneration += 1",
     "imageKeys = []", "liveOverlay?.clear()", "imageView.image = nil"),
    (V + "Pages", "func navigate(", "guard profileIsCurrent else { retireProfilePages()", "let targetID = profilePages?.ids[wrapped]",
     "self.profilePages?.ids[self.currentIndex] == targetID", "self.profilePages?.ids[wrapped] == targetID",
     "self.profilePages?.ids[self.currentIndex] == targetID"),
    (V + "Pages", "func abortStalePageTurn", "guard profileIsCurrent else { retireProfilePages()", "loadCurrent()"),
    (V + "Load", "func loadCurrent(", "guard profileIsCurrent else { retireProfilePages()", "!self.profileIsCurrent", "generation != self.imageLoadGeneration"),
    (V + "Dismiss", "func dismissViewer()", "self.profileIsCurrent", "self.dismissOriginKeyProvider?("),
    (P + "Permissions", "var ticketOnly:", "BearyProfilePhotoSource(ticket: self, proof: nil)"),
    (WALL, "func makePhotosFooterView", "let source = photoSource?.ticketOnly", "source.isCurrent"),
    (WALL, "func photosWallButtonTapped", "let source = photoSource?.ticketOnly", "viewer.profileSourceIsCurrent"),
    (P + "Lightbox", "func presentLightbox", "let source = photoSource?.ticketOnly", "viewer.profileSourceIsCurrent"),
    (ITEM, "init(primary:", "var seen = Set<String>()", "for var row in primary", "!id.isEmpty",
     "guard seen.insert(id).inserted", "permitted.removeValue(forKey: id)", "continue",
     "!blocked.contains(id), row.isContentExposable", "row.images?.contains", "row.isMine = true",
     "permitted[id] = row"),
    (ITEM, "func read(accountId:", "guard rows.current()", "BearyEntrySyncStore.strictPeopleProjectionEntries(",
     "accountId: accountId, expectedPublication: rows.publication",
     "BearyTrashSyncStore.strictPeopleTrashIds(accountId: accountId",
     "expectedSequence: rows.trash, expectedPublication: rows.publication",
     "BearyTombstoneStore.strictPeopleBlockedIds(accountId: accountId)", "rows.current() else { return nil }",
     "Self(primary: primary, blocked: blocked.union(trash))"),
    (ITEM, "func entry(_ candidate:", "candidate.isContentExposable", "let id = candidate.id",
     "let current = permitted[id]", "current.images == candidate.images",
     "current.liveVideos == candidate.liveVideos", "return current"),
    (P + "Permissions", "private init(ticket:", "owner = ticket.owner", "clear = ticket.clear",
     "rows = ticket.rows", "self.proof = proof"),
    (P + "Permissions", "func readingPrimary", "!Thread.isMainThread", "owner.accountId == accountId",
     "!BearyLocalClearDurableState.hasUnresolved", "BearyLocalClearDurableState.acceptsLocalMutation(clear)",
     "BearyProfilePhotoProof.read(accountId: accountId, rows: rows)", "ticket: self, proof: proof"),
    (REVIEW + "Modules", "func loadLocalModulesCorpus", "DispatchQueue.global",
     "let photoTicketWithProof = photoTicket.readingPrimary(for: profileId)", "DispatchQueue.main.async",
     "generation == strongSelf.modulesGeneration", "profileId == strongSelf.modulesProfileId",
     "strongSelf.photoSource = photoTicketWithProof"),
    (REVIEW + "Helpers", "func profilePhotoItems", "guard let proof else { return [] }",
     "entries.compactMap(proof.entry)", "BearyProfilePhotoItem.items(in: visible, checking: entries)"),
    (REVIEW, "var photoSourceIsCurrent", "source.proof != nil"),
    (REVIEW, "var photoWallPhotosValue", "guard photoSourceIsCurrent else { return [] }",
     "return reviewIndex?.items ?? []"),
    (REVIEW, "func prepareReviewPhotos", "photoSourceIsCurrent", "let proof = original.proof", "DispatchQueue.global",
     "BearyProfilePhotoItem.sourceRows(merged, local: local)", "from: rows, proof: proof", "self.reviewPhotoRevision == revision",
     "self.photoSource === original", "self.photoSourceIsCurrent", "self.reviewIndex = index"),
    (WALL, "func morePhotosButtonTapped", "photoSourceIsCurrent", "source: source",
     "initialEntries: profilePhotoEntries", "photosVC.onRefreshEntries", "self.photoSourceIsCurrent",
     "self.profilePhotoEntries"),
    (WALL, "func hidePhotoSurfaces", "photoWallViewer?.retireProfilePages()",
     "presentedPhotosVC?.withdrawPhotos(reloading: photoSource == nil)", "cachedPhotosFooterView?.isHidden = true",
     "cachedPhotoIDs = []"),
    (P, "var photoSourceIsCurrent", "openingSource.ownerIsCurrent", "photoSource?.isCurrent == true",
     "photoSource?.proof != nil", "authorIdValue == openingSource.owner.accountId"),
    (P, "init(authorIdValue:", "source: BearyProfilePhotoSource", "source.ticketOnly", "self.photoSource = source",
     "proof: source.isCurrent ? source.proof : nil"),
    (P + "Load", "func refreshPhotosFromDiaryEntriesIfChanged", "from: diaryEntriesValue, proof: photoSource?.proof"),
    (P + "Paging", "func fetchNextPageIfNeeded", "from: strongSelf.diaryEntriesValue, proof: strongSelf.photoSource?.proof"),
    (P + "Snapshot", "func restoreCachedPhotosIfNeeded", "from: fresh.entries, proof: fresh.source.proof"),
    (P + "Lightbox", "func currentPhotoEntry", "fresh.source === photoSource", "let candidate = entries.first",
     "let entry = photoSource?.proof?.entry(candidate)", "BearyProfilePhotoItem.items(in: [entry])", "return entry"),
]


def positions(source, route):
    import re
    name, start, *needles = route
    cursor = source.index(start)
    # Stop before the next method, not after another similarly named guard.
    end = re.search(r"\n    (?:@objc )?(?:(?:private|static) )?func ", source[cursor:])
    upper = cursor + end.start() if end else len(source)
    found = []
    for needle in needles:
        loc = source.find(needle, cursor, upper)
        if loc < 0:
            raise AssertionError((name, start, needle))
        found.append((loc, needle))
        cursor = loc + len(needle)
    return found


class ProductionContract(unittest.TestCase):
    def test_wiring_and_mutants(self):
        import re
        sources = {r[0]: re.sub(r"//[^\n]*", "", read(r[0])) for r in ROUTES}
        mutants = 0
        for route in ROUTES:
            original = sources[route[0]]
            with self.subTest(path=route[0], start=route[1]):
                for at, needle in positions(original, route):
                    # Omit each individual control in its real function.
                    altered = original[:at] + "/* removed */" + original[at + len(needle):]
                    with self.assertRaises(AssertionError, msg=needle):
                        positions(altered, route)
                    mutants += 1
        self.assertGreaterEqual(mutants, 265)
        print(f"Verified {len(ROUTES)} Swift routes and rejected {mutants} in-memory source mutants")

    def test_reject_historical_key_only_and_stale_fallbacks(self):
        checks = {
            WALL: ["onViewEntryAtIndex", "?? allPhotos[", "firstIndex(where: { $0.imageKey"],
            P + "Lightbox": ["photosValue[", "photosValue.map", "firstIndex(where: { $0.imageKey"],
            P + "Detail": ["photosValue.firstIndex"],
            P + "Permissions": ["oldKeys == newKeys"],
            P + "Snapshot": ["snap.entries", "pendingCachedPhotos"],
            V + "Pages": ["imageKeys.firstIndex(of:", "keys.firstIndex(of:"],
        }
        for name, forbidden in checks.items():
            for fragment in forbidden:
                with self.subTest(name=name, fragment=fragment):
                    self.assertNotIn(fragment, read(name))

    def test_authority_is_the_unmodified_local_store(self):
        store = read("BearyEntrySyncStore")
        recoverable = store.split("static func loadDay(accountId:", 1)[1].split("return result", 1)[0]
        self.assertIn("seenIds.contains(entryId)", recoverable)
        self.assertIn("deduped(loadDayFile(dayKey: dayKey, directory: backup))", recoverable)
        strict = store.split("static func strictPeopleProjectionEntries", 1)[1].split("return rows", 1)[0]
        self.assertIn("strictReceiptEntries(in: dir, matching: nil, allowMissing: true)", strict)
        self.assertNotIn("backupDir(", strict)
        reader = store.split("func strictReceiptEntries(in dir:", 1)[1].split("return matches", 1)[0]
        self.assertIn("case .complete(let entries, let digest) = strictRepairDayRead(at: dir.appendingPathComponent(name))", reader)
        decoder = store.split("func strictRepairDayRead(at url:", 1)[1].split("\n    }", 1)[0]
        self.assertIn("decodeArrayForCompleteExport", decoder)
        self.assertIn("return .complete(entries, digest:", decoder)
        self.assertNotIn("loadDay(", decoder)
        self.assertNotIn("backupDir(", decoder)
        self.assertIn("matches.append(contentsOf: entries)", reader)
        self.assertNotIn("loadDay(", reader)
        self.assertIn("let items = completeExportItems(accountId: accountId)", store)
        self.assertIn("Set(records.filter { $0.value != .restore }.keys)", read("BearySyncTransport"))
        for gate in ("BearyTrashSyncStore.currentWriteSequence() == trash",
                     "BearyTombstoneStore.currentPeopleExposureRevision() == tombstones",
                     "BearyPeoplePublicationFence.shared.restorePublication(journal) == (installed ?? publication)"):
            self.assertIn(gate, store)
        self.assertIn("BearyLocalClearDurableState.markUnresolved()", read("BearySettingsViewControllerDelete"))
        for fallback in ("loadDay(", "loadReadableEntries(", "loadAllEntries(", "backupDir(",
                         "requireCompletionMarker", "BearyAPI.", "PhotoKit"):
            self.assertNotIn(fallback, read(ITEM))

    def test_native_suite_binds_production_projection(self):
        import re
        project = (APP.parent / "App.xcodeproj/project.pbxproj").read_text(encoding="utf8")
        phases = re.findall(r"isa = PBXSourcesBuildPhase;.*?runOnlyForDeploymentPostprocessing", project, re.S)
        for anchor in ("AppDelegate.swift", "BearyCoreTests.swift"):
            phase, = [s for s in phases if anchor + " in Sources" in s]
            self.assertEqual(phase.count(ITEM + ".swift in Sources"), 1)
            for source in ("BearyAPIModels", "BearyEntrySyncStore", "BearySyncTransport", "BearyDraftStore"):
                self.assertEqual(phase.count(source + ".swift in Sources"), 1)
        native = (APP.parent / "BearyCoreTests/BearyCoreTests.swift").read_text(encoding="utf8")
        self.assertIn("class BearyProfilePhotoIdentityTests: XCTestCase", native)


if __name__ == "__main__":
    unittest.main()
