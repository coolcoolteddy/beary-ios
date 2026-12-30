import XCTest

/// Heatmap year/month switch: the card-level 0s press gesture competed with the scope control.
final class BearyHeatmapScopeTouchTests: XCTestCase {
    func testHeatmapCardDropsPressFeedbackAndKeepsScopeAndCanvasTap() throws {
        let modules = try source("App/BearyProfileViewControllerModules.swift")
        let build = try section(modules, from: "func buildPersonalModuleCards()", to: "func playModulesEntranceIfNeeded()")
        XCTAssertFalse(build.contains("heatmapView.bearyAddCardPressFeedback()"))
        XCTAssertTrue(build.contains("card.bearyAddCardPressFeedback()"))
        XCTAssertTrue(build.contains("mapEntryRow.bearyAddCardPressFeedback()"))

        let heatmap = try source("App/BearyHeatmapView.swift")
        XCTAssertTrue(heatmap.contains("scopeControl.addTarget(self, action: #selector(scopeChanged), for: .valueChanged)"))
        XCTAssertTrue(heatmap.contains("let tap = UITapGestureRecognizer(target: self, action: #selector(canvasTapped(_:)))"))
        XCTAssertTrue(heatmap.contains("canvas.addGestureRecognizer(tap)"))
        XCTAssertTrue(heatmap.contains("scope = scopeControl.selectedSegmentIndex == 0 ? .month : .year"))
        let canvasTap = try section(heatmap, from: "@objc private func canvasTapped", to: "private func writingDayKey")
        XCTAssertTrue(canvasTap.contains("presentFullscreen()"))
        XCTAssertFalse(heatmap.contains("bearyAddCardPressFeedback()"))
    }

    func testRefreshRetainsActiveHeatmapHierarchyAndPrunesOnlyObsoleteViews() throws {
        let layout = try source("App/BearyProfileViewControllerLayout.swift")
        let body = String(layout[try XCTUnwrap(layout.range(of: "func layoutModuleLayer(")).lowerBound...])
        XCTAssertFalse(body.contains("moduleContentView.subviews.forEach { $0.removeFromSuperview() }"))
        let retain = try section(body, from: "func retain(_ child: UIView)", to: "func removeObsoleteViews()")
        let compact = retain.filter { !$0.isWhitespace }
        XCTAssertTrue(compact.contains("if!withdrawalOnly,child.superview!==moduleContentView{moduleContentView.addSubview(child)}"))
        XCTAssertTrue(body.contains("retain(modulesContainer)"))
        XCTAssertTrue(body.contains("!retainedViews.contains(where: { $0 === child })"))
        XCTAssertEqual(body.components(separatedBy: "removeObsoleteViews()").count - 1, 3)
    }

    func testRepeatedEmptyRefreshReplacesConstraintsBeforeNewWidthAndTop() throws {
        let layout = try source("App/BearyProfileViewControllerLayout.swift")
        let body = String(layout[try XCTUnwrap(layout.range(of: "func layoutModuleLayer(")).lowerBound...])
        let deactivate = try XCTUnwrap(body.range(of: "NSLayoutConstraint.deactivate(modulesEmptyLayoutConstraints)"))
        let clear = try XCTUnwrap(body.range(of: "modulesEmptyLayoutConstraints.removeAll()"))
        let replace = try XCTUnwrap(body.range(of: "modulesEmptyLayoutConstraints = ["))
        let activate = try XCTUnwrap(body.range(of: "NSLayoutConstraint.activate(modulesEmptyLayoutConstraints)"))
        XCTAssertLessThan(deactivate.lowerBound, clear.lowerBound)
        XCTAssertLessThan(clear.lowerBound, replace.lowerBound)
        XCTAssertLessThan(replace.lowerBound, activate.lowerBound)
        let empty = String(body[replace.lowerBound..<activate.lowerBound])
        XCTAssertTrue(empty.contains("modulesEmptyStateView.centerXAnchor"))
        XCTAssertTrue(empty.contains("modulesEmptyStateView.widthAnchor.constraint(equalToConstant: columnWidth)"))
        XCTAssertTrue(empty.contains("modulesEmptyStateView.topAnchor.constraint("))
        XCTAssertTrue(empty.contains("totalHeight + max(emptyHeight / 3 - emptyFittingHeight / 2, 0)"))
    }

