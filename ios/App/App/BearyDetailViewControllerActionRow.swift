import UIKit

// O-2 拆分：拒绝动效（自 BearyDetailViewController.swift 纯搬移，零行为变化）

extension BearyDetailViewController {

    func playDenyShake(on button: UIButton) {
        BearyIconMotion.playDenyShake(on: button, key: "bearyDetailDenyShake")
    }
}
