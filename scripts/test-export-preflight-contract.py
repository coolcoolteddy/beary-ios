"""Synthetic source contract: known bounds precede expensive export stages."""
import re
from pathlib import Path

app = Path(__file__).resolve().parents[1] / "ios/App/App"
pdf = (app / "BearyPDFEngine.swift").read_text(encoding="utf-8")
markdown = (app / "BearyMarkdownExport.swift").read_text(encoding="utf-8")
zip_source = (app / "BearyBackupPackage.swift").read_text(encoding="utf-8")
backup = (app / "BearyBackup.swift").read_text(encoding="utf-8")
studio = (app / "BearyPDFStudio.swift").read_text(encoding="utf-8")

assert 'BearyPDFEngine.render(requested,source:store)' in studio
pages = "rows.count <= 500 - (options.collection && options.cover ? 1 : 0)"
assert pdf.index(pages) < pdf.index("UIGraphicsPDFRenderer(bounds:")
assert "summaries.count < 500" in pdf
# Check the entry body, excluding cover drawing and comments.
code = re.sub(r"//[^\n]*|/\*.*?\*/", " ", pdf, flags=re.S)
entry = re.search(r"(?m)^\s*try\s+source\.forEachEntry\s*\(\s*rows\s*\)\s*\{[^\n]*\bin\b", code)
assert entry
row = code[entry.end():]
limit = re.match(
    r"\s*try\s+check\s*\(\s*\)\s*"
    r"guard\s+imagesForRow\.count\s*<=\s*200\s*-\s*photos\s+else\s*\{\s*throw\s+PDFIssue\.size\s*\}\s*"
    r"photos\s*\+=\s*imagesForRow\.count\s*(?=\blet\s+title\s*=\s*entry\.title\b)",
    row,
)
assert limit
first = re.search(r"\bimagesForRow\.first\.map\s*\(\s*load\s*\)", row)
draw = re.search(r"\b(?:dateInk|label|cg\.fillEllipse|first\.draw)\s*\(", row)
assert first and draw and limit.end() < first.start() < draw.start()
assert "source.current()" in pdf
for row_count, cover, expected in [(500,False,True),(501,False,False),
                                   (499,True,True),(500,True,False)]:
    assert (row_count <= 500 - int(cover)) == expected
for prior, current, expected in [(0,200,True),(0,201,False),(199,1,True),(199,2,False)]:
    assert (current <= 200-prior) == expected
assert markdown.index("classicStoredZipCanFitEntries(entries.count)") < markdown.index("Builder(scope:")
assert "BearyBackupPackage.writeZip(files: files" in markdown
assert "fetchMissingMedia" not in backup
start = backup.index("classicStoredZipCanFitEntries(stagedFiles.count + 2)")
measure = backup.index("FileManager.default.fileSize(at: file.source)", start)
assert start < measure < backup.index("size <= Int64(UInt32.max) - stagedBytes", measure) < backup.index("stagedBytes += size", measure) < backup.index("let result = finish()", start)
assert backup.index("guard hasDiskSpace(forBytes: stagedBytes)", start) < backup.index("let result = finish()", start)
writer = zip_source.split("static func writeZip(", 1)[1]
assert writer.index("preflightStoredZip(files)") < writer.index("Darwin.open(staging.path")
assert "copied == sourceFingerprint" in writer
assert "sourceFingerprint = measured" in writer
print("Export hard limits source/model checks passed")
