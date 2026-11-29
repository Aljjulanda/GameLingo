import Foundation
import ZIPFoundation

/// Public failure details contain application-owned stages and numeric system codes, never paths/text.
enum SessionReportExportFailure: LocalizedError {
    case noRecordedSession
    case failed(stage: String, domain: String, code: Int)
    var errorDescription: String? {
        switch self {
        case .noRecordedSession: return "لا توجد جلسة مسجلة بعد. ابدأ الترجمة ثم أوقفها قبل تصدير التقرير."
        case .failed(let stage,let domain,let code):
            return "تعذر تجهيز تقرير الجلسة. رمز التشخيص: \(stage) / \(domain) / \(code). أرسل هذا الرمز لفحص السبب."
        }
    }
    static func safeCode(_ error: Error) -> String {
        let value = error as NSError
        let domain = [NSCocoaErrorDomain,NSPOSIXErrorDomain,"ZIPFoundation.ArchiveError","GameLingo.Report"].contains(value.domain) ? value.domain : "other"
        return "\(domain)/\(value.code)"
    }
    static func wrap(_ error: Error, stage: String) -> SessionReportExportFailure {
        if let known = error as? SessionReportExportFailure { return known }
        let value = error as NSError
        let domain = safeCode(error).split(separator:"/").first.map { String($0) } ?? "other"
        return .failed(stage:stage,domain:domain,code:value.code)
    }
}

