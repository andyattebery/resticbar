import XCTest
@testable import ResticBarCore

final class FileLockTests: XCTestCase {
    private var home: TestHome!
    private var file: URL { home.root.appendingPathComponent("a.lock") }

    override func setUpWithError() throws {
        home = try TestHome()
    }

    override func tearDown() {
        home.remove()
    }

    func testASecondTakerFailsAtOnce() throws {
        let first = try XCTUnwrap(FileLock.tryLock(at: file))
        XCTAssertNil(FileLock.tryLock(at: file))
        first.unlock()
    }

    func testTheLockIsFreeAgainWhenItsHolderLetsGo() throws {
        let first = try XCTUnwrap(FileLock.tryLock(at: file))
        first.unlock()
        let second = try XCTUnwrap(FileLock.tryLock(at: file))
        second.unlock()
    }

    func testAWaitingTakerGetsTheLockWhenTheHolderLetsGo() throws {
        let first = try XCTUnwrap(FileLock.tryLock(at: file))
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { first.unlock() }
        let began = Date()
        let second = try XCTUnwrap(FileLock.lock(at: file))
        XCTAssertGreaterThan(Date().timeIntervalSince(began), 0.3)
        second.unlock()
    }

    func testAWaitingTakerGivesUpWhenTold() throws {
        let first = try XCTUnwrap(FileLock.tryLock(at: file))
        let began = Date()
        let second = FileLock.lock(at: file, giveUp: { Date().timeIntervalSince(began) > 0.5 })
        XCTAssertNil(second)
        first.unlock()
    }
}
