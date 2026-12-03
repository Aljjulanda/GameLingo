import Foundation
import CryptoKit
import ZIPFoundation

struct InstalledGamePack: Codable, Identifiable {
    var id: String, manifest: PackManifest, bytes: Int64, enabled: Bool
}
struct GamePackRegistry: Codable {
    var packs: [InstalledGamePack] = []
    var selectedGame: String?
    var aliases: [VerifiedGameAlias]? = nil
    var aliasMap: [String:String] { (try? VerifiedGameAlias.validatedMap(aliases ?? [])) ?? [:] }
}
struct GamePackState {
    var registry = GamePackRegistry()
    var loaded = false
    var error: String?
}
/// Import validation never owns the runtime lookup queue. All paths are generated.
final class TranslationPackStore {
    let root: URL
    var onChange: ((GamePackState) -> Void)?
    private let queue: DispatchQueue
    private let lookupWorker: BoundedLookupWorker
    // Metadata reads never drain SQLite/name/self-test work on the owner queue.
    private let routingLock = NSLock()
    private var routingKey = "", routingSpatialVersion = ""
    private var routingRevision: UInt64 = 0
    private var routingActivation = 0
    private var routingQuality = PackQualityOptions()
    private var routingGame: String?, routingPack: String?
    private let importer = DispatchQueue(label:"dev.gamelingo.pack.import",qos:.utility)
    private var state = GamePackState()
    private var database: PackDatabase?
    private var activation = 0
    private var quality = PackQualityOptions()
    var lookupInFlight: Bool { lookupWorker.inFlight }
#if DEBUG
    // Owner-queue-only fault injection for native recovery fixtures.
    var beforeLookupForTesting: (() throws -> Void)?
#endif
    func configureQuality(_ value: PackQualityOptions) {
        routingLock.lock()
        routingQuality = value
        // Publish the requested key before enqueueing, preserving call order
        // without making OCR or the UI wait for a database operation.
        queue.async { self.quality = value }
        routingLock.unlock()
    }
    var outputKey: String {
        routingLock.lock(); defer { routingLock.unlock() }; return routingKey+"/"+routingQuality.key+"/r\(routingRevision)"
    }
    /// Durable cache namespace: activation counters are deliberately excluded.
    var spatialVersion: String {
        routingLock.lock(); defer { routingLock.unlock() }; return routingSpatialVersion+"/"+routingQuality.key
    }
    private func refreshRouting() {
        let pack = state.registry.packs.first { $0.manifest.gameId == state.registry.selectedGame && $0.enabled }
        routingLock.lock(); defer { routingLock.unlock() }
        routingKey = "\(activation)/\(state.registry.selectedGame ?? "")/\(state.loaded ? 1 : 0)"
        routingGame = state.registry.selectedGame; routingPack = state.loaded ? pack?.id : nil
        routingActivation = activation
        routingSpatialVersion = "spatial-v1/"+(pack?.manifest.databaseSha256 ?? "local")
    }
    private func invalidateRouting() {
        routingLock.lock(); routingRevision &+= 1; routingLock.unlock()
    }
    private func activationIsCurrent(_ epoch: Int) -> Bool {
        routingLock.lock(); defer { routingLock.unlock() }; return routingActivation == epoch
    }
    func qualityNames(_ completion: @escaping (String?,String?,[GameName]) -> Void) {
        queue.async { [self] in
            let item = state.loaded && quality.labels ? state.registry.packs.first{$0.manifest.gameId == state.registry.selectedGame && $0.enabled} : nil
            var names: [GameName] = []
            for name in item?.manifest.quality?.speakerNames ?? [] {
                let match = try? database?.lookup(name,category:"dialogue",quality:quality)
                let exact = match?.kind == .exact ? match?.text : nil
                let validExact = exact.flatMap { GameName(english:name,type:.person,arabic:$0,source:.pack,count:0).valid ? $0 : nil }
                let value = GameName(english:name,type:.person,arabic:validExact ?? NameTransliteration.arabic(name),source:.pack,count:0,approximate:validExact == nil,packLabel:true)
                if value.valid { names.append(value) }
            }
            let game = state.registry.selectedGame, pack = item?.id, result = names
            DispatchQueue.main.async { completion(game,pack,result) }
        }
    }
    private var metrics = HybridMetrics()
    private var eventIDs = BoundedLRU<String,Bool>(capacity:64)
    func alignedNamePairs(_ completion: @escaping (String?,String?,[(String,String)]) -> Void) {
        queue.async { [self] in
            let item = state.loaded ? state.registry.packs.first{$0.manifest.gameId == state.registry.selectedGame && $0.enabled} : nil
            var pairs: [(String,String)] = []
            if let item, let database {
                for name in item.manifest.speakerNames ?? [] where SpeakerEvidence.isName(name,knownNames:"",confidence:1) {
                    if let match = try? database.lookup(name,category:"dialogue",quality:quality), match.kind == .exact, let arabic = match.text,
                       GameName(english:name,type:.person,arabic:arabic,source:.pack,count:0).valid { pairs.append((name,arabic)) }
                }
            }
            let game = state.registry.selectedGame, pack = item?.id, result = pairs
            DispatchQueue.main.async { completion(game,pack,result) }
        }
    }
    init(root: URL? = nil, ownerQueue: DispatchQueue? = nil) {
        let owner = ownerQueue ?? DispatchQueue(label:"dev.gamelingo.pack.lookup",qos:.userInitiated)
        queue = owner; lookupWorker = BoundedLookupWorker(queue:owner)
        self.root = root ?? FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("GameTranslationLibrary",isDirectory:true)
        refreshRouting()
        queue.async { [self] in
            do {
                try FileManager.default.createDirectory(at:self.root,withIntermediateDirectories:true)
                var folder = self.root; var values = URLResourceValues(); values.isExcludedFromBackup = true; try folder.setResourceValues(values)
                try FileManager.default.setAttributes([.protectionKey:FileProtectionType.completeUntilFirstUserAuthentication],ofItemAtPath:self.root.path)
                let file = self.root.appendingPathComponent("library.json")
                if FileManager.default.fileExists(atPath:file.path) {
                    let data = try Data(contentsOf:file); guard data.count <= 262144 else { throw PackFailure.size }
                    let registry = try JSONDecoder().decode(GamePackRegistry.self,from:data)
                    _ = try VerifiedGameAlias.validatedMap(registry.aliases ?? [])
                    guard registry.packs.count <= 32, Set(registry.packs.map(\.id)).count == registry.packs.count,
                          Set(registry.packs.map { $0.manifest.gameId }).count == registry.packs.count else { throw PackFailure.invalid }
                    for item in registry.packs { guard UUID(uuidString:item.id) != nil else { throw PackFailure.invalid }; try item.manifest.validate() }
                    state.registry = registry
                }
                activate()
            } catch { state.error = "تعذر تحميل المكتبة؛ يستمر استخدام Argos"; notify() }
        }
    }
    private func notify() { refreshRouting(); let value = state; DispatchQueue.main.async { self.onChange?(value) } }
    private func save(_ registry: GamePackRegistry) throws {
        let url = root.appendingPathComponent("library.json")
        let data = try JSONEncoder().encode(registry); guard data.count <= 262144 else { throw PackFailure.size }
        try data.write(to:url,options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])
    }
    static func hash(_ url: URL, check: () throws -> Void = {}) throws -> String {
        let file = try FileHandle(forReadingFrom:url); defer { try? file.close() }
        var hash = SHA256()
        while let data = try file.read(upToCount:1024*1024), !data.isEmpty { try check(); hash.update(data:data) }
        return hash.finalize().map { String(format:"%02x",$0) }.joined()
    }
    private func activate() {
        activation += 1; let epoch = activation
        metrics = HybridMetrics(); eventIDs = BoundedLRU(capacity:64)
        database = nil; state.loaded = false; state.error = nil; notify()
        guard let game = state.registry.selectedGame, let item = state.registry.packs.first(where:{ $0.manifest.gameId == game && $0.enabled }) else { return }
        importer.async { [self] in
            let result = Result { () throws -> PackDatabase in
                let url = root.appendingPathComponent(item.id).appendingPathComponent("translations.sqlite")
                // Repair protection only for this selected pack's runtime
                // assets, including installations predating background access.
                let folder = url.deletingLastPathComponent()
                for asset in [folder,url,folder.appendingPathComponent("manifest.json"),folder.appendingPathComponent("quality.sqlite")] where FileManager.default.fileExists(atPath:asset.path) {
                    try FileManager.default.setAttributes([.protectionKey:FileProtectionType.completeUntilFirstUserAuthentication],ofItemAtPath:asset.path)
                }
                guard try Self.hash(url,check:{ if !self.activationIsCurrent(epoch) { throw CancellationError() } }) == item.manifest.databaseSha256 else { throw PackFailure.damaged }
                return try PackDatabase(url:url)
            }
            queue.async { [self] in
                guard epoch == activation else { return }
                switch result {
                case .success(let value): database = value; state.loaded = true
                case .failure: state.error = "الحزمة المختارة تالفة أو غير متاحة؛ يستمر استخدام Argos"
                }
                notify()
            }
        }
    }
    func changeSelection(game: String?) {
        invalidateRouting() // Reject old work immediately, even during a slow read.
        queue.async { [self] in
            do {
                let game = game.map { state.registry.aliasMap[$0] ?? $0 }
                guard game == nil || game.map(UserDataFile.validGame) == true else { throw PackFailure.invalid }
                if state.registry.selectedGame == game && (state.loaded || game == nil) { return }
                var next = state.registry; next.selectedGame = game; try save(next); state.registry = next; activate()
            } catch { state.error = "تعذر حفظ اختيار اللعبة"; notify() }
        }
    }
    /// Only an explicit same-game selection creates an alias. Never infer one
    /// from similar titles, OCR, UUID shape, or the presence of an old pack.
    func linkAlias(_ alias: String, to canonical: String) {
        queue.async { [self] in
            do {
                guard state.registry.packs.contains(where:{$0.manifest.gameId == canonical}),
                      !state.registry.packs.contains(where:{$0.manifest.gameId == alias}),
                      state.registry.aliasMap[alias] == nil || state.registry.aliasMap[alias] == canonical else { throw PackFailure.invalid }
                var next = state.registry
                let entries = (next.aliases ?? []).filter { $0.alias != alias }+[VerifiedGameAlias(alias:alias,canonical:canonical,evidence:"Explicit same-game pack selection")]
                _ = try VerifiedGameAlias.validatedMap(entries)
                let backup = root.appendingPathComponent("library-before-060.json")
                if !FileManager.default.fileExists(atPath:backup.path) { try UserDataFile.write(JSONEncoder().encode(state.registry),to:backup) }
                next.aliases = entries; next.selectedGame = canonical
                try save(next); state.registry = next; activate()
            } catch { state.error = "Game identity link failed; original scopes retained."; notify() }
        }
    }
    func enable(_ id: String, _ enabled: Bool) {
        invalidateRouting()
        queue.async { [self] in
            do {
                guard let at = state.registry.packs.firstIndex(where:{ $0.id == id }) else { return }
                var next = state.registry; next.packs[at].enabled = enabled; try save(next); state.registry = next
                if next.selectedGame == next.packs[at].manifest.gameId { activate() } else { notify() }
            } catch { state.error = "تعذر حفظ إعداد الحزمة"; notify() }
        }
    }
    func remove(_ id: String) {
        invalidateRouting()
        queue.async { [self] in
            do {
                guard let item = state.registry.packs.first(where:{ $0.id == id }) else { return }
                var next = state.registry; next.packs.removeAll { $0.id == id }
                let wasSelected = next.selectedGame == item.manifest.gameId
                if wasSelected { next.selectedGame = nil }
                try save(next); state.registry = next
                if wasSelected { activate() } else { notify() }
                let folder = root.appendingPathComponent(item.id)
                importer.async { try? FileManager.default.removeItem(at:folder) }
            } catch { state.error = "تعذر حذف الحزمة"; notify() }
        }
    }
    func resetMetrics() { queue.async { self.metrics = HybridMetrics(); self.eventIDs = BoundedLRU(capacity:64) } }
    func sampleMetrics(_ completion: @escaping (HybridMetrics) -> Void) {
        queue.async { let value = self.metrics; DispatchQueue.main.async { completion(value) } }
    }
    func sampleState(_ completion: @escaping (GamePackState) -> Void) { queue.async { let value = self.state; DispatchQueue.main.async { completion(value) } } }
    func recordArgos() { queue.async { self.metrics.argos += 1 } }
    func recordArgosInference() { queue.async { self.metrics.actualArgosInferences += 1 } }
    func recordDialogue(_ id: String) {
        queue.async { [self] in if eventIDs.get(id) == nil { eventIDs.put(true,for:id); metrics.dialogueEvents += 1 } }
    }
    func recordPublished(_ event: PublishedTranslation) {
        queue.async { [self] in
            // A completed request from an earlier selection cannot contaminate
            // this game's denominator or display a false active-pack status.
            let activePack = state.loaded ? state.registry.packs.first{$0.manifest.gameId == state.registry.selectedGame && $0.enabled}?.id : nil
            guard event.game == state.registry.selectedGame, event.pack == activePack else { return }
            metrics.recordPublished(event)
        }
    }
    func recordAttempt(_ origin: TranslationOrigin, fallback: TranslationFallback? = nil, game: String?, pack: String?) {
        queue.async { [self] in
            let active = state.loaded ? state.registry.packs.first{$0.manifest.gameId == state.registry.selectedGame && $0.enabled}?.id : nil
            guard game == state.registry.selectedGame, pack == active else { return }
            metrics.recordAttempt(origin,fallback:fallback)
        }
    }
    func publication(_ id: String, origin: TranslationOrigin, fallback: TranslationFallback? = nil) -> PublishedTranslation {
        routingLock.lock(); defer { routingLock.unlock() }
        return PublishedTranslation(eventID:id,game:routingGame,pack:routingPack,origin:origin,fallback:fallback)
    }
    func lookup(_ source: String, category: String, eventID: String?) -> String? {
        lookupDetailed(source,category:category,eventID:eventID).text
    }
    func lookupDetailed(_ source: String, category: String, eventID: String?, isCancelled: @escaping () -> Bool = { false }) -> PackLookupOutcome {
        let diagnostic = SessionReportRecorder.shared.token
        let selection = publication(eventID ?? "",origin:.argosInference)
        let key = outputKey, start = ProcessInfo.processInfo.systemUptime
        let probe = PipelineProbe.begin(.library); defer { PipelineProbe.end(probe) }
        var observed = "cancelled"
        defer { SessionReportRecorder.shared.event("pack.lookup_finished",token:diagnostic,fields:["id":eventID ?? "none","outcome":observed,"duration_ms":String((ProcessInfo.processInfo.systemUptime-start)*1000)],every:["lookupTimeout","libraryError","cancelled"].contains(observed) ? 1 : 8) }
        do {
            let outcome = try lookupWorker.perform(isCancelled:isCancelled) { [self] check in
                try check()
                guard key == outputKey else { throw CancellationError() }
                return try lookupOnOwner(source,category:category,eventID:eventID,diagnostic:diagnostic,check:check)
            }
            observed = outcome.text == nil ? (outcome.fallback?.rawValue ?? "miss") : "hit"
            return outcome
        } catch {
            let fallback: TranslationFallback = error is LookupWorkFailure ? (error as? LookupWorkFailure == .busy ? .lookupBusy : .lookupTimeout) : .libraryError
            observed = error is CancellationError ? "cancelled" : fallback.rawValue
            return PackLookupOutcome(fallback:fallback,game:selection.game,pack:selection.pack)
        }
    }
    private func lookupOnOwner(_ source: String, category: String, eventID: String?, diagnostic: String?, check: @escaping () throws -> Void) throws -> PackLookupOutcome {
        if category == "dialogue", let eventID, eventIDs.get(eventID) == nil { eventIDs.put(true,for:eventID); metrics.dialogueEvents += 1 }
        var outcome = PackLookupOutcome(game:state.registry.selectedGame,
            pack:state.loaded ? state.registry.packs.first{$0.manifest.gameId == state.registry.selectedGame && $0.enabled}?.id : nil)
        guard let database else { outcome.fallback = .noDatabase; return outcome }
        let start = ProcessInfo.processInfo.systemUptime; metrics.lookups += 1
        defer { let ms = (ProcessInfo.processInfo.systemUptime-start)*1000; metrics.lookupTotal += ms; metrics.samples.record(ms) }
        do {
#if DEBUG
            try beforeLookupForTesting?()
#endif
            let result = try database.lookup(source,category:category,quality:quality,diagnosticToken:diagnostic,diagnosticJob:eventID,check:check)
            if let text = result.text {
                outcome.ocrReference = result.referenceSource
                metrics.matches += 1
                if result.kind == .exact { metrics.exact += 1 }
                else if result.kind == .punctuationless { metrics.punctuationless += 1 }
                else if result.kind == .ocrTolerant { metrics.ocrTolerant += 1 }
                else if result.kind == .fuzzy { metrics.approximate += 1 }
                else { metrics.normalized += 1 }
                outcome.text = text; outcome.origin = result.kind == .exact ? .packExact : result.kind == .punctuationless ? .packPunctuationless : .packNormalized
                if result.kind == .ocrTolerant { outcome.origin = .packOCR }
                if result.kind == .fuzzy { outcome.origin = .packFuzzy }
            } else {
                metrics.misses += 1
                metrics.fallbacks += 1; if result.kind == .ambiguous { metrics.ambiguous += 1 }
                outcome.fallback = TranslationFallback(rawValue:result.kind.rawValue) ?? .unsupported
            }
        } catch {
            // Timeouts/cancellation/transient protected-file errors do not
            // unload a healthy pack or require a foreground reactivation.
            try check()
            if error is LookupWorkFailure || error is CancellationError { throw error }
            metrics.fallbacks += 1; outcome.fallback = .libraryError
        }
        return outcome
    }
    func selfTest(_ completion: @escaping (PackSelfTest) -> Void) {
        queue.async { [self] in
            var report = PackSelfTest()
            report.active = state.loaded
            let selected = state.registry.packs.first{$0.manifest.gameId == state.registry.selectedGame && $0.enabled}?.manifest
            report.usablePairs = selected?.quality?.usable(profile:quality.profile) ?? selected?.usableCount ?? 0
            if let database {
                do {
                    for (index,source) in try database.sampleSources(quality:quality).enumerated() {
                        let perturbed: String
                        switch index % 4 {
                        case 0: perturbed = source.trimmingCharacters(in:CharacterSet(charactersIn:".!?"))
                        case 1: perturbed = source.replacingOccurrences(of:"'",with:"’").replacingOccurrences(of:"\"",with:"“")
                        case 2: perturbed = source.replacingOccurrences(of:" ",with:"  ")
                        default: perturbed = source.replacingOccurrences(of:" ",with:"\n")
                        }
                        let match = try database.lookup(perturbed,category:"dialogue",quality:quality)
                        report.count += 1
                        if match.text != nil { report.matched += 1 } else { report.reasons[match.kind.rawValue,default:0] += 1 }
                    }
                } catch { report.reasons["damaged",default:0] += 1 }
            } else { report.reasons["noDatabase",default:0] += 1 }
            // Deliberately does not change attempts or published metrics.
            let value = report; DispatchQueue.main.async { completion(value) }
        }
    }
    /// Copies a scoped Files URL into managed storage, validates before registry commit.
    func importPack(_ external: URL, check: @escaping () throws -> Void = {}, completion: @escaping (Result<Void,Error>) -> Void) {
        importPackDetailed(external,check:check) { completion($0.map{_ in ()}) }
    }
    func importPackDetailed(_ external: URL, check: @escaping () throws -> Void = {}, completion: @escaping (Result<PackManifest,Error>) -> Void) {
        let scoped = external.startAccessingSecurityScopedResource()
        importer.async { [self] in
            defer { if scoped { external.stopAccessingSecurityScopedResource() } }
            let result = Result { () throws -> PackManifest in
                try check()
                let fm = FileManager.default
                try fm.createDirectory(at:root,withIntermediateDirectories:true)
                let stage = root.appendingPathComponent("stage-"+UUID().uuidString,isDirectory:true)
                try fm.createDirectory(at:stage,withIntermediateDirectories:true)
                defer { try? fm.removeItem(at:stage) }
                let package = stage.appendingPathComponent("input.glpack")
                var coordinationError: NSError?, copyError: Error?
                NSFileCoordinator().coordinate(readingItemAt:external,options:.withoutChanges,error:&coordinationError) { source in
                    do {
                        let input = try FileHandle(forReadingFrom:source); defer { try? input.close() }
                        guard fm.createFile(atPath:package.path,contents:nil) else { throw PackFailure.unavailable }
                        let output = try FileHandle(forWritingTo:package); defer { try? output.close() }
                        var count = 0
                        while let data = try input.read(upToCount:1024*1024), !data.isEmpty {
                            try check()
                            count += data.count; guard count <= 128*1024*1024 else { throw PackFailure.size }; try output.write(contentsOf:data)
                        }
                    } catch { copyError = error }
                }
                if let error = coordinationError { throw error }
                if let error = copyError { throw error }
                var manifest = try Self.unpack(package,into:stage,check:check)
                let dbURL = stage.appendingPathComponent("translations.sqlite")
                // Validate the original hash/schema/content before deriving v2.
                // Existing installed v1 files are never migrated on activation.
                let derived = stage.appendingPathComponent("quality.sqlite")
                do {
                    let input = try PackDatabase(url:dbURL); try input.validateContents(manifest:manifest,check:check)
                    if manifest.schemaVersion == 1 { manifest.quality = try PackV2Builder.build(from:input,to:derived,check:check) }
                }
                if manifest.schemaVersion == 1 {
                    try fm.removeItem(at:dbURL); try fm.moveItem(at:derived,to:dbURL)
                    manifest.schemaVersion = 2; manifest.databaseSha256 = try Self.hash(dbURL,check:check)
                    let encoder = JSONEncoder(); encoder.keyEncodingStrategy = .convertToSnakeCase; encoder.outputFormatting = .sortedKeys
                    let raw = try encoder.encode(manifest)
                    try raw.write(to:stage.appendingPathComponent("manifest.json"),options:.atomic)
                    let hashes = ["manifest.json":SHA256.hash(data:raw).map{String(format:"%02x",$0)}.joined(),"translations.sqlite":manifest.databaseSha256]
                    try JSONEncoder().encode(hashes).write(to:stage.appendingPathComponent("checksums.json"),options:.atomic)
                }
                try manifest.validate()
                try fm.setAttributes([.protectionKey:FileProtectionType.completeUntilFirstUserAuthentication],ofItemAtPath:dbURL.path)
                let validated = try PackDatabase(url:dbURL); try validated.validateContents(manifest:manifest,check:check)
                try fm.removeItem(at:package)
                let size = Int64(try dbURL.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0)
                try queue.sync {
                    try check()
                    let old = state.registry.packs.first(where:{ $0.manifest.gameId == manifest.gameId })
                    if old?.manifest == manifest { return }
                    guard old != nil || state.registry.packs.count < 32 else { throw PackFailure.size }
                    let id = UUID().uuidString, destination = root.appendingPathComponent(id,isDirectory:true)
                    var next = state.registry; next.packs.removeAll { $0.manifest.gameId == manifest.gameId }
                    next.packs.append(InstalledGamePack(id:id,manifest:manifest,bytes:size,enabled:old?.enabled ?? true))
                    try fm.moveItem(at:stage,to:destination)
                    do { try save(next) } catch { try? fm.removeItem(at:destination); throw error }
                    state.registry = next
                    if next.selectedGame == manifest.gameId {
                        activation += 1; database = old?.enabled == false ? nil : validated; state.loaded = database != nil; state.error = nil
                    }
                    notify()
                    if let old { try? fm.removeItem(at:root.appendingPathComponent(old.id)) }
                }
                return manifest
            }
            DispatchQueue.main.async { completion(result) }
        }
    }
    static func unpack(_ package: URL, into stage: URL, check: () throws -> Void = {}) throws -> PackManifest {
        let archive = try Archive(url:package,accessMode:.read)
        let expected: Set<String> = ["manifest.json","translations.sqlite","checksums.json"]
        var seen = Set<String>()
        for entry in archive {
            try check()
            guard expected.contains(entry.path), !seen.contains(entry.path), entry.type == .file else { throw PackFailure.invalid }
            seen.insert(entry.path)
            let limit: UInt64 = entry.path == "translations.sqlite" ? 256*1024*1024 : entry.path == "manifest.json" ? 65536 : 2048
            guard entry.uncompressedSize <= limit, entry.uncompressedSize > 0,
                  max(1,entry.compressedSize) >= (entry.uncompressedSize+99)/100 else { throw PackFailure.size }
            let url = stage.appendingPathComponent(entry.path)
            guard FileManager.default.createFile(atPath:url.path,contents:nil) else { throw PackFailure.unavailable }
            let output = try FileHandle(forWritingTo:url); defer { try? output.close() }
            var count: UInt64 = 0
            let crc = try archive.extract(entry,bufferSize:65536,skipCRC32:false) { data in
                try check()
                count += UInt64(data.count); guard count <= limit, count <= entry.uncompressedSize else { throw PackFailure.size }
                try output.write(contentsOf:data)
            }
            guard count == entry.uncompressedSize, crc == entry.checksum else { throw PackFailure.damaged }
        }
        guard seen == expected else { throw PackFailure.invalid }
        let raw = try Data(contentsOf:stage.appendingPathComponent("manifest.json"))
        let manifest = try PackManifest.decode(raw)
        let hashes = try JSONDecoder().decode([String:String].self,from:Data(contentsOf:stage.appendingPathComponent("checksums.json")))
        guard Set(hashes.keys) == Set(["manifest.json","translations.sqlite"]),
              hashes["manifest.json"] == SHA256.hash(data:raw).map({String(format:"%02x",$0)}).joined(),
              hashes["translations.sqlite"] == manifest.databaseSha256,
              try Self.hash(stage.appendingPathComponent("translations.sqlite"),check:check) == manifest.databaseSha256 else { throw PackFailure.damaged }
        return manifest
    }
}
