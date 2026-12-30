import UIKit
import ObjectiveC

/// Shared binding owns no concrete view controller dependency. The App can
/// opt into one-shot refresh on physical row invalidation, while the
/// hostless CoreTests target can exercise the same binding in isolation.
protocol BearyBatchRowInvalidationOwner: AnyObject {
    func scheduleAccessibilityEntryRefresh()
}

/// One physical row configuration. A pinned copy and its dated copy have
/// independent controls. Selection membership stays in the selector.
final class BearyBatchRowBinding: NSObject {
    private static var key: UInt8 = 0
    private weak var owner: AnyObject?
    private(set) weak var row: UIView?
    let entryID: String
    private(set) var check: UIView?
    private var fade: UUID?

    private init(row: UIView, entryID: String, owner: AnyObject) {
        self.row = row
        self.entryID = entryID
        self.owner = owner
    }

    static func bind(_ row: UIView, entryID: String, owner: AnyObject) -> BearyBatchRowBinding {
        if let old = current(row) {
            if old.entryID == entryID, old.owner === owner { return old }
            // A different model already owns the row. Never restore the old
            // accessibility snapshot into a new configuration.
            old.detach(restore: old.entryID == entryID)
        }
        let binding = BearyBatchRowBinding(row: row, entryID: entryID, owner: owner)
        objc_setAssociatedObject(row, &key, binding, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return binding
    }

    private static func current(_ row: UIView) -> BearyBatchRowBinding? {
        objc_getAssociatedObject(row, &key) as? BearyBatchRowBinding
    }

    /// Called before configure / prepareForReuse, including A -> A.
    static func invalidate(_ row: UIView) {
        guard let binding = current(row) else { return }
        let owner = binding.owner as? BearyBatchRowInvalidationOwner
        binding.detach(restore: true)
        // Stack rows are explicitly reinstalled on publication. A table cell
        // may instead configure in place while still visible.
        if row is UITableViewCell { owner?.scheduleAccessibilityEntryRefresh() }
    }

    private func detach(restore: Bool) {
        guard let row, Self.current(row) === self else { return }
        removeCheck()
        clearActions(restore: restore)
        objc_setAssociatedObject(row, &Self.key, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        self.row = nil
    }

    func showCheck(make: () -> UIView) -> UIView? {
        guard let row else { return nil }
        fade = nil
        if let check, check.superview === row { return check }
        let view = make()
        row.addSubview(view)
        check = view
        return view
    }

    func beginFade() -> UUID? {
        guard check != nil, fade == nil else { return nil }
        let ticket = UUID()
        fade = ticket
        return ticket
    }

    func finishFade(_ ticket: UUID) {
        if fade == ticket { removeCheck() }
    }

    func removeCheck() {
        fade = nil
        if check?.superview === row { check?.removeFromSuperview() }
        check = nil
    }

    private final class Action {
        let custom: UIAccessibilityCustomAction
        let selecting: Bool
        var traits: UIAccessibilityTraits
        var value: String?
        var writtenTraits: UIAccessibilityTraits?
        var writtenValue: String?

        init(_ custom: UIAccessibilityCustomAction, element: UIView, selecting: Bool) {
            self.custom = custom
            self.selecting = selecting
            traits = element.accessibilityTraits
            value = element.accessibilityValue
        }
    }

    private let actions = NSMapTable<UIView, Action>.weakToStrongObjects()

    private func owns(_ custom: UIAccessibilityCustomAction, on element: UIView) -> Bool {
        guard let row, element === row || element.isDescendant(of: row),
              actions.object(forKey: element)?.custom === custom else { return false }
        return element.accessibilityCustomActions?.contains { $0 === custom } == true
    }

    private func clear(_ element: UIView, restore: Bool) {
        guard let old = actions.object(forKey: element) else { return }
        if element.accessibilityCustomActions?.contains(where: { $0 === old.custom }) == true {
            if restore, old.selecting, owns(old.custom, on: element) {
                if old.writtenTraits == element.accessibilityTraits { element.accessibilityTraits = old.traits }
                if old.writtenValue == element.accessibilityValue { element.accessibilityValue = old.value }
            }
            element.accessibilityCustomActions = element.accessibilityCustomActions?.filter { $0 !== old.custom }
        }
        actions.removeObject(forKey: element)
    }

    func clearActions(restore: Bool = true) {
        for case let element as UIView in actions.keyEnumerator().allObjects {
            clear(element, restore: restore)
        }
    }

    /// A nil selection installs the entry action only. An outside action
    /// replacement revokes this snapshot even if the cell and ID stayed equal.
    func update(_ element: UIView, name: String, selected: Bool?, value: String?,
                invoke: @escaping () -> Bool) {
        guard let row, element === row || element.isDescendant(of: row) else { return }
        let selecting = selected != nil
        if let old = actions.object(forKey: element),
           old.selecting != selecting || !owns(old.custom, on: element) {
            clear(element, restore: true)
        }
        if actions.object(forKey: element) == nil {
            let custom = UIAccessibilityCustomAction(name: name) { [weak self, weak element] action in
                guard let self, let element, self.owns(action, on: element) else { return false }
                return invoke()
            }
            actions.setObject(Action(custom, element: element, selecting: selecting), forKey: element)
            element.accessibilityCustomActions = (element.accessibilityCustomActions ?? []) + [custom]
        }
        guard let selected, let action = actions.object(forKey: element) else { return }
        if let last = action.writtenTraits, element.accessibilityTraits != last {
            action.traits = element.accessibilityTraits
        }
        if let last = action.writtenValue, element.accessibilityValue != last {
            action.value = element.accessibilityValue
        }
        var traits = element.accessibilityTraits
        traits.insert(.button)
        if selected { traits.insert(.selected) } else { traits.remove(.selected) }
        action.writtenTraits = traits
        action.writtenValue = value
        element.accessibilityTraits = traits
        element.accessibilityValue = value
    }
}
