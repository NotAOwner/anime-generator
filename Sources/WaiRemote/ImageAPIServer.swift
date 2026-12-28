import Foundation
import Network

// An HTTP image API for other programs on the network (Open WebUI, MLX-Serve, scripts):
//
//   GET  /v1/models                  OpenAI-style model list (the installed presets)
//   POST /v1/images/generations      OpenAI Images API: {prompt, model?, n?, size?, response_format?} plus
//                                    optional negative_prompt, steps, cfg_scale, seed
//   POST /mcp                        MCP (Streamable HTTP, JSON responses): tools generate_image, list_image_models
//   GET  /images/<id>.png            a recent image (unguessable id, kept in memory)
//
// Like the WebSocket generator it accepts only local-network and Tailscale addresses, and every route but
// /images needs the API key (`Authorization: Bearer <key>`, or `?key=<key>` for clients that can't set headers).

public struct ImageAPIRequest: Sendable {
    public var prompt: String
    public var negative: String?
    public var model: String?
    public var width: Int?
    public var height: Int?
    public var steps: Int?
    public var cfg: Double?
    public var seed: Int64?
}

public struct ImageAPIModel: Sendable {
    public var id: String
    public var name: String
    public var isDefault: Bool
    public var width: Int
    public var height: Int
    public init(id: String, name: String, isDefault: Bool, width: Int, height: Int) {
        (self.id, self.name, self.isDefault, self.width, self.height) = (id, name, isDefault, width, height)
    }
}

public struct ImageAPIResult: Sendable {
    public var png: Data
    public var model: String
    public var seed: Int64
    public var width: Int
    public var height: Int
    public var positive: String
    public var seconds: Double
    public init(png: Data, model: String, seed: Int64, width: Int, height: Int, positive: String, seconds: Double) {
        (self.png, self.model, self.seed, self.width, self.height, self.positive, self.seconds) =
            (png, model, seed, width, height, positive, seconds)
    }
}

/// What the API server needs from the app.
public protocol ImageAPIHandler: AnyObject, Sendable {
    func apiModels() async -> [ImageAPIModel]
    /// Runs one image through the app's queue. Cancelling the task cancels the job.
    func apiGenerate(_ request: ImageAPIRequest, client: String) async throws -> ImageAPIResult
}

