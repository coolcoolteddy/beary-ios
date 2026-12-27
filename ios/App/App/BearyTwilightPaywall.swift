import SwiftUI
import UIKit

/// Explicit keys for the separate BearyTwilight strings table.
enum BearyTwilightCopy {
    private static let keys: [String: String] = [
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

    static func planTitle(_ plan: BearyPlusProduct) -> String {
        switch plan {
        case .monthly: return localized("monthly")
        case .yearly: return localized("yearly")
        case .lifetime: return localized("lifetime")
        }
    }
}

/// A value projection of the existing host. No SDK, account or transaction objects.
@MainActor struct BearyTwilightPaywall: View {
    enum Intent {
        case select(BearyPlusProduct), purchase, restore, lifetime, terms, privacy
        case manage, refund, diagnose, benefits, close
        case anchor(UIView)
    }
    struct Quote: Identifiable {
        let id: BearyPlusProduct
        let title: String
        let price: String?
    }
    struct Snapshot {
        let visible: [PlusBenefit]
        let benefitCount: Int
        let quotes: [Quote]
        let selection: BearyPlusProduct
        let loading, busy, confirming, guest: Bool
        let comparisonLines: [String]
        // A second empty restore must scroll back even if the result is still visible.
        let restoreEmptyAt: Date?
        let member: Bool
        let lifetimeEntry: String?
        let title: String
        let enabled: Bool
        let disclosure: (text: String, definite: Bool)
    }
    private struct Row {
        let title, free, plus: String
        var description: String? = nil
        var usesTick = false
    }
    let s: Snapshot
    let send: @MainActor (Intent) -> Void
    private func l(_ key: String) -> String {
        if key.contains(".") { return NSLocalizedString(key, comment: "") }
        return BearyTwilightCopy.localized(key)
    }
    // The store already resolves the local catalog, visibility, ordering and offline fallback.
    private func benefitRow(_ benefit: PlusBenefit) -> Row {
        let title = benefit.title
        switch benefit.id {
        case "pin":
            return Row(title: l("pin"), free: String(format: l("count"), BearyPlusGate.freePinLimit), plus: l("unlimited"))
        case "chart":
            return Row(title: l("annual"), free: String(format: l("pages"), BearyPlusGate.freeAnnualReportPageCount), plus: l("full"))
        case "video_size":
            let limit = String(format: l("videoLimit"), Int(BearyPlusGate.freeVideoMaxDurationSeconds),
                               BearyPlusGate.freeVideoMaxBytes / (1024 * 1024))
            return Row(title: title, free: limit, plus: l("unitUnlimited"))
        case "image":
            return Row(title: title, free: l("imageDefault"), plus: l("imageAll"))
        case "tags":
            return Row(title: title, free: String(BearyPlusGate.freeTagLimit), plus: l("unitUnlimited"))
        case "diary_books":
            return Row(title: title, free: String(format: l("extraBooks"), BearyPlusGate.freeDiaryBookLimit), plus: l("unitUnlimited"))
        case "transcribe":
            return Row(title: title, free: String(format: l("minutes"), BearyPlusGate.freeTranscriptMonthlyMinutes),
                       plus: String(format: l("minutes"), BearyPlusGate.plusTranscriptMonthlyMinutes))
        case "trash":
            return Row(title: title, free: String(format: l("days"), BearyPlusGate.freeTrashRetentionDays),
                       plus: String(format: l("days"), BearyPlusGate.plusTrashRetentionDays))
        case "app_icon":
            return Row(title: title, free: l("iconsFree"), plus: l("iconsPlus"))
        case "widget":
            return Row(title: title, free: l("small"), plus: l("allSizes"))
        case "snapshot_retention":
            return Row(title: l("snapshot"), free: "—", plus: l("yes"), usesTick: true)
        case "privacy_shield", "beta", "mcp":
            return Row(title: title, free: "—", plus: l("yes"), usesTick: true)
        default:
            // Support and future rows have no known quantitative comparison.
            return Row(title: title, free: "", plus: "", description: benefit.desc)
        }
    }

    private struct Crown: UIViewRepresentable {
        let bind: @MainActor (UIView) -> Void

        func makeUIView(context: Context) -> UIView {
            let container = UIView()
            container.isUserInteractionEnabled = false
            let image = UIImageView(image: UIImage(named: "TwilightCrown"))
            image.contentMode = .scaleAspectFit
            image.frame = container.bounds
            image.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            container.addSubview(image)
            bind(image)
            return container
        }

        func updateUIView(_ uiView: UIView, context: Context) {}
    }

    @AccessibilityFocusState(for: .voiceOver) private var resultFocused: Bool
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var still

