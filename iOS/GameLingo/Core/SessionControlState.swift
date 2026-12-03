import Foundation

/// Persist actual connection state with a short lease, never an independent toggle.
struct SessionControlSnapshot: Codable, Sendable {
    enum Phase: String, Codable, Sendable { case stopped, starting, active, recovering, suspended }
    var phase: Phase
    var updated: Date
    func isActive(now: Date = Date()) -> Bool { phase == .active && (0...12).contains(now.timeIntervalSince(updated)) }
    // Pending/recovering sessions must also be switchable OFF. Enabled does
    // not claim that the PS5 has connected or translated frames are arriving.
    func isEnabled(now: Date = Date()) -> Bool { enabledValue(now:now) == true }
    func enabledValue(now: Date = Date()) -> Bool? {
        guard (0...12).contains(now.timeIntervalSince(updated)) else { return nil }
        return phase != .stopped
    }
}
enum SessionControlStore {
    static let group = "group.dev.gamelingo.ios"
    static let kind = "dev.gamelingo.ios.translation"
    static var sharedStorageAvailable: Bool {
        #if os(iOS)
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier:group) != nil
        #else
        return UserDefaults(suiteName:group) != nil
        #endif
    }
    private static var defaults: UserDefaults { UserDefaults(suiteName:group) ?? .standard }
    static func snapshot(sharedAvailable: Bool = sharedStorageAvailable) -> SessionControlSnapshot {
        guard sharedAvailable else { return SessionControlSnapshot(phase:.stopped,updated:Date(timeIntervalSince1970:0)) }
        let d = defaults; d.synchronize()
        return d.data(forKey:"session.actual.v1").flatMap{try? JSONDecoder().decode(SessionControlSnapshot.self,from:$0)} ?? SessionControlSnapshot(phase:.stopped,updated:Date(timeIntervalSince1970:0))
    }
    static func save(_ phase: SessionControlSnapshot.Phase) {
        let data = try? JSONEncoder().encode(SessionControlSnapshot(phase:phase,updated:Date()))
        // Keep local diagnosis available, but never pass a local fallback off as
        // cross-process confirmation when the group container is unavailable.
        UserDefaults.standard.set(data,forKey:"session.actual.v1")
        if sharedStorageAvailable, let shared = UserDefaults(suiteName:group) {
            shared.set(data,forKey:"session.actual.v1"); shared.synchronize()
        }
    }
}

/// Bounded command receipts; no game text, credentials or independent session state.
enum ControlCommandReceipt {
    static func record(_ stage: String, detail: String = "", extensionProcess: Bool = false) {
        let key = extensionProcess ? "control.extension.receipt.v1" : "control.app.receipt.v1"
        let value = ["stage":stage,"detail":String(detail.prefix(240)),"at":ISO8601DateFormatter().string(from:Date()),
                     "uptime":String(ProcessInfo.processInfo.systemUptime),"process":extensionProcess ? "extension" : "app",
                     "version":Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "unknown",
                     "build":Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String ?? "unknown"]
        for d in [UserDefaults.standard, UserDefaults(suiteName:SessionControlStore.group)].compactMap({$0}) {
            let historyKey = "control.\(extensionProcess ? "extension" : "app").history.v1"
            var history = d.array(forKey:historyKey) as? [[String:String]] ?? []
            // Store only structured receipt provenance, never error descriptions or account text.
            var receipt = value; receipt.removeValue(forKey:"detail")
            if detail == "true" || detail == "false" { receipt["desired"] = detail }
            history.append(receipt)
            d.set(Array(history.suffix(16)),forKey:historyKey)
            d.set(value,forKey:key); d.synchronize()
        }
    }
    static func diagnosticHistory(since: Date) -> String {
        var records: [[String:String]] = []
        for process in ["app","extension"] {
            if process == "extension" && !SessionControlStore.sharedStorageAvailable {
                records.append(["process":process,"coverage":"unavailable_shared_storage"]); continue
            }
            let source = process == "app" ? UserDefaults.standard : UserDefaults(suiteName:SessionControlStore.group)
            for var value in (source?.array(forKey:"control.\(process).history.v1") as? [[String:String]] ?? []).suffix(16) {
                guard let raw = value["at"], let at = ISO8601DateFormatter().date(from:raw), at >= since.addingTimeInterval(-2) else { continue }
                value["scope"] = at < since ? "explicit_two_second_pre_start_receipt" : "in_session"
                records.append(value)
            }
        }
        let data = (try? JSONSerialization.data(withJSONObject:records,options:.sortedKeys)) ?? Data()
        return String(decoding:data,as:UTF8.self)
    }
    static func diagnosticSummary(since: Date) -> String {
        let shared = UserDefaults(suiteName:SessionControlStore.group)
        var result: [String] = []
        for extensionProcess in [false,true] {
            let process = extensionProcess ? "extension" : "app"
            if extensionProcess && !SessionControlStore.sharedStorageAvailable { result.append("extension=unavailable_shared_storage; absence_does_not_prove_no_tap"); continue }
            let source = extensionProcess ? shared : UserDefaults.standard
            guard let value = source?.dictionary(forKey:"control.\(process).receipt.v1"),
                  let at = value["at"] as? String, let date = ISO8601DateFormatter().date(from:at) else {
                result.append("\(process)=not_observed"); continue
            }
            guard date >= since else { result.append("\(process)=not_observed_in_session; older_receipt_excluded"); continue }
            result.append("\(process)=\(value["stage"] as? String ?? "unknown") at=\(at) uptime=\(value["uptime"] as? String ?? "unknown") build=\(value["build"] as? String ?? "unknown"); latest_receipt_only")
        }
        return result.joined(separator:"; ")
    }
    static func summary() -> String {
        let shared = UserDefaults(suiteName:SessionControlStore.group); shared?.synchronize()
        return ["control.extension.receipt.v1","control.app.receipt.v1"].compactMap { key in
            let value = (key.contains("extension") ? shared?.dictionary(forKey:key) : UserDefaults.standard.dictionary(forKey:key))
            guard let value else { return nil }
            return ["at","stage","detail"].compactMap{value[$0] as? String}.filter{!$0.isEmpty}.joined(separator:" · ")
        }.joined(separator:"\n")
    }
}
