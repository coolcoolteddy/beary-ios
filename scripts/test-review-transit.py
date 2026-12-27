"""Deterministic synthetic schedule oracle. See BearyReviewTransitTests for tests of the actual Swift helpers."""
from dataclasses import dataclass, replace
from datetime import datetime, timedelta, timezone
from itertools import permutations
from unittest import TestCase, main
from zoneinfo import ZoneInfo


@dataclass(frozen=True)
class Ticket:
    owner: str = 'one'
    clear: int = 0
    source: int = 1
    active: bool = True


@dataclass(frozen=True)
class Row:
    id: str
    photos: tuple = ('image0',)
    day: str = '2026-12-27'
    locked: bool = False
    tombstone: bool = False
    trash: bool = False
    primary: bool = True
    owner: str = 'one'


def project(ticket, rows):
    """Reject uncertain primary membership. Locked rows may contribute only to the count."""
    if not ticket.active or any(not row.primary or row.owner != ticket.owner for row in rows):
        return None
    if len({row.id for row in rows}) != len(rows):
        return None
    counted = [row for row in rows if not row.trash and not row.tombstone]
    visible = {row.id: row for row in counted if not row.locked}
    by_occurrence = {}
    for row in visible.values():
        ordinal = {}
        for key in row.photos:
            n = ordinal.get(key, 0)
            ordinal[key] = n + 1
            by_occurrence[row.id, key, n] = row
    return len(counted), visible, by_occurrence


class Paper:
    def __init__(self):
        self.rows = [Row('a', ('image0', 'image0')), Row('b'), Row('closed', locked=True)]
        self.ticket = Ticket()
        self.slots = self.rebuilds = self.projects = 0
        self.day = '2026-12-27'
        self.cursor = (self.ticket.owner, self.day, 2024, 'b')
        self.view = self.ax = self.viewer = None
        self.photos, self.shown = {}, set()
        self.shares = []
        self.scan = (1, 1)
        self.cache_mutations = []
        self.set_source(self.ticket)

    def set_source(self, new):
        self.ticket = new
        self.shown.clear()
        self.view = self.ax = self.viewer = None
        self.projects += 1
        result = project(new, self.rows)
        self.total, self.by_id, self.photos = result or (None, {}, {})
        if self.cursor[:2] != (new.owner, self.day):
            self.cursor = (new.owner, self.day, None, None)

    def select(self):
        self.slots += 1
        if self.shown:
            self.rebuilds += 1
        self.shown.clear()

    def print_result(self, token, slot, key, ok):
        if not ok or token != self.ticket or slot != self.slots or key not in self.photos:
            return
        if key not in self.shown:
            self.shown.add(key)
            self.rebuilds += 1

    def open(self, original, key, day, scan=None):
        row = self.photos.get(key)
        if (original != self.ticket or not row or row.day != day or
                (scan is not None and scan != self.scan)):
            return False
        self.view = self.ax = self.viewer = (key, row.id)
        return True

    def share(self, token, key):
        if token == self.ticket and key in self.photos:
            self.shares.append(key)

    def map_image(self, token, key):
        if token == self.ticket and key in self.photos and key in self.shown:
            return key  # already rendered pixel, never a cache request
        return None


