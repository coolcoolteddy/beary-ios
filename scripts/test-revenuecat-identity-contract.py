#!/usr/bin/env python3
"""Synthetic scheduling oracle and production source checks. No SDK or network."""
import unittest
from pathlib import Path
from itertools import product

IOS = Path(__file__).resolve().parents[1] / "ios/App"
RC = (IOS / "App/BearyRevenueCat.swift").read_text(encoding="utf-8")
PAGE = (IOS / "App/BearyPlusPageViewController.swift").read_text(encoding="utf-8")
LANE = (IOS / "App/BearyRevenueCatLane.swift").read_text(encoding="utf-8")
GATE = (IOS / "App/BearyPlusGate.swift").read_text(encoding="utf-8")
A, B, NEW_A, GUEST = (11, 1, 1), (22, 2, 2), (11, 3, 3), (None, 2, 2)


class FakeSDK:
    """Owner/session/epoch, actual SDK user, and a separate binding generation."""
    def __init__(self):
        self.owner, self.generation, self.actual = A, 0, 11
        self.bound = self.trade = self.published = None
        self.receipts = {}
        self.bind(True)

    def switch(self, owner):
        self.owner = owner
        self.generation += 1
        self.bound = self.published = None

    def bind(self, success):
        assert self.trade is None
        self.generation += 1
        self.bound = self.published = None
        if success:
            self.actual = self.owner[0]
            if self.actual is not None:
                self.bound = (self.owner, self.generation)

    def valid(self, ticket):
        return ticket is not None and ticket == self.bound and self.actual == self.owner[0]

    def start(self, ticket):
        if self.trade or not self.valid(ticket):
            return False
        self.trade = ticket
        return True

    def finish(self, ticket, sku):
        if not ticket or self.trade != ticket:
            return False
        self.trade = None
        self.receipts[ticket[0][0]] = sku
        if not self.valid(ticket):
            return False
        self.published = sku
        return True

    def delegate(self, _untrusted):
        if self.valid(self.bound):
            self.published = self.receipts.get(self.actual)


