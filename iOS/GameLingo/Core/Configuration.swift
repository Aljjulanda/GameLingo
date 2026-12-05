import Foundation

/// Independent global store and wire namespace; legacy display/profile schema is untouched.
struct SourceCoverSettings: Codable, Equatable {
    var enabled = false
    var values: [String:JSONValue] = defaults
    static let defaults: [String:JSONValue] = [
        "font_size":.number(48), "min_font_size":.number(32), "font_weight":.number(600), "text_color":.string("#FFFFFF"),
        "background_color":.string("#101418"), "background_opacity":.number(100),
        "padding_x":.number(16), "padding_y":.number(12), "offset_x":.number(0), "offset_y":.number(0),
        "max_width":.number(85), "max_height":.number(40), "max_lines":.number(6), "line_spacing":.number(6),
        "alignment":.string("center"), "fade_ms":.number(200), "absence_ms":.number(750)
    ]
    static let bounds: [String:ClosedRange<Double>] = [
        "font_size":24...96, "min_font_size":24...64, "font_weight":100...900, "background_opacity":0...100,
        "padding_x":0...80, "padding_y":0...80, "offset_x":(-10)...10, "offset_y":(-10)...10,
        "max_width":10...100, "max_height":5...90, "max_lines":1...16, "line_spacing":0...30,
        "fade_ms":0...1000, "absence_ms":0...2000
    ]
    func number(_ key: String) -> Double { if case .number(let n) = values[key] { return n }; return 0 }
    func string(_ key: String) -> String { if case .string(let s) = values[key] { return s }; return "" }
    mutating func set(_ key: String, _ value: JSONValue) { values[key] = value; validate() }
    mutating func validate() {
        values = Self.defaults.merging(values.filter { Self.defaults[$0.key] != nil }) { _,new in new }
        for (key,original) in Self.defaults {
            switch (original,values[key]) {
            case (.number,.number(let n)):
                if let range = Self.bounds[key], n.isFinite { values[key] = .number(min(range.upperBound,max(range.lowerBound,n))) }
                else { values[key] = original }
            case (.string,.string(let s)):
                if key.hasSuffix("color") ? s.range(of:"^#[0-9A-Fa-f]{6}$",options:.regularExpression) == nil : !["left","center","right"].contains(s) { values[key] = original }
            default: values[key] = original
            }
        }
        values["min_font_size"] = .number(min(number("font_size"),number("min_font_size")))
        values["max_lines"] = .number(number("max_lines").rounded())
    }
    var wire: [String:Any] { var result = values.mapValues(\.object); result["enabled"] = enabled; return result }
    mutating func restoreAppearance() { values = Self.defaults }
}

/// Full captured image coordinates, top-left origin. No ROI, overscan or TV coordinates on the wire.
struct DialogueSourceGeometry: Equatable {
    var box: SourceBox
    var frameAspect: Double
    var frameMilliseconds: Int64
    var parts: [DialogueSourcePart] = []
    var valid: Bool { box.isValid && frameAspect.isFinite && (0.5...4).contains(frameAspect) && frameMilliseconds >= 0 && parts.count <= 8 && parts.filter(\.speaker).count <= 1 && (parts.isEmpty || parts.contains { !$0.speaker }) && parts.allSatisfy { $0.box.isValid && box.contains($0.box,tolerance:0.002) } }
    var wire: [String:Any] {
        var value: [String:Any] = ["x":box.x,"y":box.y,"w":box.w,"h":box.h,"frame_aspect":frameAspect,"frame_ms":frameMilliseconds]
        if !parts.isEmpty { value["parts"] = parts.map { ["x":$0.box.x,"y":$0.box.y,"w":$0.box.w,"h":$0.box.h,"role":$0.speaker ? "speaker" : "body"] as [String:Any] } }
        return value
    }
    // Real Vision fixtures confirm that this request's ROI observations are
    // local to that region for BOTH handlers. Selection already projects them
    // into the complete frame. Only a manually rounded crop needs rebasing.
    static func coverage(_ selected: SourceBox, region: SourceBox, actualRegion: SourceBox? = nil) -> SourceBox? {
        guard region.isValid, selected.isValid else { return nil }
        guard let actualRegion else { return selected }
        guard actualRegion.isValid else { return nil }
        let result = SourceBox(x:actualRegion.x+(selected.x-region.x)/region.w*actualRegion.w,y:actualRegion.y+(selected.y-region.y)/region.h*actualRegion.h,w:selected.w/region.w*actualRegion.w,h:selected.h/region.h*actualRegion.h)
        return result.isValid ? result : nil
    }
    static func isUnclipped(_ box: SourceBox, region: SourceBox, frameWidth: Double, frameHeight: Double) -> Bool {
        guard box.isValid, region.isValid, frameWidth.isFinite, frameHeight.isFinite, frameWidth > 0, frameHeight > 0 else { return false }
        let px = 1/frameWidth, py = 1/frameHeight
        guard region.contains(box,tolerance:max(px,py)) else { return false }
        // Internal ROI edges can cut off another word/line. The outer image
        // edges cannot hide more visible image pixels and remain coverable.
        return !(region.x > 0 && box.x <= region.x+px || region.y > 0 && box.y <= region.y+py || region.x+region.w < 1 && box.x+box.w >= region.x+region.w-px || region.y+region.h < 1 && box.y+box.h >= region.y+region.h-py)
    }
}

