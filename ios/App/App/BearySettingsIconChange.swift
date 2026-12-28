import Foundation

/// A Settings-initiated icon request has one completion owner. UIKit's
/// callback may be off-main; verify the actual icon on main, not just error.
/// Settings and backup restore share this gate. Seasonal auto-apply stays separate.
final class BearySettingsIconChange {
    enum Outcome: Equatable { case unchanged, changed, failed }
    static let shared = BearySettingsIconChange()
    static let didFinishNotification = Notification.Name("bearySettingsIconChangeDidFinish")
    private var active: UUID?
    var isPending: Bool { active != nil }

    @discardableResult
    func start(target: String?, current: @escaping () -> String?, canChange: Bool,
               request: (String?, @escaping (Error?) -> Void) -> Void,
               completion: @escaping (Outcome) -> Void) -> Bool {
        dispatchPrecondition(condition: .onQueue(.main))
        guard active == nil else { return false }
        let token = UUID()
        active = token
        let finish: (Outcome) -> Void = { outcome in
            guard self.active == token else { return }
            self.active = nil
            completion(outcome)
        }
        if current() == target {
            finish(.unchanged)
        } else if !canChange {
            finish(.failed)
        } else {
            request(target) { error in
                DispatchQueue.main.async {
                    guard self.active == token else { return }
                    finish(error == nil && current() == target ? .changed : .failed)
                }
            }
        }
        return true
    }
}
