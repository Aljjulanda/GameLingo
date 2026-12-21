import XCTest
@testable import LingoCore

final class SessionTests: XCTestCase {
    func testSourceProfileCannotRevokeRunningBackgroundOptInOrStopIntent() {
        var policy = SessionPolicy(); policy.start(); let epoch = policy.epoch
        policy.audioMode = .real; policy.audioActive = true
        var current = AdvancedSettings(); current.backgroundAudio = true
        var saved = AdvancedSettings(); saved.backgroundAudio = false; saved.contextCapacity = 9
        for foreground in [true,false,true,false] {
            policy.foreground = foreground
            let selected = policy.profileAdvanced(saved,current:current)
            XCTAssertTrue(selected.backgroundAudio); XCTAssertEqual(selected.contextCapacity,9)
            XCTAssertFalse(saved.backgroundAudio,"Stored per-game preference is unchanged")
            XCTAssertTrue(policy.canRecover); XCTAssertTrue(policy.accepts(epoch))
        }
        policy.interrupted = true; XCTAssertFalse(policy.canRecover)
        policy.interrupted = false; policy.network = false; XCTAssertFalse(policy.canRecover)
        policy.network = true; XCTAssertTrue(policy.canRecover)
        policy.stop()
        XCTAssertFalse(policy.profileAdvanced(saved,current:current).backgroundAudio)
        XCTAssertFalse(policy.canRecover); XCTAssertFalse(policy.accepts(epoch))
    }

