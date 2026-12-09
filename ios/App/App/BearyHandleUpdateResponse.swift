import UIKit

// O-2 拆分：handle 改名回包（自 BearyEditProfileViewController.swift 纯搬移，零行为变化）

struct BearyHandleUpdateResponse: Decodable {
    var ok: Bool?
    var handle: String?
}
