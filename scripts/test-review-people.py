"""Review -> People C -> a currently permitted profile occurrence. No local content."""
from pathlib import Path
root = Path(__file__).resolve().parents[1] / 'ios/App/App'
read = lambda file: (root / ('Beary' + file + '.swift')).read_text('utf8')
people = read('People')
shelf = people.split('private final class BearyReviewPeopleShelf: UIView')[1].split('private final class BearyPersonListCell')[0]
route = read('ReviewPeopleRoute')
detail = people.split('final class BearyPersonDetailViewController')[1]
layout = read('ProfileViewControllerLayout')
assert 'isVisible(people: people, groups: groups)' in people
assert 'peopleStamp?.namesRevision' in layout and 'scope?.ownerGeneration' in layout
assert 'self.cachedPeopleModuleView === shelf' in layout
for token in ['.prefix(3)', 'photoLimit: 3', 'BearyPersonListCell(', 'personPresentation(of: person',
              'cell.configure(', 'self.stamp == stamp', 'revokePhotos()', 'isFullyCurrent()', '.bearyPeopleExposureDidChange']:
    assert token in shelf, token
assert 'private var liveLeafExposure' not in read('ProfileViewControllerLeaves')
assert 'proof.scope == stamp.scope' in detail and 'cell.accessibilityIdentifier == id' in detail
assert 'proof.ownedPhotos.contains(ref)' in detail and 'reviewViewer?.retireProfilePages()' in detail
assert 'UIAccessibilityCustomAction(name: editLabel)' in detail
for token in ['ticket.isCurrent', 'pages.index(of: id)', 'pages.index(of: selected)',
              'book.pages', 'owner.reviewPeopleMedia.register', 'owner.reviewIndex',
              'owner.modulesGeneration == generation', 'let row = read(selected)', 'keyID == id',
              'viewer.profileID(entryId: entry, imageKey: key)', 'row.isContentExposable', 'self.reviewViewer === viewer']:
    assert token in route, token
assert 'firstIndex(of: key)' not in route and 'UserDefaults' not in route
assert 'BearyFacePhotoRef(entryId: $0.id.entryId, imageKey: $0.id.imageKey)' in read('ReviewTransit')
assert 'photoWallPhotosValue' not in route + detail
assert 'owner.reviewPhotoRevision == revision' in route
assert 'keepOccurrences: paper != nil' in detail and 'let id = occurrences.next(ref)' in detail
assert 'self.reviewBook?.revision == revision' in detail and 'guard revision == nil || mayOpen' in detail
assert 'reviewPeopleDetail?.withdrawReviewPrints()' in read('ProfileViewController')
assert 'scan.accepts(groupProjection.generation, groupProjection.revision)' in detail
assert 'reviewPeopleMedia.withdraw()' in read('ProfileViewController') and 'reviewPeopleMedia.withdraw()' in read('ProfileViewControllerPhotos')
assert people.count('BearyReviewPaper.center(tableView, in: view)') == 2
# Illustrate intersection of entry-specific refs with ordered profile occurrences.
rows = [('a','x',0),('a','x',1),('b','x',0),('a','y',0)]
for refs, expected in [({('a','x')}, [0,1]), ({('b','x')}, [2]), ({('a','x'),('b','x')}, [0,1,2]), (set(), [])]:
    ids = [r for r in rows if r[:2] in refs]
    assert ids == [rows[i] for i in expected] and len(ids) == len(set(ids))
print('People C presentation, occurrence intersection, escape and proof fences passed.')
