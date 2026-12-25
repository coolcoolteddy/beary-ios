#!/usr/bin/env python3
"""Backup completion ownership and late result wiring; source only."""
from pathlib import Path
app = Path(__file__).resolve().parents[1] / "ios/App/App"
backup = (app / "BearyBackup.swift").read_text()
package = (app / "BearyBackupPackage.swift").read_text()
run = backup.split("func run(completion:", 1)[1].split("private func hasDiskSpace", 1)[0]
fetch = backup.split("private func fetchMissingMedia(", 1)[1].split("private static func downloadVideo", 1)[0]
assert "fetchMissingMedia { [self] in" in run and "completion(finish())" in run
assert "ioQueue.async { completion() }" in fetch and "group.notify(queue: ioQueue) { completion() }" in fetch
assert fetch.count("timeout: BearyExportVideoDownloader.resourceTimeout") == 2
assert fetch.count("group.enter()") == 1 and fetch.count("defer {") == 2
assert "receipt.resolve(fileURL) == .lateAfterMissing" in fetch
assert "let downloadDirectory = stagingDir" in fetch
assert "toDirectory: downloadDirectory" in fetch
assert fetch.count("discardLateExportVideo(at: fileURL, within: downloadDirectory)") == 2
cleanup = backup.split("private func cleanup()", 1)[1].split("private func nextPath", 1)[0]
assert "cleanupExportStagingDirectory(at: stagingDir)" in cleanup
assert "stagedFiles" not in cleanup and "hasPrefix" not in cleanup
downloader = backup.split("private static func downloadVideo", 1)[1].split("private func collectAttachments", 1)[0]
assert "toDirectory: directory" in downloader
assert "file.deletingLastPathComponent().standardizedFileURL.path == directory.standardizedFileURL.path" in package
assert "receipt.resolve(data)" in fetch and "receipt.resolve(nil)" in fetch
assert "completion = nil" in package and "timer = nil" in package
assert "deadline?.setEventHandler(handler: nil)" in package and "deadline?.cancel()" in package
assert "config.timeoutIntervalForResource = Self.resourceTimeout" in backup
print("backup builder lifetime contract passed")
