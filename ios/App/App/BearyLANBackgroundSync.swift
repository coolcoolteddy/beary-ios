import BackgroundTasks
import Foundation

// ===== LAN sync piece 2: BGContinuedProcessingTask probe =====
//
// PROBE — needs real-device verification before anyone relies on it.
// Spike 2 said this task "likely works for user-tapped work" and flagged
// three open questions the simulator cannot answer:
//   1. Does the system actually invoke the launch handler for a task
//      submitted while the app is in the foreground?
//   2. Does the task keep a multi-megabyte LAN transfer alive after the
//      user backgrounds the app mid-round?
//   3. Is the transfer still running when the app is reopened?
// Until those are verified on a real device, this file only WIDENS the
// manual-sync window: the round always starts immediately in the
// foreground, and the continued task is a best-effort keep-alive on top of
// it. Auto-sync stays foreground-only (a scheduled auto sync is not
// eligible for this task type).
//
// Wiring: only the user-tapped manual sync (BearyEntrySync.syncNow) submits
// a task. If the system refuses the submission (returns false), the caller
// falls back to beginBackgroundTask. The launch handler runs the pending
// work closure — a kick that is a no-op when the round is already running
// or finished — and the round's completion hook completes the task.
// iOS 26+: the continued task type only exists on iOS 26 (deployment
// target is 16). Below 26, runManualSync returns false and the caller falls
// back to beginBackgroundTask; declarations use the base BGTask type and
// continued-specific API is only touched behind #available(iOS 26.0, *).
// Progress: the task reports started (0/100) at kick and finished (100/100)
// when the combined sync state leaves .syncing; per-page progress is a
// follow-up if the probe proves the task fires at all. Expiration is
// handled: the handler marks the task complete (failure) so the system
// does not kill the app for an unfinished task.

enum BearyLANBackgroundSync {

    /// Background task identifier. Must be listed in Info.plist
    /// BGTaskSchedulerPermittedIdentifiers or registration is refused.
    static let taskIdentifier = "com.teddyhn.beary.lan-sync"

    /// The total for the coarse progress reported to the system (shared
    /// with BearyEntrySync, which marks completion at round end).
    static let progressTotalUnitCount: Int64 = 100

    /// Work waiting for the launch handler. Set by runManualSync, consumed
    /// once by the handler; cleared on submit failure. Takes the base BGTask
    /// type: BGContinuedProcessingTask needs iOS 26 (deployment target is
    /// 16), so the continued type is only touched behind #available.
    private static var pendingWork: ((BGTask) -> Void)?
    private static let lock = NSLock()

    /// Registers the task handler. Called once at launch (AppDelegate), next
    /// to BearyBackgroundRefresh.registerAndSchedule().
    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskIdentifier, using: nil) { task in
            if #available(iOS 26.0, *), let continued = task as? BGContinuedProcessingTask {
                continued.progress.totalUnitCount = progressTotalUnitCount
                // System expiry: complete the task instead of leaving it
                // unfinished (which can get the app terminated and hurt
                // future scheduling). The foreground round itself is
                // unaffected; it just loses the keep-alive.
                continued.expirationHandler = {
                    continued.setTaskCompleted(success: false)
                }
                lock.lock()
                let work = pendingWork
                pendingWork = nil
                lock.unlock()
                if let work {
                    work(continued)
                } else {
                    // No round attached (task fired after the round already
                    // finished): nothing to keep alive.
                    continued.progress.completedUnitCount = progressTotalUnitCount
                    continued.setTaskCompleted(success: true)
                }
            } else {
                // Below iOS 26 the system never delivers a continued task.
                task.setTaskCompleted(success: false)
            }
        }
    }

    /// Submits a continued task for a user-tapped manual LAN sync. The work
    /// closure runs when the system invokes the launch handler (immediately
    /// in the foreground when possible). Returns false when the system
    /// refused the submission — the caller must fall back to
    /// beginBackgroundTask. Never blocks: a refused or never-fired task
    /// leaves the foreground round untouched.
    @discardableResult
    static func runManualSync(work: @escaping (BGTask) -> Void) -> Bool {
        lock.lock()
        // A second manual sync must not silently overwrite the first
        // round's pending work: refuse, caller falls back to
        // beginBackgroundTask for that round.
        guard pendingWork == nil else {
            lock.unlock()
            return false
        }
        pendingWork = work
        lock.unlock()
        guard #available(iOS 26.0, *) else {
            // Continued tasks do not exist below iOS 26: refuse so the
            // caller falls back to beginBackgroundTask.
            lock.lock()
            pendingWork = nil
            lock.unlock()
            return false
        }
        do {
            try BGTaskScheduler.shared.submit(BGContinuedProcessingTaskRequest(
                identifier: taskIdentifier,
                title: NSLocalizedString("lan_sync.bg_task_title", comment: ""),
                subtitle: NSLocalizedString("lan_sync.bg_task_subtitle", comment: "")))
            return true
        } catch {
            lock.lock()
            pendingWork = nil
            lock.unlock()
            return false
        }
    }
}
