import Foundation

/// Content-free, bounded measurement; values are whole-process samples, not attribution.
struct RuntimeMeasurement {
    private(set) var started: Double?
    private(set) var duration = 0.0
    private(set) var observedActiveSeconds = 0.0, unobservedSeconds = 0.0
    private var lastSample: Double?, wasProcessing = false
    private var previousThermal = -1
    private(set) var thermalSeconds = [Double](repeating:0,count:4)
    private(set) var stoppedAt: Double?, idleSampleAt: Double?
    private(set) var peak: UInt64 = 0, steady: UInt64 = 0, idle: UInt64 = 0
    private(set) var thermalSamples = [Int](repeating:0,count:4)
    private(set) var chargeSamples = [Int](repeating:0,count:4)
    private(set) var batteryStart: Double?, batteryLatest: Double?
    private(set) var cpu = LatencySamples()
    private var cpuTotal = 0.0, cpuMeasuredSeconds = 0.0
    var cpuAverage: Double { cpuMeasuredSeconds > 0 ? cpuTotal/cpuMeasuredSeconds : 0 }
    mutating func start(now: Double) { self = Self(); started = now }
    mutating func sample(now: Double, active: Bool, rss: UInt64, cpu: Double, battery: Double, charge: Int, thermal: Int, processing: Bool = true) {
        if active, let started {
            if let lastSample {
                let elapsed = max(0,now-lastSample)
                if elapsed <= 8 {
                    if (0..<4).contains(previousThermal) { thermalSeconds[previousThermal] += elapsed }
                    if processing && wasProcessing { observedActiveSeconds += elapsed }
                    if cpu.isFinite && cpu >= 0 { cpuTotal += cpu*elapsed; cpuMeasuredSeconds += elapsed }
                }
                else { unobservedSeconds += elapsed }
            }
            lastSample = now; wasProcessing = processing; previousThermal = thermal
            duration = max(0,now-started); peak = max(peak,rss); steady = rss
            if cpu.isFinite && cpu >= 0 { self.cpu.record(cpu) }
            if (0..<4).contains(thermal) { thermalSamples[thermal] += 1 }
            if (0..<4).contains(charge) { chargeSamples[charge] += 1 }
            if battery.isFinite, (0...1).contains(battery) {
                if batteryStart == nil { batteryStart = battery }; batteryLatest = battery
            }
        } else { idle = rss; idleSampleAt = now }
    }
    mutating func stop(now: Double) { if let started { duration = max(0,now-started) }; started = nil; stoppedAt = now }
    /// Positive means charging gain; negative means drain. Percentage points, not percent/hour.
    var batteryDelta: Double? { batteryStart.flatMap { start in batteryLatest.map { ($0-start)*100 } } }
    var summary: String {
        "Session seconds: \(duration); observed processing seconds: \(observedActiveSeconds); unobserved callback-gap seconds: \(unobservedSeconds); RSS latest-active/peak/idle bytes: \(steady)/\(peak)/\(idle); CPU observed mean/rolling p95 (one core=100%): \(cpuAverage)/\(cpu.p95); CPU covered seconds: \(cpuMeasuredSeconds); battery end-start pp: \(batteryDelta.map { String($0) } ?? "unavailable"); charge samples unknown/unplugged/charging/full: \(chargeSamples); thermal samples nominal/fair/serious/critical: \(thermalSamples); thermal observed seconds (previous sample held; gaps >8s excluded): \(thermalSeconds); idle post-stop seconds: \(stoppedAt.flatMap { stop in idleSampleAt.map { String(max(0,$0-stop)) } } ?? "unavailable")"
    }
}

/// Do not let an unknown/future capability revision silently authorize overlays.
struct TVCapabilities {
    static let revision = 1
    static let supported = ["document_v1","speaker_v1","display_ack","menu_v1","spatial_v1","source_lifetime_v1","roi_edit_v1","persistent_preview_v1","spatial_ack_v1","diagnostics_v1","stable_cue_v1","dialogue_cover_v1","dialogue_cover_parts_v2"]
    var features: [String]
    var reason: String
    init(features: [String], revision: Int?) {
        self.features = Array(Set(features.prefix(32)).intersection(Self.supported)).sorted()
        if let revision, revision != Self.revision {
            self.features.removeAll { ["menu_v1","spatial_v1","spatial_ack_v1","stable_cue_v1","dialogue_cover_v1","dialogue_cover_parts_v2"].contains($0) }
            reason = "Unsupported TV capability revision \(revision); subtitles remain available."
        } else if !self.features.contains("menu_v1") || !self.features.contains("spatial_v1") {
            reason = "Authenticated TV lacks menu_v1/spatial_v1; update the TV receiver. Subtitles remain available."
        } else { reason = revision == nil ? "Legacy feature handshake; overlays supported." : "Capability revision 1 negotiated." }
    }
}
