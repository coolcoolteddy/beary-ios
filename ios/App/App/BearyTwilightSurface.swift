import SwiftUI
import UIKit

/// Explicit keys for the separate BearyTwilight strings table.
enum BearyTwilightCopy {
    private static let keys: [String: String] = [
        "catalog.all": "plus.catalog.all",
        "catalog.count": "plus.catalog.count",
        "catalog.planned": "plus.catalog.planned",
        "catalog.back": "plus.catalog.back",
        "catalog.benefit": "plus.catalog.benefit",
        "catalog.video": "plus.catalog.video",
        "catalog.videoNote": "plus.catalog.videoNote",
        "catalog.attachment": "plus.catalog.attachment",
        "catalog.image": "plus.catalog.image",
        "catalog.books": "plus.catalog.books",
        "catalog.tags": "plus.catalog.tags",
        "catalog.trash": "plus.catalog.trash",
        "catalog.record": "plus.catalog.record",
        "catalog.star": "plus.catalog.star",
        "catalog.ordinary": "plus.catalog.ordinary",
        "catalog.snapshotFree": "plus.catalog.snapshotFree",
        "catalog.privacy": "plus.catalog.privacy",
        "catalog.mcp": "plus.catalog.mcp",
        "catalog.widget": "plus.catalog.widget",
        "crown": "plus.twilight.crown",
        "more": "plus.twilight.more",
        "free": "plus.twilight.free",
        "pin": "plus.twilight.pin",
        "count": "plus.twilight.count",
        "unlimited": "plus.twilight.unlimited",
        "cover": "plus.twilight.cover",
        "annual": "plus.twilight.annual",
        "pages": "plus.twilight.pages",
        "full": "plus.twilight.full",
        "snapshot": "plus.twilight.snapshot",
        "yes": "plus.twilight.yes",
        "no": "plus.twilight.no",
        "loading": "plus.twilight.loading",
        "monthly": "plus.twilight.monthly",
        "yearly": "plus.twilight.yearly",
        "lifetime": "plus.twilight.lifetime",
        "lifetimeActive": "plus.twilight.lifetimeActive",
        "unitUnlimited": "plus.twilight.unitUnlimited",
        "videoLimit": "plus.twilight.videoLimit",
        "imageDefault": "plus.twilight.imageDefault",
        "imageAll": "plus.twilight.imageAll",
        "minutes": "plus.twilight.minutes",
        "days": "plus.twilight.days",
        "small": "plus.twilight.small",
        "allSizes": "plus.twilight.allSizes",
        "iconsFree": "plus.twilight.iconsFree",
        "iconsPlus": "plus.twilight.iconsPlus",
        "extraBooks": "plus.twilight.extraBooks",
        "moreCount": "plus.twilight.moreCount",
    ]

    static func localized(_ shortKey: String) -> String {
        guard let key = keys[shortKey] else {
            assertionFailure("Unknown Twilight localization key")
            return shortKey
        }
        return NSLocalizedString(key, tableName: "BearyTwilight", comment: "")
    }
}

/// Bridge the two Twilight navigation controls to the same interactive
/// native glass circle used by the rest of Beary. It retains the system
/// material fallback on iOS 17–25 and keeps the visual and hit size at 44pt.
@MainActor struct BearyTwilightNavGlassButton: UIViewRepresentable {
    // The app supplies its real glass control; this bridge also builds in the hostless renderer.
    let makeButton: @MainActor () -> UIButton
    let accessibilityName: String
    let foreground: UIColor
    let onSky: Bool
    var enabled = true
    let action: () -> Void

    @MainActor final class Coordinator: NSObject {
        var action: () -> Void

        init(action: @escaping () -> Void) {
            self.action = action
        }

        @objc func tapped() { action() }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(action: action)
    }

