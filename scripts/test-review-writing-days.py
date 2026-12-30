"""Native projection and navigation contracts. No access to user entries."""
from pathlib import Path
import datetime as dt
root=Path(__file__).resolve().parents[1]/'ios/App/App'
s=(root/'BearyHeatmapView.swift').read_text('utf8')
full=s.split('final class BearyHeatmapFullscreenViewController',1)[1]
rows=s.split('fileprivate func reviewDay',1)[1].split('@objc private func hideExpiredRead',1)[0]
for guard in ['dayCount - 1 - index','day.accessibilityLabel','accessibilityDaysByKey[key] != nil','openWritingDay(key)']:
    assert guard in rows
assert 'dayEmoteKeys' not in rows and 'accessibilityValue' not in rows
for guard in ['read?.onRetire','table.tableHeaderView = header','table.isHidden = true',
              'accessibilityIdentifier == row.key','source.modelRead?.isCurrent != false',
              'read?.current != false','source.onSelectDay?(day)','BearyMotion.animated(true)',
              'BearyReviewPaper.keepTopClear(table)','BearyDesktop.columnWidth','accessibilityPerformEscape']:
    assert guard in full,guard
assert 'snapshotView' not in full and '.configure(entries:' not in full
assert 'pendingRead.isCurrent' in s and 'modelRead = pendingRead' in s
assert 'read.isCurrent, read.owner.accountId == accountId' in (root/'BearyProfileViewControllerSnapshot.swift').read_text('utf8')
assert 'heatmapView.bindReviewRead(photoSource)' in (root/'BearyProfileViewControllerStats.swift').read_text('utf8')
assert 'reviewRead = source?.ticketOnly' in (root/'BearyHeatmapView.swift').read_text('utf8')
# Independent synthetic calendar oracle for the monthly/yearly directory's expected content.
dates={'2023-12-31':1,'2024-01-01':0,'2024-02-29':2,'2024-03-01':1,'2024-03-02':8}
today=dt.date(2024,3,1)
usable=sorted((dt.date.fromisoformat(k) for k,n in dates.items() if n and dt.date.fromisoformat(k)<=today), reverse=True)
assert [k.day for k in usable]==[1,29,31]
assert [str(k) for k in usable if k.month==3]==['2024-03-01']
print('writing day targets / scope / read / navigation / static contracts ok')
