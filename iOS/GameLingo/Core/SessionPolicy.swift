import Foundation

enum BackgroundAudioMode: String, Codable, CaseIterable {
    case off, real, silent
    var title: String {
        switch self {
        case .off: return "متوقف"
        case .real: return "صوت PS5 الحقيقي"
        case .silent: return "صوت صامت · تجربة اختيارية"
        }
    }
    var receivesRemoteAudio: Bool { self == .real }
    func canPlay(hasPCM: Bool) -> Bool { self == .silent || (self == .real && hasPCM) }
}

/// User intent is never inferred from a socket failure or a scene transition.
struct SessionPolicy {
    private(set) var wanted = false
    private(set) var epoch: UInt64 = 0
    var foreground = true
    var network = true
    var audioMode: BackgroundAudioMode = .off
    var audioActive = false
    var interrupted = false
    var executionGrace = false
    var canExecute: Bool { foreground || executionGrace || (audioMode != .off && audioActive && !interrupted) }
    var canRecover: Bool { wanted && network && canExecute }
    mutating func start() { wanted = true; epoch &+= 1 }
    mutating func stop() { wanted = false; executionGrace = false; epoch &+= 1 }
    func accepts(_ scheduledEpoch: UInt64) -> Bool { wanted && epoch == scheduledEpoch }
    /// Per-game language/display settings cannot revoke an active session's
    /// explicit background opt-in. Stored profiles themselves are left intact.
    func profileAdvanced(_ saved: AdvancedSettings, current: AdvancedSettings) -> AdvancedSettings {
        var value = saved
        if wanted { value.backgroundAudioMode = current.backgroundAudioMode }
        return value
    }
    static func retryDelay(_ attempt: Int, jitter: Double = 0) -> Double {
        let delays: [Double] = [2,4,8,15,30]
        return delays[max(0,min(delays.count-1,attempt))] + max(0,min(1,jitter))
    }
}

struct AdvancedSettings: Codable, Equatable {
    var backgroundAudioMode: BackgroundAudioMode = .off
    /// Compatibility for legacy settings and older clients. A legacy opt-in
    /// always means actual PS5 audio, never the silent experiment.
    var backgroundAudio: Bool {
        get { backgroundAudioMode != .off }
        set { backgroundAudioMode = newValue ? .real : .off }
    }
    var contextEnabled = true
    var contextCapacity = 5
    var showSpeakers = true
    var speakerColor = "#A6C7D8"
    /// Explicit, user-supplied name dictionary. No automatic name guessing.
    var speakerNames = ""
    /// Exact whole-sentence translations, one English = Arabic pair per line.
    var terminology = ""
    var movementStep = 5.0
    private enum CodingKeys: String, CodingKey { case backgroundAudioMode,backgroundAudio,contextEnabled,contextCapacity,showSpeakers,speakerColor,speakerNames,terminology,movementStep }
    init() {}
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy:CodingKeys.self)
        let legacy = try values.decodeIfPresent(Bool.self,forKey:.backgroundAudio) ?? false
        let mode = try values.decodeIfPresent(String.self,forKey:.backgroundAudioMode)
        backgroundAudioMode = mode.flatMap(BackgroundAudioMode.init(rawValue:)) ?? (legacy ? .real : .off)
        contextEnabled = try values.decodeIfPresent(Bool.self,forKey:.contextEnabled) ?? true
        contextCapacity = try values.decodeIfPresent(Int.self,forKey:.contextCapacity) ?? 5
        showSpeakers = try values.decodeIfPresent(Bool.self,forKey:.showSpeakers) ?? true
        speakerColor = try values.decodeIfPresent(String.self,forKey:.speakerColor) ?? "#A6C7D8"
        speakerNames = try values.decodeIfPresent(String.self,forKey:.speakerNames) ?? ""
        terminology = try values.decodeIfPresent(String.self,forKey:.terminology) ?? ""
        movementStep = try values.decodeIfPresent(Double.self,forKey:.movementStep) ?? 5
        validate()
    }
    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy:CodingKeys.self)
        try values.encode(backgroundAudioMode,forKey:.backgroundAudioMode)
        try values.encode(backgroundAudio,forKey:.backgroundAudio)
        try values.encode(contextEnabled,forKey:.contextEnabled)
        try values.encode(contextCapacity,forKey:.contextCapacity)
        try values.encode(showSpeakers,forKey:.showSpeakers)
        try values.encode(speakerColor,forKey:.speakerColor)
        try values.encode(speakerNames,forKey:.speakerNames)
        try values.encode(terminology,forKey:.terminology)
        try values.encode(movementStep,forKey:.movementStep)
    }
    mutating func validate() {
        contextCapacity = max(1,min(10,contextCapacity))
        movementStep = movementStep.isFinite ? max(1,min(1000,movementStep.rounded())) : 5
        speakerNames = String(speakerNames.prefix(2000)); terminology = String(terminology.prefix(8000))
        if speakerColor.range(of:"^#[0-9A-Fa-f]{6}$",options:.regularExpression) == nil { speakerColor = "#A6C7D8" }
    }
}
