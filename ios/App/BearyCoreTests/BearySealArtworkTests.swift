import UIKit
import XCTest

final class BearySealArtworkTests: XCTestCase {
    @MainActor func testFixedGeometryAndRemovalOnRelock() {
        for media in [false, true] {
            let slot = BearySealSlot()
            slot.seal(hasMedia: media)
            func size() -> CGSize {
                slot.systemLayoutSizeFitting(CGSize(width: 360, height: 0),
                    withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
            }
            let locked = size()
            XCTAssertEqual(locked.height, media ? 354 : 68, accuracy: 0.5)
            XCTAssertTrue(slot.accessibilityElementsHidden)
            XCTAssertEqual(slot.subviews.count, 1)
            let fictional = UILabel()
            fictional.text = String(repeating: "fixture", count: 100)
            slot.reveal(in: UIView(), frame: slot.bounds, fading: [fictional], reduced: false) {}
            XCTAssertEqual(size(), locked)
            XCTAssertTrue(slot.accessibilityElementsHidden)
            XCTAssertNil(fictional.superview)
            slot.seal(hasMedia: media)
            XCTAssertNil(fictional.superview)
            XCTAssertNil(slot.transient)
            XCTAssertTrue(slot.accessibilityElementsHidden)
            XCTAssertEqual(size(), locked)
        }
    }

    @MainActor func testReuseAndMotionBudget() {
        let slot = BearySealSlot()
        let artwork = slot.artwork
        let layers = [artwork.layer] + artwork.subviews.map(\.layer)
        for index in 0..<32 {
            let reduced = index.isMultiple(of: 2)
            slot.seal(hasMedia: true)
            artwork.beginDissolve(reduced: reduced)
            let animations = layers.compactMap { $0.animation(forKey: BearySealArtwork.fadeKey) as? CABasicAnimation }
            XCTAssertEqual(animations.count, reduced ? 1 : 4)
            XCTAssertTrue(animations.allSatisfy { $0.keyPath == "opacity" && $0.preferredFrameRateRange.maximum <= 30 })
            slot.clear()
            XCTAssertTrue(layers.allSatisfy { $0.animation(forKey: BearySealArtwork.fadeKey) == nil })
            XCTAssertNil(slot.transient)
        }
        XCTAssertTrue((0.18...0.26).contains(BearySealArtwork.lead + BearySealArtwork.tail))
    }

    @MainActor func testTouchUsesCallerMotionGateAndResetsSyntheticLayer() {
        let artwork = BearySealArtwork(frame: CGRect(x: 0, y: 0, width: 360, height: 68))
        artwork.configure(hasMedia: false)
        artwork.layoutIfNeeded()
        let layers = artwork.layer.sublayers ?? []
        func touchLayers() -> [CALayer] {
            layers.filter { layer in
                (layer.animationKeys() ?? []).contains { layer.animation(forKey: $0) is CAAnimationGroup }
            }
        }
        artwork.acknowledgeTouch(allowed: false)
        XCTAssertTrue(touchLayers().isEmpty)
        artwork.acknowledgeTouch(allowed: true)
        XCTAssertEqual(touchLayers().count, 1)
        let group = touchLayers().first.flatMap { layer in
            (layer.animationKeys() ?? []).compactMap { layer.animation(forKey: $0) as? CAAnimationGroup }.first
        }
        XCTAssertEqual(group?.duration ?? 0, 0.18, accuracy: 0.001)
        XCTAssertEqual(touchLayers().first?.opacity, 0)
        artwork.reset()
        XCTAssertTrue(touchLayers().isEmpty)
        XCTAssertTrue(artwork.accessibilityElementsHidden)
    }

    @MainActor func testAppearanceNeverChangesMediaGeometry() {
        let view = BearySealArtwork(frame: CGRect(x: 0, y: 0, width: 360, height: 354))
        for style in [UIUserInterfaceStyle.light, .dark, .light] {
            view.overrideUserInterfaceStyle = style
            view.configure(hasMedia: true)
            view.layoutIfNeeded()
            XCTAssertEqual(view.subviews.last?.frame, CGRect(x: 0, y: 84, width: 360, height: 270))
            XCTAssertTrue(view.accessibilityElementsHidden)
            XCTAssertTrue(view.subviews.allSatisfy { $0 is UIImageView && !$0.isAccessibilityElement })
            view.configure(hasMedia: false)
            XCTAssertTrue(view.subviews.last?.isHidden == true)
        }
    }

    @MainActor func testDetachedInstallAndRapidRebind() {
        let slot = BearySealSlot(frame: CGRect(x: 0, y: 0, width: 320, height: 68))
        for i in 0..<64 {
            slot.seal(hasMedia: i.isMultiple(of: 2))
            let label = UILabel()
            label.text = String(repeating: "x", count: 7)
            slot.reveal(in: UIView(), frame: slot.bounds, fading: [label], reduced: false) {}
            XCTAssertNil(label.layer.animation(forKey: BearySealArtwork.fadeKey))
            XCTAssertFalse(slot.artwork.isHidden)
            slot.clear()
            XCTAssertEqual(slot.subviews.count, 1)
            XCTAssertNil(label.superview)
            XCTAssertTrue(slot.accessibilityElementsHidden)
        }
    }

    @MainActor func testNoPreviewBeforeCommitAndContinuousOpacity() {
        for reduced in [true, false] {
            let slot = BearySealSlot()
            slot.seal(hasMedia: true)
            let art = slot.artwork
            let layers = [art.layer] + art.subviews.map { $0.layer }
            art.beginDissolve(reduced: reduced)
            XCTAssertNil(slot.transient)
            let key = BearySealArtwork.fadeKey
            let end = layers.map { ($0.animation(forKey: key) as? CABasicAnimation)?.toValue as? NSNumber }
            art.reset()
            art.finishDissolve(reduced: reduced)
            for (index, layer) in layers.enumerated() {
                let animation = layer.animation(forKey: key) as? CABasicAnimation
                XCTAssertEqual(animation?.fromValue as? NSNumber, end[index])
            }
            slot.finish()
            XCTAssertTrue(layers.allSatisfy { $0.animation(forKey: key) == nil })
            XCTAssertNil(slot.transient)
            XCTAssertFalse(art.isHidden)
        }
    }

    @MainActor func testRelockInterruptsVisibleTransition() {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        let root = UIViewController()
        window.rootViewController = root
        window.isHidden = false
        defer { window.isHidden = true }
        let slot = BearySealSlot(frame: CGRect(x: 0, y: 0, width: 360, height: 354))
        root.view.addSubview(slot)
        slot.seal(hasMedia: true)
        let fixture = UILabel()
        fixture.text = String(repeating: "x", count: 7)
        root.view.addSubview(fixture)
        slot.reveal(in: root.view, frame: slot.frame, fading: [fixture], reduced: false) {}
        XCTAssertNotNil(slot.transient)
        XCTAssertNotNil(fixture.layer.animation(forKey: BearySealArtwork.fadeKey))
        slot.seal(hasMedia: false)
        XCTAssertTrue(fixture.superview === root.view)
        XCTAssertNil(slot.transient)
        XCTAssertNil(fixture.layer.animation(forKey: BearySealArtwork.fadeKey))
        XCTAssertNil(slot.transient)
        XCTAssertTrue(slot.accessibilityElementsHidden)
        XCTAssertFalse(slot.artwork.isHidden)
    }
}

private final class SealTableCell: UITableViewCell {
    let seal = BearySealSlot()
    let body = UILabel()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        body.numberOfLines = 0
        body.adjustsFontForContentSizeCategory = true
        let stack = UIStackView(arrangedSubviews: [seal, body])
        stack.axis = .vertical
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 8),
            stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -8),
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -12)
        ])
    }

    required init?(coder: NSCoder) { nil }
}

