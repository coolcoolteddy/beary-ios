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
                      'self.reviewWeekRequest == request', 'self.modulesGeneration == generation',
                      'self.reviewExposure()?.scope == exposure.scope','proof.scope == scope',
                      'reviewDaySheet?.withdraw()', 'reviewMoment.clear()', 'UIApplication.willResignActiveNotification'):
            self.assertIn(guard, w)
        self.assertIn('dismiss(animated: BearyMotion.animated(true)) { open(id) }', read('ReviewDayViewController'))
        self.assertIn('let entry = resolve(id)', w)
        self.assertIn('withdrawReviewWeek()', read('ProfileViewControllerPhotos'))
        self.assertNotIn('BearyAPI.', w)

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
