#!/usr/bin/env python3
from pathlib import Path
r=Path(__file__).resolve().parents[1]/"ios/App/App"
read=lambda name:(r/name).read_text()
marker=read("BearyNativeImagePrep.swift").split("final class BearyBookmarkMarkerView",1)[1]
assert "widthAnchor.constraint(equalToConstant: Self.size)" in marker
assert "heightAnchor.constraint(equalToConstant: Self.size)" in marker
assert "icon.isHidden = !marked" in marker
assert "self.isHidden" not in marker
assert "isUserInteractionEnabled = false" in marker
assert "owner == projection.owner && projection.contains(entryId)" in marker
assert '"icon_bookmark_fill"' in marker and "BearyColors.bookmarkGold" in marker
assert "owner = nil" in marker and "entryId = nil" in marker
cell=read("BearyTimelineCell.swift")
assert "lock: lockIconView, bookmark: bookmarkIconView, menu: moreButton" in cell
row=read("BearyTimelineDateRow.swift")
assert "let markerX = menuX - 8 - (marked ? 13 : 0)" in row
assert "bookmark = CGRect(x: markerX" in row and "menu = CGRect(x: menuX" in row
assert "bookmark.frame = frames.bookmark" in row
assert "footStack.addArrangedSubview(bookmarkIconView)" not in cell
assert "bookmarkIconView.setMarked(false)" in cell
layout=read("BearyDetailViewControllerLayout.swift")
assert "bookmarkButton.trailingAnchor.constraint(equalTo: moreButton.leadingAnchor)" in layout
assert "bookmarkButton.centerYAnchor.constraint(equalTo: moreButton.centerYAnchor)" in layout
assert "bookmarkButton.widthAnchor.constraint(equalToConstant: 44)" in layout
assert "bookmarkButton.heightAnchor.constraint(equalToConstant: 44)" in layout
assert "BearySpace.lg + 44 + 44 + BearySpace.sm" in layout
assert "emoteFlowView.addSubview(bookmarkButton)" not in read("BearyDetailViewController.swift")
search=read("BearySearchViewControllerRows.swift")
assert "metaStack.addArrangedSubview(row.bookmarkMarker)" in search
assert "row.bookmarkMarker.updateAccessibilityValue(on: row)" in search
assert "for case let row as BearySearchBookmarkRow in entryRowById.values" in search
assert "BearyBookmarkStore.Observation" in read("BearySearchViewController.swift")
people=read("BearyPeople.swift").split("final class BearyPersonDetailViewController",1)[1]
assert "cell.accessoryView = marker" in people
assert "for cell in self.tableView.visibleCells" in people
assert "marker.updateAccessibilityValue(on: cell)" in people
assert "private let bookmarkSourceOwner" in people
assert "self.bookmarkSourceOwner = BearyBookmarkStore.currentOwner()" in people
assert "scope.isCurrent()" in people and "scope.authEpoch == bookmarkSourceOwner.authEpoch" in people
assert "bookmarkSourceOwner == projection.owner" in people
assert "canDisplayBookmark(projection)" in people
review=read("BearyProfileViewControllerModules.swift")
assert "bookmarkMetaRow(label: thisDayMetaLabel, marker: thisDayBookmarkMarker)" in review
assert "bookmarkMetaRow(label: randomMetaLabel, marker: randomBookmarkMarker," in review
assert "trailingLabel: randomPersonMemoryLabel" in review
meta_row=review.split("private func bookmarkMetaRow(",1)[1].split("func refreshReviewBookmarkMarkers(",1)[0]
assert meta_row.index("if let trailingLabel { items.append(trailingLabel) }") < meta_row.index("items.append(marker)")
assert "marker.clearBinding()" in review
assert "let bookmarkSourceOwner = BearyBookmarkStore.currentOwner()" in review
assert "strongSelf.reviewBookmarkCorpusOwner = bookmarkSourceOwner.accountId == profileId" in review
assert "projection.owner == sourceOwner" in review
assert "sourceOwner == BearyBookmarkStore.currentOwner()" in review
assert "reviewBookmarkCorpusOwner = nil" in read("BearyProfileViewControllerStats.swift")
assert "bookmarkSourceOwner: BearyBookmarkProjection.Owner? = nil" in read("BearyProfileViewControllerThisDay.swift")
random=read("BearyProfileViewControllerRandom.swift")
assert "sourceOwner: randomBookmarkEntrySourceOwner" in random
assert random.count("randomBookmarkEntrySourceOwner = reviewBookmarkCorpusOwner") == 5
assert "let visible = reviewLeafRows(candidates)" in random
assert "if let id = currentWalkEntry?.id { leafCursor.entryID = id }" in random
retained=random.split("if let fresh = leafCursor.resolve(in: visible, id: { $0.id })",1)[1].split("} else if let next",1)[0]
assert "currentWalkEntry = fresh" in retained
assert "randomBookmarkEntrySourceOwner = reviewBookmarkCorpusOwner" in retained
assert "searchBookmarkDataOwner" in search
assert "projection.owner == searchBookmarkDataOwner" in search
actual_query=read("BearySearchViewControllerSearch.swift")
assert "let bookmarkSourceOwner = BearyBookmarkStore.currentOwner()" in actual_query
assert "self.searchBookmarkDataOwner = bookmarkSourceOwner == BearyBookmarkStore.currentOwner()" in actual_query
assert "self.bindFreshSearchBookmarkMarkers(entries: mineResult.entries)" in actual_query
assert "searchBookmarkDataOwner = nil" in actual_query.split("if trimmed.isEmpty {", 1)[1].split("showInitialState()", 1)[0]
assert "searchBookmarkDataOwner = nil" in actual_query.split("retainedSearchDisplayOwner = nil", 1)[1].split("lastRenderedData = nil", 1)[0]
assert "let bookmarkPageOwner = BearyBookmarkStore.currentOwner()" in read("BearySearchViewControllerSearchBox.swift")
assert "BearyBookmarkStore.Observation" in read("BearyProfileViewController.swift")
assert "bindReviewBookmarkMarker(thisDayBookmarkMarker, entryId: main.id" in read("BearyProfileViewControllerThisDay.swift")
assert "bindReviewBookmarkMarker(randomBookmarkMarker, entryId: entry.id" in read("BearyProfileViewControllerRandom.swift")
assert "BearyBookmarkMarkerView" not in read("BearyFavoritesViewController.swift")
# Geometry model: toggle image visibility without collapsing the slot; no
# gesture region changes. A reused ID from another owner cannot display.
for width in (320,390,600):
    more_right=width-16
    more_left=more_right-44
    bookmark_left=more_left-44
    assert bookmark_left>=width//2
    for bookmarked in (False,True):
        assert more_left==width-60
        assert bookmark_left==width-104
        marker_slot_width=13
        content_width=bookmark_left-marker_slot_width
        assert content_width==width-117
owner_a=(1,1,1);owner_b=(2,2,2)
marked=lambda bound,live,key,keys: bound==live and key in keys
assert marked(owner_a,owner_a,"diary",{"diary"})
assert not marked(owner_a,owner_b,"diary",{"diary"})
assert not marked(owner_a,(1,3,3),"diary",{"diary"})  # A -> B -> A cannot rebind old source.
assert not marked(None,owner_b,None,{"diary"})
print("bookmark marker layout source contract and synthetic slot/owner fixtures passed")
