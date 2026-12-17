import XCTest

final class TestPlanTests: XCTestCase {
    func testDelaysFitInsideTheKeepAlive() {
        XCTAssertEqual(TestPlan.delays, [15, 60, 300, 600])
        XCTAssertEqual(TestPlan.keepAliveLimit, 900)
        XCTAssertLessThan(TestPlan.delays.max()!, TestPlan.keepAliveLimit)
    }
}