@MainActor
private final class SealTableSource: NSObject, UITableViewDataSource {
    let pinned = IndexPath(row: 0, section: 0)
    let sibling = IndexPath(row: 0, section: 1)
    let tapped = IndexPath(row: 1, section: 1)
    var revealedText: String?
    var category: UIContentSizeCategory = .large
    func numberOfSections(in tableView: UITableView) -> Int { 2 }
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { section + 1 }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "fixture", for: indexPath) as! SealTableCell
        let text = indexPath == sibling ? nil : revealedText
        cell.body.font = UIFont.preferredFont(forTextStyle: .body, compatibleWith:
            UITraitCollection(preferredContentSizeCategory: category))
        cell.body.text = text
        cell.body.isHidden = text == nil
        cell.body.accessibilityElementsHidden = text == nil
        cell.seal.isHidden = text != nil
        if text == nil { cell.seal.seal(hasMedia: false) } else { cell.seal.clear() }
        return cell
    }
}

extension BearySealArtworkTests {
    func testLockedProjectionKeepsOnlyTimeIdentityAndMediaPresence() throws {
        let owner = BearyBookmarkProjection.Owner(accountId: 51, sessionGeneration: 4, authEpoch: 2)
        let bookmarks = BearyBookmarkProjection(owner: owner, live: ["fiction-A": 1])
        for i in 0..<6 {
            var original = Entry()
            original.id = i == 0 ? "fiction-A" : "fiction-\(i)"
            original.createdAt = 1_700_000_000_000 + i
            original.tzName = "UTC"
            original.authorId = owner.accountId
            original.isMine = true
            original.faceLocked = 1
            original.faceLockedAt = 200 + i
            original.pinned = i == 0 ? 1 : 0
            original.title = String(repeating: "x", count: 13)
            original.content = String(repeating: "ＸＸ", count: i == 1 ? 4096 : 1)
            original.snippet = "fixture-hit"
            original.locationName = "fixture-place"
            original.tags = ["fixture-tag"]
            switch i {
            case 0:
                original.images = ["fiction-wide"]
                original.imgDims = ["fiction-wide": [8192, 2]]
            case 1:
                original.images = (0..<9).map { "fiction-\($0)" }
                original.imgDims = ["fiction-0": [2, 8192]]
                original.liveVideos = ["fiction-0": "fiction-live"]
            case 2:
                original.images = []
                original.voiceKey = "fiction-audio"
                original.voiceDuration = 11
            case 3:
                original.videoKey = "fiction-video"
                original.videoPosterKey = "fiction-poster"
            case 4: original.images = ["fiction-inline.gif"]
            default: break
            }
            let card = original.cardCallbackBinding
            XCTAssertEqual(original.hasSealedMediaSlot, [0, 1, 4].contains(i))
            XCTAssertEqual(original.isPinned, i == 0)
            XCTAssertEqual(bookmarks.contains(original.id), i == 0)
            let encoded = try JSONEncoder().encode(card)
            let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
            XCTAssertEqual(Set(fields.keys), Set(["id", "createdAt", "tzName", "authorId", "isMine", "faceLocked", "faceLockedAt"]))
            XCTAssertEqual(card.id, original.id)
            XCTAssertEqual(card.faceLockedAt, original.faceLockedAt)
            XCTAssertNil(card.content)
            XCTAssertNil(card.images)
            XCTAssertNil(card.voiceKey)
            XCTAssertNil(card.videoKey)
            original.faceLocked = 0
            XCTAssertEqual(original.cardCallbackBinding.content, original.content)
            XCTAssertEqual(original.cardCallbackBinding.images, original.images)
        }
    }

