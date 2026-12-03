import Foundation
import os

/// Instruments intervals plus bounded whole-process checkpoints. Never records text/images.
enum PipelineProbe {
    enum Stage: String, CaseIterable { case chiaki, decode, vision, library, argos, learning, spatial, tv }
    struct Ticket { let stage: Stage; let start: Double; let id: OSSignpostID }
    private static let log = OSLog(subsystem:"dev.gamelingo.ios",category:"Pipeline")
    private static let lock = NSLock()
    private struct Sample {
        var count = 0, inFlight = 0
        var lastStart = 0.0, lastProgress = 0.0
        var latency = LatencySamples(); var rss: UInt64 = 0; var nextRSS = 0.0
    }
    private static var samples: [Stage:Sample] = [:]
    static func begin(_ stage: Stage) -> Ticket {
        let ticket = Ticket(stage:stage,start:ProcessInfo.processInfo.systemUptime,id:OSSignpostID(log:log))
        lock.lock()
        var value = samples[stage] ?? Sample(); value.inFlight += 1; value.lastStart = ticket.start; samples[stage] = value
        lock.unlock()
        os_signpost(.begin,log:log,name:"Pipeline stage",signpostID:ticket.id,"%{public}@",stage.rawValue as NSString)
        return ticket
    }
    static func end(_ ticket: Ticket) {
        let now = ProcessInfo.processInfo.systemUptime
        os_signpost(.end,log:log,name:"Pipeline stage",signpostID:ticket.id)
        lock.lock(); defer { lock.unlock() }
        var value = samples[ticket.stage] ?? Sample(); value.count += 1; value.inFlight = max(0,value.inFlight-1); value.lastProgress = now; value.latency.record((now-ticket.start)*1000)
        if now >= value.nextRSS { value.rss = ResourceMonitor.residentBytes(); value.nextRSS = now+30 }
        samples[ticket.stage] = value
    }
    static func reset() { lock.lock(); samples = [:]; lock.unlock() }
    static var progress: [String:String] {
        lock.lock(); defer { lock.unlock() }
        return Dictionary(uniqueKeysWithValues:Stage.allCases.map { stage in
            let value = samples[stage] ?? Sample()
            return (stage.rawValue,"count=\(value.count) inFlight=\(value.inFlight) lastStart=\(value.lastStart) lastProgress=\(value.lastProgress)")
        })
    }
    static var summary: String {
        lock.lock(); defer { lock.unlock() }
        return Stage.allCases.map { stage in
            let value = samples[stage] ?? Sample()
            return "\(stage.rawValue): count=\(value.count) inFlight=\(value.inFlight) lastStart=\(value.lastStart) lastProgress=\(value.lastProgress) p95ms=\(value.latency.p95Description) processRSS=\(value.rss == 0 ? "unavailable" : String(value.rss))"
        }.joined(separator:"; ")
    }
}
