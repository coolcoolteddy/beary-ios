#!/usr/bin/env python3
"""Inspect production wiring and exercise synthetic ordering. No Apple runtime or diary files."""
from pathlib import Path
from hashlib import sha256
import re
import unittest

app = Path(__file__).resolve().parents[1] / "ios/App/App"


def read(file):
    return (app / ("Beary" + file + ".swift")).read_text(encoding="utf8")


class SourceContract(unittest.TestCase):
    def test_only_original_occurrences(self):
        source, engine = read("PDFSource"), read("PDFEngine")
        visit = source.split("func forEachEntry", 1)[1]
        self.assertLess(visit.index("SHA256.hash"), visit.index("decode(Entry.self"))
        self.assertLess(visit.index("entry.authorId == account"), visit.index("return Photo("))
        self.assertIn("isCanonicalPrivateMediaHash(key)", visit)
        self.assertIn("options.collection ? source.rows : source.rows.filter", engine)
        self.assertIn("privatePDFImage(photo)", engine)
        self.assertIn("throw PDFIssue.photo", engine)
        self.assertNotIn("BearyImageURLs", engine)
        self.assertNotIn("cachedImage", engine)
        loader = read("NativeImageLoading").split("func privatePDFImage(", 1)[1].split("\n    }", 1)[0]
        proof = read("ProfilePhotoItem").split("func admitsPDFImage(", 1)[1].split("\n    }", 1)[0]
        self.assertIn("guard ticketCurrent else { return false }", proof)
        self.assertIn("if account == BearyGuestLANIdentity.accountId", proof)
        self.assertIn("return loaderAccount == nil || loaderAccount == account", proof)
        self.assertIn("return account > 0 && loaderAccount == account", proof)
        self.assertIn("SessionManager.shared.isConfirmedLocalGuest", read("ProfilePhotosViewControllerPermissions"))
        for required in ("BearyProfilePhotoProof.admitsPDFImage(", "account: photo.account",
                         "loaderAccount: currentAccountId", "ticketCurrent: photo.current()", "withLocalMutation",
                         "privateVerifiedLocalMediaData(rawHash: photo.hash", "sha256Hex(bytes) == photo.hash"):
            self.assertIn(required, loader)
        for denied in ("memoryKey", "URL(", "loadImageData", "storeMemory", "delete", "removeItem"):
            self.assertNotIn(denied, loader)
        cloud = read("CloudKitSync")
        self.assertIn("localMediaCandidates(forKey: rawHash, createDirectories: false)", cloud)
        self.assertIn("key.utf8.count == 64", cloud)

    def test_real_offline_fixture_owner(self):
        screenshot = read("ScreenshotSeed")
        seed = screenshot.split("static func seedAll()", 1)[1]
        api = read("APIAccount")
        session = (app / "SessionManager.swift").read_text(encoding="utf8")
        request = read("APIRequest")
        # The synthetic success branch explicitly cannot prove a token.
        proof = api.split("func confirmedCredential(", 1)[1].split("var canResolveAuthenticatedUser", 1)[0]
        self.assertIn("guard !usesScreenshotSeed", proof)
        applied = session.split("private func applyRefreshMeResult(", 1)[1]
        self.assertIn("self.restoredLocalProfileBinding = nil", applied)
        offline = request.split("func performIsolated(", 1)[1].split("guard var url", 1)[0]
        self.assertIn("completion(nil, 0, URLError(.notConnectedToInternet))", offline)
        # PDF launch must exit before generic screenshot credentials or /me.
        launch = screenshot.split("static func prepareIfNeeded()", 1)[1].split("seedAll()", 1)[0]
        self.assertRegex(launch, r"if isPDFNativeProbe \{\s*BearyDevPreviewState.screenshotSeedMeJSON = nil\s*return\s*\}")
        self.assertNotIn("refreshMe {", launch)
        self.assertIn("entry.authorId = SessionManager.localAccountId", screenshot)
        primary = screenshot.split("private static func installPDFNativePrimary(", 1)[1].split("static func seedAll()", 1)[0]
        self.assertIn("restoreCachedUserFromVault()", seed)
        self.assertIn("awaitPDFNativeAuthority(chrome: chrome)", screenshot)
        activation = screenshot.split("private static func awaitPDFNativeAuthority(", 1)[1].split("private static func installPDFNativePrimary(", 1)[0]
        self.assertIn("BearyAppLockManager.privateReadsActivated", activation)
        self.assertLess(activation.index("session.handoffLocalOwner() == SessionManager.localAccountId"), activation.index("capturePrivateRead(on: window"))
        self.assertLess(activation.index("capturePrivateRead(on: window"), activation.index("BearyDiaryLock.MutationIdentity()"))
        self.assertLess(activation.rindex("pdfAuthorityObservers.removeAll()"), activation.index("installPDFNativePrimary(chrome: chrome, owner: owner, permit: permit)"))
        self.assertLess(primary.index("handoffLocalOwner() == SessionManager.localAccountId"), primary.index("runDiaryDiskWriteResult"))
        self.assertLess(primary.index("saveDay(accountId:"), primary.index("strictReceiptEntries"))
        self.assertLess(primary.index("strictReceiptEntries"), primary.index('return "ready"'))
        for required in ("marker.entryCount >= ids.count", "faceLocked == 1", "archived == 1",
                         "deviceOnly == true", "authorId == peerUserId",
                         "privateVerifiedLocalMediaData", "owner.active", "target-not-fixture"):
            self.assertIn(required, primary)
        self.assertNotIn("BearyTimelineCache.save(", primary)
        self.assertIn("session.isConfirmedLocalGuest", activation)
        self.assertIn("session.currentSessionToken() == nil", activation)
        self.assertIn("owner.accountId == SessionManager.localAccountId", activation)
        self.assertIn("SessionManager.shared.isConfirmedLocalGuest", primary)
        self.assertNotIn("seedToken", activation + primary)
        ui = (app.parent / "BearyScreenshotTests/BearyScreenshotTests.swift").read_text(encoding="utf8")
        test = ui.split("func testPDFNativeOrdinaryRenderAndFileExport()", 1)[1]
        self.assertLess(test.index("pdf62.native.seed.ready"), test.index('settings.tap()'))
        self.assertIn('app.buttons["pdf62.native.today.settings"]', test)
        self.assertIn('XCTAssertEqual(settings.label, "Settings")', test)
        self.assertLess(test.index('guard env["SIMULATOR_UDID"]'), test.index("try enablePDFNativeReduceMotion()"))
        self.assertLess(test.index("try enablePDFNativeReduceMotion()"), test.index("let app = launch("))
        self.assertLess(test.index('motionSnapshot.hasSuffix(" reduceMotion=true uiAnimations=false")'), test.index("settings.tap()"))
        self.assertIn("String(UIAccessibility.isReduceMotionEnabled)", primary)
        self.assertIn("String(UIView.areAnimationsEnabled)", primary)
        preparation = screenshot.split("static func prepareIfNeeded()", 1)[1].split("static func applyIfNeeded(", 1)[0]
        self.assertLess(preparation.index("BearyDevPreviewState.networkSimulation = .offline"),
                        preparation.index("UIView.setAnimationsEnabled(false)"))
        # The annual simulator gate is separate and precedes offline setup.
        offline = preparation.split("BearyDevPreviewState.networkSimulation = .offline", 1)[1]
        fixture = offline.split("#if targetEnvironment(simulator)", 1)[1].split("#endif", 1)[0]
        for token in ("if isPDFNativeProbe && UIAccessibility.isReduceMotionEnabled", "UIView.setAnimationsEnabled(false)"):
            self.assertIn(token, fixture)
        self.assertEqual(screenshot.count("UIView.setAnimationsEnabled(false)"), 1)
        scene = (app / "SceneDelegate.swift").read_text(encoding="utf8")
        self.assertLess(scene.index("BearyScreenshotSeed.prepareIfNeeded()"),
                        scene.index("BearyChromeViewController()"))
        reduce = ui.split("private func enablePDFNativeReduceMotion()", 1)[1].split("func testPDFNativeOrdinaryRenderAndFileExport()", 1)[0]
        for token in ('XCUIApplication(bundleIdentifier: "com.apple.Preferences")', 'tapRow("Accessibility")',
                      'tapRow("Motion")', 'preferences.switches["Reduce Motion"]',
                      'if initial == "0"', 'frame.width > 100', 'hit.tap()',
                      'XCTWaiter.wait(for: [enabled], timeout: 8)', 'reverted.isInverted = true',
                      'XCTWaiter.wait(for: [reverted], timeout: 1)',
                      'XCTAssertEqual(reduce.value as? String, "1"'):
            self.assertIn(token, reduce)
        self.assertEqual(reduce.count('hit.tap()'), 1)
        self.assertNotIn('reduce.tap()', reduce)
        self.assertLess(reduce.index('hit.tap()'), reduce.index('XCTWaiter.wait(for: [enabled]'))
        self.assertLess(reduce.index('XCTWaiter.wait(for: [enabled]'), reduce.index('XCTWaiter.wait(for: [reverted]'))
        self.assertLess(primary.index('guard status == "ready"'), primary.index("chrome.showPage(.today)"))
        self.assertNotIn("chrome.ensureTimelineVC().reloadTimeline()", primary)
        self.assertNotIn("chrome.presentSettings()", primary)
        self.assertIn("layer.animationKeys()", primary)
        self.assertNotIn("removeAllAnimations()", primary)
        # Production signed-in handoff remains token-bound, never the fixture flag.
        handoff = session.split("func handoffLocalOwner()", 1)[1].split("private func expireCloudSession", 1)[0]
        self.assertIn("restoredLocalProfileBinding?.token == token", handoff)
        self.assertNotIn("usesScreenshotSeed", handoff)
        self.assertNotIn("isPDFNativeProbe", handoff)

    def test_workflow_bounds_prelaunch_and_keeps_native_gate(self):
        workflow = (app.parents[2] / ".depot/workflows/ios.yml").read_text(encoding="utf8")
        target = workflow.split("name: Run targeted PDF native acceptance", 1)[1]
        self.assertIn("timeout-minutes: 18", target)
        self.assertIn('bounded 120 xcrun simctl bootstatus "$PDF_DEVICE" -b', target)
        self.assertIn('arch=$(uname -m)', target)
        self.assertIn("bounded 420 xcodebuild", target)
        self.assertIn("bounded 360 xcodebuild -test-timeouts-enabled YES", target)
        self.assertIn("testPDFNativeOrdinaryRenderAndFileExport", target)
        self.assertIn('d["passedTests"] == 1 and d["failedTests"] == 0 and d["skippedTests"] == 0', target)

    def test_isolated_system_copy_control_cannot_satisfy_real_delivery(self):
        seed = read("ScreenshotSeed")
        control = seed.split("#if DEBUG && targetEnvironment(simulator)\nimport CryptoKit", 1)[1]
        for token in ("UIGraphicsPDFRenderer", "UIActivityItemsConfiguration(itemProviders:",
                      "registerDataRepresentation", "UTType.pdf.identifier", "destination == .copyToPasteboard",
                      "board.changeCount != before", "board.changeCount == revision",
                      "loadDataRepresentation", "bytes.count == expectedSize",
                      "SHA256.hash(data: bytes) == digest", "PDFDocument(data: bytes)"):
            self.assertIn(token, control)
        for token in ("PDFLease", "probeRetired", "probeStage", "result.bytes", "setData(",
                      "setItems(", "board.items =", "board.itemProviders =", "PDFNATIVEFIRST"):
            self.assertNotIn(token, control)
        test = (app.parent / "BearyScreenshotTests/BearyScreenshotTests.swift").read_text(encoding="utf8")
        cursor = 0
        for token in ('save.tap()', 'hosts.filter { $0.state == .runningForeground }', 'row.tap(); break', 'guard saveHost.state == .runningForeground, localNavigation(saveHost)',
                      'saveAction.tap()', 'proof("|retired|file-saved"', 'share.tap()', 'copyID', 'close.tap()', 'proof("|retired"'):
            cursor = test.index(token, cursor) + len(token)
        self.assertNotIn("controlCopy.tap()", test)
        self.assertNotIn("copy.tap()", test)
        self.assertIn('foregroundHosts().first { host in', test)
        self.assertIn('guard localNavigation(host) else { return false }', test)
        self.assertIn('return button.exists && button.isHittable', test)
        self.assertIn('candidateSave.exists && candidateSave.isHittable ? candidateSave : nil', test)
        self.assertIn('if localNavigation(host) { continue }', test)
        self.assertIn('host.cells.containing(.staticText, identifier: local)', test)
        self.assertIn('saveHost.buttons["Save"].firstMatch', test)

    def test_selected_sheet_only(self):
        view = read("PDFStudio")
        for denied in ("DispatchQueue.main.sync", "NSItemProvider", "registerDataRepresentation"):
            self.assertNotIn(denied, view)
        for required in ("handoffLocalOwner() == account", "capturePrivateRead(on:window",
                         "permit.isCurrent", "ticket.isCurrent", "gate.active === self",
                         "self.sheet === activityViewController", "activityType != nil, activityType != .copyToPasteboard, Thread.isMainThread",
                         "root.presentingViewController?.presentedViewController === root",
                         "self.delivery.take()", "lease.delivery.revoke()", "coordinator.finish()",
                         "share?.finish()", "gate.retire()", "defer { pending = nil }"):
            self.assertIn(required, view)
        handoff = view.split("itemForActivityType activityType:", 1)[1].split("private struct Activity62", 1)[0]
        self.assertNotIn("await ", handoff)
        self.assertNotIn(".async", handoff)
        self.assertEqual(handoff.count("self.allowed?() == true"), 2)


    def test_public_blank_placeholder_cannot_satisfy_selected_copy(self):
        import base64
        view = read("PDFStudio")
        placeholder_method = view.split("func activityViewControllerPlaceholderItem(", 1)[1].split("nonisolated func activityViewController(", 1)[0]
        encoded = re.search(r'let placeholder = "([A-Za-z0-9+/=]+)"', placeholder_method).group(1)
        blank = base64.b64decode(encoded, validate=True)
        self.assertTrue(blank.startswith(b"%PDF-1.4\n"))
        self.assertTrue(blank.endswith(b"%%EOF\n"))
        self.assertIn(b"/Count 1", blank)
        self.assertIn(b"/Length 0", blank)
        offset = int(re.search(rb"startxref\n(\d+)", blank).group(1))
        self.assertEqual(blank[offset:offset+4], b"xref")
        for i, offset in enumerate(re.findall(rb"(\d{10}) 00000 n ", blank), 1):
            self.assertTrue(blank[int(offset):].startswith(f"{i} 0 obj".encode()))
        for forbidden in ("delivery", "gate", "source", "PDFNATIVEFIRST", "PDFNATIVESECOND"):
            # Comments aside, the placeholder has no access to any diary state.
            self.assertNotIn(forbidden, placeholder_method.split("let placeholder =", 1)[1])
        self.assertNotIn(b"PDFNATIVEFIRST", blank)
        self.assertNotIn(b"PDFNATIVESECOND", blank)
        self.assertIn("SHA256.hash(data: bytes) == digest", view)
        self.assertIn('text.contains("PDFNATIVEFIRST"), text.contains("PDFNATIVESECOND")', view)
        self.assertIn('let label = self.probingRetirement ? "retire-check"', view)
        self.assertIn('self.recordCallback(label + (returned ? "-returned" : "-denied"))', view)
        self.assertIn('recordCallback(completed && destination == .copyToPasteboard ? "copy-complete"', view)

    def test_independent_native_file_export_uses_explicit_revocable_snapshot(self):
        view = read("PDFStudio")
        saver = view.split("private final class PDFSaveLease", 1)[1].split("// UIKit asks for placeholders", 1)[0]
        for required in ("retired = true; pending = nil", "guard !retired else { return nil }",
                         "return pending", "active(), gate.check(), sourceCurrent()",
                         "FileWrapper(regularFileWithContents: bytes)", "configuration.contentType == .pdf",
                         "throw CocoaError(.fileReadUnknown)"):
            self.assertIn(required, saver)
        self.assertEqual(saver.count("active(), gate.check(), sourceCurrent()"), 4)
        for denied in ("UIPasteboard", "NSItemProvider", "temporaryDirectory", "Data(contentsOf:", ".write(to:"):
            self.assertNotIn(denied, saver)
        action = view.split("Button(Copy62.save)", 1)[1].split("Button(Copy62.share)", 1)[0]
        for required in ("gate.valid(), gate.check()", "source.current()", "result.options == options",
                         "document != nil", "share == nil", "!fileExportPresented", "PDFSaveLease(bytes: result.bytes",
                         "fileDocument = PDFSaveDocument(lease: lease)", "fileExportPresented = true"):
            self.assertIn(required, action)
        self.assertIn(".fileExporter(isPresented: $fileExportPresented, document: fileDocument", view)
        self.assertIn("gate.activeFile === lease, fileDocument?.lease === lease", view)
        self.assertIn("activeFile?.finish()", view)
        self.assertIn("if !visible { fileDocument?.lease.finish() }", view)
        self.assertIn("fileDocument?.lease.finish()\n            fileExportPresented = false", view)
        for required in ('activity.excludedActivityTypes = [.copyToPasteboard]', 'activityType != .copyToPasteboard',
                         'itemForActivityType: .mail) == nil', 'case .success(let url) = result',
                         'gate.probeRetired = (try? lease.wrapper()) == nil', 'lease.readSavedFixture(url)',
                         'url.lastPathComponent == filename', 'PDFGate.readProviderFile(url, expectedSize: expectedSize)',
                         'SHA256.hash(data: bytes) == expectedDigest', 'saved.pageCount == document?.pageCount',
                         'nativeProbe(document: saved', 'gate.probeStage = "file-saved"'):
            self.assertIn(required, view)

    def test_pdf_copy_completion_survives_dismantle(self):
        view = read("PDFStudio")
        activity = view.split("private struct Activity62", 1)[1].split("struct Viewer62", 1)[0]
        self.assertNotIn("completionWithItemsHandler = nil", activity)
        self.assertIn("[lease, weak activity, failed]", activity)
        self.assertLess(activity.index("lease.delivery.revoke()"), activity.index("Task { @MainActor [activity]"))
        self.assertIn("coordinator.probeFinished(controller)", activity)
        for required in ("gate.probeID == probeID", "guard let completed", "guard completed",
                         "destination == .copyToPasteboard", "revision != pending.before",
                         "let providers = board.itemProviders",
                         "SHA256.hash(data: bytes) == digest", "PDFDocument(data: bytes)",
                         'text.contains("PDFNATIVEFIRST"), text.contains("PDFNATIVESECOND")'):
            self.assertIn(required, view)


    def test_empty_copy_is_bounded_and_nonempty_revision_is_pinned(self):
        view = read("PDFStudio")
        body = view.split("func probeReadCopy()", 1)[1].split('probeStage = "checking-copy"', 1)[0]
        self.assertIn("deadline: ContinuousClock.now + .seconds(5)", view)
        cursor = 0
        for token in ("probePending = nil", "pending.operation == probeID, probeRetired, check(), valid()",
                      "ContinuousClock.now < pending.deadline",
                      "let revision = board.changeCount", "pinned != revision",
                      "revision != pending.before", "let providers = board.itemProviders",
                      "guard board.changeCount == revision",
                      "if count == 0 && providers.isEmpty && pending.pinned == nil",
                      "probePending = pending", "return", "count > 0, count == providers.count",
                      "guard !candidates.isEmpty", "if pending.pinned == nil", "pending.pinned = revision",
                      "probePending = pending", "return"):
            cursor = body.index(token, cursor) + len(token)
        self.assertEqual(body.count("probePending = pending"), 3)
        self.assertNotIn("pending.deadline =", body)

    def test_system_copy_checks_all_items_at_one_revision(self):
        view = read("PDFStudio")
        probe = view.split("func probeReadCopy()", 1)[1].split("#endif", 1)[0]
        for term in ("let count = board.numberOfItems", "count > 0, count == providers.count",
                     "for (index, types) in groups.enumerated()", "for type in Set(types)",
                     "guard !candidates.isEmpty", "for (index, type) in candidates",
                     "guard self.verifyCopy(bytes", "bytes.count == expectedSize",
                     "provider.loadDataRepresentation(forTypeIdentifier: type)",
                     "probeID == operation, probeRetired, check(), valid()",
                     "UIPasteboard.general.changeCount == revision", "let digest = pending.digest"):
            self.assertIn(term, probe)
        self.assertNotIn("Data(contentsOf:", probe)
        self.assertIn("provider.loadFileRepresentation(forTypeIdentifier: type)", probe)
        for term in ("PDFGate.readProviderFile(url, expectedSize: expectedSize)", "url.isFileURL",
                     "Darwin.lstat(path, &entry)", "O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC",
                     "entry.st_size == Int64(expectedSize)", "info.st_dev == entry.st_dev",
                     "info.st_ino == entry.st_ino", "min(64 * 1024, expectedSize - bytes.count)",
                     "try input.read(upToCount: limit)", "defer { try? input.close() }"):
            self.assertIn(term, probe)
        self.assertEqual(probe.count("mode_t(S_IFREG)"), 2)
        self.assertEqual(probe.count("Darwin.fstat(fd, &info)"), 2)
        for term in ("providers.first", "board.data(", "board.url", "board.string", "delivery.take()", "result.bytes"):
            self.assertNotIn(term, probe)
        self.assertEqual(probe.count('probeStage = "delivered"'), 1)

    def test_delivery_rechecks_authority_after_all_copy_verification(self):
        probe = read("PDFStudio").split("guard self.verifyCopy(", 1)[1]
        before_delivery = probe.split('self.probeStage = "delivered"', 1)[0]
        self.assertEqual(before_delivery.strip().splitlines()[-2:], [
            "            guard self.probeID == operation, self.probeRetired, self.check(), self.valid() else { return }",
            '            guard board.changeCount == revision else { self.probeStage = "copy-replaced"; return }',
        ])

    def test_failure_requires_current_presentation_and_source(self):
        view = read("PDFStudio")
        gate = view.split("var canReportFailure: Bool", 1)[1].split("func finish()", 1)[0]
        for term in ("gate.active === self", "gate.check()", "gate.valid()", "allowed?() == true"):
            self.assertIn(term, gate)
        self.assertIn("options == requested && document != nil && source.current()", view)
        self.assertIn("guard share === lease else { return }", view)
        self.assertIn("!= .userCancelled, lease.canReportFailure", view)
        self.assertIn("else if !gate.probeRetired", view)
        self.assertIn('gate.probeStage = "missing-retirement-evidence"', view)


