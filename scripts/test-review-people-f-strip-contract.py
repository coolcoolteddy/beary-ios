#!/usr/bin/env python3
"""F review-root shelf: source contracts and synthetic layout/gesture fixtures.
No real diary data, media or UIKit execution; native test matrix remains separate.
"""
import math
import re
import unittest
from pathlib import Path

app = Path(__file__).resolve().parents[1] / "ios/App/App"
source = (app / "BearyPeople.swift").read_text(encoding="utf-8")
layout = (app / "BearyProfileViewControllerLayout.swift").read_text(encoding="utf-8")
deck = source.split("private final class BearyPersonPaperDeck:", 1)[1].split("private final class BearyPersonListCell:", 1)[0]
cell = source.split("private final class BearyPersonListCell:", 1)[1].split("final class BearyPeopleListViewController:", 1)[0]
shelf = source.split("private final class BearyReviewPeopleShelf:", 1)[1].split("// MARK: -", 1)[0]


class ReviewF(unittest.TestCase):
    def test_root_only_no_parallel_person_projection(self):
        self.assertEqual(source.count("cell.useReviewShelf("), 1)
        self.assertIn("cell.useReviewShelf(width: self.bounds.width, contentSizeCategory: contentSizeCategory)", shelf)
        self.assertIn("contentSizeCategory: traitCollection.preferredContentSizeCategory", layout)
        self.assertIn("photoLimit: 3", shelf)
        self.assertIn("BearyPeopleStore.personPresentation(of: person, in: proof", shelf)
        self.assertIn("profile.heatmap.day_count_format", shelf)
        self.assertIn("let count = content.mentions.count", shelf)
        self.assertIn("count == 0 ?", shelf)
        self.assertIn("private var usesReviewStrip = false", deck)
        self.assertIn("private var reviewShelfWidth: CGFloat?", cell)
        self.assertIn("width(for: refs.count)", cell)
        self.assertIn("for rank in self.refs.indices.reversed()", deck)

    def test_authority_and_revoke_unchanged(self):
        self.assertIn("stamp.isFullyCurrent()", shelf)
        self.assertIn("self.stamp == stamp, stamp.isFullyCurrent()", shelf)
        self.assertIn("BearyPeopleStore.displayedPeople(in: proof) == people", shelf)
        self.assertIn("rows.forEach { $0.revokePhotos(); $0.removeFromSuperview() }", shelf)
        self.assertIn("accessibilityElementsHidden = true", shelf)
        configure = cell.split("func configure(person:", 1)[1]
        self.assertLess(configure.index("guard let proof, isCurrent() else { return }"), configure.index("portrait.image = avatar"))
        for token in (
            "Array(photoRefs.prefix(3).filter { proof.allowed.contains($0) })",
            "self.binding == token, self.representedPersonID == person.id",
            "isCurrent(), proof.allowed.contains(ref), self.deck.refs.contains(ref)",
            "proof.scope.isCurrent()",
            "cachedImageIncludingDisk",
        ):
            self.assertIn(token, configure)
        self.assertNotIn("URLSession", configure)
        revoke = cell.split("func revokePhotos()", 1)[1].split("func validateVisibleProof", 1)[0]
        for token in ("binding = UUID()", "proofIsCurrent = nil", "portrait.image = nil", "deck.revoke()", "deck.isHidden = true", "accessibilityElements = [openButton]"):
            self.assertIn(token, revoke)
        self.assertIn('representedPersonID?.hasPrefix("mention.") == true', revoke)
        self.assertIn("nameLabel.text = nil", revoke)
        self.assertIn("countLabel.text = nil", revoke)
        self.assertIn("openButton.accessibilityLabel = nil", revoke)
        self.assertIn("pages.removeAll()", deck)
        self.assertIn("imageViews.removeAll()", deck)
        self.assertIn("refs.removeAll()", deck)

    def test_separate_thumbnails_native_scroll_and_real_hit(self):
        branch = deck.split("if usesReviewStrip {", 1)[1].split("for pageIndex in self.refs.indices", 1)[0]
        self.assertIn("for ref in self.refs", branch)
        self.assertNotIn("for rank", branch)
        self.assertEqual(branch.count("UIImageView()"), 1)
        for token in (
            "scroll.reviewHorizontalOnly = true", "scroll.isPagingEnabled = false",
            "scroll.isDirectionalLockEnabled = true", "scroll.contentSize = CGSize(width: max(bounds.width, width), height: bounds.height)",
            "scroll.isScrollEnabled = reviewMaximumOffset > 0",
            "paper.transform = CGAffineTransform(rotationAngle: angle)",
            "paper.isUserInteractionEnabled = false", "image.isAccessibilityElement = false",
            "scroll.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(openPerson)))",
            "if needsInitialOffset || bounds.width != lastPageWidth",
            "accessibilityTraits = reviewLastIndex > 0 ? .adjustable : .button",
            "override func accessibilityIncrement()", "override func accessibilityDecrement()",
            "override func accessibilityActivate() -> Bool",
        ):
            self.assertIn(token, deck)
        self.assertIn("guard abs(velocity.x) > abs(velocity.y) else { return false }", source)
        self.assertIn("openButton.heightAnchor.constraint(greaterThanOrEqualToConstant: Self.avatarDiameter)", cell)
        self.assertIn("private static let avatarDiameter: CGFloat = 44", cell)
        self.assertIn("identity.accessibilityElementsHidden = true", cell)
        self.assertIn("accessibilityElements = [openButton, deck]", cell)
        self.assertIn("deck.onOpen = { [weak self] in self?.openPerson() }", cell)

    def test_dynamic_type_name_avatar_and_refresh(self):
        self.assertIn("contentSizeCategory.isAccessibilityCategory || width < 300", cell)
        self.assertIn("row.axis = .vertical", cell)
        self.assertIn("openButton.widthAnchor.constraint(equalTo: row.widthAnchor)", cell)
        self.assertIn("deckHeight?.isActive = false", cell)
        self.assertIn("deckHeight?.priority = UILayoutPriority(999)", cell)
        self.assertIn("deckHeight?.isActive = true", cell)
        self.assertIn("initial.layer.mask = mask", cell)
        self.assertIn("name.drop(while: { $0 == \"@\" }).prefix(1)", cell)
        self.assertIn("initial.text = Self.reviewInitial(for: person.name)", cell)
        self.assertIn("if avatar != nil { initial.text = nil }", cell)
        self.assertIn("nameLabel.adjustsFontForContentSizeCategory = true", cell)
        self.assertIn("countLabel.adjustsFontForContentSizeCategory = true", cell)
        self.assertIn("nameLabel.numberOfLines = 0", cell)
        self.assertIn("cachedPeopleModuleSignature == peopleSignature", layout)
        self.assertIn("peopleView = cachedPeopleModuleView", layout)
        self.assertIn("self.cachedPeopleModuleView === shelf", layout)

    def test_synthetic_layout_geometry_one_two_three_and_missing(self):
        def number(key):
            return int(re.search(r"let " + key + r": CGFloat = (\d+)", deck).group(1))
        w, h, strip_h = (number(key) for key in ("reviewPhotoWidth", "reviewPhotoHeight", "reviewStripHeight"))
        # Existing BearySpace xs/md/lg = 4/12/16; explicit source shape.
        self.assertIn("CGFloat(count) * reviewPhotoWidth + CGFloat(count - 1) * BearySpace.xs + 2 * BearySpace.xs", deck)
        self.assertIn("contentWidth - BearySpace.md - 124", cell)
        self.assertIn("min(available, BearyPersonPaperDeck.reviewWidth(for: refs.count))", cell)
        xs, md, lg = 4, 12, 16
        for width in (320, 393, 600):
            for ax in (False, True):
                for available_refs in (0, 1, 2, 3, 5):
                    count = min(available_refs, 3)
                    vertical = ax or width < 300
                    content = width - 2 * lg
                    desired = count * w + (count - 1) * xs + 2 * xs if count else 0
                    viewport = min(content if vertical else max(44, content - md - 124), desired)
                    overflow = max(0, desired - viewport)
                    self.assertLessEqual(viewport, content)
                    if count == 0:
                        self.assertEqual(viewport, 0)
                        continue
                    if not vertical:
                        self.assertGreaterEqual(content - md - viewport, 124)
                        self.assertGreaterEqual(strip_h, 44)
                    self.assertGreaterEqual(viewport, 44)
                    # Cards are separate with room for deterministic +/- 2 degree turns.
                    rotated_w = w * math.cos(math.pi / 90) + h * math.sin(math.pi / 90)
                    rotated_h = h * math.cos(math.pi / 90) + w * math.sin(math.pi / 90)
                    self.assertLess(rotated_w, w + xs)
                    self.assertLess(rotated_h, strip_h)
                    last = min(count - 1, math.ceil(overflow / (w + xs)))
                    self.assertEqual(min(last * (w + xs), overflow), overflow)
                    if width == 320 and not ax and count == 3:
                        self.assertGreater(overflow, 0)
                    elif width >= 393 or ax or count <= 2:
                        self.assertEqual(overflow, 0)

    def test_synthetic_eligibility_and_first_letter(self):
        refs = ["p1", "p2", "p3", "p4"]
        for allowed in (set(), {"p1"}, {"p1", "p2"}, set(refs)):
            eligible = [r for r in refs[:3] if r in allowed]
            self.assertLessEqual(len(eligible), 3)
            self.assertTrue(set(eligible).issubset(allowed))
        for name, expected in (("Ada", "A"), ("@Ada", "A"), ("@@Ada", "A"), ("@", "@"), ("", "")):
            self.assertEqual((name.lstrip("@") or name)[:1], expected)


if __name__ == "__main__":
    unittest.main()
