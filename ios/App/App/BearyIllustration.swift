import UIKit

/// 静态插图独立于单色图标。大小为设计点数，外观和倍率由当前视图决定。
enum BearyIllustration: String, CaseIterable {
    case search, leaf, clipnote, foldmap, seed
    case notice, upgrade, reminder, backup, calendar
    case mcpRobot = "mcp_robot"
    case theme
    case camera, suitcase, film, binder, compass

    var side: CGFloat {
        switch self {
        case .mcpRobot: return 76
        case .theme, .camera, .suitcase, .film, .binder, .compass: return 88
        case .leaf: return 52
        case .clipnote, .foldmap, .seed: return 48
        case .calendar, .search, .notice, .upgrade, .reminder, .backup: return 72
        }
    }

    static func searchResult(for query: String) -> Self? {
        query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : .search
    }

    static func mapResult(complete: Bool, loading: Bool, hasEntries: Bool, hasGroups: Bool) -> Self? {
        complete && !loading && hasEntries && !hasGroups ? .foldmap : nil
    }

    static func mcpFirstConnection(confirmedEmpty: Bool, isCreating: Bool, hasFreshKey: Bool) -> Self? {
        confirmedEmpty && !isCreating && !hasFreshKey ? .mcpRobot : nil
    }

    @MainActor
    func image(for traits: UITraitCollection, in bundle: Bundle = .main) -> UIImage? {
        UIImage(named: "beary_art_\(rawValue)", in: bundle, compatibleWith: traits)?.withRenderingMode(.alwaysOriginal)
    }

    @MainActor
    func install(in container: UIView, bundle: Bundle = .main) -> UIImageView? {
        guard let image = self.image(for: container.traitCollection, in: bundle) else { return nil }
        let art = UIImageView(image: image)
        art.translatesAutoresizingMaskIntoConstraints = false
        art.contentMode = .scaleAspectFit
        art.isUserInteractionEnabled = false
        art.isAccessibilityElement = false
        art.accessibilityElementsHidden = true
        container.addSubview(art)
        NSLayoutConstraint.activate([
            art.widthAnchor.constraint(equalToConstant: side),
            art.heightAnchor.constraint(equalToConstant: side),
            art.centerXAnchor.constraint(equalTo: container.centerXAnchor),
        ])
        art.registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitDisplayScale.self]) {
            (view: UIImageView, _: UITraitCollection) in
            view.image = self.image(for: view.traitCollection, in: bundle)
        }
        return art
    }
}

/// 只替换图标槽内的装饰，保留原约束。缺图或退出空态时复原。
@MainActor
final class BearyEmptyIllustration {
    private var current: BearyIllustration?
    private var imageView: UIImageView?
    var isInstalled: Bool { imageView != nil }

    func update(_ next: BearyIllustration?, in container: UIView, bundle: Bundle = .main) {
        guard current != next else { return }
        imageView?.removeFromSuperview()
        imageView = next?.install(in: container, bundle: bundle)
        imageView?.centerYAnchor.constraint(equalTo: container.centerYAnchor).isActive = true
        current = isInstalled ? next : nil
    }
}