class SyntheticOrdering(unittest.TestCase):
    def test_late_error_and_receipt_are_separate(self):
        for event in ("new share", "cancel", "owner", "clear", "revision", "dismantle", "current"):
            with self.subTest(event=event):
                lease = object()
                current = object() if event == "new share" else lease
                active = None if event in ("cancel", "dismantle") else current
                valid = event not in ("owner", "clear", "revision")
                self.assertEqual(current is lease and active is lease and valid, event == "current")
                prior_denial = event == "dismantle"
                self.assertEqual(current is lease and prior_denial, event == "dismantle")

    def test_copy_metadata_duplicates_conflicts_and_stale_reads(self):
        expected = b"synthetic-pdf"
        other = b"synthetic-zzz"
        def verified(groups, operation=1, revision=5):
            found = False
            for group in groups:
                if not group:
                    return False
                for kind, payload in group.items():
                    if kind == "plain-text":
                        continue
                    if kind not in ("pdf", "data") or payload is None:
                        return False
                    if operation != 1 or revision != 5 or len(payload) != len(expected):
                        return False
                    if sha256(payload).digest() != sha256(expected).digest():
                        return False
                    found = True
            return found
        meta = {"plain-text": None}
        pdf = {"pdf": expected}
        self.assertTrue(verified([meta, pdf, {"data": expected, "pdf": expected}]))
        for groups in ([], [meta], [{}], [pdf, {"file-url": None}], [pdf, {"pdf": None}],
                       [pdf, {"pdf": other}], [{"data": other}, pdf], [{"pdf": expected, "data": other}],
                       [pdf, {"data": expected[:-1]}]):
            self.assertFalse(verified(groups))
        self.assertFalse(verified([pdf], operation=2))
        self.assertFalse(verified([pdf], revision=6))

    def test_old_and_wrong_sheet(self):
        for event in ("cancel", "dismiss", "finish", "new sheet", "owner ABA", "lock ABA",
                      "settings ABA", "clear", "logout", "scene replacement", "row lock", "none"):
            with self.subTest(event=event):
                original = object()
                current = original if event == "none" else object()
                pending = [b"synthetic"]

                def take(sheet, destination):
                    if sheet is original and destination and current is original and pending:
                        return pending.pop()

                self.assertIsNone(take(object(), True))
                self.assertIsNone(take(original, False))
                self.assertEqual(take(original, True), b"synthetic" if event == "none" else None)
                self.assertIsNone(take(original, True))

    def test_single_collection_and_bad_media(self):
        photo = b"synthetic ordinary photo"
        key = sha256(photo).hexdigest()
        private = {key: photo}
        legacy = {"shared": b"another owner's image"}

        def resolve(raw, owner):
            if owner != 7 or not re.fullmatch("[0-9a-f]{64}", raw):
                return None
            data = private.get(raw)
            if data and sha256(data).hexdigest() == raw:
                return data

        rows = [(7, False, key), (7, True, "shared"), (7, False, key)]
        eligible = [r for r in rows if r[:2] == (7, False)]
        for selected in (eligible[:1], eligible):
            self.assertEqual([resolve(r[2], r[0]) for r in selected], [photo] * len(selected))
        for raw in (*legacy, key.upper(), key + "_t", "https://invalid/" + key, "0" * 64):
            self.assertIsNone(resolve(raw, 7))
        self.assertIsNone(resolve(key, 8))
        private[key] = b"corrupt"
        self.assertIsNone(resolve(key, 7))


if __name__ == "__main__":
    unittest.main()
