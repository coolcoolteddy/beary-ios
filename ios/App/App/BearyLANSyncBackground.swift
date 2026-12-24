import CryptoKit
import Foundation
import Network
import Security
import UIKit

// O-2 拆分：前后台（自 BearyLANSync.swift 纯搬移，零行为变化）

// MARK: - 前后台

extension BearyLANSync {

    // MARK: Background (foreground-only design)

    /// Called on backgrounding: keeps the in-flight request alive via
    /// beginBackgroundTask, then pauses (closes the connection, stops
    /// browsing/listening) after the grace period. Resume by offset on the
    /// next foreground (see resumeFromForeground).
    func suspendForBackground() {
        metrics.noteBackgroundTaskStarted()
        backgroundTask = UIApplication.shared.beginBackgroundTask { [weak self] in
            guard let self else { return }
            self.metrics.noteBackgroundTaskExpired()
            self.tearDownForBackground()
        }
        let teardown = DispatchWorkItem { [weak self] in
            self?.tearDownForBackground()
        }
        backgroundTeardown = teardown
        Self.queue.asyncAfter(deadline: .now() + BearyLANConstants.backgroundGraceSeconds, execute: teardown)
    }

    func resumeFromForeground() {
        backgroundTeardown?.cancel()
        backgroundTeardown = nil
        if backgroundTask != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
            metrics.noteBackgroundTaskEnded()
        }
        Self.queue.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let shouldRun = self.started
            self.lock.unlock()
            if shouldRun, self.isLifecycleActive {
                self.startListenerIfPaired()
                self.startBrowser()
            }
        }
    }

    func tearDownForBackground() {
        Self.queue.async { [weak self] in
            guard let self else { return }
            self.browser?.cancel()
            self.browser = nil
            self.listener?.cancel()
            self.listener = nil
            self.closeCurrentConnection(reason: "backgrounded")
            if self.backgroundTask != .invalid {
                UIApplication.shared.endBackgroundTask(self.backgroundTask)
                self.backgroundTask = .invalid
                self.metrics.noteBackgroundTaskEnded()
            }
        }
    }
}
