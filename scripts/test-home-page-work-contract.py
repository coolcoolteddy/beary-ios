#!/usr/bin/env python3
"""Differential model for local pagination. Synthetic tuples only."""
from itertools import islice
from pathlib import Path
from random import Random

src = (Path(__file__).resolve().parents[1] / 'ios/App/App/BearyTimelineFetch.swift').read_text(encoding='utf-8')


def check(entries, known, cursor, limit=20):
    def accept(row):
        date, ident = row
        return date is not None and ident is not None and ident not in known and row < cursor

    old = list(filter(accept, entries))
    window = list(islice(filter(accept, entries), limit + 1))
    assert (old[:limit], len(old) > limit) == (window[:limit], len(window) > limit)
    return len(old), len(window)


for n in (0, 1, 19, 20, 21, 22, 10000):
    assert check([(t, str(t)) for t in reversed(range(n))], set(), (n, 'a')) == (n, min(n, 21))
assert check([(4, 'd'), (4, 'c'), (4, 'b'), (4, 'a'), (3, None), (None, 'a')], {'b'}, (4, 'c')) == (1, 1)
rng = Random(4275)
for _ in range(500):
    rows = sorted(((rng.randrange(8), str(i)) for i in range(rng.randrange(400))), reverse=True)
    check(rows, {i for _, i in rows if rng.randrange(4) == 0}, (rng.randrange(8), '40'))

page = src.split('private func loadTimelineLocalNextPage(', 1)[1].split('func loadTimelineNextPage(', 1)[0]
queue, ui = page.split('DispatchQueue.main.async', 1)
assert queue.index('dayDiskReadQueue.async') < queue.index('let knownIds =')
for item in ('retiredLocalEntries(userId: userId)', 'for entry in local', '!knownIds.contains(entryId)',
             'createdAt < lastCreated || (createdAt == lastCreated && entryId < lastId)', 'if nextRows.count == limit',
             'hasMore = true', 'break', 'nextRows.append(entry)'):
    assert item in queue, item
assert queue.index('if nextRows.count == limit') < queue.index('break') < queue.index('nextRows.append(entry)')
assert '[nextRows, hasMore]' in ui and 'older' not in ui and 'timelineHasMore = hasMore' in ui
for guard in ('nextPageSeq == strongSelf.timelineFirstPageSeq', 'currentUser?.id == userId',
              'registerFooterCorpus(entries: nextRows', 'appendedPageDiff(oldSections: oldSections)',
              'performBatchUpdates', 'tableView.reloadData()'):
    assert guard in ui, guard
print('page: 508 synthetic cases, same rows, order and hasMore')
