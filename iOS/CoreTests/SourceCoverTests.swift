import XCTest
@testable import LingoCore

final class SourceCoverTests: XCTestCase {
    func testGeometryMovementDoesNotCreateAnotherCueOrTranslationInCoverMode() throws {
        var tracker = DialogueTracker()
        let a = SourceBox(x:0.2,y:0.7,w:0.5,h:0.1), b = SourceBox(x:0.02,y:0.2,w:0.8,h:0.2)
        _ = tracker.observe(text:"Wait here.",box:a,now:0,frameMilliseconds:0,strictIdentity:true,geometryIndependentIdentity:true)
        let initial = try XCTUnwrap(tracker.current)
        if case .unchanged = tracker.observe(text:"Wait here.",box:b,now:1,frameMilliseconds:1000,strictIdentity:true,geometryIndependentIdentity:true) {} else { XCTFail("Geometry alone must not translate or allocate another cue") }
        XCTAssertEqual(tracker.current?.id,initial.id);XCTAssertEqual(tracker.current?.generation,initial.generation)
        XCTAssertEqual(tracker.current?.box,b)
        _ = tracker.observe(text:"",box:b,now:2,frameMilliseconds:2000,strictIdentity:true,geometryIndependentIdentity:true)
        _ = tracker.observe(text:"",box:b,now:3,frameMilliseconds:3000,strictIdentity:true,geometryIndependentIdentity:true)
        _ = tracker.observe(text:"Wait here.",box:b,now:4,frameMilliseconds:4000,strictIdentity:true,geometryIndependentIdentity:true)
        XCTAssertNotEqual(tracker.current?.id,initial.id,"Confirmed source gap remains a new event")
        var legacy = DialogueTracker()
        _ = legacy.observe(text:"Wait here.",box:a,now:0,frameMilliseconds:0,strictIdentity:true)
        let old = legacy.current?.id
        _ = legacy.observe(text:"Wait here.",box:b,now:1,frameMilliseconds:1000,strictIdentity:true)
        XCTAssertNotEqual(legacy.current?.id,old,"OFF retains existing spatial event policy")
    }
    func testOldSettingsMigrateWithoutResettingLegacyAppearance() throws {
        var old = AppSettings(); old.display.set("font_size",.number(37)); old.localIP = "192.168.1.8"
        var raw = try XCTUnwrap(JSONSerialization.jsonObject(with:JSONEncoder().encode(old)) as? [String:Any])
        raw.removeValue(forKey:"sourceCover")
        let loaded = try JSONDecoder().decode(AppSettings.self,from:JSONSerialization.data(withJSONObject:raw))
        XCTAssertFalse(loaded.sourceCover.enabled)
        XCTAssertEqual(loaded.display,old.display); XCTAssertEqual(loaded.localIP,old.localIP)
        raw["sourceCover"] = ["enabled":"broken"]
        let damagedNewSection = try JSONDecoder().decode(AppSettings.self,from:JSONSerialization.data(withJSONObject:raw))
        XCTAssertEqual(damagedNewSection.display,old.display)
        XCTAssertFalse(damagedNewSection.sourceCover.enabled)
    }
    func testGlobalStoreRoundTripAndSectionOnlyRestore() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName:UUID().uuidString))
        var app = AppSettings(); app.sourceCover.enabled = true
        app.display.set("font_size",.number(39)); app.sourceCover.set("font_size",.number(70))
        app.sourceCover.set("min_font_size",.number(40)); app.sourceCover.set("background_opacity",.number(35))
        try app.save(to:defaults)
        let loaded = AppSettings.load(from:defaults)
        XCTAssertEqual(loaded.sourceCover,app.sourceCover)
        let old = app.display
        app.sourceCover.restoreAppearance()
        XCTAssertTrue(app.sourceCover.enabled); XCTAssertEqual(app.sourceCover.number("background_opacity"),100)
        XCTAssertEqual(app.display,old); XCTAssertEqual(app.display.number("max_entries"),3)
        app.sourceCover.set("font_size",.number(24)); app.sourceCover.set("min_font_size",.number(64))
        XCTAssertEqual(app.sourceCover.number("min_font_size"),24)
        app.sourceCover.set("offset_x",.number(.infinity)); XCTAssertEqual(app.sourceCover.number("offset_x"),0)
    }
    func testGameSnapshotsNeverContainGlobalCoverSettings() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:root) }
        let store = try GameProfileStore(root:root)
        try store.ensure("game-a",title:"A"); try store.ensure("game-b",title:"B")
        var options = GameOptions(); options.display.set("font_size",.number(40))
        try store.update("game-a",options:options); try store.reset("game-a"); try store.undo("game-a")
        try store.enable("game-a",false); try store.enable("game-a",true)
        let raw = String(decoding:try Data(contentsOf:root.appendingPathComponent("profiles-v1.json")),as:UTF8.self)
        XCTAssertFalse(raw.contains("sourceCover")); XCTAssertFalse(raw.contains("source_cover"))
        XCTAssertEqual(store.profile("game-a")?.options.display.number("font_size"),40)
    }
    func testROIProjectionIsRetainedAndOnlyActualCropPixelsAreRebased() throws {
        let roi = SourceBox(x:0.16,y:0.65,w:0.68,h:0.28)
        // A local Vision lower-left box (.2,.3,.4,.1) has top-left y=.6.
        let projected = SourceBox(x:roi.x+0.2*roi.w,y:roi.y+0.6*roi.h,w:0.4*roi.w,h:0.1*roi.h)
        XCTAssertEqual(DialogueSourceGeometry.coverage(projected,region:roi),projected)
        let rounded = SourceBox(x:0.161,y:0.651,w:0.678,h:0.278)
        let actual = try XCTUnwrap(DialogueSourceGeometry.coverage(projected,region:roi,actualRegion:rounded))
        for (a,b) in zip([actual.x,actual.y,actual.w,actual.h],[rounded.x+0.2*rounded.w,rounded.y+0.6*rounded.h,0.4*rounded.w,0.1*rounded.h]) { XCTAssertEqual(a,b,accuracy:1e-9) }
        XCTAssertNil(DialogueSourceGeometry.coverage(projected,region:SourceBox(x:0,y:0,w:0,h:1)))
    }
    func testInternalRegionEdgesVetoPartialCoverageButVisibleScreenEdgesRemainValid() {
        let roi = SourceBox(x:0.1,y:0.6,w:0.8,h:0.3)
        XCTAssertFalse(DialogueSourceGeometry.isUnclipped(SourceBox(x:0.1,y:0.7,w:0.5,h:0.05),region:roi,frameWidth:1920,frameHeight:1080))
        XCTAssertFalse(DialogueSourceGeometry.isUnclipped(SourceBox(x:0.2,y:0.7,w:0.7,h:0.05),region:roi,frameWidth:1920,frameHeight:1080))
        XCTAssertTrue(DialogueSourceGeometry.isUnclipped(SourceBox(x:0.2,y:0.7,w:0.5,h:0.05),region:roi,frameWidth:1920,frameHeight:1080))
        XCTAssertTrue(DialogueSourceGeometry.isUnclipped(SourceBox(x:0,y:0.9,w:1,h:0.1),region:SourceBox(x:0,y:0,w:1,h:1),frameWidth:1920,frameHeight:1080))
    }
    func testCoverageIncludesDetachedSpeakerAndEverySelectedWrappedLine() throws {
        let label = OCRLine(text:"JOHN",box:SourceBox(x:0.3,y:0.72,w:0.08,h:0.025))
        let a = OCRLine(text:"We must leave now.",box:SourceBox(x:0.3,y:0.76,w:0.4,h:0.03))
        let b = OCRLine(text:"before the guards return.",box:SourceBox(x:0.3,y:0.80,w:0.4,h:0.03))
        var selector = DialogueSelection()
        let reading = DialogueObservation.resolve([label,a,b],roi:.dialogue,knownNames:"JOHN",selector:&selector)
        XCTAssertEqual(reading.content.speaker,"JOHN")
        let coverage = try XCTUnwrap(reading.content.sourceCoverage)
        for line in [label,a,b] { XCTAssertTrue(coverage.contains(line.box)) }
        XCTAssertEqual(reading.content.sourceParts.map(\.box),[a.box,b.box,label.box])
        XCTAssertEqual(reading.content.sourceParts.filter(\.speaker).map(\.box),[label.box])
        XCTAssertGreaterThan(reading.box.y,coverage.y,"Legacy body anchor remains independent of the source mask")
    }
    func testIncompleteBlockAndInterveningUICannotAuthorizeMask() {
        let a = OCRLine(text:"We must leave now.",box:SourceBox(x:0.3,y:0.75,w:0.4,h:0.03))
        let b = OCRLine(text:"before they return.",box:SourceBox(x:0.3,y:0.79,w:0.4,h:0.03))
        XCTAssertNil(DialogueObservation.completeCoverage(a.box,lines:[a,b],selected:[a]))
        var weak = b; weak.confidence = 0.1
        XCTAssertNil(DialogueObservation.completeCoverage(a.box,lines:[a,weak],selected:[a]),"A weak neighbouring line vetoes a mask without entering translation")
        let hud = OCRLine(text:"HP 100",box:SourceBox(x:0.4,y:0.782,w:0.1,h:0.008))
        XCTAssertNil(DialogueObservation.completeCoverage(StructuredDialogue.union([a,b]),lines:[a,b,hud],selected:[a,b]))
        let outside = OCRLine(text:"Inventory",box:SourceBox(x:0.02,y:0.2,w:0.1,h:0.04))
        XCTAssertNotNil(DialogueObservation.completeCoverage(a.box,lines:[a,outside],selected:[a]))
    }
    func testSelectorLineCapCannotClaimCoverageForLongerSourceBlock() {
        let label = OCRLine(text:"JOHN",box:SourceBox(x:0.3,y:0.70,w:0.08,h:0.02))
        let body = (0..<6).map { index in OCRLine(text:"We should keep moving before they return \(index).",box:SourceBox(x:0.3,y:0.74+Double(index)*0.028,w:0.4,h:0.025)) }
        let ui = OCRLine(text:"Press X to jump",box:SourceBox(x:0.02,y:0.2,w:0.2,h:0.03))
        var selector = DialogueSelection()
        let reading = DialogueObservation.resolve([label]+body+[ui],roi:.dialogue,knownNames:"JOHN",selector:&selector)
        XCTAssertFalse(reading.content.text.isEmpty)
        XCTAssertFalse(reading.content.text.contains("Press X"))
        XCTAssertNil(reading.content.sourceCoverage,"An excluded continuation requires legacy fallback, not a partial source mask")
    }
    func testProtocolIsCapabilityGatedAndDoesNotChangeTranslationOrLifetime() {
        let geometry = DialogueSourceGeometry(box:.dialogue,frameAspect:16/9,frameMilliseconds:100)
        var job = DialogueJob(id:"cue",text:"Please wait.",generation:1,correction:false,box:.dialogue,frameMilliseconds:100)
        job.sourceGeometry = geometry
        let raw = TVProtocol.subtitle(job,arabic:"انتظر.",now:200)
        XCTAssertNotNil(raw["source_geometry"])
        let old = TVProtocol.coverCompatible(raw,enabled:true,supported:false)
        XCTAssertNil(old["source_geometry"]); XCTAssertEqual(old["translated"] as? String,"انتظر.")
        XCTAssertEqual(old["source_generation"] as? Int,1); XCTAssertEqual(old["expires_at"] as? Int64,8200)
        XCTAssertNil(TVProtocol.coverCompatible(raw,enabled:false,supported:true)["source_geometry"])
        XCTAssertNotNil(TVProtocol.coverCompatible(raw,enabled:true,supported:true)["source_geometry"])
        XCTAssertFalse(TVCapabilities(features:TVCapabilities.supported,revision:99).features.contains("dialogue_cover_v1"))
        XCTAssertFalse(TVCapabilities(features:["stable_cue_v1"],revision:1).features.contains("dialogue_cover_v1"))
    }
    func testMultipartWireIsBoundedAndRequiresItsOwnReceiverCapability() throws {
        let parts = [DialogueSourcePart(box:SourceBox(x:0.3,y:0.7,w:0.1,h:0.03),speaker:true),DialogueSourcePart(box:SourceBox(x:0.3,y:0.77,w:0.4,h:0.03))]
        var g = DialogueSourceGeometry(box:SourceBox(x:0.3,y:0.7,w:0.4,h:0.1),frameAspect:16/9,frameMilliseconds:10,parts:parts)
        XCTAssertTrue(g.valid)
        let wire = try XCTUnwrap(g.wire["parts"] as? [[String:Any]])
        XCTAssertEqual(wire.count,2);XCTAssertEqual(wire[0]["role"] as? String,"speaker")
        XCTAssertEqual(wire[1]["role"] as? String,"body")
        XCTAssertFalse(TVCapabilities(features:["dialogue_cover_v1"],revision:1).features.contains("dialogue_cover_parts_v2"))
        XCTAssertTrue(TVCapabilities(features:["dialogue_cover_parts_v2"],revision:1).features.contains("dialogue_cover_parts_v2"))
        XCTAssertFalse(TVCapabilities(features:TVCapabilities.supported,revision:99).features.contains("dialogue_cover_parts_v2"))
        g.parts = Array(repeating:parts[1],count:9);XCTAssertFalse(g.valid)
        g.parts = [DialogueSourcePart(box:SourceBox(x:0.01,y:0.1,w:0.1,h:0.1))];XCTAssertFalse(g.valid)
    }
    func testMaximumMultipartSubtitleStaysWithinWireBudget() throws {
        let parts = (0..<8).map { DialogueSourcePart(box:SourceBox(x:0.2,y:0.5+Double($0)*0.04,w:0.6,h:0.03)) }
        let g = DialogueSourceGeometry(box:SourceBox(x:0.2,y:0.5,w:0.6,h:0.31),frameAspect:16/9,frameMilliseconds:100,parts:parts)
        XCTAssertTrue(g.valid)
        var job = DialogueJob(id:"bounded",text:String(repeating:"a",count:1800),generation:1,correction:false,box:g.box,frameMilliseconds:100)
        job.sourceGeometry = g
        let message = TVProtocol.subtitle(job,arabic:String(repeating:"ع",count:2400),now:200)
        XCTAssertLessThanOrEqual(try TVProtocol.encode(message).count,TVProtocol.maximumBytes)
    }
    func testAbsenceIncludesFadeWithZeroAndShortDeadlines() {
        XCTAssertEqual(SourceCoverTiming.alpha(elapsed:0,absence:0,fade:200),0)
        XCTAssertEqual(SourceCoverTiming.alpha(elapsed:550,absence:750,fade:200),1)
        XCTAssertEqual(SourceCoverTiming.alpha(elapsed:650,absence:750,fade:200),0.5)
        XCTAssertEqual(SourceCoverTiming.alpha(elapsed:750,absence:750,fade:200),0)
        XCTAssertEqual(SourceCoverTiming.alpha(elapsed:0,absence:100,fade:200),0.5)
        XCTAssertEqual(SourceCoverTiming.alpha(elapsed:50,absence:100,fade:200),0.25)
        XCTAssertEqual(SourceCoverTiming.alpha(elapsed:99,absence:100,fade:0),1)
        XCTAssertEqual(SourceCoverTiming.alpha(elapsed:100,absence:100,fade:0),0)
    }
}
