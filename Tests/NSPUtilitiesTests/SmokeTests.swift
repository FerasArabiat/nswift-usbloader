import XCTest
@testable import NSPUtilities

final class SmokeTests: XCTestCase {
    func testModuleLoads() {
        _ = NSPUtilities.self
    }
}
