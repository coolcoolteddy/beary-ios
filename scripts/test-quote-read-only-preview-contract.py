#!/usr/bin/env python3
"""Shared quote affordance source/model, no UIKit runtime or real data."""
from pathlib import Path
import unittest
app = Path(__file__).resolve().parents[1] / "ios/App/App"
view = (app / "BearyQuoteCardView.swift").read_text()
composer = (app / "BearyComposerQuote.swift").read_text()
layout = view.split("private func refreshExpandButtonVisibility()",1)[1].split("private func scheduleExpandVisibilityNotify()",1)[0]
guard = layout.split("guard isUserInteractionEnabled else {",1)[1].split("        if quoteExpanded ||",1)[0]
ax = view.split("private func refreshQuoteAccessibility()",1)[1].split("@objc private func expandFromAccessibility",1)[0]
expand = view.split("@objc private func expandTapped()",1)[1].split("override init(frame:",1)[0]
ax_action = view.split("@objc private func expandFromAccessibility()",1)[1].split("override func accessibilityActivate()",1)[0]
activate = view.split("override func accessibilityActivate()",1)[1].split("func clear()",1)[0]
configure = view.split("func configure(",1)[1]
preview = composer.split("func buildQuoteSection()",1)[1].split("func refreshQuoteSection()",1)[0]
assert "quoteCard.isUserInteractionEnabled = false" in preview
assert "quoteCardWrap.addSubview(quoteCardRemoveButton)" in preview
for token in ("contentLabel.numberOfLines = 3", "expandButton.isHidden = true", "quoteOverflowsThreeLines = false", "expandButtonSnapshot?.removeFromSuperview()"):
    assert token in guard
assert layout.index("guard isUserInteractionEnabled") < layout.index("text.boundingRect")
assert "if isUserInteractionEnabled, keepExpanded" in configure
assert "BearyQuoteExpandState.isExpanded(key: expandKey)" in configure
assert "BearyQuoteExpandState.markExpanded(key: currentExpandKey)" in expand
assert "guard isUserInteractionEnabled, !BearyBatchSelectController.isAnyActive" in expand
assert "contentLabel.numberOfLines = 0" in expand
assert "guard isUserInteractionEnabled" in ax_action and "!expandButton.isHidden" in ax_action
assert "return quoteExpanded" in ax_action
assert "guard isUserInteractionEnabled" in activate
assert "accessibilityTraits = isButton && isUserInteractionEnabled ? .button : .staticText" in view
assert "if isUserInteractionEnabled, quoteExpanded == false, quoteOverflowsThreeLines" in ax
assert ax.index("if isUserInteractionEnabled {") < ax.index("diary_card.quote_view_original_hint") < ax.index("let label =")
assert "accessibilityCustomActions = nil" in ax
assert "String(text.prefix(100))" in ax
assert "quoteCard.configure" in composer and "sourceTappable: false" in composer
assert "isPendingVerification" in composer and "isUnavailable" in composer

class Card:
    def __init__(self, enabled):
        self.enabled = enabled
        self.expanded = False
        self.overflows = False
        self.button = False
        self.batch = False

    def configure(self, overflows, retained):
        self.expanded = self.enabled and retained
        self.overflows = self.enabled and overflows
        self.button = self.overflows and not self.expanded

    def ax(self):
        return {"trait": "button" if self.enabled else "static",
                "expand": self.enabled and self.button,
                "view_original": self.enabled,
                "body_lines": None if self.expanded else 3}

    def expand(self):
        if not self.enabled or self.batch or not self.button:
            return False
        self.expanded = True
        self.button = False
        return True

class TestQuote(unittest.TestCase):
    def test_preview_long_short_and_retained_key_never_expands(self):
        q = Card(False)
        for long in (True, False):
            for retained in (True, False):
                q.configure(long, retained)
                self.assertEqual(q.ax(), {"trait":"static","expand":False,"view_original":False,"body_lines":3})
                self.assertFalse(q.expand())

    def test_normal_cards_keep_existing_expand_and_reuse(self):
        q = Card(True); q.configure(True,False)
        self.assertEqual(q.ax()["trait"],"button")
        self.assertTrue(q.ax()["expand"])
        self.assertTrue(q.expand())
        self.assertIsNone(q.ax()["body_lines"])
        self.assertFalse(q.expand())
        q.configure(True,True)
        self.assertTrue(q.expanded)
        q.configure(False,False)
        self.assertFalse(q.ax()["expand"])

    def test_active_multi_select_does_not_fake_ax_success(self):
        q=Card(True);q.configure(True,False);q.batch=True
        self.assertFalse(q.expand())
        self.assertFalse(q.expanded)

if __name__ == "__main__":
    unittest.main()
