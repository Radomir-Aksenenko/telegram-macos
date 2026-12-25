import XCTest
@testable import WebAppUI

final class BrowserHooksBackendTests: XCTestCase {
    override func tearDown() {
        BrowserHooks.reset()
        super.tearDown()
    }

    func testCurrentTracksInstallAndReset() {
        XCTAssertNil(BrowserHooks.current)
        BrowserHooks.install(BrowserHooks(makeSharePreviewMessage: { _, _, _, _ in fatalError() }))
        XCTAssertNotNil(BrowserHooks.current)
        BrowserHooks.reset()
        XCTAssertNil(BrowserHooks.current)
    }
}
