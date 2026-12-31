import SwiftUI

typealias BearyTwilightPaywall = BearyTwilightSurface<BearyPlusProduct>

extension BearyTwilightCopy {
    static func planTitle(_ plan: BearyPlusProduct) -> String {
        switch plan {
        case .monthly: return localized("monthly")
        case .yearly: return localized("yearly")
        case .lifetime: return localized("lifetime")
        }
    }
}

extension BearyTwilightSurface where Plan == BearyPlusProduct {
    init(s: Snapshot, opening: BearyTwilightOpening, send: @escaping @MainActor (Intent) -> Void) {
        self.init(s: s, opening: opening, columnLimit: { width in
            BearyDesktop.isWide(width) ? BearyDesktop.columnWidth : .infinity
        }, send: send)
    }

    // The store already resolves the local catalog, visibility, ordering and offline fallback.
    static func entry(_ benefit: PlusBenefit) -> Entry {
        Entry(id: benefit.id, row: benefitRow(benefit))
    }

    private static func benefitRow(_ benefit: PlusBenefit) -> Row {
        func l(_ key: String) -> String { BearyTwilightCopy.localized(key) }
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
        case "privacy_shield", "mcp":
            return Row(title: title, free: "—", plus: l("yes"), usesTick: true)
        default:
            // Support and future rows have no known quantitative comparison.
            return Row(title: title, free: "", plus: "", description: benefit.desc)
        }
    }
}

#if DEBUG
/// Preview-only values. Intents never leave this view or open the store.
@MainActor private struct TwilightSample: View {
    let member: Bool
    @StateObject private var opening = BearyTwilightOpening()
    @State private var selection: BearyPlusProduct = .yearly
    @State private var emptyAt: Date?

    var body: some View {
        let layouts = BearyPlusBenefitsProjection.defaultLayouts()
        let catalog = BearyPlusBenefitsStore.currentCatalog()
        let benefits = BearyPlusBenefitsProjection.localize(layouts, catalog: catalog).map { entry in
            PlusBenefit(id: entry.layout.id, title: entry.copy.title, desc: entry.copy.desc,
                        icon: entry.copy.icon, order: entry.layout.order, visible: true)
        }
        let current = benefits.filter { !BearyPlusBenefitsProjection.isPlannedBenefit(id: $0.id) }
        let quotes = BearyPlusProduct.allCases.map { plan in
            BearyTwilightPaywall.Quote(id: plan,
                title: BearyTwilightCopy.planTitle(plan),
                price: nil)
        }
        let title = member ? NSLocalizedString("plus.cta.subscribed_manage", comment: "")
                           : NSLocalizedString("plus.cta.subscribe", comment: "")
        let state = BearyTwilightPaywall.Snapshot(
            visible: current.prefix(6).map(BearyTwilightPaywall.entry), benefitCount: current.count,
            hasPlannedBenefits: current.count != benefits.count,
            quotes: quotes, selection: selection, loading: false, busy: false,
            confirming: false, guest: !member, comparisonLines: ([], false), restoreEmptyAt: emptyAt,
            member: member, lifetimeEntry: nil, title: title, enabled: false,
            disclosure: (NSLocalizedString("plus.plans.renew_note", comment: ""), false, nil))
        BearyTwilightPaywall(s: state, opening: opening) { action in
            switch action {
            case .select(let plan): selection = plan
            case .restore: emptyAt = Date()
            default: break
            }
        }.onAppear { opening.appear(reduceMotion: true) }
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
