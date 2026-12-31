// Intentionally OUTSIDE both package trees. Never add this file to a target.
// The isolated Mac runner uses swiftc -typecheck only. No entry point or invocation.
// One group per compiler probe, with both the documented OS floor and a lower target.
#if SCAN_BASE || SCAN_ELIGIBILITY || SCAN_REGULATION
import UIKit
import DeclaredAgeRange
#endif

#if SCAN_BASE
@MainActor
private func checkSignature(_ response: AgeRangeService.Response) {
    let service: AgeRangeService = .shared
    // A function value only. The method is never called.
    let _: @MainActor (Int, Int?, Int?, UIViewController) async throws -> AgeRangeService.Response
        = service.requestAgeRange
    switch response {
    case .sharing(let range):
        let _: Int? = range.lowerBound
        let _: Int? = range.upperBound
    case .declinedSharing:
        break
    @unknown default:
        break
    }
}
#endif

#if SCAN_ELIGIBILITY
@MainActor
private func checkEligibilityType(_ service: AgeRangeService) async throws {
    let _: Bool = try await service.isEligibleForAgeFeatures
}
#endif

#if SCAN_REGULATION
@MainActor
private func checkRegulationType(_ service: AgeRangeService) async throws {
    let features: Set<AgeRangeService.RegulatoryFeature> = try await service.requiredRegulatoryFeatures
    let _: Bool = features.contains(.declaredAgeRangeRequired)
}
#endif
