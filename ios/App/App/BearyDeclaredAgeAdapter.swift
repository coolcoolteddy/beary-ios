import UIKit

// SDK_CHECK compiles the real symbols for offline type checking only. No flag
// below is set by this project. A separate signed and reviewed change is required.
#if os(iOS) && !targetEnvironment(macCatalyst) && canImport(DeclaredAgeRange) && BEARY_DAR_SDK_CHECK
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
        #if os(iOS) && !targetEnvironment(macCatalyst) && canImport(DeclaredAgeRange) && BEARY_DAR_SDK_CHECK
        #if BEARY_DAR_PROVISIONED && BEARY_DAR_REVIEWED && !DEBUG && !targetEnvironment(simulator)
        // California's automatic-sharing OS floor. Neither this nor the system
        // feature flag proves jurisdiction, account cohort or a lawful refresh.
        if #available(iOS 27.3, *) { return BearyDeclaredAgeAdapter() }
        #endif
        #endif
        return nil
    }
}
