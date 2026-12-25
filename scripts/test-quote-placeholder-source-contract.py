#!/usr/bin/env python3
"""Source-only contract: redacted quote placeholders cannot accept a date."""

from pathlib import Path
import re
import unittest

APP = Path(__file__).resolve().parents[1] / "ios/App/App"
VIEW = (APP / "BearyQuoteCardView.swift").read_text()

def calls(source):
    """Extract balanced showGone call arguments, including multiline calls."""
    for match in re.finditer(r"\.showGone\s*\(", source):
        start = match.end()
        depth = 1
        quoted = escaped = False
        i = start
        while i < len(source):
            ch = source[i]
            if quoted:
                if escaped:
                    escaped = False
                elif ch == "\\":
                    escaped = True
                elif ch == '"':
                    quoted = False
            elif ch == '"':
                quoted = True
            elif ch == "(":
                depth += 1
            elif ch == ")":
                depth -= 1
                if depth == 0:
                    yield source[start:i]
                    break
            i += 1
        else:
            raise AssertionError("unbalanced showGone call")

def accepts_private_metadata(arguments):
    return bool(re.search(r"\b(sourceDateMs|sourceHandle|sourceTimeZone|createdAt|diaryTimeZone)\b", arguments))

class QuotePlaceholderSourceTests(unittest.TestCase):
    def test_all_callers_use_metadata_free_placeholder(self):
        seen = {}
        for path in APP.rglob("*.swift"):
            arguments = list(calls(path.read_text()))
            if arguments:
                seen[path.name] = len(arguments)
            for call in arguments:
                self.assertFalse(accepts_private_metadata(call), f"{path.name}: {call}")
        self.assertEqual(seen, {
            "BearyDetailViewControllerMedia.swift": 6,
            "BearyDiaryCardCellQuote.swift": 10,
            "BearyTimelineCell.swift": 5,
        })

    def test_synthetic_protected_legacy_call_is_refused(self):
        for invalid in (
            'quote.showGone(message: "synthetic", sourceDateMs: 123)',
            'quote.showGone(message: NSLocalizedString("x", comment: ""),\nsourceHandle: row.handle)',
            'quote.showGone(message: label, sourceTimeZone: item.diaryTimeZone)',
        ):
            self.assertTrue(accepts_private_metadata(next(calls(invalid))))
        for safe in (
            'quote.showGone(message: placeholder.main, iconName: "icon_lock", detail: placeholder.detail)',
            'quote.showGone(message: deleted, iconName: "icon_quote", sourceDeleted: true)',
            'quote.showGone(message: NSLocalizedString("loading", comment: ""))',
        ):
            self.assertFalse(accepts_private_metadata(next(calls(safe))))

    def test_central_entry_cannot_render_or_retain_source_date(self):
        signature, body = VIEW.split("func showGone(", 1)[1].split(" {", 1)
        self.assertFalse(accepts_private_metadata(signature))
        body = body.split("func showLoadFailed(", 1)[0]
        self.assertIn("clear()", body)
        safe = "setSourceRow(handle: nil, dateMs: nil, tappable: false, deleted: sourceDeleted)"
        self.assertIn(safe, body)
        self.assertLess(body.index("clear()"), body.index(safe))
        self.assertEqual(body.count("setSourceRow("), 1)
        self.assertIn("isGoneState = true", body)
        self.assertIn("setQuoteAccessibility(label: goneLabelText, isButton: false)", body)
        clear = VIEW.split("func clear()", 1)[1].split("func showGone(", 1)[0]
        for token in ("sourceButton.setTitle(nil, for: .normal)", "sourceButton.isHidden = true",
                      "sourceButton.isEnabled = false", "sourceTappable = false",
                      "accessibilityLabel = nil", "accessibilityCustomActions = nil"):
            self.assertIn(token, clear)

    def test_deleted_special_line_and_voiceover_remain(self):
        text = VIEW.split("private static func sourceRowText(", 1)[1].split("func setSourceRow(", 1)[0]
        self.assertIn('if deleted {\n            return NSLocalizedString("diary_card.quote_deleted_source", comment: "")', text)
        self.assertLess(text.index("if deleted"), text.index("let dateText"))
        self.assertIn("let dateText = (dateMs ?? 0) > 0", text)
        self.assertIn("return nil", text)
        body = VIEW.split("func showGone(", 1)[1].split("func showLoadFailed(", 1)[0]
        deleted = body.split("if sourceDeleted {", 1)[1].split("return", 1)[0]
        for token in ("goneRowStack.isHidden = true", "rowStack.isHidden = true",
                      'setQuoteAccessibility(label: NSLocalizedString("diary_card.quote_deleted_source", comment: ""), isButton: false)'):
            self.assertIn(token, deleted)

    def test_normal_date_and_collapsing_source_row_still_use_same_stack(self):
        configure = VIEW.split("func configure(", 1)[1]
        self.assertIn("setSourceRow(handle: authorHandle, dateMs: createdAt, tappable: sourceTappable, deleted: false, timeZone: sourceTimeZone)", configure)
        setter = VIEW.split("func setSourceRow(", 1)[1].split("private func setQuoteAccessibility", 1)[0]
        self.assertIn("sourceButton.isHidden = true", setter)
        self.assertIn("sourceButton.isEnabled = false", setter)
        self.assertIn("sourceTappable = false", setter)
        self.assertIn("sourceButton.isHidden = false", setter)
        self.assertIn("sourceButton.isEnabled = tappable", setter)
        stack = VIEW.split("private lazy var contentStack:", 1)[1].split("private var thumbsHeightConstraint", 1)[0]
        self.assertIn("UIStackView(arrangedSubviews: [sourceButton, rowStack, goneRowStack])", stack)
        self.assertIn("st.axis = .vertical", stack)
        self.assertIn("st.distribution = .fill", stack)
        self.assertNotIn("sourceButton.heightAnchor", VIEW)
        self.assertNotIn("setCustomSpacing", stack)

if __name__ == "__main__":
    unittest.main()
