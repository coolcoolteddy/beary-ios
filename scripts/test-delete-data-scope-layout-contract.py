#!/usr/bin/env python3
"""Deletion scope labels and selection are safety-critical; native probe is separate."""
import json
import os
import subprocess
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
PATH = "ios/App/App/BearySyncSettingsViewController.swift"

def source(path):
    ref = os.environ.get("BEARY_SOURCE_REF")
    if ref:
        return subprocess.check_output(["git", "show", f"{ref}:{path}"], cwd=ROOT, text=True)
    return (ROOT / path).read_text()

class DeleteScopeLayoutContract(unittest.TestCase):
    def setUp(self):
        self.full = source(PATH)
        self.sheet = self.full.split("final class BearyDeleteDataSheetViewController", 1)[1]

    def test_each_text_stack_uses_only_explicit_constraints(self):
        row = self.sheet.split("private func makeScopeOption(", 1)[1].split("@objc private func optionTapped", 1)[0]
        self.assertIn("let control = BearyHit44Control()", row)
        self.assertIn("textStack.translatesAutoresizingMaskIntoConstraints = false", row)
        self.assertLess(row.index("textStack.translatesAutoresizingMaskIntoConstraints = false"),
                        row.index("control.addSubview(textStack)"))
        self.assertIn("radio.bottomAnchor.constraint(lessThanOrEqualTo: control.bottomAnchor", row)
        for label in ("titleLabel", "detailLabel"):
            self.assertIn(f"{label}.numberOfLines = 0", row)
            self.assertIn(f"{label}.setContentCompressionResistancePriority(.required, for: .vertical)", row)
        self.assertIn("control.heightAnchor.constraint(greaterThanOrEqualToConstant: BearyHit44.minSize)", row)

    def test_all_three_localized_consequences_are_bound_to_exact_scope(self):
        catalog = json.loads(source("ios/App/App/Localizable.xcstrings"))["strings"]
        for scope in ("local", "cloud", "both"):
            key = f"settings.delete_data.option.{scope}"
            self.assertIn(f'(.{scope}, "{key}.title", "{key}.detail")', self.sheet)
            for suffix in (".title", ".detail"):
                for language in ("en", "zh-Hans"):
                    self.assertTrue(catalog[key + suffix]["localizations"][language]["stringUnit"]["value"].strip())
        self.assertIn("scopeOptions.first(where: { $0.control === sender })", self.sheet)
        self.assertIn("selectedScope = row.scope", self.sheet)
        self.assertIn("row.dot.isHidden = !isSelected", self.sheet)
        self.assertNotIn("subviews.first", self.sheet)
        self.assertIn("control.isAccessibilityElement = true", self.sheet)
        self.assertIn("control.accessibilityTraits = .button", self.sheet)
        self.assertIn("titleLabel.text ??", self.sheet)
        self.assertIn("detailLabel.text ??", self.sheet)
        self.assertIn("row.control.accessibilityTraits.insert(.selected)", self.sheet)
        self.assertIn("row.control.accessibilityTraits.remove(.selected)", self.sheet)

    def test_scroll_overflow_keeps_all_scope_text_without_squeezing_and_footer_fixed(self):
        self.assertIn("scrollView.addSubview(contentStack)", self.sheet)
        self.assertIn("contentStack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor)", self.sheet)
        self.assertIn("contentStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor)", self.sheet)
        self.assertIn("scrollView.bottomAnchor.constraint(equalTo: deleteButton.topAnchor", self.sheet)
        self.assertIn("deleteButton.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor", self.sheet)
        self.assertIn("FittingSegment(contentStack", self.sheet)
        self.assertIn("FittingSegment(deleteButton", self.sheet)

    def test_no_implicit_selection_or_deletion(self):
        self.assertIn("private var selectedScope: BearyDeleteDataScope?", self.sheet)
        self.assertIn("deleteButton.isEnabled = selectedScope != nil", self.sheet)
        self.assertIn("guard !resolved, let selectedScope else { return }", self.sheet)
        self.assertIn("onDelete(selectedScope)", self.sheet)
        self.assertIn("if isBeingDismissed && !resolved", self.sheet)
        self.assertIn("onCancel()", self.sheet)
        self.assertIn("verifyThenPerformDeleteData(scope: scope", self.full)
        self.assertIn("BearySettingsViewController.isCurrentLocalClearIntent(intent)", self.full)
        self.assertIn("BearyAppLockSettings.evaluate(reason: reason)", self.full)

if __name__ == "__main__":
    unittest.main()
