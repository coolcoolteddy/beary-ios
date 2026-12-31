#!/usr/bin/env python3
"""Offline source gates for U-TL01. Numerical residuals require hosted UIKit."""
from pathlib import Path
import unittest

APP = Path(__file__).resolve().parents[1] / "ios/App/App"


def read(name):
    return (APP / ("Beary" + name + ".swift")).read_text(encoding="utf-8")


TABLE = read("TimelineTableView")
CELL = read("TimelineCell")
VC = read("TimelineViewController")
EST = TABLE.split("func estimatedTimelineRowHeight(", 1)[1].split("func estimationTableWidth(", 1)[0]
CACHE = TABLE.split("struct BearyTimelineHeights {", 1)[1].split("extension BearyTimelineViewController", 1)[0]


class GeometryTests(unittest.TestCase):
    def test_shared_geometry_and_no_ghost_rows(self):
        for term in ("Geometry(entry)", "Geometry.inset", "Geometry.bottom", "Geometry.titleLines",
                     "Geometry.titleSpacing", "Geometry.textGap", "PaperMarks.inset", "Geometry.tagMinimum",
                     "geometry.title", "geometry.weatherText", "geometry.tags", "geometry.stripHeight("):
            self.assertIn(term, CELL)
            self.assertIn(term, EST)
        self.assertIn("Geometry.pinGap", CELL)
        self.assertIn("pinRow.isHidden = paperMarks != nil || !entry.isPinned", CELL)
        for term in ("Geometry.paperTop", "Geometry.paperBottom", "Geometry.trailing(margin:", "Geometry.margin("):
            self.assertIn(term, CELL)
            self.assertIn(term, EST)
        self.assertIn("sealed ? Geometry.paperTop + BearySpace.sm : PaperMarks.inset", EST)
        self.assertIn("sealed ? Geometry.paperTop + BearySpace.sm : PaperMarks.inset", CELL)
        self.assertEqual(EST.count("PaperMarks.inset"), 1)
        self.assertNotIn("Geometry.pinGap", EST)
        for term in ("BearyTimelineDateRow.Layout(", "BearyDiaryCardDashedAddButton.responseSide",
                     "DiaryLocation(entry: entry).hasCoordinates", "BearyLocationDisplay.display(entry:",
                     "BearyText.effectiveBodyFont(", "BearyDynamicType.bodyLineSpacing("):
            self.assertIn(term, EST)
        for term in ("entry.isMine", "hasWeather", "height += 17", "entry.quote.content", "quote.content",
                     "loadEntries(", "currentProjection()", "bearyRender", "URLSession", "layoutIfNeeded("):
            self.assertNotIn(term, EST)
        self.assertIn("position: datePosition(section:", TABLE)

    def test_media_uses_player_rules(self):
        video, voice = read("VideoDiary"), read("VoiceDiary")
        for term in ("BearyVideoPlayerView.candidateKey(entry)", "BearyVideoPlayerView.posterAspect(",
                     "BearyVoicePlayerView.hasCandidate(entry)", "BearyVoicePlayerView.minimumHeight"):
            self.assertIn(term, EST)
        self.assertIn("setAspectRatio(Self.posterAspect(posterSize))", video)
        self.assertIn("guard let videoKey = BearyVideoPlayerView.candidateKey(entry)", video)
        self.assertIn("guard BearyVoicePlayerView.hasCandidate(entry)", voice)
        self.assertIn("greaterThanOrEqualToConstant: Self.minimumHeight", voice)

    def test_sealed_row_only_uses_safe_slot(self):
        prefix, _ = EST.split("let geometry = Geometry(entry)", 1)
        self.assertIn("BearyDiaryLock.isLockedUnrevealed", prefix)
        self.assertIn("entry.hasSealedMediaSlot", prefix)
        self.assertIn("return ceil(insets + date.height + BearySpace.sm + slot)", prefix)
        for value in ("content", "title", "tags", "weather", "images", "voiceKey", "videoKey", "quote"):
            self.assertNotIn("entry." + value, prefix)

    def test_cache_is_bounded_and_content_free(self):
        for term in ("[IndexPath: Row]", "order.count < Self.capacity", "values.removeValue",
                     "scope?.width == width", "token == revision", "height.isFinite", "revision &+= 1"):
            self.assertIn(term, CACHE)
        for term in ("Entry", "NSAttributedString", "UIView", "entryId", "hashValue", "DatePosition"):
            self.assertNotIn(term, CACHE)
        source = VC.split("var cachedSections:", 1)[1].split("if cachedSections == nil", 1)[0]
        self.assertIn("timelineHeights.invalidate()", source)

    def test_scope_and_stale_fit(self):
        scope = TABLE.split("func heightRevision(", 1)[1].split("// O-2", 1)[0]
        for term in ("!entry.isFaceLocked", "!entry.isArchived", "entry.quote == nil", "entry.quoteId",
                     "candidateKey(entry) == nil", "!BearyVoicePlayerView.hasCandidate(entry)",
                     "batchSelect?.isActive", "isAnyActive", "footerCorpusOwner(",
                     "BearyPeoplePublicationFence.shared.current()", "rowOwnerGeneration", "purgeGeneration",
                     "currentClearEpoch", "captureLocalMutation()", "hasUnresolved", "table.bounds.width",
                     "preferredContentSizeCategory", "legibilityWeight", "BearyTheme.mode", "BearyImageLayout.current",
                     "Locale.current.identifier", "BearyAppLanguage.mode", "[weak self, weak table]",
                     "token == self.timelineHeights.revision", "table: table) == token"):
            self.assertIn(term, scope)
        for term in ("revealClearedNotification", "didBeginNotification", "authEpochDidChange",
                     "didReceiveMemoryWarningNotification", "self?.invalidateTimelineHeights()"):
            self.assertIn(term, VC)
        # A pile can reuse a cell before the regular row. Never cache pile geometry as the regular row.
        pile, regular = TABLE.split("let configured = sections[indexPath.section].entries[entryRow]", 1)
        self.assertNotIn("cell.onMeasuredHeight = recorder", pile)
        self.assertIn("cell.configure(entry: entry,", pile)
        self.assertLess(regular.index("let recorder = heightRecorder("), regular.index("cell.configure(entry: configured,"))
        self.assertLess(regular.index("cell.configure(entry: configured,"), regular.index("cell.onMeasuredHeight = recorder"))
        self.assertIn("horizontal == .required, vertical == .fittingSizeLevel", CELL)
        self.assertEqual(CELL.count("super.systemLayoutSizeFitting("), 1)
        self.assertIn("willSet { onMeasuredHeight?.row.finish() }", CELL)
        self.assertIn("onMeasuredHeight?.record(targetSize.width, size.height)", CELL)


    def test_song_generation_precedes_every_authority_write_without_loading_on_estimate(self):
        store = read("DraftModels").split("enum BearyPublishedSongStore {", 1)[1].split(
            "struct BearySongPlaybackState", 1)[0]
        reader = store.split("static func presentationRevision()", 1)[1].split("private static func state", 1)[0]
        self.assertIn("guard lock.try() else { return nil }", reader)
        self.assertIn("defer { lock.unlock() }", reader)
        self.assertNotIn("state(", reader)
        self.assertEqual(store.count("forKey: authorityKey)"), 2)
        write = store.split("private static func persist(", 1)[1].split("static func read(", 1)[0]
        self.assertLess(write.index("presentationGeneration &+= 1"), write.index("defaults.set(data, forKey: authorityKey)"))
        for name in ("commit", "setPublished", "clearDiarySongs"):
            fn = store.split("static func " + name + "(", 1)[1].split("\n    }", 1)[0]
            self.assertLess(fn.index("lock.lock()"), fn.index("persist("))
            self.assertIn("defer { lock.unlock() }", fn)
        self.assertIn("let songRevision: UInt64", CACHE)
        self.assertIn("guard let songRevision = BearyPublishedSongStore.presentationRevision() else { return nil }", TABLE)
        self.assertIn("songRevision: songRevision", TABLE)
        self.assertNotIn("BearySongStore.song(", TABLE)
        self.assertNotIn("BearyPublishedSongStore.read(", TABLE)
        self.assertNotIn("cardCommentProjection(", TABLE)
        self.assertNotIn("presentationRevision", EST)
        self.assertIn("if timelineHeights.contains(indexPath), let token = heightRevision(", TABLE)

    def test_only_rendered_stable_footer_can_record(self):
        attach = CELL.split("var onMeasuredHeight: HeightRecorder?", 1)[1].split("private var datePosition", 1)[0]
        for term in ("isLockFoamActive", "commentCountStack.superview === footStack",
                     "footStack.arrangedSubviews.contains(where: { $0 is BearySongPlaybackButton })",
                     "recorder.row.revoke()", "onMeasuredHeight = nil"):
            self.assertIn(term, attach)
        self.assertEqual(CELL.count("BearySongStore.song("), 1)
        self.assertLess(CELL.index("footStack.addArrangedSubview(songButton)"), CELL.index("songButton.setImage("))
        self.assertLess(TABLE.index("cell.configure(entry:"), TABLE.index("cell.onMeasuredHeight = recorder"))
        self.assertIn("onMeasuredHeight?.row.revoke()", attach)
        comments = CELL.split("func applyCommentCount(", 1)[1].split("func bindFooterSourceIfUnproved", 1)[0]
        retire = comments.index("revokeMeasuredHeight()")
        for mutation in ("commentCountLabel.text =", "footStack.addArrangedSubview", "footStack.removeArrangedSubview"):
            self.assertLess(retire, comments.index(mutation))
        for method in ("func configure(entry:", "func updateDatePosition(", "func refreshBookmarkProjection("):
            self.assertIn("revokeMeasuredHeight()", CELL.split(method, 1)[1].split("\n    }", 1)[0])
        reuse = CELL.split("override func prepareForReuse()", 1)[1].split("\n    }", 1)[0]
        self.assertLess(reuse.index("onMeasuredHeight = nil"), reuse.index("applyCommentCount(0)"))

    def test_revoke_is_local_and_late_writers_cannot_replay(self):
        self.assertIn("active = false\n            request = nil\n            if !confirmed { fit = nil }", CACHE)
        self.assertIn("func revoke() {\n            confirmed = false\n            finish()", CACHE)
        self.assertIn("if active { fit = value }", CACHE)
        self.assertIn("values[path]?.height != nil", CACHE)
        self.assertIn("return values[path]?.height", CACHE)
        self.assertIn("values[path] === row", CACHE)
        self.assertIn("let row = Row() else { return nil }", CACHE)
        self.assertIn("values[path] = row", CACHE)
        self.assertIn("timelineHeights.begin(at: path, revision: token)", TABLE)
        self.assertIn("revision: token, row: measurement", TABLE)
        self.assertNotIn("invalidateTimelineHeights", CELL)
        self.assertNotIn("reloadData(", CELL.split("func applyCommentCount(", 1)[1].split("func bindFooter", 1)[0])

    def test_width_dependent_rows_fall_back_even_after_zero_confirmation(self):
        gate = CELL.split("guard let recorder = onMeasuredHeight", 1)[1].split("private func revokeMeasuredHeight", 1)[0]
        self.assertLess(gate.index("imageCarousel.isActive || !inlineGridView.isHidden ||"),
                        gate.index("recorder.row.revoke()"))
        self.assertIn("inlineGridView.isHidden = !useGrid", CELL)
        self.assertIn("let fitSingle = !locked && geometry.single", CELL)
        self.assertIn("layout != .row && imageKeys.count == 1", CELL)
        self.assertIn("imageCarousel.activate(", CELL.split("if useCarousel || fitSingle {", 1)[1].split("} else {", 1)[0])
        self.assertIn("let fullWidth = geometry.carousel || geometry.bleedSingle", EST)
        self.assertIn("tableWidth - leadingLeaf - trailingLeaf", EST)
        self.assertIn("BearyImageStrip.fullWidthHeight(", EST)
        self.assertIn("BearyInlineImageGridView.height(forWidth: width", EST)
        self.assertIn("geometry.stripHeight(pageWidth: page)", EST)

    def test_paper_pair(self):
        for fragment in ("timelinePaper && !locked && geometry.paperPair", "pair ? Geometry.pairHeight", "0.56 : 0.44", "!fitSingle && !pair"):
            self.assertIn(fragment, CELL)
        self.assertIn("paper && geometry.paperPair ? Geometry.pairHeight", EST)
        self.assertIn("let fullWidth = useCarousel || bleedSingle", CELL)
        self.assertIn("updateThumbsBleedConstraints(carousel: fullWidth)", CELL)
        for width in (320, 360, 361, 393, 600):
            for margin in (0, 55 if width <= 360 else 71):
                column = width - 16 - (24 if margin > 55 else 16) - margin
                self.assertGreater(column, 0)
                self.assertAlmostEqual(sum((column - 8) * f for f in (.56, .44)) + 8, column)

    def test_media_height_writes_retire_only_the_current_binding_first(self):
        callback = CELL.split("imageCarousel.activate(", 1)[1].split("} else {", 1)[0]
        for field in ("thumbWidthConstraints", "thumbsHeightConstraint", "thumbsStackHeightConstraint", "thumbHeightConstraints"):
            self.assertLess(callback.index("self.revokeMeasuredHeight()"), callback.index("self." + field))
        self.assertIn("view.onHeightWillChange = { [weak self] in self?.revokeMeasuredHeight() }", CELL)
        grid = read("InlineImageGridView")
        self.assertIn("setGridHeight(0)", grid)
        self.assertIn("setGridHeight(target)", grid)
        self.assertEqual(grid.count("heightConstraint.constant ="), 1)
        self.assertLess(grid.index("heightConstraint.constant != target"), grid.index("onHeightWillChange?()"))
        self.assertLess(grid.index("onHeightWillChange?()"), grid.index("heightConstraint.constant = target"))
        reuse = CELL.split("override func prepareForReuse()", 1)[1].split("\n    }", 1)[0]
        self.assertLess(reuse.index("onMeasuredHeight = nil"), reuse.index("inlineGridView.configure(imageKeys: [])"))
        self.assertIn("clearPhotoStrip()", reuse)
        self.assertIn("self.applyPageWidth = nil", read("ImageStrip").split("func deactivate(scrollView:", 1)[1])

    def test_placeholder_is_not_an_authorized_zero(self):
        store = read("BookmarkStore")
        project = store.split("static func cardCommentProjection(", 1)[1].split("/// Local bookmark action", 1)[0]
        self.assertIn("assetSource: nil, verifiedZeros: []", project)
        self.assertIn("let targetIDs = candidates.subtracting(blockedIDs)", project)
        self.assertLess(project.index("!assetSource.counts.isEmpty"), project.index("for day in days"))
        self.assertEqual(project.count("Data(contentsOf:"), 1)
        for gate in ("assetSource.isCurrent()", "authorized.contains(id)", "fileDayByID[id] == day",
                     "if let count = counts[id]", "else if let source = CardRowSource(entry)"):
            self.assertLess(project.index(gate), project.index("verifiedZeros.insert(source)"))
        batch = VC.split("private func enqueueCardFooterProjection()", 1)[1].split("func pageDidEnter()", 1)[0]
        self.assertLess(batch.index("diaryCell.footerRenderedOwner == owner"), batch.index(".awaitFooter(generation)"))
        self.assertLess(batch.index(".awaitFooter(generation)"), batch.index("DispatchQueue.global"))
        for gate in ("self.footerCorpusOwner(for: entry) == owner", "projection.sourcesCurrent()",
                     "generation == self.footerProjectionGeneration", "projection.privacy.isCurrent()"):
            self.assertLess(batch.rindex(gate), batch.index("cell.refreshCardCommentProjection("))
        self.assertEqual(CELL.count(".confirmZero("), 1)
        apply = CELL.split("func refreshCardCommentProjection(", 1)[1].split(".confirmZero(", 1)[0]
        for gate in ("footerRenderedOwner == projection.owner", "projection.verifiedZeros.contains(source)",
                     "currentDays.contains(day)", "projection.assetSource?.accountId", "isLockFoamActive",
                     "commentCountStack.superview !== footStack"):
            self.assertIn(gate, apply)
        self.assertIn("guard active, request == generation", CACHE)
        self.assertIn("confirmed = false\n            request = generation", CACHE)
        self.assertIn("guard confirmed, let fit", CACHE)
        self.assertNotIn("confirmed = true", CACHE.split("func confirmZero", 1)[0])

    def test_offscreen_comment_writes_precede_broadcast(self):
        assets = read("ProfileAssetsSync").split("static let changedName", 1)[1]
        read_revision = assets.split("static func cardRevision()", 1)[1].split("\n    }", 1)[0]
        for term in ("mutationLock.try()", "defaultsEvidenceRevision", "evidence.isIdle", "cardWriteGeneration"):
            self.assertIn(term, read_revision)
        for term in ("UserDefaults", "data(", "Data(contentsOf:", "dictionaryRepresentation", "archiveRevision("):
            self.assertNotIn(term, read_revision + CACHE)
        self.assertEqual(assets.count("defaults.set(data, forKey: storeKey)"), 1)
        self.assertLess(assets.index("cardWriteGeneration &+= 1"), assets.index("defaults.set(data, forKey: storeKey)"))
        self.assertEqual(CACHE.count("BearyProfileAssetsStore.cardRevision() == assets"), 2)
        self.assertIn("name != BearyProfileAssetsStore.changedName", VC)
        self.assertNotIn("cardRevision()", EST)

if __name__ == "__main__":
    unittest.main()
