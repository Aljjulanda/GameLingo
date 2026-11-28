import Foundation

struct ImprovementExample: Codable, Equatable, Identifiable {
    var id = UUID().uuidString
    var game: String, source: String, context: String
    var confidence: Double
    var observations = 1
    var trustedTarget: String?
    var authority: String?
    var created = Date()
    var model = "argos-en_ar-1.0"
    var evidence: LearningEvidence? = nil
    var candidateTarget: String? = nil
    var observedOrigin: TranslationOrigin? = nil
    var ocrReference: String? = nil
    var observationKey: String { game+"|"+PackLookupKey.normalized(source)+"|"+(evidence?.speakerName ?? "-")+"|"+context }
    var valid: Bool { UserDataFile.validGame(game) && game != "general" && !source.isEmpty && source.count <= 1800 && context.count <= 4096 && confidence.isFinite && (0...1).contains(confidence) && (1...1000).contains(observations) && (trustedTarget?.count ?? 0) <= 2400 && (candidateTarget?.count ?? 0) <= 2400 && (ocrReference?.count ?? 0) <= 500 }
}
struct ImprovementProposal: Codable, Identifiable {
    var id: String
    var example: ImprovementExample
    var candidate: String
    var accepted: Bool
    var reason: String
    var version = 1
}
struct ApprovedMemoryEntry: Codable, Equatable, Identifiable {
    var id: String
    var game: String, source: String, context: String, target: String, authority: String, model: String
    var version = 1
    var created = Date()
    var valid: Bool { UUID(uuidString:id) != nil && UserDataFile.validGame(game) && game != "general" && !source.isEmpty && source.count <= 1800 && !context.isEmpty && context.count <= 4096 && !target.isEmpty && target.count <= 2400 && authority.hasPrefix("pack-exact:") && authority.count <= 120 && version == 1 }
}
struct ImprovedMemorySnapshot {
    var entries: [ApprovedMemoryEntry] = []
    var version = 0
    var aliases: [String:String] = [:]
    var corrections: [LearnedOCRCorrection] = []
    func correctedOCR(game: String, source: String, context: String, authority: String? = nil) -> String? {
        let candidates = corrections.filter { (aliases[$0.game] ?? $0.game) == (aliases[game] ?? game) && $0.source == source && $0.context == context && $0.valid && (authority == nil || authority == $0.authority) }
        let targets = Set(candidates.map(\.reference))
        return targets.count == 1 ? targets.first : nil
    }
    func lookup(game: String, source: String, context: String, authority: String? = nil) -> String? {
        guard game != "general", !context.isEmpty else { return nil }
        let matches = entries.filter { entry in
            (aliases[entry.game] ?? entry.game) == (aliases[game] ?? game) && entry.source == source && Self.matchesContext(entry.context,context) && (authority == nil || authority == entry.authority)
        }
        let targets = Set(matches.map(\.target))
        return targets.count == 1 ? targets.first : nil
    }
    private static func matchesContext(_ saved: String, _ current: String) -> Bool {
        if saved == current { return true }
        let a = saved.components(separatedBy:"|"), b = current.components(separatedBy:"|")
        // Legacy two-line context may rank an entry, but never cross speakers.
        return a.count >= 3 && a.count <= b.count && a.first == b.first && Array(a.dropFirst()) == Array(b.suffix(a.count-1))
    }
}

struct LearnedOCRCorrection: Codable, Equatable {
    var game: String, source: String, reference: String, context: String, authority: String
    var valid: Bool {
        UserDataFile.validGame(game) && !context.isEmpty && context.count <= 4096 && source.count <= 500 && reference.count <= 500 && authority.hasPrefix("pack-ocr:") && PackFuzzyMatching.kind(source:source,reference:reference) == .ocrTolerant
    }
}
enum ImprovementGate {
    /// Independent authority is mandatory. A model agreeing with its prior output
    /// is not evidence. Exact reference equality is deliberately conservative.
    static func rejection(_ example: ImprovementExample, candidate: String, existing: [ApprovedMemoryEntry]) -> String? {
        guard example.valid, example.confidence >= 0.9, example.observations >= 2, !example.context.isEmpty else { return "OCR/context evidence insufficient" }
        guard let authority = example.authority, authority.hasPrefix("pack-exact:"), let reference = example.trustedTarget, !reference.isEmpty else { return "No independent exact-pack authority" }
        guard !candidate.isEmpty, candidate.count <= 2400, SubtitlePresentation.clean(candidate) == candidate,
              DialogueText.normalized(candidate) == DialogueText.normalized(reference) else { return "Candidate disagrees with independent reference" }
        let sourceNumbers = DialogueText.matches(example.source,"[0-9]+")
        let targetNumbers = DialogueText.matches(candidate,"[0-9]+")
        guard sourceNumbers == targetNumbers else { return "Number preservation failed" }
        let negatives = Set(["not","never","no","cannot","cant","dont","wont","without"])
        if !negatives.isDisjoint(with:DialogueText.exactWords(example.source)), !["لا","لم","لن","ليس","بدون","غير","ممنوع"].contains(where:{candidate.split(whereSeparator:\.isWhitespace).contains(Substring($0))}) { return "Negation evidence missing" }
        if existing.contains(where:{$0.game == example.game && $0.source == example.source && $0.context == example.context && $0.authority == authority && $0.target != candidate}) { return "Conflicting approved context" }
        return nil
    }
}