/// One utility writer, bounded pending snapshots; no event-by-event disk or main-thread file I/O.
final class SessionReportStore {
    static let shared = SessionReportStore()
    static let fileBudget = 4*1024*1024, retainedSessions = 3
    private static let summaryBudget = 256*1024
    typealias ArchiveWriter = (URL,URL,URL) throws -> Void
    private let queue = DispatchQueue(label:"dev.gamelingo.session-report",qos:.utility,autoreleaseFrequency:.workItem)
    private let lock = NSLock()
    private var writing = false
    private var coalesced: UInt64 = 0, retentionDrops: UInt64 = 0
    private var lastWriteFailure = "not_observed"
    private let root: URL, exportRoot: URL
    private let archiveWriter: ArchiveWriter
    init(root: URL? = nil, exportRoot: URL? = nil, archiveWriter: ArchiveWriter? = nil) {
        self.root = root ?? FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("SessionReports",isDirectory:true)
        self.exportRoot = exportRoot ?? (root?.appendingPathComponent("Exports",isDirectory:true) ?? FileManager.default.urls(for:.cachesDirectory,in:.userDomainMask)[0].appendingPathComponent("SessionReportExports",isDirectory:true))
        self.archiveWriter = archiveWriter ?? Self.writeArchive
    }
    private var pending: [SessionDiagnosticReport] = []
    func checkpoint(_ value: SessionDiagnosticReport) {
        lock.lock()
        if writing {
            if let index = pending.firstIndex(where:{$0.sessionID == value.sessionID}) { pending[index] = value; coalesced &+= 1 }
            else { pending.append(value) }
            if pending.count > Self.retainedSessions { pending.removeFirst(); retentionDrops &+= 1 }
            lock.unlock(); return
        }
        writing = true; lock.unlock()
        queue.async { [self] in
            var next: SessionDiagnosticReport? = value
            while let current = next {
                autoreleasepool {
                    do { try persist(current) } catch { lastWriteFailure = SessionReportExportFailure.safeCode(error) }
                }
                lock.lock(); next = pending.isEmpty ? nil : pending.removeFirst()
                if next == nil { writing = false }; lock.unlock()
            }
        }
    }
    private func prepare(_ folder: URL) throws {
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        var directory = folder; var flags = URLResourceValues(); flags.isExcludedFromBackup = true; try directory.setResourceValues(flags)
        try FileManager.default.setAttributes([.protectionKey:FileProtectionType.completeUntilFirstUserAuthentication],ofItemAtPath:folder.path)
    }
    private static func encode(_ input: SessionDiagnosticReport) throws -> Data {
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601; encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(input)
        guard data.count <= fileBudget else { throw NSError(domain:"GameLingo.Report",code:1) }
        return data
    }
    private func persist(_ input: SessionDiagnosticReport) throws {
        try prepare(root)
        guard UUID(uuidString:input.sessionID) != nil else { throw NSError(domain:"GameLingo.Report",code:2) }
        var value = input
        lock.lock(); let merged = coalesced, dropped = retentionDrops; lock.unlock()
        for (key,text) in ["persistence_coalesced":String(merged),"persistence_retention_drops":String(dropped),"last_checkpoint_write_failure":lastWriteFailure]
            where value.metadata[key] != nil || value.metadata.count < 96 { value.metadata[key] = text }
        try Self.encode(value).write(to:root.appendingPathComponent(value.sessionID+".json"),options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])
        for file in try savedReports().dropFirst(Self.retainedSessions) { try? FileManager.default.removeItem(at:file) }
    }
    private func savedReports() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at:root,includingPropertiesForKeys:[.contentModificationDateKey])
            .filter{$0.pathExtension == "json" && UUID(uuidString:$0.deletingPathExtension().lastPathComponent) != nil}
            .sorted { ((try? $0.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate) ?? .distantPast) > ((try? $1.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
    }
    /// Lexical function scope closes the archive before any verification/move/share.
    private static func writeArchive(_ destination: URL, _ report: URL, _ summary: URL) throws {
        let archive = try Archive(url:destination,accessMode:.create)
        // The input is bounded; avoiding platform compression also makes failures reproducible.
        try archive.addEntry(with:"report.json",fileURL:report,compressionMethod:.none)
        try archive.addEntry(with:"summary.txt",fileURL:summary,compressionMethod:.none)
    }
    private static func attach(_ notes: [String:String], to report: inout SessionDiagnosticReport) {
        if report.metadata["export_details"] == nil, report.metadata.count >= 96 {
            let protected: Set<String> = ["app_version","app_build","control_version","control_build","source_commit","game","model"]
            if let key = report.metadata.keys.sorted().last(where:{!protected.contains($0)}) { report.metadata.removeValue(forKey:key) }
        }
        let data = (try? JSONSerialization.data(withJSONObject:notes,options:.sortedKeys)) ?? Data()
        report.metadata["export_details"] = String(decoding:data,as:UTF8.self)
    }
    private static func sanitizeSeries(_ report: inout SessionDiagnosticReport, notes: inout [String:String]) {
        // A malformed numeric sample must not poison an otherwise usable session.
        // Retire invalid samples with explicit accounting; never invent a measurement.
        let events = report.events.count, resources = report.resources.count
        report.events.removeAll { !$0.uptime.isFinite || $0.uptime < 0 }
        report.resources.removeAll { !$0.uptime.isFinite || $0.uptime < 0 || !$0.cpuOneCorePercent.isFinite || $0.cpuOneCorePercent < 0 }
        let removedEvents = events-report.events.count, removedResources = resources-report.resources.count
        report.eventEvictions &+= UInt64(removedEvents); report.resourceEvictions &+= UInt64(removedResources)
        if removedEvents > 0 { notes["invalid_event_samples_omitted"] = String(removedEvents) }
        if removedResources > 0 { notes["invalid_resource_samples_omitted"] = String(removedResources) }
        var unknownBattery = 0
        for index in report.resources.indices {
            if let battery = report.resources[index].battery, !battery.isFinite || !(0...1).contains(battery) {
                report.resources[index].battery = nil; unknownBattery += 1
            }
        }
        if unknownBattery > 0 { notes["invalid_battery_samples_unavailable"] = String(unknownBattery) }
    }
    func export(_ value: SessionDiagnosticReport?, completion: @escaping (Result<URL,Error>) -> Void) {
        queue.async { [self] in
            var stage = "report.load"
            do {
                var report: SessionDiagnosticReport
                var notes = ["format":"zip","checkpoint_state":"available"]
                if let value {
                    report = value
                    // A live report remains exportable even if checkpoint storage is unavailable.
                    do { try persist(value) } catch { notes["checkpoint_warning"] = SessionReportExportFailure.safeCode(error) }
                } else {
                    if !FileManager.default.fileExists(atPath:root.path) { throw SessionReportExportFailure.noRecordedSession }
                    guard let url = try savedReports().first else { throw SessionReportExportFailure.noRecordedSession }
                    guard (try url.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0) <= Self.fileBudget else { throw NSError(domain:"GameLingo.Report",code:1) }
                    let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
                    report = try decoder.decode(SessionDiagnosticReport.self,from:Data(contentsOf:url))
                }
                guard UUID(uuidString:report.sessionID) != nil else { throw NSError(domain:"GameLingo.Report",code:2) }
                Self.sanitizeSeries(&report,notes:&notes)
                stage = "export.directory"; try prepare(exportRoot)
                // Enumerate before creating output; cleanup must not turn a usable export into a failure.
                let existingExports = try FileManager.default.contentsOfDirectory(at:exportRoot,includingPropertiesForKeys:nil)
                // Retire only our abandoned staging directories; saved session JSON is untouched.
                for old in existingExports
                    where old.lastPathComponent.hasPrefix("stage-") && UUID(uuidString:String(old.lastPathComponent.dropFirst(6))) != nil {
                    try? FileManager.default.removeItem(at:old)
                }
                let staging = exportRoot.appendingPathComponent("stage-"+UUID().uuidString,isDirectory:true)
                try prepare(staging)
                defer { try? FileManager.default.removeItem(at:staging) }
                let json = staging.appendingPathComponent("report.json"), text = staging.appendingPathComponent("summary.txt"), zip = staging.appendingPathComponent("report.zip")
                Self.attach(notes,to:&report)
                stage = "report.encode"; let encoded = try Self.encode(report)
                stage = "report.write"; try encoded.write(to:json,options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])
                stage = "summary.write"
                let summaryData = Data(Self.summary(report).utf8)
                guard summaryData.count <= Self.summaryBudget else { throw NSError(domain:"GameLingo.Report",code:1) }
                try summaryData.write(to:text,options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])
                let output: URL
                var suffix = "zip"
                do {
                    stage = "archive.write"; try archiveWriter(zip,json,text)
                    stage = "archive.verify"
                    guard (try zip.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0) <= Self.fileBudget else { throw NSError(domain:"GameLingo.Report",code:1) }
                    let archive = try Archive(url:zip,accessMode:.read)
                    guard archive["report.json"] != nil, archive["summary.txt"] != nil else { throw NSError(domain:"GameLingo.Report",code:3) }
                    output = zip
                } catch {
                    // Keep one usable report when ZIP packaging fails, with the exact safe failure code.
                    notes["format"] = "json_fallback"; notes["zip_failure_stage"] = stage
                    notes["zip_failure_code"] = SessionReportExportFailure.safeCode(error)
                    Self.attach(notes,to:&report)
                    stage = "fallback.write"; try Self.encode(report).write(to:json,options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])
                    output = json; suffix = "json"
                }
                stage = "export.publish"
                let destination = exportRoot.appendingPathComponent("GameLingo-session-\(report.sessionID)-\(UUID().uuidString).\(suffix)")
                // Never replace an existing open/share URL. All source files are closed before rename.
                try FileManager.default.moveItem(at:output,to:destination)
                for old in existingExports
                    where old != destination && old.lastPathComponent.hasPrefix("GameLingo-session-") && ["zip","json"].contains(old.pathExtension) {
                    try? FileManager.default.removeItem(at:old)
                }
                // Retire build-17 share artifacts only after a replacement is safely published.
                for old in (try? FileManager.default.contentsOfDirectory(at:root,includingPropertiesForKeys:nil)) ?? []
                    where old.pathExtension == "zip" && (old.lastPathComponent.hasPrefix("GameLingo-session-") || old.lastPathComponent == "export-pending.zip") {
                    try? FileManager.default.removeItem(at:old)
                }
                DispatchQueue.main.async { completion(.success(destination)) }
            } catch {
                let failure = SessionReportExportFailure.wrap(error,stage:stage)
                DispatchQueue.main.async { completion(.failure(failure)) }
            }
        }
    }
    static func summary(_ report: SessionDiagnosticReport) -> String {
        let observed = report.counters.sorted{$0.key < $1.key}.map{"\($0.key): \($0.value)"}.joined(separator:"\n")
        return """
        GameLingo session diagnostics schema \(report.schema)
        Export: \(report.metadata["export_details"] ?? "not_recorded")
        Session: \(report.sessionID); state: \(report.state)
        App: \(report.metadata["app_version"] ?? "unknown") (\(report.metadata["app_build"] ?? "unknown")); source: \(report.metadata["source_commit"] ?? "unknown")
        TV: \(report.tv.sorted{$0.key < $1.key})
        Retained events/resources: \(report.events.count)/\(report.resources.count); evicted: \(report.eventEvictions)/\(report.resourceEvictions); sampled out: \(report.sampledOut)
        Evidence coverage is observed/not_observed/unavailable. Counts are hook invocations, not unique dialogue or proof of correctness. Counters include sampled/evicted events. Resources are a bounded suffix; cumulative measurement is in the summary.
        Uptime belongs to each process. TV snapshots contain phone send/receive brackets and TV uptime; never subtract unsynchronized device clocks. Legacy frame-to-ACK uses phone wall clock and includes return transit.
        TV accepted means receiver handling; draw callback means Canvas code executed, not proof of panel pixels, occlusion or semantic quality. No automated acceptance verdicts.
        Active/interrupted reports are incomplete checkpoints. Crash data and allocator ownership are unavailable. Instruments Allocations/VMTracker/Energy is required externally.
        No full frames/audio/video, credentials, raw network payloads or complete dialogue history. Game-text samples may be present locally; sharing occurs only via the user's export action.

        Confirmed observations (bounded samples; cumulative hook counts):
        \(observed)

        Hypotheses: No automated root-cause or semantic-quality attribution is made. Missing control receipts do not prove no tap. Pack/learning counters do not prove model training or improvement.
        Missing evidence: Full OCR rejection explanations, actual panel visibility/occlusion, Control registration/signing, allocator attribution and crash stacks are unavailable. TV handshake events before the correlated session begins are not retroactively fabricated.

        Existing measurement summary (definitions above; may include labeled process checkpoints):
        \(report.summary)
        """
    }
}
