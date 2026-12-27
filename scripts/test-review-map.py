"""Map handoff, location withdrawal and scoped paper row guardrails."""
from pathlib import Path
app = Path(__file__).resolve().parents[1] / 'ios/App/App'
read = lambda name: (app / (name + '.swift')).read_text('utf8')
profile = read('BearyProfileViewControllerPhotos')
moment = read('BearyReviewMomentView')
day = read('BearyReviewDayViewController')
vc = read('BearyDiaryMapViewController')
ui = read('BearyDiaryMapViewControllerUI')
cell = read('BearyReviewMapCell')
table = read('BearyDiaryMapViewControllerTable')
sheet = read('DiaryMapListSheetViewController')
assert 'entry.locationName' not in moment + day
assert 'mapSource.reviewEntry(entry)' in profile and 'row.id == id' in profile
assert 'BearyLocationDisplay.display(entry: row)' in profile and 'reviewMoment.placeEntryID' in profile
assert 'refreshReviewPlaces()' in read('BearyProfileViewControllerModules')
assert 'reviewDaySheet?.refreshPlaces()' in profile and 'reviewMoment.setPlace(nil' in profile
assert 'reviewFocusEntryID = nil' in ui and 'mapVC.reviewFocusEntryID = id' in profile
assert 'let group = groups.first(where: { $0.entries.contains(where: { $0.id == focus }) })' in vc
assert 'selectGroup(group)' in vc and 'mapView.topAnchor.constraint(equalTo: mapTopBar.bottomAnchor)' in vc
assert 'mapTopBar.backgroundColor = BearyReviewPaper.page' in vc
assert 'mapTopBar.backButton.setImage' in vc and 'accessibilityPerformEscape' in vc
assert 'BearyReviewPaper.page' in sheet and 'BearyDesktop.columnWidth' in sheet
assert 'self.mapSource.project([row]).first' in table and 'generation == self.returnRestoreGeneration' in table
assert 'withdrawReviewMapPrints()' in profile and 'clearPrint()' in ui
for token in ['profile.photoSourceIsCurrent','mapSource.reviewEntry(entry)','profile.photoSource?.proof?.entry(projected)',
              'index.pages.matches(id, at: offset)','cell.request == request','profile.boundMapImage(id)',
              'self.mapSource.isCurrent','profile.modulesGeneration == generation','profile.reviewPhotoRevision == index.revision',
              'BearyReviewHandoff.deliver','ticket.isCurrent','self.selectedGroup?.id == groupID']:
    assert token in cell, token
assert '.shared.load(' not in cell and 'CLGeocoder' not in cell and 'UserDefaults' not in cell
print('Location label boundary, focus by entry, local thumbnail guardrails and sheet checked.')

source = read('BearyDiaryMapViewControllerSync')
assert 'protected.formUnion(corpusVeto())' in source
assert 'reviewVeto.value(for: revision)' in source and '!corpusVeto().contains(id)' in source
assert 'reviewVeto = BearyReviewMapVeto()' in source.split('func invalidate()')[1]
for prohibited in ('cachedImage', 'BearyImageLoader', 'DispatchQueue', '.project([', 'cachedPhotoIDs.contains', 'entries.first('):
    assert prohibited not in cell
