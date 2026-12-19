import XCTest

final class TestLogTests: XCTestCase {
    private var file: URL!

    override func setUp() {
        file = FileManager.default.temporaryDirectory.appendingPathComponent("testlog-\(UUID().uuidString).txt")
    }

    override func tearDown() { try? FileManager.default.removeItem(at: file) }

    func testLogSurvivesReopen() {
        let first = TestLog(file: file)
        first.add("one")
        first.add("two")

        let second = TestLog(file: file)
        XCTAssertEqual(second.lines.count, 2)
        XCTAssertTrue(second.lines[0].hasSuffix("  one"), second.lines[0])
        XCTAssertTrue(second.lines[1].hasSuffix("  two"), second.lines[1])
        XCTAssertNotNil(second.lines[0].range(of: #"^\d\d:\d\d:\d\d  "#, options: .regularExpression))

        second.clear()
        XCTAssertEqual(second.lines, [])
        XCTAssertEqual(TestLog(file: file).lines, [])
    }
}