    func makeUIView(context: Context) -> UIButton {
        let button = makeButton()
        button.addTarget(context.coordinator, action: #selector(Coordinator.tapped), for: .touchUpInside)
        return button
    }

    func updateUIView(_ button: UIButton, context: Context) {
        context.coordinator.action = action
        button.accessibilityLabel = accessibilityName
        if button.isEnabled != enabled { button.isEnabled = enabled }
        // The sky is always dark enough for the white opening glyph. Match
        // the fallback material to that context too (including Reduce Transparency).
        let style: UIUserInterfaceStyle = onSky ? .dark : .unspecified
        if button.overrideUserInterfaceStyle != style { button.overrideUserInterfaceStyle = style }
        if button.tintColor != foreground { button.tintColor = foreground }
    }
}

// Only the existing crown image owns the foil. The mask is the PNG's
// real alpha (not its hit rectangle), aligned to the aspect-fit image.
// The image remains the host's original unlock-animation anchor.
@MainActor private final class BearyTwilightCrownView: UIView {
    let image = UIImageView(image: UIImage(named: "TwilightCrown"))
    private let foil = CALayer()
    private let alphaMask = CALayer()
    private let sweep = CAGradientLayer()
    private var lastTrigger: Int
    private let animationKey = "twilight.crown.foil"

    init(trigger: Int) {
        lastTrigger = trigger
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        image.contentMode = .scaleAspectFit
        image.frame = bounds
        image.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(image)
        foil.masksToBounds = true
        foil.opacity = 0
        alphaMask.contents = image.image?.cgImage
        alphaMask.contentsScale = image.image?.scale ?? 1
        alphaMask.contentsGravity = .resizeAspect
        foil.mask = alphaMask
        // Each point sees warm gold, a pale highlight, then a hint
        // of cyan as the diagonal sweeps left to right. Keep texture
        // visible beneath the translucent stops (no background tint).
        let cyan = UIColor(red: 160.0/255.0, green: 237.0/255.0, blue: 252.0/255.0, alpha: 1)
        let gold = UIColor(red: 1, green: 201.0/255.0, blue: 116.0/255.0, alpha: 1)
        sweep.colors = [
            cyan.withAlphaComponent(0).cgColor,
            cyan.withAlphaComponent(0.10).cgColor,
            cyan.withAlphaComponent(0.42).cgColor,
            UIColor.white.withAlphaComponent(0.62).cgColor,
            gold.withAlphaComponent(0.46).cgColor,
            gold.withAlphaComponent(0.10).cgColor,
            gold.withAlphaComponent(0).cgColor
        ]
        sweep.locations = [0, 0.16, 0.37, 0.50, 0.63, 0.84, 1]
        foil.addSublayer(sweep)
        image.layer.addSublayer(foil)
        NotificationCenter.default.addObserver(self, selector: #selector(motionGateChanged(_:)),
                                               name: UIApplication.willResignActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(motionGateChanged(_:)),
                                               name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
    }

    required init?(coder: NSCoder) { return nil }

    deinit { NotificationCenter.default.removeObserver(self) }

    // Stop immediately on the main thread; a notification delivered from
    // another queue must not write UIKit/Core Animation state off-main.
    @objc nonisolated private func motionGateChanged(_ notification: Notification) {
        if Thread.isMainThread { MainActor.assumeIsolated { stopFoil() } }
        else { DispatchQueue.main.async { [weak self] in self?.stopFoil() } }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard foil.frame != image.bounds else { return }
        stopFoil()
        let size = image.bounds.size
        let bandWidth = size.width * 0.92
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        foil.frame = image.bounds
        alphaMask.frame = foil.bounds
        sweep.bounds = CGRect(x: 0, y: 0, width: bandWidth, height: size.height)
        // The preview's light follows x + .34y: a slanted band,
        // rather than a horizontal wash or a pulsing white crown.
        let tilt = size.height > 0 ? 0.34 * bandWidth / size.height : 0
        sweep.startPoint = CGPoint(x: 0, y: 0.5 - tilt / 2)
        sweep.endPoint = CGPoint(x: 1, y: 0.5 + tilt / 2)
        sweep.position = CGPoint(x: size.width * 1.65, y: size.height / 2)
        CATransaction.commit()
    }

    func updateFoil(trigger: Int, allowed: Bool) {
        let changed = lastTrigger != trigger
        lastTrigger = trigger  // consume blocked taps; never replay them
        guard allowed, window != nil, !UIAccessibility.isReduceMotionEnabled,
              UIApplication.shared.applicationState == .active else { stopFoil(); return }
        guard changed else { return }
        layoutIfNeeded()
        let size = foil.bounds.size
        guard size.width > 0, size.height > 0, alphaMask.contents != nil else { return }
        // One named, non-repeating CA animation; another tap replaces
        // it rather than stacking highlights or adding delayed work.
        stopFoil()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // The final model state is fully transparent. The temporary
        // opacity animation exists only while the single sweep is running.
        foil.opacity = 0
        sweep.position = CGPoint(x: size.width * 1.65, y: size.height / 2)
        CATransaction.commit()
        let flash = CABasicAnimation(keyPath: "position.x")
        flash.fromValue = size.width * -0.65
        flash.toValue = size.width * 1.65
        flash.duration = 0.65
        flash.timingFunction = CAMediaTimingFunction(name: .linear)
        let visible = CABasicAnimation(keyPath: "opacity")
        visible.fromValue = 1
        visible.toValue = 1
        visible.duration = flash.duration
        // Both animations have the same transaction, duration, and name
        // on their respective layers. Default removal returns to opacity 0.
        CATransaction.begin()
        sweep.add(flash, forKey: animationKey)
        foil.add(visible, forKey: animationKey)
        CATransaction.commit()
    }

    func stopFoil() {
        sweep.removeAnimation(forKey: animationKey)
        foil.removeAnimation(forKey: animationKey)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        foil.opacity = 0
        CATransaction.commit()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { stopFoil() }
    }
}


/// A value projection of the existing host. No SDK, account or transaction objects.
@MainActor struct BearyTwilightSurface<Plan: Hashable>: View {
    enum Intent {
        case select(Plan), purchase, restore, lifetime, terms, privacy
        case manage, refund, diagnose, benefits, close
        case anchor(UIView)
    }
    struct Quote: Identifiable {
        let id: Plan
        let title: String
        let price: String?

