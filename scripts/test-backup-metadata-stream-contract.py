#!/usr/bin/env python3
"""Actual v1 source wiring and synthetic JSON dispatch model; native fixtures
exercise the real Swift DTO/encoder and I/O when macOS CI runs.
"""
from pathlib import Path
import hashlib
import io
import json
import re
import zipfile

root = Path(__file__).resolve().parents[1] / "ios/App/App"
backup = (root / "BearyBackup.swift").read_text()
pkg = (root / "BearyBackupPackage.swift").read_text()
collections = (root / "BearyProfileAssetsSync.swift").read_text()

payload_fields = {
    "diaries", "collections", "drafts", "trash", "templates", "settings", "media",
    "attachments", "voice", "draftFiles", "attachmentTombstones", "avatar",
    "transcriptSidecars", "songs", "draftSongs", "stickerLibrary",
    "conflictSnapshots", "templateBackupTombstones", "diaryBackupRetiredHashes",
}
collection_fields = {
    "comments", "commentImageData", "snapshots", "books", "bookCoverImageData",
    "bookAssignments", "defaultsSeeded", "bookmarks", "entryFiles",
}

def check_dto(source, declaration, method, fields):
    block = source.split(declaration, 1)[1]
    properties, tail = block.split("private enum CodingKeys:", 1)
    assert set(re.findall(r"^        var (\w+):", properties, re.M)) == fields
    coding_keys = tail.split("}", 1)[0]
    assert "CaseIterable" in coding_keys
    keys = set(re.findall(r"\b(?:case |,\s*)([A-Za-z][A-Za-z0-9]*)", coding_keys))
    assert keys == fields.union({"CodingKey", "CaseIterable"})
    method_body = block.split(method, 1)[1].split("\n        }", 1)[0]
    streamed = re.findall(r"case \.(\w+): try ", method_body)
    assert len(streamed) == len(fields) and set(streamed) == fields
    return method_body

# The key list is also the actual synthesized Codable CodingKeys, not a
# separately maintained wire-name schema. Assert every property is routed.
payload = check_dto(pkg, "struct Payload: Codable {", "func writeMetadata(to writer:", payload_fields)
nested = check_dto(collections, "struct Payload: Codable, Equatable {", "func writeBackupMetadata(to writer:", collection_fields)
assert "case .avatar: return avatar != nil" in payload
assert "case .transcriptSidecars: return transcriptSidecars != nil" in payload
assert "case .commentImageData: try writer.stringDictionary(commentImageData)" in nested
assert "case .bookCoverImageData: try writer.stringDictionary(bookCoverImageData)" in nested
assert "typealias Payload = BearyBackupPackage.Payload" in backup

writer = pkg.split("final class MetadataJSONWriter", 1)[1].split("static func writeMetadataFile", 1)[0]
assert ".convertToSnakeCase" in writer and "[.sortedKeys]" in writer
assert "encoder.encode(KeyProbe(name: key.stringValue))" in writer
assert "seen.insert(name).inserted" in writer
assert "guard data.count <= limit - bytes" in writer
assert "writeBufferLimit = 64 * 1024" in writer and "pendingBytes.count > bufferLimit - data.count" in writer
assert "try autoreleasepool" in writer and "encoder.encode(value)" in writer
assert "for (index, item) in values.enumerated()" in writer and "try value(item)" in writer
assert "dictionary.keys.sorted()" in writer and "try value(key)" in writer
file_writer = pkg.split("static func writeMetadataFile(", 1)[1].split("private struct ZipFingerprint", 1)[0]
assert "O_EXCL | O_NOFOLLOW" in file_writer
assert "O_DIRECTORY | O_NOFOLLOW" in file_writer and "mode_t(0o700)" in file_writer
assert "if !unlinked, isOwnPath() { _ = Darwin.unlinkat(directoryFD, name, 0) }" in file_writer
assert "FileProtectionType.completeUntilFirstUserAuthentication" in file_writer
assert file_writer.index("setAttributes([.protectionKey: protection]") < file_writer.index("try payload.writeMetadata(to: writer)")
assert "readIdentity.st_ino == identity.st_ino" in file_writer
assert file_writer.index("Darwin.unlinkat(directoryFD, name, 0) == 0") < file_writer.index("try payload.writeMetadata(to: writer)")
assert "readIdentity.st_nlink == 0" in file_writer
assert file_writer.index("try payload.writeMetadata(to: writer)") < file_writer.index("try io.syncOutput(handle)") < file_writer.index("try io.closeOutput(handle)") < file_writer.index("streamZipInput(verificationReader")
assert "actual.size == UInt64(expected.bytes)" in file_writer and "joined() == expected.sha256" in file_writer
assert "return VerifiedMetadata(record: expected, reader: reader)" in file_writer
lease = pkg.split("final class VerifiedMetadata", 1)[1].split("static func writeMetadataFile", 1)[0]
assert "Darwin.dup(reader.fileDescriptor)" in lease
assert "actual.size == UInt64(record.bytes)" in lease and "joined() == record.sha256" in lease
zip_writer = pkg.split("static func writeZip(", 1)[1].split("private static let crcTable", 1)[0]
assert zip_writer.count("case .verifiedMetadata(let metadata):") == 2
assert "metadata.stream(io: io)" in zip_writer and "metadata.stream(io: io, consume: write)" in zip_writer
assert "actual.digest == expectedDigest" in zip_writer
finish = backup.split("private func finish()", 1)[1].split("private static func zipFileURL", 1)[0]
assert "encoder.encode(payload)" not in finish
assert "writeMetadataFile(payload, to: metadataURL)" in finish
assert "source: .verifiedMetadata(metadata)" in finish
assert "attributes: [.posixPermissions: 0o700]" in backup
assert finish.index("writeMetadataFile(payload") < finish.index("attachments: payload.attachments.count") < finish.index("payload = Payload()") < finish.index("records: [BearyBackupPackage.FileRecord] = [metadata.record]")
assert "BearyBackupPackage.sha256(fileURL: staged.source)" in finish
assert finish.index("BearyBackupPackage.nativeCapacity") < finish.index("hasDiskSpace(forBytes: requiredBytes)") < finish.index("BearyBackupPackage.writeZip")
assert "NSFileWriteOutOfSpaceError" in finish and "ExportError.diskFull" in finish
for key in ("songs", "draftSongs"):
    assert f"case .{key}: return {key} != nil" in payload
    assert f"case .{key}: try writer.array({key} ?? [])" in payload