    @State private var bounce = 0
    private var paper: Color { scheme == .dark ? Color(red: 0.082, green: 0.102, blue: 0.153) : Color.white }
    private var ink: Color { scheme == .dark ? Color.white : Color(red: 0.188, green: 0.153, blue: 0.216) }
    private var accent: Color { scheme == .dark ? Color(red: 1, green: 0.74, blue: 0.56) : Color(red: 0.565, green: 0.25, blue: 0.114) }

    private func hero(_ height: CGFloat) -> some View {
        ZStack {
            Image(decorative: scheme == .dark ? "TwilightNight" : "TwilightDawn").resizable()
            VStack(spacing: BearySpace.tightGap) {
                Image("TwilightMark").resizable().scaledToFit().frame(width: height < 170 ? 114 : 146)
                    .accessibilityLabel("Beary Plus").accessibilityAddTraits(.isHeader)
                Button { if !still { bounce += 1 } } label: {
                    Crown { send(.anchor($0)) }
                        .frame(width: height * 0.41, height: max(44, height * 0.38))
                        .rotationEffect(.degrees(3)).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel(l("crown")).accessibilityHidden(still)
                .phaseAnimator([0.0, 1.0, 0.0], trigger: bounce) { content, step in
                    content.rotationEffect(.degrees(still ? 0 : -9 * step)).offset(y: still ? 0 : -4 * step)
                } animation: { _ in still ? nil : .spring(duration: 0.32) }
            }.padding(.bottom, height * 0.10)
        }.frame(height: height).clipped()
        .overlay(alignment: .topLeading) {
            if !s.member {
                Button { send(.restore) } label: {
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
    private var column: Color { scheme == .dark ? Color(red: 0.25, green: 0.19, blue: 0.18) : Color(red: 1, green: 0.96, blue: 0.925) }
    private func comparison(stacked: Bool) -> some View {
        VStack(spacing: 0) {
            if !stacked {
                HStack(spacing: 3) { // beary-lint: allow R3 A 表头与权益列保持 3pt 列距
                    Spacer(minLength: 0)
                    Text(l("free")).font(.footnote).frame(width: 74).foregroundStyle(muted)
                    Image("TwilightPlus").renderingMode(.template).resizable().scaledToFit()
                        .frame(width: 32).frame(width: 93).foregroundStyle(accent)
                }.frame(minHeight: 36).accessibilityHidden(true)
            }
            ForEach(s.visible, id: \.id) { benefit in
                let row = benefitRow(benefit)
                Group {
                    if let description = row.description {
                        VStack(alignment: .leading, spacing: BearySpace.xs) {
                            Text(row.title).bold()
                            Text(description).font(.footnote)
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6)
                    } else if stacked {
                        VStack(alignment: .leading, spacing: BearySpace.xs) {
                            Text(row.title).bold()
                            Text(l("free") + " · " + row.free).foregroundStyle(muted)
                            Text("Plus · " + row.plus).foregroundStyle(accent)
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6)
                    } else {
                        HStack(spacing: 3) { // beary-lint: allow R3 A 权益行与表头保持 3pt 列距
                            Text(row.title).frame(maxWidth: .infinity, alignment: .leading).multilineTextAlignment(.leading)
                            Text(row.free).frame(width: 74).foregroundStyle(muted)
                            Group {
                                if row.usesTick {
                                    Image("TwilightTick").renderingMode(.template).resizable().frame(width: 16, height: 16)
                                } else { Text(row.plus) }
                            }.frame(width: 93).foregroundStyle(accent)
                        }.frame(minHeight: 36)
                    }
                }.accessibilityElement(children: .ignore)
                 .accessibilityLabel(row.description.map { row.title + ", " + $0 } ??
                    [row.title, l("free"), row.usesTick ? l("no") : row.free, "Plus", row.plus].joined(separator: ", "))
            }
        }.font(.subheadline).padding(.vertical, 2).background(alignment: .trailing) {
            if !stacked { RoundedRectangle(cornerRadius: 24).fill(column).frame(width: 93) } // beary-lint: allow R3 A 高亮列定稿圆角 24pt
        }
    }
    private func price(_ value: String) -> Text {
        // Preserve localized order, spaces, punctuation and digits. Only leading currency glyphs shrink.
        guard let first = value.first, first.unicodeScalars.first?.properties.generalCategory == .currencySymbol else { return Text(verbatim: value) }
        return Text(verbatim: String(first)).font(.body.weight(.semibold)) + Text(verbatim: String(value.dropFirst()))
    }
    private func tint(_ day: UInt32, _ night: UInt32) -> Color {
        let rgb = scheme == .dark ? night : day
        return Color(red: Double(rgb >> 16) / 255, green: Double(rgb >> 8 & 255) / 255, blue: Double(rgb & 255) / 255)
    }
    @ViewBuilder private func tile(_ selected: Bool) -> some View {
            if selected {
                RoundedRectangle(cornerRadius: BearyCorners.single).fill(tint(0xffecdc, 0x443631))
                    .padding(.horizontal, 1).padding(.top, 3).padding(.bottom, 1)
            }

    }
    private func choices(_ s: Snapshot, stacked: Bool) -> some View {
        let vertical = stacked || s.quotes.contains(where: { ($0.price?.count ?? 0) > 9 })
        let layout = vertical ? AnyLayout(VStackLayout(spacing: BearySpace.xs)) : AnyLayout(HStackLayout(spacing: BearySpace.xs))
        return layout {
            ForEach(s.quotes) { q in
                let on = q.id == s.selection
                Button { send(.select(q.id)) } label: {
                    VStack(spacing: BearySpace.xs) {
                        Text(q.title).font(.subheadline)
                        price(q.price ?? "—").font(.title.weight(on ? .bold : .regular)).fixedSize(horizontal: false, vertical: true)
                        Circle().fill(on ? Color(red: 0.82, green: 0.49, blue: 0.21) : Color.clear).frame(width: 6, height: 6)
                    }.foregroundStyle(on ? accent : ink).padding(.vertical, 6).frame(maxWidth: .infinity, minHeight: 44).background { tile(on) }.contentShape(Rectangle())
                }.accessibilityLabel(q.title + ", " + (q.price ?? l(s.loading ? "loading" : "plus.purchase.products_unavailable")))
                .accessibilityAddTraits(on ? .isSelected : []).buttonStyle(.plain)
            }
        }.background {
            if !s.quotes.isEmpty { RoundedRectangle(cornerRadius: 14).fill(tint(0xf6f5f4, 0x1f2635)) } // beary-lint: allow R3 A 连续底外圆角 14pt 配合内圆角 12pt
        }.disabled(s.busy || s.confirming).animation(still ? nil : .easeInOut(duration: 0.18), value: s.selection)
    }
    private func planSection(stacked: Bool) -> some View {
        VStack(spacing: BearySpace.xs) {
            choices(s, stacked: stacked)
            if !s.comparisonLines.isEmpty {
                Text(s.comparisonLines.joined(separator: " · ")).font(.footnote)
                    .foregroundStyle(muted).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func details(stacked: Bool) -> some View {
        VStack(spacing: 0) {
            Text(s.disclosure.text).font(.subheadline.weight(s.disclosure.definite ? .semibold : .regular))
                .fixedSize(horizontal: false, vertical: true).padding(.top, 10)
            let links = stacked ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
            links {
                if !s.member { link("plus.restore", .restore).disabled(s.busy).frame(maxWidth: .infinity) }
                link("plus.paywall.terms", .terms).frame(maxWidth: .infinity)
                link("plus.legal_privacy", .privacy).frame(maxWidth: .infinity)
            }
        }
    }

    private func footer(compact: Bool, columnMax: CGFloat) -> some View {
        VStack(spacing: 0) {
            if !compact { planSection(stacked: false) }
            Button { send(.purchase) } label: {
                Text(s.title).font(.headline).multilineTextAlignment(.center).padding(10)
                    .frame(maxWidth: .infinity, minHeight: 56).foregroundStyle(paper)
                    .background(ink, in: Capsule())
            }.buttonStyle(.plain).disabled(!s.enabled).padding(.vertical, 4)
            if !compact { details(stacked: false) }
        }.padding(.horizontal, 25).frame(maxWidth: columnMax).frame(maxWidth: .infinity).background(paper)
    }

    @ViewBuilder private var status: some View {
        if s.restoreEmptyAt != nil {
            VStack {
                Text(l("plus.restore.none_result")).font(.callout).accessibilityFocused($resultFocused)
                link("plus.restore.copy_diagnosis", .diagnose)
            }.id("restore-result")
        }
        if s.guest { Text(l("plus.restore.login_first_hint")).font(.footnote) }
        if !s.member && s.quotes.first(where: { $0.id == s.selection })?.price == nil {
            Text(l(s.loading ? "loading" : "plus.purchase.products_unavailable")).font(.footnote)
        }
        if let entry = s.lifetimeEntry {
            Button { send(.lifetime) } label: { Text(entry).frame(minWidth: 44, minHeight: 44) }
                .disabled(s.busy)
        }
    }

    var body: some View {
        GeometryReader { geo in
            let columnMax: CGFloat = BearyDesktop.isWide(geo.size.width) ? BearyDesktop.columnWidth : .infinity
            let compact = geo.size.height < 700 || size >= .xxLarge
            let stacked = size >= .xxLarge || geo.size.width < 350
            let inline = stacked || geo.size.height < 620 || s.quotes.contains { ($0.price?.count ?? 0) > 9 }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        hero(compact ? 142 : min(246, geo.size.height * 0.30))
                        VStack(spacing: 2) { // beary-lint: allow R3 A 对照表与详情之间的 2pt 紧凑间距
                            Text(l("settings.credits.brand_line")).font(.title2.bold()).padding(.top, compact ? 4 : 12).padding(.bottom, 10).accessibilityAddTraits(.isHeader)
                            if !s.visible.isEmpty {
                                comparison(stacked: stacked)
                                link("moreCount", .benefits, title: String(format: l("moreCount"), s.benefitCount))
                            }
                            status
                            if inline { planSection(stacked: stacked) }
                            if inline { details(stacked: stacked) }
                            let links = stacked ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: BearySpace.lg))
                            links {
                                link("plus.manage_subscription", .manage)
                                link("plus.refund.title", .refund)
                            }.disabled(s.busy)
                        }.padding(.horizontal, compact ? 16 : 25).padding(.bottom, 6)
                    }.frame(maxWidth: columnMax).frame(maxWidth: .infinity)
                }.onChange(of: s.restoreEmptyAt) { _, resultDate in
                    guard resultDate != nil else { return }
                    proxy.scrollTo("restore-result", anchor: .center)
                    if UIAccessibility.isVoiceOverRunning && !resultFocused {
                        resultFocused = true
                    } else {
                        UIAccessibility.post(notification: .announcement, argument: l("plus.restore.none_result"))
                    }
                }
            }.safeAreaInset(edge: .bottom, spacing: 0) { footer(compact: inline, columnMax: columnMax) }
            .overlay(alignment: .topTrailing) {
                Button { send(.close) } label: {
                    Image(decorative: "icon_close").renderingMode(.template).resizable().scaledToFit()
                        .frame(width: 24, height: 24).frame(width: 44, height: 44)
                        .foregroundStyle(.white).shadow(color: .black.opacity(0.65), radius: 1).contentShape(Rectangle())
                }.padding(6).accessibilityLabel(l("common.close")).disabled(s.busy)
            }
        }.multilineTextAlignment(.center).foregroundStyle(ink).background(paper.ignoresSafeArea())
    }
}

#if DEBUG
/// Preview-only values. Intents never leave this view or open the store.
@MainActor private struct TwilightSample: View {
    let member: Bool
    @State private var selection: BearyPlusProduct = .yearly
    @State private var emptyAt: Date?

    var body: some View {
        let layouts = BearyPlusBenefitsProjection.defaultLayouts()
        let catalog = BearyPlusBenefitsStore.currentCatalog()
        let benefits = BearyPlusBenefitsProjection.localize(layouts, catalog: catalog).map { entry in
            PlusBenefit(id: entry.layout.id, title: entry.copy.title, desc: entry.copy.desc,
                        icon: entry.copy.icon, order: entry.layout.order, visible: true)
        }
        let quotes = BearyPlusProduct.allCases.map { plan in
            BearyTwilightPaywall.Quote(id: plan,
                title: BearyTwilightCopy.planTitle(plan),
                price: nil)
        }
        let title = member ? NSLocalizedString("plus.cta.subscribed_manage", comment: "")
                           : NSLocalizedString("plus.cta.subscribe", comment: "")
        let state = BearyTwilightPaywall.Snapshot(
            visible: Array(benefits.prefix(6)), benefitCount: benefits.count,
            quotes: quotes, selection: selection, loading: false, busy: false,
            confirming: false, guest: !member, comparisonLines: [], restoreEmptyAt: emptyAt,
            member: member, lifetimeEntry: nil, title: title, enabled: false,
            disclosure: (NSLocalizedString("plus.plans.renew_note", comment: ""), false))
        BearyTwilightPaywall(s: state) { action in
            switch action {
            case .select(let plan): selection = plan
            case .restore: emptyAt = Date()
            default: break
            }
        }
    }
}

#Preview {
    TwilightSample(member: false).preferredColorScheme(.light)
}

#Preview {
    TwilightSample(member: true).preferredColorScheme(.dark)
}

#Preview {
    TwilightSample(member: false).dynamicTypeSize(.accessibility5).environment(\.locale, Locale(identifier: "en"))
}
#endif
