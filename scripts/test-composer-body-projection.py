from pathlib import Path

source = (Path(__file__).resolve().parents[1] / "ios/App/App/BearyComposerText.swift").read_text(encoding="utf-8")
change = source.split("func textViewDidChange(_ textView:", 1)[1].split("func scrollViewDidScroll", 1)[0]
pair = change.split("updateCountLabel()", 1)[1].split("let contentHeight", 1)[0]
assert "let body = canShareBody() ? committedContent() : nil" in pair
assert pair.count("committedContent()") == 1, "publish and emoji must share a callback-local projection"
assert change.index("flushDeferredProgrammaticBodyEdits()") < change.index("let revision = editorEditVersion")
assert pair.index("let revision = editorEditVersion") < pair.index("let body =") < pair.index("updatePublishState(committedBody: body)") < pair.index("scheduleDraftSave()") < pair.index("editorEditVersion == revision") < pair.index("updateBodyEmojiOnlyFont(committedBody: unchanged ? body : nil)")
for gate in ("!hasMarkedText", "!writingToolsSessionActive", "!editDocumentRetiredByClear", "textView.isEditable"):
    assert gate in pair.split("let body =", 1)[0] and "editorEditVersion == revision && canShareBody()" in pair.split("scheduleDraftSave()", 1)[1], gate
assert "lazy var body = committedBody ?? self.committedContent()" in source
assert "isEditDirtyVsOriginal(committedBody: body)" in source
assert "hasPublishableContent(committedBody: body)" in source
emoji = source.split("func updateBodyEmojiOnlyFont(committedBody:", 1)[1].split("if only !=", 1)[0]
assert emoji.index("guard textView.markedTextRange == nil") < emoji.index("isEmojiOnlyBodyText(committedBody ?? committedContent())")
assert "!Self.bodyHasNonTokenAttachment(textView.attributedText)" in emoji
print("PASS composer callback source contract only")
