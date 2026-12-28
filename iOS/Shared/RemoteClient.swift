import Foundation
import WatchProtocol

enum RemoteError: LocalizedError, Equatable {
    /// 401: the Mac no longer knows this phone. Go back to pairing.
    case unauthorized
    /// No candidate host answered (Tailscale off, Mac asleep, wrong address).
    case unreachable(String)
    /// The bridge answered with an error body (`WireError`) or an unexpected status.
    case server(status: Int, message: String)
    case badResponse(String)

    var errorDescription: String? {
        switch self {
        case .unauthorized: "This iPhone isn't paired with the Mac any more."
        // The relay's own explanation already starts "Your Mac is asleep since …".
        case .unreachable(let why): why.hasPrefix("Your Mac") ? why : "Couldn't reach your Mac. \(why)"
        case .server(_, let message): message
        case .badResponse(let why): "Unexpected answer from the Mac: \(why)"
        }
    }
}

/// A file or folder of the Mac, as it answered.
enum ViewedFile: Sendable {
    case file(path: String, data: Data)
    case folder(FolderListing)
}

/// REST + WebSocket access to the bridge. Tries the paired hosts in order and sticks to the first one
/// that answers until a request to it fails at the transport level.
actor RemoteClient {
    enum Path: Sendable { case direct, relay }
    /// One way to the Mac: a direct host (LAN, Tailscale) or the relay.
    enum Candidate: Sendable {
        case direct(URL), relay(RelayInfo)

        /// "relay" / "direct 100.64.0.2:7433", for the connection log.
        var label: String {
            switch self {
            case .relay: "relay"
            case .direct(let u): "direct \(u.host() ?? u.absoluteString):\(u.port ?? 7433)"
            }
        }

        var path: Path {
            switch self { case .direct: .direct; case .relay: .relay }
        }
    }

    private(set) var credentials: Credentials
    private var base: URL?
    /// Which way the current base reaches the Mac.
    private(set) var path: Path?
    /// What the relay said when it last turned this Mac's stream away because the Mac isn't connected to it ("asleep
    /// since 23:13"); cleared once a way to the Mac answers.
    private(set) var lastOffline: RelayOffline?
    private let session: URLSession
    /// For `/v1/live` sockets: they stay open for the whole foreground session (the handshake has its own timeout).
    private let liveSession: URLSession
    /// For uploads: up to 20 MB through the relay takes longer than the 12 s other requests get.
    private let uploadSession = RemoteClient.makeSession(timeout: 60, resource: 600)

    init(credentials: Credentials) {
        self.credentials = credentials
        self.session = Self.makeSession()
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 300
        cfg.timeoutIntervalForResource = 7 * 24 * 3600
        cfg.waitsForConnectivity = false
        self.liveSession = URLSession(configuration: cfg)
    }

    static func makeSession(timeout: TimeInterval = 12, resource: TimeInterval = 60) -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = timeout
        cfg.timeoutIntervalForResource = resource
        cfg.waitsForConnectivity = false
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: cfg)
    }

    static func baseURL(host: String, port: Int) -> URL? {
        let h = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host   // bare IPv6
        return URL(string: "http://\(h):\(port)")
    }

    // MARK: Pairing

    /// Redeems a pairing code against the first host that answers. A wrong code stops at once (it counts
    /// against the Mac's attempt limit); only transport failures move on to the next host.
    static func pair(hosts: [String], port: Int, code: String, deviceName: String,
                     relay: RelayInfo? = nil) async throws -> Credentials {
        let urls = hosts.compactMap { baseURL(host: $0.trimmingCharacters(in: .whitespaces), port: port) }
        guard !urls.isEmpty || relay != nil else { throw RemoteError.unreachable("No address to try.") }
        let session = makeSession(timeout: 6)
        let body = try WireCoder.encoder.encode(PairRequest(code: code, deviceName: deviceName))
        var lastError: Error = RemoteError.unreachable("")
        // The relay first (index 0) when the QR has one, then the direct hosts.
        let offset = relay == nil ? 0 : 1
        for n in 0..<(urls.count + offset) {
            let viaRelay = n < offset
            let i = n - offset
            let url: URL
            if viaRelay, let relay {
                do { url = try await RelayProxy.proxy(for: relay).baseURL() } catch {
                    lastError = RemoteError.unreachable(error.localizedDescription); continue
                }
            } else {
                url = urls[i]
            }
            var req = URLRequest(url: url.appending(path: "pair"))
            if viaRelay { req.timeoutInterval = 15 }
            req.httpMethod = "POST"
            req.httpBody = body
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.identify()
            do {
                let (data, resp) = try await session.data(for: req)
                let r: PairResponse = try decode(data, resp)
                var ordered = urls
                if !viaRelay { ordered.insert(ordered.remove(at: i), at: 0) }
                return Credentials(baseURLs: ordered, token: r.token, deviceId: r.deviceId, macName: r.macName,
                                   relay: relay, macId: r.macId)
            } catch let e as RemoteError {
                throw e
            } catch {
                lastError = RemoteError.unreachable(viaRelay ? relay.flatMap { RelayProxy.proxy(for: $0).lastError } ?? error.localizedDescription
                                                             : error.localizedDescription)
            }
        }
        throw lastError
    }

    // MARK: Reads

    func status() async throws -> BridgeStatus { try await get("v1/status") }
    func snapshot() async throws -> Snapshot { try await get("v1/snapshot") }

    /// The page before `older` (nil = the newest). Asks by cursor (an empty one for the newest page), which
    /// newer Macs answer from the end of the transcript; older Macs ignore it and answer by index (`before`).
    func messages(chatId: String, older: OlderCursor?, limit: Int = 50) async throws -> MessagesPage {
        var q = [URLQueryItem(name: "limit", value: String(limit))]
        switch older {
        case .token(let c): q.append(URLQueryItem(name: "cursor", value: c))
        case .index(let i): q.append(URLQueryItem(name: "before", value: String(i)))
        case nil: q.append(URLQueryItem(name: "cursor", value: ""))
        }
        return try await get("v1/chats/\(chatId)/messages", query: q)
    }

    /// A page of one sub-agent's transcript, read-only (`agent`: the chat's Agent tool_use id or the sub-agent's id).
    /// `cursor` nil = the newest page. Macs without sub-agent support answer 404 "Not found".
    func agentMessages(chatId: String, agent: String, cursor: String?, limit: Int = 100) async throws -> MessagesPage {
        try await get("v1/chats/\(chatId)/agents/\(agent)/messages",
                      query: [URLQueryItem(name: "limit", value: String(limit)), URLQueryItem(name: "cursor", value: cursor ?? "")])
    }

    /// A file or folder a chat names. On the upload session: a big file over the relay takes a while.
    func file(chatId: String, path: String, base folder: String?) async throws -> ViewedFile {
        let base = try await resolveBase()
        var url = base.appending(path: "v1/chats/\(chatId)/file")
        // "+" is legal in a query, but some parsers read it as a space.
        func q(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: Self.headerSafe) ?? s }
        var c = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        c.percentEncodedQuery = "path=" + q(path) + (folder.map { "&base=" + q($0) } ?? "")
        url = c.url!
        var req = URLRequest(url: url)
        req.setValue("Bearer \(credentials.token)", forHTTPHeaderField: "Authorization")
        req.identify()
        let data: Data, resp: URLResponse
        do {
            (data, resp) = try await uploadSession.data(for: req)
        } catch {
            if Task.isCancelled { throw CancellationError() }
            self.base = nil
            self.path = nil
            throw RemoteError.unreachable(error.localizedDescription)
        }
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200,
              http.value(forHTTPHeaderField: FileView.Header.kind) == "file" else {
            return .folder(try Self.decode(data, resp))   // a folder, or throws the Mac's reason
        }
        return .file(path: http.value(forHTTPHeaderField: FileView.Header.path)?.removingPercentEncoding ?? path, data: data)
    }

    func folders(profileId: String) async throws -> [FolderSuggestion] {
        try await get("v1/folders", query: [URLQueryItem(name: "profile", value: profileId)])
    }

    /// Whether a typed folder exists and is trusted. Older Macs answer 404.
    func checkFolder(_ path: String) async throws -> FolderCheck {
        try await get("v1/folders/check", query: [URLQueryItem(name: "path", value: path)])
    }

    func usage(profileId: String) async throws -> [UsageSample] {
        try await get("v1/accounts/\(profileId)/usage")
    }

    // MARK: Writes

    func register(_ r: DeviceRegistration) async throws -> BridgeStatus {
        var r = r
        r.pushKey = PhonePushKey.loadOrCreate()   // what the Mac seals its pushes with
        return try await send("POST", "v1/devices", body: try WireCoder.encoder.encode(r))
    }

    func unpair() async throws {
        let _: Empty = try await send("DELETE", "v1/devices/self", body: nil)
    }

    /// Posts a command; 202 → the job as the bridge knows it now (resending the same command re-reads it).
    func perform(_ c: RemoteCommand) async throws -> Job {
        try await perform(path: c.path, body: c.body)
    }

    /// A command by path and body (an outbox entry's `LiveCommand`, sent over REST to a Mac without `/v1/live`).
    func perform(path: String, body: Data) async throws -> Job {
        let a: Accepted = try await send("POST", path, body: body)
        return a.job
    }

    /// The composer's unsent text for a chat; empty clears it. Older Macs answer 404.
    func setDraft(chatId: String, text: String) async throws {
        let seg = chatId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? chatId
        let _: Empty = try await send("POST", "/v1/chats/\(seg)/draft", body: try WireCoder.encoder.encode(DraftBody(text: text)))
    }

    /// Sends one file for a new chat (`POST /v1/uploads`, the raw bytes); its id goes in `NewChatBody.attachments`.
    /// Only to Macs whose `NewChatSupport` has `attachmentMaxBytes`.
    func upload(_ data: Data, filename: String, contentType: String) async throws -> UploadResponse {
        let base = try await resolveBase()
        var req = URLRequest(url: base.appending(path: "v1/uploads"))
        req.httpMethod = "POST"
        req.setValue("Bearer \(credentials.token)", forHTTPHeaderField: "Authorization")
        req.setValue(contentType, forHTTPHeaderField: "Content-Type")
        // Headers are ASCII: the name goes percent-encoded, the Mac decodes it.
        req.setValue(filename.addingPercentEncoding(withAllowedCharacters: Self.headerSafe) ?? "file",
                     forHTTPHeaderField: NewChatAttachments.Header.filename)
        req.identify()
        do {
            let (body, resp) = try await uploadSession.upload(for: req, from: data)
            return try Self.decode(body, resp)
        } catch let e as RemoteError {
            throw e
        } catch {
            self.base = nil
            self.path = nil
            throw RemoteError.unreachable(error.localizedDescription)
        }
    }

    private static let headerSafe = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    // MARK: Stream

    func openStream() async throws -> StreamSocket {
        let base = try await resolveBase()
        var comps = URLComponents(url: base.appending(path: "v1/stream"), resolvingAgainstBaseURL: false)!
        comps.scheme = "ws"
        var req = URLRequest(url: comps.url!)
        req.setValue("Bearer \(credentials.token)", forHTTPHeaderField: "Authorization")
        req.identify()
        req.timeoutInterval = 15
        return StreamSocket(task: session.webSocketTask(with: req))
    }

    // MARK: Live (protocol 5)

    /// The ways to try for `/v1/live`, in order: the user's route setting, then (auto) direct first on Wi-Fi and the
    /// relay first on cellular. Tried in parallel, staggered (`Race`); no status probe first.
    func liveCandidates(network: LiveRoutes.Network) -> [Candidate] {
        let mode: LiveRoutes.Mode = switch credentials.via ?? .preferred {
        case .relay: .relayOnly
        case .auto: .auto
        case .direct: .directOnly
        }
        return LiveRoutes.order(direct: credentials.baseURLs.map(Candidate.direct), relay: credentials.relay.map(Candidate.relay),
                                mode: mode, network: network)
    }

    /// Opens `/v1/live` on one route. Through the relay this is one relay stream for the whole session.
    func liveSocket(_ c: Candidate) async throws -> LiveSocket {
        let base: URL
        switch c {
        case .direct(let u): base = u
        case .relay(let info): base = try await RelayProxy.proxy(for: info).baseURL()
        }
        var comps = URLComponents(url: base.appending(path: "v1/live"), resolvingAgainstBaseURL: false)!
        comps.scheme = "ws"
        var req = URLRequest(url: comps.url!)
        req.setValue("Bearer \(credentials.token)", forHTTPHeaderField: "Authorization")
        req.identify()
        req.timeoutInterval = c.path == .relay ? 15 : 6
        return LiveSocket(task: liveSession.webSocketTask(with: req))
    }

    /// The route whose socket won: REST calls (older pages of a transcript, folders, usage) go the same way.
    func adopt(_ c: Candidate) async {
        switch c {
        case .direct(let u): base = u
        case .relay(let info): base = try? await RelayProxy.proxy(for: info).baseURL()
        }
        lastOffline = nil
        remember(c)
    }

    /// Why a route failed, for the log; a relay that said the Mac isn't connected sets `lastOffline`.
    func describeFailure(_ c: Candidate, _ error: Error) -> String {
        guard case .relay(let info) = c else { return error.localizedDescription }
        let proxy = RelayProxy.proxy(for: info)
        if let o = proxy.lastOffline { lastOffline = o }
        let why = proxy.lastError ?? error.localizedDescription
        return proxy.lastReason.map { "\($0) · \(why)" } ?? why
    }

    /// Called when the stream failed at the transport level, so the next attempt re-probes the hosts (and redials
    /// this Mac's relay room).
    func forgetBase() {
        base = nil
        path = nil
        if let relay = credentials.relay { RelayProxy.proxy(for: relay).reset() }
    }

    // MARK: Plumbing

    private struct Empty: Decodable {}

    private func get<T: Decodable>(_ path: String, query: [URLQueryItem] = []) async throws -> T {
        try await send("GET", path, query: query, body: nil)
    }

    private func send<T: Decodable>(_ method: String, _ path: String, query: [URLQueryItem] = [],
                                    body: Data?) async throws -> T {
        let base = try await resolveBase()
        // Command paths arrive already percent-encoded ("/v1/..."); read paths are plain segments.
        var url = path.hasPrefix("/") ? URL(string: base.absoluteString + path)! : base.appending(path: path)
        if !query.isEmpty { url.append(queryItems: query) }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("Bearer \(credentials.token)", forHTTPHeaderField: "Authorization")
        req.identify()
        if let body {
            req.httpBody = body
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        do {
            let (data, resp) = try await session.data(for: req)
            return try Self.decode(data, resp)
        } catch let e as RemoteError {
            throw e
        } catch {
            self.base = nil
            self.path = nil
            throw RemoteError.unreachable(error.localizedDescription)
        }
    }

    /// The first candidate that answers `GET /v1/status` (any HTTP answer counts, even 401).
    private func resolveBase() async throws -> URL {
        if let base { return base }
        let probe = Self.makeSession(timeout: 4)
        var why = ""
        /// The relay said the Mac isn't connected to it ("asleep since 23:13"): the best answer, even if a direct
        /// host fails after it.
        var offline: String?
        var offlineInfo: RelayOffline?
        let log = ConnectionLog.shared, mac = credentials.displayName
        for candidate in candidates() {
            let url: URL
            var req: URLRequest
            switch candidate {
            case .direct(let u):
                url = u
                req = URLRequest(url: u.appending(path: "v1/status"))
            case .relay(let info):
                do { url = try await RelayProxy.proxy(for: info).baseURL() } catch {
                    why = error.localizedDescription
                    log.add("relay: local listener failed", mac: mac, detail: why, kind: .fail)
                    continue
                }
                req = URLRequest(url: url.appending(path: "v1/status"))
                req.timeoutInterval = 15   // TLS to the relay, then the Mac's answer
            }
            req.setValue("Bearer \(credentials.token)", forHTTPHeaderField: "Authorization")
            req.identify()
            do {
                let (_, resp) = try await probe.data(for: req)
                if (resp as? HTTPURLResponse)?.statusCode == 401 {
                    log.add("\(candidate.label): this iPhone is no longer paired", mac: mac, kind: .fail)
                    throw RemoteError.unauthorized
                }
                base = url
                lastOffline = nil
                remember(candidate)
                log.add("\(candidate.label): answered", mac: mac, kind: .ok)
                return url
            } catch let e as RemoteError {
                throw e
            } catch {
                if case .relay(let info) = candidate {
                    let proxy = RelayProxy.proxy(for: info)
                    why = proxy.lastError ?? error.localizedDescription
                    if let o = proxy.lastOffline { offline = why; offlineInfo = o }
                    log.add("relay: no answer", mac: mac, detail: proxy.lastReason.map { "\($0) · \(why)" } ?? why, kind: .fail)
                } else {
                    why = error.localizedDescription
                    log.add("\(candidate.label): no answer", mac: mac, detail: why, kind: .fail)
                }
            }
        }
        lastOffline = offlineInfo
        throw RemoteError.unreachable(offline ?? (why.isEmpty ? "No address to try." : why))
    }

    /// The ways to try, in order, for the chosen mode.
    private func candidates() -> [Candidate] {
        let direct = credentials.baseURLs.map(Candidate.direct)
        guard let relay = credentials.relay else { return direct }
        switch credentials.via ?? .preferred {
        case .direct: return direct
        case .relay: return [.relay(relay)]
        case .auto: return [.relay(relay)] + direct
        }
    }

    private func remember(_ c: Candidate) {
        switch c {
        case .direct(let url):
            path = .direct
            promote(url)
        case .relay:
            path = .relay
        }
    }

    /// Remember the working host first so the next launch tries it before the others.
    private func promote(_ url: URL) {
        guard let i = credentials.baseURLs.firstIndex(of: url), i != 0 else { return }
        credentials.baseURLs.insert(credentials.baseURLs.remove(at: i), at: 0)
        // Only the host order: the stored pairing may have changed since this client was made (renamed, route).
        if var stored = Keychain.load(key: credentials.key) {
            stored.baseURLs = credentials.baseURLs
            Keychain.save(stored)
        }
    }

    private static func decode<T: Decodable>(_ data: Data, _ resp: URLResponse) throws -> T {
        guard let http = resp as? HTTPURLResponse else { throw RemoteError.badResponse("not HTTP") }
        switch http.statusCode {
        case 200..<300:
            if T.self == Empty.self || data.isEmpty, let e = Empty() as? T { return e }
            do { return try WireCoder.decoder.decode(T.self, from: data) } catch {
                throw RemoteError.badResponse(String(describing: error))
            }
        case 401:
            throw RemoteError.unauthorized
        default:
            let msg = (try? WireCoder.decoder.decode(WireError.self, from: data))?.error
                ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
            throw RemoteError.server(status: http.statusCode, message: msg)
        }
    }
}

