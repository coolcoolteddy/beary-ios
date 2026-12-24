import CryptoKit
import Foundation

/// Local, single-use authority for the chosen outlet. Ordinary feedback has
/// no diagnostic attachment; an explicit diagnostic action must approve the
/// exact package shown in its existing confirmation sheet.
struct BearyFeedbackExportAuthority {
    enum Outlet: Equatable {
        case feedbackMail, feedbackShare, diagnosticsMail, diagnosticsShare
        var requiresDiagnostics: Bool { self == .diagnosticsMail || self == .diagnosticsShare }

        static func ordinary(canSendMail: Bool) -> Self {
            canSendMail ? .feedbackMail : .feedbackShare
        }

        /// Input is admitted only under the same outlet actually shown on
        /// the control. A configuration change first requires a rerender.
        static func matchesRenderedOrdinary(_ rendered: Self?, canSendMail: Bool) -> Bool {
            rendered == ordinary(canSendMail: canSendMail)
        }
    }

    struct Owner: Equatable {
        let accountId: Int?
        let sessionGeneration: Int
        let authEpoch: Int
    }

    struct Receipt: Equatable {
        let id = UUID()
        let owner: Owner
        let url: URL
        let manifest: [String]
        let byteCount: Int
        let digest: Data

        init(owner: Owner, url: URL, manifest: [String], data: Data) {
            self.owner = owner
            self.url = url
            self.manifest = manifest
            byteCount = data.count
            digest = Data(SHA256.hash(data: data))
        }

        func verifies(_ data: Data) -> Bool {
            byteCount == data.count && digest == Data(SHA256.hash(data: data))
        }
    }

    struct Ticket: Equatable {
        let id = UUID()
        let owner: Owner
        let outlet: Outlet
    }

    private(set) var pending: Ticket?
    private var approvedReceipt: Receipt?

    mutating func begin(outlet: Outlet, owner: Owner) -> Ticket {
        let ticket = Ticket(owner: owner, outlet: outlet)
        pending = ticket
        approvedReceipt = nil
        return ticket
    }

    mutating func confirm(_ ticket: Ticket, receipt: Receipt, owner: Owner) -> Bool {
        guard pending == ticket, ticket.outlet.requiresDiagnostics,
              owner == ticket.owner, receipt.owner == owner,
              approvedReceipt == nil else { return false }
        approvedReceipt = receipt
        return true
    }

    /// Only the exact pending action may consume an approval; no implicit
    /// fallback from mail to share or newly available logs.
    mutating func consume(_ ticket: Ticket, outlet: Outlet, owner: Owner, receipt: Receipt?) -> Bool {
        guard pending == ticket, ticket.outlet == outlet, ticket.owner == owner else { return false }
        if ticket.outlet.requiresDiagnostics {
            guard let receipt, receipt == approvedReceipt, receipt.owner == owner else { return false }
        } else {
            guard receipt == nil, approvedReceipt == nil else { return false }
        }
        pending = nil
        approvedReceipt = nil
        return true
    }

    mutating func cancel(_ ticket: Ticket) {
        guard pending == ticket else { return }
        reset()
    }

    mutating func cancelOrdinaryFeedback() {
        guard let ticket = pending, !ticket.outlet.requiresDiagnostics else { return }
        cancel(ticket)
    }

    mutating func reset() {
        pending = nil
        approvedReceipt = nil
    }
}
