import XCTest
import BigInt
@testable import KeetaClient

/// Verifies the 1/4 temporary-vote-floor boundary used to decide whether a stuck pending block is an
/// unrecoverable minority (→ supersede) or still completable via `recoverAccount` (→ complete).
/// Mirrors the rep-side floor `combinedVotingPower(otherVotes) <= totalVotingPower / 4`.
final class SupersedeThresholdTests: XCTestCase {

    func test_atOrBelowQuarter_isUnrecoverable() {
        // 10.8%-ish minority (the forked-account case): far below 1/4 → supersede.
        XCTAssertTrue(KeetaApi.isUnrecoverableMinority(permanentWeight: 12, totalWeight: 113))

        // Exactly at the boundary: 28 * 4 = 112 <= 113 → still unrecoverable.
        XCTAssertTrue(KeetaApi.isUnrecoverableMinority(permanentWeight: 28, totalWeight: 113))

        // Zero permanent weight is trivially unrecoverable.
        XCTAssertTrue(KeetaApi.isUnrecoverableMinority(permanentWeight: 0, totalWeight: 113))
    }

    func test_aboveQuarter_isRecoverable() {
        // Just over the boundary: 29 * 4 = 116 > 113 → completable, do NOT supersede.
        XCTAssertFalse(KeetaApi.isUnrecoverableMinority(permanentWeight: 29, totalWeight: 113))

        // The TS "48%" minority scenario (> 1/4, < 2/3+1): recoverable via otherVotes, not superseded.
        XCTAssertFalse(KeetaApi.isUnrecoverableMinority(permanentWeight: 54, totalWeight: 113))

        // A clear majority is obviously recoverable.
        XCTAssertFalse(KeetaApi.isUnrecoverableMinority(permanentWeight: 80, totalWeight: 113))
    }

    func test_zeroTotalWeight_isNotUnrecoverable() {
        // Guard against divide-by-zero style logic: with no known weight we don't claim unrecoverable.
        XCTAssertFalse(KeetaApi.isUnrecoverableMinority(permanentWeight: 0, totalWeight: 0))
    }
}