    func testYearScopeRetainsExistingTwelveMonthWindowAndEmptyState() throws {
        let counts = ["2025-12-01": 1, "2026-03-02": 2, "2026-12-03": 3]
        let model = BearyHeatmapGridModel.prepare(dayCounts: counts, dayEmoteKeys: [:],
            todayYear: 2026, todayMonth: 12, todayDay: 26)
        XCTAssertEqual(model.monthGrid.count, 1)
        XCTAssertEqual(model.yearGrid.count, 12)
        XCTAssertEqual(model.yearRangeTotal, 5)
        XCTAssertEqual(model.monthRangeTotal, 3)
        let empty = BearyHeatmapGridModel.prepare(dayCounts: [:], dayEmoteKeys: [:],
            todayYear: 2026, todayMonth: 12, todayDay: 26)
        XCTAssertTrue(empty.allMonths.isEmpty)
        XCTAssertTrue(empty.monthGrid.isEmpty)
        XCTAssertTrue(empty.yearGrid.isEmpty)
    }

    func testScopeChangeDefersContainerRefreshAndSyncsSegment() throws {
        let heatmap = try source("App/BearyHeatmapView.swift")
        // Container relayout must not run synchronously inside valueChanged
        // while the segmented control is finishing tracking.
        XCTAssertTrue(heatmap.contains("notifyScopeChangeDeferred()"))
        XCTAssertTrue(heatmap.contains("DispatchQueue.main.async { [weak self] in"))
        XCTAssertFalse(heatmap.contains("onScopeChange?(scope)"))
        // Rendered scope and selected segment stay idempotently aligned.
        XCTAssertTrue(heatmap.contains("let segmentIndex = scope == .month ? 0 : 1"))
        XCTAssertTrue(heatmap.contains("scopeControl.selectedSegmentIndex = segmentIndex"))
    }

    func testMoodTraceUsesLongPressAndLocksScroll() throws {
        let heatmap = try source("App/BearyHeatmapView.swift")
        // Long-press-then-drag is the user gesture; a plain pan simultaneous
        // with the page scroll never reliably began on device.
        XCTAssertTrue(heatmap.contains("UILongPressGestureRecognizer(target: self, action: #selector(traceMood(_:)))"))
        XCTAssertTrue(heatmap.contains("moodLongPress.minimumPressDuration = 0.35"))
        XCTAssertFalse(heatmap.contains("moodPan"))
        // Long press may coexist ONLY with the exact ancestor pan; the
        // scroller still wins an ordinary drag. Short taps wait for the hold
        // to fail, and only an originally-enabled pan is restored.
        XCTAssertTrue(heatmap.contains("shouldRecognizeSimultaneouslyWith"))
        XCTAssertTrue(heatmap.contains("gestureRecognizer === moodLongPress && otherGestureRecognizer === pan"))
        XCTAssertTrue(heatmap.contains("pan.state == .began || pan.state == .changed"))
        XCTAssertTrue(heatmap.contains("scroll.isDragging || scroll.isDecelerating"))
        XCTAssertTrue(heatmap.contains("fullscreenMoodReadIsCurrent = { [weak self] in self?.canRead == true }"))
        XCTAssertTrue(heatmap.contains("tap.require(toFail: moodLongPress)"))
        XCTAssertTrue(heatmap.contains("cardTap.require(toFail: moodLongPress)"))
        XCTAssertTrue(heatmap.contains("scroll.isScrollEnabled"))
        XCTAssertTrue(heatmap.contains("scroll.panGestureRecognizer.isEnabled else { return }"))
        XCTAssertTrue(heatmap.contains("moodLockedPan = pan"))
        XCTAssertTrue(heatmap.contains("pan.isEnabled = false"))
        XCTAssertTrue(heatmap.contains("pan?.isEnabled = true"))
        XCTAssertFalse(heatmap.contains("isScrollEnabled = true"))
        XCTAssertFalse(heatmap.contains("scroll.panGestureRecognizer.state == .possible"))
    }

