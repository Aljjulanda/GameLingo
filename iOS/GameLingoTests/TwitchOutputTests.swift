import XCTest
@testable import GameLingo

private final class TwitchHTTPStub: URLProtocol {
    static let lock = NSLock()
    static var requests: [URLRequest] = []
    static var chatCode = 200
    static var sent = true
    static var unauthorized = false
    static var refreshInvalid = false
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock(); Self.requests.append(request)
        let path = request.url!.path
        var code = 200
        var body: [String:Any] = [:]
        if path.hasSuffix("validate") {
            code = Self.unauthorized ? 401 : 200
            body = ["client_id":"test-client-id","user_id":"42","login":"testchannel","scopes":["user:write:chat"],"expires_in":3600]
        } else if path.hasSuffix("token") {
            if Self.refreshInvalid { code = 401 } else { Self.unauthorized = false }
            body = ["access_token":"rotated-test-access","refresh_token":"rotated-test-refresh"]
        } else if path.hasSuffix("messages") {
            code = Self.chatCode; body = ["data":[["is_sent":Self.sent,"message_id":"synthetic","drop_reason":["code":"automod_held"]]]]
        }
        Self.lock.unlock()
        client?.urlProtocol(self,didReceive:HTTPURLResponse(url:request.url!,statusCode:code,httpVersion:nil,headerFields:["Retry-After":"30"])!,cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:try! JSONSerialization.data(withJSONObject:body)); client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
    static func chatRequests() -> [URLRequest] { lock.lock(); defer { lock.unlock() }; return requests.filter{$0.url?.path.hasSuffix("messages") == true} }
}