    // Drives the real table batch and seal with synthetic post-commit states.
    // No device authorization or persistence is mocked into the app.
    @MainActor func testPinnedAndDayRowResizeInOneBatch() throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 720))
        let root = UIViewController()
        window.rootViewController = root
        window.isHidden = false
        defer { window.isHidden = true }
        let table = UITableView(frame: window.bounds, style: .plain)
        let source = SealTableSource()
        table.contentInsetAdjustmentBehavior = .never
        table.register(SealTableCell.self, forCellReuseIdentifier: "fixture")
        table.rowHeight = UITableView.automaticDimension
        table.estimatedRowHeight = 84
        table.tableHeaderView = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 480))
        table.tableFooterView = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 1800))
        table.dataSource = source
        root.view.addSubview(table)
        table.reloadData()
        table.layoutIfNeeded()
        table.setContentOffset(CGPoint(x: 0, y: 460), animated: false)
        table.layoutIfNeeded()
        let paths = [source.pinned, source.tapped]
        let sibling = try XCTUnwrap(table.cellForRow(at: source.sibling) as? SealTableCell)
        let lockedHeight = table.rectForRow(at: source.tapped).height
        let long = Array(repeating: "ＸＸＸ", count: 6).joined(separator: "\n")
        for category in [UIContentSizeCategory.large, .accessibilityMedium] {
            source.category = category
            for text in [String?("Ｘ"), nil, long, nil] {
                let anchor = BearySealRows.anchor(in: table, paths: paths, preferred: source.tapped)
                XCTAssertEqual(anchor, source.tapped)
                let before = table.rectForRow(at: source.tapped).minY - table.contentOffset.y
                var batches = 0
                var restored = 0
                source.revealedText = text
                BearySealRows.batch(in: table, at: anchor, changes: {
                    batches += 1
                    table.reconfigureRows(at: paths)
                }, restore: { path, offset in
                    restored += 1
                    XCTAssertEqual(path, source.tapped)
                    XCTAssertEqual(offset, before, accuracy: 1)
                    table.setContentOffset(CGPoint(x: 0, y: table.rectForRow(at: path).minY - offset), animated: false)
                })
                table.layoutIfNeeded()
                XCTAssertEqual(batches, 1)
                XCTAssertEqual(restored, 1)
                let row = table.rectForRow(at: source.tapped)
                XCTAssertEqual(row.minY - table.contentOffset.y, before, accuracy: 1)
                if text == long { XCTAssertGreaterThan(row.height, lockedHeight) }
                if text == "Ｘ" { XCTAssertLessThan(row.height, lockedHeight) }
                if text == nil { XCTAssertEqual(row.height, lockedHeight, accuracy: 1) }
                let active = try XCTUnwrap(table.cellForRow(at: source.tapped) as? SealTableCell)
                XCTAssertEqual(active.body.text, text)
                XCTAssertEqual(active.body.numberOfLines, 0)
                XCTAssertEqual(active.body.accessibilityElementsHidden, text == nil)
                XCTAssertTrue(sibling.seal.accessibilityElementsHidden)
                XCTAssertNil(sibling.body.text)
            }
        }
    }
}