/// Three separate, bounded local files. No images, uploader, recursive training,
/// auto-generated menu templates, or changes to explicit user corrections.
final class ImprovementMemoryStore {
    private let root: URL
    private(set) var raw: [ImprovementExample] = []
    private(set) var proposals: [ImprovementProposal] = []
    private(set) var approved: [ApprovedMemoryEntry] = []
    private(set) var corrections: [LearnedOCRCorrection] = []
    private var rawDirty = false
    private var nextPrune = Date.distantPast
    private(set) var rawWrites = 0
    init(root: URL) throws {
        self.root = root
        func read<T: Decodable>(_ name: String, _ type: T.Type) throws -> T? {
            let file = root.appendingPathComponent(name+".json")
            return FileManager.default.fileExists(atPath:file.path) ? try JSONDecoder().decode(type,from:UserDataFile.read(file)) : nil
        }
        raw = try read("raw",[ImprovementExample].self) ?? []; proposals = try read("proposals",[ImprovementProposal].self) ?? []; approved = try read("approved",[ApprovedMemoryEntry].self) ?? []
        corrections = try read("ocr-corrections",[LearnedOCRCorrection].self) ?? []
        let previousSchema = try read("schema",Int.self) ?? 2
        guard (0...3).contains(previousSchema) else { throw PackFailure.unsupported }
        guard corrections.count <= 200, corrections.allSatisfy(\.valid) else { throw PackFailure.invalid }
        guard raw.count <= 200, proposals.count <= 200, approved.count <= 500, raw.allSatisfy(\.valid), approved.allSatisfy(\.valid), proposals.allSatisfy({$0.example.valid && $0.candidate.count <= 2400 && $0.reason.count <= 200}) else { throw LingoError.invalid("ذاكرة التحسين غير صالحة؛ لم يُعدل الأصل") }
        // Preserve pre-cleanup bytes exactly once. All later writes are atomic.
        let original = root.appendingPathComponent("raw.json"), backup = root.appendingPathComponent("raw-before-060.json")
        if previousSchema < 3, FileManager.default.fileExists(atPath:original.path), !FileManager.default.fileExists(atPath:backup.path) {
            try UserDataFile.write(UserDataFile.read(original),to:backup)
        }
        var seen = Set<String>()
        let cleaned = raw.reversed().filter { seen.insert($0.observationKey).inserted }.reversed()
        rawDirty = cleaned.count != raw.count; raw = Array(cleaned)
        try prune(); try flush()
        if previousSchema < 3 { try save("schema",3) }
    }
    private func save<T: Encodable>(_ name: String, _ value: T) throws { try UserDataFile.write(JSONEncoder().encode(value),to:root.appendingPathComponent(name+".json")) }
    func observe(_ example: ImprovementExample, consent: Bool, persist: Bool = true) throws {
        guard consent, example.valid, !TextPrivacy.excluded(example.source) else { return }
        if Date() >= nextPrune { try prune(); nextPrune = Date().addingTimeInterval(60) }
        if let index = raw.firstIndex(where:{$0.observationKey == example.observationKey}) {
            if let incoming = example.authority, let previous = raw[index].authority, incoming != previous {
                // A replacement pack starts fresh independent evidence. Its
                // observation must not inherit an old proposal ID or counts.
                raw[index] = example
            }
            if example.trustedTarget == nil && example.candidateTarget == nil { raw[index].observations = min(1000,raw[index].observations+1) }
            raw[index].confidence = min(raw[index].confidence,example.confidence)
            if let evidence = example.evidence { raw[index].evidence = evidence }
            if let target = example.trustedTarget { raw[index].trustedTarget = target; raw[index].authority = example.authority }
            if let target = example.candidateTarget { raw[index].candidateTarget = target; raw[index].observedOrigin = example.observedOrigin }
            if let reference = example.ocrReference { raw[index].ocrReference = reference; raw[index].authority = example.authority }
        } else { raw.append(example); raw = Array(raw.suffix(200)) }
        rawDirty = true
        if persist { try flush() }
    }
    func flush() throws { if rawDirty { try save("raw",raw); rawWrites += 1; rawDirty = false } }
    /// Continuous reference-backed memory updates. No model inference/training,
    /// no approval dialog, and repeated Argos output cannot enter this path.
    @discardableResult func approveAutomatic() throws -> Int {
        var count = 0
        for sample in raw where sample.observedOrigin == .packOCR && sample.observations >= 3 && sample.confidence >= 0.9 && (sample.evidence?.dialogue ?? 0) >= 0.9 {
            guard let reference = sample.ocrReference, let authority = sample.authority else { continue }
            let correction = LearnedOCRCorrection(game:sample.game,source:sample.source,reference:reference,context:sample.context,authority:authority)
            if correction.valid, corrections.count < 200, !corrections.contains(correction) {
                let next = Array((corrections+[correction]).suffix(200))
                try save("ocr-corrections",next); corrections = next; count += 1
            }
        }
        for sample in raw where LearningSafety.trusted(sample) && !proposals.contains(where:{$0.id == sample.id}) {
            if try record(sample,candidate:sample.trustedTarget!) { count += 1 }
        }
        return count
    }
    func record(_ example: ImprovementExample, candidate: String) throws -> Bool {
        guard raw.contains(where:{$0.id == example.id}), !proposals.contains(where:{$0.id == example.id}) else { return false }
        let reason = ImprovementGate.rejection(example,candidate:candidate,existing:approved)
        var next = approved
        if reason == nil { next.append(ApprovedMemoryEntry(id:example.id,game:example.game,source:example.source,context:example.context,target:candidate,authority:example.authority!,model:example.model)); next = Array(next.suffix(500)); try save("approved",next); approved = next }
        proposals.append(ImprovementProposal(id:example.id,example:example,candidate:String(candidate.prefix(2400)),accepted:reason == nil,reason:reason ?? "Exact independent reference + context + structural gates passed"))
        proposals = Array(proposals.suffix(200)); try save("proposals",proposals); return reason == nil
    }
    func prune(now: Date = Date()) throws {
        let counts = (raw.count,proposals.count,approved.count)
        raw.removeAll { TextPrivacy.excluded($0.source) || LearningSafety.confidence(source:$0.ocrReference ?? $0.source,speaker:$0.evidence?.speakerName,speakerConfidence:$0.evidence?.speaker ?? 0,ocr:$0.confidence,ui:false) == nil }
        proposals.removeAll { TextPrivacy.excluded($0.example.source) }
        approved.removeAll { TextPrivacy.excluded($0.source) }
        raw.removeAll { now.timeIntervalSince($0.created) > 7*86400 }; proposals.removeAll { now.timeIntervalSince($0.example.created) > 7*86400 }
        if raw.count != counts.0 { rawDirty = true }
        if proposals.count != counts.1 { try save("proposals",proposals) }
        if approved.count != counts.2 { try save("approved",approved) }
        let exported = root.appendingPathComponent("export.json")
        if let modified = try? exported.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate,
           now.timeIntervalSince(modified) > 900 { try? FileManager.default.removeItem(at:exported) }
        let backup = root.appendingPathComponent("raw-before-060.json")
        if let modified = try? backup.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate,
           now.timeIntervalSince(modified) > 7*86400 { try? FileManager.default.removeItem(at:backup) }
    }
    func deleteCollected() throws { try? FileManager.default.removeItem(at:root.appendingPathComponent("raw-before-060.json")); raw = []; proposals = []; try save("raw",raw); try save("proposals",proposals); try? FileManager.default.removeItem(at:root.appendingPathComponent("export.json")) }
    func rollbackApproved() throws { approved = []; corrections = []; try save("approved",approved); try save("ocr-corrections",corrections); try? FileManager.default.removeItem(at:root.appendingPathComponent("export.json")) }
    func export() throws -> URL {
        try prune(); try flush()
        let file = root.appendingPathComponent("export.json")
        let validated = raw.filter { $0.evidence?.dialogue ?? 0 >= 0.9 && $0.observations >= 3 }
        let references = raw.filter { $0.trustedTarget != nil && $0.authority?.hasPrefix("pack-exact:") == true }
        let data = try JSONSerialization.data(withJSONObject:["schema_version":3,"raw":JSONSerialization.jsonObject(with:JSONEncoder().encode(raw)),"validated_dialogue":JSONSerialization.jsonObject(with:JSONEncoder().encode(validated)),"ocr_corrections":JSONSerialization.jsonObject(with:JSONEncoder().encode(corrections)),"trusted_references":JSONSerialization.jsonObject(with:JSONEncoder().encode(references)),"unverified_candidates":JSONSerialization.jsonObject(with:JSONEncoder().encode(raw.filter{$0.candidateTarget != nil && $0.observedOrigin != .packExact})),"quarantined":JSONSerialization.jsonObject(with:JSONEncoder().encode(proposals.filter{!$0.accepted})),"proposals":JSONSerialization.jsonObject(with:JSONEncoder().encode(proposals)),"approved":JSONSerialization.jsonObject(with:JSONEncoder().encode(approved))],options:[.sortedKeys])
        guard data.count <= 12*1024*1024 else { throw LingoError.invalid("التصدير يتجاوز الحد المسموح") }
        #if os(iOS)
        try data.write(to:file,options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to:file,options:.atomic)
        #endif
        return file
    }
}