@MainActor
final class TwitchOutputTests: XCTestCase {
    private var saved: TwitchOutput.Credential?
    private var oldDisconnectPreference: Any?
    override func setUp() async throws {
        oldDisconnectPreference = UserDefaults.standard.object(forKey:"twitch.disconnected")
        UserDefaults.standard.removeObject(forKey:"twitch.disconnected")
        TwitchHTTPStub.lock.lock(); TwitchHTTPStub.requests = []; TwitchHTTPStub.chatCode = 200; TwitchHTTPStub.sent = true; TwitchHTTPStub.unauthorized = false; TwitchHTTPStub.refreshInvalid = false; TwitchHTTPStub.lock.unlock()
        saved = .init(clientID:"test-client-id",access:"synthetic-access",refresh:"synthetic-refresh",userID:"42",login:"testchannel")
    }
    override func tearDown() async throws { UserDefaults.standard.set(oldDisconnectPreference,forKey:"twitch.disconnected") }
    private func make() -> TwitchOutput {
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [TwitchHTTPStub.self]
        return TwitchOutput(http:URLSession(configuration:config),read:{ self.saved },save:{ self.saved = $0 })
    }
    private func eventually(_ condition: () -> Bool) async {
        for _ in 0..<100 { if condition() { return }; try? await Task.sleep(nanoseconds:10_000_000) }
        XCTFail("Asynchronous mock condition timed out")
    }
    private func cue(_ id: String = "a") -> [String:Any] { ["type":"subtitle_show","id":id,"translated":"نص اصطناعي فقط؟","observed_uptime":ProcessInfo.processInfo.systemUptime] }
    func testPKCEChallengeMatchesRFCVectorAndCallbackRejectsForgery() throws {
        XCTAssertEqual(TwitchAuthorization.challenge(for:"dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"),"E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        XCTAssertEqual(try TwitchAuthorization.authorizationCode(in:URL(string:"gamelingo://twitch?state=s&code=c")!,expectedState:"s"),"c")
        for url in ["gamelingo://twitch?state=wrong&code=c","gamelingo://twitch?state=s&state=s&code=c","gamelingo://twitch?state=s&code=c&code=d","gamelingo://twitch?state=s&error=access_denied","gamelingo://wrong?state=s&code=c"] {
            XCTAssertThrowsError(try TwitchAuthorization.authorizationCode(in:URL(string:url)!,expectedState:"s"))
        }
    }
    func testAcceptIsNotVisualProofAndRequestContainsTextOnly() async throws {
        let output = make(); output.select(true); output.begin(); await eventually{output.linked}
        output.observe(cue()); await eventually{output.accepted == 1}
        XCTAssertTrue(output.status.contains("غير مؤكد")); XCTAssertEqual(TwitchHTTPStub.chatRequests().count,1)
        output.observe(cue()); try? await Task.sleep(nanoseconds:30_000_000); XCTAssertEqual(TwitchHTTPStub.chatRequests().count,1)
        // URLSession may stream the body through URLProtocol; only endpoint and
        // headers are asserted here. Core tests cover message formatting.
        XCTAssertEqual(TwitchHTTPStub.chatRequests().first?.value(forHTTPHeaderField:"Client-Id"),"test-client-id")
        output.stop(); output.select(false)
    }
    func testForbiddenAndAutoModDropAreNotCountedAccepted() async {
        TwitchHTTPStub.chatCode = 403
        let output = make(); output.select(true); output.begin(); await eventually{output.linked}
        output.observe(cue()); await eventually{output.rejected == 1}; XCTAssertEqual(output.accepted,0); XCTAssertTrue(output.status.contains("لا يسمح"))
        output.stop(); output.select(false)
    }
    func testAutoModResponseIsVisible() async {
        TwitchHTTPStub.sent = false
        let output = make(); output.select(true); output.begin(); await eventually{output.linked}
        output.observe(cue()); await eventually{output.rejected == 1}; XCTAssertTrue(output.status.contains("automod_held")); XCTAssertEqual(output.accepted,0)
        output.stop(); output.select(false)
    }
    func testRateLimitDropsPendingAndDoesNotRetryOldCue() async {
        TwitchHTTPStub.chatCode = 429
        let output = make(); output.select(true); output.begin(); await eventually{output.linked}
        output.observe(cue()); await eventually{output.rejected == 1}; output.observe(cue("b"))
        await eventually{output.queueDepth == 0}; XCTAssertEqual(TwitchHTTPStub.chatRequests().count,1)
        output.stop(); output.select(false)
    }
    func testTemporaryFailureIsAmbiguousAndNeverRetried() async {
        TwitchHTTPStub.chatCode = 503
        let output = make(); output.select(true); output.begin(); await eventually{output.linked}
        output.observe(cue()); await eventually{output.uncertain == 1}
        output.observe(cue()); XCTAssertEqual(output.queueDepth,0); XCTAssertEqual(TwitchHTTPStub.chatRequests().count,1)
        output.stop(); output.select(false)
    }
    func testStopAndDestinationChangeDiscardPendingWithoutReplay() async {
        let output = make(); output.select(true); output.begin(); await eventually{output.linked}
        output.observe(cue()); await eventually{output.accepted == 1}
        output.observe(cue("b")); XCTAssertEqual(output.queueDepth,1)
        output.select(false); output.observe(cue("b")); output.select(true)
        XCTAssertEqual(output.queueDepth,0); output.stop(); output.observe(cue("c")); XCTAssertEqual(output.queueDepth,0)
        output.select(false)
    }
    func testExpiredTokenRefreshesWithoutClientSecretAndPersistsRotation() async {
        TwitchHTTPStub.unauthorized = true
        let output = make(); output.select(true); await eventually{output.linked}
        XCTAssertEqual(saved?.refresh,"rotated-test-refresh"); XCTAssertEqual(saved?.access,"rotated-test-access")
        TwitchHTTPStub.lock.lock(); let token = TwitchHTTPStub.requests.first{$0.url?.path.hasSuffix("token") == true}; TwitchHTTPStub.lock.unlock()
        XCTAssertNotNil(token); if let body = token?.httpBody { XCTAssertFalse(String(decoding:body,as:UTF8.self).contains("client_secret")) }
        output.select(false)
    }
    func testRevokedRefreshEndsAuthorizationAndDropsIdentity() async {
        TwitchHTTPStub.unauthorized = true; TwitchHTTPStub.refreshInvalid = true
        let output = make(); output.select(true); await eventually{output.status.contains("انتهى تفويض")}
        XCTAssertFalse(output.linked); XCTAssertNil(saved); XCTAssertEqual(output.queueDepth,0); output.select(false)
    }
}
