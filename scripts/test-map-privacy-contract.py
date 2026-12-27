"""B009 source contracts and synthetic reference cases. Does not launch iOS."""
import itertools
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
MAP = 'DiaryMapViewController'
PROFILE = 'ProfileViewController'
FILES = [PROFILE, 'ChromePages', 'APIModels', 'Location', 'SharedEntryLoader', 'MineSearchIndex', 'YearReviewFancyViewController']
FILES += [MAP + s for s in ('', 'Sync', 'Grouping', 'Table', 'UI', 'Load', 'Geocode', 'Annotations', 'MapDelegate')]
FILES += [PROFILE + s for s in ('Modules', 'Photos', 'Apply')]


def read(root):
    sources = {name: (root / 'ios/App/App' / ('Beary' + name + '.swift')).read_text(encoding='utf8')
            for name in FILES}
    sources['SceneDelegate'] = (root / 'ios/App/App/SceneDelegate.swift').read_text(encoding='utf8')
    return sources


def check(src):
    errors = []

    def require(name, *terms):
        for term in terms:
            if term not in src[name]:
                errors.append(name + ' missing ' + term)

    def count(name, term, n):
        if src[name].count(term) != n:
            errors.append(f'{name} expected {n} occurrences of {term}')

    for name in src:
        if 'mapSafeProjection' in src[name]:
            errors.append(name + ' retains locked projection')
    require('APIModels', 'isContentVisible && !isSample && !isPlaceholder',
            'isContentExposable && id?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false',
            '(faceLocked ?? 0) == 0 && (archived ?? 0) == 0',
            'counts[id] == 1, !blockedIds.contains(id)', 'return entry.isMapEligible',
            'isCountable: Bool { !isArchived && !isPlaceholder && !isSample }')
    require('MineSearchIndex', 'strictPeopleProjectionEntries(', 'row.isContentVisible && !row.isSample')
    require('YearReviewFancyViewController', 'for entry in yearEntries where !entry.isFaceLocked')
    require('Location', 'guard entry.isMapEligible else { return nil }',
            'guard entry.isPublic == true, let district', 'map.tasks.removeValue(forKey: key) != nil',
            'map.hits[key] = names\n                } else if sameAccount',
            'map.failures[key] = Date().timeIntervalSince1970\n                    } else if sameAccount')
    require('Location', 'entries.contains { groupDescriptor(entry: $0, viewerIsAuthor:',
            'guard let group = groupDescriptor(entry: entry, viewerIsAuthor:')
    for name in (PROFILE + 'Photos', PROFILE + 'Modules'):
        require(name, 'viewerUserIdValue == BearyBookmarkStore.accountId', 'mapSource.project(modulesCorpus, includeMissingLocal: true)',
                'BearyLocationMap.hasGroups(entries: entries')
    require(PROFILE + 'Modules', 'mapCoordinates = entries.compactMap', 'mapThumbnailView.removeAnnotations(',
            'mapThumbnailView.setVisibleMapRect(.world', 'mapEntryRow.isHidden = !mapEntryHasLocatedEntries')
    require(PROFILE + 'Photos', 'initialEntries: entries, source: mapSource')
    count(PROFILE + 'Apply', 'mapSource.edited(entry)', 2)
    require(PROFILE + 'Apply', 'mapSource.restore(entry, ticket: ticket)', 'mapSource.remove(entryId)')
    require(MAP, 'authority.project(initialEntries)', 'authority.maps.add(self)')
    require(MAP + 'Sync', 'owner == BearyBookmarkStore.currentOwner()', 'ownerGeneration == BearyPeoplePublicationFence.shared.rowOwnerGeneration',
            'session.isConfirmedLocalGuest', 'session.handoffLocalOwner() == id', '!BearyLocalClearDurableState.hasUnresolved',
            'strictPeopleProjectionEntries(', 'strictPeopleTrashIds(', 'strictPeopleBlockedIds(', 'proof.isCurrent()',
            'proof.publication == BearyPeoplePublicationFence.shared.current()', 'proof.trashSequence ==',
            'proof.tombstoneRevision ==', 'trash.union(tombstones)', 'guard ticket == generation',
            'return sameOwner && bound', 'guard self.isCurrent else', 'return rows[id]',
            '!protected.contains(id)', 'return acceptSignals(page, publication: proof.publication) && isCurrent', 'let excluded = deletes.excluded',
            'let held = denied', 'guard self.denied == held else { return }', '!excluded.contains(id)',
            '.bearyPeoplePrivacySourcesDidChange', 'BearyAPI.authEpochDidChange', 'proof = nil',
            'map.clearMapDataForIdentityChange()', 'profile.refreshMapEntry()')
    count(MAP + 'Sync', 'self.finishRead(ticket)', 2)
    require('APIModels', 'struct DiaryMapDenial: Equatable', 'private let attempt = UUID()',
            'let created = entry.createdAt, let updated = entry.updatedAt, updated > 0',
            'entry.isFaceLocked || entry.isArchived', '(entry.faceLockedAt ?? 0) <= updated',
            '(entry.archivedAt ?? 0) <= updated', 'guard previous.accountId == accountId, let old = previous.version',
            'old.id == next.id, old.created == next.created', 'old.updated != next.updated || old == next',
            'version = old.updated > next.updated ? old : next',
            'guard self.accountId == accountId, let prior = self.publication, publication > prior',
            'let version, row.isMapEligible, row.id == version.id, row.createdAt == version.created',
            'let revision = row.updatedAt, revision > version.updated',
            'lock = entry.isFaceLocked ? .pending : (previous?.lock ?? .unseen)',
            'archive = entry.isArchived ? .pending : (previous?.archive ?? .unseen)',
            'previous.publication != nil,', 'observed = previous?.observed',
            'row.faceLockedAt == nil || lock == .unseen,',
            'row.archivedAt == nil || archive == .unseen else { return false }',
            'let unlocked = row.faceLocked == 0', 'let restored = row.archived == 0',
            'let replay = observed.attempt == attempt && revision == observed.revision',
            '&& publication >= observed.publication',
            '&& unlocked == observed.unlocked && restored == observed.restored',
            'guard replay || (revision > observed.revision && publication > observed.publication) else { return false }',
            'observed = Observation(revision: revision, publication: publication, attempt: attempt,',
            'unlocked: unlocked, restored: restored)',
            'if lock == .pending && unlocked { lock = .cleared }',
            'if archive == .pending && restored { archive = .cleared }',
            'return lock != .pending && archive != .pending',
            'return version == Version(cached)')
    sync = MAP + 'Sync'
    require(sync, 'private var denied: [String: DiaryMapDenial] = [:]',
            'let publication = BearyPeoplePublicationFence.shared.current()\n        denied[id] = DiaryMapDenial(',
            'publication: publication, previous: denied[id]', 'guard let id = entry.id, !entry.isMapEligible else { return }',
            'func edited(_ entry: Entry) {\n        hold(entry)\n        invalidate()\n    }',
            'if rows[id] != nil, denied[id]?.recognizes(entry) == true { return nil }',
            'guard isCurrent, let proof else { return false }',
            'var resolved = held', 'if var denial = resolved[id] {',
            'let allowed = denial.superseded(by: row, accountId: accountId, publication: proof.publication)',
            'resolved[id] = denial\n                    guard allowed else { return nil }', 'let completed = resolved',
            'guard self.denied == held else { return }\n                self.proof = proof\n'
            '                guard self.isCurrent else { self.proof = nil; return }\n                self.denied = completed\n                self.rows = verified')
    count(sync, 'compactMap { veto($0) }', 2)
    count(sync, 'denied[id] = ', 1)
    count(sync, 'denied.remove', 0)
    count(sync, 'superseded(by:', 1)
    require(MAP + 'Load', 'guard mapSource.isCurrent, fetchLoadEpoch == BearyBookmarkStore.currentOwner().authEpoch',
            'guard mapSource.acceptPage(load.entries) else { return }\n        fetchCollected = mapSource.project(load.entries)')
    count(MAP + 'Load', 'cacheResult: false', 3)
    count('SharedEntryLoader', 'if cacheResult, let load = load', 2)
    require('SharedEntryLoader', 'cacheResult: Bool = true', 'cacheResult: cacheResult')
    require(MAP + 'Grouping', 'guard mapSource.isCurrent else', 'BearyLocationMap.groups(entries: allEntries',
            'generation == self.returnRestoreGeneration, self.mapSource.isCurrent')
    for name, n in [('Geocode', 7), ('Annotations', 3)]:
        count(MAP + name, 'generation == self.geocodeGeneration, self.mapSource.isCurrent', n)
    count(MAP + 'Annotations', 'map: mapLookups', 3)
    require(MAP + 'MapDelegate', 'clusterAnnotations[pin.clusterId] === pin', 'allSatisfy(ownsAnnotation)')
    require(MAP + 'Table', 'generation == self.returnRestoreGeneration', 'self.mapSource.project([row]).first',
            'self.onOpenEntry?(current)', 'guard mapSource.isCurrent else { return 0 }')
    require(MAP + 'UI', 'mapLookups.cancel()', 'loadGeneration += 1', 'clearMapReturnContext()', 'fetchCollected = []',
            'mapView.isHidden = true', 'tableView.isHidden = true', 'cell.contentConfiguration = nil',
            'groups = []', 'selectedGroup = nil', 'mapView.removeAnnotations(mapView.annotations)',
            'mapView.setVisibleMapRect(.world', 'marker.accessibilityLabel = nil', 'selectedEntryDisplayLines.removeAll()',
            'geocodeCache.removeAll()', 'groupDisplayNames.removeAll()', 'groupHierarchies.removeAll()',
            'statusLabel.text = ""', 'cancelLocalSearch?()', 'tableView.reloadData()')
    require('APIModels', 'pendingDeletes[id] = ticket', 'guard pendingDeletes[id] == ticket else { return false }',
            'pendingDeletes[id] = nil', 'var excluded: Set<String> { Set(pendingDeletes.keys) }')
    require(PROFILE, 'var mapSource = DiaryMapSource()', 'mapSource.requestIfNeeded()',
            'super.init(nibName: nil, bundle: nil)\n        mapSource.profile = self')
    require(PROFILE + 'Apply', 'alreadyPersisted ? nil : mapSource.remove(entryId)',
            'if alreadyPersisted { mapSource.invalidate() }')
    require('ChromePages', 'entryId: entryId, alreadyPersisted: true',
            'if let ticket = removal.profile?.mapRemoval {',
            'self.profileVC?.mapSource.didPersistDelete(entryId, accountId: accountId, ticket: ticket)')
    chrome = src['ChromePages']
    receipt = chrome.partition('let ok = BearyTombstonePropagation.writeDeleteTombstone(')[2]
    success = receipt.partition('guard ok else {')[2].partition('return\n                }')[2]
    if 'mapSource.didPersistDelete(' not in success.partition('BearyTombstonePropagation.noteDeleted(')[0]:
        errors.append('Map receipt outside the persisted success path')
    count('ChromePages', 'mapSource.didPersistDelete(', 1)
    require('SceneDelegate', 'self.profileVC?.mapSource.requestIfNeeded()\n            let userChanged =')
    require(MAP + 'Sync', 'guard profile?.viewerUserIdValue == accountId, deletes.settle(id, ticket: ticket)',
            'guard let id = entry.id, deletes.settle(id, ticket: ticket)', 'deletes.begin(id)',
            'deletes = previous.deletes', 'denied = previous.denied', 'guard let proof, sameOwner, bound else',
            '!retired && owner ==', 'if !sameOwner || !bound { retired = true }',
            'profile.mapSource === self', 'profile.viewerUserIdValue == BearyBookmarkStore.accountId,',
            'bound, !BearyLocalClearDurableState.hasUnresolved else', 'let next = DiaryMapSource(replacing: self)',
            'next.profile = profile\n            profile.mapSource = next\n            next.requestIfNeeded()',
            'self.orderedIds = ordered', 'return orderedIds.compactMap { protected.contains($0) ? nil : rows[$0] }',
            'protected.formUnion(corpusVeto())', 'Set(profile.modulesCorpus.compactMap { veto($0) })',
            'reviewVeto.value(for: revision)', 'reviewVeto = BearyReviewMapVeto()', 'guard let proof, isCurrent else',
            'self?.submitIfCurrent(start) ?? false',
            'BearyTombstoneStore.performIfPeopleExposureCurrent(proof.tombstoneRevision) {\n'
            '            submitted = BearyPeoplePublicationFence.shared.performIfCurrent(proof.publication, start)\n'
            '        }\n        guard admitted && submitted else {\n            invalidate()')
    count(MAP + 'Sync', 'deletes.settle(', 2)
    require(MAP + 'Load', 'load.isCapped ? fetchCollected : mapSource.project(load.entries, includeMissingLocal: true)')
    count(MAP + 'Geocode', 'mapSource.submitIfCurrent {\n            geocoder.geocodeAddressString(', 2)
    count(MAP + 'Geocode', 'mapSource.submitIfCurrent {\n            search.start {', 1)
    count(MAP + 'Geocode', 'geocoder.geocodeAddressString(', 2)
    require(MAP, 'self.mapLookups = authority.makeMapLookups()')
    require(MAP + 'UI', 'mapLookups = mapSource.makeMapLookups()')
    require('Location', 'submit = nil\n            waiting.removeAll()',
            'let start = { geocoder.reverseGeocodeLocation(location, completionHandler: receive) }\n'
            '        if let map {\n            guard map.submit?(start) == true else {',
            'map.tasks[key] = nil\n                map.waiting[key] = nil\n                return')
    require('APIModels', 'signals = previous?.signals ?? [:]',
            'previous.signals[next.updated] == nil || previous.signals[next.updated] == next',
            'if let next { signals[next.updated] = next }',
            'guard version != nil, let signal = Version(entry) else { return false }',
            'return matches(entry) || signals[signal.updated] == signal',
            'for entry in batch {\n            guard (entry.faceLocked ?? 0) != 0 || (entry.archived ?? 0) != 0,',
            'let id = entry.id, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }',
            'guard prior.version != nil else { continue }',
            'let reasserted = primary && ((entry.isFaceLocked && prior.lock == .cleared)',
            '|| (entry.isArchived && prior.archive == .cleared))',
            'if prior.recognizes(entry) && !reasserted { continue }',
            'ledger[id] = Self(entry, accountId: accountId, publication: publication, previous: prior)\n'
            '            changed = true')
    require(sync, 'if let previous, previous.owner.accountId == owner.accountId',
            'guard sameOwner, bound, accountId == owner.accountId, profile?.mapSource === self,',
            'let publication = BearyPeoplePublicationFence.shared.current() else { return { _ in } }',
            'guard let self, self.profile?.mapSource === self else { return }\n'
            '            self.acceptSignals(batch, publication: publication)',
            'var next = denied\n        let changed = DiaryMapDenial.ingest(batch, accountId: owner.accountId, publication: publication,\n'
            '                                            primary: false, into: &next)',
            'guard changed else { return true }\n        denied = next\n        invalidate()\n        return false',
            'var resolved = held\n            DiaryMapDenial.ingest(primary, accountId: accountId, publication: proof.publication,\n'
            '                                  primary: true, into: &resolved)\n'
            '            let eligible = Entry.mapEntries(in: primary, blockedIds: trash.union(tombstones))')
    count(sync, 'guard sameOwner, bound, publication == BearyPeoplePublicationFence.shared.current() else { return false }', 2)
    count(sync, 'DiaryMapDenial.ingest(', 2)
    count(sync, 'rows[id] != nil', 1)
    profile = PROFILE + 'Modules'
    count(profile, 'let receiveMapCorpus = mapSource.corpusReceiver(accountId: profileId)', 2)
    count(profile, 'generation == strongSelf.modulesGeneration,\n                      profileId == strongSelf.modulesProfileId else { return }', 2)
    require(profile, 'receiveMapCorpus(local)\n                strongSelf.modulesLocalCorpus = local',
            'let fresh = listValue.entries ?? []\n'
            '                    if ownerProofValid && requestOwner == BearyBookmarkStore.currentOwner() {\n'
            '                        receiveMapCorpus(fresh)')
    require('SharedEntryLoader', 'entries: readable ?? []', 'entries: BearyEntrySyncStore.mergingArchiveEntries(',
            'if nextSeenIds.contains(id) { continue }', 'nextCollected.append(entry)')
    require(MAP + 'Load', 'generation == self.loadGeneration', 'self?.loadGeneration == generation')
    return errors


