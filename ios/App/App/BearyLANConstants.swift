import CryptoKit
import Foundation
import Network
import Security
import UIKit

// O-2 拆分：常量（自 BearyLANSync.swift 纯搬移，零行为变化）

// MARK: - Constants

enum BearyLANConstants {
    /// Bonjour service type for sync discovery.
    static let serviceType = "_beary-sync._tcp"
    /// Wire protocol version (bumped when the frame/message shape changes).
    static let protocolVersion = 1
    /// TXT record keys (advertised only; never account or content).
    static let txtPeerID = "peer-id"
    static let txtDeviceName = "device-name"
    static let txtProtocolVersion = "proto"

    /// Serial queue for all listener / browser / connection work.
    static let queueLabel = "com.teddyhn.beary.lan-sync"

    /// Media part size: 5 MiB, same as BearyVideoDiary.originalPartBytes.
    static let mediaPartBytes = 5 * 1024 * 1024
    /// Per-part send attempts on network errors only (same as video).
    static let maxPartAttempts = 3
    /// Per-part ack timeout (same as BearyVideoDiary.partTimeout).
    static let partTimeoutSeconds: TimeInterval = 300
    /// Control-request timeout (fetch / publish / init / complete).
    static let requestTimeoutSeconds: TimeInterval = 30
    /// Connection-establishment timeout per PSK attempt.
    static let connectTimeoutSeconds: TimeInterval = 10
    /// Largest single frame accepted (a 5 MiB part plus header, with headroom).
    static let maxFrameBytes = 16 * 1024 * 1024
    /// Background grace: finish in-flight work, then pause (under the ~30s
    /// beginBackgroundTask budget).
    static let backgroundGraceSeconds: TimeInterval = 25
    /// Throughput sampling cadence (spike-1 instrumentation).
    static let throughputSampleSeconds: TimeInterval = 1
}
