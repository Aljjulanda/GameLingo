import Foundation

/// Diagnostic clock values are process-local uptime seconds, never cross-device latency.
struct DiagnosticEvent: Codable {
    var seq: UInt64
    var uptime: Double
    var origin: String
    var stage: String
    var fields: [String:String]
}
struct DiagnosticResource: Codable {
    var uptime: Double, cpuOneCorePercent: Double, battery: Double?
    var rssBytes: UInt64
    var active: Bool
    var charge: Int, thermal: Int
    var queueDepth: Int, contextEntries: Int
}
struct SessionDiagnosticReport: Codable {
    var schema = 1
    var sessionID: String
    var startedUTC: Date
    var startUptime: Double
    var stoppedUptime: Double?
    var state: String
    var metadata: [String:String]
    var counters: [String:UInt64] = [:]
    var events: [DiagnosticEvent] = []
    var resources: [DiagnosticResource] = []
    var eventEvictions: UInt64 = 0, resourceEvictions: UInt64 = 0, sampledOut: UInt64 = 0
    var counterKeyDrops: UInt64 = 0, staleWrites: UInt64 = 0
    var lastSequence: UInt64 = 0
    var tv: [String:String] = ["coverage":"unavailable", "reason":"not_negotiated"]
    var tvCounters: [String:UInt64] = [:]
    var summary = ""
}

