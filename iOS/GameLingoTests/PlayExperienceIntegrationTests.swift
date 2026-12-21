import XCTest
import UIKit
import CoreVideo
import CoreImage
import Vision
@testable import GameLingo

final class PlayExperienceIntegrationTests: XCTestCase {
    @MainActor
    func testSourceCoverIsGlobalAcrossRealProfileApplyDisableResetAndUndo() async throws {
        let previous = AppSettings.load(), originalQuality = QualitySettings.load()
        defer { try? previous.save(); originalQuality.save() }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let model = AppModel(profileRoot:root)
        for _ in 0..<100 { if !model.gameProfiles.isEmpty { break }; try await Task.sleep(nanoseconds:50_000_000) }
        XCTAssertFalse(model.gameProfiles.isEmpty)
        let initialGame = model.currentGame
        model.settings.sourceCover.enabled = true
        model.settings.sourceCover.set("font_size",.number(67));model.settings.sourceCover.set("offset_x",.number(3))
        let expected = model.settings.sourceCover
        model.addGame(title:"Cover global fixture")
        for _ in 0..<100 { if model.currentGame != initialGame { break }; try await Task.sleep(nanoseconds:50_000_000) }
        XCTAssertNotEqual(model.currentGame,initialGame)
        for action in ["disable","enable","reset","undo"] {
            model.changeProfile(action); XCTAssertEqual(model.settings.sourceCover,expected,action)
        }
        model.selectGame(initialGame)
        for _ in 0..<100 { if model.currentGame == initialGame { break }; try await Task.sleep(nanoseconds:50_000_000) }
        XCTAssertEqual(model.currentGame,initialGame);XCTAssertEqual(model.settings.sourceCover,expected)
        model.stop(); await model.settlePipelineConfiguration()
    }
    func testCoverageGeometryMatchesVisionFullImageAndInwardRoundedManualCrop() throws {
        let pixels = try frame([("We must not leave John behind.",CGPoint(x:230,y:520),.white)])
        let roi = SourceBox(x:0.0803,y:0.6503,w:0.8703,h:0.2503)
        let request = VNRecognizeTextRequest();request.recognitionLanguages = ["en-US"];request.recognitionLevel = .accurate;request.usesLanguageCorrection = true;request.usesCPUOnly = true
        // Independent full-frame reference, not the very ROI whose coordinate
        // convention is under test. The known glyphs are near (230,520).
        request.regionOfInterest = CGRect(x:0,y:0,width:1,height:1)
        try VNImageRequestHandler(cvPixelBuffer:pixels,orientation:.up,options:[:]).perform([request])
        let observation = try XCTUnwrap(request.results?.first)
        let raw = observation.boundingBox
        let expected = SourceBox(x:raw.minX,y:1-raw.maxY,w:raw.width,h:raw.height)
        XCTAssertEqual(expected.x,230/1280.0,accuracy:0.012)
        XCTAssertEqual(expected.y,520/720.0,accuracy:0.025)
        for manual in [false,true] {
            let ocr = VisionDialogueOCR(softwareImageContext:true);ocr.strictRegion = manual;ocr.setBackground(true)
            _ = try ocr.recognize(pixels,roi:roi);_ = try ocr.recognize(pixels,roi:roi)
            let actual = try XCTUnwrap(ocr.sourceCoverage,"\(manual ? "manual crop" : "full buffer ROI") must have selected coverage")
            for (a,b) in zip([actual.x,actual.y,actual.w,actual.h],[expected.x,expected.y,expected.w,expected.h]) { XCTAssertEqual(a,b,accuracy:0.012,"\(manual ? "manual crop" : "full-buffer ROI") must match the independent full frame") }
            XCTAssertEqual(ocr.sourceParts.count,1)
            let part = try XCTUnwrap(ocr.sourceParts.first)
            for (a,b) in zip([part.box.x,part.box.y,part.box.w,part.box.h],[expected.x,expected.y,expected.w,expected.h]) { XCTAssertEqual(a,b,accuracy:0.012) }
        }
    }
    /// Investigation only; not included in the release acceptance selection.
    func testDiagnoseFirstCorpusFrameAndRawVisionConfidence() throws {
        let source = "Do not open that door."
        let pixels = try frame([(source,CGPoint(x:160,y:520),.white)])
        let region = SourceBox(x:0.08,y:0.65,w:0.87,h:0.25)
        let ocr = VisionDialogueOCR(softwareImageContext:true);ocr.setBackground(true)
        let first = try ocr.menuLines(pixels,roi:region)
        let context = CIContext(options:[.useSoftwareRenderer:true,.cacheIntermediates:false])
        let image = CIImage(cvPixelBuffer:pixels)
        let full = try XCTUnwrap(context.createCGImage(image,from:image.extent))
        let rect = CGRect(x:ceil(region.x*1280),y:ceil((1-region.y-region.h)*720),width:floor((region.x+region.w)*1280)-ceil(region.x*1280),height:floor((1-region.y)*720)-ceil((1-region.y-region.h)*720))
        let cropped = try XCTUnwrap(context.createCGImage(image.cropped(to:rect),from:rect))
        let raw = VNRecognizeTextRequest();raw.recognitionLanguages = ["en-US"];raw.recognitionLevel = .accurate
        raw.usesLanguageCorrection = false;raw.minimumTextHeight = 0.008;raw.usesCPUOnly = true
        try VNImageRequestHandler(cgImage:cropped,orientation:.up,options:[:]).perform([raw])
        let observations = (raw.results ?? []).compactMap { observation -> [String:Any]? in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            let b = observation.boundingBox
            return ["text":candidate.string,"confidence":Double(candidate.confidence),"box":["x":Double(b.minX),"y":Double(b.minY),"w":Double(b.width),"h":Double(b.height)]]
        }
        let repeated = try ocr.menuLines(pixels,roi:region)
        ocr.strictRegion = true;ocr.captureLines = true
        let dialogue = try ocr.recognize(pixels,roi:region)
        let data = try JSONSerialization.data(withJSONObject:["source":source,"first_menu":first.map(\.text),"raw_menu_observations":observations,"repeated_menu":repeated.map(\.text),"dialogue":dialogue.0,"raw_dialogue":ocr.lastLines.map{["text":$0.text,"confidence":$0.confidence]}],options:[.prettyPrinted,.sortedKeys])
        let result = XCTAttachment(data:data,uniformTypeIdentifier:"public.json");result.name = "failed-corpus-first-frame-diagnosis";result.lifetime = .keepAlways;add(result)
        for (name,cg) in [("failed-corpus-full-frame",full),("failed-corpus-cropped-frame",cropped)] {
            let attachment = XCTAttachment(image:UIImage(cgImage:cg));attachment.name = name;attachment.lifetime = .keepAlways;add(attachment)
        }
    }
    @MainActor
    func testAutomaticMenusOffDoesNotRunSpatialDiscoveryOnRealFrames() async throws {
        let translator = OfflineTranslator(folder:FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        var automaticSnapshots = 0, spatialScans = 0
        let processed = expectation(description:"Dialogue OCR still processes a frame with automatic menus off")
        var observed = false
        let pipeline = FramePipeline(translator:translator,softwareImageContext:true) { message in
            if message["type"] as? String == "menu_snapshot" { automaticSnapshots += 1 }
        }
        pipeline.onSpatialMetrics = { spatialScans = $0.scans }
        pipeline.onMetrics = { metrics in if metrics.recognitions > 0 && !observed { observed = true; processed.fulfill() } }
        var options = GameOptions(); options.automaticMenuTranslation = false; options.menusEnabled = true
        let pixels = try frame([("Settings",CGPoint(x:140,y:170),.white),("Audio",CGPoint(x:140,y:290),.white),("Back",CGPoint(x:140,y:410),.white)])
        pipeline.configureMenus(options)
        pipeline.start(roi:.dialogue,mode:.balanced)
        let producer = Task { @MainActor in
            while !Task.isCancelled { pipeline.offer(pixels); try? await Task.sleep(nanoseconds:100_000_000) }
        }
        await fulfillment(of:[processed],timeout:30)
        producer.cancel(); await producer.value
        let drained = expectation(description:"Both image owners stopped")
        pipeline.stop { drained.fulfill() }
        await fulfillment(of:[drained],timeout:15)
        XCTAssertEqual(spatialScans,0)
        XCTAssertEqual(automaticSnapshots,0)
    }
    func testMenuConfigurationDoesNotCancelIndependentDialogueInference() throws {
        let folder = try XCTUnwrap(Bundle(for:Self.self).url(forResource:"en_ar",withExtension:nil))
        let translator = OfflineTranslator(folder:folder)
        let loaded = expectation(description:"Shared inference worker loaded")
        translator.load { result in if case .failure(let error) = result { XCTFail(error.localizedDescription) }; loaded.fulfill() }
        wait(for:[loaded],timeout:20)
        let pipeline = FramePipeline(translator:translator) { _ in }
        let finished = expectation(description:"Dialogue survives unrelated menu configuration")
        translator.translateDetailed("We must not leave John behind.") { result,_ in
            switch result { case .success(let decision): XCTAssertFalse(decision.text.isEmpty); case .failure(let error): XCTFail(error.localizedDescription) }
            finished.fulfill()
        }
        var options = GameOptions();options.menusEnabled = true
        pipeline.configureMenus(options)
        wait(for:[finished],timeout:20)
        let stopped = expectation(description:"Idle pipeline drained")
        pipeline.stop { stopped.fulfill() };wait(for:[stopped],timeout:5)
    }
    func testIdleWorkerActuallyInfersAndCannotApproveItsOwnUnreferencedOutput() throws {
        let folder = try XCTUnwrap(Bundle(for:Self.self).url(forResource:"en_ar",withExtension:nil))
        let translator = OfflineTranslator(folder:folder)
        let loaded = expectation(description:"Native idle worker model loaded")
        translator.load { result in if case .failure(let error) = result { XCTFail(error.localizedDescription) }; loaded.fulfill() }
        wait(for:[loaded],timeout:20)
        let generated = expectation(description:"Actual unassisted proposal")
        translator.propose("Do not open that door.") { result in
            switch result {
            case .failure(let error): XCTFail(error.localizedDescription)
            case .success(let candidate):
                XCTAssertFalse(candidate.isEmpty)
                var example = ImprovementExample(game:"synthetic-idle",source:"Do not open that door.",context:"Arthur|We must stay here.",confidence:0.95,observations:2,trustedTarget:candidate,authority:"model-self")
                XCTAssertNotNil(ImprovementGate.rejection(example,candidate:candidate,existing:[]))
                example.authority = "pack-exact:synthetic-independent"; example.trustedTarget = "افتح الباب فورًا."
                XCTAssertNotNil(ImprovementGate.rejection(example,candidate:candidate,existing:[]))
            }
            generated.fulfill()
        }
        wait(for:[generated],timeout:20)
        translator.cancel()
    }
    @MainActor
    func testPhoneDestinationSurvivesTVLossAndProfileApplicationCannotReenter() async throws {
        let originalQuality = QualitySettings.load()
        defer { originalQuality.save() }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let model = AppModel(profileRoot:root)
        for _ in 0..<100 {
            if !model.gameProfiles.isEmpty { break }
            try await Task.sleep(nanoseconds:50_000_000)
        }
        XCTAssertFalse(model.gameProfiles.isEmpty)
        let game = model.currentGame
        model.quality[.measurement] = true
        XCTAssertEqual(model.currentGame,game)
        XCTAssertEqual(model.gameProfiles.count,1,"Applying quality must not recursively create a profile")
        model.gameOptions.destination = .phone
        // Output is injected directly in this test, so first drain the profile
        // setup that a real frame would wait behind on the OCR queue.
        await model.settlePipelineConfiguration()
        model.running = true
        model.route(TVProtocol.envelope("subtitle_show",fields:["id":"one-result","translated":"لا تغادر بدونها."]))
        XCTAssertEqual(model.localSubtitles.entries.count,1)
        model.hub.onDisconnected?()
        try await Task.sleep(nanoseconds:100_000_000)
        XCTAssertEqual(model.localSubtitles.entries.first?.text,"لا تغادر بدونها.")
        model.route(TVProtocol.envelope("subtitle_update",fields:["id":"one-result","translated":"لا تغادر بدونها! "]))
        XCTAssertEqual(model.localSubtitles.entries.count,1)
        model.streamConnected = true
        let automaticLine = OCRLine(text:"Audio",box:SourceBox(x:0.1,y:0.2,w:0.2,h:0.04),confidence:0.98)
        let automaticElement = SpatialElement(source:"Audio",normalized:"audio",translated:"الصوت",box:automaticLine.box,scale:0.04,dynamic:false,origin:"command",confidence:0.98)
        let automaticScreen = SpatialScreen(game:"synthetic",gameVersion:"1",id:"automatic",fingerprint:"audio",category:.menu,visualHash:"",elements:[automaticElement],observed:1)
        model.route(try XCTUnwrap(SpatialPresentation.snapshot(automaticScreen,rows:[automaticLine],aspect:16.0/9)))
        XCTAssertEqual(model.localMenuItems.map(\.translated),["الصوت"],"Automatic snapshots must reach the actual phone routing decoder")
        model.route(TVProtocol.envelope("menu_clear",fields:["menu_id":"spatial-obsolete"]))
        XCTAssertEqual(model.localMenuItems.count,1,"A scoped old clear must not delete a newer menu")
        model.route(TVProtocol.envelope("menu_clear"))
        model.closeCurrentMenu()
        let lateItems = [MenuOverlayItem(id:"late-menu-item",source:"Audio",translated:"الصوت",box:SourceBox(x:0.1,y:0.2,w:0.2,h:0.04),color:nil)]
        let itemJSON = try JSONSerialization.jsonObject(with:JSONEncoder().encode(lateItems))
        let styleJSON = try JSONSerialization.jsonObject(with:JSONEncoder().encode(MenuAppearance()))
        model.route(TVProtocol.envelope("menu_snapshot",fields:["menu_id":"current-"+UUID().uuidString,"items":itemJSON,"appearance":styleJSON,"lease_ms":1800]))
        XCTAssertTrue(model.localMenuItems.isEmpty,"A queued manual-menu snapshot must not return after Close while dialogue is still running")
        model.streamConnected = false
        model.preview(true); model.stop()
        XCTAssertTrue(model.localSubtitles.preview)
        XCTAssertTrue(model.localSubtitles.entries.isEmpty)
        model.preview(false)
        model.route(TVProtocol.envelope("subtitle_show",fields:["id":"late-result","translated":"متأخر"]))
        XCTAssertTrue(model.localSubtitles.entries.isEmpty)
    }
    @MainActor
    func testMenuSuggestionRequiresCurrentOptInSessionWithoutRenderingOrInference() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("menu-suggestion-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:root) }
        let model = AppModel(profileRoot:root)
        defer { model.stop() }
        for _ in 0..<100 {
            if !model.gameProfiles.isEmpty { break }
            try await Task.sleep(nanoseconds:50_000_000)
        }
        XCTAssertFalse(model.gameProfiles.isEmpty)
        XCTAssertFalse(model.gameOptions.suggestMenus == true)
        model.gameOptions.destination = .phone
        model.gameOptions.suggestMenus = true
        let token = model.menuSuggestionToken
        model.running = true; model.streamConnected = true
        model.receiveMenuSuggestion(true,token:token,expiresAt:ProcessInfo.processInfo.systemUptime+1)
        XCTAssertTrue(model.menuSuggestionVisible)
        model.receiveMenuSuggestion(true,token:token,expiresAt:ProcessInfo.processInfo.systemUptime-1)
        XCTAssertFalse(model.menuSuggestionVisible,"A delayed UI callback must not revive expired evidence")
        model.receiveMenuSuggestion(true,token:token,expiresAt:ProcessInfo.processInfo.systemUptime+1)
        XCTAssertTrue(model.localMenuItems.isEmpty); XCTAssertTrue(model.localSubtitles.entries.isEmpty)
        XCTAssertFalse(model.currentMenuReadout.active); XCTAssertFalse(model.modelBusy)
        model.readingActive = true; model.receiveMenuSuggestion(true,token:token,expiresAt:ProcessInfo.processInfo.systemUptime+1)
        XCTAssertFalse(model.menuSuggestionVisible)
        model.readingActive = false; model.gameOptions.suggestMenus = false
        model.receiveMenuSuggestion(true,token:token,expiresAt:ProcessInfo.processInfo.systemUptime+1); XCTAssertFalse(model.menuSuggestionVisible)
        model.gameOptions.suggestMenus = true
        let next = model.menuSuggestionToken
        XCTAssertNotEqual(next,token)
        model.receiveMenuSuggestion(true,token:token,expiresAt:ProcessInfo.processInfo.systemUptime+1); XCTAssertFalse(model.menuSuggestionVisible)
        model.remote.onAvailability?(false); model.receiveMenuSuggestion(true,token:next,expiresAt:ProcessInfo.processInfo.systemUptime+1)
        XCTAssertFalse(model.menuSuggestionVisible)
        model.streamConnected = true; model.receiveMenuSuggestion(true,token:next,expiresAt:ProcessInfo.processInfo.systemUptime+1)
        XCTAssertFalse(model.menuSuggestionVisible,"Reconnect must not revive an old-source suggestion")
        let reconnected = model.menuSuggestionToken
        model.receiveMenuSuggestion(true,token:reconnected,expiresAt:ProcessInfo.processInfo.systemUptime+1)
        XCTAssertTrue(model.menuSuggestionVisible)
        model.stop(); model.receiveMenuSuggestion(true,token:reconnected,expiresAt:ProcessInfo.processInfo.systemUptime+1)
        XCTAssertFalse(model.menuSuggestionVisible)
        XCTAssertEqual(model.gameOptions.destination,.phone); XCTAssertTrue(model.gameOptions.suggestMenus == true)
    }
    func testMenuSuggestionUsesExistingVisionObservationsWithoutRecording() throws {
        let pixels = try frame([("Settings",CGPoint(x:140,y:170),.white),("Audio",CGPoint(x:140,y:290),.white),("Back",CGPoint(x:140,y:410),.white)])
        let ocr = VisionDialogueOCR(softwareImageContext:true); ocr.setBackground(true); ocr.strictRegion = true
        XCTAssertFalse(ocr.collectMenuEvidence); XCTAssertTrue(ocr.menuEvidenceLines.isEmpty)
        ocr.collectMenuEvidence = true
        var suggestion = MenuSuggestionSession()
        let roi = SourceBox(x:0.05,y:0.1,w:0.9,h:0.8)
        for time in [10.0,10.5] {
            _ = try ocr.recognize(pixels,roi:roi)
            XCTAssertEqual(Set(ocr.menuEvidenceLines.map(\.text)),Set(["Settings","Audio","Back"]))
            XCTAssertTrue(ocr.lastLines.isEmpty); XCTAssertTrue(ocr.lastSegments.isEmpty)
            XCTAssertFalse(ocr.captureLines); XCTAssertTrue(ocr.usesLanguageCorrection)
            // Synthetic timestamps exercise classification, not runtime latency.
            suggestion.observe(ocr.menuEvidenceLines,frameAt:time,now:time+0.01)
        }
        XCTAssertTrue(suggestion.visible)
        ocr.collectMenuEvidence = false; XCTAssertTrue(ocr.menuEvidenceLines.isEmpty)
    }
    func testExactMenuFrameProofRejectsChangedPixelsAndFormats() throws {
        func pixels(_ format: OSType, width: Int, height: Int) throws -> CVPixelBuffer {
            var result: CVPixelBuffer?
            XCTAssertEqual(CVPixelBufferCreate(kCFAllocatorDefault,width,height,format,
                [kCVPixelBufferBytesPerRowAlignmentKey:64] as CFDictionary,&result),kCVReturnSuccess)
            let buffer = try XCTUnwrap(result)
            CVPixelBufferLockBaseAddress(buffer,[]); defer { CVPixelBufferUnlockBaseAddress(buffer,[]) }
            if CVPixelBufferIsPlanar(buffer) {
                for plane in 0..<CVPixelBufferGetPlaneCount(buffer) {
                    let bytes = try XCTUnwrap(CVPixelBufferGetBaseAddressOfPlane(buffer,plane)).assumingMemoryBound(to:UInt8.self)
                    let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer,plane)
                    for row in 0..<CVPixelBufferGetHeightOfPlane(buffer,plane) {
                        for column in 0..<stride { bytes[row*stride+column] = UInt8(plane == 0 ? 77 : 128) }
                    }
                }
            } else {
                let bytes = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to:UInt8.self)
                for index in 0..<(CVPixelBufferGetBytesPerRow(buffer)*height) { bytes[index] = 77 }
            }
            return buffer
        }
        let bgra = try pixels(kCVPixelFormatType_32BGRA,width:5,height:3)
        let same = try pixels(kCVPixelFormatType_32BGRA,width:5,height:3)
        XCTAssertTrue(ExactMenuFrameProof.matches(bgra,same))
        CVPixelBufferLockBaseAddress(same,[])
        let bytes = try XCTUnwrap(CVPixelBufferGetBaseAddress(same)).assumingMemoryBound(to:UInt8.self)
        XCTAssertGreaterThan(CVPixelBufferGetBytesPerRow(same),20)
        bytes[20] = 9 // Padding is not a visible pixel.
        CVPixelBufferUnlockBaseAddress(same,[])
        XCTAssertTrue(ExactMenuFrameProof.matches(bgra,same))
        CVPixelBufferLockBaseAddress(same,[])
        let activePixel = try XCTUnwrap(CVPixelBufferGetBaseAddress(same)).assumingMemoryBound(to:UInt8.self)
        activePixel[0] = 9
        CVPixelBufferUnlockBaseAddress(same,[])
        XCTAssertFalse(ExactMenuFrameProof.matches(bgra,same),"Even one changed visible byte must invalidate the proof")
        let yuv = try pixels(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,width:16,height:8)
        let chromaChanged = try pixels(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,width:16,height:8)
        XCTAssertTrue(ExactMenuFrameProof.matches(yuv,chromaChanged))
        CVPixelBufferLockBaseAddress(chromaChanged,[])
        let uv = try XCTUnwrap(CVPixelBufferGetBaseAddressOfPlane(chromaChanged,1)).assumingMemoryBound(to:UInt8.self)
        uv[0] = 127
        CVPixelBufferUnlockBaseAddress(chromaChanged,[])
        XCTAssertFalse(ExactMenuFrameProof.matches(yuv,chromaChanged),"Color-only changes cannot be accepted from luma alone")
        let sameShapeBGRA = try pixels(kCVPixelFormatType_32BGRA,width:16,height:8)
        XCTAssertFalse(ExactMenuFrameProof.matches(sameShapeBGRA,yuv))
        XCTAssertFalse(ExactMenuFrameProof.matches(bgra,sameShapeBGRA))
    }
    @MainActor
    func testUnregisteredMenuUsesFreshVisionFramesAndReturnsToDialogue() async throws {
        let folder = try XCTUnwrap(Bundle(for:Self.self).url(forResource:"en_ar",withExtension:nil))
        let translator = OfflineTranslator(folder:folder)
        let loaded = expectation(description:"Actual local model reused")
        translator.load { result in if case .failure(let error) = result { XCTFail(error.localizedDescription) }; loaded.fulfill() }
        await fulfillment(of:[loaded],timeout:20)
        let menuRead = expectation(description:"Unregistered synthetic menu translated")
        let submenuRead = expectation(description:"Changed synthetic submenu replaces old items")
        let dialogueRead = expectation(description:"Fresh dialogue returns after explicit menu close")
        var first = false, second = false, dialogue = false, menuClosed = false
        var trace: [[String:Any]] = []
        let diagnosticStarted = ProcessInfo.processInfo.systemUptime
        func observation(_ line: OCRLine) -> [String:Any] {
            ["text":line.text,"confidence":line.confidence,"box":["x":line.box.x,"y":line.box.y,"w":line.box.w,"h":line.box.h]]
        }
        let pipeline = FramePipeline(translator:translator,softwareImageContext:true) { message in
            DispatchQueue.main.async {
                if message["type"] as? String == "subtitle_show" {
                    let source = message["source"] as? String ?? ""
                    let text = message["translated"] as? String ?? ""
                    let arabic = text.unicodeScalars.contains(where:{(0x0600...0x06ff).contains($0.value)})
                    trace.append(["stage":"dialogue-publication","seconds":ProcessInfo.processInfo.systemUptime-diagnosticStarted,
                        "source":source,"has_arabic":arabic,"menu_closed":menuClosed])
                    if trace.count > 60 { trace.remove(at:8) }
                    XCTAssertTrue(menuClosed,"Menu mode must not publish dialogue")
                    XCTAssertTrue(["Follow me to the gate.","Follow me to the gate"].contains(source),"Menu text must never reappear as dialogue")
                }
                if message["type"] as? String == "subtitle_show", let source = message["source"] as? String,
                   ["Follow me to the gate.","Follow me to the gate"].contains(source),
                   let text = message["translated"] as? String, text.unicodeScalars.contains(where:{(0x0600...0x06ff).contains($0.value)}), !dialogue {
                    dialogue = true; dialogueRead.fulfill()
                }
            }
        }
        defer { pipeline.stop() }
        pipeline.onCurrentMenu = { _,state in
            trace.append(["stage":"state","seconds":ProcessInfo.processInfo.systemUptime-diagnosticStarted,
                "active":state.active,"status":state.status,"sources":state.sources.map(observation),
                "translated_sources":state.items.map(\.source),"pending":state.pending,"rejected":state.rejectedSources.sorted()])
            if trace.count > 60 { trace.remove(at:8) }
            let sources = Set(state.items.map(\.source))
            if sources == Set(["Settings","Audio","Back"]), !first { first = true; menuRead.fulfill() }
            if sources == Set(["Graphics","Language","Exit"]), !second { second = true; submenuRead.fulfill() }
            if second { XCTAssertFalse(sources.contains("Audio")) }
        }
#if DEBUG
        pipeline.onCurrentMenuObservation = { lines,region,milliseconds,arrivalAge in
            trace.append(["stage":"ocr","seconds":ProcessInfo.processInfo.systemUptime-diagnosticStarted,
                "milliseconds":milliseconds,"arrival_age":arrivalAge,
                "region":["x":region.x,"y":region.y,"w":region.w,"h":region.h],"observations":lines.map(observation)])
            if trace.count > 60 { trace.remove(at:8) }
        }
#endif
#if DEBUG
        pipeline.onCurrentMenuFrameProof = { inputAge,exact,currentAge in
            trace.append(["stage":"pixel-proof","seconds":ProcessInfo.processInfo.systemUptime-diagnosticStarted,
                "input_age":inputAge,"exact":exact,"verified_age":currentAge])
            if trace.count > 60 { trace.remove(at:8) }
        }
#endif
        pipeline.onMetrics = { metrics in
            trace.append(["stage":"metrics","seconds":ProcessInfo.processInfo.systemUptime-diagnosticStarted,
                "ocr_ms":metrics.ocrMilliseconds,"translation_ms":metrics.translationMilliseconds,
                "frames":metrics.frames,"recognitions":metrics.recognitions,"queue":metrics.queueDepth])
            if trace.count > 60 { trace.remove(at:8) }
        }
        // A live menu remains on screen while OCR initializes. The previous
        // 3.5-second feed accidentally disconnected during the measured 13.56s
        // cold software Vision read. Runtime freshness stays at 1.5 seconds.
        func feed(_ pixels: CVPixelBuffer, until expected: XCTestExpectation, timeout: TimeInterval) async {
            let producer = Task { @MainActor in
                while !Task.isCancelled {
                    pipeline.offer(pixels)
                    try? await Task.sleep(nanoseconds:100_000_000)
                }
            }
            await fulfillment(of:[expected],timeout:timeout)
            producer.cancel(); await producer.value
        }
        let initial = try frame([("Settings",CGPoint(x:140,y:170),.white),("Audio",CGPoint(x:140,y:290),.white),("Back",CGPoint(x:140,y:410),.white)])
        let changed = try frame([("Graphics",CGPoint(x:140,y:170),.white),("Language",CGPoint(x:140,y:290),.white),("Exit",CGPoint(x:140,y:410),.white)])
        let pixels = try frame([("Follow me to the gate.",CGPoint(x:260,y:530),.white)])
        var manualOnly = GameOptions(); manualOnly.automaticMenuTranslation = false
        pipeline.configureMenus(manualOnly)
        pipeline.start(roi:.dialogue,mode:.balanced); pipeline.setBackground(true)
        pipeline.requestCurrentMenu(ticket:UUID())
        await feed(initial,until:menuRead,timeout:30)
        await feed(changed,until:submenuRead,timeout:10)
        menuClosed = true
        pipeline.closeCurrentMenu()
        // Full acceptance run 45414008583 measured 8.62s + 4.29s for
        // the two real software dialogue reads, before inference/callback.
        // Give this CPU-only fixture the same 30s acquisition budget as the
        // first menu. Production pacing, freshness and assertions stay intact.
        await feed(pixels,until:dialogueRead,timeout:30)
        let payload = try JSONSerialization.data(withJSONObject:["source":"Authored synthetic menu lifecycle; not gameplay","trace":trace],options:[.prettyPrinted,.sortedKeys])
        let diagnostic = XCTAttachment(data:payload,uniformTypeIdentifier:"public.json")
        diagnostic.name = "synthetic-current-menu-lifecycle"; diagnostic.lifetime = .keepAlways; add(diagnostic)
        let stopped = expectation(description:"Menu and dialogue pipeline drained")
        // Stop invalidates publication immediately, but completion deliberately
        // waits for both owners' in-flight Vision requests. Software simulator
        // OCR has measured 8-14s cold reads above; five seconds is not a valid
        // cleanup budget. Keep the drain assertion and the same bounded 30s
        // budget as acquisition, without changing production Stop behavior.
        let drainStarted = ProcessInfo.processInfo.systemUptime
        pipeline.stop {
            print("SYNTHETIC_MENU_DIALOGUE_DRAIN_SECONDS \(ProcessInfo.processInfo.systemUptime-drainStarted)")
            stopped.fulfill()
        }
        await fulfillment(of:[stopped],timeout:30)
    }
    @MainActor
    func testAutomaticMenuSubmenuObjectiveAndDialogueUseActualFrameOutput() async throws {
        let folder = try XCTUnwrap(Bundle(for:Self.self).url(forResource:"en_ar",withExtension:nil))
        let translator = OfflineTranslator(folder:folder)
        let loaded = expectation(description:"Synthetic frame test model")
        translator.load { result in if case .failure(let error) = result { XCTFail(error.localizedDescription) }; loaded.fulfill() }
        await fulfillment(of:[loaded],timeout:30)
        var sources = Set<String>(), dialogue = false, clears = 0
        var cacheHits = 0
        var trace: [[String:Any]] = []
        let pipeline = FramePipeline(translator:translator,softwareImageContext:true) { message in
            DispatchQueue.main.async {
                if message["type"] as? String == "menu_clear" { sources = []; clears += 1 }
                if message["type"] as? String == "menu_snapshot" {
                    do {
                        let data = try TVProtocol.encode(message)
                        let decoded = try TVProtocol.decode(data)
                        let items = try JSONDecoder().decode([MenuOverlayItem].self,from:JSONSerialization.data(withJSONObject:decoded["items"]!))
                        let style = try JSONDecoder().decode(MenuAppearance.self,from:JSONSerialization.data(withJSONObject:decoded["appearance"]!))
                        XCTAssertTrue(style.valid)
                        sources = Set(items.map(\.source))
                        trace.append(["sources":items.map(\.source),"targets":items.map(\.translated),"category":message["category"] ?? "menu"])
                        if trace.count > 40 { trace.removeFirst() }
                    } catch { XCTFail("Actual automatic output must decode for the phone: \(error)") }
                }
                if message["type"] as? String == "subtitle_show" {
                    let source = message["source"] as? String ?? ""
                    XCTAssertFalse(source.lowercased().contains("escape the police"),"Objectives must not enter dialogue")
                    if source.contains("We should leave now") { dialogue = true }
                }
            }
        }
        defer { pipeline.stop() }
        var options = GameOptions(); options.menusEnabled = true // Old empty setup must not suppress automatic mode.
        pipeline.configureMenus(options)
        pipeline.configureSpatial(game:"synthetic-field-repair",version:UUID().uuidString)
        pipeline.onMetrics = { metrics in
            trace.append(["stage":"dialogue-metrics","ocr_ms":metrics.ocrMilliseconds,
                          "frames":metrics.frames,"recognitions":metrics.recognitions,"queue":metrics.queueDepth,
                          "source_state":metrics.lastSourceState,"source_confidence":metrics.lastSourceConfidence])
            if trace.count > 40 { trace.removeFirst() }
        }
        pipeline.onSpatialMetrics = { metrics in
            cacheHits = metrics.cacheHits
            trace.append(["stage":"spatial-metrics","scans":metrics.scans,"observed":metrics.observedRows,
                          "selected":metrics.selectedRows,"rejected":metrics.rejected,"published":metrics.published])
            if trace.count > 40 { trace.removeFirst() }
        }
        pipeline.start(roi:.dialogue,mode:.balanced)
        func feed(_ stage: String, _ pixels: CVPixelBuffer, until done: () -> Bool) async throws {
            let began = ProcessInfo.processInfo.systemUptime
            repeat {
                pipeline.offer(pixels)
                try await Task.sleep(nanoseconds:150_000_000)
            } while !done() && ProcessInfo.processInfo.systemUptime-began < 25
            XCTAssertTrue(done(),"Source-to-output fixture timed out at \(stage): \(trace)")
        }
        try await feed("initial settings",frame([("Settings",CGPoint(x:140,y:140),.white),("Audio",CGPoint(x:140,y:240),.white),("Back",CGPoint(x:140,y:340),.white)])) {
            sources.isSuperset(of:["Audio","Back"])
        }
        options.allowedMenus = [AllowedMenu(title:"Unseen saved screen",region:SourceBox(x:0,y:0,w:1,h:1),anchors:[
            MenuAnchor(text:"Moonlight Lodge",box:SourceBox(x:0.1,y:0.2,w:0.3,h:0.04)),
            MenuAnchor(text:"Save game",box:SourceBox(x:0.1,y:0.3,w:0.3,h:0.04)),
            MenuAnchor(text:"Return to camp",box:SourceBox(x:0.1,y:0.4,w:0.3,h:0.04))])]
        XCTAssertTrue(options.usesConfiguredMenus)
        pipeline.configureMenus(options) // An absent saved screen must not suppress automatic discovery.
        try await feed("submenu off",frame([("Subtitles",CGPoint(x:140,y:140),.white),("Off",CGPoint(x:140,y:240),.white),("Back",CGPoint(x:140,y:340),.white)])) {
            sources.isSuperset(of:["Subtitles","Off"]) && !sources.contains("Audio")
        }
        try await feed("submenu on",frame([("Subtitles",CGPoint(x:140,y:140),.white),("On",CGPoint(x:140,y:240),.white),("Back",CGPoint(x:140,y:340),.white)])) {
            sources.isSuperset(of:["Subtitles","On"]) && !sources.contains("Off")
        }
        try await feed("objective",frame([("Escape the police",CGPoint(x:100,y:100),.white),("POLICE",CGPoint(x:700,y:380),.white)])) {
            sources == ["Escape the police"]
        }
        try await feed("phone",frame([("Messages",CGPoint(x:140,y:140),.white),("We should meet at dawn.",CGPoint(x:140,y:240),.white)])) {
            sources.contains("We should meet at dawn.") && !sources.contains("Escape the police")
        }
        try await feed("tutorial",frame([("Press X to continue",CGPoint(x:140,y:140),.white)])) {
            sources == ["Press X to continue"]
        }
        let hitsBeforeReturn = cacheHits
        try await feed("cached settings",frame([("Settings",CGPoint(x:140,y:140),.white),("Audio",CGPoint(x:140,y:240),.white),("Back",CGPoint(x:140,y:340),.white)])) {
            sources.isSuperset(of:["Audio","Back"]) && cacheHits > hitsBeforeReturn
        }
        let before = clears
        try await feed("return to dialogue",frame([("We should leave now.",CGPoint(x:370,y:540),.white)])) { dialogue && sources.isEmpty && clears > before }
        let stopped = expectation(description:"Automatic OCR owners drained")
        pipeline.stop { stopped.fulfill() }
        await fulfillment(of:[stopped],timeout:30)
        let attachment = XCTAttachment(data:try JSONSerialization.data(withJSONObject:trace,options:[.prettyPrinted,.sortedKeys]),uniformTypeIdentifier:"public.json")
        attachment.name = "synthetic-automatic-menu-objective-source-to-output"; attachment.lifetime = .keepAlways; add(attachment)
    }
    @MainActor
    func testSourceCoverPreviewLeavesSpaceBetweenIndependentUnits() throws {
        let view = SourceCoverPreviewCanvas(frame:CGRect(x:0,y:0,width:1920,height:1080))
        view.sample = 1;view.showSpeaker = true
        let format = UIGraphicsImageRendererFormat();format.scale = 1
        let image = UIGraphicsImageRenderer(size:view.bounds.size,format:format).image { _ in view.draw(view.bounds) }
        let pixels = try XCTUnwrap(image.cgImage)
        var bytes = [UInt8](repeating:0,count:1920*1080*4)
        try bytes.withUnsafeMutableBytes { data in
            let context = try XCTUnwrap(CGContext(data:data.baseAddress,width:1920,height:1080,bitsPerComponent:8,bytesPerRow:1920*4,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
            // CGImage is already rasterized. Read its rows directly; applying
            // UIKit's drawing flip here samples the vertically reflected pixel.
            context.draw(pixels,in:view.bounds)
        }
        for y in [760,832] {
            let at = (y*1920+900)*4
            for channel in 0..<3 { XCTAssertLessThanOrEqual(abs(Int(bytes[at+channel])-85),2,"Synthetic source gap must show the canvas") }
        }
        let mask = (720*1920+475)*4
        for (channel,value) in [16,20,24].enumerated() { XCTAssertLessThanOrEqual(abs(Int(bytes[mask+channel])-value),2) }
        let attachment = XCTAttachment(image:image);attachment.name = "source-cover-independent-preview-units";attachment.lifetime = .keepAlways;add(attachment)
    }
    @MainActor
    func testFreshDialogueAcrossBackgroundComputeTransitionForModelAndPack() async throws {
        // This exercises new OCR -> real model/pack -> publication without a View.
        // A simulator cannot prove physical screen-lock runtime or HDMI delivery.
        let inputs = ["Please wait here.","Follow me to the gate.","Do not open that door."]
        for usePack in [false,true] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
            defer { try? FileManager.default.removeItem(at:root) }
            var store: TranslationPackStore?
            if usePack {
                let packStore = TranslationPackStore(root:root.appendingPathComponent("packs"));store = packStore
                let file = root.appendingPathComponent("fixture.json")
                let rows = zip(inputs,["انتظر هنا.","اتبعني إلى البوابة.","لا تفتح ذلك الباب."]).map { ["en":$0.0,"ar":$0.1] }
                try JSONSerialization.data(withJSONObject:rows).write(to:file)
                let imported: (Result<Void,Error>,LocalizationInspection) = await withCheckedContinuation { c in
                    let importer = GameTranslationImporter()
                    _ = importer.start(file,store:packStore,update:{_ in}) { c.resume(returning:($0,$1)) }
                }
                try imported.0.get();packStore.changeSelection(game:try XCTUnwrap(imported.1.gameId))
                var ready = false
                for _ in 0..<200 {
                    let state: GamePackState = await withCheckedContinuation { c in packStore.sampleState { c.resume(returning:$0) } }
                    if state.loaded { ready = true;break };try await Task.sleep(nanoseconds:20_000_000)
                }
                XCTAssertTrue(ready)
            }
            let model: URL
            if usePack { model = root.appendingPathComponent("no-model") }
            else { model = try XCTUnwrap(Bundle(for:Self.self).url(forResource:"en_ar",withExtension:nil)) }
            let translator = OfflineTranslator(folder:model,packs:store)
            if !usePack {
                let loaded = expectation(description:"Native model ready")
                translator.load { result in if case .failure(let error) = result { XCTFail(error.localizedDescription) };loaded.fulfill() }
                await fulfillment(of:[loaded],timeout:30)
            }
            var expected = "", outputs: [String] = [], identifiers = Set<String>()
            var current: XCTestExpectation?
            let pipeline = FramePipeline(translator:translator,softwareImageContext:true) { message in
                guard message["type"] as? String == "subtitle_show", let source = message["source"] as? String else { return }
                DispatchQueue.main.async {
                    XCTAssertEqual(DialogueText.exactWords(source),DialogueText.exactWords(expected))
                    XCTAssertFalse((message["translated"] as? String ?? "").isEmpty)
                    XCTAssertTrue(identifiers.insert(message["id"] as? String ?? "").inserted)
                    outputs.append(source);current?.fulfill();current = nil
                }
            }
            var options = GameOptions();options.automaticMenuTranslation = false
            pipeline.configureMenus(options);pipeline.configureSourceCover(usePack)
            pipeline.start(roi:.dialogue,mode:.balanced)
            for (index,source) in inputs.enumerated() {
                expected = source;let shown = expectation(description:"New source \(index), pack=\(usePack)");current = shown
                if index == 1 { pipeline.setBackground(true) }
                if index == 2 { pipeline.setBackground(false) }
                let pixels = try frame([(source,CGPoint(x:260,y:530),.white)])
                let producer = Task { @MainActor in
                    while !Task.isCancelled { pipeline.offer(pixels);try? await Task.sleep(nanoseconds:100_000_000) }
                }
                await fulfillment(of:[shown],timeout:45)
                producer.cancel();await producer.value
            }
            XCTAssertEqual(outputs.count,3)
            let drained = expectation(description:"Both OCR owners stopped")
            pipeline.stop { drained.fulfill() };await fulfillment(of:[drained],timeout:30)
        }
    }
    private func frame(_ text: [(String,CGPoint,UIColor)]) throws -> CVPixelBuffer {
        let image = UIGraphicsImageRenderer(size:CGSize(width:1280,height:720)).image { context in
            UIColor.black.setFill(); context.fill(CGRect(x:0,y:0,width:1280,height:720))
            for (value,point,color) in text { (value as NSString).draw(at:point,withAttributes:[.font:UIFont.systemFont(ofSize:32),.foregroundColor:color]) }
        }
        var value: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(kCFAllocatorDefault,1280,720,kCVPixelFormatType_32BGRA,[kCVPixelBufferCGImageCompatibilityKey:true,kCVPixelBufferCGBitmapContextCompatibilityKey:true] as CFDictionary,&value),kCVReturnSuccess)
        let buffer = try XCTUnwrap(value)
        CVPixelBufferLockBaseAddress(buffer,[]); defer { CVPixelBufferUnlockBaseAddress(buffer,[]) }
        let context = try XCTUnwrap(CGContext(data:CVPixelBufferGetBaseAddress(buffer),width:1280,height:720,bitsPerComponent:8,bytesPerRow:CVPixelBufferGetBytesPerRow(buffer),space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedFirst.rawValue|CGBitmapInfo.byteOrder32Little.rawValue))
        context.translateBy(x:0,y:720); context.scaleBy(x:1,y:-1)
        UIGraphicsPushContext(context);image.draw(at:.zero);UIGraphicsPopContext();context.flush()
        return buffer
    }
    func testManualCropReadsWholeSelectedTextAndExcludesOutsideRegion() throws {
        let pixels = try frame([("OUTSIDE SECRET HUD",CGPoint(x:200,y:100),.white),("We must not leave John behind.",CGPoint(x:200,y:520),.white)])
        let ocr = VisionDialogueOCR(softwareImageContext:true); ocr.strictRegion = true; ocr.setBackground(true)
        let region = SourceBox(x:0.1,y:0.65,w:0.8,h:0.25)
        let lines = try ocr.menuLines(pixels,roi:region)
        XCTAssertTrue(lines.contains{$0.text.contains("John behind")},"Selected line must not be clipped")
        XCTAssertFalse(lines.contains{$0.text.contains("OUTSIDE")})
        XCTAssertTrue(lines.allSatisfy{region.contains($0.box,tolerance:0.004)})
        let (text,box) = try ocr.recognize(pixels,roi:region)
        XCTAssertTrue(text.contains("John")); XCTAssertFalse(text.contains("SECRET"));XCTAssertTrue(region.contains(box,tolerance:0.004))
    }
    func testCurrentMenuOCRKeepsDynamicValuesAndMeasuresDecodedGlyphColor() throws {
        let pixels = try frame([("Moonlight Lodge",CGPoint(x:150,y:180),.white),("Save game",CGPoint(x:150,y:250),.yellow),("Return to camp",CGPoint(x:150,y:320),.white),("Coins 137",CGPoint(x:150,y:390),.white)])
        let ocr = VisionDialogueOCR(softwareImageContext:true);ocr.setBackground(true)
        let region = SourceBox(x:0.05,y:0.15,w:0.7,h:0.65)
        let lines = try ocr.menuLines(pixels,roi:region)
        XCTAssertTrue(lines.contains{$0.text.contains("137")})
        let selected = try XCTUnwrap(lines.first{$0.text.lowercased().contains("save game")})
        let color = try XCTUnwrap(GlyphColorSampler.sample(pixels,box:selected.box,context:CIContext(options:[.useSoftwareRenderer:true])))
        let numeric = try XCTUnwrap(Int(color.dropFirst(),radix:16))
        XCTAssertGreaterThan((numeric>>16)&255,160);XCTAssertGreaterThan((numeric>>8)&255,160);XCTAssertLessThan(numeric&255,100)
    }
    func testActualVisionOCRComparisonCorpusIsExportedWithoutPrivateImages() throws {
        let cases: [(String,String)] = [
            ("negation","Do not open that door."),("pronouns","She gave him the map."),("name","John will meet Arthur at dawn."),
            ("idiom","We are running out of time."),("cut","If you see him, tell him that"),("number","Collect 11 coins before leaving."),
            ("negation-heldout","I never said she stole the key."),("pronouns-heldout","They told us to wait here.")]
        var rows: [[String:Any]] = []
        for (id,source) in cases {
            let pixels = try frame([(source,CGPoint(x:160,y:520),.white)])
            let ocr = VisionDialogueOCR(softwareImageContext:true);ocr.setBackground(true);ocr.strictRegion = true
            let region = SourceBox(x:0.08,y:0.65,w:0.87,h:0.25)
            // Measure the dialogue path used by these source sentences. The
            // menu reader deliberately disables correction and rejects <0.7;
            // Vision gives the first fixture 0.5 there, versus 1.0 for dialogue.
            // Off-centre dialogue needs two consecutive observations under the
            // unchanged structural gate. This is stabilization, not test retry.
            let first = try ocr.recognize(pixels,roi:region).0
            let text = try ocr.recognize(pixels,roi:region).0
            XCTAssertFalse(text.isEmpty,"Dialogue OCR returned no accepted text for \(id)")
            rows.append(["id":id,"correct_source":source,"vision_ocr":text,"ocr_path":"dialogue-strict-region","first_dialogue_read":first,"observations":2,"confidence":ocr.confidence])
        }
        let data = try JSONSerialization.data(withJSONObject:rows,options:[.sortedKeys,.prettyPrinted])
        let attachment = XCTAttachment(data:data,uniformTypeIdentifier:"public.json");attachment.name = "play-vision-ocr-corpus";attachment.lifetime = .keepAlways;add(attachment)
    }
}
