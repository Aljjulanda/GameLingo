import Foundation

enum LookupWorkFailure: Error, Equatable { case busy, timedOut }

/// A single admitted operation, including queue wait. A timed-out operation
/// retains its slot until it exits, so a stuck filesystem cannot grow a backlog.
final class BoundedLookupWorker {
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var busy = false
    init(queue: DispatchQueue) { self.queue = queue }
    var inFlight: Bool { lock.lock(); defer { lock.unlock() }; return busy }

    func perform<Value>(timeout: Double = 0.08, isCancelled: @escaping () -> Bool = { false },
                        operation: @escaping (@escaping () throws -> Void) throws -> Value) throws -> Value {
        if isCancelled() { throw CancellationError() }
        lock.lock()
        guard !busy else { lock.unlock(); throw LookupWorkFailure.busy }
        busy = true; lock.unlock()
        let ticket = LookupWorkTicket<Value>(timeout:timeout,isCancelled:isCancelled)
        queue.async { [self] in
            let result = Result { () throws -> Value in
                try ticket.check()
                let value = try operation(ticket.check)
                try ticket.check()
                return value
            }
            lock.lock(); busy = false; lock.unlock()
            ticket.complete(result)
        }
        return try ticket.wait()
    }
}

private final class LookupWorkTicket<Value> {
    private let deadline: Double
    private let isCancelled: () -> Bool
    private let lock = NSLock()
    private let ready = DispatchSemaphore(value:0)
    private var result: Result<Value,Error>?
    private var retired = false
    init(timeout: Double, isCancelled: @escaping () -> Bool) {
        deadline = ProcessInfo.processInfo.systemUptime+max(0,timeout)
        self.isCancelled = isCancelled
    }
    func check() throws {
        if isCancelled() { throw CancellationError() }
        lock.lock(); let old = retired; lock.unlock()
        if old || ProcessInfo.processInfo.systemUptime >= deadline { throw LookupWorkFailure.timedOut }
    }
    func complete(_ value: Result<Value,Error>) {
        lock.lock(); if !retired { result = value }; lock.unlock(); ready.signal()
    }
    func wait() throws -> Value {
        defer { lock.lock(); retired = true; result = nil; lock.unlock() }
        while true {
            try check()
            lock.lock(); let value = result; lock.unlock()
            if let value { return try value.get() }
            let remaining = max(0,deadline-ProcessInfo.processInfo.systemUptime)
            _ = ready.wait(timeout:.now()+min(0.005,remaining))
        }
    }
}