/// Fixed storage; no tasks, I/O, frame references or formatting on decode hot paths.
/// A token captured at the work boundary prevents late callbacks contaminating a new session.
final class SessionReportRecorder {
    static let shared = SessionReportRecorder()
    static let eventLimit = 1024, resourceLimit = 2048, eventByteLimit = 768*1024
    static let counterLimit = 192
    private let lock = NSLock()
    private var report: SessionDiagnosticReport?
    private var eventSlots = [DiagnosticEvent?](repeating:nil,count:eventLimit)
    private var resourceSlots = [DiagnosticResource?](repeating:nil,count:resourceLimit)
    private var eventHead = 0, eventCount = 0, resourceHead = 0, resourceCount = 0, eventBytes = 0
    var token: String? { lock.lock(); defer { lock.unlock() }; return report?.sessionID }
    @discardableResult func start(metadata: [String:String], now: Double = ProcessInfo.processInfo.systemUptime) -> String {
        lock.lock(); defer { lock.unlock() }
        let id = UUID().uuidString
        report = SessionDiagnosticReport(sessionID:id,startedUTC:Date(),startUptime:now,state:"active",metadata:Self.safeFields(metadata,limit:93,maxCharacters:4096))
        eventSlots = Array(repeating:nil,count:Self.eventLimit); resourceSlots = Array(repeating:nil,count:Self.resourceLimit)
        eventHead = 0; eventCount = 0; resourceHead = 0; resourceCount = 0; eventBytes = 0
        return id
    }
    func stop(_ token: String?, now: Double = ProcessInfo.processInfo.systemUptime) {
        lock.lock(); defer { lock.unlock() }
        guard token != nil, report?.sessionID == token, report?.stoppedUptime == nil else { return }
        report?.stoppedUptime = now; report?.state = "stopped"
    }
    func event(_ stage: String, token: String?, fields: [String:String] = [:], every: UInt64 = 1, origin: String = "iphone.app", now: Double = ProcessInfo.processInfo.systemUptime) {
        lock.lock(); defer { lock.unlock() }
        guard let token else { return }
        guard report?.sessionID == token else { report?.staleWrites &+= 1; return }
        // Permit post-stop resource/control/transport evidence, but no late work from new sessions.
        let key = String(stage.prefix(80))
        if report?.counters[key] == nil && (report?.counters.count ?? 0) >= Self.counterLimit { report?.counterKeyDrops &+= 1; return }
        report?.counters[key,default:0] &+= 1
        let count = report?.counters[key] ?? 0
        guard every <= 1 || count == 1 || count % every == 0 else { report?.sampledOut &+= 1; return }
        report?.lastSequence &+= 1
        let value = DiagnosticEvent(seq:report?.lastSequence ?? 0,uptime:now,origin:String(origin.prefix(40)),stage:key,fields:Self.safeFields(fields))
        let size = Self.cost(value)
        while eventCount > 0 && (eventCount >= Self.eventLimit || eventBytes+size > Self.eventByteLimit) {
            if let old = eventSlots[eventHead] { eventBytes -= Self.cost(old) }
            eventSlots[eventHead] = nil; eventHead = (eventHead+1)%Self.eventLimit; eventCount -= 1; report?.eventEvictions &+= 1
        }
        eventSlots[(eventHead+eventCount)%Self.eventLimit] = value; eventCount += 1; eventBytes += size
    }
    func resource(_ value: DiagnosticResource, token: String?) {
        lock.lock(); defer { lock.unlock() }
        guard let token, report?.sessionID == token else { return }
        if resourceCount == Self.resourceLimit { resourceHead = (resourceHead+1)%Self.resourceLimit; resourceCount -= 1; report?.resourceEvictions &+= 1 }
        resourceSlots[(resourceHead+resourceCount)%Self.resourceLimit] = value; resourceCount += 1
    }
    func update(token: String?, metadata: [String:String] = [:], tv: [String:String]? = nil) {
        lock.lock(); defer { lock.unlock() }
        guard let token, report?.sessionID == token else { return }
        for (key,value) in Self.safeFields(metadata,limit:93,maxCharacters:4096) where report?.metadata[key] != nil || (report?.metadata.count ?? 0) < 93 { report?.metadata[key] = value }
        if let tv { report?.tv = Self.safeFields(tv,limit:32) }
    }
    func updateTVCounters(token: String?, counters: [String:UInt64]) {
        lock.lock(); defer { lock.unlock() }
        guard let token, report?.sessionID == token else { return }
        report?.tvCounters = Dictionary(uniqueKeysWithValues:counters.sorted{$0.key < $1.key}.prefix(64).map{(String($0.key.prefix(80)),$0.value)})
    }
    func snapshot(summary: String? = nil) -> SessionDiagnosticReport? {
        lock.lock(); defer { lock.unlock() }
        guard var value = report else { return nil }
        value.events = (0..<eventCount).compactMap { eventSlots[(eventHead+$0)%Self.eventLimit] }
        value.resources = (0..<resourceCount).compactMap { resourceSlots[(resourceHead+$0)%Self.resourceLimit] }
        if let received = value.tv["received_phone_uptime"].flatMap(Double.init) {
            value.tv["age_at_snapshot_seconds"] = String(max(0,ProcessInfo.processInfo.systemUptime-received))
            value.tv["freshness_definition"] = "age since last authenticated snapshot, including stopped-session evidence"
        }
        if let summary { value.summary = String(summary.prefix(24000)) }
        return value
    }
    private static func cost(_ event: DiagnosticEvent) -> Int {
        256+event.stage.utf8.count+event.fields.reduce(0) { $0+6*($1.key.utf8.count+$1.value.utf8.count)+32 }
    }
    /// Only explicit allowlisted hook fields enter the report. Content has a second privacy gate.
    static func safeText(_ input: String, includeText: Bool = false) -> String {
        let text = String(input.prefix(240))
        let lower = text.lowercased()
        let blocked = ["token", "password", "authorization", "bearer ", "secret", "private key", "account", "pin=", "pin:", "@", "http://", "https://", "wss://"]
        if TextPrivacy.excluded(text) || blocked.contains(where:lower.contains) || text.range(of:"[0-9]{6,}|[A-Za-z0-9_+/=-]{24,}",options:.regularExpression) != nil { return "[redacted]" }
        // Routine session telemetry is content-free. Explicit quality captures
        // retain their existing separate consent and protected-file path.
        return includeText ? text : "[text omitted; characters=\(text.count)]"
    }
    private static func safeFields(_ fields: [String:String], limit: Int = 12, maxCharacters: Int = 512) -> [String:String] {
        var result: [String:String] = [:]
        for key in fields.keys.sorted().prefix(limit) {
            let name = String(key.prefix(64))
            if ["token","password","secret","pin","credential","account"].contains(where:name.lowercased().contains) { continue }
            // Metadata is structured by trusted call sites; raw errors/network messages are never passed.
            let value = fields[key] ?? "unknown"
            result[name] = String(value.prefix(maxCharacters)) + (value.count > maxCharacters ? " [truncated]" : "")
        }
        return result
    }
}

enum SessionDiagnosticIdentity {
    static var appLabel: String { "GameLingo \(Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "unknown") (\(Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String ?? "unknown"))" }
    static func metadata() -> [String:String] {
        let control = InstalledControlInfo.inspect()
        return ["app_version":Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "unknown",
                "app_build":control.appBuild ?? "unknown", "control_build":control.controlBuild ?? "unavailable", "control_version":control.controlVersion ?? "unavailable",
                "source_commit":Bundle.main.object(forInfoDictionaryKey:"GameLingoSourceCommit") as? String ?? "unknown",
                "os":ProcessInfo.processInfo.operatingSystemVersionString,
                "clock":"process.systemUptime.seconds; UTC anchor only; clocks not synchronized",
                "control_signing":"unavailable; embedded metadata does not verify signing or registration"]
    }
}