struct DialogueSourcePart: Equatable {
    var box: SourceBox
    var speaker = false
}

enum SourceCoverTiming {
    /// absence includes the fade, matching TV's sourceGone deadline.
    static func alpha(elapsed: Double, absence: Double, fade: Double) -> Double {
        let remaining = max(0,absence)-max(0,elapsed)
        guard remaining > 0 else { return 0 }
        return fade <= 0 ? 1 : min(1,remaining/fade)
    }
}

enum LingoError: LocalizedError {
    case invalid(String)
    var errorDescription: String? { if case .invalid(let text) = self { return text }; return nil }
}

enum LAN {
    static func isPrivateIPv4(_ host: String) -> Bool {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        let a = parts.compactMap { Int($0) }
        guard a.count == 4, a.allSatisfy({ (0...255).contains($0) }), parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }) else { return false }
        return a[0] == 10 || (a[0] == 192 && a[1] == 168) || (a[0] == 172 && (16...31).contains(a[1]))
    }
}

struct ConsoleCredentials: Codable, Identifiable {
    var id: String
    var name: String
    var host: String
    var registrationKey: Data
    var key: Data
    func validate() throws {
        guard !id.isEmpty, LAN.isPrivateIPv4(host), registrationKey.count == 16, key.count == 16 else {
            throw LingoError.invalid("بيانات تسجيل PS5 غير صالحة")
        }
    }
    static func accountID(_ base64: String, pin: String) throws -> Data {
        guard let id = Data(base64Encoded: base64.trimmingCharacters(in: .whitespacesAndNewlines)), id.count == 8,
              pin.count == 8, pin.utf8.allSatisfy({ (48...57).contains($0) }) else {
            throw LingoError.invalid("أدخل Account ID بصيغة Base64 من 8 بايت ورمز ربط من 8 أرقام")
        }
        return id
    }
}

enum PerformanceMode: String, Codable, CaseIterable, Hashable {
    case economy, balanced, performance
    var rate: Double { switch self { case .economy: return 2; case .balanced: return 4; case .performance: return 8 } }
    var title: String { switch self { case .economy: return "اقتصادي"; case .balanced: return "متوازن"; case .performance: return "أداء" } }
    func samplingRate(thermal: Int, lowPower: Bool) -> Double {
        if thermal >= 3 { return 0 }
        return min(rate, thermal >= 2 || lowPower ? 2 : rate)
    }
}

enum JSONValue: Codable, Equatable {
    case number(Double), bool(Bool), string(String)
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let value = try? c.decode(Bool.self) { self = .bool(value) }
        else if let value = try? c.decode(Double.self) { self = .number(value) }
        else { self = .string(try c.decode(String.self)) }
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self { case .number(let v): try c.encode(v); case .bool(let v): try c.encode(v); case .string(let v): try c.encode(v) }
    }
    var object: Any { switch self { case .number(let v): return v; case .bool(let v): return v; case .string(let v): return v } }
}

struct DisplaySchema: Decodable {
    var defaults: [String: JSONValue]
    var bounds: [String: [Double]]
    static let shared: DisplaySchema = {
        #if SWIFT_PACKAGE
        let bundle = Bundle.module
        #else
        let bundle = Bundle.main
        #endif
        return try! JSONDecoder().decode(DisplaySchema.self, from: Data(contentsOf: bundle.url(forResource: "tv-display-schema", withExtension: "json")!))
    }()
}

