import UIKit

enum BearyImportOnboarding {
    static let seenKey = "beary.plantOnboarding.seen.v1"
    private static let pendingKey = "beary.plantOnboarding.pending.v1"
    private static let initializedKey = "beary.install.syncDefaultsProcessed.v1"

    // Main-thread snapshot, taken once before cleanup, background migration,
    // session restoration or sample seeding can populate Application Support.
    private static var initialStoreEmpty: Bool?

    private static func hasHistory(_ defaults: UserDefaults) -> Bool {
        defaults.bool(forKey: seenKey)
            || defaults.bool(forKey: pendingKey)
            || BearyCloudKitSync.hasExplicitSyncPreference
            || defaults.bool(forKey: BearySampleDiaries.seededKey)
            || defaults.bool(forKey: "beary.importOnboarding.seen")
    }

    static func captureStoreBeforeLaunchWrites() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: initializedKey) else { return }
        if hasHistory(defaults) {
            initialStoreEmpty = false
            return
        }
        initialStoreEmpty = BearyEntrySyncStore.emptyInstallStore(root: BearyPaths.restoredStoreRoot)
        BearyCloudKitSync.suspendImplicitDefault(initialStoreEmpty != false)
    }

    static func captureLaunchEligibility() {
        let defaults = UserDefaults.standard
        if !defaults.bool(forKey: initializedKey) {
            // A second scene must not mistake this launch's own samples for history.
            guard let empty = initialStoreEmpty else { return }
            if !hasHistory(defaults), !SessionManager.shared.hasPriorSession,
               !SessionManager.shared.hasCachedSession {
                if empty, !BearyCloudKitSync.hasExplicitSyncPreference {
                    BearyCloudKitSync.isEnabled = false
                }
            }
            defaults.set(true, forKey: initializedKey)
            BearyCloudKitSync.suspendImplicitDefault(false)
        }
        if defaults.bool(forKey: pendingKey) {
            defaults.removeObject(forKey: pendingKey)
        }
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
