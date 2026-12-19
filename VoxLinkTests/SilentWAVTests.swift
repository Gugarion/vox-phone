import XCTest

final class SilentWAVTests: XCTestCase {
    func testSilentWAV() {
        let data = SilentWAV.oneSecond()
        XCTAssertEqual(data.count, 16_044)
        XCTAssertEqual(String(decoding: data.prefix(4), as: UTF8.self), "RIFF")
        XCTAssertEqual(String(decoding: data[8..<12], as: UTF8.self), "WAVE")
        XCTAssertTrue(data.dropFirst(44).allSatisfy { $0 == 0 })
    }
}
