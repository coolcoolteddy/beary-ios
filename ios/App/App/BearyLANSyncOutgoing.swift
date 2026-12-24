import CryptoKit
import Foundation
import Network
import Security
import UIKit

// O-2 拆分：出站连接（自 BearyLANSync.swift 纯搬移，零行为变化）

// MARK: - 出站连接

extension BearyLANSync {

    // MARK: Outgoing connections

    /// Connects to a discovered endpoint, trying each stored PSK in turn
    /// (the peer's identity is confirmed in the hello exchange, since
    /// NWBrowser does not surface TXT records).
    func connect(to endpoint: NWEndpoint) {
        Self.queue.async { [weak self] in
            guard let self, self.isLifecycleActive else { return }
            self.lock.lock()
            guard self.currentConnection == nil else {
                self.lock.unlock()
                return
            }
            let paired = self.pairingManager.pairedDevices(accountId: self.accountId)
            self.lock.unlock()
            self.tryPSKs(paired, endpoint: endpoint, index: 0)
        }
    }

    /// Direct-connect primitive (loopback tests + pairing join path): one
    /// PSK, one peer. The hello exchange validates the peer before the
    /// connection is adopted.
    func connect(
        to endpoint: NWEndpoint,
        psk: Data,
        peerDeviceId: String,
        completion: @escaping (Result<BearyLANConnection, APIError>) -> Void
    ) {
        guard isLifecycleActive else {
            completion(.failure(.network(URLError(.cancelled))))
            return
        }
        let parameters = Self.tlsParameters(
            psk: psk, identity: Data(pairingManager.localPeerID.utf8),
            includePeerToPeer: peerToPeerEnabled
        )
        let nwConnection = NWConnection(to: endpoint, using: parameters)
        attemptConnection(nwConnection, expectedPeerDeviceId: peerDeviceId, completion: completion)
    }

