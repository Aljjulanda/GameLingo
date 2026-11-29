import XCTest
@testable import LingoCore

final class Upgrade060Tests: XCTestCase {
    func testAutomaticMenuSwitchMigratesPersistsAndKeepsDialogueConfiguration() throws {
        var legacy = GameOptions(); legacy.menusEnabled = true
        legacy.allowedMenus = [AllowedMenu(title:"Fixture",region:SourceBox(x:0,y:0,w:1,h:1),anchors:[
            MenuAnchor(text:"Moonlight Lodge",box:SourceBox(x:0.1,y:0.2,w:0.3,h:0.04)),
            MenuAnchor(text:"Save game",box:SourceBox(x:0.1,y:0.3,w:0.3,h:0.04)),
            MenuAnchor(text:"Return to camp",box:SourceBox(x:0.1,y:0.4,w:0.3,h:0.04))])]
        let data = try JSONEncoder().encode(legacy)
        XCTAssertFalse(String(decoding:data,as:UTF8.self).contains("automaticMenuTranslation"))
        var options = try JSONDecoder().decode(GameOptions.self,from:data)
        XCTAssertTrue(options.automaticMenuTranslationEnabled)
        XCTAssertTrue(options.usesConfiguredMenus)
        let dialogue = options.dialogueRegion
        options.automaticMenuTranslation = false
        XCTAssertFalse(options.usesConfiguredMenus)
        XCTAssertEqual(options.dialogueRegion,dialogue)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let store = try GameProfileStore(root:root); try store.ensure("fixture",title:"Fixture"); try store.update("fixture",options:options)
        XCTAssertFalse(try XCTUnwrap(GameProfileStore(root:root).profile("fixture")).options.automaticMenuTranslationEnabled)
        try store.undo("fixture"); XCTAssertTrue(try XCTUnwrap(store.profile("fixture")).options.automaticMenuTranslationEnabled)
    }
    func testCapabilityRevisionPreservesLifetimeAndLegacySubtitleFallback() {
        let supported = TVCapabilities(features:TVCapabilities.supported,revision:1)
        XCTAssertTrue(supported.features.contains("source_lifetime_v1"))
        XCTAssertTrue(supported.features.contains("spatial_ack_v1"))
        let future = TVCapabilities(features:TVCapabilities.supported,revision:99)
        XCTAssertFalse(future.features.contains("spatial_v1"))
        XCTAssertTrue(future.features.contains("speaker_v1"))
        XCTAssertTrue(future.reason.contains("subtitles"))
        XCTAssertTrue(TVCapabilities(features:["menu_v1","spatial_v1"],revision:nil).features.contains("spatial_v1"))
        XCTAssertFalse(TVCapabilities(features:["untrusted_feature"],revision:1).features.contains("untrusted_feature"))
    }
    func testSignedBatteryAndSessionMemoryResetAndUnknownSamples() throws {
        var value = RuntimeMeasurement(); value.start(now:10)
        value.sample(now:10,active:true,rss:500,cpu:20,battery:0.8,charge:1,thermal:0)
        value.sample(now:12,active:true,rss:600,cpu:21,battery:0.7,charge:1,thermal:1)
        XCTAssertEqual(try XCTUnwrap(value.batteryDelta),-10,accuracy:0.001)
        value.sample(now:14,active:true,rss:550,cpu:22,battery:0.9,charge:2,thermal:2)
        XCTAssertEqual(try XCTUnwrap(value.batteryDelta),10,accuracy:0.001)
        value.sample(now:30,active:true,rss:400,cpu:0,battery:-1,charge:0,thermal:0,processing:false)
        XCTAssertEqual(value.observedActiveSeconds,4); XCTAssertEqual(value.unobservedSeconds,16)
        XCTAssertEqual(value.cpuAverage,21.5,accuracy:0.001)
        XCTAssertEqual(value.peak,600); XCTAssertEqual(value.thermalSamples,[2,1,1,0])
        value.stop(now:31); value.sample(now:32,active:false,rss:100,cpu:0,battery:-1,charge:0,thermal:0)
        XCTAssertEqual(value.duration,21); XCTAssertEqual(value.idle,100)
        value.start(now:40); XCTAssertEqual(value.peak,0); XCTAssertNil(value.batteryDelta)
    }
    func testAliasRequiresExplicitNonChainedIdentityAndKeepsAmbiguitySafe() throws {
        let alias = VerifiedGameAlias(alias:"game-fixture",canonical:"fixture",evidence:"Explicit same-game selection")
        let map = try VerifiedGameAlias.validatedMap([alias])
        XCTAssertEqual(map["game-fixture"],"fixture")
        XCTAssertThrowsError(try VerifiedGameAlias.validatedMap([alias,.init(alias:"fixture",canonical:"other",evidence:"chain")]))
        XCTAssertThrowsError(try VerifiedGameAlias.validatedMap([alias,alias]))
        let entry = ApprovedMemoryEntry(id:UUID().uuidString,game:"game-fixture",source:"We should leave now.",context:"Arthur|John:Wait.|Arthur:Go.",target:"علينا المغادرة الآن.",authority:"pack-exact:fixture",model:"fixture")
        var snapshot = ImprovedMemorySnapshot(entries:[entry],aliases:map)
        XCTAssertEqual(snapshot.lookup(game:"fixture",source:entry.source,context:"Arthur|John:Earlier.|John:Wait.|Arthur:Go."),entry.target)
        XCTAssertNil(snapshot.lookup(game:"fixture",source:entry.source,context:"John|John:Wait.|Arthur:Go."))
        XCTAssertNil(snapshot.lookup(game:"fixture",source:entry.source,context:entry.context,authority:"pack-exact:replacement"))
        var conflict = entry; conflict.target = "ترجمة مختلفة"; snapshot.entries.append(conflict)
        XCTAssertNil(snapshot.lookup(game:"fixture",source:entry.source,context:entry.context))
    }
    func testLearningBatchSpeakerSeparationProvenanceExportAndRestart() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let store = try ImprovementMemoryStore(root:root)
        var sample = ImprovementExample(game:"fixture",source:"We should leave now.",context:"scene",confidence:0.98,evidence:LearningSafety.confidence(source:"We should leave now.",speaker:"Arthur",speakerConfidence:0.97,ocr:0.98,ui:false))
        for _ in 0..<3 { try store.observe(sample,consent:true,persist:false) }
        XCTAssertEqual(store.rawWrites,0)
        var other = sample; other.id = UUID().uuidString; other.evidence?.speakerName = "John"
        try store.observe(other,consent:true,persist:false)
        XCTAssertEqual(store.raw.count,2); XCTAssertEqual(try store.approveAutomatic(),0)
        sample.candidateTarget = "علينا أن نرحل الآن."; sample.observedOrigin = .argosInference
        try store.observe(sample,consent:true,persist:false)
        XCTAssertEqual(try store.approveAutomatic(),0,"Argos agreement is collection, not validation")
        sample.trustedTarget = "علينا المغادرة الآن."; sample.authority = "pack-exact:fixture"
        try store.observe(sample,consent:true,persist:false)
        XCTAssertEqual(try store.approveAutomatic(),1,"The independent reference is used without rejecting semantic equivalents")
        try store.flush(); XCTAssertEqual(store.rawWrites,1)
        let reloaded = try ImprovementMemoryStore(root:root)
        XCTAssertEqual(reloaded.approved.first?.target,sample.trustedTarget)
        XCTAssertFalse(FileManager.default.fileExists(atPath:root.appendingPathComponent("raw-before-060.json").path),"A fresh v3 store does not create a legacy backup")
        let exported = try XCTUnwrap(JSONSerialization.jsonObject(with:Data(contentsOf:reloaded.export())) as? [String:Any])
        XCTAssertEqual(exported["schema_version"] as? Int,3)
    }
    func testLegacyLearningMigrationBacksUpExactBytesAndIsIdempotent() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        var sample = ImprovementExample(game:"fixture",source:"We should leave now.",context:"Arthur|scene",confidence:0.98,
            evidence:LearningSafety.confidence(source:"We should leave now.",speaker:"Arthur",speakerConfidence:0.98,ocr:0.98,ui:false))
        let first = sample; sample.id = UUID().uuidString
        let bytes = try JSONEncoder().encode([first,sample])
        try UserDataFile.write(bytes,to:root.appendingPathComponent("raw.json"))
        let store = try ImprovementMemoryStore(root:root)
        XCTAssertEqual(store.raw.count,1)
        let backup = root.appendingPathComponent("raw-before-060.json")
        XCTAssertEqual(try Data(contentsOf:backup),bytes)
        _ = try ImprovementMemoryStore(root:root)
        XCTAssertEqual(try Data(contentsOf:backup),bytes)
    }
    func testReplacementAuthorityNeedsFreshEvidenceAndDoesNotUseStaleApproval() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let store = try ImprovementMemoryStore(root:root)
        var sample = ImprovementExample(game:"fixture",source:"We should leave now.",context:"Arthur|scene",confidence:0.98,observations:3,trustedTarget:"علينا المغادرة الآن.",authority:"pack-exact:first",
            evidence:LearningSafety.confidence(source:"We should leave now.",speaker:"Arthur",speakerConfidence:0.98,ocr:0.98,ui:false))
        try store.observe(sample,consent:true); XCTAssertEqual(try store.approveAutomatic(),1)
        sample.id = UUID().uuidString; sample.observations = 1; sample.authority = "pack-exact:replacement"; sample.trustedTarget = "يجب أن نرحل الآن."
        try store.observe(sample,consent:true); XCTAssertEqual(try store.approveAutomatic(),0)
        var observation = sample; observation.trustedTarget = nil; observation.authority = nil
        for _ in 0..<2 { try store.observe(observation,consent:true) }
        XCTAssertEqual(try store.approveAutomatic(),1)
        let snapshot = ImprovedMemorySnapshot(entries:store.approved)
        XCTAssertEqual(snapshot.lookup(game:sample.game,source:sample.source,context:sample.context,authority:sample.authority),sample.trustedTarget)
        XCTAssertNil(snapshot.lookup(game:sample.game,source:sample.source,context:sample.context),"Ambiguous authorities without an active pack are quarantined")
    }
    func testReferenceBackedOCRCorrectionSurvivesRestartAndRejectsSemanticDrift() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let store = try ImprovementMemoryStore(root:root)
        var sample = ImprovementExample(game:"fixture",source:"We should enter the h0tel.",context:"Arthur|scene",confidence:0.98,
            evidence:LearningSafety.confidence(source:"We should enter the hotel.",speaker:"Arthur",speakerConfidence:0.98,ocr:0.98,ui:false))
        for _ in 0..<3 { try store.observe(sample,consent:true) }
        sample.ocrReference = "We should enter the hotel."; sample.authority = "pack-ocr:fixture"; sample.observedOrigin = .packOCR; sample.candidateTarget = "علينا دخول الفندق."
        try store.observe(sample,consent:true)
        XCTAssertEqual(try store.approveAutomatic(),1)
        let reloaded = try ImprovementMemoryStore(root:root)
        let memory = ImprovedMemorySnapshot(corrections:reloaded.corrections)
        XCTAssertEqual(memory.correctedOCR(game:sample.game,source:sample.source,context:sample.context),sample.ocrReference)
        XCTAssertNil(memory.correctedOCR(game:"other",source:sample.source,context:sample.context))
        XCTAssertNil(memory.correctedOCR(game:sample.game,source:sample.source,context:sample.context,authority:"pack-ocr:replacement"))
        XCTAssertNil(memory.correctedOCR(game:sample.game,source:sample.source,context:"John|scene"))
        XCTAssertFalse(LearnedOCRCorrection(game:"fixture",source:sample.source,reference:"We should leave the hotel.",context:sample.context,authority:"pack-ocr:fixture").valid)
    }
    func testSpatialCacheSeparatesScreenContextAndRetainsRecall() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let url = root.appendingPathComponent("screens.sqlite")
        do {
            let store = try SpatialMemoryStore(url:url)
            try store.saveTranslation(game:"fixture",version:"v1",source:"Back",target:"رجوع",origin:"command",now:1,context:"menu")
            try store.saveTranslation(game:"fixture",version:"v1",source:"Back",target:"الخلف",origin:"packExact",now:1,context:"instruction")
        }
        let store = try SpatialMemoryStore(url:url)
        XCTAssertEqual(try store.translation(game:"fixture",version:"v1",source:"Back",context:"menu")?.0,"رجوع")
        XCTAssertEqual(try store.translation(game:"fixture",version:"v1",source:"Back",context:"instruction")?.0,"الخلف")
        XCTAssertNil(try store.translation(game:"other",version:"v1",source:"Back",context:"menu"))
        XCTAssertNil(try store.translation(game:"fixture",version:"v2",source:"Back",context:"menu"))
    }
    func testBracketArtifactsKeepMeaningfulPunctuation() {
        XCTAssertEqual(SourceGuidedPunctuation.repair("]علينا المغادرة!",source:"We must leave!").text,"علينا المغادرة!")
        for text in ["(ربما) علينا المغادرة!","قال [بهدوء] نعم.","قال \"[نعم\"."] {
            XCTAssertEqual(SourceGuidedPunctuation.repair(text,source:"We must leave!").text,text)
        }
        XCTAssertEqual(SourceGuidedPunctuation.repair("علينا [المغادرة",source:"We must leave!").text,"علينا [المغادرة")
    }
    func testBoundsAndExistingConnectionPoliciesRemainIntact() {
        var settings = AdvancedSettings(); settings.contextCapacity = 100; settings.validate()
        XCTAssertEqual(settings.contextCapacity,10)
        var policy = SessionPolicy(); policy.start(); let generation = policy.epoch; policy.stop()
        XCTAssertFalse(policy.accepts(generation)); XCTAssertFalse(policy.canRecover)
        var lifecycle = ConsoleLifecycle(); lifecycle.activate(); lifecycle.connected(); lifecycle.disconnect(.shutdown,now:1)
        lifecycle.discovered(ready:true,standby:false,now:2); XCTAssertFalse(lifecycle.canRetry(now:3,network:true))
    }
}
