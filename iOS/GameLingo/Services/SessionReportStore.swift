import Foundation
import ZIPFoundation

/// At most one writer/export owns bounded snapshots. No per-event disk writes.
final class SessionReportStore {
    static let shared = SessionReportStore()
    static let fileBudget = 4*1024*1024, retainedSessions = 3
    private let queue = DispatchQueue(label:"dev.gamelingo.session-report",qos:.utility,autoreleaseFrequency:.workItem)
    private let lock = NSLock()
    private var writing = false
    private var coalesced: UInt64 = 0, retentionDrops: UInt64 = 0
    private var lastWriteFailure = "not_observed"
    private let root: URL
    init(root: URL? = nil) {
        self.root = root ?? FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("SessionReports",isDirectory:true)
    }
    // Checkpoints coalesce under backpressure; Stop never waits for I/O.
    private var pending: [SessionDiagnosticReport] = []
    func checkpoint(_ value: SessionDiagnosticReport) {
        lock.lock()
        if writing {
            if let index = pending.firstIndex(where:{$0.sessionID == value.sessionID}) { pending[index] = value; coalesced &+= 1 }
            else { pending.append(value) }
            // Same three-session retention rule under slow disk/rapid restarts.
            if pending.count > Self.retainedSessions { pending.removeFirst(); retentionDrops &+= 1 }
            lock.unlock(); return
        }
        writing = true; lock.unlock()
        queue.async { [self] in
            var next: SessionDiagnosticReport? = value
            while let current = next {
                do { try persist(current) } catch { lastWriteFailure = "write_failed_code_\((error as NSError).code); previous atomic report retained" }
                lock.lock(); next = pending.isEmpty ? nil : pending.removeFirst()
                if next == nil { writing = false }; lock.unlock()
            }
        }
    }
    private func prepare() throws {
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        var folder = root; var flags = URLResourceValues(); flags.isExcludedFromBackup = true; try folder.setResourceValues(flags)
        try FileManager.default.setAttributes([.protectionKey:FileProtectionType.completeUntilFirstUserAuthentication],ofItemAtPath:root.path)
    }
    private func persist(_ input: SessionDiagnosticReport) throws {
        try prepare()
        var value = input
        lock.lock(); let merged = coalesced, dropped = retentionDrops; lock.unlock()
        value.metadata["persistence_coalesced"] = String(merged)
        value.metadata["persistence_retention_drops"] = String(dropped)
        value.metadata["last_checkpoint_write_failure"] = lastWriteFailure
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601; encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(value)
        guard data.count <= Self.fileBudget else { throw LingoError.invalid("Diagnostic report exceeded budget") }
        try data.write(to:root.appendingPathComponent(value.sessionID+".json"),options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])
        let files = try FileManager.default.contentsOfDirectory(at:root,includingPropertiesForKeys:[.contentModificationDateKey])
            .filter{$0.pathExtension == "json"}.sorted { ((try? $0.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate) ?? .distantPast) > ((try? $1.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
        for file in files.dropFirst(Self.retainedSessions) { try? FileManager.default.removeItem(at:file) }
    }
    func export(_ value: SessionDiagnosticReport?, completion: @escaping (Result<URL,Error>) -> Void) {
        // Caller admits one export at a time. Existing local report is a valid phone-only fallback.
        queue.async { [self] in
            do {
                if let value { try persist(value) }
                try prepare()
                let files = try FileManager.default.contentsOfDirectory(at:root,includingPropertiesForKeys:[.contentModificationDateKey])
                    .filter{$0.pathExtension == "json"}.sorted { ((try? $0.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate) ?? .distantPast) > ((try? $1.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
                guard let reportURL = value.map({root.appendingPathComponent($0.sessionID+".json")}) ?? files.first else { throw LingoError.invalid("No recorded session available") }
                let size = try reportURL.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0
                guard size <= Self.fileBudget else { throw LingoError.invalid("Diagnostic file exceeds budget") }
                let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
                let report = try decoder.decode(SessionDiagnosticReport.self,from:Data(contentsOf:reportURL))
                let text = Self.summary(report)
                let summaryURL = root.appendingPathComponent("summary.txt")
                try Data(text.utf8).write(to:summaryURL,options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])
                defer { try? FileManager.default.removeItem(at:summaryURL) }
                let zip = root.appendingPathComponent("GameLingo-session-\(report.sessionID).zip")
                let temporary = root.appendingPathComponent("export-pending.zip")
                try? FileManager.default.removeItem(at:temporary)
                defer { try? FileManager.default.removeItem(at:temporary) }
                let archive = try Archive(url:temporary,accessMode:.create)
                try archive.addEntry(with:"report.json",fileURL:reportURL,compressionMethod:.deflate)
                try archive.addEntry(with:"summary.txt",fileURL:summaryURL,compressionMethod:.deflate)
                guard (try temporary.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0) <= Self.fileBudget else { throw LingoError.invalid("Diagnostic export exceeds budget") }
                if FileManager.default.fileExists(atPath:zip.path) { _ = try FileManager.default.replaceItemAt(zip,withItemAt:temporary) }
                else { try FileManager.default.moveItem(at:temporary,to:zip) }
                // Retain one share artifact plus three reports (<=16 MiB total, plus bounded atomic staging).
                for old in try FileManager.default.contentsOfDirectory(at:root,includingPropertiesForKeys:nil) where old.pathExtension == "zip" && old != zip { try? FileManager.default.removeItem(at:old) }
                try FileManager.default.setAttributes([.protectionKey:FileProtectionType.completeUntilFirstUserAuthentication],ofItemAtPath:zip.path)
                DispatchQueue.main.async { completion(.success(zip)) }
            } catch { DispatchQueue.main.async { completion(.failure(error)) } }
        }
    }
    static func summary(_ report: SessionDiagnosticReport) -> String {
        let observed = report.counters.sorted{$0.key < $1.key}.map{"\($0.key): \($0.value)"}.joined(separator:"\n")
        return """
        GameLingo session diagnostics schema \(report.schema)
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
