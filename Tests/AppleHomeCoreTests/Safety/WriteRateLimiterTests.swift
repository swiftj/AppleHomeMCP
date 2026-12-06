import XCTest
@testable import AppleHomeCore

final class WriteRateLimiterTests: XCTestCase {
    /// A clock the test moves by hand.
    private final class FakeClock: @unchecked Sendable {
        private let lock = NSLock()
        private var current = Date(timeIntervalSince1970: 1_800_000_000)

        var now: Date {
            lock.lock()
            defer { lock.unlock() }
            return current
        }

        func advance(_ seconds: TimeInterval) {
            lock.lock()
            defer { lock.unlock() }
            current = current.addingTimeInterval(seconds)
        }
    }

    private func limiter(limit: Int, clock: FakeClock) -> WriteRateLimiter {
        WriteRateLimiter(limit: limit, clock: { clock.now })
    }

    func testAllowsUpToTheLimitThenRefuses() throws {
        let clock = FakeClock()
        let limiter = limiter(limit: 3, clock: clock)
        XCTAssertEqual(limiter.window, 60)
        XCTAssertEqual(limiter.remaining, 3)

        for _ in 0..<3 {
            XCTAssertTrue(limiter.acquire().isAllowed)
        }
        XCTAssertEqual(limiter.remaining, 0)

        let refusal = try XCTUnwrap(limiter.acquire().refusal)
        XCTAssertEqual(refusal.reason, .rateLimited)
        XCTAssertEqual(refusal.fields["reason"] as? String, "rateLimited")
        XCTAssertEqual(refusal.fields["writesPerMinute"] as? Int, 3)
        XCTAssertEqual(refusal.fields["writesInWindow"] as? Int, 3)
        XCTAssertEqual(refusal.fields["requested"] as? Int, 1)
        XCTAssertEqual(refusal.fields["retryAfterSeconds"] as? Int, 60)
        XCTAssertTrue(refusal.message.contains("limit of 3 writes per 60 seconds"), refusal.message)
        XCTAssertTrue(refusal.message.contains("Try again in 60 seconds"), refusal.message)
        XCTAssertTrue(refusal.message.contains("only in the AppleHomeMCP app"), refusal.message)
        XCTAssertTrue(JSONSerialization.isValidJSONObject(refusal.fields))
    }

    func testARefusedRequestIsNotCounted() {
        let clock = FakeClock()
        let limiter = limiter(limit: 1, clock: clock)
        XCTAssertTrue(limiter.acquire().isAllowed)
        for _ in 0..<10 {
            XCTAssertFalse(limiter.acquire().isAllowed)
        }
        clock.advance(60)
        XCTAssertTrue(limiter.acquire().isAllowed)
    }

    func testWindowBoundary() {
        let clock = FakeClock()
        let limiter = limiter(limit: 1, clock: clock)
        XCTAssertTrue(limiter.acquire().isAllowed)

        clock.advance(59.999)
        XCTAssertFalse(limiter.acquire().isAllowed)
        XCTAssertEqual(limiter.remaining, 0)

        // Exactly one window later the first write no longer counts.
        clock.advance(0.001)
        XCTAssertEqual(limiter.remaining, 1)
        XCTAssertTrue(limiter.acquire().isAllowed)
    }

    func testWindowSlidesRatherThanResetting() throws {
        let clock = FakeClock()
        let limiter = limiter(limit: 2, clock: clock)
        XCTAssertTrue(limiter.acquire().isAllowed)        // t = 0
        clock.advance(30)
        XCTAssertTrue(limiter.acquire().isAllowed)        // t = 30

        clock.advance(15)                                 // t = 45
        let refusal = try XCTUnwrap(limiter.acquire().refusal)
        XCTAssertEqual(refusal.fields["retryAfterSeconds"] as? Int, 15)

        clock.advance(15)                                 // t = 60: the first has left
        XCTAssertTrue(limiter.acquire().isAllowed)
        XCTAssertFalse(limiter.acquire().isAllowed)

        clock.advance(29.5)                               // t = 89.5: the second is still inside
        let second = try XCTUnwrap(limiter.acquire().refusal)
        XCTAssertEqual(second.fields["retryAfterSeconds"] as? Int, 1)

        clock.advance(0.5)                                // t = 90: the second has left
        XCTAssertTrue(limiter.acquire().isAllowed)
        XCTAssertFalse(limiter.acquire().isAllowed)
    }