    func testRefreshPreservesTraceOnlyUnderOriginalCurrentTicketAndEqualModel() throws {
        let heatmap = try source("App/BearyHeatmapView.swift")
        let bind = try section(heatmap, from: "func bindReviewRead", to: "private var pendingRead")
        XCTAssertTrue(bind.contains("reviewReadOrigin === source, source.isCurrent"))
        XCTAssertTrue(bind.contains("reviewRead?.isCurrent == true"))
        XCTAssertTrue(bind.contains("clearMoodTrail()"))
        XCTAssertTrue(bind.contains("reviewRead = source?.ticketOnly"))

        let apply = try section(heatmap, from: "private func applyPreparedModel", to: "private static func displayMonths")
        let admit = try XCTUnwrap(apply.range(of: "admission.mayShow(")).lowerBound
        let preserve = try XCTUnwrap(apply.range(of: "if modelRead === pendingRead,")).lowerBound
        let invalidate = try XCTUnwrap(apply.range(of: "invalidateBitmapCache()")).lowerBound
        XCTAssertLessThan(admit, preserve)
        XCTAssertLessThan(preserve, invalidate)
        XCTAssertTrue(apply.contains("preserveActiveMoodTrace(model, timeZone: timeZone) {"))
        XCTAssertTrue(String(apply[preserve..<invalidate]).contains("return"))
        let same = try section(heatmap, from: "private func preserveActiveMoodTrace", to: "private func lockMoodScroll")
        for condition in ["moodGeometry != nil", "moodCanvasSize == canvas.bounds.size",
                          "configuredTimeZone == timeZone", "monthFormatter.locale == Self.appLocale()",
                          "preparedModel == model", "!canvas.isHidden"] {
            XCTAssertTrue(same.contains(condition), condition)
        }
        let trace = try section(heatmap, from: "@objc private func traceMood", to: "private func visitMood")
        XCTAssertTrue(trace.contains("guard hasCurrentMoodRead() else { clearMoodTrail(); return }"))
        XCTAssertTrue(trace.contains("guard traceMoodMayBegin()"))
        XCTAssertTrue(trace.contains("unlockMoodScroll()"))
        let clear = try section(heatmap, from: "private func clearMoodTrail", to: "private var presentingFullscreen")
        XCTAssertTrue(clear.contains("unlockMoodScroll()"))
        XCTAssertTrue(clear.contains("moodGeometry = nil"))
        XCTAssertTrue(clear.contains("moodTrail.forEach { $0.view.removeFromSuperview() }"))
    }

    func testFullscreenOpeningUsesTransientAndDurableAuthority() throws {
        let heat = try source("App/BearyHeatmapView.swift")
        let mutate = try section(heat, from: "func invalidateMoodTraceForCorpusMutation", to: "private var pendingRead")
        XCTAssertTrue(mutate.contains("retireMoodPresentation()"))
        let retire = try section(heat, from: "private func retireMoodPresentation", to: "@objc private func cardTapped")
        XCTAssertTrue(retire.contains("moodPresentationRevision &+= 1"))
        XCTAssertTrue(retire.contains("activeFullscreen?.retireFromSource()"))
        XCTAssertTrue(heat.contains("private weak var activeFullscreen"))
        let full = try section(heat, from: "final class BearyHeatmapFullscreenViewController", to: "override func viewDidLoad")
        XCTAssertTrue(full.contains("source.isCurrentMoodPresentation(openingRevision)"))
        XCTAssertTrue(full.contains("return read?.current ?? (source.modelRead == nil)"))
        XCTAssertTrue(full.contains("table.accessibilityElementsHidden = true"))
        XCTAssertTrue(full.contains("copy?.clearMoodTrailForPresentationRetirement()"))
        XCTAssertTrue(full.contains("copy?.removeFromSuperview()"))
        XCTAssertTrue(heat.contains("source.isCurrentMoodPresentation(revision)"))
        XCTAssertTrue(heat.contains("source?.releaseFullscreen(self)"))
    }

    private func source(_ relative: String) throws -> String {
        let url = URL(fileURLWithPath: #file)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(relative)
        return try String(contentsOf: url, encoding: .utf8)
    }

    private func section(_ source: String, from: String, to: String) throws -> String {
        guard let start = source.range(of: from),
              let end = source.range(of: to, range: start.upperBound..<source.endIndex) else {
            throw NSError(domain: "BearyHeatmapScopeTouchTests", code: 1)
        }
        return String(source[start.lowerBound..<end.lowerBound])
    }
}
