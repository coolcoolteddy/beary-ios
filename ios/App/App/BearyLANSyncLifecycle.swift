import CryptoKit
import Foundation
import Network
import Security
import UIKit

// O-2 拆分：生命周期（自 BearyLANSync.swift 纯搬移，零行为变化）

// MARK: - 生命周期

extension BearyLANSync {

    // MARK: Lifecycle

    func start() {
        Self.queue.async { [weak self] in
            guard let self, self.isLifecycleActive else { return }
            self.lock.lock()
            guard !self.started else {
                self.lock.unlock()
                return
            }
            self.started = true
            self.lock.unlock()
            self.startListenerIfPaired()
            self.startBrowser()
        }
    }

    func stop() {
        // Stop permission immediately, even if network teardown is queued.
        transportLifetime.revoke()
        Self.queue.async { [self] in
            self.lock.lock()
            self.started = false
            let pending = Array(self.pendingConnections.values) + Array(self.pendingOutgoing.values)
            self.pendingConnections.removeAll()
            self.pendingOutgoing.removeAll()
            for timeout in self.pendingHellos.values { timeout.cancel() }
            self.pendingHellos.removeAll()
            self.lock.unlock()
            self.browser?.cancel()
            self.browser = nil
            self.listener?.cancel()
            self.listener = nil
            pending.forEach { $0.close() }
            self.closeCurrentConnection(reason: "stopped")
        }
    }
}