    func testBatchIsAllowedWholeOrRefusedWhole() throws {
        let clock = FakeClock()
        let limiter = limiter(limit: 5, clock: clock)
        XCTAssertTrue(limiter.acquire(3).isAllowed)
        XCTAssertEqual(limiter.remaining, 2)

        let refusal = try XCTUnwrap(limiter.acquire(3).refusal)
        XCTAssertEqual(refusal.fields["requested"] as? Int, 3)
        XCTAssertEqual(refusal.fields["writesInWindow"] as? Int, 3)
        XCTAssertEqual(limiter.remaining, 2, "a refused batch must not use up room")

        XCTAssertTrue(limiter.acquire(2).isAllowed)
        XCTAssertEqual(limiter.remaining, 0)
    }

    func testRetryAfterForABatchWaitsForEnoughWritesToLeave() throws {
        let clock = FakeClock()
        let limiter = limiter(limit: 3, clock: clock)
        XCTAssertTrue(limiter.acquire().isAllowed)        // t = 0
        clock.advance(10)
        XCTAssertTrue(limiter.acquire().isAllowed)        // t = 10
        clock.advance(10)
        XCTAssertTrue(limiter.acquire().isAllowed)        // t = 20

        // Two more need the writes from t = 0 and t = 10 gone: at t = 70, 50 seconds away.
        let refusal = try XCTUnwrap(limiter.acquire(2).refusal)
        XCTAssertEqual(refusal.fields["retryAfterSeconds"] as? Int, 50)
        clock.advance(50)
        XCTAssertTrue(limiter.acquire(2).isAllowed)
    }

    func testBatchLargerThanTheLimitCanNeverPass() throws {
        let clock = FakeClock()
        let limiter = limiter(limit: 2, clock: clock)
        let refusal = try XCTUnwrap(limiter.acquire(3).refusal)
        XCTAssertNil(refusal.fields["retryAfterSeconds"])
        XCTAssertTrue(refusal.message.contains("split it up"), refusal.message)
        XCTAssertEqual(limiter.remaining, 2)
    }

    func testZeroLimitRefusesEverything() throws {
        let clock = FakeClock()
        for limit in [0, -4] {
            let limiter = limiter(limit: limit, clock: clock)
            XCTAssertEqual(limiter.limit, 0)
            let refusal = try XCTUnwrap(limiter.acquire().refusal)
            XCTAssertNil(refusal.fields["retryAfterSeconds"])
            clock.advance(600)
            XCTAssertFalse(limiter.acquire().isAllowed)
        }
    }

    func testNonPositiveCountIsAllowedAndRecordsNothing() {
        let clock = FakeClock()
        let limiter = limiter(limit: 1, clock: clock)
        XCTAssertTrue(limiter.acquire(0).isAllowed)
        XCTAssertTrue(limiter.acquire(-2).isAllowed)
        XCTAssertEqual(limiter.remaining, 1)
    }

    func testChangingTheLimitKeepsWhatWasCounted() {
        let clock = FakeClock()
        let limiter = limiter(limit: 2, clock: clock)
        XCTAssertTrue(limiter.acquire(2).isAllowed)
        XCTAssertFalse(limiter.acquire().isAllowed)

        limiter.setLimit(3)
        XCTAssertEqual(limiter.limit, 3)
        XCTAssertTrue(limiter.acquire().isAllowed)
        XCTAssertFalse(limiter.acquire().isAllowed)

        limiter.setLimit(1)
        XCTAssertEqual(limiter.remaining, 0)
        XCTAssertFalse(limiter.acquire().isAllowed)
        clock.advance(60)
        XCTAssertTrue(limiter.acquire().isAllowed)
        XCTAssertFalse(limiter.acquire().isAllowed)
    }

    func testConcurrentCallersNeverExceedTheLimit() {
        let clock = FakeClock()
        let limiter = limiter(limit: 50, clock: clock)
        let allowed = Counter()
        DispatchQueue.concurrentPerform(iterations: 400) { _ in
            if limiter.acquire().isAllowed { allowed.increment() }
        }
        XCTAssertEqual(allowed.value, 50)
        XCTAssertEqual(limiter.remaining, 0)
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0

        var value: Int {
            lock.lock()
            defer { lock.unlock() }
            return count
        }

        func increment() {
            lock.lock()
            defer { lock.unlock() }
            count += 1
        }
    }
}
