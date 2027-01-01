import UIKit
import SwiftUI

// The full catalog is a separate screen, not another purchase flow. Keep the
// presenting wall (including its selection and scroll position) alive.
final class BearyPlusBenefitsViewController: UIViewController, UIViewControllerTransitioningDelegate, UIGestureRecognizerDelegate {
    private var driver: UIPercentDrivenInteractiveTransition?
    private var started: CFTimeInterval = 0
    private let edge = UIPanGestureRecognizer()
    private var host: UIHostingController<TwilightCatalog>?

    override func viewDidLoad() {
        super.viewDidLoad()
        let child = UIHostingController(rootView: catalog())
        child.view.backgroundColor = .clear
        addChild(child)
        child.view.frame = view.bounds
        child.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(child.view)
        child.didMove(toParent: self)
        host = child
        edge.maximumNumberOfTouches = 1
        edge.delegate = self
        edge.addTarget(self, action: #selector(track(_:)))
        view.addGestureRecognizer(edge)
        NotificationCenter.default.addObserver(self, selector: #selector(reload),
            name: BearyPlusBenefitsStore.didUpdateNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(cancelPan),
            name: UIApplication.willResignActiveNotification, object: nil)
    }

    private func catalog() -> TwilightCatalog {
        let store = BearyPlusBenefitsStore.shared
        return TwilightCatalog(current: store.currentBenefits, planned: store.plannedBenefits) { [weak self] in
            self?.close()
        }
    }

    @objc private func reload() { host?.rootView = catalog() }

    private func close() {
        guard !isBeingDismissed, !isBeingPresented, driver == nil else { return }
        dismiss(animated: BearyMotion.animated(true))
    }

    override func accessibilityPerformEscape() -> Bool { close(); return true }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        let x = touch.location(in: view).x
        return x >= 0 && x <= 24 && !isBeingPresented && !isBeingDismissed && driver == nil
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        let v = edge.velocity(in: view)
        return v.x > abs(v.y) && transitionCoordinator == nil && presentingViewController != nil
    }

    @objc private func cancelPan() {
        driver?.cancel()
        driver = nil
    }

    @objc private func track(_ pan: UIPanGestureRecognizer) {
        let distance = max(0, pan.translation(in: view).x)
        let progress = min(1, distance / max(1, view.bounds.width))
        switch pan.state {
        case .began:
            started = CACurrentMediaTime()
            guard BearyMotion.animated(true), !UIAccessibility.isReduceMotionEnabled else { return }
            let interaction = UIPercentDrivenInteractiveTransition()
            interaction.completionCurve = .easeOut
            driver = interaction
            dismiss(animated: true)
        case .changed: driver?.update(progress)
        case .ended:
            let elapsed = max(0.001, CACurrentMediaTime() - started)
            let finish = progress > 0.36 || (progress > 0.08 && Double(distance) / elapsed > 480)
            guard let interaction = driver else { if finish { close() }; return }
            let remaining = Double(finish ? 1 - progress : progress)
            interaction.completionSpeed = CGFloat(max(0.01, min(1, 0.34 * remaining / 0.145)))
            if finish { interaction.finish() } else { interaction.cancel() }
            driver = nil
        case .failed, .cancelled: cancelPan()
        default: break
        }
    }

    func animationController(forPresented presented: UIViewController, presenting: UIViewController,
                             source: UIViewController) -> UIViewControllerAnimatedTransitioning? {
        CatalogTransition(entering: true)
    }

    func animationController(forDismissed dismissed: UIViewController) -> UIViewControllerAnimatedTransitioning? {
        CatalogTransition(entering: false)
    }

    func interactionControllerForDismissal(using animator: UIViewControllerAnimatedTransitioning)
        -> UIViewControllerInteractiveTransitioning? { driver }
}

@MainActor private final class CatalogTransition: NSObject, UIViewControllerAnimatedTransitioning {
    let entering: Bool
    init(entering: Bool) { self.entering = entering }

    func transitionDuration(using transitionContext: UIViewControllerContextTransitioning?) -> TimeInterval {
        UIAccessibility.isReduceMotionEnabled ? 0 : 0.34
    }

    private var active: UIViewPropertyAnimator?

    func animateTransition(using context: UIViewControllerContextTransitioning) {
        interruptibleAnimator(using: context).startAnimation()
    }

