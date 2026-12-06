import AuthenticationServices
import CryptoKit
import Network
import UIKit

/// PKCE for a Public Twitch client. The registered loopback redirect never
/// leaves the phone; the local response hands control back to ASWebAuthenticationSession.
@MainActor
final class TwitchAuthorization: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let redirect = "http://localhost:53682/callback"
    private var browser: ASWebAuthenticationSession?
    private var listener: NWListener?
    private var connections: [NWConnection] = []
    private var completion: CheckedContinuation<URL,Error>?
    private var deadline: Task<Void,Never>?
    private var expectedState = ""
    private var listenerReady: (() -> Void)?
    private var attempt = UUID()
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).first(where: \.isKeyWindow) ?? ASPresentationAnchor()
    }
    func cancel() { finish(.failure(CancellationError())) }
    func code(clientID: String) async throws -> (String,String) {
        cancel()
        let epoch = attempt
        let verifier = try KeychainStore.random(32).base64EncodedString().replacingOccurrences(of:"+",with:"-").replacingOccurrences(of:"/",with:"_").replacingOccurrences(of:"=",with:"")
        let state = try KeychainStore.random(32).base64EncodedString()
        expectedState = state
        let challenge = Self.challenge(for:verifier)
        var url = URLComponents(string:"https://id.twitch.tv/oauth2/authorize")!
        url.queryItems = ["client_id":clientID,"redirect_uri":Self.redirect,"response_type":"code","scope":"user:write:chat","state":state,"code_challenge":challenge,"code_challenge_method":"S256","force_verify":"true"].map { URLQueryItem(name:$0.key,value:$0.value) }
        let callback = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL,Error>) in
            completion = continuation
            do {
                let parameters = NWParameters.tcp
                parameters.requiredLocalEndpoint = .hostPort(host:"127.0.0.1",port:53682)
                let listener = try NWListener(using:parameters)
                self.listener = listener
                listenerReady = { [weak self] in
                    guard let self, self.attempt == epoch, self.completion != nil else { return }
                    let browser = ASWebAuthenticationSession(url:url.url!,callbackURLScheme:"gamelingo") { [weak self] callback,error in
                        Task { @MainActor in
                            guard let self, self.attempt == epoch else { return }
                            if let callback { self.finish(.success(callback)) }
                            else { self.finish(.failure(error ?? CancellationError())) }
                        }
                    }
                    browser.presentationContextProvider = self; browser.prefersEphemeralWebBrowserSession = true
                    self.browser = browser
                    if !browser.start() { self.finish(.failure(LingoError.invalid("تعذر فتح تسجيل الدخول"))) }
                }
                listener.stateUpdateHandler = { [weak self] state in
                    Task { @MainActor in
                        guard let self, self.attempt == epoch else { return }
                        if case .ready = state { let start = self.listenerReady; self.listenerReady = nil; start?() }
                        if case .failed = state { self.finish(.failure(LingoError.invalid("تعذر فتح رد OAuth المحلي؛ قد يكون المنفذ مستخدمًا"))) }
                    }
                }
                listener.newConnectionHandler = { [weak self] connection in
                    Task { @MainActor in
                        guard let self, self.attempt == epoch else { connection.cancel(); return }
                        self.receive(connection)
                    }
                }
                listener.start(queue:.main)
                deadline = Task { [weak self] in
                    try? await Task.sleep(nanoseconds:180_000_000_000)
                    guard !Task.isCancelled, let self, self.attempt == epoch else { return }
                    self.finish(.failure(LingoError.invalid("انتهت مهلة ربط Twitch؛ أعد المحاولة")))
                }
            } catch { finish(.failure(LingoError.invalid("تعذر إعداد تسجيل الدخول المحلي"))) }
        }
        return (try Self.authorizationCode(in:callback,expectedState:state),verifier)
    }
    static func challenge(for verifier: String) -> String {
        Data(SHA256.hash(data:Data(verifier.utf8))).base64EncodedString().replacingOccurrences(of:"+",with:"-").replacingOccurrences(of:"/",with:"_").replacingOccurrences(of:"=",with:"")
    }
    static func authorizationCode(in callback: URL, expectedState state: String) throws -> String {
        let values = URLComponents(url:callback,resolvingAgainstBaseURL:false)?.queryItems ?? []
        guard callback.scheme == "gamelingo", callback.host == "twitch",
              values.filter({$0.name == "state"}).count == 1,
              values.first(where:{$0.name == "state"})?.value == state,
              !values.contains(where:{$0.name == "error"}), values.filter({$0.name == "code"}).count == 1,
              let code = values.first(where:{$0.name == "code"})?.value, !code.isEmpty else { throw LingoError.invalid("أُلغي الربط أو لم يطابق رد Twitch طلب الدخول") }
        return code
    }
    private func receive(_ connection: NWConnection) {
        guard completion != nil, connections.count < 4 else { connection.cancel(); return }
        connections.append(connection); connection.start(queue:.main)
        read(connection,buffer:Data())
    }
    private func read(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength:1,maximumLength:4096) { [weak self] data,_,complete,error in
            Task { @MainActor in
                guard let self, self.completion != nil else { connection.cancel(); return }
                var bytes = buffer; bytes.append(data ?? Data())
                guard bytes.count <= 8192, error == nil else { connection.cancel(); return }
                guard let request = String(data:bytes,encoding:.utf8), request.contains("\r\n\r\n") else {
                    if complete { connection.cancel() } else { self.read(connection,buffer:bytes) }; return
                }
                let parts = request.components(separatedBy:"\r\n")[0].split(separator:" ")
                guard parts.count == 3, parts[0] == "GET",
                      let url = URLComponents(string:"http://localhost"+String(parts[1])), url.path == "/callback",
                      url.queryItems?.filter({$0.name == "state"}).count == 1,
                      url.queryItems?.first(where:{$0.name == "state"})?.value == self.expectedState else { connection.cancel(); return }
                var redirect = URLComponents(string:"gamelingo://twitch")!; redirect.queryItems = url.queryItems
                let response = "HTTP/1.1 302 Found\r\nLocation: \(redirect.url!.absoluteString)\r\nCache-Control: no-store\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                connection.send(content:Data(response.utf8),completion:.contentProcessed { _ in connection.cancel() })
            }
        }
    }
    private func finish(_ result: Result<URL,Error>) {
        attempt = UUID()
        let callback = completion; completion = nil
        listener?.cancel(); listener = nil; listenerReady = nil
        connections.forEach{$0.cancel()}; connections = []
        deadline?.cancel(); deadline = nil; browser?.cancel(); browser = nil
        callback?.resume(with:result)
    }
}
