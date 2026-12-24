#!/usr/bin/env python3
"""Read-only wiring: no actual editor, diary content, or keyboard events."""
from pathlib import Path
base = Path(__file__).resolve().parents[1] / "ios/App"
text = (base / "App/BearyComposerText.swift").read_text()
layout = (base / "App/BearyComposerLayout.swift").read_text()
helper = (base / "App/BearyEditorIndentation.swift").read_text()
prefs = (base / "App/BearySettingsPreferences.swift").read_text()
project = (base / "App.xcodeproj/project.pbxproj").read_text()
assert "textView.textStorage.delegate = self" in layout
assert "editedMask.contains(.editedCharacters)" in text
assert "indentationEdits.recordCharacters(in: editedRange)" in text
did_change = text.split("func textViewDidChange(", 1)[1].split("/// 正文滚动", 1)[0]
assert did_change.index("textView.markedTextRange != nil") < did_change.index("indentationEdits.requireFullPass()")
assert "indentationEdits.consume(fontSize: font.pointSize)" in did_change
assert "editedRange: range" in did_change
assert "selectedRange =" not in did_change
assert "case .single, .full: pending = .full" in helper
assert "formattedFontSize == fontSize" in helper
assert "range.location - 1" in helper and "expandedEnd" in helper
assert "let ns = attr.mutableString" in helper and "attr.string as NSString" not in helper
assert "attr.enumerateAttribute(.paragraphStyle" in helper
assert "if needsChange" in helper and "attr.addAttribute(.paragraphStyle" in helper
assert "BearyEditorIndentation.apply(to: attr" in prefs
assert project.count("BearyEditorIndentation.swift in Sources") == 4
assert project.count("BearyEditorIndentationTests.swift in Sources") == 2
# The only raw attributed replacement lives inside the explicit full baseline.
install = text.split("func installFormattedBody(", 1)[1].split("func refreshFullBodyIndentation(", 1)[0]
assert install.index("applyFirstLineIndent(styled") < install.index("textView.attributedText = styled") < install.index("didFormatFull(")
assert text.count("textView.attributedText = styled") == 1
assert text.count("installFormattedBody(styled, font: font)") == 2
assert "installFormattedBody(styled, font: effectiveBodyFont)" in layout
assert "indentationEdits.reset()" in layout.split("func applyBodyLineHeight()", 1)[1]
assert "installFormattedBody(mutable, font: effectiveBodyFont)" in (base / "App/BearyComposerToolbar.swift").read_text()
assert "self.textView.text = text\n            self.refreshFullBodyIndentation()" in (base / "App/BearyComposerViewController.swift").read_text()
assert "self.refreshFullBodyIndentation()" in (base / "App/BearyComposerMedia.swift").read_text()
assert "formattedFontSize = enabled ? fontSize : nil" in helper
print("editor indentation incremental source contract passed")
