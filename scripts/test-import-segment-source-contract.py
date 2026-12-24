#!/usr/bin/env python3
"""Complete-source segment authority wiring; no actual import or network."""
from pathlib import Path
base = Path(__file__).resolve().parents[1] / 'ios/App'
source = (base/'App/BearyImportSegmentSource.swift').read_text()
parser = (base/'App/BearyDiaryImportAnalyze.swift').read_text()
importer = (base/'App/BearyDiaryImport.swift').read_text()
flow = (base/'App/BearySettingsViewControllerImport.swift').read_text()
project = (base/'App.xcodeproj/project.pbxproj').read_text()
assert 'visibleLineCount == lines.count' in source
assert 'start >= cursor, blank(cursor..<start)' in source
assert 'blank(cursor..<lines.count)' in source
assert 'dateComponents == nil, actualRole == dateKind' in source and 'roundtrip.day == date.day' in source
assert 'guard let divider = divider(line) else { return nil }' in source
assert 'guard BearyDiaryImportDesensitize.classify(line) == .heading' in source
assert 'guard !hasExplicitZone(tail)' in source
assert 'guard title == nil, body.isEmpty' in source and 'guard sourceTags == nil' in source
assert 'guard titleKind == dateKind, title == nil' in source
assert 'sourceClock == nil' in source and 'parsed.tail.isEmpty' in source
assert 'CFGetTypeID(number) != CFBooleanGetTypeID()' in source and 'Int(exactly: number.doubleValue)' in source
segment = parser.split('static func segment(',1)[1].split('private static func parseMapping',1)[0]
assert 'rawEntries.count <= BearyImportSegmentSource.maxSegments' in segment
assert 'exactPositiveIndex(raw["startLine"])' in segment and 'exactPositiveIndex(raw["endLine"])' in segment
assert 'date: nil, title: nil' in segment and 'rawEntries.prefix' not in segment
build = importer.split('static func buildEntriesFromSegments(',1)[1].split('private static func entryFromTextChunk(',1)[0]
assert 'validatedRanges(' in build and 'buildChunk(' in build
assert 'createdAtMs: local.createdAtMs' in build and 'title: local.title, content: local.content, tags: local.tags' in build
assert 'locationName: local.locationName' in build and 'skippedMedia: local.skippedMedia' in build
assert 'entryFromTextChunk(' not in build
assert 'segment.date' not in build and 'segment.title' not in build
assert build.count('return ([], segments.count)') == 2
assert 'return (entries, 0)' in build
assert 'sourceDate: nil, sourceTitle: nil' in importer
assert 'visibleLineCount: desensitized.sentLines.count' in flow
assert 'if built.entries.isEmpty' in flow and 'self.presentManualMapping(' in flow
assert project.count('BearyImportSegmentSource.swift in Sources') == 4
assert project.count('BearyImportSegmentSourceTests.swift in Sources') == 2
print('import segment original-source contract passed')
