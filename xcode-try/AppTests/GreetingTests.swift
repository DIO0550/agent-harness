import XCTest
@testable import App

final class GreetingTests: XCTestCase {
    func testGreetingContainsName() {
        XCTAssertEqual(greeting(for: "CI"), "Hello, CI")
    }
}
