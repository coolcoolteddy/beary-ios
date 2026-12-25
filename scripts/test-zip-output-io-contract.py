#!/usr/bin/env python3
"""Shared export output receipt only; native synthetic I/O fixtures in BackupPackageTests."""
from pathlib import Path
root = Path(__file__).resolve().parents[1] / "ios/App/App"
package = (root / "BearyBackupPackage.swift").read_text()
markdown = (root / "BearyMarkdownExport.swift").read_text()
backup = (root / "BearyBackup.swift").read_text()
writer = package.split("static func writeZip(", 1)[1].split("private static let crcTable",1)[0]
stream = package.split("private static func streamZipFile(",1)[1].split("private static func dosDateTime",1)[0]
assert "O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW" in writer
assert "Darwin.lstat(zipURL.path" in writer
assert "try io.write(out, data)" in writer
assert "copied == sourceFingerprint" in writer
assert writer.index("guard write(end)") < writer.index("try io.syncOutput(out)") < writer.index("try io.closeOutput(out)") < writer.index("actual.digest == expectedDigest") < writer.index("Darwin.link(staging.path, zipURL.path)")
assert "removeItem(at: staging)" in writer and "removeItem(at: zipURL)" not in writer
assert "try io.read(input" in stream and "try io.closeInput(input)" in stream
assert "O_RDONLY | O_NOFOLLOW | O_NONBLOCK" in stream and "Darwin.fstat(fd" in stream
assert "endInfo.st_size == info.st_size" in stream and "size == UInt64(info.st_size)" in stream
assert "maximumBytes: UInt64 = UInt64(UInt32.max)" in stream
assert "next <= maximumBytes" in stream
assert "streamZipFile(staging, io: io, maximumBytes: archiveBytes)" in writer
assert "actual.size == archiveBytes" in writer
assert "classicStoredZipArchiveBytes(" in writer and "offset == archiveBytes" in writer
assert "guard !overflow, next <= UInt64(UInt32.max)" not in writer
assert "BearyBackupPackage.writeZip(files: files, to: zipURL)" in markdown and "func writeZip(" not in markdown
assert "BearyBackupPackage.writeZip(files: zipFiles, to: zipURL)" in backup
for source in (markdown, backup):
    guard = source.split("guard BearyBackupPackage.writeZip(",1)[1].split("cleanup()",1)[0]
    assert "removeItem(at: zipURL)" not in guard
print("verified shared ZIP output I/O source contract passed")