class MapPrivacy(unittest.TestCase):
    def test_sources(self):
        self.assertEqual(check(read(ROOT)), [])

    def test_synthetic_restore_and_rebind(self):
        # Independent reference traces, never substitute these for native execution.
        for same, bound, current, original, durable, strict, protected in itertools.product((False, True), repeat=7):
            pending = {"e": 2}
            if durable and same and pending.get("e") == (2 if original else 1):
                del pending["e"]
            restored = {"e"} if strict and not protected else set()
            display = restored.difference(pending) if same and bound and current else set()
            self.assertEqual(bool(display), all((same, bound, current, original, durable, strict, not protected)))

    def test_synthetic_superseded_scans(self):
        # Reference traces only. A late scan cannot settle ABA or a newer source.
        for owner, bound, source, generation, attempt, proof, strict, newer, cleared in itertools.product(
                (False, True), repeat=9):
            current = ("A", 2, 9, 4, 12)
            scan = ("A" if owner else "B", 2 if source else 1, 9 if generation else 7,
                    4 if attempt else 3, 12 if proof else 10)
            primary = (["ordinary"] if strict and newer and cleared else [])
            published = primary if bound and scan == current else []
            self.assertEqual(bool(published), all((owner, bound, source, generation, attempt,
                                                   proof, strict, newer, cleared)))

    def test_mixed_unknowns_and_authoritative_clears(self):
        # V10 asserts one marker. V11 asserts the other and cannot retire V10.
        for first, optimistic, earlier, later in itertools.product(
                (0, 1), (None, 0, 1), itertools.product((None, 0), repeat=2), itertools.product((None, 0), repeat=2)):
            pending = {first}
            second = [1, 1]
            second[first] = optimistic
            pending.update(i for i, flag in enumerate(second) if flag == 1)
            self.assertEqual(pending, {0, 1})
            for flags in (earlier, later):
                pending.difference_update(i for i, flag in enumerate(flags) if flag == 0)
                if flags is earlier:
                    self.assertEqual(not pending, earlier == (0, 0))
            self.assertEqual(not pending, all(0 in pair for pair in zip(earlier, later)))

    def test_hidden_ingress_replacement_and_replay(self):
        # Synthetic model of the guarded call sites above. No Swift execution.
        for source, first in itertools.product(('primary', 'page', 'profile-local', 'profile-server'), (0, 1)):
            history, pending = {10: first}, {first}
            nonce, withdrawals = 1, 0

            def observe(batch, primary=False):
                nonlocal nonce, withdrawals
                before = nonce
                for rev, bit in batch:
                    if rev in history and history[rev] == bit and (not primary or bit in pending):
                        continue
                    if rev is None or rev in history and history[rev] != bit:
                        pending.add('unknown')
                        nonce += 1
                        break
                    history[rev] = bit
                    pending.add(bit)
                    nonce += 1
                withdrawals += int(not primary and nonce != before)

            def display(explicit):
                pending.difference_update(explicit)
                # The unrelated local-only row is still present.
                rows = ['local'] if pending else ['local', 'e1']
                return rows, len(rows), ['place'] if 'e1' in rows else []

            page = [(11, 1-first)] * 2
            observe(page, primary=source == 'primary')
            self.assertEqual((nonce, withdrawals), (2, int(source != 'primary')))
            replay = [(10, first)] + page
            observe(replay)
            self.assertEqual(display({first}), (['local'], 1, []))
            observe(replay)
            self.assertEqual(display(set()), (['local'], 1, []))
            self.assertEqual(display({1-first}), (['local', 'e1'], 2, ['place']))
            observe(replay)
            self.assertEqual((nonce, withdrawals), (2, int(source != 'primary')))
            self.assertEqual(display(set())[1], 2)
            observe(page, primary=True)
            self.assertEqual(display({first}), (['local'], 1, []))
            observe([(12, first), (13, 1-first)])
            self.assertEqual(withdrawals, 1 + int(source != 'primary'))
            observe([(10, 1-first)])
            self.assertEqual(display({0, 1}), (['local'], 1, []))

    def test_delayed_receivers_and_clear(self):
        # A delayed primary must not publish its local copy after a page
        # changed the attempt. Profile generation is independent of map redraw.
        def receive(source, state, batch):
            owner, binding, publication, ticket, ledger = state
            snapshot = ledger.copy()

            def commit(current, bound=True, clearing=False):
                user, identity, pub, generation, live = current
                if not bound or clearing or user != owner or identity != binding:
                    return
                if pub != publication or ticket != generation:
                    return
                if source == 'primary':
                    if live == snapshot:
                        live.clear()
                        live.update(batch)
                else:
                    live.update(batch)
            return commit

        for source in ('primary', 'page', 'profile-local', 'profile-server'):
            state = ('A', 3, 7, 2, {10})
            callback = receive(source, state, {11})
            for index, change in enumerate(('B', 4, 8, 3)):
                late = list(state)
                late[index] = change
                callback(late)
                self.assertEqual(state[-1], {10})
            callback(state, clearing=True)
            callback(state, bound=False)
            self.assertEqual(state[-1], {10})
            stale_read = receive('primary', state, set())
            callback(state)
            stale_read(state)
            self.assertEqual(state[-1], {11} if source == 'primary' else {10, 11})
            rebound = ('A', 4, 7, 2, state[-1].copy())
            receive('profile-local', state, {12})(rebound)
            self.assertNotIn(12, rebound[-1])
            self.assertIn(11, rebound[-1])

    def test_synthetic_submission_race(self):
        for bound, ticket, tombstones, publication in itertools.product((False, True), repeat=4):
            submissions = []
            if bound and ticket and tombstones and publication:
                submissions.append("synthetic")
            self.assertEqual(len(submissions), int(all((bound, ticket, tombstones, publication))))

    def test_synthetic_reference_matrix(self):
        # Independent policy examples, not a Swift runtime test.
        for lock, vault, local, example, placeholder in itertools.product(
                (None, 0, 1, 2), (None, 0, 1, -1), (False, True), (False, True), (False, True)):
            countable = vault != 1 and not example and not placeholder
            eligible = countable and lock != 1 and (lock or 0) == 0 and (vault or 0) == 0
            expected = (lock in (None, 0) and vault in (None, 0) and not example and not placeholder)
            self.assertEqual(eligible, expected, (lock, vault, local, example, placeholder))
            if lock == 1 and not vault and not example and not placeholder:
                self.assertTrue(countable)
                self.assertFalse(eligible)


if __name__ == '__main__':
    unittest.main()
