import XCTest
@testable import ReminderApp

final class ResourceSamplerTests: XCTestCase {
    func testWarmupAndCounterResetAreUnavailable() {
        let current = ["en0": BytePair(incoming: 400, outgoing: 500)]
        XCTAssertNil(TransferRate.between(nil, current, seconds: 3))
        XCTAssertNil(TransferRate.between(current, current, seconds: 0))
        let reset = ["en0": BytePair(incoming: 0, outgoing: 0)]
        XCTAssertNil(TransferRate.between(current, reset, seconds: 3))
        XCTAssertEqual(TransferRate.between(current, current, seconds: 3), TransferRate())
    }

    func testAttachmentAndRemovalDoNotProduceTrafficSpikes() {
        let old = ["en0": BytePair(incoming: 10, outgoing: 100),
                   "en1": BytePair(incoming: 12_000, outgoing: 18_000)]
        let new = ["en0": BytePair(incoming: 30, outgoing: 190),
                   "en2": BytePair(incoming: 71_000, outgoing: 80_000)]
        XCTAssertEqual(TransferRate.between(old, new, seconds: 2),
                       TransferRate(incoming: 10, outgoing: 45))
    }
}
