import UIKit

// The lab compiles independently. Only a build signed with the Declared Age
// Range entitlement may opt in to live requests.
#if os(iOS) && !targetEnvironment(macCatalyst) && canImport(DeclaredAgeRange) && (BEARY_DAR_SDK_CHECK || BEARY_DAR_SIGNED)
import DeclaredAgeRange

@available(iOS 26.4, *)
@MainActor
struct BearyDeclaredAgeAdapter: BearyAgeService {
    // These members were introduced in 26.2 and 26.4, respectively. The 26.0
    // request alone is never a fallback when either prerequisite is missing.
    func eligible() async throws -> Bool {
        try await AgeRangeService.shared.isEligibleForAgeFeatures
    }

    func required() async throws -> Bool {
        let features = try await AgeRangeService.shared.requiredRegulatoryFeatures
        return features.contains(.declaredAgeRangeRequired)
    }

    func request(in presenter: UIViewController) async throws -> BearyAgeBand {
        let response = try await AgeRangeService.shared.requestAgeRange(ageGates: 13, 16, 18, in: presenter)
        switch response {
        case .sharing(let range):
            return BearyAgeBand(lower: range.lowerBound, upper: range.upperBound)
        case .declinedSharing:
            return .unknown
        @unknown default:
            return .unknown
        }
    }
}
#endif

@MainActor
enum BearyAgeServiceFactory {
    static func make() -> BearyAgeService? {
        // Ordinary launch never requests age information.
        nil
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
        if #available(iOS 26.4, *), showsManualPreview {
            return BearyDeclaredAgeAdapter()
        }
        #endif
        return nil
    }
}
