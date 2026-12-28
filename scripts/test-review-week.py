#!/usr/bin/env python3
"""Offline synthetic regression model and contracts. Does not launch the app or open an archive."""
import datetime as dt
from collections import Counter
from pathlib import Path
import json
import unittest
from zoneinfo import ZoneInfo

APP = Path(__file__).resolve().parents[1] / 'ios' / 'App' / 'App'
def read(name):
    return (APP / ('Beary' + name + '.swift')).read_text(encoding='utf8')

def project(rows, now):
    days = {now - dt.timedelta(days=n): [] for n in reversed(range(7))}
    for key, timestamp, zone, available in rows:
        date = timestamp.astimezone(ZoneInfo(zone)).date()
        if available and date in days:
            days[date].append((timestamp, key))
    return [[key for _, key in sorted(group, reverse=True)] for group in days.values()]

def media(rows):
    out = []
    for entry, keys in rows:
        seen = Counter()
        for key in keys:
            out.append((entry, key, seen[key]))
            seen[key] += 1
    return out

class Week(unittest.TestCase):
    def test_date_line_leap_and_no_data(self):
        instant = dt.datetime(2024, 3, 1, 2, tzinfo=dt.timezone.utc)
        today = instant.date()
        items = [('local', instant, 'America/Los_Angeles', True),
                 ('east', instant, 'Asia/Shanghai', True), ('lock', instant, 'Asia/Shanghai', False),
                 ('trash', instant, 'UTC', False), ('second', instant - dt.timedelta(hours=1), 'UTC', True)]
        self.assertEqual(project(items, today), [[]]*5 + [['local'], ['east','second']])
        self.assertEqual(project(items, today + dt.timedelta(days=7)), [[]]*7)
        self.assertEqual(project([], today), [[]]*7)

    def test_dst_and_rollover(self):
        for now in [dt.date(2026, 1, 1), dt.date(2026, 3, 9), dt.date(2026, 11, 2)]:
            rows = [(str(i), dt.datetime.combine(now-dt.timedelta(days=i), dt.time(13),
                     ZoneInfo('America/New_York')), 'America/New_York', True) for i in range(10)]
            self.assertEqual(project(rows, now), [[str(i)] for i in reversed(range(7))])

    def test_no_bitmap_identity_or_dropped_occurrences(self):
        all_ids = media([('new',['p','p','q']),('old',['p','x']),('other',['q'])])
        self.assertEqual(len(set(all_ids)), 6)
        for shown in [[], all_ids[:3], all_ids[3:5], all_ids[5:]]:
            wall = [i for i in all_ids if i not in shown][:6]
            self.assertCountEqual(wall + shown, all_ids)
            for ident in wall + shown:
                self.assertEqual(all_ids[all_ids.index(ident)], ident)
        self.assertEqual(all_ids[3], ('old','p',0))
        self.assertEqual(all_ids[1], ('new','p',1))

    def test_live_authority_and_late_callbacks(self):
        original = dict(account=1, auth=1, generation=1, request=1, revision=1, ids=['a'], active=True,
                        blocked=False, locked=False, trash=False, tombstone=False)
        resolve = lambda current: current == original and 'a' in current['ids']
        for key in original:
            self.assertFalse(resolve(dict(original, **{key: [] if key=='ids' else
                not original[key] if type(original[key]) is bool else 2})))
        self.assertTrue(resolve(original))
        w = read('ProfileViewControllerWeek')
        for guard in ('source.isCurrent','ticket.isCurrent','currentExposure()', 'exposure.sourceVerified',
                      'self.reviewWeekRequest == request', 'self.reviewPhotoRevision == generation',
                      'self.reviewExposure()?.scope == exposure.scope','proof.scope == scope',
                      'reviewDaySheet?.withdraw()', 'reviewMoment.clear()', 'UIApplication.willResignActiveNotification'):
            self.assertIn(guard, w)
        self.assertIn('dismiss(animated: BearyMotion.animated(true)) { open(id) }', read('ReviewDayViewController'))
        self.assertIn('let entry = resolve(id)', w)
        self.assertIn('withdrawReviewWeek()', read('ProfileViewControllerPhotos'))
        self.assertNotIn('BearyAPI.', w)

    def test_equal_complete_refresh_preserves_original_proof_only(self):
        facts = dict(complete=True, partial=False, failed=False, mixed=False,
                     recovering=False, generation=True, profile=True, owner=True,
                     clear=True, publication=True, trash=True, tombstones=True,
                     old_current=True, new_current=True, old_proof=True,
                     new_proof=True, original_source=True, revision=True,
                     bookmark_owner=True, annual_owner=True, same_bytes=True)
        def retain(f):
            return (not any(f[k] for k in ('partial', 'failed', 'mixed', 'recovering'))
                    and all(f[k] for k in f if k not in ('partial', 'failed', 'mixed', 'recovering')))
        self.assertTrue(retain(facts))
        for key in facts:
            self.assertFalse(retain(dict(facts, **{key: not facts[key]})), key)
        first = {'id': 'synthetic-a', 'title': 'same', 'locked': False, 'images': ['a', 'a']}
        second = {'id': 'synthetic-b', 'title': 'same'}
        canon = lambda rows: json.dumps(rows, sort_keys=True, ensure_ascii=False)
        original = [first, second]
        self.assertEqual(canon(original), canon([dict(reversed(list(first.items()))), second]))
        self.assertNotEqual(canon(original), canon([second, first]))
        self.assertNotEqual(canon(original), canon([dict(first, locked=True), second]))
        self.assertNotEqual(canon(original), canon([dict(first, images=['a']), second]))
        vc = read('ProfileViewController')
        self.assertIn('var modulesGeneration = 0\n', vc)
        for token in ('var modulesCorpus:', 'var modulesLocalCorpus:', 'var photoSource:', 'var serverPhotoSource:'):
            line = next(line for line in vc.splitlines() if token in line)
            self.assertIn('retireReviewProjection()', line)
        modules = read('ProfileViewControllerModules')
        schedule = modules.split('func scheduleModulesRefresh()', 1)[1].split('func loadLocalModulesCorpus', 1)[0]
        self.assertLess(schedule.index('if !photoSourceIsCurrent { withdrawProfilePhotos() }'),
                        schedule.index('modulesGeneration += 1'))
        restore = modules.split('func loadLocalModulesCorpus', 1)[1].split('func mergeModulesCorpus', 1)[0]
        self.assertLess(restore.index('let oldSource ='), restore.index('DispatchQueue.global'))
        self.assertLess(restore.index('BearyReviewLocalCorpusComparison.matches(oldLocal, local)'),
                        restore.index('DispatchQueue.main.async'))
        kept = restore.split('if !localRecovery, localComplete, sameLocalCorpus, let oldSource,', 1)[1].split('strongSelf.photoSource = photoTicketWithProof', 1)[0]
        for guard in ('strongSelf.photoSource === oldSource', 'strongSelf.reviewPhotoRevision == oldRevision',
                      'strongSelf.modulesCorpusComplete', '!strongSelf.modulesCorpusPartial',
                      '!strongSelf.modulesLoadFailed', 'strongSelf.modulesServerCorpus.isEmpty',
                      'strongSelf.photoSourceIsCurrent', 'oldSource.hasSameCurrentRead(as: photoTicketWithProof)',
                      'strongSelf.viewerUserIdValue == profileId', 'bookmarkSourceOwner.accountId == profileId',
                      'strongSelf.reviewBookmarkCorpusOwner == bookmarkSourceOwner',
                      'strongSelf.yearReviewLocalOwner == bookmarkSourceOwner',
                      'bookmarkSourceOwner == BearyBookmarkStore.currentOwner()',
                      'receiveMapCorpus(local)', 'BearyDiaryPin.noteEntries(local)',
                      'strongSelf.renderModules()', 'if !strongSelf.isGuestProfile',
                      'strongSelf.saveStatsSnapshotIfNeeded(entries: strongSelf.modulesCorpus)'):
            self.assertIn(guard, kept)
        for change in ('photoSource = photoTicket', 'modulesCorpus = ', 'modulesLocalCorpus = ', 'mergeModulesCorpus()'):
            self.assertNotIn(change, kept)
        helper = read('ProfilePhotosViewControllerPermissions').split('func hasSameCurrentRead', 1)[1].split('static let invalidations', 1)[0]
        for proof in ('isCurrent, other.isCurrent, proof != nil, other.proof != nil', 'clear == otherClear',
                      'owner == other.owner', 'rows.publication == otherRows.publication',
                      'rows.trash == otherRows.trash', 'rows.tombstones == otherRows.tombstones',
                      'return isCurrent && other.isCurrent'):
            self.assertIn(proof, helper)
        comparator = read('ReviewTransit').split('enum BearyReviewLocalCorpusComparison', 1)[1].split('struct BearyReviewPrintState', 1)[0]
        for token in ('encoder.outputFormatting = [.sortedKeys]', 'try? encoder.encode(previous)',
                      'try? encoder.encode(fresh)', 'else { return false }', 'return before == after'):
            self.assertIn(token, comparator)
        w = read('ProfileViewControllerWeek')
        self.assertNotIn('modulesGeneration', w)
        self.assertEqual(w.count('reviewPhotoRevision'), 6)

    def test_source_and_accessibility(self):
        w = read('ReviewWeek')
        for token in ('date(byAdding: .day', 'entryDayStart(', 'checking: candidates',
                      'candidates.compactMap(proof.entry)', 'day >= first, day <= today',
                      'initialSlot', 'accessibilityValue', 'UIAccessibility.isVoiceOverRunning'):
            self.assertIn(token, w)
        v = read('ReviewMomentView')
        for token in ('request == self.revision','button.photoID == id','owner.currentReviewExposure()',
                      'moment.layer.removeAllAnimations()', 'BearyMotion.animated(true)', 'cancelTracking'):
            self.assertIn(token, v)
        p = read('ProfileViewControllerPhotos')
        for token in ('let ids = projection.pages.ids', 'let shown = reviewPresentedIDs', '!shown.contains($0.id)', 'pages.index(of: id)', 'cachedPreviewIDs.contains(id)',
                      'pages.matches(id, at: button.tag)', 'totalCount == wall.count', 'viewer.profileID('):
            self.assertIn(token, p)
        self.assertIn('BearyReviewPaper.apply(to: self)', read('ReviewDayViewController'))
        self.assertIn('max(7 * 44, columnWidth)', read('ProfileViewControllerLayout'))
        for width in (320, 393, 600):
            self.assertGreaterEqual(min(width,max(308,width-40)) / 7, 44)
        catalog = json.loads((APP/'Localizable.xcstrings').read_text('utf8'))['strings']
        for suffix in ['read_entry','title','read_day']:
            self.assertEqual(set(catalog['profile.week.'+suffix]['localizations']), {'zh-Hans','en'})

if __name__ == '__main__':
    unittest.main()