struct TVSettings: Codable, Equatable {
    var values = DisplaySchema.shared.defaults
    var revision: Int64 = 0
    func number(_ key: String) -> Double { if case .number(let v) = values[key] { return v }; return 0 }
    func bool(_ key: String) -> Bool { if case .bool(let v) = values[key] { return v }; return false }
    func string(_ key: String) -> String { if case .string(let v) = values[key] { return v }; return "" }
    mutating func set(_ key: String, _ value: JSONValue) {
        guard let original = DisplaySchema.shared.defaults[key] else { return }
        switch (original,value) {
        case (.number, .number(let n)):
            guard n.isFinite, let bounds = DisplaySchema.shared.bounds[key] else { return }
            values[key] = .number(max(bounds[0],min(bounds[1],n)))
        case (.bool, .bool): values[key] = value
        case (.string, .string(let s)):
            if key.hasSuffix("color") && s.range(of: "^#[0-9A-Fa-f]{6}$", options: .regularExpression) == nil { return }
            values[key] = .string(String(s.prefix(80)))
        default: return
        }
        values["max_seconds"] = .number(max(number("min_seconds"),number("max_seconds")))
        values["hard_seconds"] = .number(max(number("min_seconds"),number("hard_seconds")))
        revision = max(revision+1,Int64(Date().timeIntervalSince1970*1000))
    }
    var wire: [String: Any] { var result = values.mapValues(\.object); result["revision"] = revision; return result }
    static func importWire(_ data: Data) throws -> TVSettings {
        guard data.count <= 1_048_576, let object = try JSONSerialization.jsonObject(with:data) as? [String:Any] else { throw LingoError.invalid("ملف إعدادات غير صالح") }
        let raw = object["display"] as? [String:Any] ?? object["settings"] as? [String:Any] ?? object
        let known = raw.filter { DisplaySchema.shared.defaults[$0.key] != nil }
        guard !known.isEmpty else { throw LingoError.invalid("لا يحتوي الملف على مظهر ترجمة محفوظ") }
        let decoded = try JSONDecoder().decode([String:JSONValue].self,from:JSONSerialization.data(withJSONObject:known))
        var settings = TVSettings()
        for (key,value) in decoded { settings.set(key,value) }
        let incoming = (raw["revision"] as? NSNumber)?.int64Value ?? 0
        settings.revision = max(settings.revision,incoming+1)
        return settings
    }
    mutating func preset(_ name: String) {
        values = DisplaySchema.shared.defaults
        switch name {
        case "Classic": set("background",.bool(false)); set("outline",.bool(true))
        case "Cinema": set("outline",.bool(false))
        case "Gaming": set("bold",.bool(true)); set("outline_width",.number(3)); set("background_opacity",.number(75))
        case "Minimal": set("background",.bool(false)); set("outline",.bool(false))
        default: break
        }
        revision = max(revision+1,Int64(Date().timeIntervalSince1970*1000))
    }
}

struct AppSettings: Codable {
    // Global by design: never part of GameOptions or a game's undo snapshot.
    var sourceCover = SourceCoverSettings()
    var display = TVSettings()
    var roi = SourceBox.dialogue
    var mode = PerformanceMode.balanced
    var selectedConsoleID: String?
    var localIP = ""
    var dimScreen = false
    var advanced = AdvancedSettings()
    private enum CodingKeys: String, CodingKey { case display,roi,mode,selectedConsoleID,localIP,dimScreen,advanced,sourceCover }
    init() {}
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy:CodingKeys.self)
        sourceCover = (try? values.decodeIfPresent(SourceCoverSettings.self,forKey:.sourceCover)) ?? SourceCoverSettings()
        sourceCover.validate()
        display = try values.decodeIfPresent(TVSettings.self,forKey:.display) ?? TVSettings()
        roi = try values.decodeIfPresent(SourceBox.self,forKey:.roi) ?? .dialogue
        mode = try values.decodeIfPresent(PerformanceMode.self,forKey:.mode) ?? .balanced
        selectedConsoleID = try values.decodeIfPresent(String.self,forKey:.selectedConsoleID)
        localIP = try values.decodeIfPresent(String.self,forKey:.localIP) ?? ""
        dimScreen = try values.decodeIfPresent(Bool.self,forKey:.dimScreen) ?? false
        advanced = try values.decodeIfPresent(AdvancedSettings.self,forKey:.advanced) ?? AdvancedSettings()
        advanced.validate()
    }
    static func load(from defaults: UserDefaults = .standard) -> AppSettings {
        guard let data = defaults.data(forKey: "GameLingo.settings.v1"), var value = try? JSONDecoder().decode(Self.self,from: data) else { return Self() }
        if !value.roi.isValid { value.roi = .dialogue }
        var validated = TVSettings()
        for (key,item) in value.display.values { validated.set(key,item) }
        validated.revision = max(value.display.revision,validated.revision)
        value.display = validated
        return value
    }
    func save(to defaults: UserDefaults = .standard) throws {
        defaults.set(try JSONEncoder().encode(self),forKey: "GameLingo.settings.v1")
    }
}
