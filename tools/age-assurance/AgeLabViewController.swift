// Separate, empty development target only. Build flags cannot prove that
// the operator is using an authorized synthetic Sandbox account.
#if DEBUG && DAR_LAB && BEARY_DAR_SDK_CHECK && os(iOS) && canImport(DeclaredAgeRange) && !targetEnvironment(simulator) && !targetEnvironment(macCatalyst)
import UIKit

@available(iOS 26.4, *)
@MainActor
final class AgeLabViewController: UIViewController {
    private let result = UILabel()
    private let button = UIButton(type: .system)
    private var work: Task<Void, Never>?
    private var used = false
    private var revoked = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        result.numberOfLines = 0
        result.font = .preferredFont(forTextStyle: .body)
        result.adjustsFontForContentSizeCategory = true
        result.text = "仅供已确认的 Apple 沙盒测试身份使用"
        button.setTitle("读取沙盒年龄段", for: .normal)
        button.addTarget(self, action: #selector(readOnce), for: .touchUpInside)
        let stack = UIStackView(arrangedSubviews: [button, result])
        stack.axis = .vertical
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor)
        ])
        for name in [UIScene.willDeactivateNotification, UIScene.didDisconnectNotification,
                     UIApplication.willResignActiveNotification, UIWindow.didResignKeyNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(revoke(_:)), name: name, object: nil)
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if used && viewIfLoaded?.window?.rootViewController !== self { clearResult() }
    }

    @objc private func revoke(_ notification: Notification) {
        if let window = notification.object as? UIWindow, window !== viewIfLoaded?.window { return }
        guard used else { return }
        clearResult()
    }

    private func clearResult() {
        revoked = true
        work?.cancel()
        work = nil
        result.text = "结果已清除，请重新启动沙盒"
    }

    @objc private func readOnce() {
        guard !used, Bundle.main.bundleIdentifier?.hasSuffix(".AgeLab") == true,
              Bundle.main.object(forInfoDictionaryKey: "DARIsolatedSandbox") as? Bool == true,
              let window = viewIfLoaded?.window, let scene = window.windowScene,
              valid(window, scene), BearyAgeUI.settled(self) else {
            if !used { result.text = "未取得年龄段（未知）" }
            return
        }
        used = true
        button.isEnabled = false
        result.text = "等待系统返回"
        work = Task { @MainActor [weak self, weak window, weak scene] in
            guard let self else { return }
            defer { self.work = nil }
            guard let window, let scene, self.valid(window, scene),
                  BearyAgeUI.settled(self) else { self.clearResult(); return }
            let outcome = (try? await BearyDeclaredAgeAdapter().request(in: self)) ?? .failed
            guard self.valid(window, scene) else { self.clearResult(); return }
            switch outcome {
            case .shared(.under13): self.result.text = "未满 13 岁"
            case .shared(.from13To15): self.result.text = "13 至 15 岁"
            case .shared(.from16To17): self.result.text = "16 至 17 岁"
            case .shared(.atLeast18): self.result.text = "18 岁及以上"
            case .shared(.unknown), .unknown: self.result.text = "未取得年龄段（未知）"
            case .declined: self.result.text = "未同意共享年龄段（未知）"
            case .inapplicable: self.result.text = "当前不需要查询年龄段"
            case .failed: self.result.text = "暂无法获取年龄段（未知）"
            case .alreadyRequested: self.result.text = "本次启动已请求过年龄段"
            }
        }
    }

    private func valid(_ window: UIWindow, _ scene: UIWindowScene) -> Bool {
        !revoked && !Task.isCancelled && scene.activationState == .foregroundActive &&
            window.isKeyWindow && !window.isHidden && window.windowScene === scene &&
            window.rootViewController === self && viewIfLoaded?.window === window
    }
}
#endif
