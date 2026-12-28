#!/usr/bin/env python3
"""Static contract + synthetic truth table for authorized vault artwork.

This does not simulate UIKit or authenticate; native device verification remains separate.
"""
import hashlib
import itertools
import json
import struct
import unittest
from pathlib import Path

root = Path(__file__).resolve().parents[1] / "ios/App/App"
vc = (root / "BearyArchivedViewController.swift").read_text(encoding="utf-8")
chrome = (root / "BearyChromePostRegistration.swift").read_text(encoding="utf-8")
gate = (root / "BearyDiaryVaultGate.swift").read_text(encoding="utf-8")
assets = root / "Assets.xcassets/beary_art_vault.imageset"


class Source(unittest.TestCase):
    def test_only_granted_route_creates_controller(self):
        entry = chrome.split("func presentArchived()", 1)[1].split("func presentFavorites()", 1)[0]
        self.assertLess(entry.index("requestArchiveList"), entry.index("guard let grant"))
        self.assertLess(entry.index("guard let grant"), entry.index("BearyArchivedViewController()"))
        self.assertLess(entry.index("vc.vaultScope = grant"), entry.index("self.present(vc"))
        self.assertIn("completion(granted && original.active && verifiedOwner?.active == true ? Grant(original) : nil)", gate)

    def check_load_proof(self, source):
        load = source.split("private func loadArchived()", 1)[1].split("private static func hasVerifiedNoArchive", 1)[0]
        self.assertLess(load.index("retireLoad()"), load.index("vaultScope?.openPage()"))
        self.assertLess(load.index("self.page === source"), load.index("let valid = source.snapshotCurrent"))
        self.assertIn("let loaded = BearyEntrySyncStore.loadAllEntries(accountId: accountId)", load)
        self.assertIn("?? BearyEntrySyncStore.loadReadableEntries(accountId: accountId)", load)
        self.assertIn("if loadFailed || !archived.isEmpty", load)
        self.assertIn("else if hadReadableArchive", load)
        self.assertIn("loadAllEntries(accountId: accountId, requireComplete: true)", load)
        self.assertIn("emptyReadConfirmed = !strict.contains(where: { $0.isArchived })", load)
        self.assertIn("emptyReadConfirmed = Self.hasVerifiedNoArchive(accountId: accountId)", load)
        self.assertIn("self.vaultEmptyReadConfirmed = valid && emptyReadConfirmed", load)
        self.assertLess(load.index("let emptyReadConfirmed: Bool"), load.index("DispatchQueue.main.async"))
        main = load.split("DispatchQueue.main.async", 1)[1]
        self.assertNotIn("loaded", main)
        self.assertNotIn("strict", main)
        self.assertNotIn("hadReadableArchive", main)

    def check_absence_proof(self, source):
        body = source.split("private static func hasVerifiedNoArchive", 1)[1].split("private func renderList()", 1)[0]
        self.assertEqual(body.count("try? FileManager.default.contentsOfDirectory"), 2)
        self.assertIn("atPath: live.deletingLastPathComponent().path) else { return false }", body)
        self.assertIn("BearyEntrySyncStore.directoryPrefix", body)
        self.assertIn("guard related.allSatisfy({ $0 == live.lastPathComponent }) else { return false }", body)
        self.assertIn("guard related.contains(live.lastPathComponent) else { return true }", body)
        self.assertIn("atPath: live.path) else { return false }", body)
        self.assertIn("return files.isEmpty", body)
        self.assertNotIn("fileExists", body)
        self.assertNotIn("fileNames", body)

    def test_source_current_and_load_result_gate(self):
        self.check_load_proof(vc)
        self.check_absence_proof(vc)

    def test_mutations_of_strict_proof_fail_source_contract(self):
        for old, new, check in [
            ("requireComplete: true", "requireComplete: false", self.check_load_proof),
            ("valid && emptyReadConfirmed", "emptyReadConfirmed", self.check_load_proof),
            ("emptyReadConfirmed = Self.hasVerifiedNoArchive(accountId: accountId)", "emptyReadConfirmed = true", self.check_load_proof),
            ("try? FileManager.default.contentsOfDirectory", "FileManager.default.fileNames", self.check_absence_proof),
            ("related.allSatisfy", "related.contains", self.check_absence_proof),
            ("return files.isEmpty", "return true", self.check_absence_proof),
        ]:
            changed = vc.replace(old, new, 1)
            self.assertNotEqual(changed, vc)
            with self.assertRaises(AssertionError):
                check(changed)

    def test_only_one_asset_call_and_exact_guard_for_all_synthetic_states(self):
        body = vc.split("private func refreshVaultIllustration()", 1)[1].split("private func buildConstraints()", 1)[0]
        expected = ("guard vaultEmptyReadConfirmed, !archivedLoading, !archivedLoadFailed,\n"
                    "              archivedEntries.isEmpty, vaultScope?.live == true,\n"
                    "              page?.snapshotCurrent == true else")
        self.assertIn(expected, body)
        self.assertLess(body.index("setVaultIllustration(nil)"), body.index("UIImage(named:"))
        self.assertEqual(vc.count('UIImage(named: "beary_art_vault"'), 1)
        # Map each source guard term to a synthetic field; evaluate the
        # conjunction from the actual code, not a duplicate guard function.
        terms = body.split("guard ", 1)[1].split(" else", 1)[0].split(",")
        field_by_term = {
            "vaultEmptyReadConfirmed": ("confirmed", True),
            "!archivedLoading": ("loading", False),
            "!archivedLoadFailed": ("failed", False),
            "archivedEntries.isEmpty": ("empty", True),
            "vaultScope?.live == true": ("grant", True),
            "page?.snapshotCurrent == true": ("current", True),
        }
        fields = ("confirmed", "loading", "failed", "empty", "grant", "current")
        accepted = []
        for states in itertools.product((False, True), repeat=len(fields)):
            state = dict(zip(fields, states))
            if all(state[field] == required for field, required in
                   (field_by_term[term.strip()] for term in terms)):
                accepted.append(states)
        self.assertEqual(accepted, [(True, False, False, True, True, True)])

        # Synthetic only: strict evidence is independent of recoverable display.
        # Missing (None) is unavailable; empty strict list is a successful read.
        cases = [
            # failed, archived, readable, strict archived flags, verified absence; eligible
            (False, [], True, [], False, True),
            (False, [], True, [False, False], False, True),
            (False, [], True, None, False, False),
            (False, [], True, [True], False, False),
            (False, [], False, None, True, True),
            (False, [], False, None, False, False),
            (True, [], False, None, True, False),
            (False, [True], True, [], False, False),
        ]
        for failed, archived, readable, strict, absence, expected_result in cases:
            confirmed = not failed and not archived and (
                (strict is not None and not any(strict)) if readable else absence)
            self.assertEqual(confirmed, expected_result)

    def test_verified_absence_synthetic_cases(self):
        live = "beary_entry_sync_-1"
        cases = [
            ([], None, True),
            ([live], [], True),
            (None, None, False),                 # parent unreadable
            ([live], None, False),                # live directory unreadable
            ([live], ["beary_sync_complete.json"], False),
            ([live], ["2026-12-28.json"], False),
            ([live], ["beary_sync_progress.json"], False),
            ([live + ".bak"], None, False),
            ([live + ".staging"], None, False),
            ([live + "_state.json"], None, False),
            (["beary_entry_sync_999"], None, False),  # legacy bucket
        ]
        for parent_listing, live_listing, expected_result in cases:
            if parent_listing is None:
                verified = False
            else:
                related = [n for n in parent_listing if n.startswith("beary_entry_sync_")]
                verified = all(n == live for n in related) and (
                    live not in related or live_listing == [])
            self.assertEqual(verified, expected_result)

    def test_retirement_clears_image_before_close_or_late_callback(self):
        retire = vc.split("private func retireLoad()", 1)[1].split("override func viewWillDisappear", 1)[0]
        for token in ("page?.invalidate()", "page = nil", "vaultEmptyReadConfirmed = false", "setVaultIllustration(nil)"):
            self.assertIn(token, retire)
        self.assertIn("retireLoad()", vc.split("override func viewWillDisappear", 1)[1].split("deinit", 1)[0])
        self.assertIn("retireLoad()", vc.split("private func closeTapped()", 1)[1].split("private func loadArchived()", 1)[0])
        self.assertIn("closeTapped()", vc.split("private func handleVaultWillResignActive()", 1)[1].split("private func retireLoad()", 1)[0])
        clear = vc.split("private func setVaultIllustration(", 1)[1].split("private func refreshVaultIllustration", 1)[0]
        self.assertLess(clear.index("vaultArtImage.image = image"), clear.index("guard changesSlot"))

    def test_existing_text_and_decoration_accessibility_layout(self):
        self.assertIn('NSLocalizedString("archived.empty.title", comment: "")', vc)
        self.assertIn('subtitle: nil, iconName: hasIllustration ? nil : "icon_archive"', vc)
        self.assertIn("actionTitle: nil, mood: .vault", vc)
        for name in ("vaultArtSlot", "vaultArtImage"):
            for property_name in ("isUserInteractionEnabled = false", "isAccessibilityElement = false", "accessibilityElementsHidden = true"):
                self.assertIn(f"{name}.{property_name}", vc)
        self.assertIn("emptyStateStack.spacing = BearySpace.lg", vc)
        self.assertIn("emptyStateStack.addArrangedSubview(emptyStateView)", vc)
        self.assertIn("vaultArtSlot.heightAnchor.constraint(equalToConstant: 56)", vc)
        self.assertIn("vaultArtImage.widthAnchor.constraint(equalToConstant: 72)", vc)
        self.assertIn("vaultArtImage.heightAnchor.constraint(equalToConstant: 72)", vc)
        self.assertIn("BearyStateView.upperThirdCenterYConstraint(for: emptyStateStack", vc)
        self.assertIn("registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitDisplayScale.self])", vc)
        self.assertIn(".withRenderingMode(.alwaysOriginal)", vc)

    def test_asset_catalog_exact_approved_bytes_and_scale(self):
        checksums = {
            "light@1x.png": "ac59f91f9f0e3d8bed811c3ce1512cd72a54c6c11414d77d309087c9ca042d70",
            "light@2x.png": "624ba74b9f0403338b180dbc001508b9ca3c1bd37ac131d39e8c073dd2ce7f90",
            "light@3x.png": "e313aeb3eef505733076cef1e7afa9ee8df919b3c8a07f4bc390475a26fcc5a4",
            "dark@1x.png": "3ecf9b64bd2105bf805c51a11c5dab1c32d7b67dd85fdf4cae129aa534ee08cd",
            "dark@2x.png": "51151c4c6b5afad5022a4dcbc3f8ea0355ad2fabd7cbc36b8868e91555bdb6eb",
            "dark@3x.png": "7bcb07a63919aa66ab454d3c0e6e57de565b32962a3ed914b7d2aad91ed2eb95",
        }
        images = json.loads((assets / "Contents.json").read_text(encoding="utf-8"))["images"]
        self.assertEqual(len(images), 6)
        for image in images:
            name = image["filename"]
            data = (assets / name).read_bytes()
            self.assertEqual(hashlib.sha256(data).hexdigest(), checksums[name])
            size = int(image["scale"][0]) * 72
            self.assertEqual(struct.unpack(">II", data[16:24]), (size, size))
            self.assertEqual(data[25], 6)  # PNG RGBA
            self.assertEqual(image["idiom"], "universal")
            self.assertEqual(image.get("appearances", []), [{"appearance": "luminosity", "value": "dark"}] if name.startswith("dark") else [])


if __name__ == "__main__":
    unittest.main()