    func testSourceProfileDoesNotEnableBackgroundWhenUserOptedOut() {
        var policy = SessionPolicy(); policy.start(); policy.foreground = false
        var saved = AdvancedSettings(); saved.backgroundAudio = true
        XCTAssertFalse(policy.profileAdvanced(saved,current:AdvancedSettings()).backgroundAudio)
        XCTAssertFalse(policy.canExecute)
    }
    func testManualStopDominatesAllRecoveryTriggers() {
        var policy = SessionPolicy(); policy.start(); let old = policy.epoch
        policy.stop(); policy.audioActive = true; policy.foreground = true; policy.network = true
        XCTAssertFalse(policy.canRecover); XCTAssertFalse(policy.accepts(old))
    }
    func testAppSwitchAndLockNeedActiveExperiment() {
        var policy = SessionPolicy(); policy.start(); policy.foreground = false
        XCTAssertFalse(policy.canRecover)
        policy.audioMode = .real; policy.audioActive = true
        XCTAssertTrue(policy.canRecover)
        policy.interrupted = true
        XCTAssertTrue(policy.wanted); XCTAssertFalse(policy.canRecover)
        policy.interrupted = false; XCTAssertTrue(policy.canRecover)
    }
    func testNetworkAndForegroundAreIndependentOfAudio() {
        var policy = SessionPolicy(); policy.start(); policy.network = false
        XCTAssertFalse(policy.canRecover); XCTAssertTrue(policy.wanted)
        policy.network = true; policy.interrupted = true
        XCTAssertTrue(policy.canRecover)
        policy.foreground = false; XCTAssertFalse(policy.canRecover)
    }
    func testLegacyAudioMigrationAndExplicitModePrecedence() throws {
        for (json,expected) in [
            (#"{}"#,BackgroundAudioMode.off),
            (#"{"backgroundAudio":false}"#,.off),
            (#"{"backgroundAudio":true}"#,.real),
            (#"{"backgroundAudio":true,"backgroundAudioMode":"off"}"#,.off),
            (#"{"backgroundAudio":false,"backgroundAudioMode":"silent"}"#,.silent),
            (#"{"backgroundAudio":true,"backgroundAudioMode":"future"}"#,.real)
        ] {
            XCTAssertEqual(try JSONDecoder().decode(AdvancedSettings.self,from:Data(json.utf8)).backgroundAudioMode,expected,json)
        }
    }
    func testAudioModesRoundTripGlobalAndGameSettingsWithoutLosingOtherValues() throws {
        let suite = "dev.gamelingo.audio."+UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName:suite))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { defaults.removePersistentDomain(forName:suite); try? FileManager.default.removeItem(at:root) }
        let store = try GameProfileStore(root:root)
        for mode in BackgroundAudioMode.allCases {
            var settings = AppSettings(); settings.advanced.backgroundAudioMode = mode
            settings.selectedConsoleID = "existing-console"; settings.advanced.terminology = "Wait = انتظر"
            settings.display.set("font_size",.number(31))
            try settings.save(to:defaults)
            let loaded = AppSettings.load(from:defaults)
            XCTAssertEqual(loaded.advanced,settings.advanced)
            XCTAssertEqual(loaded.selectedConsoleID,"existing-console")
            XCTAssertEqual(loaded.display.number("font_size"),31)
            var options = GameOptions(); options.advanced = settings.advanced
            options.automaticMenuTranslation = false; options.destination = .twitch
            try store.ensure(mode.rawValue,title:mode.rawValue)
            try store.update(mode.rawValue,options:options)
            XCTAssertEqual(try GameProfileStore(root:root).profile(mode.rawValue)?.options,options)
        }
    }
    func testAllAudioModesPreserveSessionChoiceAcrossGameAndLibraryScopes() {
        for mode in BackgroundAudioMode.allCases {
            var policy = SessionPolicy(); policy.start(); policy.foreground = false
            policy.audioMode = mode; policy.audioActive = true
            var current = AdvancedSettings(); current.backgroundAudioMode = mode
            for savedMode in BackgroundAudioMode.allCases {
                var saved = AdvancedSettings(); saved.backgroundAudioMode = savedMode; saved.contextCapacity = 9
                let selected = policy.profileAdvanced(saved,current:current)
                XCTAssertEqual(selected.backgroundAudioMode,mode)
                XCTAssertEqual(saved.backgroundAudioMode,savedMode)
                XCTAssertEqual(selected.contextCapacity,9)
                XCTAssertEqual(policy.canRecover,mode != .off)
                policy.interrupted = true; XCTAssertFalse(policy.canRecover); policy.interrupted = false
            }
            policy.stop(); XCTAssertFalse(policy.canRecover)
        }
    }
    func testOnlySilentModeCanPlayWithoutPCMAndNeitherModeBypassesInterruption() {
        XCTAssertFalse(BackgroundAudioMode.off.canPlay(hasPCM:true))
        XCTAssertFalse(BackgroundAudioMode.real.canPlay(hasPCM:false))
        XCTAssertTrue(BackgroundAudioMode.real.canPlay(hasPCM:true))
        XCTAssertTrue(BackgroundAudioMode.silent.canPlay(hasPCM:false))
        XCTAssertEqual(BackgroundAudioMode.allCases.filter(\.receivesRemoteAudio),[.real])
        for mode in [BackgroundAudioMode.real,.silent] {
            var policy = SessionPolicy(); policy.start(); policy.foreground = false; policy.audioMode = mode
            XCTAssertFalse(policy.canExecute)
            policy.audioActive = true; XCTAssertTrue(policy.canExecute)
            policy.interrupted = true; XCTAssertFalse(policy.canExecute)
            policy.interrupted = false; policy.audioActive = false; XCTAssertFalse(policy.canExecute)
            policy.stop(); XCTAssertFalse(policy.canRecover)
        }
    }
    func testRetriesBoundedWithJitterAndOldStartInvalidated() {
        XCTAssertEqual((0...5).map { SessionPolicy.retryDelay($0) },[2,4,8,15,30,30])
        XCTAssertEqual(SessionPolicy.retryDelay(100,jitter:10),31)
        var policy = SessionPolicy(); policy.start(); let old = policy.epoch; policy.stop(); policy.start()
        XCTAssertFalse(policy.accepts(old))
    }
    func testOldSettingsMigrateWithoutLosingConsoleOrStyle() throws {
        let data = Data(#"{"display":{"values":{"font_size":31},"revision":2},"roi":{"x":0.16,"y":0.65,"w":0.68,"h":0.28},"mode":"economy","selectedConsoleID":"existing-ps5","localIP":"192.168.3.179","dimScreen":true}"#.utf8)
        let settings = try JSONDecoder().decode(AppSettings.self,from:data)
        XCTAssertEqual(settings.selectedConsoleID,"existing-ps5"); XCTAssertEqual(settings.display.number("font_size"),31)
        XCTAssertFalse(settings.advanced.backgroundAudio); XCTAssertEqual(settings.advanced.contextCapacity,5)
    }
    func testReconnectDoesNotRepublishStillVisibleOldLine() {
        var tracker = DialogueTracker()
        _ = tracker.observe(text:"Wait here.",box:.dialogue,now:0,frameMilliseconds:0)
        tracker.markInterrupted()
        guard case .unchanged = tracker.observe(text:"Wait here!",box:.dialogue,now:20,frameMilliseconds:20000) else { return XCTFail() }
        _ = tracker.observe(text:"",box:.dialogue,now:21,frameMilliseconds:21000)
        _ = tracker.observe(text:"",box:.dialogue,now:22,frameMilliseconds:22000)
        guard case .dialogue = tracker.observe(text:"Wait here.",box:.dialogue,now:23,frameMilliseconds:23000) else { return XCTFail() }
    }
}
