import UIKit

/// Scoped to Review. No global bar appearance, no material behind the status bar.
/// The shared reader and full-bleed viewer inherit their own, single canvas.
@MainActor
enum BearyReviewPaper {
    static let page = UIColor { traits in
        if traits.userInterfaceStyle == .dark {
            return UIColor(red: 19 / 255, green: 19 / 255, blue: 17 / 255, alpha: 1)
        }
        return UIColor(red: 253 / 255, green: 252 / 255, blue: 249 / 255, alpha: 1)
    }

    /// Scope the opaque background to the item, including an interrupted pop.
    /// The navigation controller continues to own back actions and accessibility.
    static func apply(to controller: UIViewController) {
        controller.view.backgroundColor = page
        let bar = UINavigationBarAppearance()
        bar.configureWithOpaqueBackground()
        bar.backgroundEffect = nil
        bar.backgroundColor = page
        bar.shadowColor = .clear
        bar.titleTextAttributes = [.foregroundColor: BearyColors.ink]
        let item = controller.navigationItem
        item.standardAppearance = bar
        item.scrollEdgeAppearance = bar
        item.compactAppearance = bar
        item.compactScrollEdgeAppearance = bar
    }

    /// iOS 26 adds an independent scroll edge. Our headers sit on opaque paper.
    static func keepTopClear(_ scrollView: UIScrollView) {
        if #available(iOS 26.0, *) {
            scrollView.topEdgeEffect.isHidden = true
        }
    }

    /// The catalog already contains each title at its display size and scale.
    /// Keep the original alpha mask instead of redrawing it at a different size.
    enum TitleGlyph: String {
        case week = "review_week"
        case heat = "review_heat"
        case anniversary = "review_anniversary"
        case memory = "review_memory"
        case year = "review_year"
        case photos = "review_photos"
        case people = "review_people"
        case map = "review_map"

        var size: CGFloat { self == .year ? 32 : 24 }
        @MainActor var image: UIImage? { UIImage(named: rawValue)?.withRenderingMode(.alwaysTemplate) }
    }

    static func glyph(_ title: TitleGlyph) -> UIImageView {
        glyph(image: title.image, size: title.size)
    }

    static func glyph(_ name: String) -> UIImageView {
        glyph(image: BearyIconImages.image(named: name, pointSize: 24), size: 24)
    }

    private static func glyph(image: UIImage?, size: CGFloat) -> UIImageView {
        let mark = BearyIconImageView.make(image: image)
        mark.contentMode = .scaleAspectFit
        mark.tintColor = BearyColors.ink
        mark.isAccessibilityElement = false
        NSLayoutConstraint.activate([
            mark.widthAnchor.constraint(equalToConstant: size).bearyPriority998(),
            mark.heightAnchor.constraint(equalToConstant: size).bearyPriority998(),
        ])
        return mark
    }
}
