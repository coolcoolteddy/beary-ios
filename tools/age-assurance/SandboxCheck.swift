// Only for a separate, manually authorized development lab target.
// No entry point, automatic action or production target membership.
#if DEBUG && DAR_LAB && BEARY_DAR_SDK_CHECK && os(iOS) && !targetEnvironment(simulator) && !targetEnvironment(macCatalyst)
import UIKit

@available(iOS 26.4, *)
@MainActor
final class SandboxCheck {
    private var used = false
    private var interrupted = false

    func invalidate() { interrupted = true }

    // Call once from a manual action in a fresh, empty lab process.
    func compare(in host: UIViewController, expected: BearyAgeBand) async -> Bool? {
        guard !used, !interrupted, expected != .unknown,
              Bundle.main.object(forInfoDictionaryKey: "DARIsolatedSandbox") as? Bool == true,
              Bundle.main.bundleIdentifier?.hasSuffix(".AgeLab") == true,
              let window = host.viewIfLoaded?.window, let scene = window.windowScene else { return nil }
        @MainActor func ready() -> Bool {
            !Task.isCancelled && !interrupted && scene.activationState == .foregroundActive &&
                window.windowScene === scene && window.isKeyWindow && !window.isHidden &&
                window.rootViewController === host && host.viewIfLoaded?.window === window &&
                BearyAgeUI.settled(host)
        }
        guard ready() else { return nil }
        used = true
        do {
            let service = BearyDeclaredAgeAdapter()
            // Deliberately exercise the four synthetic ranges independent of
            // regional eligibility. Never substitute this for production gating.
            let band = try await service.request(in: host)
            guard ready(), band != .unknown else { return nil }
            return band == expected
        } catch { return nil }
    }
}
#endif