        func label(missing: String) -> String { title + ", " + (price ?? missing) }
    }
    struct Snapshot {
        let visible: [Entry]
        let benefitCount: Int
        var hasPlannedBenefits: Bool = false
        let quotes: [Quote]
        let selection: Plan
        let loading, busy, confirming, guest: Bool
        let comparisonLines: (lines: [String], trialLead: Bool)
        // A second empty restore must scroll back even if the result is still visible.
        let restoreEmptyAt: Date?
        let member: Bool
        // Confirmed access, never the currently selected purchase option.
        var lifetimeActive: Bool = false
        let lifetimeEntry: String?
        let title: String
        let enabled: Bool
        let disclosure: (text: String, definite: Bool, note: String?)

        var locksSelection: Bool { busy || confirming }
        var missingPriceKey: String { loading ? "loading" : "plus.purchase.products_unavailable" }
        var priceStatus: String? {
            if member || quotes.first(where: { $0.id == selection })?.price != nil { return nil }
            return missingPriceKey
        }
        var summary: (lead: String, emphasized: Bool, rest: String)? {
            guard !lifetimeActive, let lead = comparisonLines.lines.first else { return nil }
            return (lead, comparisonLines.trialLead, comparisonLines.lines.dropFirst().map { " · " + $0 }.joined())
        }
    }
    struct Entry: Identifiable {
        let id: String
        let row: Row
    }
    struct Row {
        let title, free, plus: String
        var description: String? = nil
        var usesTick = false
        var note: String? = nil
        var freeNote: String? = nil
        var plusNote: String? = nil
    }
    let s: Snapshot
    @ObservedObject var opening: BearyTwilightOpening
    let fillsPresentedSheetTop: Bool
    let makeCloseButton: @MainActor () -> UIButton
    let columnLimit: @MainActor (CGFloat) -> CGFloat
    let send: @MainActor (Intent) -> Void

    init(s: Snapshot, opening: BearyTwilightOpening, fillsPresentedSheetTop: Bool = false,
         makeCloseButton: @escaping @MainActor () -> UIButton,
         columnLimit: @escaping @MainActor (CGFloat) -> CGFloat,
         send: @escaping @MainActor (Intent) -> Void) {
        self.s = s
        self.opening = opening
        self.fillsPresentedSheetTop = fillsPresentedSheetTop
        self.makeCloseButton = makeCloseButton
        self.columnLimit = columnLimit
        self.send = send
    }

    private func l(_ key: String) -> String {
        if key.contains(".") { return NSLocalizedString(key, comment: "") }
        return BearyTwilightCopy.localized(key)
    }
    private struct Crown: UIViewRepresentable {
        let floats: Bool
        let foilTrigger: Int
        let foilAllowed: Bool
        let bind: @MainActor (UIView) -> Void

        func makeUIView(context: Context) -> BearyTwilightCrownView {
            let container = BearyTwilightCrownView(trigger: foilTrigger)
            bind(container.image)
            return container
        }

