import XCTest
@testable import LingoCore

final class BoundedLookupWorkerTests: XCTestCase {
    func testHitMissAndRecoverableErrorLeaveWorkerReusable() throws {
        let worker = BoundedLookupWorker(queue:DispatchQueue(label:"lookup.fixture"))
        let hit: String? = try worker.perform(timeout:1) { check in try check(); return "ترجمة" }
        XCTAssertEqual(hit,"ترجمة")
        let miss: String? = try worker.perform(timeout:1) { _ in nil }
        XCTAssertNil(miss)
        XCTAssertThrowsError(try worker.perform(timeout:1) { _ -> String in throw PackFailure.unavailable })
        XCTAssertEqual(try worker.perform(timeout:1) { _ in 7 },7)
        XCTAssertFalse(worker.inFlight)
    }

    func testQueueWaitIsBoundedAndTimedOutRequestNeverRuns() throws {
        let queue = DispatchQueue(label:"lookup.blocked.fixture")
        let release = DispatchSemaphore(value:0)
        queue.async { _ = release.wait(timeout:.now()+3) }
        defer { release.signal(); queue.sync {} }
        let worker = BoundedLookupWorker(queue:queue)
        let start = ProcessInfo.processInfo.systemUptime
        XCTAssertThrowsError(try worker.perform(timeout:0.02) { _ -> Int in
            XCTFail("Expired queued lookup must not touch SQLite"); return 1
        }) { XCTAssertEqual($0 as? LookupWorkFailure,.timedOut) }
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime-start,1)
        XCTAssertTrue(worker.inFlight)
        for _ in 0..<50 {
            XCTAssertThrowsError(try worker.perform { _ in 2 }) { XCTAssertEqual($0 as? LookupWorkFailure,.busy) }
        }
    }

    func testLateResultCannotReplaceNewerRequest() throws {
        let queue = DispatchQueue(label:"lookup.late.fixture")
        let release = DispatchSemaphore(value:0)
        let worker = BoundedLookupWorker(queue:queue)
        defer { release.signal(); queue.sync {} }
        XCTAssertThrowsError(try worker.perform(timeout:0.03) { _ in
            _ = release.wait(timeout:.now()+3)
            return "old subtitle"
        }) { XCTAssertEqual($0 as? LookupWorkFailure,.timedOut) }
        release.signal(); queue.sync {}
        XCTAssertEqual(try worker.perform(timeout:1) { _ in "new subtitle" },"new subtitle")
    }

    func testCancellationBeforeAndDuringWorkIsNotASuccess() throws {
        let worker = BoundedLookupWorker(queue:DispatchQueue(label:"lookup.cancel.fixture"))
        XCTAssertThrowsError(try worker.perform(isCancelled:{true}) { _ -> Int in XCTFail(); return 1 }) {
            XCTAssertTrue($0 is CancellationError)
        }
        let flag = CancellationFlag()
        XCTAssertThrowsError(try worker.perform(timeout:1,isCancelled:{flag.value}) { check -> Int in
            flag.cancel(); try check(); return 1
        }) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertEqual(try worker.perform(timeout:1) { _ in 2 },2)
    }
}

private final class CancellationFlag {
    private let lock = NSLock()
    private var cancelled = false
    var value: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    func cancel() { lock.lock(); cancelled = true; lock.unlock() }
}
