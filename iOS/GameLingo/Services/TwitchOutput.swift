import Foundation
import Combine

@MainActor
final class TwitchOutput: ObservableObject {
    struct Credential: Codable { var clientID: String; var access: String; var refresh: String; var userID: String; var login: String }
    @Published var clientID = UserDefaults.standard.string(forKey:"twitch.clientID") ?? ""
    @Published private(set) var status = "Twitch غير مربوط"
    @Published private(set) var account = ""
    @Published private(set) var busy = false
    @Published private(set) var accepted = 0
    @Published private(set) var rejected = 0
    @Published private(set) var uncertain = 0
    private let authorization = TwitchAuthorization()
    private var credential: Credential?
    private var outbox = TwitchOutbox()
    private var sending: Task<Void,Never>?
    private var linking: Task<Void,Never>?
    private var validation: Task<Void,Never>?
    private var generation = UUID()
    private var identityEpoch = UUID()
    private var running = false
    private var enabled = false
    private var validatedAt = -Double.infinity
    private var failures = 0
    private let http: URLSession
    private let now: () -> Double
    private let read: () throws -> Credential?
    private let save: (Credential?) throws -> Void
    init(http: URLSession = .shared, now: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime },
         read: @escaping () throws -> Credential? = { try KeychainStore.read("twitch.oauth.v1").map { try JSONDecoder().decode(Credential.self,from:$0) } },
         save: @escaping (Credential?) throws -> Void = { value in
             if let value { try KeychainStore.write(JSONEncoder().encode(value),account:"twitch.oauth.v1",afterFirstUnlock:true) }
             else { try KeychainStore.deleteChecked("twitch.oauth.v1") }
         }) {
        self.http = http; self.now = now; self.read = read; self.save = save
    }
    var linked: Bool { credential != nil && validatedAt.isFinite }
    var canSendTest: Bool { linked && running && enabled }
    var queueDepth: Int { outbox.depth }
    /// Lazy restoration: choosing TV never starts Twitch traffic.
    func select(_ value: Bool) {
        enabled = value; cancelDelivery()
        if value { restore() }
        else { validation?.cancel(); validation = nil }
    }
    func begin() { cancelDelivery(); outbox.begin(); accepted = 0; rejected = 0; uncertain = 0; running = true; if enabled { restore() } }
    func stop() { running = false; cancelDelivery() }
    func invalidate() { cancelDelivery() }
    func revalidate() { validation?.cancel(); validation = nil; restore() }
    private func cancelDelivery() { generation = UUID(); sending?.cancel(); sending = nil; outbox.cancelPending() }
    func observe(_ message: [String:Any]) {
        outbox.observe(message,enabled:enabled && running && linked,now:now())
        if outbox.exhausted { status = "بلغت الجلسة حد هويات الحوار؛ أوقفها وابدأ جلسة جديدة" }
        drain()
    }
    func connect() {
        guard !busy else { return }
        let id = clientID.trimmingCharacters(in:.whitespacesAndNewlines)
        guard id.range(of:"^[A-Za-z0-9]{10,100}$",options:.regularExpression) != nil else { status = "أدخل Client ID العام لتطبيق Public مسجل في Twitch"; return }
        disconnect(revoke:true)
        clientID = id; UserDefaults.standard.set(id,forKey:"twitch.clientID")
        busy = true; let epoch = identityEpoch
        linking = Task { [weak self] in
            guard let self else { return }
            defer { if self.identityEpoch == epoch { self.busy = false; self.linking = nil } }
            do {
                let (code,verifier) = try await self.authorization.code(clientID:id)
                let token = try await self.form("token",["client_id":id,"grant_type":"authorization_code","code":code,"code_verifier":verifier,"redirect_uri":TwitchAuthorization.redirect])
                guard self.identityEpoch == epoch, !Task.isCancelled else { return }
                guard let access = token["access_token"] as? String, let refresh = token["refresh_token"] as? String else { throw Failure.authorization }
                let candidate = Credential(clientID:id,access:access,refresh:refresh,userID:"",login:"")
                let value = try await self.validate(candidate,epoch:epoch)
                guard self.identityEpoch == epoch, !Task.isCancelled else { return }
                try self.save(value); UserDefaults.standard.set(false,forKey:"twitch.disconnected")
                self.credential = value; self.account = value.login; self.validatedAt = self.now()
                self.status = "مرتبط بالقناة \(value.login)؛ لم يُؤكد العرض على PS5"; self.scheduleValidation()
            } catch { if self.identityEpoch == epoch { self.status = self.describe(error) } }
        }
    }
    func disconnect(revoke: Bool = true) {
        let old = credential ?? (try? read())
        identityEpoch = UUID(); cancelDelivery(); authorization.cancel(); linking?.cancel(); linking = nil; validation?.cancel(); validation = nil
        credential = nil; account = ""; validatedAt = -.infinity; busy = false
        // A local opt-out survives a Keychain deletion error.
        UserDefaults.standard.set(true,forKey:"twitch.disconnected")
        do { try save(nil); status = "أُلغي ربط Twitch محليًا" }
        catch { status = "توقف Twitch محليًا؛ تعذر حذف بيانات Keychain، ألغِ التفويض من إعدادات Twitch أيضًا" }
        if revoke, let old {
            Task { [http] in
                var request = URLRequest(url:URL(string:"https://id.twitch.tv/oauth2/revoke")!)
                request.httpMethod = "POST"; request.timeoutInterval = 10
                request.setValue("application/x-www-form-urlencoded",forHTTPHeaderField:"Content-Type")
                request.httpBody = Self.encoded(["client_id":old.clientID,"token":old.access])
                _ = try? await http.data(for:request)
            }
        }
    }
    private func restore() {
        guard validation == nil, !busy, !UserDefaults.standard.bool(forKey:"twitch.disconnected") else { return }
        let epoch = identityEpoch
        validation = Task { [weak self] in
            guard let self else { return }
            do {
                guard let stored = try self.credential ?? self.read() else { self.validation = nil; return }
                let value = try await self.validate(stored,epoch:epoch)
                guard self.identityEpoch == epoch, !Task.isCancelled else { return }
                try self.save(value); self.credential = value; self.account = value.login; self.validatedAt = self.now()
                self.status = "مرتبط بالقناة \(value.login)؛ لم يُؤكد العرض على PS5"; self.validation = nil; self.scheduleValidation()
            } catch {
                guard self.identityEpoch == epoch, !Task.isCancelled else { return }
                self.validation = nil; self.validatedAt = -.infinity; self.status = self.describe(error)
                if case Failure.authorization = error { self.disconnect(revoke:false); self.status = "انتهى تفويض Twitch؛ أعد الربط" }
                else if self.enabled {
                    self.validation = Task { [weak self] in
                        try? await Task.sleep(nanoseconds:30_000_000_000)
                        guard !Task.isCancelled, let self, self.enabled else { return }
                        self.validation = nil; self.restore()
                    }
                }
            }
        }
    }
    private func scheduleValidation() {
        guard enabled else { return }
        validation?.cancel()
        validation = Task { [weak self] in
            try? await Task.sleep(nanoseconds:3_500_000_000_000)
            guard !Task.isCancelled, let self else { return }
            self.validation = nil; self.restore()
        }
    }
    private func validate(_ stored: Credential, epoch: UUID, refreshing: Bool = true) async throws -> Credential {
        var request = URLRequest(url:URL(string:"https://id.twitch.tv/oauth2/validate")!); request.timeoutInterval = 8
        request.setValue("OAuth "+stored.access,forHTTPHeaderField:"Authorization")
        let (data,response) = try await http.data(for:request)
        guard identityEpoch == epoch, !Task.isCancelled else { throw CancellationError() }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401, refreshing {
            let token = try await form("token",["client_id":stored.clientID,"grant_type":"refresh_token","refresh_token":stored.refresh])
            guard identityEpoch == epoch, !Task.isCancelled else { throw CancellationError() }
            guard let access = token["access_token"] as? String, let refresh = token["refresh_token"] as? String else { throw Failure.authorization }
            var fresh = stored; fresh.access = access; fresh.refresh = refresh
            // Persist rotated refresh credentials before any later request can fail.
            try save(fresh)
            return try await validate(fresh,epoch:epoch,refreshing:false)
        }
        guard code == 200 else { throw code == 401 ? Failure.authorization : Failure.temporary }
        let value = try JSONSerialization.jsonObject(with:data) as? [String:Any] ?? [:]
        guard value["client_id"] as? String == stored.clientID,
              (value["scopes"] as? [String])?.contains("user:write:chat") == true,
              let id = value["user_id"] as? String, !id.isEmpty,
              stored.userID.isEmpty || stored.userID == id,
              let login = value["login"] as? String else { throw Failure.authorization }
        var result = stored; result.userID = id; result.login = login; return result
    }
    private func form(_ path: String,_ fields: [String:String]) async throws -> [String:Any] {
        var request = URLRequest(url:URL(string:"https://id.twitch.tv/oauth2/"+path)!)
        request.httpMethod = "POST"; request.timeoutInterval = 8
        request.setValue("application/x-www-form-urlencoded",forHTTPHeaderField:"Content-Type"); request.httpBody = Self.encoded(fields)
        let (data,response) = try await http.data(for:request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw [400,401,403].contains(code) ? Failure.authorization : Failure.temporary }
        return try JSONSerialization.jsonObject(with:data) as? [String:Any] ?? [:]
    }
    private static func encoded(_ fields: [String:String]) -> Data {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn:"-._~"))
        return Data(fields.sorted{$0.key < $1.key}.map { $0.key+"="+($0.value.addingPercentEncoding(withAllowedCharacters:allowed) ?? "") }.joined(separator:"&").utf8)
    }
    private func drain() {
        guard sending == nil, enabled, running, linked else { return }
        let epoch = generation
        sending = Task { [weak self] in
            guard let self else { return }
            defer { if self.generation == epoch { self.sending = nil } }
            while self.generation == epoch, !Task.isCancelled, self.enabled, self.running {
                guard let delay = self.outbox.delay(now:self.now()) else { return }
                if delay > 0 { try? await Task.sleep(nanoseconds:UInt64(delay*1_000_000_000)) }
                guard self.generation == epoch, !Task.isCancelled else { return }
                // Validate at startup/hourly before posting, even after OS suspension.
                guard self.now()-self.validatedAt < 3600, let stored = self.credential else { self.outbox.cancelPending(); self.validation?.cancel(); self.validation = nil; self.restore(); return }
                guard let item = self.outbox.take(now:self.now()) else { continue }
                var request = URLRequest(url:URL(string:"https://api.twitch.tv/helix/chat/messages")!)
                request.httpMethod = "POST"; request.timeoutInterval = min(5,max(0.1,item.expires-self.now()))
                request.setValue("Bearer "+stored.access,forHTTPHeaderField:"Authorization"); request.setValue(stored.clientID,forHTTPHeaderField:"Client-Id")
                request.setValue("application/json",forHTTPHeaderField:"Content-Type")
                request.httpBody = try? JSONSerialization.data(withJSONObject:["broadcaster_id":stored.userID,"sender_id":stored.userID,"message":item.text])
                do {
                    let (data,response) = try await self.http.data(for:request)
                    guard self.generation == epoch, !Task.isCancelled else { return }
                    guard let response = response as? HTTPURLResponse else { throw Failure.temporary }
                    let code = response.statusCode
                    if code == 401 {
                        self.rejected += 1; self.validatedAt = -.infinity; self.outbox.cancelPending()
                        self.validation?.cancel(); self.validation = nil; self.restore(); self.status = "تفويض Twitch يحتاج تحققًا؛ أُسقط الحوار الحالي"; return
                    }
                    if code == 403 { self.rejected += 1; self.status = "Twitch لا يسمح بالإرسال إلى هذه القناة؛ تحقق من الحظر وقيود الدردشة" }
                    else if code == 429 {
                        self.rejected += 1; self.status = "حد معدل Twitch؛ تُسقط الجمل القديمة"
                        let reset = response.value(forHTTPHeaderField:"Ratelimit-Reset").flatMap(Double.init).map{$0-Date().timeIntervalSince1970}
                        let retry = response.value(forHTTPHeaderField:"Retry-After").flatMap(Double.init)
                        self.outbox.backoff(until:self.now()+max(2,retry ?? reset ?? 30))
                    } else if code >= 500 { throw Failure.temporary }
                    else if code == 200 {
                        let json = try JSONSerialization.jsonObject(with:data) as? [String:Any]
                        let result = (json?["data"] as? [[String:Any]])?.first
                        if result?["is_sent"] as? Bool == true {
                            self.accepted += 1; self.failures = 0; self.status = "قبل Twitch الرسالة؛ الظهور على PS5 غير مؤكد"
                            SessionReportRecorder.shared.event("twitch.accepted",token:SessionReportRecorder.shared.token,fields:["accepted_count":String(self.accepted),"queue_depth":String(self.queueDepth)],every:8)
                        } else {
                            self.rejected += 1
                            let reason = (result?["drop_reason"] as? [String:Any])?["code"] as? String ?? "unknown"
                            self.status = "رفض Twitch الرسالة (\(String(reason.prefix(80))))؛ تحقق من قيود القناة أو AutoMod"
                        }
                    } else { self.rejected += 1; self.status = "رفض Twitch طلب الدردشة (\(code))" }
                } catch {
                    guard self.generation == epoch, !Task.isCancelled else { return }
                    self.uncertain += 1; self.failures = min(5,self.failures+1)
                    self.outbox.backoff(until:self.now()+pow(2,Double(self.failures)))
                    self.status = "تعذر تأكيد إرسال Twitch؛ لن تُعاد الرسالة لتجنب التكرار"
                }
                // No retry after an ambiguous POST: Twitch has no idempotency key.
            }
        }
    }
    private enum Failure: Error { case authorization, temporary }
    private func describe(_ error: Error) -> String {
        if error is CancellationError { return "أُلغي ربط Twitch" }
        if case Failure.authorization = error { return "تعذر التفويض؛ تحقق من Client ID ونوع Public وأعد الربط" }
        return "تعذر اتصال Twitch؛ تحقق من الشبكة وأعد المحاولة"
    }
}