        func updateUIView(_ uiView: BearyTwilightCrownView, context: Context) {
            uiView.updateFoil(trigger: foilTrigger, allowed: foilAllowed)
            let key = "twilight.float"
            guard floats else {
                uiView.layer.removeAnimation(forKey: key)
                return
            }
            guard uiView.layer.animation(forKey: key) == nil else { return }
            // Animate the wrapper only. The host owns the image's unlock transform.
            let drift = CAKeyframeAnimation(keyPath: "transform.translation.y")
            drift.values = [0, -4, -4, 0]
            drift.keyTimes = [0, 0.4, 0.52, 1]
            // The HTML applies ease-in-out to the full 5.7s iteration, not to
            // its three individual segments. Preserve the .40-.52 hold.
            drift.calculationMode = .linear
            drift.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .linear), count: 3)
            drift.timingFunction = CAMediaTimingFunction(controlPoints: 0.42, 0, 0.58, 1)
            drift.duration = 5.7
            drift.repeatCount = .infinity
            uiView.layer.add(drift, forKey: key)
        }

        static func dismantleUIView(_ uiView: BearyTwilightCrownView, coordinator: ()) {
            uiView.stopFoil()
            uiView.layer.removeAnimation(forKey: "twilight.float")
        }
    }

    @AccessibilityFocusState(for: .voiceOver) private var resultFocused: Bool
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var still

    @Environment(\.scenePhase) private var scene
    @ScaledMetric(relativeTo: .subheadline) private var labelSize: CGFloat = 14
    @ScaledMetric(relativeTo: .title) private var priceSize: CGFloat = 26
    @ScaledMetric(relativeTo: .title2) private var rowPriceSize: CGFloat = 22
    @ScaledMetric(relativeTo: .title3) private var longPriceSize: CGFloat = 20
    @State private var bounce = 0
    // Measure real, localized views. The same dimensions are reported in either
    // placement so moving the purchase options into the article cannot oscillate.
    private enum PaywallPart: Hashable { case introduction, plans, action, disclosure }
    private struct PaywallHeights: PreferenceKey {
        static var defaultValue: [PaywallPart: CGFloat] { [:] }
        static func reduce(value: inout [PaywallPart: CGFloat], nextValue: () -> [PaywallPart: CGFloat]) {
            value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
        }
    }
    @State private var paywallHeights: [PaywallPart: CGFloat] = [:]

    private func measured<V: View>(_ part: PaywallPart, _ content: V) -> some View {
        content.background {
            GeometryReader { geometry in
                Color.clear.preference(key: PaywallHeights.self, value: [part: geometry.size.height])
                    .allowsHitTesting(false)
            }
        }
    }

    private func needsInlinePurchases(height: CGFloat, heroHeight: CGFloat) -> Bool {
        guard let introduction = paywallHeights[.introduction],
              let plans = paywallHeights[.plans],
              let action = paywallHeights[.action],
              let disclosure = paywallHeights[.disclosure] else { return false }
        // The approved HTML moves plans/legal into the scroll article if the
        // entire benefits entry cannot appear above the fixed purchase panel.
        return heroHeight + introduction + plans + action + disclosure + 8 > height
    }
    private var paper: Color { scheme == .dark ? Color(red: 0.082, green: 0.102, blue: 0.153) : Color.white }
    private var ink: Color { scheme == .dark ? Color.white : Color(red: 0.188, green: 0.153, blue: 0.216) }
    private var accent: Color { scheme == .dark ? Color(red: 1, green: 0.74, blue: 0.56) : Color(red: 0.565, green: 0.25, blue: 0.114) }