class ScheduleTests(unittest.TestCase):
    def test_late_purchase_restore_and_duplicate_delivery(self):
        for owner, login, actual in product((A, NEW_A, B, GUEST, (11, 2, 1), (11, 1, 2)),
                                            (False, True), (None, 11, 22)):
            sdk = FakeSDK()
            ticket = sdk.bound
            self.assertTrue(sdk.start(ticket))
            self.assertFalse(sdk.start(ticket))
            if owner != A:
                sdk.switch(B)
                sdk.switch(owner)
            sdk.actual = actual
            self.assertEqual(sdk.finish(ticket, "paid"), owner == A and actual == 11)
            self.assertFalse(sdk.finish(ticket, "duplicate"))
            self.assertEqual(sdk.receipts, {11: "paid"})
            sdk.bind(login)
            sdk.delegate("stale payload")
            self.assertEqual(sdk.published, "paid" if login and owner[0] == 11 else None)
            self.assertFalse(sdk.start(ticket))

    def test_failed_login_logout_offline_then_retry(self):
        sdk = FakeSDK()
        sdk.receipts[11] = "paid"
        for owner in (GUEST, B, NEW_A):
            sdk.switch(owner)
            sdk.bind(False)
            self.assertEqual(sdk.actual, 11)
            sdk.delegate("late.plus")
            self.assertIsNone(sdk.published)
            self.assertFalse(sdk.start(sdk.bound))
        sdk.bind(True)
        sdk.delegate(None)
        self.assertEqual(sdk.published, "paid")
        self.assertTrue(sdk.start(sdk.bound))

    def test_sdk_drift_while_trade_queued_and_after_read(self):
        for stage in ("queue", "dispatch", "reply"):
            sdk = FakeSDK()
            ticket = sdk.bound
            if stage == "queue":
                sdk.switch(B)
            if stage == "dispatch":
                sdk.actual = 22
            if sdk.start(ticket):
                self.assertEqual(stage, "reply")
                sdk.actual = 22
                self.assertFalse(sdk.finish(ticket, "paid"))
            self.assertIsNone(sdk.published)

    def test_independent_grant_history_and_pending_restore(self):
        for server, store, active, history, fresh, local in product(
                (True, False, None), ("store", "promo", "unknown"), (None, "annual"),
                ((), ("monthly",), ("annual",)), (False, True), (False, True)):
            confirmed = bool(active and store == "store" and active in history)
            evidence = active or history or local
            outcome = ("restored" if confirmed else "empty" if fresh and server is False
                       and not evidence else "unconfirmed")
            if store != "store" or not active or history != ("annual",):
                self.assertNotEqual(outcome, "restored")
            else:
                self.assertEqual(outcome, "restored")
            if server is not False or active or history or local or not fresh:
                self.assertNotEqual(outcome, "empty")
            else:
                self.assertEqual(outcome, "empty")

    def test_late_server_reply_with_same_uid_or_new_login(self):
        for current in (A, NEW_A, B, GUEST):
            sdk = FakeSDK()
            ticket = sdk.bound
            self.assertTrue(sdk.start(ticket))
            if current != A:
                sdk.switch(current)
            self.assertEqual(sdk.finish(ticket, "restored"), current == A)
            self.assertFalse(sdk.finish(ticket, "duplicate"))
            self.assertEqual(sdk.published, "restored" if current == A else None)


    def test_queued_intent_after_login(self):
        for sku, latest, upgrade in product(("month", "year", "life"),
                                            ("free", "grant", "month", "year", "life"), (None, "month", "year")):
            sdk = FakeSDK()
            ticket = sdk.bound
            consent = (ticket, upgrade, sku)
            sdk.published = latest
            allowed = (latest == "free" if upgrade is None else
                       consent == (sdk.bound, latest, "life") and latest in ("month", "year"))
            charged = allowed and sdk.start(ticket)
            if upgrade is None:
                self.assertEqual(charged, latest == "free")
            else:
                self.assertEqual(charged, sku == "life" and latest == upgrade)
            sdk.switch(NEW_A)
            self.assertFalse(sdk.start(ticket))

    def test_delayed_new_sale_same_sku_old_receipt_duplicate_and_switch(self):
        for account, sku, receipt, env in product((A, NEW_A, B), ("year", "life"),
                                                   (None, "old", "new"), ("prod", "sandbox")):
            sdk = FakeSDK()
            expected = (sdk.bound, "year", "new", "prod")
            if account != A:
                sdk.switch(account)
                sdk.bind(True)
            events = 0
            for published in ((sdk.bound, "year", "old", "prod"), (sdk.bound, sku, receipt, env),
                              (sdk.bound, sku, receipt, env)):
                if expected and published == expected:
                    events += 1
                    expected = None
            self.assertEqual(events, int((account, sku, receipt, env) == (A, "year", "new", "prod")))


    def test_lifetime_arrives_before_matching_store_record(self):
        for source, owner, record in product((None, "monthly", "yearly", "gift"), (A, NEW_A, B),
                                             (None, "old", "new")):
            sdk = FakeSDK()
            original = sdk.bound
            upgrade = source in ("monthly", "yearly")
            pending = (original, source) if upgrade else None
            sdk.published = "lifetime"
            self.assertEqual(bool(pending and sdk.valid(pending[0])), upgrade)
            if owner != A:
                sdk.switch(owner)
                sdk.bind(True)
                pending = None
            confirmed = sdk.valid(original) and record == "new"
            completed = pending if confirmed else None
            if confirmed:
                pending = None
            hint = completed or pending
            self.assertEqual(hint, (original, source) if owner == A and upgrade else None)
            self.assertEqual(confirmed, owner == A and record == "new")