extension ClientInfo {
    /// This build, as the Mac's paired devices list shows it.
    static let thisApp = ClientInfo(appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                                    build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String)
}

extension URLRequest {
    /// Tells the Mac which app version and protocol is asking (older Macs ignore the headers).
    mutating func identify() {
        for (k, v) in ClientInfo.thisApp.headers { setValue(v, forHTTPHeaderField: k) }
    }
}

/// One `/v1/stream` connection.
final class StreamSocket: @unchecked Sendable {
    private let task: URLSessionWebSocketTask

    init(task: URLSessionWebSocketTask) {
        self.task = task
        task.maximumMessageSize = 16 << 20
        task.resume()
    }

    func receive() async throws -> WSServerMessage {
        do {
            while true {
                let msg = try await task.receive()
                let data: Data
                switch msg {
                case .string(let s): data = Data(s.utf8)
                case .data(let d): data = d
                @unknown default: continue
                }
                // Unknown message types from a newer Mac are skipped rather than dropping the stream.
                if let m = try? WireCoder.decoder.decode(WSServerMessage.self, from: data) { return m }
            }
        } catch {
            if (task.response as? HTTPURLResponse)?.statusCode == 401 { throw RemoteError.unauthorized }
            throw RemoteError.unreachable(error.localizedDescription)
        }
    }

    func send(_ m: WSClientMessage) async throws {
        let data = try WireCoder.encoder.encode(m)
        try await task.send(.string(String(decoding: data, as: UTF8.self)))
    }

    func close() {
        task.cancel(with: .goingAway, reason: nil)
    }

    /// "closed 1001 · reason" once the server closed the socket, for the connection log.
    var closeInfo: String? {
        guard task.closeCode != .invalid else { return nil }
        let reason = task.closeReason.map { String(decoding: $0, as: UTF8.self) } ?? ""
        return "closed \(task.closeCode.rawValue)" + (reason.isEmpty ? "" : " · \(reason)")
    }
}