    private func hero(_ height: CGFloat, frame: BearyTwilightOpening.Frame) -> some View {
        ZStack {
            Image(decorative: scheme == .dark ? "TwilightNight" : "TwilightDawn").resizable()
                .scaleEffect(frame.sky, anchor: .top)
                .allowsHitTesting(false)
            VStack(spacing: Metrics.gap) {
                Image("TwilightMark").resizable().scaledToFit().frame(width: height < 170 ? 114 : 146)
                    .opacity(frame.mark)
                    .accessibilityLabel("Beary Plus").accessibilityAddTraits(.isHeader)
                Button { if !still { bounce += 1 } } label: {
                    Crown(floats: opening.floats(reduceMotion: still, active: scene == .active),
                          foilTrigger: bounce,
                          foilAllowed: !still && scene == .active && opening.visible) { send(.anchor($0)) }
                        .frame(width: height < 170 ? 58 : 94, height: height < 170 ? 54 : 88)
                        .rotationEffect(.degrees(3)).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel(l("crown")).accessibilityHidden(still)
                .phaseAnimator([0.0, 1.0, 0.0], trigger: bounce) { content, step in
                    content.rotationEffect(.degrees(still ? 0 : -9 * step)).offset(y: still ? 0 : -4 * step)
                } animation: { _ in still ? nil : .spring(duration: 0.32) }
                .scaleEffect(frame.scale)
                .rotationEffect(.degrees(frame.rotation))
                .offset(x: frame.x, y: frame.y)
            }.padding(.bottom, height * 0.10)
        }.frame(height: height)
        .padding(.bottom, frame.overflow).clipped().padding(.bottom, -frame.overflow)
        .overlay(alignment: .topLeading) {
            if !s.member {
                Button { opening.settle(); send(.restore) } label: {
                    ViewThatFits(in: .horizontal) {
                        Text(l("plus.restore")).font(.footnote.bold()).fixedSize()
                        Image(decorative: "icon_refresh").renderingMode(.template).resizable().scaledToFit()
                            .frame(width: 24, height: 24)
                    }.frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.plain).frame(maxWidth: 84, alignment: .leading)
                    .accessibilityLabel(l("plus.restore")).disabled(s.busy)
                    .foregroundStyle(.white).shadow(color: .black.opacity(0.75), radius: 1)
                    .padding(6)
            }
        }
    }
    private func link(_ key: String, _ action: Intent, title: String? = nil) -> some View {
        Button { send(action) } label: {
            Text(title ?? l(key)).font(.footnote).fixedSize(horizontal: false, vertical: true).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain).foregroundStyle(muted)
    }
    private var muted: Color { scheme == .dark ? Color(white: 0.8) : Color(red: 0.38, green: 0.36, blue: 0.41) }

    private enum Metrics {
        static var gap: CGFloat { 6 }
        static var rowGap: CGFloat { 3 }
        static var cardRadius: CGFloat { 17 }
        static var washRadius: CGFloat { 30 }
    }
    private var column: Color { scheme == .dark ? .white.opacity(11 / 255) : tint(0xfff8f1, 0) }
    private var soft: Color { scheme == .dark ? .white.opacity(9 / 255) : tint(0xf8f7f8, 0) }
    private var pick: Color { tint(0xffe8d4, 0xffbc83).opacity(scheme == .dark ? 41 / 255 : 1) }

    private func comparison(stacked: Bool, narrow: Bool) -> some View {
        let freeWidth: CGFloat = narrow ? 94 : 112
        let plusWidth: CGFloat = narrow ? 68 : 78
        let valueFont: Font = narrow ? .footnote : .system(size: labelSize)
        return VStack(spacing: 0) {
            if !stacked {
                HStack(spacing: Metrics.rowGap) {
                    Spacer(minLength: 0)
                    Text(l("free")).font(.footnote).frame(width: freeWidth).foregroundStyle(muted)
                    Image("TwilightPlus").renderingMode(.template).resizable().scaledToFit()
                        .frame(width: 30).frame(width: plusWidth).foregroundStyle(accent)
                }.frame(minHeight: 35).accessibilityHidden(true)
            }
            ForEach(s.visible, id: \.id) { benefit in
                let row = benefit.row
                Group {
                    if let description = row.description {
                        VStack(alignment: .leading, spacing: Metrics.gap) {
                            Text(row.title).bold()
                            Text(description).font(.footnote)
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6)
                    } else if stacked {
                        VStack(alignment: .leading, spacing: Metrics.gap) {
                            Text(row.title).bold()
                            Text(l("free") + " · " + row.free).foregroundStyle(muted)
                            Text("Plus · " + row.plus).foregroundStyle(accent)
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6)
                    } else {
                        HStack(spacing: Metrics.rowGap) {
                            Text(row.title).font(narrow ? .system(size: labelSize) : .subheadline).frame(maxWidth: .infinity, alignment: .leading).multilineTextAlignment(.leading)
                            Text(row.free).font(valueFont).frame(width: freeWidth).foregroundStyle(muted)
                            Group {
                                if row.usesTick {
                                    Image("TwilightTick").renderingMode(.template).resizable().frame(width: 16, height: 16)
                                } else { Text(row.plus) }
                            }.font(valueFont.weight(.medium)).frame(width: plusWidth).foregroundStyle(accent)
                        }.padding(.vertical, 5).frame(minHeight: 35)
                    }
                }.accessibilityElement(children: .ignore)
                 .accessibilityLabel(row.description.map { row.title + ", " + $0 } ??
                    [row.title, l("free"), row.usesTick ? l("no") : row.free, "Plus", row.plus].joined(separator: ", "))
            }
        }.font(.subheadline).fixedSize(horizontal: false, vertical: true).background(alignment: .trailing) {
            if !stacked { RoundedRectangle(cornerRadius: Metrics.washRadius).fill(column).frame(width: plusWidth) }
        }
    }
    private func tint(_ day: UInt32, _ night: UInt32) -> Color {
        let rgb = scheme == .dark ? night : day
        return Color(red: Double(rgb >> 16) / 255, green: Double(rgb >> 8 & 255) / 255, blue: Double(rgb & 255) / 255)
    }

    struct Layout {
        let narrow, stacked, long, rows, inline, scrollCTA: Bool
        init(width: CGFloat, height: CGFloat, size: DynamicTypeSize, quotes: [Quote], needsInline: Bool = false) {
            narrow = width < 350
            stacked = size >= .xxLarge || width < 310
            long = quotes.contains { ($0.price?.count ?? 0) > 7 }
            rows = narrow || stacked || long
            scrollCTA = size.isAccessibilitySize || height < 420
            inline = rows || height <= 700 || needsInline
        }
    }

    private func period(_ title: String, on: Bool, rows: Bool) -> some View {
        Text(verbatim: title).font(.system(size: labelSize, weight: on ? .semibold : .regular))
            .foregroundStyle(on ? accent : muted)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, rows ? 9 : 12).frame(minHeight: rows ? 28 : 24)
            .background(on ? pick : .clear, in: Capsule())
    }

