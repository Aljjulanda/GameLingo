import Foundation
import CoreVideo

/// Full-screen UI discovery has its own OCR, cadence, storage and generations.
/// It never supplies text to dialogue context/learning and retains at most one frame.
final class SpatialUIPipeline {
    private let queue = DispatchQueue(label:"dev.gamelingo.spatial",qos:.utility,autoreleaseFrequency:.workItem)
    private let lock = NSLock()
    private var accepting = false, offered = false, enabled = true
    private var session = UUID()
    private var lastOffered = 0.0
    private var epoch = UUID()
    private var diagnosticToken: String?
    private var game = "general", version = "1"
    private var dialogue = SourceBox.dialogue
    private var frameAspect = 16.0/9.0
    private let translator: OfflineTranslator
    private let publish: ([String:Any]) -> Void
    private let verifyFrame: (CVPixelBuffer,Double) -> Double?
    private let ocr: VisionDialogueOCR
    private var store: SpatialMemoryStore?
    private var rows: [OCRLine] = []
    private var screen: SpatialScreen?
    private var visual = ""
    private var signature = FrameSignature()
    private var dimensions = ""
    private var lastScan = 0.0
    private var sourceConfirmed = false, missingScans = 0
    private var working = false
    private var failures = BoundedLRU<String,Bool>(capacity:64)
    private var metrics = SpatialMetrics()
    var onMetrics: ((SpatialMetrics) -> Void)?
    var onRegions: (([SourceBox]) -> Void)?
    init(translator: OfflineTranslator, softwareImageContext: Bool = false,
         verifyFrame: @escaping (CVPixelBuffer,Double) -> Double?,
         publish: @escaping ([String:Any]) -> Void) {
        self.translator = translator; self.publish = publish
        self.verifyFrame = verifyFrame
        self.ocr = VisionDialogueOCR(softwareImageContext:softwareImageContext)
    }
    func configure(game: String, version: String, dialogue: SourceBox) {
        queue.async {
            guard self.game != game || self.version != version || self.dialogue != dialogue else { return }
            self.game = game; self.version = version; self.dialogue = dialogue
            self.clear(); self.failures = BoundedLRU(capacity:64)
        }
    }
    func start(diagnosticSession: String? = nil) {
        let diagnostic = diagnosticSession ?? SessionReportRecorder.shared.token
        lock.lock(); accepting = true; session = UUID(); lastOffered = 0; lock.unlock()
        queue.async {
            self.diagnosticToken = diagnostic
            self.epoch = UUID(); self.metrics = SpatialMetrics()
            self.metrics.status = self.active ? "awaiting_input" : "disabled_or_other_menu_owner"
            self.signature = FrameSignature(); self.dimensions = ""
            if self.store == nil {
                let root = FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("SpatialUI",isDirectory:true)
                do {
                    self.store = try SpatialMemoryStore(url:root.appendingPathComponent("screens.sqlite"))
                    try FileManager.default.setAttributes([.protectionKey:FileProtectionType.completeUntilFirstUserAuthentication],ofItemAtPath:root.path)
                    var folder = root; var flags = URLResourceValues(); flags.isExcludedFromBackup = true; try folder.setResourceValues(flags)
                } catch {
                    self.metrics.rejected += 1
                    SessionReportRecorder.shared.event("spatial.storage_unavailable",token:diagnostic,fields:["error_code":String((error as NSError).code)])
                }
            }
            self.report()
        }
    }
    func stop(completion: (() -> Void)? = nil) {
        lock.lock(); accepting = false; session = UUID(); lock.unlock()
        queue.async {
            self.clear(); self.ocr.releaseImageCaches(); self.store?.releaseMemory(); self.store = nil
            completion?()
        }
    }
    func memoryPressure() { queue.async { self.store?.releaseMemory(); self.failures = BoundedLRU(capacity:64) } }
    func setBackground(_ value: Bool) { queue.async { self.ocr.setBackground(value) } }
    func invalidate() { queue.async { self.clear() } }
    func setEnabled(_ value: Bool) {
        lock.lock(); let changed = enabled != value; enabled = value; lock.unlock()
        guard changed else { return }
        SessionReportRecorder.shared.event(value ? "spatial.enabled" : "spatial.disabled",token:SessionReportRecorder.shared.token)
        queue.async { self.metrics.status = value ? "awaiting_input" : "disabled_or_other_menu_owner"; self.clear(); self.report() }
    }
    private var active: Bool { lock.lock(); defer{lock.unlock()}; return accepting && enabled }
    private func accepts(_ id: UUID) -> Bool { lock.lock(); defer { lock.unlock() }; return accepting && enabled && session == id }
    func offer(_ buffer: CVPixelBuffer, now: Double, diagnosticSession: String? = nil) {
        lock.lock()
        guard accepting, enabled, !offered, now-lastOffered >= 0.85 else { lock.unlock(); return }
        let offeredSession = session
        let diagnostic = diagnosticSession ?? SessionReportRecorder.shared.token
        offered = true; lastOffered = now; lock.unlock()
        queue.async { [self] in
            defer { lock.lock(); offered = false; lock.unlock() }
            guard accepts(offeredSession) else { return }
            let probe = PipelineProbe.begin(.spatial); defer { PipelineProbe.end(probe) }
            frameAspect = Double(CVPixelBufferGetWidth(buffer))/Double(max(1,CVPixelBufferGetHeight(buffer)))
            let size = "\(CVPixelBufferGetWidth(buffer))x\(CVPixelBufferGetHeight(buffer))"
            if size != dimensions { clear(); signature = FrameSignature(); dimensions = size }
            let hash = FrameSignature.perceptualHash(buffer)
            // Full-frame change gating, with bounded periodic observation even
            // on gameplay. No screenshot retention or OCR crop is introduced.
            let scan = signature.shouldRecognize(buffer,roi:SourceBox(x:0,y:0,w:1,h:1),now:now,hasText:screen != nil,fullFrame:true,maximumInterval:screen == nil ? 2.5 : 1.5)
            if !scan {
                metrics.unchangedFrames += 1
                if sourceConfirmed { lastScan = now; emit(now:now) }
                translateNext(); report(); return
            }
            if signature.pixelsChanged { publishClear(); sourceConfirmed = false; epoch = UUID(); onRegions?([]) }
            let began = ProcessInfo.processInfo.systemUptime
            let lines: [OCRLine]
            do { lines = try autoreleasepool { try ocr.fullFrameMenuLines(buffer) } }
            catch {
                SessionReportRecorder.shared.event("spatial.ocr_failed",token:diagnostic,fields:["error_code":String((error as NSError).code)])
                missing(); report(); return
            }
            guard accepts(offeredSession) else { return }
            guard let verifiedArrival = verifyFrame(buffer,now) else {
                SessionReportRecorder.shared.event("spatial.stale_frame",token:diagnostic)
                clear(); report(); return
            }
            metrics.scans += 1; visual = hash
            metrics.status = "evaluated"
            let safe = lines.filter{!TextPrivacy.excluded($0.text)}
            let category = SpatialRecognition.category(safe)
            SessionReportRecorder.shared.event("spatial.classified",token:diagnostic,fields:["game":game,"namespace":version,"fingerprint":hash,"dimensions":size,"observed":String(lines.count),"privacy_filtered":String(lines.count-safe.count),"category":category.rawValue,"frame_age_ms":String((ProcessInfo.processInfo.systemUptime-verifiedArrival)*1000),"sample_source":SessionReportRecorder.safeText(safe.first?.text ?? "none"),"sample_confidence":safe.first.map{String($0.confidence)} ?? "unknown"],every:8)
            metrics.category = category.rawValue; metrics.observedRows = safe.count; metrics.selectedRows = 0
            guard category != .gameplay else {
                metrics.status = "no_eligible_input"
                SessionReportRecorder.shared.event("spatial.no_eligible_input",token:diagnostic,every:16)
                clear(); report(); return
            }
            let observed = SpatialRecognition.rows(safe,dialogue:dialogue,category:category)
            metrics.selectedRows = observed.count
            SessionReportRecorder.shared.event("spatial.selected",token:diagnostic,fields:["selected":String(observed.count),"category":category.rawValue,"reason":observed.isEmpty ? "no_eligible_anchors" : "anchors_selected"],every:8)
            guard !observed.isEmpty else { missing(); return }
            metrics.status = "recognized_eligible_input"
            sourceConfirmed = true; missingScans = 0; lastScan = verifiedArrival
            let fingerprint = SpatialRecognition.fingerprint(observed,category:category)
            let changed = screen?.category != category || !SpatialRecognition.sameObservation(rows,observed)
            rows = observed
            if changed {
                epoch = UUID(); publishClear()
                if let known = try? store?.recognize(game:game,version:version,rows:rows,category:category) {
                    SessionReportRecorder.shared.event("spatial.recall_hit",token:diagnostic,fields:["screen":known.id,"namespace":version])
                    screen = known; metrics.recognized += 1
                } else {
                    SessionReportRecorder.shared.event("spatial.recall_miss",token:diagnostic,fields:["screen":fingerprint,"namespace":version])
                    screen = SpatialScreen(game:game,gameVersion:"unknown",id:fingerprint,fingerprint:fingerprint,category:category,visualHash:hash,elements:[],observed:Date().timeIntervalSince1970)
                    metrics.discoveries += 1
                }
            }
            // Each element must still exist at its current location. Even an
            // ambiguous screen match can only recall an exact source translation.
            var elements: [SpatialElement] = []
            for row in rows {
                if let cached = try? store?.translation(game:game,version:version,source:row.text,context:screen?.id ?? fingerprint), SpatialTarget.valid(source:row.text,target:cached.0) {
                    metrics.cacheHits += 1
                    elements.append(element(row,target:cached.0,origin:cached.1,category:category))
                } else if let saved = SpatialRecognition.recalledElement(screen,row:row) {
                    // Recognized prepared screens already carry their targets.
                    // A missing auxiliary translation row must not erase them.
                    metrics.cacheHits += 1
                    elements.append(element(row,target:saved.translated,origin:saved.origin,category:category))
                } else { metrics.misses += 1 }
            }
            screen?.elements = elements; screen?.fingerprint = fingerprint; screen?.observed = Date().timeIntervalSince1970; screen?.uses += 1
            if changed, let screen, let store {
                do { try store.save(screen,version:version); metrics.screenWrites += 1 }
                catch { metrics.rejected += 1 }
            }
            onRegions?(rows.map(\.box)); emit(now:ProcessInfo.processInfo.systemUptime)
            metrics.recall.record((ProcessInfo.processInfo.systemUptime-began)*1000)
            translateNext(); report()
        }
    }
    private func element(_ row: OCRLine, target: String, origin: String, category: ScreenCategory) -> SpatialElement {
        SpatialElement(source:row.text,normalized:SpatialRecognition.key(row.text),translated:target,box:row.box,scale:row.box.h,dynamic:SpatialRecognition.dynamic(row.text,category:category),origin:origin,confidence:min(0.99,row.confidence))
    }
    private func clear() {
        SessionReportRecorder.shared.event("spatial.invalidated",token:diagnosticToken,every:16)
        publishClear()
        screen = nil; rows = []; epoch = UUID(); sourceConfirmed = false; missingScans = 0; onRegions?([])
    }
    private func publishClear() {
        if let screen { publish(TVProtocol.envelope("menu_clear",fields:["menu_id":"spatial-"+screen.id])) }
    }
    private func missing() {
        sourceConfirmed = false; missingScans += 1; epoch = UUID()
        // Do not renew the receiver's lease on a failed read. One OCR dropout
        // keeps the existing visual briefly; a second confirms disappearance.
        if missingScans >= 2 { clear() }
    }
    private func translateNext() {
        guard active, sourceConfirmed, !working, ProcessInfo.processInfo.systemUptime-lastScan < 1.6,
              let screen, let row = rows.first(where:{ row in
            !screen.elements.contains(where:{$0.normalized == SpatialRecognition.key(row.text)}) && failures.get(self.version+row.text) == nil
        }) else { return }
        let id = epoch, game = game, version = version
        let sourceKey = translator.packs?.outputKey ?? ""
        let diagnostic = diagnosticToken
        SessionReportRecorder.shared.event("spatial.translation_submit",token:diagnostic,fields:["screen":screen.id,"source":SessionReportRecorder.safeText(row.text),"confidence":String(row.confidence),"box":"\(row.box.x),\(row.box.y),\(row.box.w),\(row.box.h)"])
        working = true
        SessionReportRecorder.shared.event("spatial.requested",token:diagnostic)
        translator.translateDetailed(row.text,category:"menu",eventID:nil,diagnosticSession:diagnostic) { [weak self] result,_ in
            guard let self else { return }
            self.queue.async {
                self.working = false
                guard self.active, self.epoch == id, self.game == game, self.version == version,
                      sourceKey == (self.translator.packs?.outputKey ?? ""),
                      ProcessInfo.processInfo.systemUptime-self.lastScan < 1.6,
                      self.rows.contains(where:{SpatialRecognition.key($0.text) == SpatialRecognition.key(row.text) && abs($0.box.y-row.box.y)<0.035}) else { SessionReportRecorder.shared.event("spatial.stale_completion",token:diagnostic); self.translateNext(); return }
                if case .success(let decision) = result, SpatialTarget.valid(source:row.text,target:decision.text) {
                    SessionReportRecorder.shared.event("spatial.translation_validated",token:diagnostic,fields:["screen":screen.id,"origin":decision.origin.rawValue,"target":SessionReportRecorder.safeText(decision.text)])
                    do { try self.store?.saveTranslation(game:game,version:version,source:row.text,target:decision.text,origin:decision.origin.rawValue,now:Date().timeIntervalSince1970,context:screen.id) }
                    catch { self.metrics.rejected += 1 }
                    let matches = self.rows.filter { SpatialRecognition.key($0.text) == SpatialRecognition.key(row.text) }
                    self.screen?.elements.removeAll { $0.normalized == SpatialRecognition.key(row.text) }
                    self.screen?.elements.append(contentsOf:matches.map { self.element($0,target:decision.text,origin:decision.origin.rawValue,category:screen.category) })
                    if SpatialRecognition.dynamic(row.text,category:screen.category) { self.metrics.dynamicUpdates += 1 }
                    if let saved = self.screen, let store = self.store {
                        do { try store.save(saved,version:version); self.metrics.screenWrites += 1 }
                        catch { self.metrics.rejected += 1 }
                    }
                    self.emit(now:ProcessInfo.processInfo.systemUptime)
                } else if case .failure(let error) = result, error is CancellationError {
                    // Dialogue shares the bounded worker. Its cancellation is
                    // not evidence that this menu source is untranslatable.
                } else { SessionReportRecorder.shared.event("spatial.translation_rejected",token:diagnostic,fields:["reason":"error_or_target_validation"]); self.failures.put(true,for:version+row.text); self.metrics.rejected += 1 }
                self.translateNext(); self.report()
            }
        }
    }
    private func emit(now: Double) {
        guard active, sourceConfirmed, now-lastScan < 1.6, let screen else { return }
        guard let message = SpatialPresentation.snapshot(screen,rows:rows,aspect:frameAspect) else { return }
        SessionReportRecorder.shared.event("spatial.offered",token:diagnosticToken,fields:["screen":screen.id,"items":String((message["items"] as? [[String:Any]])?.count ?? 0),"source_age_ms":String((now-lastScan)*1000)],every:8)
        publish(message); metrics.published += (message["items"] as? [[String:Any]])?.count ?? 0
    }
    private func report() { let value = metrics; DispatchQueue.main.async { self.onMetrics?(value) } }
}
