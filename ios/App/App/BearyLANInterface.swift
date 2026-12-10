import CryptoKit
import Foundation
import Network
import Security
import UIKit

// O-2 拆分：接口分类（自 BearyLANSync.swift 纯搬移，零行为变化）

// MARK: - Interface classification (spike-1 instrumentation)

/// Which link a session runs on. AWDL has no dedicated NWInterface type; it
/// shows up as .other on an interface named "awdl0", so the name decides.
enum BearyLANInterfaceKind: String {
    case wifi
    case awdl
    case loopback
    case other
}

enum BearyLANInterface {
    static func kind(name: String, type: NWInterface.InterfaceType) -> BearyLANInterfaceKind {
        if name.hasPrefix("awdl") { return .awdl }
        if type == .wifi { return .wifi }
        if type == .loopback { return .loopback }
        return .other
    }

    /// Human-readable interface summary for a connection ("awdl0 (awdl)",
    /// "en0 (wifi)"), or nil when the path reports none.
    static func description(for connection: NWConnection) -> String? {
        guard let path = connection.currentPath else { return nil }
        return path.availableInterfaces.map { interface in
            "\(interface.name) (\(kind(name: interface.name, type: interface.type).rawValue))"
        }.joined(separator: ", ")
    }
}