    private func price(_ quote: Quote, on: Bool, layout: Layout) -> some View {
        let em = layout.long ? longPriceSize : (layout.rows ? rowPriceSize : priceSize)
        return BearyInkNumerals(quote.price ?? "—", height: em, emphasized: on)
            .font(.system(size: em, weight: on ? .bold : .medium)).monospacedDigit()
            .foregroundStyle(on ? accent : (scheme == .dark ? tint(0, 0xf5f3fa) : ink))
            .frame(minHeight: 32)
    }

    @ViewBuilder private func choice(_ quote: Quote, on: Bool, layout: Layout) -> some View {
        if layout.rows && !layout.stacked {
            HStack(spacing: Metrics.gap) {
                period(quote.title, on: on, rows: true).layoutPriority(1)
                Spacer(minLength: 0)
                price(quote, on: on, layout: layout).multilineTextAlignment(.trailing)
            }.padding(.horizontal, 12).padding(.vertical, 10).frame(minHeight: 56)
        } else {
            VStack(spacing: Metrics.rowGap) {
                period(quote.title, on: on, rows: layout.rows)
                price(quote, on: on, layout: layout)
            }.padding(.vertical, 7).padding(.horizontal, 2)
        }
    }

    private func planSection(_ layout: Layout) -> some View {
        let group = layout.rows ? AnyLayout(VStackLayout(spacing: Metrics.gap))
                                : AnyLayout(HStackLayout(spacing: Metrics.gap))
        return VStack(spacing: 0) {
            group {
                ForEach(s.quotes) { quote in
                    let on = quote.id == s.selection
                    Button { send(.select(quote.id)) } label: {
                        choice(quote, on: on, layout: layout)
                            .frame(maxWidth: .infinity, minHeight: 46)
                            .background(soft, in: RoundedRectangle(cornerRadius: Metrics.cardRadius))
                            .contentShape(Rectangle())
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: quote.label(missing: l(s.missingPriceKey))))
                    .accessibilityAddTraits(on ? .isSelected : []).buttonStyle(.plain)
                }
            }
            .disabled(s.locksSelection)
            .animation(still ? nil : .easeOut(duration: 0.16), value: s.selection)
            if let summary = s.summary {
                let lead = Text(verbatim: summary.lead)
                    .fontWeight(summary.emphasized ? .semibold : .regular)
                    .foregroundColor(summary.emphasized ? ink : muted)
                (lead + Text(verbatim: summary.rest).foregroundColor(muted))
                    .font(.footnote).fixedSize(horizontal: false, vertical: true).padding(.vertical, 8)
            }
        }
    }

    private func details() -> some View {
        VStack(spacing: 0) {
            Text(verbatim: s.disclosure.text)
                .font(.system(size: labelSize, weight: s.disclosure.definite ? .semibold : .regular))
                .fixedSize(horizontal: false, vertical: true).padding(.top, 5)
            if let note = s.disclosure.note {
                Text(verbatim: note).font(.footnote).foregroundStyle(muted)
                    .fixedSize(horizontal: false, vertical: true).padding(.top, 3)
            }
            legalLinks()
        }
    }

    // Match the approved centered link rows: measure the complete natural
    // row before choosing it, never allocate competing flexible widths to
    // individual localized labels. A narrow row uses whole buttons instead.
    private func footerLinkGroup<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: BearySpace.lg) {
                content()
            }.fixedSize(horizontal: true, vertical: false)
            VStack(spacing: 0) {
                content()
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
    }

    private func legalLinks() -> some View {
        footerLinkGroup {
            if !s.member { link("plus.restore", .restore).disabled(s.busy) }
            link("plus.paywall.terms", .terms)
            link("plus.legal_privacy", .privacy)
        }
    }

    private var cta: some View {
        Button { send(.purchase) } label: {
            Text(verbatim: s.title).font(.headline).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true).padding(10)
                .frame(maxWidth: .infinity, minHeight: 56).foregroundStyle(paper)
                .background(ink, in: Capsule())
        }.buttonStyle(.plain).disabled(!s.enabled).padding(.vertical, 4)
    }

    private func footer(_ layout: Layout, compact: Bool, columnMax: CGFloat) -> some View {
        VStack(spacing: 0) {
            if !layout.inline { measured(.plans, planSection(layout)) }
            measured(.action, cta)
            if !layout.inline { measured(.disclosure, details()) }
        }.padding(.top, layout.inline ? 0 : 8)
            .padding(.horizontal, compact ? 16 : 25).frame(maxWidth: columnMax).frame(maxWidth: .infinity).background(paper)
    }

    @ViewBuilder private var status: some View {
        if s.restoreEmptyAt != nil {
            VStack {
                Text(l("plus.restore.none_result")).font(.callout).accessibilityFocused($resultFocused)
                link("plus.restore.copy_diagnosis", .diagnose)
            }.id("restore-result")
        }
        if s.guest { Text(l("plus.restore.login_first_hint")).font(.footnote) }
        if let key = s.priceStatus {
            Text(l(key)).font(.footnote)
        }
        if let entry = s.lifetimeEntry {
            Button { send(.lifetime) } label: { Text(entry).frame(minWidth: 44, minHeight: 44) }
                .disabled(s.busy)
        }
    }

    private func managementLinks() -> some View {
        footerLinkGroup {
            link("plus.manage_subscription", .manage)
            link("plus.refund.title", .refund)
        }.disabled(s.busy)
    }

    private var lifetimeStatus: some View {
        VStack(spacing: Metrics.gap) {
            HStack(spacing: Metrics.gap) {
                Image(systemName: "checkmark").foregroundStyle(accent).accessibilityHidden(true)
                Text(verbatim: l("lifetimeActive")).fixedSize(horizontal: false, vertical: true)
            }
            .font(.headline).accessibilityElement(children: .combine)
            .accessibilityIdentifier("plus.lifetime.active")
            if !s.disclosure.text.isEmpty {
                Text(verbatim: s.disclosure.text).font(.footnote)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }.padding(.top, BearySpace.md).padding(.bottom, BearySpace.xs)
    }

    private func content(_ layout: Layout, compact: Bool) -> some View {
        VStack(spacing: 0) {
            measured(.introduction, VStack(spacing: 0) {
                Text(l("settings.credits.brand_line")).font(.title2.bold())
                    .padding(.top, compact ? BearySpace.xs : BearySpace.md).padding(.bottom, BearySpace.compactInset).accessibilityAddTraits(.isHeader)
                if !s.visible.isEmpty {
                    comparison(stacked: layout.stacked, narrow: layout.narrow)
                }
                if s.benefitCount > 0 {
                    link("plus.benefits.current_count_link", .benefits, title: String.localizedStringWithFormat(l("plus.benefits.current_count_link"), s.benefitCount))
                        .padding(.top, layout.rows ? 0 : 14)
                } else if s.hasPlannedBenefits {
                    link("plus.benefits.planned_title", .benefits)
                        .padding(.top, layout.rows ? 0 : 14)
                }
            })
            if s.lifetimeActive {
                lifetimeStatus
            } else {
                status
            }
            if !s.lifetimeActive && layout.inline {
                measured(.plans, planSection(layout))
                if layout.scrollCTA { measured(.action, cta) }
                measured(.disclosure, details())
            }
            managementLinks()
            if s.lifetimeActive {
                legalLinks()
            }
        }.padding(.horizontal, compact ? 16 : 25).padding(.bottom, 6).background(paper)
    }

    private func page(_ bounds: CGSize, progress: Double) -> some View {
        let columnMax = columnLimit(bounds.width)
        let width = min(columnMax, bounds.width)
        let baseLayout = Layout(width: width, height: bounds.height, size: size, quotes: s.quotes)
        let compact = bounds.height < 700 || baseLayout.stacked || baseLayout.narrow
        let heroHeight: CGFloat = compact ? 142 : min(231, bounds.height * 0.32)
        let layout = Layout(width: width, height: bounds.height, size: size, quotes: s.quotes,
                            needsInline: needsInlinePurchases(height: bounds.height, heroHeight: heroHeight))
        let frame = BearyTwilightOpening.Frame(progress, width: width, compact: compact, viewport: bounds.height)
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    hero(heroHeight, frame: frame)
                    content(layout, compact: compact)
                        .offset(y: frame.rise)
                        .allowsHitTesting(progress == 1).accessibilityHidden(progress < 1)
                }.frame(maxWidth: columnMax).frame(maxWidth: .infinity)
            }
            // The approved intro sets article overflow:visible. Keep the sky
            // and crown visible through the reserved footer area while the body
            // rises, then return to the normal scrolling clip at the final frame.
            .scrollClipDisabled(progress < 1)
            .scrollDisabled(progress < 1)
            .onChange(of: s.restoreEmptyAt) { _, resultDate in
                guard resultDate != nil else { return }
                proxy.scrollTo("restore-result", anchor: .center)
                if UIAccessibility.isVoiceOverRunning && !resultFocused {
                    resultFocused = true
                } else {
                    UIAccessibility.post(notification: .announcement, argument: l("plus.restore.none_result"))
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !s.lifetimeActive && !layout.scrollCTA {
                footer(layout, compact: compact, columnMax: columnMax)
                    .offset(y: frame.rise)
                    .allowsHitTesting(progress == 1).accessibilityHidden(progress < 1)
            }
        }
        .onPreferenceChange(PaywallHeights.self) { heights in
            // Offsets don't change intrinsic sizes. A stable first measurement
            // may never be delivered again when the introduction ends.
            guard heights.count == 4, heights != paywallHeights else { return }
            paywallHeights = heights
        }
        .overlay(alignment: .topTrailing) {
            BearyTwilightNavGlassButton(makeButton: makeCloseButton, accessibilityName: l("common.close"),
                                        foreground: .white, onSky: true, enabled: !s.busy) {
                opening.settle()
                send(.close)
            }
            .frame(width: 44, height: 44).padding(BearySpace.tightGap)
        }
    }

    var body: some View {
        GeometryReader { geo in
            TimelineView(.animation(paused: still || !opening.playing)) { _ in
                let progress = still ? 1.0 : opening.progress()
                page(geo.size, progress: progress)
                    .onChange(of: progress == 1, initial: true) { _, completed in
                        if completed { opening.settle() }
                    }
            }
        }
        // On the phone the sheet already starts below the status bar. Its
        // own top edge must show the actual sky image, not the host's paper
        // background or a second safe-area band. Preserve iPad/fullscreen.
        .ignoresSafeArea(.container, edges: fillsPresentedSheetTop ? .top : [])
        .onChange(of: scene) { _, phase in
            // Mounting the host can deliver an inactive scene value before
            // UIKit finishes presenting it. Never consume a waiting opener.
            if phase != .active && opening.visible { opening.settle() }
        }
        .onChange(of: s.busy, initial: true) { _, busy in if busy { opening.settle() } }
        .multilineTextAlignment(.center).foregroundStyle(ink).background(paper.ignoresSafeArea())
    }
}
