import XCTest
@testable import LingoCore

/// Deterministic simulations; these do not exercise locked iPhone execution.
final class StableDialogueTests: XCTestCase {
    private func reading(_ text: String, confidence: Double = 0.95, speaker: String? = nil) -> TypewriterReading {
        TypewriterReading(text:text,speaker:speaker,box:.dialogue,confidence:confidence)
    }
    func testStableNoisyAndGrowingObservationsHaveBoundedWait() {
        var gate = DialogueSourceStability()
        XCTAssertFalse(gate.observe(reading("Open the door"),now:0,cadence:0.35))
        XCTAssertTrue(gate.needsConfirmation)
        XCTAssertTrue(gate.observe(reading(" OPEN  the door! "),now:0.35,cadence:0.35))
        gate.reset()
        XCTAssertFalse(gate.observe(reading("Wait here",speaker:"JOHN"),now:0,cadence:0.35))
        XCTAssertTrue(gate.observe(reading("Wait here!",speaker:"John"),now:0.35,cadence:0.35))
        gate.reset()
        XCTAssertFalse(gate.observe(reading("We sh"),now:0,cadence:0.35))
        XCTAssertFalse(gate.observe(reading("We should"),now:0.35,cadence:0.35))
        XCTAssertFalse(gate.observe(reading("We should leave"),now:0.7,cadence:0.35))
        XCTAssertTrue(gate.observe(reading("We should leave now"),now:1.1,cadence:0.35))
        gate.reset()
        XCTAssertFalse(gate.observe(reading("Wrong longest candidate",confidence:0.4),now:0,cadence:0.35))
        XCTAssertFalse(gate.observe(reading("Right",confidence:0.95),now:0.35,cadence:0.35))
        XCTAssertTrue(gate.observe(reading("Right",confidence:0.95),now:0.7,cadence:0.35))
        gate.reset()
        for (index,text) in ["Noisy read a","Noisy read b","Noisy read c"].enumerated() {
            XCTAssertFalse(gate.observe(reading(text),now:Double(index)*0.35,cadence:0.35))
        }
        XCTAssertTrue(gate.observe(reading("Latest candidate"),now:1.1,cadence:0.35))
        gate.reset()
        _ = gate.observe(reading("Weak read",confidence:0.4),now:0,cadence:0.35)
        XCTAssertFalse(gate.observe(reading("Weak read",confidence:0.4),now:1.1,cadence:0.35))
        XCTAssertFalse(gate.needsConfirmation,"Weak OCR cannot force unlimited confirmation work")
    }
    func testTransientBlankConfirmedAbsenceAndMeaningfulChanges() {
        var tracker = DialogueTracker()
        func observe(_ text: String, _ time: Double, _ speaker: String? = nil) -> Observation {
            tracker.observe(text:text,box:.dialogue,now:time,frameMilliseconds:Int64(time*1000),speaker:speaker,strictIdentity:true)
        }
        guard case .dialogue(let first,_) = observe("Open the door",0) else { return XCTFail() }
        if case .gone = observe("",0.35) { XCTFail("One blank is not absence") }
        XCTAssertTrue(tracker.needsAbsenceConfirmation)
        _ = observe("Open the door!",0.7)
        XCTAssertEqual(tracker.current?.id,first.id)
        for (index,text) in ["Do not open the door","Open the gate","Take 41 coins","Take 42 coins"].enumerated() {
            let previous = tracker.current!.id
            guard case .dialogue(let fresh,_) = observe(text,1+Double(index)*0.35) else { return XCTFail(text) }
            XCTAssertNotEqual(fresh.id,previous,text)
        }
        let speakerBefore = tracker.current!.id
        guard case .dialogue(let speaker,_) = observe("Take 42 coins",3,"John") else { return XCTFail() }
        XCTAssertNotEqual(speaker.id,speakerBefore)
        _ = observe("",3.1)
        guard case .gone = observe("",4) else { return XCTFail("Elapsed grace and two reads confirm absence") }
    }
    func testSlowOCRCadenceDoesNotImpersonateCaptureLoss() {
        var gate = DialogueSourceStability()
        XCTAssertFalse(gate.observe(reading("We should leave now."),now:0,cadence:0.35))
        XCTAssertTrue(gate.observe(reading("We should leave now."),now:2.4,cadence:0.35),"Two valid observations still confirm while frames continue arriving")
        gate.reset() // The frame owner observed real starvation/interruption.
        XCTAssertFalse(gate.observe(reading("We should leave now."),now:5,cadence:0.35),"Agreement cannot cross a capture/session reset")
    }
    func testRaceStaleCompletionAndStopRestartCannotChangeVisibleCue() {
        var policy = PublicationStability(), tracker = DialogueTracker()
        guard case .dialogue(let a,_) = tracker.observe(text:"Old cue",box:.dialogue,now:0,frameMilliseconds:0,strictIdentity:true) else { return XCTFail() }
        guard case .dialogue(let b,_) = tracker.observe(text:"New cue",box:.dialogue,now:0.35,frameMilliseconds:350,strictIdentity:true) else { return XCTFail() }
        XCTAssertFalse(tracker.accepts(a)); XCTAssertTrue(tracker.accepts(b))
        XCTAssertTrue(policy.shouldPublish(b)); policy.didPublish(b) // resolved pack winner
        XCTAssertFalse(policy.shouldPublish(b)) // late model alternative
        let fence = DeliveryFence(), ticket = fence.snapshot()
        fence.invalidate(); XCTAssertFalse(fence.accepts(ticket))
        tracker.markInterrupted()
        guard case .dialogue(let fresh,_) = tracker.observe(text:"Fresh recovered dialogue",box:.dialogue,now:5,frameMilliseconds:5000,strictIdentity:true) else { return XCTFail() }
        XCTAssertFalse(tracker.accepts(b)); XCTAssertTrue(tracker.accepts(fresh))
        tracker.reset(); XCTAssertFalse(tracker.accepts(fresh))
        guard case .dialogue(let typing,_) = tracker.observe(text:"Please wait",box:.dialogue,now:6,frameMilliseconds:6000,strictIdentity:true) else { return XCTFail() }
        policy.didPublish(typing)
        guard case .dialogue(let extended,_) = tracker.observe(text:"Please wait beside the gate",box:.dialogue,now:6.35,frameMilliseconds:6350,strictIdentity:true) else { return XCTFail() }
        XCTAssertEqual(extended.id,typing.id); XCTAssertFalse(policy.shouldPublish(extended))
        XCTAssertFalse(tracker.accepts(typing,strict:true),"An unfinished completion cannot win after a longer confirmed source")
    }
    func testAtomicReplacementDuplicatesOldTimerAndStalePackets() {
        var state = LocalSubtitleState(); let settings = TVSettings()
        func show(_ id: String, _ gen: Int, _ target: String, replaces: String? = nil) -> [String:Any] {
            var value = TVProtocol.envelope("subtitle_show",fields:["id":id,"source_generation":gen,"translated":target,"stable_cue":true])
            if let replaces { value["replaces_id"] = replaces }; return value
        }
        state.apply(show("a",1,"الأولى"),settings:settings,now:0)
        let until = state.entries[0].until
        state.apply(show("a",1,"صياغة بديلة"),settings:settings,now:0.2)
        XCTAssertEqual(state.entries[0].text,"الأولى"); XCTAssertEqual(state.entries[0].until,until)
        state.apply(show("b",2,"الجديدة",replaces:"a"),settings:settings,now:0.4)
        XCTAssertEqual(state.entries.map(\.id),["b"])
        state.apply(TVProtocol.envelope("subtitle_source_gone",fields:["id":"a","source_generation":1]),settings:settings,now:0.5)
        state.apply(show("a",1,"متأخرة"),settings:settings,now:0.6)
        XCTAssertEqual(state.entries.map(\.id),["b"])
        state.expire(now:2.21); XCTAssertTrue(state.entries.isEmpty)
        state.apply(show("b",2,"لا تعد"),settings:settings,now:2.3)
        XCTAssertTrue(state.entries.isEmpty)
        var ordered = LocalSubtitleState()
        var packet = show("c",3,"مرتبة"); packet["session"] = "s1"; packet["seq"] = 5
        ordered.apply(packet,settings:settings,now:0)
        var stale = TVProtocol.envelope("subtitle_clear",fields:["session":"s1","seq":4])
        ordered.apply(stale,settings:settings,now:0.1)
        stale["session"] = "old-session"; stale["seq"] = 99
        ordered.apply(stale,settings:settings,now:0.2)
        XCTAssertEqual(ordered.entries.map(\.id),["c"])
    }
    func testRecoveryRequiresFreshPublicationAndMatchingTVAcknowledgement() {
        var evidence = RecoveryTranslationEvidence()
        evidence.interrupted(now:10,previousID:"old")
        XCTAssertFalse(evidence.publication(id:"fresh",observedAt:11))
        evidence.restore()
        XCTAssertFalse(evidence.publication(id:"old",observedAt:11))
        XCTAssertFalse(evidence.publication(id:"stale",observedAt:9))
        XCTAssertTrue(evidence.publication(id:"fresh",observedAt:12))
        XCTAssertFalse(evidence.acknowledged("old")); XCTAssertTrue(evidence.acknowledged("fresh"))
        evidence.interrupted(now:20,previousID:"fresh"); evidence.stop(); evidence.restore()
        XCTAssertFalse(evidence.publication(id:"after-stop",observedAt:21))
    }
    func testUnavailableControlStorageAndBrokenOutputsRemainUnknown() {
        XCTAssertNil(SessionControlStore.snapshot(sharedAvailable:false).enabledValue())
        let pending = SessionControlSnapshot(phase:.starting,updated:Date())
        XCTAssertTrue(pending.isEnabled()); XCTAssertFalse(pending.isActive())
        for text in ["","  ","...","\u{FFFD}",String(repeating:"x",count:2401)] { XCTAssertFalse(DialogueOutputGuard.valid(text)) }
        XCTAssertTrue(DialogueOutputGuard.valid("نص سليم بنيويًا فقط"))
    }
    func testPreparedSpatialTargetsSurviveMissingAuxiliaryRowsAndRoutingStaysSeparate() throws {
        let box = SourceBox(x:0.1,y:0.2,w:0.2,h:0.04)
        let row = OCRLine(text:"Audio",box:box,confidence:0.98)
        let element = SpatialElement(source:"Audio",normalized:SpatialRecognition.key("Audio"),translated:"الصوت",box:box,scale:0.04,dynamic:false,origin:"command",confidence:0.98)
        let screen = SpatialScreen(game:"fixture",gameVersion:"1",id:"saved",fingerprint:"saved",category:.menu,visualHash:"",elements:[element],observed:0)
        XCTAssertEqual(SpatialRecognition.recalledElement(screen,row:row)?.translated,"الصوت")
        XCTAssertNil(SpatialRecognition.recalledElement(screen,row:OCRLine(text:"Back",box:box,confidence:0.98)))
        XCTAssertNil(SpatialRecognition.recalledElement(screen,row:OCRLine(text:"Audio",box:SourceBox(x:0.5,y:0.2,w:0.2,h:0.04),confidence:0.98)))
        let wire = try XCTUnwrap(SpatialPresentation.snapshot(screen,rows:[row],aspect:16.0/9))
        XCTAssertEqual(wire["type"] as? String,"menu_snapshot")
        XCTAssertEqual(wire["spatial"] as? Bool,true)
    }
    func testTimedReplayComparesBaselineRedrawsMissesAndLatency() throws {
        struct Sample: Decodable { var time: Double, text: String, target: String, confidence: Double }
        struct Fixture: Decodable { var serviceSeconds: Double, samples: [Sample] }
        let url = try XCTUnwrap(Bundle.module.url(forResource:"stable-dialogue-replay",withExtension:"json"))
        let fixture = try JSONDecoder().decode(Fixture.self,from:Data(contentsOf:url))
        var baseline = DialogueTracker(), stable = DialogueTracker(), gate = DialogueSourceStability(), policy = PublicationStability()
        var oldSources: [String:String] = [:], redraws = 0, newRedraws = 0
        var published = Set<String>(), firstOld: Double?, firstNew: Double?, newText: [String] = []
        for sample in fixture.samples {
            // Captured pre-change publication rule; baseline has no source gate.
            if case .dialogue(let job,_) = baseline.observe(text:sample.text,box:.dialogue,now:sample.time,frameMilliseconds:0,confidence:sample.confidence) {
                if let prior = oldSources[job.id] {
                    if job.meaningfulCorrection || DialogueText.prefix(prior,job.text) { redraws += 1; oldSources[job.id] = job.text }
                } else { oldSources[job.id] = job.text; if firstOld == nil { firstOld = sample.time+fixture.serviceSeconds } }
            }
            if gate.observe(reading(sample.text,confidence:sample.confidence),now:sample.time,cadence:0.35),
               case .dialogue(let job,_) = stable.observe(text:sample.text,box:.dialogue,now:sample.time,frameMilliseconds:0,confidence:sample.confidence,strictIdentity:true), policy.shouldPublish(job) {
                if !published.insert(job.id).inserted { newRedraws += 1 }
                policy.didPublish(job); newText.append(job.text)
                if firstNew == nil { firstNew = sample.time+fixture.serviceSeconds }
            }
        }
        XCTAssertGreaterThan(redraws,0); XCTAssertEqual(newRedraws,0)
        XCTAssertEqual(newText,["We should leave now.","Do not open the door."])
        XCTAssertEqual(try XCTUnwrap(firstOld),0.08,accuracy:0.001)
        XCTAssertEqual(try XCTUnwrap(firstNew),1.18,accuracy:0.001)
        print("SYNTHETIC_REPLAY baseline_redraws=\(redraws) stable_redraws=\(newRedraws) missed_confirmed_cues=0 baseline_first_offer=\(firstOld!) stable_first_offer=\(firstNew!); not device latency")
    }
}
