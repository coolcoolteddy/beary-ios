import UIKit

// The lab compiles independently. Only a build signed with the Declared Age
// Range entitlement may opt in to live requests.
#if os(iOS) && !targetEnvironment(macCatalyst) && canImport(DeclaredAgeRange) && (BEARY_DAR_SDK_CHECK || BEARY_DAR_SIGNED)
import DeclaredAgeRange

@available(iOS 26.0, *)
@MainActor
struct BearyDeclaredAgeAdapter: BearyAgeService {
    // MainActor and a process-local, non-sensitive flag keep automatic and
    // explicit test requests from racing or re-prompting after cancellation.
    private static var didRequest = false

    // Both prerequisites are required for automatic use. A manual test
    // request is available on iOS 26.0 without substituting for either.
    func eligible() async throws -> Bool {
        guard #available(iOS 26.2, *) else { return false }
        return try await AgeRangeService.shared.isEligibleForAgeFeatures
    }

    func required() async throws -> Bool {
        guard #available(iOS 26.4, *) else { return false }
        let features = try await AgeRangeService.shared.requiredRegulatoryFeatures
        return features.contains(.declaredAgeRangeRequired)
    }

    func request(in presenter: UIViewController) async throws -> BearyAgeOutcome {
        guard !Task.isCancelled else { return .unknown }
        guard !Self.didRequest else { return .alreadyRequested }
        Self.didRequest = true
        let response = try await AgeRangeService.shared.requestAgeRange(ageGates: 13, 16, 18, in: presenter)
        switch response {
        case .sharing(let range):
            let band = BearyAgeBand(lower: range.lowerBound, upper: range.upperBound)
            return band == .unknown ? .unknown : .shared(band)
        case .declinedSharing:
            return .declined
        @unknown default:
            return .unknown
        }
    }
}
#endif

@MainActor
enum BearyAgeServiceFactory {
    static func make() -> BearyAgeService? {
        // Signed distribution builds (TestFlight and App Store) share the
        // same automatic path. The existing coordinator checks Apple's two
        // applicability signals before it requests age information.
        // 26.4 is the requiredRegulatoryFeatures API floor, not a region check.
        #if os(iOS) && !targetEnvironment(macCatalyst) && canImport(DeclaredAgeRange) && BEARY_DAR_SIGNED && !targetEnvironment(simulator)
        if #available(iOS 26.4, *), BearyDistributionChannel.isAppStore(channel: BearyDistributionChannel.current) {
            return BearyDeclaredAgeAdapter()
        }
        #endif
        return nil
    }

    static var showsManualPreview: Bool {
        #if os(iOS) && !targetEnvironment(macCatalyst) && canImport(DeclaredAgeRange) && BEARY_DAR_SIGNED && !targetEnvironment(simulator)
        return BearyDistributionChannel.isAppStore(channel: BearyDistributionChannel.current)
            && BearyDistributionChannel.isCurrentTestFlight
        #else
        return false
        #endif
    }

    static func manualPreview() -> BearyAgeService? {
        #if os(iOS) && !targetEnvironment(macCatalyst) && canImport(DeclaredAgeRange) && BEARY_DAR_SIGNED && !targetEnvironment(simulator)
        if #available(iOS 26.0, *), showsManualPreview {
            return BearyDeclaredAgeAdapter()
        }
        #endif
        return nil
    }
}
