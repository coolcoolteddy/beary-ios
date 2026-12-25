import CryptoKit
import Foundation
import Network
import Security
import UIKit

// O-2 拆分：浏览器（自 BearyLANSync.swift 纯搬移，零行为变化）

// MARK: - 浏览器

extension BearyLANSync {

    // MARK: Browser

    func startBrowser() {
        guard isLifecycleActive else { return }
        let parameters = NWParameters()
        parameters.includePeerToPeer = true
        let browser = NWBrowser(for: .bonjour(type: BearyLANConstants.serviceType, domain: nil), using: parameters)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self, self.isLifecycleActive else { return }
            for result in results {
                self.lock.lock()
                let connected = self.currentConnection != nil
                let key = result.endpoint.debugDescription
                let tried = self.attemptedEndpoints.contains(key)
                if !connected, !tried {
                    self.attemptedEndpoints.insert(key)
                }
                self.lock.unlock()
                if connected || tried { continue }
                self.connect(to: result.endpoint)
            }
        }
        self.browser = browser
        browser.start(queue: Self.queue)
    }

    /// Stops browsing the moment a connection is up (TN3213).
    func stopBrowser() {
        browser?.cancel()
        browser = nil
    }
}