public final class ImageAPIServer: @unchecked Sendable {
    public static let defaultPort: UInt16 = 47861
    public let port: UInt16
    public let apiKey: String
    private weak var handler: ImageAPIHandler?
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "mlxgen.api.server")
    public var onStatus: (@Sendable (String) -> Void)?
    /// a client started / finished an image (name, running)
    public var onActivity: (@Sendable (String, Bool) -> Void)?
    private let images = RecentImages()

    public init(handler: ImageAPIHandler, apiKey: String, port: UInt16 = ImageAPIServer.defaultPort) {
        self.handler = handler
        self.apiKey = apiKey
        self.port = port
    }

    public func start() throws {
        guard let p = NWEndpoint.Port(rawValue: port) else { throw RemoteError.invalid("port") }
        let l = try NWListener(using: .tcp, on: p)
        l.newConnectionHandler = { [weak self] c in self?.accept(c) }
        l.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready: self?.onStatus?("listening")
            case .failed(let e): self?.onStatus?("failed: \(e.localizedDescription)")
            default: break
            }
        }
        l.start(queue: queue)
        listener = l
    }

    public func stop() {
        listener?.cancel()
        listener = nil
    }

    /// A new random API key ("mlxgen-" + 32 hex characters).
    public static func newKey() -> String {
        var g = SystemRandomNumberGenerator()
        return "mlxgen-" + (0 ..< 16).map { _ in String(format: "%02x", UInt8.random(in: 0 ... 255, using: &g)) }.joined()
    }

    private let debug = ProcessInfo.processInfo.environment["MLXGEN_REMOTE_DEBUG"] != nil
    private func log(_ s: String) { if debug { FileHandle.standardError.write(Data("[api] \(s)\n".utf8)) } }

    private func accept(_ c: NWConnection) {
        guard RemoteServer.allowed(c.endpoint) else {
            log("refused \(c.endpoint)")
            c.cancel()
            return
        }
        let conn = HTTPConnection(c, queue: queue)
        Task { await self.serve(conn) }
    }

    // MARK: routing

    private func serve(_ conn: HTTPConnection) async {
        defer { conn.close() }
        guard let req = await conn.readRequest() else { return }
        log("\(req.method) \(req.path) from \(conn.peer)")
        let response = await route(req, conn)
        await conn.send(response)
    }

    private func route(_ req: HTTPRequest, _ conn: HTTPConnection) async -> HTTPResponse {
        if req.method == "OPTIONS" { return HTTPResponse(status: 204) }
        if req.method == "GET", req.path.hasPrefix("/images/") {
            let id = String(req.path.dropFirst("/images/".count).replacingOccurrences(of: ".png", with: ""))
            guard let png = images.get(id) else { return .json(404, ["error": ["message": "no such image"]]) }
            return HTTPResponse(status: 200, contentType: "image/png", body: png)
        }
        if req.method == "GET", req.path == "/" || req.path == "/health" {
            return .json(200, ["name": "Anime Generator image API", "openai": "/v1", "mcp": "/mcp"])
        }
        guard authorized(req) else {
            try? await Task.sleep(nanoseconds: 1_000_000_000)   // slows down guessing
            return .json(401, ["error": ["message": "Missing or wrong API key (Authorization: Bearer <key>)",
                                         "type": "invalid_request_error"]])
        }
        guard let handler else { return .json(503, ["error": ["message": "Anime Generator is closing"]]) }
        switch (req.method, req.path) {
        case ("GET", "/v1/models"), ("GET", "/models"):
            let models = await handler.apiModels()
            return .json(200, ["object": "list", "data": models.map {
                ["id": $0.id, "object": "model", "owned_by": "anime-generator", "name": $0.name] as [String: Any]
            }])
        case ("POST", "/v1/images/generations"), ("POST", "/images/generations"):
            return await openAIGenerate(req, conn, handler)
        case ("POST", "/mcp"):
            return await mcp(req, conn, handler)
        case ("GET", "/mcp"), ("DELETE", "/mcp"):
            return HTTPResponse(status: 405, headers: ["Allow": "POST"])
        default:
            return .json(404, ["error": ["message": "Unknown route \(req.method) \(req.path)"]])
        }
    }

    private func authorized(_ req: HTTPRequest) -> Bool {
        var given = req.query["key"] ?? ""
        if let auth = req.headers["authorization"], auth.lowercased().hasPrefix("bearer ") {
            given = String(auth.dropFirst(7)).trimmingCharacters(in: .whitespaces)
        } else if let k = req.headers["x-api-key"] {
            given = k
        }
        return RemoteServer.same(given, apiKey) && !apiKey.isEmpty
    }

    /// Runs one image, cancelling it if the client hangs up first.
    private func generate(_ r: ImageAPIRequest, _ conn: HTTPConnection, _ handler: ImageAPIHandler) async throws -> (ImageAPIResult, String) {
        let client = "API client \(conn.peer)"
        onActivity?(client, true)
        defer { onActivity?(client, false) }
        let task = Task { try await handler.apiGenerate(r, client: client) }
        conn.onPeerClosed { task.cancel() }
        let result = try await task.value
        let id = UUID().uuidString.lowercased()
        images.put(result.png, id: id)
        return (result, id)
    }

    // MARK: OpenAI Images API

    private func openAIGenerate(_ req: HTTPRequest, _ conn: HTTPConnection, _ handler: ImageAPIHandler) async -> HTTPResponse {
        guard let body = try? JSONSerialization.jsonObject(with: req.body) as? [String: Any],
            let prompt = body["prompt"] as? String, !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return .json(400, ["error": ["message": "JSON body with a \"prompt\" is required", "type": "invalid_request_error"]]) }
        var r = ImageAPIRequest(prompt: prompt)
        r.model = body["model"] as? String
        r.negative = body["negative_prompt"] as? String
        if let size = body["size"] as? String, let (w, h) = Self.parseSize(size) { (r.width, r.height) = (w, h) }
        r.steps = Self.int(body["steps"])
        r.cfg = Self.double(body["cfg_scale"] ?? body["guidance_scale"])
        r.seed = Self.int(body["seed"]).map(Int64.init)
        let n = min(max(Self.int(body["n"]) ?? 1, 1), 4)
        let asURL = (body["response_format"] as? String) == "url"
        var data: [[String: Any]] = []
        do {
            for i in 0 ..< n {
                var ri = r
                if let s = r.seed { ri.seed = s + Int64(i) }
                let (result, id) = try await generate(ri, conn, handler)
                var item: [String: Any] = ["revised_prompt": result.positive]
                if asURL {
                    item["url"] = "http://\(req.headers["host"] ?? "localhost:\(port)")/images/\(id).png"
                } else {
                    item["b64_json"] = result.png.base64EncodedString()
                }
                data.append(item)
            }
        } catch {
            return .json(Self.status(error), ["error": ["message": Self.message(error), "type": "server_error"]])
        }
        return .json(200, ["created": Int(Date().timeIntervalSince1970), "data": data])
    }

    static func parseSize(_ s: String) -> (Int, Int)? {
        let parts = s.lowercased().split(separator: "x").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        return parts.count == 2 ? (parts[0], parts[1]) : nil   // "auto" -> the model's size
    }

    static func int(_ v: Any?) -> Int? {
        if let i = v as? Int { return i }
        if let d = v as? Double { return Int(d) }
        if let s = v as? String { return Int(s) }
        return nil
    }

    static func double(_ v: Any?) -> Double? {
        if let d = v as? Double { return d }
        if let i = v as? Int { return Double(i) }
        if let s = v as? String { return Double(s) }
        return nil
    }

    static func status(_ e: Error) -> Int {
        switch e {
        case RemoteError.invalid: 400
        case is CancellationError, RemoteError.cancelled: 499
        default: 500
        }
    }

    static func message(_ e: Error) -> String {
        e is CancellationError ? "cancelled" : e.localizedDescription
    }

    // MARK: MCP (Streamable HTTP transport, JSON responses, no sessions)

    static let mcpVersions = ["2025-06-18", "2025-03-26", "2024-11-05"]

    private func mcp(_ req: HTTPRequest, _ conn: HTTPConnection, _ handler: ImageAPIHandler) async -> HTTPResponse {
        guard let parsed = try? JSONSerialization.jsonObject(with: req.body) else {
            return .json(400, Self.rpcError(nil, -32700, "Parse error"))
        }
        if let batch = parsed as? [[String: Any]] {
            var out: [[String: Any]] = []
            for m in batch { if let r = await mcpMessage(m, req, conn, handler) { out.append(r) } }
            return out.isEmpty ? HTTPResponse(status: 202) : .json(200, out)
        }
        guard let m = parsed as? [String: Any] else { return .json(400, Self.rpcError(nil, -32600, "Invalid Request")) }
        guard let r = await mcpMessage(m, req, conn, handler) else { return HTTPResponse(status: 202) }
        return .json(200, r)
    }

    /// One JSON-RPC message -> its response (nil for notifications and responses).
    private func mcpMessage(_ m: [String: Any], _ req: HTTPRequest, _ conn: HTTPConnection,
                            _ handler: ImageAPIHandler) async -> [String: Any]? {
        guard let method = m["method"] as? String else { return nil }
        guard let id = m["id"], !(id is NSNull) else { return nil }   // notification
        let params = m["params"] as? [String: Any] ?? [:]
        func ok(_ result: [String: Any]) -> [String: Any] { ["jsonrpc": "2.0", "id": id, "result": result] }
        switch method {
        case "initialize":
            let asked = params["protocolVersion"] as? String ?? ""
            return ok([
                "protocolVersion": Self.mcpVersions.contains(asked) ? asked : Self.mcpVersions[0],
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": "anime-generator", "title": "Anime Generator", "version": "1"],
                "instructions": "Generates anime-style illustrations with Anime Generator on the user's Mac. Prompts work best as "
                    + "comma-separated Danbooru tags (e.g. \"1girl, silver hair, school uniform, cherry blossoms, smile\"); "
                    + "quality tags are added automatically. One image takes roughly 10-90 seconds.",
            ])
        case "ping":
            return ok([:])
        case "tools/list":
            let models = await handler.apiModels()
            return ok(["tools": Self.tools(models)])
        case "tools/call":
            let name = params["name"] as? String ?? ""
            let args = params["arguments"] as? [String: Any] ?? [:]
            switch name {
            case "list_image_models":
                let models = await handler.apiModels()
                let text = models.map { "\($0.id)\($0.isDefault ? " (default)" : ""): \($0.name), \($0.width)x\($0.height)" }
                    .joined(separator: "\n")
                return ok(["content": [["type": "text", "text": text.isEmpty ? "No models installed" : text]]])
            case "generate_image":
                guard let prompt = args["prompt"] as? String, !prompt.isEmpty else {
                    return ok(Self.toolError("prompt is required"))
                }
                var r = ImageAPIRequest(prompt: prompt)
                r.negative = args["negative_prompt"] as? String
                r.model = args["model"] as? String
                r.width = Self.int(args["width"])
                r.height = Self.int(args["height"])
                if r.width == nil, let a = args["aspect"] as? String {
                    (r.width, r.height) = Self.aspect(a)
                }
                r.steps = Self.int(args["steps"])
                r.seed = Self.int(args["seed"]).map(Int64.init)
                do {
                    let (result, imageID) = try await generate(r, conn, handler)
                    let url = "http://\(req.headers["host"] ?? "localhost:\(port)")/images/\(imageID).png"
                    let text = "Generated a \(result.width)x\(result.height) image with \(result.model) in "
                        + String(format: "%.0f s", result.seconds) + " (seed \(result.seed)). URL: \(url)"
                    return ok(["content": [
                        ["type": "image", "data": result.png.base64EncodedString(), "mimeType": "image/png"],
                        ["type": "text", "text": text],
                    ]])
                } catch {
                    return ok(Self.toolError(Self.message(error)))
                }
            default:
                return ["jsonrpc": "2.0", "id": id, "error": ["code": -32602, "message": "Unknown tool \(name)"]]
            }
        case "resources/list": return ok(["resources": []])
        case "prompts/list": return ok(["prompts": []])
        default:
            return ["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Method not found: \(method)"]]
        }
    }

    static func aspect(_ a: String) -> (Int?, Int?) {
        switch a.lowercased() {
        case "square": (1024, 1024)
        case "portrait": (832, 1216)
        case "landscape": (1216, 832)
        case "wide": (1344, 768)
        default: (nil, nil)
        }
    }

    static func toolError(_ message: String) -> [String: Any] {
        ["content": [["type": "text", "text": message]], "isError": true]
    }

    static func rpcError(_ id: Any?, _ code: Int, _ message: String) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id ?? NSNull(), "error": ["code": code, "message": message]]
    }

    static func tools(_ models: [ImageAPIModel]) -> [[String: Any]] {
        var modelProp: [String: Any] = ["type": "string", "description": "Model id; leave out for the default model"]
        if !models.isEmpty { modelProp["enum"] = models.map(\.id) }
        return [
            [
                "name": "generate_image",
                "title": "Generate image",
                "description": "Generate an anime-style illustration on the user's Mac with Anime Generator and return it. Write the "
                    + "prompt as comma-separated Danbooru tags (subject, appearance, clothing, pose, setting, lighting); "
                    + "quality tags and a negative prompt are added automatically. Takes about 10-90 seconds.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "prompt": ["type": "string", "description": "Danbooru-style tags describing the image"],
                        "negative_prompt": ["type": "string", "description": "Tags to avoid (replaces the model's default negative)"],
                        "aspect": ["type": "string", "enum": ["portrait", "square", "landscape", "wide"],
                                   "description": "Image shape; leave out for the model's default (portrait)"],
                        "width": ["type": "integer", "minimum": 256, "maximum": 2048],
                        "height": ["type": "integer", "minimum": 256, "maximum": 2048],
                        "model": modelProp,
                        "seed": ["type": "integer", "description": "Fixed seed to reproduce an image"],
                        "steps": ["type": "integer", "minimum": 1, "maximum": 60],
                    ],
                    "required": ["prompt"],
                ],
            ],
            [
                "name": "list_image_models",
                "title": "List image models",
                "description": "List the image models installed in Anime Generator and their default sizes.",
                "inputSchema": ["type": "object", "properties": [String: Any]()],
            ],
        ]
    }
}

