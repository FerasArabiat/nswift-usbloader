import XCTest
@testable import SwitchProtocols

final class SmokeTests: XCTestCase {
    func testModuleLoads() {
        _ = SwitchProtocols.self
    }
}