restore = backup.split("static func parseRestorePackage(", 1)[1].split("\n    }", 1)[0]
assert restore.count("JSONDecoder()") == 1 and restore.count("from: dataJSON") == 1
assert "decoder.decode(BearyBackupPackage.RestorePayload.self, from: dataJSON).value" in restore
envelope = pkg.split("struct RestorePayload: Decodable {", 1)[1].split("\n    }", 1)[0]
assert "value = try Payload(from: decoder)" in envelope and "JSONDecoder(" not in envelope
assert "static let formatVersion = 2" in pkg
assert "static let markedVersion = 3" in pkg
assert "let exportVersion = payload.writeVersion()" in finish
assert "payload.permitsVersion(manifest.formatVersion)" in backup

# Synthetic model only: large records and literal dictionary keys go into one
# JSON object, one item at a time, and the actual persisted bytes are hashed.
text = "synthetic 字 👩‍💻 é / \"literal\" \\ newline\n" * 300
rows = [{"id": f"fictional-{i}", "content": text + str(i)} for i in range(300)]
mapping = {"aCamelKey": "QURE", "a_camel_key": "QUJF", "鍵/\"": "U1lO"}
expected = {"diaries": rows, "collections": {"comment_image_data": mapping}, "drafts": []}
output = io.BytesIO()
largest = 0
def append(data):
    global largest
    largest = max(largest, len(data))
    output.write(data)
def value(v):
    append(json.dumps(v, ensure_ascii=False, separators=(",", ":"), sort_keys=True).encode())
def array(a):
    append(b"[")
    for index, item in enumerate(a):
        if index:
            append(b",")
        value(item)
    append(b"]")
def dictionary(d):
    append(b"{")
    for index, key in enumerate(sorted(d)):
        if index:
            append(b",")
        value(key)
        append(b":")
        value(d[key])
    append(b"}")
append(b'{"collections":{"comment_image_data":')
dictionary(mapping)
append(b'},"diaries":')
array(rows)
append(b',"drafts":[]}')
streamed = output.getvalue()
assert json.loads(streamed) == expected
assert largest * 10 < len(streamed)
manifest = {"files": [{"path": "data.json", "bytes": len(streamed), "sha256": hashlib.sha256(streamed).hexdigest()}]}
archive = io.BytesIO()
with zipfile.ZipFile(archive, "w", compression=zipfile.ZIP_STORED) as z:
    z.writestr("manifest.json", json.dumps(manifest))
    z.writestr("data.json", streamed)
with zipfile.ZipFile(io.BytesIO(archive.getvalue())) as z:
    actual = z.read("data.json")
    assert len(actual) == manifest["files"][0]["bytes"]
    assert hashlib.sha256(actual).hexdigest() == manifest["files"][0]["sha256"]
    assert json.loads(actual) == expected
print("v1 metadata stream source schema, bounded dispatch and synthetic manifest contract passed")
