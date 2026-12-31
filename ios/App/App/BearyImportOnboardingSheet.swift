import UIKit

enum BearyImportOnboarding {
    static let seenKey = "beary.plantOnboarding.seen.v1"
    private static let pendingKey = "beary.plantOnboarding.pending.v1"
    private static let initializedKey = "beary.install.syncDefaultsProcessed.v1"

    /// Run on the main thread before migration and sample seeding.
    static func captureLaunchEligibility() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: initializedKey) else {
            if defaults.bool(forKey: pendingKey) {
                defaults.removeObject(forKey: pendingKey)
            }
            return
        }
        // Record the decision independently of viewing or skipping any UI.
        defer {
            defaults.set(true, forKey: initializedKey)
            if defaults.bool(forKey: pendingKey) {
                defaults.removeObject(forKey: pendingKey)
            }
        }
        guard !defaults.bool(forKey: seenKey),
              !defaults.bool(forKey: pendingKey),
              !BearyCloudKitSync.hasExplicitSyncPreference,
              !defaults.bool(forKey: BearySampleDiaries.seededKey),
              !defaults.bool(forKey: "beary.importOnboarding.seen"),
              !SessionManager.shared.hasPriorSession,
              !SessionManager.shared.hasCachedSession else { return }

        // An unreadable guest store is not evidence of a fresh install.
        guard let existing = BearyEntrySyncStore.loadReadableEntries(
            accountId: BearySampleDiaries.guestAccountId) else { return }
        let sampleIds = Entry.sampleEntryIds
        guard existing.allSatisfy({ sampleIds.contains($0.id ?? "") }) else { return }
        BearyCloudKitSync.isEnabled = false
    }

    /// Compatibility for synthetic fixtures that supply a prior installation.
    static func markSeen() {
        UserDefaults.standard.set(true, forKey: seenKey)
        UserDefaults.standard.removeObject(forKey: pendingKey)
    }

    /// Import mapping and unsupported-format feedback share this entry point.
    static func presentContactFeedback(from presenter: UIViewController) {
        guard presenter.presentedViewController == nil else { return }
        let vc = BearyFeedbackViewController(
            prefillText: NSLocalizedString("onboarding.import.contact_prefill", comment: ""),
            isSuggestion: true)
        // 与设置路同形：全屏＋左缘右滑返回，有内容时拒绝滑走（UI133 N42）。
        bearyAttachFullscreenEdgeDismiss(to: vc) { edgeDismiss in
            edgeDismiss.shouldAllowInteractiveDismiss = { [weak vc] in
                guard let vc = vc else { return true }
                guard vc.guardZipInFlightForExit() else { return false }
                return !vc.hasFeedbackContent
            }
        }
        presenter.present(vc, animated: BearyMotion.animated(true))
    }
}
