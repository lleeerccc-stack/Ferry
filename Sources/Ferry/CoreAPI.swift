import Foundation

struct CoreEndpoint: Codable, Equatable {
    var port: Int
    var secret: String
}

struct CoreAPIError: LocalizedError {
    var message: String
    var errorDescription: String? { message }
}

/// Lenient string: accepts JSON strings or numbers.
struct LStr: Decodable, Hashable {
    var value: String
    init(_ v: String) { value = v }
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let s = try? c.decode(String.self) { value = s }
        else if let i = try? c.decode(Int64.self) { value = String(i) }
        else if let d = try? c.decode(Double.self) { value = String(d) }
        else { value = "" }
    }
}

struct ConnMeta: Decodable, Hashable {
    var network: String?
    var type: String?
    var sourceIP: String?
    var destinationIP: String?
    var destinationPort: LStr?
    var host: String?
    var process: String?
    var processPath: String?
    var sniffHost: String?
}

struct Connection: Decodable, Identifiable, Hashable {
    var id: String
    var metadata: ConnMeta
    var upload: Int64
    var download: Int64
    var start: String?
    var chains: [String]?
    var rule: String?
    var rulePayload: String?

    // Filled in by Ferry
    var endedAt: Date? = nil

    enum CodingKeys: String, CodingKey { case id, metadata, upload, download, start, chains, rule, rulePayload }

    var appName: String {
        if let p = metadata.processPath, let r = p.range(of: ".app/") {
            let bundle = String(p[..<r.lowerBound])
            return (bundle as NSString).lastPathComponent
        }
        if let n = metadata.process, !n.isEmpty { return n }
        return "未知"
    }
    var destination: String {
        let host = (metadata.host?.isEmpty == false ? metadata.host : nil)
            ?? (metadata.sniffHost?.isEmpty == false ? metadata.sniffHost : nil)
            ?? metadata.destinationIP ?? "?"
        return "\(host):\(metadata.destinationPort?.value ?? "?")"
    }
    /// mihomo reports chains from exit to entry; show entry → exit.
    var route: String {
        let c = (chains ?? []).reversed()
        return c.isEmpty ? "-" : c.joined(separator: " → ")
    }
    var ruleText: String {
        guard let rule, !rule.isEmpty else { return "-" }
        if let p = rulePayload, !p.isEmpty { return "\(rule) \(p)" }
        return rule
    }
    var startDate: Date? {
        guard let start else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: start) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: start)
    }
}

struct ConnectionsSnapshot: Decodable {
    var downloadTotal: Int64
    var uploadTotal: Int64
    var connections: [Connection]?
}

struct GroupInfo: Decodable {
    var name: String?
    var type: String?
    var now: String?
    var all: [String]?
}

/// Thin client for the mihomo external controller (RESTful API).
final class CoreAPI {
    let endpoint: CoreEndpoint
    private let session: URLSession

    init(_ endpoint: CoreEndpoint) {
        self.endpoint = endpoint
        let cfg = URLSessionConfiguration.ephemeral
        cfg.connectionProxyDictionary = [:]   // never send controller traffic through a system proxy
        cfg.timeoutIntervalForRequest = 8
        session = URLSession(configuration: cfg)
    }

    static func pathEscape(_ s: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    @discardableResult
    func call(_ method: String, _ path: String, query: [URLQueryItem] = [], json: Any? = nil, timeout: TimeInterval = 8) async throws -> Data {
        var comps = URLComponents()
        comps.scheme = "http"
        comps.host = "127.0.0.1"
        comps.port = endpoint.port
        comps.percentEncodedPath = path
        if !query.isEmpty { comps.queryItems = query }
        guard let url = comps.url else { throw CoreAPIError(message: "无效的请求地址") }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = method
        req.setValue("Bearer \(endpoint.secret)", forHTTPHeaderField: "Authorization")
        if let json {
            req.httpBody = try JSONSerialization.data(withJSONObject: json)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, resp) = try await session.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            var msg = String(data: data, encoding: .utf8) ?? ""
            if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let m = obj["message"] as? String { msg = m }
            throw CoreAPIError(message: "核心返回错误（\(code)）：\(msg)")
        }
        return data
    }

    /// The core's log stream: one JSON object per line, forever. Reports every connection, even ones
    /// that open and close within the polling interval. Works whatever log level the core is set to.
    func logLines() async throws -> AsyncLineSequence<URLSession.AsyncBytes> {
        var comps = URLComponents()
        comps.scheme = "http"; comps.host = "127.0.0.1"; comps.port = endpoint.port
        comps.path = "/logs"
        comps.queryItems = [URLQueryItem(name: "level", value: "info")]
        guard let url = comps.url else { throw CoreAPIError(message: "无效的请求地址") }
        var req = URLRequest(url: url, timeoutInterval: 86_400)
        req.setValue("Bearer \(endpoint.secret)", forHTTPHeaderField: "Authorization")
        let (bytes, resp) = try await streamSession.bytes(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw CoreAPIError(message: "读不到核心日志") }
        return bytes.lines
    }

    private lazy var streamSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.connectionProxyDictionary = [:]
        cfg.timeoutIntervalForRequest = 86_400   // quiet periods are normal
        cfg.timeoutIntervalForResource = 86_400 * 30
        return URLSession(configuration: cfg)
    }()

    func version() async throws -> String {
        let d = try await call("GET", "/version", timeout: 2)
        let obj = try JSONSerialization.jsonObject(with: d) as? [String: Any]
        return (obj?["version"] as? String) ?? "?"
    }

    func configs() async throws -> [String: Any] {
        let d = try await call("GET", "/configs", timeout: 3)
        return (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
    }

    func load(yaml: String) async throws {
        try await call("PUT", "/configs", query: [URLQueryItem(name: "force", value: "true")], json: ["payload": yaml], timeout: 30)
    }

    func connections() async throws -> ConnectionsSnapshot {
        let d = try await call("GET", "/connections", timeout: 3)
        return try JSONDecoder().decode(ConnectionsSnapshot.self, from: d)
    }

    func close(connection id: String) async throws {
        try await call("DELETE", "/connections/" + Self.pathEscape(id))
    }

    func closeAll() async throws {
        try await call("DELETE", "/connections")
    }

    func delay(proxy name: String) async throws -> Int {
        let d = try await call("GET", "/proxies/" + Self.pathEscape(name) + "/delay",
                               query: [URLQueryItem(name: "timeout", value: "5000"),
                                       URLQueryItem(name: "url", value: "https://www.gstatic.com/generate_204")],
                               timeout: 8)
        let obj = try JSONSerialization.jsonObject(with: d) as? [String: Any]
        return (obj?["delay"] as? Int) ?? 0
    }

    func group(_ name: String) async throws -> GroupInfo {
        let d = try await call("GET", "/proxies/" + Self.pathEscape(name))
        return try JSONDecoder().decode(GroupInfo.self, from: d)
    }

    func select(group: String, node: String) async throws {
        try await call("PUT", "/proxies/" + Self.pathEscape(group), json: ["name": node])
    }

    func updateProvider(_ key: String) async throws {
        try await call("PUT", "/providers/proxies/" + Self.pathEscape(key), timeout: 60)
    }
}