    func interruptibleAnimator(using context: UIViewControllerContextTransitioning) -> UIViewImplicitlyAnimating {
        if let active { return active }
        guard let source = context.viewController(forKey: .from),
              let destination = context.viewController(forKey: .to),
              let from = context.view(forKey: .from) ?? source.viewIfLoaded,
              let to = context.view(forKey: .to) ?? destination.viewIfLoaded else {
            let cancelled = UIViewPropertyAnimator(duration: 0, curve: .linear, animations: {})
            cancelled.addCompletion { _ in context.completeTransition(false) }
            active = cancelled
            return cancelled
        }
        let container = context.containerView
        let page = entering ? to : from
        let base = entering ? from : to
        let contextual = (entering ? destination : source).modalPresentationStyle == .overCurrentContext
        // A contextual presentation retains the paywall in its sheet. Do not
        // reparent, resize or remove that existing view on a cancelled return.
        let ownsDestination = entering || !contextual || to.superview == nil
        if ownsDestination {
            to.frame = context.finalFrame(for: destination)
            if entering { container.addSubview(to) }
            else { container.insertSubview(to, belowSubview: from) }
        } else if to.superview === container {
            container.insertSubview(to, belowSubview: from)
        }
        let shade = UIView(frame: contextual ? page.frame : container.bounds)
        shade.isUserInteractionEnabled = false
        shade.backgroundColor = UIColor(red: 16/255, green: 13/255, blue: 32/255, alpha: 1)
        container.insertSubview(shade, belowSubview: page)
        let width = contextual ? page.bounds.width : container.bounds.width
        let duration = transitionDuration(using: context)
        func draw(_ p: CGFloat) {
            page.transform = CGAffineTransform(translationX: p * width, y: 0)
            base.transform = CGAffineTransform(translationX: (p - 1) * 0.24 * width, y: 0)
            shade.alpha = (1 - p) * 0.12
        }
        draw(entering ? 1 : 0)
        let end: CGFloat = entering ? 0 : 1
        let animator = UIViewPropertyAnimator(duration: duration,
            controlPoint1: CGPoint(x: 0.2, y: 0.83), controlPoint2: CGPoint(x: 0.23, y: 1)) { draw(end) }
        animator.addCompletion { [weak self] _ in
            self?.active = nil
            let complete = !context.transitionWasCancelled
            shade.removeFromSuperview()
            if !complete && ownsDestination { to.removeFromSuperview() }
            context.completeTransition(complete)
            from.transform = .identity
            to.transform = .identity
        }
        active = animator
        return animator
    }
}

private struct CatalogPosition: PreferenceKey {
    static var defaultValue: CGFloat { 0 }
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

private struct CatalogBounds: PreferenceKey {
    static var defaultValue: CGRect { .zero }
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) { value = nextValue() }
}

// Twilight's optical spacing follows the approved catalog artwork.
private enum CatalogSpace {
    static let columnGap: CGFloat = 3
    static let captionGap: CGFloat = 5
    static let groupTop: CGFloat = 7
    static let tableRowInset: CGFloat = 11
    static let sectionBottom: CGFloat = 17
    static let plannedGap: CGFloat = 18
    static let bottomInset: CGFloat = 21
}

@MainActor private struct TwilightCatalog: View {
    let current: [PlusBenefit]
    let planned: [PlusBenefit]
    let close: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var crownTap = 0
    @State private var offset: CGFloat = 0
    @State private var tableBounds = CGRect.zero

    private var paper: Color { dark ? tint(0x151a27) : .white }
    private var ink: Color { dark ? tint(0xfaf7fc) : tint(0x302737) }
    private var muted: Color { dark ? tint(0xbdbcc9) : tint(0x686271) }
    private var warm: Color { dark ? tint(0xffc398) : tint(0x95481e) }
    private var wash: Color { dark ? tint(0x202532) : tint(0xfff8f1) }
    private var dark: Bool { scheme == .dark }

