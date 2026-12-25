import CryptoKit
import Foundation
import Network
import Security
import UIKit

// O-2 拆分：监听器（自 BearyLANSync.swift 纯搬移，零行为变化）

// MARK: - 监听器

extension BearyLANSync {

    /// Starts only the listener (no browsing). Used by loopback tests; the
    /// app uses start(), which also browses.
    func startListenerOnly() {
        Self.queue.async { [weak self] in
            self?.startListenerIfPaired()
        }
    }

    func startListenerIfPaired() {
        guard isLifecycleActive else { return }
        let paired = pairingManager.pairedDevices(accountId: accountId)
        let psks: [(psk: Data, identity: Data)] = paired.compactMap { record in
            guard let psk = record.pskData else { return nil }
            return (psk: psk, identity: Data(record.peerDeviceId.utf8))
        }
        guard !psks.isEmpty else { return }
        let parameters = Self.tlsParameters(psks: psks, includePeerToPeer: peerToPeerEnabled)
        guard let listener = try? NWListener(using: parameters) else { return }
        let txt = NWTXTRecord([
            BearyLANConstants.txtPeerID: pairingManager.localPeerID,
            BearyLANConstants.txtDeviceName: pairingManager.localDeviceName,
            BearyLANConstants.txtProtocolVersion: String(BearyLANConstants.protocolVersion),
        ])
        listener.service = NWListener.Service(
            name: pairingManager.localDeviceName, type: BearyLANConstants.serviceType, txtRecord: txt
        )
        listener.newConnectionHandler = { [weak self] newConnection in
            self?.handleIncoming(newConnection)
        }
        self.listener = listener
        listener.start(queue: Self.queue)
    }

    func handleIncoming(_ nwConnection: NWConnection) {
        guard isLifecycleActive else { nwConnection.cancel(); return }
        let connection = BearyLANConnection(nwConnection: nwConnection, isServer: true)
        lock.lock()
        pendingConnections[ObjectIdentifier(connection)] = connection
        lock.unlock()
        connection.onMessage = { [weak self, weak connection] message in
            guard let self, let connection else { return }
            self.handleIncomingMessage(message, from: connection)
        }
        connection.onMediaPart = { [weak self, weak connection] header, bytes in
            guard let self, let connection else { return }
            self.handleIncomingMediaPart(header: header, bytes: bytes, on: connection)
        }
        connection.onFailed = { [weak self, weak connection] in
            guard let self, let connection else { return }
            self.lock.lock()
            let wasCurrent = self.currentConnection === connection
            self.pendingConnections.removeValue(forKey: ObjectIdentifier(connection))
            self.lock.unlock()
            if wasCurrent {
                self.closeCurrentConnection(reason: "peer disconnected")
            }
            connection.close()
        }
        let key = ObjectIdentifier(connection)
        let timeout = DispatchWorkItem { [weak self, weak connection] in
            guard let self, let connection else { return }
            self.lock.lock()
            let pending = self.pendingHellos.removeValue(forKey: key) != nil
            self.lock.unlock()
            if pending {
                self.dropPendingConnection(connection)
                connection.close()
            }
        }
        lock.lock()
        pendingHellos[key] = timeout
        lock.unlock()
        Self.queue.asyncAfter(deadline: .now() + BearyLANConstants.connectTimeoutSeconds, execute: timeout)
        connection.start()
    }

    func dropPendingConnection(_ connection: BearyLANConnection) {
        lock.lock()
        pendingConnections.removeValue(forKey: ObjectIdentifier(connection))
        lock.unlock()
    }
}