    func tryPSKs(_ paired: [BearyLANPairedDevice], endpoint: NWEndpoint, index: Int) {
        guard isLifecycleActive, index < paired.count else { return }
        guard let psk = paired[index].pskData else {
            tryPSKs(paired, endpoint: endpoint, index: index + 1)
            return
        }
        connect(to: endpoint, psk: psk, peerDeviceId: paired[index].peerDeviceId) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success:
                // Adopted inside attemptConnection; nothing more to do.
                break
            case .failure:
                self.tryPSKs(paired, endpoint: endpoint, index: index + 1)
            }
        }
    }

    func attemptConnection(
        _ nwConnection: NWConnection,
        expectedPeerDeviceId: String,
        completion: @escaping (Result<BearyLANConnection, APIError>) -> Void
    ) {
        guard isLifecycleActive else {
            nwConnection.cancel()
            completion(.failure(.network(URLError(.cancelled))))
            return
        }
        let connection = BearyLANConnection(nwConnection: nwConnection, isServer: false)
        lock.lock()
        pendingOutgoing[ObjectIdentifier(connection)] = connection
        lock.unlock()
        var done = false
        let completeOnce: (Result<BearyLANConnection, APIError>) -> Void = { [weak self] result in
            guard !done else { return }
            done = true
            if let self {
                self.lock.lock()
                self.pendingOutgoing.removeValue(forKey: ObjectIdentifier(connection))
                self.lock.unlock()
            }
            completion(result)
        }
        connection.onReady = { [weak self, weak connection] in
            guard let self, let connection else { return }
            let hello = BearyLANMessage(
                id: UUID().uuidString, kind: BearyLANMessage.Kind.request, op: Self.opHello,
                payload: [
                    "peerDeviceId": self.pairingManager.localPeerID,
                    "peerDeviceName": self.pairingManager.localDeviceName,
                    "accountId": self.accountId,
                    "proto": BearyLANConstants.protocolVersion,
                ]
            )
            connection.request(hello) { result in
                guard self.isLifecycleActive else {
                    connection.close()
                    completeOnce(.failure(.network(URLError(.cancelled))))
                    return
                }
                switch result {
                case .success(let reply):
                    // The reply's accountId is not checked (single bucket:
                    // pairing belongs to the device, not an account); the
                    // PSK handshake plus the expected peer ID are the gate.
                    // We still send our uid above for older peers.
                    guard let payload = reply.payload,
                          let peerDeviceId = payload["peerDeviceId"] as? String,
                          let proto = payload["proto"] as? Int,
                          peerDeviceId == expectedPeerDeviceId,
                          proto == BearyLANConstants.protocolVersion else {
                        connection.close()
                        completeOnce(.failure(.unauthorized))
                        return
                    }
                    // Adopt first, then report: adoption swaps onFailed to
                    // the disconnect handler, and completeOnce guards the
                    // caller against a failure racing in between. (Adoption
                    // must precede the success report: isAvailable reads
                    // currentConnection, so reporting first lets a caller
                    // observe success while the client still looks
                    // unavailable — testLoopbackFetchEntriesIntoRealMergePath
                    // failed exactly that way on a loaded runner.)
                    self.adoptConnection(
                        connection, peerDeviceId: peerDeviceId,
                        peerDeviceName: payload["peerDeviceName"] as? String
                    )
                    completeOnce(.success(connection))
                case .failure(let error):
                    connection.close()
                    completeOnce(.failure(error))
                }
            }
        }
        connection.onFailed = {
            completeOnce(.failure(.network(URLError(.notConnectedToInternet))))
        }
        connection.onMessage = { [weak self, weak connection] message in
            guard let self, let connection else { return }
            self.handleIncomingMessage(message, from: connection)
        }
        connection.onMediaPart = { [weak self, weak connection] header, bytes in
            guard let self, let connection else { return }
            self.handleIncomingMediaPart(header: header, bytes: bytes, on: connection)
        }
        connection.start()
        Self.queue.asyncAfter(deadline: .now() + BearyLANConstants.connectTimeoutSeconds) { [weak connection] in
            guard let connection else { return }
            if !done {
                connection.close()
                completeOnce(.failure(.network(URLError(.timedOut))))
            }
        }
    }

    func adoptConnection(_ connection: BearyLANConnection, peerDeviceId: String, peerDeviceName: String?) {
        guard isLifecycleActive else { connection.close(); return }
        lock.lock()
        currentConnection = connection
        let peer = PeerInfo(
            peerDeviceId: peerDeviceId, peerDeviceName: peerDeviceName,
            interfaceDescription: connection.currentInterfaceDescription
        )
        currentPeer = peer
        lock.unlock()
        stopBrowser()
        metrics.noteSessionStarted(
            direction: "outgoing", peerID: peerDeviceId, peerName: peerDeviceName,
            interfaceDescription: peer.interfaceDescription
        )
        connection.onFailed = { [weak self, weak connection] in
            guard let self, let connection else { return }
            self.lock.lock()
            let wasCurrent = self.currentConnection === connection
            self.lock.unlock()
            if wasCurrent {
                self.closeCurrentConnection(reason: "peer disconnected")
            }
        }
        onAvailabilityChanged?(true)
        onPeerConnected?(peer)
    }

    func closeCurrentConnection(reason: String) {
        lock.lock()
        let connection = currentConnection
        let peer = currentPeer
        currentConnection = nil
        currentPeer = nil
        attemptedEndpoints.removeAll()
        lock.unlock()
        connection?.close()
        if peer != nil {
            metrics.noteSessionEnded(reason: reason)
            onAvailabilityChanged?(false)
            onPeerDisconnected?(reason)
        }
        // Resume browsing so the peer is found again next foreground.
        Self.queue.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let shouldRun = self.started
            self.lock.unlock()
            if shouldRun, self.browser == nil {
                self.startBrowser()
            }
        }
    }
}