/// The last few images, for `/images/<id>.png` links.
final class RecentImages: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [(id: String, png: Data)] = []
    private let limit = 16

    func put(_ png: Data, id: String) {
        lock.lock()
        defer { lock.unlock() }
        items.append((id, png))
        if items.count > limit { items.removeFirst(items.count - limit) }
    }

    func get(_ id: String) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return items.first { $0.id == id }?.png
    }
}

// MARK: - minimal HTTP/1.1 (one request per connection, Content-Length bodies)

struct HTTPRequest {
    var method: String
    var path: String
    var query: [String: String]
    var headers: [String: String]   // lowercased names
    var body: Data
}

struct HTTPResponse {
    var status: Int
    var contentType: String? = nil
    var body = Data()
    var headers: [String: String] = [:]

    init(status: Int, contentType: String? = nil, body: Data = Data(), headers: [String: String] = [:]) {
        (self.status, self.contentType, self.body, self.headers) = (status, contentType, body, headers)
    }

    static func json(_ status: Int, _ object: Any) -> HTTPResponse {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes])) ?? Data("{}".utf8)
        return HTTPResponse(status: status, contentType: "application/json", body: data)
    }

    static func reason(_ s: Int) -> String {
        switch s {
        case 200: "OK"
        case 202: "Accepted"
        case 204: "No Content"
        case 400: "Bad Request"
        case 401: "Unauthorized"
        case 404: "Not Found"
        case 405: "Method Not Allowed"
        case 411: "Length Required"
        case 413: "Payload Too Large"
        case 499: "Client Closed Request"
        case 503: "Service Unavailable"
        default: s < 400 ? "OK" : "Error"
        }
    }
}

