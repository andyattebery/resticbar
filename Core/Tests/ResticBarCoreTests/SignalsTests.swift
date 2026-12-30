import XCTest
@testable import ResticBarCore

final class SignalsTests: XCTestCase {
    /// A signal that is handled calls its handler, and doesn't end the process. That the handler is still there in an
    /// optimised build, where a local would be let go, is what the type is for; a test here runs a debug build and can't
    /// show that part.
    func testAHandledSignalCallsItsHandlerAndEndsNothing() {
        let called = expectation(description: "the handler")
        called.assertForOverFulfill = false
        var got: Int32 = 0
        Signals.handle([SIGUSR2]) { number in
            got = number
            called.fulfill()
        }
        kill(getpid(), SIGUSR2)
        wait(for: [called], timeout: 5)
        XCTAssertEqual(got, SIGUSR2)
    }
}
