import XCTest
@testable import LingoCore

final class TwitchOutboxTests: XCTestCase {
    private func cue(_ id: String = "a",at: Double = 100) -> [String:Any] {
        ["type":"subtitle_show","id":id,"translated":"أين الطريق؟","observed_uptime":at,"speaker":["arabic":"ليلى"]]
    }
    func testDialogueIdentitySurvivesCorrectionGeometryAndOutputSwitch() {
        var box = TwitchOutbox(); box.observe(cue(),enabled:false,now:100)
        var changed = cue(); changed["type"] = "subtitle_update"; changed["x"] = 0.9
        box.observe(changed,enabled:true,now:101); XCTAssertNil(box.pending)
        box.observe(cue("b"),enabled:true,now:101); XCTAssertEqual(box.take(now:101)?.id,"b")
        box.cancelPending(); box.observe(cue("b"),enabled:true,now:102); XCTAssertNil(box.pending)
    }
    func testLatestOnlyExpiresFromObservationNotNetworkReturn() {
        var box = TwitchOutbox(); box.observe(cue("a"),enabled:true,now:100)
        box.observe(cue("b"),enabled:true,now:101); XCTAssertEqual(box.depth,1); XCTAssertEqual(box.pending?.id,"b")
        XCTAssertNil(box.take(now:108)); XCTAssertNil(box.pending)
        box.observe(cue("b"),enabled:true,now:109); XCTAssertNil(box.pending)
    }
    func testRateWindowAndBackoffDropStaleInsteadOfDelaying() {
        var box = TwitchOutbox()
        for n in 0..<20 {
            let t = 100+Double(n)*1.7
            box.observe(cue(String(n),at:t),enabled:true,now:t)
            XCTAssertNotNil(box.take(now:t))
        }
        box.observe(cue("later",at:134),enabled:true,now:134)
        box.backoff(until:200); XCTAssertNil(box.delay(now:134)); XCTAssertNil(box.pending)
    }
    func testNoImmediateSecondMessageAndNoRetryAfterTaking() {
        var box = TwitchOutbox(); box.observe(cue(),enabled:true,now:100); XCTAssertNotNil(box.take(now:100))
        box.observe(cue("b"),enabled:true,now:100); XCTAssertEqual(box.delay(now:100) ?? -1,1.6,accuracy:0.001)
        box.observe(cue(),enabled:true,now:101); XCTAssertEqual(box.pending?.id,"b")
    }
    func testStopStartPreservesAccountRateAndBackoff() {
        var box = TwitchOutbox(); box.observe(cue(),enabled:true,now:100); XCTAssertNotNil(box.take(now:100))
        box.begin(); box.observe(cue("b"),enabled:true,now:100)
        XCTAssertEqual(box.delay(now:100) ?? -1,1.6,accuracy:0.001)
        box.backoff(until:105); box.begin(); box.observe(cue("c"),enabled:true,now:101)
        XCTAssertEqual(box.delay(now:101),4)
    }
    func testSourceGoneClearStopAndReplacementInvalidatePending() {
        var box = TwitchOutbox(); box.observe(cue(),enabled:true,now:100)
        box.observe(["type":"subtitle_source_gone","id":"a"],enabled:true,now:101); XCTAssertNil(box.pending)
        box.observe(cue("b"),enabled:true,now:101)
        box.observe(["type":"subtitle_clear"],enabled:true,now:101); XCTAssertNil(box.pending)
        box.observe(cue("c"),enabled:true,now:101); box.cancelPending(); XCTAssertNil(box.pending)
        box.observe(cue("c"),enabled:true,now:102); XCTAssertNil(box.pending)
    }
    func testOnlyDialogueArabicAndBoundedWholeUnicodeMessages() {
        var message = cue(); message["type"] = "menu_snapshot"
        var box = TwitchOutbox(); box.observe(message,enabled:true,now:100); XCTAssertNil(box.pending)
        message = cue(); message["translated"] = "English only"; XCTAssertNil(TwitchOutbox.format(message))
        message["translated"] = String(repeating:"ع",count:499); XCTAssertNil(TwitchOutbox.format(message))
        message["translated"] = "العربية 👨‍👩‍👧‍👦؟"; XCTAssertTrue(TwitchOutbox.format(message)?.contains("👨‍👩‍👧‍👦") == true)
        message["translated"] = "\u{202E}جديد\n؟"; let formatted = TwitchOutbox.format(message)!
        XCTAssertFalse(formatted.contains("\u{202E}")); XCTAssertEqual(formatted.first,"\u{2067}"); XCTAssertEqual(formatted.last,"\u{2069}")
    }
    func testSessionIdentityLimitFailsClosed() {
        var box = TwitchOutbox()
        for n in 0...4096 { box.observe(cue(String(n)),enabled:false,now:100) }
        XCTAssertTrue(box.exhausted); box.observe(cue("0"),enabled:true,now:101); XCTAssertNil(box.pending)
        box.begin(); box.observe(cue(),enabled:true,now:100); XCTAssertNotNil(box.pending)
    }
    func testFutureAndOldObservationsAreRejected() {
        var box = TwitchOutbox(); box.observe(cue(at:200),enabled:true,now:100); XCTAssertNil(box.pending)
        box.observe(cue("b",at:90),enabled:true,now:100); XCTAssertNil(box.pending)
    }
    func testTwitchHasNoTVOrPhoneRendererAndOldProfilesDecode() throws {
        XCTAssertFalse(DisplayDestination.twitch.phoneEnabled); XCTAssertFalse(DisplayDestination.twitch.tvEnabled)
        XCTAssertTrue(DisplayDestination.both.phoneEnabled); XCTAssertTrue(DisplayDestination.both.tvEnabled)
        let old = GameOptions(); let decoded = try JSONDecoder().decode(GameOptions.self,from:JSONEncoder().encode(old))
        XCTAssertEqual(decoded.destination,.television)
        var noMenus = decoded; noMenus.automaticMenuTranslation = false; noMenus.menusEnabled = true
        XCTAssertFalse(noMenus.usesConfiguredMenus); XCTAssertFalse(noMenus.automaticMenuTranslationEnabled)
    }
}