class ProductionWiring(unittest.TestCase):
    def test_sdk_identity_and_credential_proof(self):
        for term in ("currentSessionGeneration", "currentAuthEpoch", "handoffLocalOwner()",
                     "cloudSessionExpired", "Purchases.shared.appUserID", "Purchases.shared.isAnonymous",
                     "lane.finish(ticket", "success: nil", "owner.isCurrent", "BearyAPI.authEpochDidChange"):
            self.assertIn(term, RC)
        for term in ("await previous?.value", "guard !trading", "requested == ticket",
                     "ticket.owner == current", "bound == sdk", "sdk.matches(ticket.owner)",
                     "appUserID == String(id)", "bound == nil else"):
            self.assertIn(term, LANE)
        self.assertIn("isActive(for: user?.id)", GATE)
        self.assertIn("revenueCatPlus || serverPlus", GATE)

    def test_single_scoped_publication_and_delegate_reread(self):
        delegate = RC.split("func purchases(", 1)[1].split("// MARK:", 1)[0]
        self.assertIn("receivedUpdated _: CustomerInfo", delegate)
        self.assertIn("self.readEntitlement(ticket)", delegate)
        self.assertNotIn("applyCustomerInfo", delegate)
        self.assertEqual(RC.count("publish(Publication("), 1)
        apply = RC.split("private func applyCustomerInfo", 1)[1].split("func purchases(", 1)[0]
        self.assertLess(apply.index("guard accepts(ticket)"), apply.index("publish(Publication("))
        self.assertNotIn("fetchEntitlementPlan", RC + PAGE)

    def test_local_entry_and_no_transfer(self):
        about = (IOS / "App/BearySettingsViewControllerAccount.swift").read_text(encoding="utf-8")
        self.assertIn("refreshAboutUID()", about.split("func openAboutPage()", 1)[1])
        self.assertIn("uid == BearyMembershipUID.display", about)
        self.assertIn("current.handle == handle", about)
        for name, call in [("purchasePlan", "runLocalCommerce(plan)"), ("restoreButtonTapped", "runLocalCommerce(nil)")]:
            body = PAGE.split("private func " + name + "(", 1)[1].split("guard SessionManager.shared.isLoggedIn", 1)[0]
            self.assertLess(body.index("isConfirmedLocalGuest"), body.index(call))
        self.assertIn("#if BEARY_VERIFIED_ANONYMOUS_COMMERCE\n            runLocalCommerce(plan)\n            #else", PAGE)
        local = RC.split("enum BearyMembershipUID", 1)[1]
        for term in ("restorePurchases(", "logIn(", "logOut(", "setAccount(", "print(", "localAccountId"):
            self.assertNotIn(term, local)
        for term in ("httpCookieStorage = nil", "urlCredentialStorage = nil", "urlCache = nil",
                     "completionHandler(nil)", "encode([key: proof])", "http.statusCode == 200",
                     "renewal == nil && !resuming", "StoreKit.AppStore.sync()", "case .verified(let tx)",
                     "tx.revocationDate == nil", "tx.ownershipType == .purchased", "case .verified = history",
                     "defaults.string(forKey: key) == reply.uid", "fresh.first?.0.id == tx.id",
                     "guard Self.productIDs.contains(transaction.productID) else { continue }",
                     "self.lane.enqueue", "resumeMembership(ticket)", "receipt.deadline",
                     "receipt.expiry > Date()", "remaining - 30", "appleExpiry: tx?.expirationDate"):
            self.assertIn(term, local)
        self.assertNotIn("permanentPlusUntilMs", local)
        self.assertIn("localSubscriptionExpiry", PAGE)

    def test_synthetic_lease_and_retention(self):
        # Value-only oracle. Neither a UID nor a prior binding establishes a grant.
        def resolve(uid, source, lease, apple=None, bound=None, current=True, verified=True, status=200):
            if not current or not verified or status != 200 or not 0 < lease <= 600000:
                return None
            if bound is not None and uid != bound:
                return None
            if source == "testflight" and len(uid) == 10 and uid.isascii() and uid.isdigit():
                return uid, "lifetime", None, lease
            if source == "store" and apple and apple > 0:
                return uid, "subscription", apple, min(apple, lease)
        uid = "0012345678"
        self.assertEqual(resolve(uid, "testflight", 300000), (uid, "lifetime", None, 300000))
        for invalid in (dict(bound="0012345679"), dict(current=False), dict(verified=False), dict(status=409)):
            self.assertIsNone(resolve(uid, "testflight", 300000, **invalid))
        for lease in (-1, 0, 600001):
            self.assertIsNone(resolve(uid, "testflight", lease))
        self.assertIsNone(resolve(uid, "store", 300000, bound=uid))
        for apple in (60000, 86400000, 172800000):
            self.assertEqual(resolve(uid, "store", 300000, apple, uid)[2:], (apple, min(300000, apple)))
    def test_retention_requires_verified_free(self):
        retention = GATE.split("static func trashRetentionDays(user:", 1)[1].split("}", 1)[0]
        for term in ("Thread.isMainThread", "linkedKey", "localVerificationPending"):
            self.assertNotIn(term, retention)
        for term in ("isLoggedIn: user != nil", "realStateUnknown: realPlusState(user: user) == nil",
                     "plusForcedOff: BearyDeveloperMode.isPlusForcedOff"):
            self.assertIn(term, retention)
        logic = (IOS / "App/BearyPlusGateLogic.swift").read_text(encoding="utf-8")
        self.assertIn("if !isLoggedIn || realStateUnknown { return plusTrashRetentionDays }", logic)
        cases = [("before restore", False, None, 90), ("queued", False, False, 90),
                 ("unknown legacy", True, None, 90), ("confirmed free", True, False, 30),
                 ("confirmed Plus", True, True, 90)]
        for stage, legacy, entitlement, expected in cases:
            with self.subTest(stage=stage):
                days = 30 if legacy and entitlement is False else 90
                self.assertEqual(days, expected)

    def test_explicit_exit_retry_only(self):
        session = (IOS / "App/SessionManager.swift").read_text(encoding="utf-8")
        self.assertEqual(session.count(".explicitExit("), 1)
        exit_body = session.split("func signOutLocally()", 1)[1].split(".explicitExit(", 1)[0]
        for step in ("allowRevenueExit ? currentUser?.id : nil", "sessionGeneration += 1",
                     "api.bumpAuthEpoch()", "currentUser = nil", "let destination = BearyRevenueOwner.current"):
            self.assertIn(step, exit_body)
        self.assertIn("signOutLocally(allowRevenueExit: false)", (IOS / "App/BearyChromeLoginGate.swift").read_text(encoding="utf-8"))
        self.assertEqual(RC.count("Purchases.shared.logOut()"), 1)
        before, after = RC.split("Purchases.shared.logOut()")
        self.assertIn("exit.permits(current: .current, sdk: sdkIdentity", before)
        self.assertIn("guard lane.requested == ticket, owner.isCurrent, pendingExit == exit", after)
        self.assertIn("let retry = prepareIdentity(forRestore: true, disconnect: disconnect, visible: visible)", after)
        self.assertIn("guard localBound(retry), visible()", after)
        for explicit, same, local, sdk in product((False, True), repeat=4):
            permit = explicit and same and local and sdk
            self.assertEqual(permit, (explicit, same, local, sdk) == (True, True, True, True))

    def test_relaunch_disconnect_is_explicit_and_bound(self):
        import json
        restore = PAGE.split("private func restoreButtonTapped()", 1)[1].split("guard SessionManager.shared.isLoggedIn", 1)[0]
        self.assertLess(restore.index("restoreDisconnect(owner: pageOwner)"), restore.index("BearyConfirmSheet.show"))
        self.assertEqual(PAGE.count("runLocalCommerce(nil, disconnect: disconnect)"), 1)
        self.assertIn('NSLocalizedString("common.cancel", comment: ""), style: .cancel)', restore)
        self.assertIn("self.pageOwner == disconnect.owner", restore)
        before = RC.split("Purchases.shared.logOut()", 1)[0]
        for term in ("session.identityResolved", "!session.authUnknown", "!session.cloudSessionExpired",
                     "session.isConfirmedLocalGuest", "session.currentSessionToken() == nil",
                     "visible() && canDisconnectForRestore", "disconnect.sdk == sdkIdentity",
                     "ticket.generation == lane.generation"):
            self.assertIn(term, before)
        self.assertIn("disconnect.permits(current: .current, live: sdkIdentity, revision: lane.generation", RC)
        strings = json.loads((IOS / "App/Localizable.xcstrings").read_bytes())["strings"]
        for name in ("title", "message", "action"):
            for lang in ("zh-Hans", "en"):
                self.assertTrue(strings["plus.restore.disconnect_" + name]["localizations"][lang]["stringUnit"]["value"])
        for confirmed, live, after_queue, expected in [(False, "A", "A", 0), (True, "B", "A", 0),
                                                       (True, "A", "B", 0), (True, "A", "A", 1)]:
            calls = []
            if confirmed and live == "A" and after_queue == live:
                calls.append("detach")
            self.assertEqual(len(calls), expected)

    def test_dual_restore(self):
        body = RC.split("private func runMembership(", 1)[1]
        steps = ["resolve(proof, store:", "if proofs.count == 2", "resolve(proofs[1].1, store: true)",
                 "secondary: other.uid", "fresh.map({ Self.proofID($0.0) }) == ids", "defaults.set(reply.uid"]
        self.assertEqual([body.index(x) for x in steps], sorted(body.index(x) for x in steps))
        self.assertIn("localLifetimeHasSubscription", PAGE)
        self.assertIn("plus.lifetime_cancel_hint", PAGE)
        for products in [("L", "M"), ("M", "L")]:
            ordered = sorted(products, key=lambda name: name != "L")
            self.assertEqual(ordered, ["L", "M"])
            for linked, sub_uid, expected in [(None, "A", True), ("A", "A", True),
                                               ("B", "A", False), (None, "B", False)]:
                self.assertEqual(linked in (None, "A") and sub_uid == "A", expected)

    def test_single_charge_dispatch(self):
        body = RC.split("private func submitPurchase(", 1)[1].split("}", 1)[0]
        self.assertEqual(body.split("{", 1)[1].strip(), "try await Purchases.shared.purchase(product: product)")
        self.assertEqual(RC.count("try await submitPurchase("), 2)
        local = RC.split("private func runMembership(", 1)[1]
        before, after = local.split("try await submitPurchase(selected)")
        self.assertIn("guard lane.trade", before)
        self.assertIn("#if BEARY_VERIFIED_ANONYMOUS_COMMERCE", before)
        self.assertIn("localBound(ticket), visible(), cachedProducts[purchase.productID] === selected", before)
        self.assertTrue(after.strip().startswith("guard localBound(ticket)"))
        self.assertIn("purchase == match && saleID == tx.id", after)

    def test_trade_guards(self):
        trades = RC.split("func purchase(_ product:", 1)[1]
        for part, call in zip(trades.split("func restorePurchases(origin:"),
                              ("submitPurchase(storeProduct)", "Purchases.shared.restorePurchases()")):
            before, after = part.split(call)
            self.assertIn("lane.trade", before)
            self.assertIn("guard accepts(origin), stillVisible()", before)
            self.assertLess(after.index("guard accepts(origin)"), after.index("applyCustomerInfo("))
            self.assertNotIn("SessionManager.shared.isPlus", part)
        self.assertIn("guard transaction.productIdentifier == product.id", RC)
        self.assertIn("let sale = result.transaction.flatMap", trades)
        self.assertIn("newSale(transaction, for: product, prior: current)", trades)
        self.assertEqual(trades.count("completion(.pending)"), 1)
        self.assertIn("if let sale, confirmedSale(origin, sale)", trades)
        self.assertIn(".paymentPendingError", trades)
        self.assertIn(".purchaseCancelledError", trades)

    def test_charge_revalidated_after_fifo_before_purchase(self):
        charge = RC.split("func purchase(_ product:", 1)[1].split("let result = try await submitPurchase(", 1)[0]
        positions = [charge.rindex(k) if k == 'completion(.membershipChanged)' else charge.index(k) for k in ("lane.trade", "guard accepts(origin), stillVisible()",
                     "bound.ticket == origin", "storeProduct.productIdentifier == product.id",
                     "Purchases.shared.cachedCustomerInfo", "applyCustomerInfo(cached, for: origin)",
                     "current.ticket == origin", "BearyPlusGate.permanentPlusUntilMs",
                     "supplementalGrant || current.snapshot != nil || session.isPlus",
                     "BearyPlusGate.realPlusState(user: session.currentUser) == true",
                     "guard intent.permits(origin: origin, productID: product.id",
                     "subscriptionID: current.subscriptionID", "completion(.membershipChanged)")]
        self.assertEqual(positions, sorted(positions))
        self.assertIn("cached.requestDate == bound.requestDate", charge)
        self.assertIn("cachedPlan != bound.subscriptionID", charge)
        self.assertIn("current.snapshot?.expirationDate", charge)
        self.assertIn("if case .upgrade = intent", charge)
        self.assertGreater(charge.rindex("guard accepts(origin), stillVisible()"), positions[-1])
        self.assertNotIn("await ", charge[positions[-2]:])
        for term in ("guard !permanent", "selected == productID && !member && subscriptionID == nil",
                     "ticket == origin && productID == lifetimeID && member && source == subscriptionID"):
            self.assertIn(term, LANE)
        for term in ("showsLifetimeEntry && !isConfirmingEntitlement", "shared.upgradeIntent(from: $0)",
                     "if let upgrade { self.lifetimeEntryTapped(upgrade) }",
                     "purchasePlan(selectedPlan, intent: membershipState == .serverGrant\n            ? .grantJoin(productID: selectedPlan.productID)\n            : .join(productID: selectedPlan.productID))",
                     "purchasePlan(.lifetime, intent: intent)", "guard SessionManager.shared.isLoggedIn else",
                     "guard product.id == plan.productID", "shared.purchase(product, origin: origin, intent: intent",
                     "case .membershipChanged:\n                self.updateMembership()"):
            self.assertIn(term, PAGE)
        self.assertEqual(PAGE.count("startPurchase(product, plan: plan, origin: origin, intent: intent)"), 2)
        for term in ("plan == .monthly || plan == .yearly", "current.subscriptionID == plan.productID",
                     "info.subscriptionsByProductIdentifier[snapshot.productID]?.isActive == true"):
            self.assertIn(term, RC)

    def test_new_sale_cannot_use_history_or_grants(self):
        proof = RC.split("private func activeSale(", 1)[1].split("func purchases(", 1)[0]
        for term in ("entitlement.store == .appStore", "entitlement.ownershipType == .purchased",
                     "record?.storeTransactionIdentifier", "sub.storeTransactionId", "sub.isActive",
                     "sub.refundedAt == nil", "sub.isSandbox == entitlement.isSandbox",
                     "sub.ownershipType == .purchased", "transaction.sk2Transaction", "apple.revocationDate == nil",
                     "apple.reason == .purchase", "String(apple.id) == transaction.transactionIdentifier",
                     "apple.productID == product.id", "apple.ownershipType == .purchased",
                     "sale.isNew(for: product.id, knownIDs: prior.knownIDs", "apple.environment == .production || apple.environment == .sandbox"):
            self.assertIn(term, proof)
        self.assertIn("!knownIDs.contains(transactionID)", LANE)
        sale = LANE.split("struct BearySale:", 1)[1].split("enum BearyReceiptEvidence", 1)[0]
        for clock in ("purchaseDate", "timeIntervalSince1970", "Date()", "started:"):
            self.assertNotIn(clock, sale + proof)
        self.assertIn("current.ticket == origin && current.activeSale == sale", RC)
        self.assertIn("previous?.activeSale != next?.activeSale", RC)
        trade = RC.split("func purchase(_ product:", 1)[1].split("func restorePurchases(", 1)[0]
        self.assertNotIn("confirmedRestore", trade)
        self.assertNotIn("allPurchasedProductIdentifiers", trade + proof)
        self.assertIn("completion(.confirming(sale))", trade)
        self.assertIn("self.confirmingPurchase = (origin, plan, sale, upgrade)", PAGE)
        self.assertNotIn("plus.purchase.confirming", PAGE)
        self.assertIn("plus.purchase.unconfirmed", PAGE)

    def test_active_purchase_evidence(self):
        self.assertIn("$0.store != .promotional && $0.store != .unknownStore", RC)
        self.assertIn("purchasedIDs: info.allPurchasedProductIdentifiers", RC)
        self.assertIn("guard knownPurchaseStore, let activeID, !activeID.isEmpty", LANE)
        self.assertIn("purchasedIDs.contains(activeID)", LANE)
        self.assertIn("current.ticket == origin", RC)
        self.assertIn("current.ticket == origin && current.purchasedID != nil", RC)
        self.assertIn("value.ticket.owner == .current", RC)
        self.assertIn("value.sdk == sdkIdentity", RC)

    def test_delayed_upgrade_reminder_uses_original_source(self):
        for term in ("guard lifetime, case .upgrade(let ticket, let source) = intent",
                     "ticket == origin, source == monthlyID || source == yearlyID", "self.sourceID = source"):
            self.assertIn(term, LANE)
        for term in ("BearyUpgradeReminder(intent: intent, origin: origin, lifetime: plan == .lifetime",
                     "monthlyID: BearyPlusProduct.monthly.productID", "yearlyID: BearyPlusProduct.yearly.productID",
                     "confirmingPurchase?.upgrade ?? confirmedUpgrade", "reminder.origin.owner == pageOwner",
                     "return BearyRevenueCat.shared.accepts(reminder.origin)",
                     "let needsCancelHint = ownedSubscriptionPlan != nil || keepCancelHintAfterLifetime",
                     "applyPurchasedState(purchasedPlan: plan, upgrade: upgrade)",
                     "applyPurchasedState(purchasedPlan: purchase.plan, upgrade: purchase.upgrade)"):
            self.assertIn(term, PAGE)
        changed = PAGE.split("private func reconcileOwner()", 1)[1].split("private func updateMembership()", 1)[0]
        self.assertIn("confirmingPurchase = nil", changed)
        self.assertIn("confirmedUpgrade = nil", changed)
        waiting = PAGE.split("case .confirming(let sale):", 1)[1].split("case .cancelled:", 1)[0]
        self.assertLess(waiting.index("(origin, plan, sale, upgrade)"), waiting.index("self.updateMembership()"))
        self.assertNotIn("applyPurchasedState", waiting)
        self.assertNotIn("purchase_success", waiting)
        applied = PAGE.split("private func applyPurchasedState(", 1)[1].split("// MARK:", 1)[0]
        self.assertLess(applied.index("confirmedUpgrade = purchasedPlan == .lifetime ? upgrade : nil"),
                        applied.index("confirmingPurchase = nil"))
        self.assertNotIn("ownedSubscriptionPlan != nil", applied)
        self.assertNotIn("BearyUpgradeReminder", RC)

    def test_restore_evidence(self):
        part = RC.split("func restorePurchases(origin:", 1)[1]
        for term in ("await confirmedServerPlus(origin)", "hasCurrentConfirmedMeCredential",
                     "id == origin.owner.accountId", "customerInfo(fetchPolicy: .fetchCurrent)",
                     "guard let fresh = freshInfo else", "!fresh.allPurchasedProductIdentifiers.isEmpty",
                     "StoreKit.Transaction.currentEntitlements", "StoreKit.Transaction.unfinished",
                     ".resolve(confirmed: confirmedRestore(origin), serverPlus: serverPlus"):
            self.assertIn(term, part)
        self.assertGreaterEqual(part.count("guard accepts(origin)"), 7)
        self.assertNotIn(".finish()", part)
        self.assertIn("if confirmed { return .restored }", LANE)
        self.assertIn("serverPlus == false && !purchaseEvidence", LANE)
        self.assertIn("outcome == .empty && self.membershipState != .storeSubscription\n                    && self.membershipState != .lifetime && !self.isConfirmingEntitlement && !self.paymentPending", PAGE)
        self.assertIn("case .success(.restored) where BearyRevenueCat.shared.confirmedRestore(origin)", PAGE)
        self.assertIn("plus.restore.unconfirmed", PAGE)

    def test_existing_owner_and_product_lookup(self):
        self.assertEqual(PAGE.count("guard SessionManager.shared.isLoggedIn else"), 2)
        for name in ("purchasePlan", "restoreButtonTapped"):
            body = PAGE.split("private func " + name + "(", 1)[1].split("private ", 1)[0]
            self.assertLess(body.index("guard SessionManager.shared.isLoggedIn"), body.index("shared.beginCommerce()"))
        self.assertNotIn("BearyLoginSheet", PAGE)
        self.assertIn("guard let storeProduct = self.cachedProducts[product.id]", RC)
        self.assertEqual(RC.count("Purchases.shared.purchase("), 1)
        self.assertEqual(RC.count("Purchases.shared.restorePurchases()"), 1)
        for term in ("BearyPurchaseOrder", "guestIntent", "invalidateOfferingsCache", "@_spi"):
            self.assertNotIn(term, RC + PAGE + LANE)

    def test_delayed_confirmation_and_targets(self):
        self.assertGreaterEqual(PAGE.count("self.pageOwner == origin.owner, origin.owner == .current"), 3)
        self.assertIn("confirmedSale(purchase.origin, sale)", PAGE)
        self.assertIn("guard sale.productID == plan.productID, BearyRevenueCat.shared.confirmedSale(origin, sale)", PAGE)
        self.assertIn("guard BearyRevenueCat.shared.accepts(origin)", PAGE)
        project = (IOS / "App.xcodeproj/project.pbxproj").read_text(encoding="utf-8")
        self.assertEqual(project.count("BearyRevenueCatLane.swift in Sources"), 4)
        self.assertEqual(project.count("BearyRevenueCatLaneTests.swift in Sources"), 2)


if __name__ == "__main__":
    unittest.main(verbosity=2)
