import Foundation

/// One fresh candidate, no disk history. Observe all destinations so switching
/// output cannot replay a cue that was already delivered to the TV/phone.
struct TwitchOutbox {
    struct Item: Equatable { let id: String; let text: String; let expires: Double }
    private(set) var pending: Item?
    private var seen = Set<String>()
    private var attempts: [Double] = []
    private(set) var blockedUntil = 0.0
    private(set) var exhausted = false
    mutating func begin() {
        pending = nil; seen.removeAll(keepingCapacity:true); exhausted = false
        // Twitch limits belong to the account, not to the user's start/stop UI.
        // Keep attempt timestamps and server backoff across session restarts.
    }
    mutating func cancelPending() { pending = nil }
    mutating func observe(_ message: [String:Any], enabled: Bool, now: Double) {
        let type = message["type"] as? String ?? ""
        if type == "subtitle_clear" { pending = nil; return }
        if type == "subtitle_source_gone", message["id"] as? String == pending?.id { pending = nil; return }
        guard ["subtitle_show","subtitle_update"].contains(type),
              let id = message["id"] as? String, !id.isEmpty else { return }
        if let old = message["replaces_id"] as? String, pending?.id == old { pending = nil }
        guard !seen.contains(id), !exhausted else { return }
        // Fail closed instead of evicting identities and risking duplicate posts.
        guard seen.count < 4096 else { exhausted = true; pending = nil; return }
        seen.insert(id)
        guard enabled, let text = Self.format(message) else { return }
        let observed = message["observed_uptime"] as? Double ?? now
        guard observed.isFinite, observed <= now+0.1, now-observed < 8 else { return }
        pending = Item(id:id,text:text,expires:observed+8)
    }
    var depth: Int { pending == nil ? 0 : 1 }
    mutating func delay(now: Double) -> Double? {
        guard let item = pending else { return nil }
        if now >= item.expires { pending = nil; return nil }
        attempts.removeAll { now-$0 >= 30 }
        let next = max(blockedUntil, max((attempts.last ?? -100)+1.6, attempts.count >= 20 ? attempts[0]+30 : now))
        if next >= item.expires { pending = nil; return nil }
        return max(0,next-now)
    }
    mutating func take(now: Double) -> Item? {
        guard delay(now:now) == 0, let item = pending else { return nil }
        pending = nil; attempts.append(now); return item
    }
    mutating func backoff(until: Double) { blockedUntil = max(blockedUntil,until) }
    static func format(_ message: [String:Any]) -> String? {
        guard let raw = message["translated"] as? String else { return nil }
        func clean(_ text: String) -> String {
            // Discard control/bidi overrides supplied by OCR; add our own isolate.
            let spaced = text.unicodeScalars.map { CharacterSet.whitespacesAndNewlines.contains($0) ? UnicodeScalar(32)! : $0 }
            let scalars = spaced.filter { (!CharacterSet.controlCharacters.contains($0) || [0x200C,0x200D].contains($0.value)) && !(0x202A...0x202E).contains($0.value) && !(0x2066...0x2069).contains($0.value) }
            return String(String.UnicodeScalarView(scalars)).split(whereSeparator:{$0.isWhitespace}).joined(separator:" ")
        }
        let body = clean(raw)
        guard body.unicodeScalars.contains(where:{(0x0600...0x06FF).contains($0.value) && CharacterSet.letters.contains($0)}) else { return nil }
        let speaker = message["speaker"] as? [String:String]
        let name = clean(speaker?["arabic"] ?? speaker?["name"] ?? "")
        let text = name.isEmpty ? body : name+": "+body
        // Conservative scalar AND UTF-16 budget; never cut a grapheme or split a
        // long sentence across chat messages. Oversized dialogue is skipped whole.
        let result = "\u{2067}"+text+"\u{2069}"
        guard result.utf16.count <= 500, result.unicodeScalars.count <= 500 else { return nil }
        return result
    }
}
