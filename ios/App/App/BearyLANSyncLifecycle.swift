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
            guard let self else { return }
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
        Self.queue.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            self.started = false
            self.lock.unlock()
            self.browser?.cancel()
            self.browser = nil
            self.listener?.cancel()
            self.listener = nil
            self.closeCurrentConnection(reason: "stopped")
        }
    }
}