class Review(TestCase):
    def test_retry_repeat_and_cost(self):
        p = Paper()
        a, again, b = p.photos
        self.assertEqual((a, again, b), (('a', 'image0', 0), ('a', 'image0', 1), ('b', 'image0', 0)))
        for _ in range(2500):
            p.select()
            p.print_result(p.ticket, p.slots, a, False)
        self.assertEqual((p.projects, p.rebuilds), (1, 0))
        p.print_result(p.ticket, p.slots - 1, a, True)
        self.assertEqual(set(p.photos) - p.shown, {a, again, b})
        for _ in range(20):
            p.print_result(p.ticket, p.slots, a, True)
        self.assertEqual(set(p.photos) - p.shown, {again, b})
        self.assertEqual((p.projects, p.rebuilds), (1, 1))
        for key in (again, b, again, a):
            self.assertTrue(p.open(p.ticket, key, p.day))
            self.assertEqual(p.viewer, (key, key[0]))
        p.select()
        self.assertEqual((len(p.shown), p.rebuilds), (0, 2))

    def test_primary_only(self):
        p = Paper()
        self.assertEqual(p.total, 3)
        self.assertNotIn('closed', p.by_id)
        self.assertFalse(any(k[0] == 'closed' for k in p.photos))
        for row in (Row('a'), Row('other', primary=False), Row('other', owner='two')):
            self.assertIsNone(project(p.ticket, p.rows + [row]))
        self.assertEqual(project(p.ticket, [Row('gone', tombstone=True), Row('deleted', trash=True)]),
                         (0, {}, {}))

    def test_background_and_membership(self):
        p = Paper()
        for year, ref in ((2024, 'a'), (2025, 'b')):
            p.cursor = (p.ticket.owner, p.day, year, ref)
            p.open(p.ticket, (ref, 'image0', 0), p.day)
            p.set_source(replace(p.ticket, active=False))
            self.assertEqual((p.view, p.ax, p.viewer), (None, None, None))
            p.set_source(replace(p.ticket, source=p.ticket.source+1, active=True))
            self.assertEqual((p.cursor[2], p.by_id[p.cursor[3]].id), (year, ref))
        p.rows[1] = replace(p.rows[1], locked=True)
        p.set_source(replace(p.ticket, source=6))
        self.assertIsNone(p.by_id.get(p.cursor[3]))
        p.day = '2026-12-28'
        p.set_source(p.ticket)
        self.assertEqual(p.cursor[2:], (None, None))

    def test_stale_intent_and_unknown_scan(self):
        p = Paper()
        original = p.ticket
        key = next(iter(p.photos))
        current = replace(original, source=2)
        p.set_source(current)
        self.assertFalse(p.open(original, key, p.day))
        self.assertFalse(p.open(current, key, '2026-12-26'))
        self.assertFalse(p.open(current, ('a', 'image0', 2), p.day))
        scan = p.scan
        p.scan = (1, 2)
        self.assertFalse(p.open(current, key, p.day, scan))
        self.assertTrue(p.open(current, key, p.day, p.scan))
        p.set_source(replace(current, source=3))  # profile-only invalidation
        self.assertEqual((p.view, p.ax, p.viewer), (None, None, None))

    def test_post_render_revocation_interleavings(self):
        for cause in ('trash', 'locked', 'tombstone', 'owner', 'clear', 'source', 'background'):
            for seq in permutations(('tap', 'revoke', 'share', 'deliver', 'map')):
                p = Paper()
                token, key = p.ticket, next(iter(p.photos))
                revoked = False
                for action in seq:
                    if action == 'revoke':
                        revoked = True
                        options = {'owner': {'owner': 'two'}, 'clear': {'clear': 1},
                                   'background': {'active': False}}
                        if cause in ('trash', 'locked', 'tombstone'):
                            p.rows[0] = replace(p.rows[0], **{cause: True})
                        p.set_source(replace(token, **options.get(cause, {'source': 2})))
                    if action == 'tap':
                        self.assertEqual(p.open(token, key, p.day), not revoked)
                    if action == 'share':
                        p.share(token, key)
                        self.assertEqual(bool(p.shares), not revoked)
                    if action == 'deliver':
                        p.print_result(token, p.slots, key, True)
                    if action == 'map':
                        self.assertEqual(p.map_image(token, key), key if key in p.shown else None)
                    if revoked:
                        self.assertEqual((p.view, p.ax, p.viewer, len(p.shown)), (None, None, None, 0))
                self.assertFalse(p.cache_mutations)

    def test_map_batch_and_cold_miss(self):
        p = Paper()
        p.rows = [Row(str(n)) for n in range(4000)]
        p.set_source(replace(p.ticket, source=2))
        for k in p.photos:
            self.assertIsNone(p.map_image(p.ticket, k))
        self.assertEqual((len(p.photos), p.projects, p.cache_mutations), (4000, 2, []))

    def test_calendar_rollover(self):
        zone = ZoneInfo('America/New_York')
        for month, day, hours in ((3, 8, 23), (11, 1, 25)):
            start = datetime(2026, month, day, tzinfo=zone)
            end = start + timedelta(days=1)
            self.assertEqual((end.timestamp() - start.timestamp()) / 3600, hours)
            before = end.astimezone(timezone.utc) - timedelta(seconds=1)
            self.assertNotEqual(before.astimezone(zone).date(), end.date())
            for other in (ZoneInfo('Asia/Shanghai'), ZoneInfo('Europe/London')):
                self.assertEqual(before.astimezone(other).date(), end.astimezone(other).date())


if __name__ == '__main__':
    main()