    private func tint(_ rgb: Int) -> Color {
        Color(red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
    }

    private func l(_ key: String) -> String {
        BearyTwilightCopy.localized("catalog." + key)
    }

    private func art(safe: CGFloat, height: CGFloat) -> some View {
        ZStack {
            Image(decorative: dark ? "TwilightNight" : "TwilightDawn").resizable()
            VStack(spacing: CatalogSpace.captionGap) {
                Image("TwilightMark").resizable().scaledToFit().frame(width: 113)
                    .accessibilityLabel("Beary Plus")
                Button {
                    if !still { crownTap += 1 }
                } label: {
                    Image("TwilightCrown").resizable().scaledToFit().frame(width: 56, height: 52)
                        .rotationEffect(.degrees(3))
                        .keyframeAnimator(initialValue: 0.0, trigger: crownTap) { content, value in
                            content.rotationEffect(.degrees(-9 * value)).offset(y: CGFloat(-4 * value))
                        } keyframes: { _ in
                            LinearKeyframe(1.0, duration: 0.24)
                            LinearKeyframe(0.0, duration: 0.24)
                        }
                }.buttonStyle(.plain).accessibilityLabel(BearyTwilightCopy.localized("crown"))
            }.padding(.top, safe).padding(.bottom, CatalogSpace.bottomInset)
        }.frame(height: height + safe).clipped()
    }

    private func heading(_ width: CGFloat) -> some View {
        HStack(spacing: 0) {
            Text(l("benefit")).frame(maxWidth: .infinity, alignment: .leading)
            Text(BearyTwilightCopy.localized("free")).frame(width: width * 0.31)
            Image("TwilightPlus").renderingMode(.template).resizable().scaledToFit()
                .frame(width: 33, height: 21).foregroundStyle(warm)
                .frame(width: width * 0.25).frame(minHeight: 44)
                .background(wash, in: UnevenRoundedRectangle(topLeadingRadius: 26, topTrailingRadius: 26))
        }.font(.footnote).foregroundStyle(muted).background(paper).accessibilityHidden(true)
    }

    private func words(_ text: String, sub: String?, first: Bool, compact: Bool) -> some View {
        VStack(alignment: first ? .leading : .center, spacing: CatalogSpace.columnGap) {
            Text(verbatim: text).font(type >= .xxLarge ? .body : .system(size: first ? (compact ? 14 : 15) : (compact ? 13 : 14)))
            if let sub { Text(verbatim: sub).font(.caption).foregroundStyle(muted) }
        }.multilineTextAlignment(first ? .leading : .center).fixedSize(horizontal: false, vertical: true)
    }

    private func row(_ item: PlusBenefit, width: CGFloat, compact: Bool, large: Bool,
                     last: Bool, pause: Bool) -> some View {
        let value = BearyTwilightPaywall.entry(item).row
        let feature = words(value.title, sub: value.note, first: true, compact: compact)
            .frame(maxWidth: .infinity, alignment: .leading)
        let free = words(value.free, sub: value.freeNote, first: false, compact: compact)
        let badge = Group {
            if value.usesTick {
                Image("TwilightTick").renderingMode(.template).resizable().frame(width: 17, height: 17)
            } else { words(value.plus, sub: value.plusNote, first: false, compact: compact) }
        }.foregroundStyle(warm).fontWeight(.medium)
        let freeTitle = BearyTwilightCopy.localized("free")
        let plusTitle = "Plus"
        let summary = [value.title, value.note, freeTitle, value.usesTick ? BearyTwilightCopy.localized("no") : value.free, value.freeNote,
                       plusTitle, value.plus, value.plusNote].compactMap { $0 }.joined(separator: ", ")
        return Group {
            if large {
                VStack(alignment: .leading, spacing: BearySpace.tightGap) {
                    feature.bold()
                    HStack(alignment: .top, spacing: BearySpace.xs) {
                        VStack { Text(freeTitle).font(.caption); free }.frame(maxWidth: .infinity).foregroundStyle(muted)
                        VStack { Text(plusTitle).font(.caption); badge }.padding(BearySpace.sm)
                            .frame(maxWidth: .infinity).background(wash, in: RoundedRectangle(cornerRadius: BearyCorners.groupedCard))
                    }
                }.padding(.vertical, BearySpace.compactInset)
            } else {
                HStack(spacing: 0) {
                    feature.padding(.trailing, CatalogSpace.columnGap)
                    free.padding(.horizontal, CatalogSpace.columnGap).frame(width: width * 0.31).foregroundStyle(muted)
                    badge.padding(.horizontal, CatalogSpace.columnGap).frame(width: width * 0.25)
                }.padding(.vertical, CatalogSpace.tableRowInset).frame(minHeight: 56)
                    .background(alignment: .trailing) {
                        let radius: CGFloat = last ? 26 : 0
                        UnevenRoundedRectangle(bottomLeadingRadius: radius, bottomTrailingRadius: radius)
                            .fill(wash).frame(width: width * 0.25)
                    }
                    .overlay(alignment: .topLeading) {
                        if pause { ink.opacity(0.09).frame(width: max(0, width * 0.75 - 12), height: 1) }
                    }
            }
        }.accessibilityElement(children: .ignore).accessibilityLabel(Text(verbatim: summary))
    }

    private func caption(_ item: PlusBenefit, future: Bool) -> some View {
        VStack(alignment: .leading, spacing: BearySpace.tightGap) {
            if future { Divider().padding(.bottom, CatalogSpace.plannedGap); Text(l("planned")).font(.footnote).foregroundStyle(muted) }
            Text(verbatim: item.title).font(.subheadline.weight(.semibold))
            Text(verbatim: item.desc).font(.callout).foregroundStyle(muted).fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, future ? 10 : 24)
    }

    var body: some View {
        GeometryReader { proxy in
            let safe = proxy.safeAreaInsets.top
            let top = safe + 52
            let column = BearyDesktop.isWide(proxy.size.width) ? min(proxy.size.width, BearyDesktop.columnWidth) : proxy.size.width
            let compact = column < 350 || proxy.size.height + safe + proxy.safeAreaInsets.bottom <= 700
            let hero: CGFloat = compact ? 130 : 153
            let width = max(1, column - (compact ? 32 : 50))
            let large = type >= .xxLarge || width < 265
            let rows = current.filter { $0.id != "support" }
            let condensed = offset >= hero + 7 - 52 - 2
            ZStack(alignment: .top) {
                paper
                ScrollView {
                    VStack(spacing: 0) {
                        art(safe: safe, height: hero)
                        Text(l("all")).font(compact ? .title3.bold() : .title2.bold())
                            .padding(.top, CatalogSpace.groupTop).padding(.bottom, BearySpace.xs).accessibilityAddTraits(.isHeader)
                        Text(String(format: l("count"), current.count)).font(.footnote)
                            .foregroundStyle(muted).padding(.bottom, CatalogSpace.sectionBottom)
                        VStack(spacing: 0) {
                            if !large && !rows.isEmpty {
                                heading(width).frame(minHeight: 44)
                                    .offset(y: min(max(0, top - tableBounds.minY), max(0, tableBounds.height - 44)))
                                    .zIndex(1)
                            }
                            Group {
                                ForEach(Array(rows.enumerated()), id: \.element.id) { index, item in
                                    row(item, width: width, compact: compact, large: large,
                                        last: index == rows.count - 1, pause: [3, 6, 9, 11].contains(index))
                                }
                            }
                        }.frame(width: width)
                            .background(GeometryReader { g in
                                Color.clear.preference(key: CatalogBounds.self, value: g.frame(in: .named("catalog")))
                            })
                        VStack(spacing: 0) {
                            ForEach(current.filter { $0.id == "support" }, id: \.id) { caption($0, future: false) }
                            ForEach(planned, id: \.id) { caption($0, future: true) }
                            if current.isEmpty && planned.isEmpty {
                                Text(NSLocalizedString("plus.benefits.empty", comment: "")).foregroundStyle(muted)
                            }
                        }.frame(width: width).padding(.bottom, 50 + proxy.safeAreaInsets.bottom)
                    }.frame(width: column)
                        .background(GeometryReader { g in
                            Color.clear.preference(key: CatalogPosition.self, value: -g.frame(in: .named("catalog")).minY)
                        })
                }.coordinateSpace(name: "catalog")
                    .onPreferenceChange(CatalogBounds.self) { tableBounds = $0 }
                    .onPreferenceChange(CatalogPosition.self) { offset = $0 }
                if condensed {
                    Text(l("all")).font(.headline).padding(.top, safe)
                        .frame(maxWidth: .infinity).frame(height: top).background(paper).accessibilityHidden(true)
                }
                let onSky = !(condensed || offset > hero + safe - 85)
                BearyTwilightNavGlassButton(makeButton: { BearyTwilightNavGlassButton.makeNavigationButton(.back) },
                                            accessibilityName: l("back"),
                                            foreground: onSky ? .white : UIColor(ink), onSky: onSky,
                                            action: close)
                    .frame(width: 44, height: 44)
                    .padding(.top, safe + BearySpace.xs).padding(.leading, BearySpace.tightGap)
                    .frame(width: column, alignment: .leading)
            }.foregroundStyle(ink).ignoresSafeArea()
        }
    }
}
