#!/usr/bin/env python3
from pathlib import Path
r = Path(__file__).resolve().parents[1] / 'ios/App/App'
search = (r / 'BearySearchViewControllerSearch.swift').read_text()
nav = (r / 'BearySearchViewControllerNavigation.swift').read_text()
life = (r / 'BearySearchViewControllerPageLife.swift').read_text()
main = (r / 'BearySearchViewController.swift').read_text()
box = (r / 'BearySearchViewControllerSearchBox.swift').read_text()
rows = (r / 'BearySearchViewControllerRows.swift').read_text()
shared = (r / 'BearySearchSnippet.swift').read_text()
assert 'setBoxBusy(true)' not in search
assert 'BearyIconMotion.startSpin(on: boxRingView' not in search
assert 'searchMine(query: trimmed, accountId: ticket.owner.accountId ?? SessionManager.localAccountId,' in search
assert 'authEpoch: ticket.owner.authEpoch, generation: generation, onCatchUp: catchUp)' in search
assert 'searchPresentationIntent.finish(ticket, owner: owner, sequence: self.searchSeq,' in search
assert 'indexGeneration: BearyMineSearchIndex.shared.currentSearchGeneration()' in search
assert 'searchPresentationIntent.begin(' in box
assert 'searchPresentationIntent.validateDebounce(' in box
assert 'self.discardOwnedSearchPresentation(sequence: ticket.sequence)' in box
assert 'searchPresentationIntent.leave()' in nav
assert 'searchPresentationIntent.resume(owner: owner, currentQuery: currentQuery' in nav
assert 'boxRingView.isHidden ||' not in nav
assert 'resumeInterruptedSearchIfNeeded()' in main and 'resumeInterruptedSearchIfNeeded()' in life
assert 'searchPresentationIntent.reset()' in rows
assert 'accountId: SessionManager.shared.currentUser?.id' in main
assert 'sessionGeneration: SessionManager.shared.currentSessionGeneration' in main
assert 'authEpoch: BearyAPI.shared.authEpoch' in main
assert 'if let pending { interrupted = pending }' in shared
assert 'guard pending == ticket, ticket.sequence == sequence' in shared
assert 'guard ticket.owner == owner else' in shared
assert 'return .discarded' in shared
assert 'self.discardOwnedSearchPresentation(sequence: ticket.sequence)' in search
assert 'searchSeq == sequence, searchPresentationIntent.pending == nil' in nav
assert 'stateEmptyDecorPageActive, viewIfLoaded?.window != nil, !view.isHidden' in nav
assert 'lastRenderedData = nil' in nav
assert 'ticket.owner == owner, ticket.query == currentQuery, !composing' in shared
assert 'self.edgeSwipeGeneration == generation' in nav
assert 'if BearyMotion.animated(true)' in nav and 'UIView.performWithoutAnimation' in nav
assert 'edgeSwipeGeneration += 1' in life
print('search presentation intent source contract passed')