final class HTTPConnection: @unchecked Sendable {
    let connection: NWConnection
    private let queue: DispatchQueue
    static let maxHeader = 32 << 10
    static let maxBody = 4 << 20

    init(_ connection: NWConnection, queue: DispatchQueue) {
        self.connection = connection
        self.queue = queue
    }

    var peer: String {
        if case .hostPort(let host, _) = connection.endpoint { return String("\(host)".split(separator: "%").first ?? "") }
        return "\(connection.endpoint)"
    }

    func close() { connection.cancel() }

    private func start() async -> Bool {
        await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            let once = Once()
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: if once.claim() { c.resume(returning: true) }
                case .failed, .cancelled: if once.claim() { c.resume(returning: false) }
                default: break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 10) { if once.claim() { c.resume(returning: false) } }
        }
    }

    private func receive() async -> (Data?, Bool) {
        await withCheckedContinuation { c in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 256 << 10) { data, _, complete, error in
                c.resume(returning: (data, complete || error != nil))
            }
        }
    }

    /// Reads one request (nil on a malformed or oversized one; a 4xx reply is sent first where it helps).
    func readRequest() async -> HTTPRequest? {
        guard await start() else { return nil }
        var buffer = Data()
        let separator = Data("\r\n\r\n".utf8)
        var headerEnd: Range<Data.Index>?
        while headerEnd == nil {
            let (data, done) = await receive()
            if let data { buffer.append(data) }
            headerEnd = buffer.range(of: separator)
            if headerEnd == nil && (done || buffer.count > Self.maxHeader) { return nil }
        }
        guard let end = headerEnd, let head = String(data: buffer[..<end.lowerBound], encoding: .utf8) else { return nil }
        var lines = head.components(separatedBy: "\r\n")
        let first = lines.removeFirst().split(separator: " ")
        guard first.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        var body = Data(buffer[end.upperBound...])
        if headers["transfer-encoding"]?.lowercased().contains("chunked") == true {
            await send(HTTPResponse(status: 411))
            return nil
        }
        let length = Int(headers["content-length"] ?? "0") ?? 0
        guard length <= Self.maxBody else {
            await send(.json(413, ["error": ["message": "request too large"]]))
            return nil
        }
        while body.count < length {
            let (data, done) = await receive()
            if let data { body.append(data) }
            if done && body.count < length { return nil }
        }
        let target = String(first[1])
        var comps = URLComponents(string: target)
        if comps == nil { comps = URLComponents(string: "http://x" + target) }
        var query: [String: String] = [:]
        for item in comps?.queryItems ?? [] { query[item.name] = item.value ?? "" }
        var path = comps?.path ?? target
        if path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return HTTPRequest(method: String(first[0]).uppercased(), path: path, query: query, headers: headers,
                           body: Data(body.prefix(length)))
    }

    /// Calls `action` once if the client closes the connection (e.g. a timeout on its side) before the reply.
    func onPeerClosed(_ action: @escaping @Sendable () -> Void) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1024) { [weak self] data, _, complete, error in
            if complete || error != nil {
                action()
            } else if data != nil {
                self?.onPeerClosed(action)   // extra bytes (pipelining): ignore, keep watching
            }
        }
    }

    func send(_ r: HTTPResponse) async {
        var head = "HTTP/1.1 \(r.status) \(HTTPResponse.reason(r.status))\r\n"
        var headers = r.headers
        if let t = r.contentType { headers["Content-Type"] = t }
        headers["Content-Length"] = String(r.body.count)
        headers["Connection"] = "close"
        headers["Access-Control-Allow-Origin"] = "*"
        headers["Access-Control-Allow-Headers"] = "Authorization, Content-Type, Mcp-Session-Id, Mcp-Protocol-Version"
        headers["Access-Control-Allow-Methods"] = "GET, POST, OPTIONS"
        for (k, v) in headers.sorted(by: { $0.key < $1.key }) { head += "\(k): \(v)\r\n" }
        head += "\r\n"
        var data = Data(head.utf8)
        data.append(r.body)
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            connection.send(content: data, isComplete: true, completion: .contentProcessed { _ in c.resume() })
        }
    }
}
