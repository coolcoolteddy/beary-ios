#!/usr/bin/env python3
"""Source integration assertions plus fabricated tag-path/transport examples.

The companion BearyTagPathTests execute the production Swift model under the
native suite. These Linux fixtures are an independent specification model,
not a substitute for running UIKit or the Swift XCTest target.
"""
from pathlib import Path
import itertools
import json
import unittest
import unicodedata

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "ios/App/App"
def read(name): return (APP / name).read_text()
MODEL = read("BearyTagPath.swift")

def parts(value):
    p = value.split("/")
    def valid(x):
        return x and all(not c.isspace() and c not in "#@/／\ufffc"
            and not unicodedata.category(c).startswith("C")
            and (c in "_-" or not unicodedata.category(c).startswith("P")) for c in x)
    return tuple(p) if len(value) <= 20 and len(p) == 2 and all(map(valid,p)) else None

def matches(raw, query, descendants=True):
    return raw.lower() == query.lower() or bool(descendants and parts(raw)
        and "/" not in query and "／" not in query and parts(raw)[0].lower() == query.lower())

class TagHierarchyContract(unittest.TestCase):
    def test_picker_quota_source_and_retirement(self):
        picker = read("BearyTagPickerViewController.swift")
        stats = read("BearyTagStats.swift")
        retire = picker.split("func retireLocalTagNames()", 1)[1].split("private func", 1)[0]
        for reset in ("creationQuota = nil", "localTagProof = nil", "quotaSourceReady = false", "verifiedLocalKeys.removeAll()"):
            self.assertIn(reset, retire)
        load = picker.split("func loadMyTags()", 1)[1].split("private func rebuildMyTags", 1)[0]
        self.assertLess(load.index("creationQuota = nil"), load.index("captureLocalMutation"))
        self.assertLess(load.index("guard let quota = localSnapshot?.quota else"), load.index("self.creationQuota = quota"))
        self.assertIn("acceptsLocalMutation(clear), proof.current()", load)
        self.assertIn("quotaSourceReady = false", load)
        self.assertIn("generation == self.localTagGeneration", load)
        self.assertLess(load.index("acceptsLocalMutation(clear), proof.current()"),
                        load.index("self.localTagProof = proof"))
        self.assertLess(load.index("self.creationQuota = quota"),
                        load.index("self.quotaSourceReady = true"))
        self.assertIn("self.loadFailed = true", load)
        self.assertIn("self.localTagProof = nil", load)
        self.assertIn("self.selectedKeys.contains(key)", load)
        self.assertIn("self.refreshTagList()", load)
        self.assertNotIn("fetchServerTags", picker)
        self.assertNotIn("fetchMyTags", picker)
        self.assertNotIn("serverTags", picker)
        retry = picker.split("func loadRetryTapped()", 1)[1].split("private func", 1)[0]
        self.assertIn("loadMyTags()", retry)
        self.assertIn("if let quotaKeys {", stats)
        self.assertIn("for entry in raw { membership.include", stats)
        check = picker.split("func permitsPending(", 1)[1].split("private func toggleTag", 1)[0]
        self.assertNotIn("localEntries(", check)
        self.assertIn("originCurrent && localTagProof?.current() == true", check)
        self.assertIn("serverKeys: []", check)
        self.assertIn("sourceReady: quotaSourceReady", check)
        self.assertIn("case nil, .incomplete:", check)
        self.assertIn("case .overLimit:", check)
        self.assertEqual(check.count("return false"), 2)
        self.assertIn("BearyPlusGate.freeTagLimit", check)
        self.assertIn("BearyPlusGate.presentPlusPage", check)

    def test_model_sources_registered_in_both_existing_targets(self):
        pbx = (ROOT / "ios/App/App.xcodeproj/project.pbxproj").read_text()
        self.assertEqual(pbx.count("BearyTagPath.swift in Sources"),4)
        self.assertIn("aggregate[parentKey, default: []].insert(entry.id)", MODEL)
        self.assertIn("direct[childKey, default: []].insert(entry.id)", MODEL)
        self.assertIn("range.upperBound != runEnd", MODEL)
        self.assertIn("components(name) == nil", MODEL)
        self.assertIn("Range(selection, in: body)", MODEL)

    def test_explicit_membership_union_and_legacy(self):
        tags = ["Books", "books/Prince", "Books/Notes", "Books//Legacy", "Books/ Two",
                "Books/Other/Deep", "Bookshelf/Prince", "Books／Prince", "BOOKS/PRINCE"]
        checked = 0
        for n in range(len(tags)+1):
            for collection in itertools.combinations(tags,n):
                expected = any(x.lower() in {"books","books/prince","books/notes"} for x in collection)
                self.assertEqual(any(matches(x,"Books") for x in collection),expected)
                self.assertEqual(any(matches(x,"Books",False) for x in collection),
                                 any(x.lower()=="books" for x in collection))
                self.assertEqual(any(matches(x,"Books/Prince") for x in collection),
                                 any(x.lower()=="books/prince" for x in collection))
                checked += 1
        self.assertEqual(checked,512)
        for tag in tags[3:8]:
            self.assertTrue(matches(tag,tag))
            self.assertFalse(matches(tag,"Books"))
        self.assertFalse(matches("Books/Prince","Book"))

    def test_json_and_compatible_markdown_fixture_roundtrip(self):
        tags = ["Books/Prince", "Books/Notes", "Travel", "#legacy", "Books//Old", "Books/ Old"]
        # JSON is the exact string array shared by Entry, draft, iCloud and LAN.
        self.assertEqual(json.loads(json.dumps({"tags":tags}))["tags"],tags)
        # Existing Markdown export/import uses trailing hash tokens separated by
        # whitespace. New well-formed paths do not contain that delimiter.
        valid = [x for x in tags if parts(x)]
        line = " ".join("#"+x for x in valid)
        self.assertEqual([x[1:] for x in line.split() if x.startswith("#")],valid)
        # Historical embedded spaces remain intentionally unsupported by the
        # existing plain Markdown tag-line grammar. Do not claim that JSON loss.
        self.assertNotEqual([x[1:] for x in "#Books/ Old".split() if x.startswith("#")],["Books/ Old"])
        self.assertIn('dict["tags"] = tags',read("BearySettingsViewControllerExport.swift"))
        self.assertIn('map { "#\\($0)" }',read("BearyMarkdownExport.swift"))
        self.assertIn("lastLine.components(separatedBy: .whitespaces)",read("BearyDiaryImport.swift"))
        self.assertIn('fields["tags"] = tags',read("BearyCloudKitMapping.swift"))
        self.assertIn('body["tags"] = tags',read("BearyLANPublishBody.swift"))
        self.assertIn('draft.tags = payload.tags',read("BearyDraftSync.swift"))

    def test_current_primary_not_recovery_and_exact_original_identity(self):
        stats=read("BearyTagStats.swift")
        for state in ("!Thread.isMainThread","strictPeopleProjectionEntries","strictPeopleTrashIds",
                      "strictPeopleBlockedIds","loadStrictLocalCompletionMarker","proof.current()"):
            self.assertIn(state,stats)
        self.assertLess(stats.index("BearyPeopleExposurePolicy.visibleEntries"),stats.index("entry.isMine = true"))
        self.assertNotIn("loadReadableEntries",stats)
        self.assertNotIn("loadAllEntries",stats)
        ctl=read("BearyTimelineSections.swift")
        self.assertLess(ctl.index("validTagFilterSnapshot(tag: tag) == nil"),ctl.index("if let cached = cachedSections"))
        self.assertIn("scheduleTagFilterRetry()",ctl)
        self.assertIn("tagFilterUnavailableKey = key",ctl)
        self.assertIn("acceptsLocalMutation(snapshot.clear)",ctl)
        self.assertIn("snapshot.owner == owner",ctl)
        self.assertIn("snapshot.source.current()",ctl)

    def test_presentation_and_structural_search_reuse_authority(self):
        picker=read("BearyTagPickerViewController.swift")
        for gate in ("originCurrent","retireLocalTagNames","localTagProof?.current()","localTagGeneration",
                     "strictProjection(accountId: owner.accountId","canCreateTag(key)","toggleChildren(item.tag)"):
            self.assertIn(gate,picker)
        self.assertIn("localTags = selectedTags.map",picker)
        drawer=read("BearyTimelineDrawerViewController.swift")
        self.assertIn("BearyTagPath.groups(tagEntries)",drawer)
        self.assertIn("proof.current()",drawer)
        self.assertIn("disclosure.widthAnchor.constraint(equalToConstant: 44)",drawer)
        self.assertIn("retireTagGroupSource",drawer)
        self.assertIn("self.tagGroupLoadGeneration == generation else { return false }",drawer)
        self.assertIn("tag == nil || admit?() == true",drawer)
        search=read("BearyMineSearchIndex.swift")
        block=search.split("private func searchMineLocked",1)[1]
        self.assertLess(block.index("if let tag = BearyTagPath.searchQuery(query)"),block.index("guard openIfNeeded("))
        self.assertIn("strictProjection(accountId: accountId, proof: proof)",block)
        self.assertIn("matches.dropFirst(offset).prefix(pageSize)",block)
        self.assertIn("mine_fts MATCH ?",block)
        detail=read("BearyTagEntriesViewController.swift")
        self.assertIn("if hierarchicalLocalRoute {",detail)
        self.assertIn("includeDescendants: false",detail)
        self.assertIn("hierarchySourceIsCurrent",detail)
        self.assertIn("self.hierarchicalLoadGeneration == boundGeneration",detail)
        self.assertIn("boundProof?.current() == true",detail)
        self.assertIn("BearyEntrySyncStore.sameDisplayedRow(exact, entry)",detail)
        self.assertIn("originalGroups.map { group in",detail)
        self.assertIn("guard let live = resolveHierarchy()",detail)
        self.assertIn("isOriginalSourceCurrent: exactHierarchy ? { resolveHierarchy() != nil }",detail)
        self.assertIn("isOriginalSourceCurrent?() != false",detail)
        self.assertIn("fetchEntries(scope: .tag(tag)",detail) # legacy exact route still exists
        editor=read("BearyComposerToolbar.swift")
        for gate in ("tagNamesOriginIsCurrent","retireKnownTagNames","knownTagProof?.current()",
                     "BearyTagPath.editingQuery","BearyTagPath.tokenRanges","textView.markedTextRange == nil"):
            self.assertIn(gate,editor)

if __name__ == "__main__":
    unittest.main()
