"""Static dispatch checks: synthetic behavior fixtures live in visibility XCTest."""
from pathlib import Path

root = Path(__file__).resolve().parents[1] / "ios/App/App"
api = (root / "BearyDiaryImportAnalyze.swift").read_text()
mapping = (root / "BearyDiaryImportManualMappingViewController.swift").read_text()
parser = (root / "BearyDiaryImport.swift").read_text()
settings = (root / "BearySettingsViewControllerImport.swift").read_text()

def body(source, start, end):
    return source.split(start, 1)[1].split(end, 1)[0]

analyze = body(api, "static func analyze(", "static func segment(")
assert analyze.index("guard structure.allowsCloudAnalysis") < analyze.index("structure.aiMappingSample") < analyze.index("post(fileKind:")
assert "completion(.failure(.forbidden))" in analyze
assert "structure.textLines == nil, structure.allowsCloudAnalysis" in mapping
retry = body(mapping, "private func aiRetryButtonTapped()", "private func contactButtonTapped()")
assert retry.index("guard !isRetryingAI, structure.allowsCloudAnalysis") < retry.index("BearyDiaryImportAnalyze.analyze(structure: structure, authorized:")
initial = body(settings, "private func analyzeThenMap(", "private func analyzeThenSegment(")
assert initial.index("guard structure.allowsCloudAnalysis") < initial.index("BearyDiaryImportAnalyze.analyze(structure: structure, authorized:")
assert "if !structure.allowsCloudAnalysis ||" in settings
assert "BearyImportProtection.allowsCloudAnalysis(columns: columns, rows: Array(rows.dropFirst()))" in parser
assert "BearyImportProtection.allowsCloudAnalysis(items: items)" in parser
assert "let rejectedLines = rejectedZIPJSONLines(in: textFiles)" in parser
assert "guard rejectedZIPJSONLines(in: sorted) == 0 else { return nil }" in parser
assert "result?.protectionRejectedEntries == 0" in settings
print("import protection entry contract passed")
