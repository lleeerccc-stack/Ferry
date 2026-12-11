import Foundation

// MARK: - Decoding helper (missing keys fall back to defaults, so old profiles keep loading)

extension KeyedDecodingContainer {
    /// 缺这个字段 → 用默认值（旧版本的配置照样能读）。字段在但内容不对 → 报错，
    /// 不能悄悄换成默认值：那会把「屏蔽」变成「直连」，或者把整张规则表清空。
    func v<T: Decodable>(_ key: Key, _ fallback: T) throws -> T {
        contains(key) ? try decode(T.self, forKey: key) : fallback   // 写成 null 也算内容不对
    }
}

// MARK: - Proxy servers

enum ProxyKind: String, Codable, CaseIterable, Identifiable {
    case socks5, http, https, shadowsocks, trojan
    var id: String { rawValue }
    var label: String {
        switch self {
        case .socks5: return "SOCKS5"
        case .http: return "HTTP"
        case .https: return "HTTPS"
        case .shadowsocks: return "Shadowsocks"
        case .trojan: return "Trojan"
        }
    }
    var defaultPort: Int {
        switch self {
        case .socks5: return 1080
        case .http: return 8080
        case .https, .trojan: return 443
        case .shadowsocks: return 8388
        }
    }
}

struct ProxyServer: Codable, Identifiable, Hashable {
    var id = UUID()
    var name = "新代理"
    var kind: ProxyKind = .socks5
    var host = "127.0.0.1"
    var port = 1080
    var username = ""
    var password = ""
    var cipher = "aes-128-gcm"
    var sni = ""
    var skipCertVerify = false
    var udp = true

    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ProxyServer()
        id = try c.v(.id, d.id); name = try c.v(.name, d.name); kind = try c.v(.kind, d.kind)
        host = try c.v(.host, d.host); port = try c.v(.port, d.port)
        username = try c.v(.username, d.username); password = try c.v(.password, d.password)
        cipher = try c.v(.cipher, d.cipher); sni = try c.v(.sni, d.sni)
        skipCertVerify = try c.v(.skipCertVerify, d.skipCertVerify); udp = try c.v(.udp, d.udp)
    }

    var addressText: String { "\(host):\(port)" }
}

struct Subscription: Codable, Identifiable, Hashable {
    var id = UUID()
    var name = "我的订阅"
    var url = ""
    var autoSelect = true

    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Subscription()
        id = try c.v(.id, d.id); name = try c.v(.name, d.name); url = try c.v(.url, d.url)
        autoSelect = try c.v(.autoSelect, d.autoSelect)
    }
}

// MARK: - Targets (what a rule does)

enum TargetKind: String, Codable {
    case direct, block, proxy, chain, subscription
}

struct Target: Codable, Hashable {
    var kind: TargetKind
    var ref: UUID?

    static let direct = Target(kind: .direct, ref: nil)
    static let block = Target(kind: .block, ref: nil)
    static func proxy(_ id: UUID) -> Target { Target(kind: .proxy, ref: id) }
    static func chain(_ id: UUID) -> Target { Target(kind: .chain, ref: id) }
    static func subscription(_ id: UUID) -> Target { Target(kind: .subscription, ref: id) }
}

struct ProxyChain: Codable, Identifiable, Hashable {
    var id = UUID()
    var name = "新代理链"
    /// Ordered hops, first hop is closest to this Mac. Only `.proxy` or `.subscription` (first hop only).
    var hops: [Target] = []

    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ProxyChain()
        id = try c.v(.id, d.id); name = try c.v(.name, d.name); hops = try c.v(.hops, d.hops)
    }
}

// MARK: - Rules

struct AppRef: Codable, Hashable, Identifiable {
    enum Kind: String, Codable { case bundle, process }
    var id = UUID()
    var kind: Kind
    /// bundle: full path of the .app; process: executable name
    var value: String
    var display: String

    static func bundle(path: String) -> AppRef {
        let name = (path as NSString).lastPathComponent.replacingOccurrences(of: ".app", with: "")
        return AppRef(kind: .bundle, value: path, display: name)
    }
    static func process(_ name: String) -> AppRef {
        AppRef(kind: .process, value: name, display: name)
    }

    /// Build an AppRef from a running process path reported by the core.
    static func fromProcessPath(_ path: String?, name: String?) -> AppRef? {
        if let path, let r = path.range(of: ".app/") {
            return .bundle(path: String(path[..<r.lowerBound]) + ".app")
        }
        if let name, !name.isEmpty { return .process(name) }
        return nil
    }
}

struct Rule: Codable, Identifiable, Hashable {
    var id = UUID()
    var name = "新规则"
    var enabled = true
    var apps: [AppRef] = []
    var hosts = ""
    var ports = ""
    var target = Target.direct

    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Rule()
        id = try c.v(.id, d.id); name = try c.v(.name, d.name); enabled = try c.v(.enabled, d.enabled)
        apps = try c.v(.apps, d.apps); hosts = try c.v(.hosts, d.hosts); ports = try c.v(.ports, d.ports)
        target = try c.v(.target, d.target)
    }
}

// MARK: - Settings & profile

enum RunMode: String, Codable, CaseIterable, Identifiable {
    case tun, local
    var id: String { rawValue }
    var label: String {
        switch self {
        case .tun: return "全局接管（TUN，推荐）"
        case .local: return "仅本地代理端口"
        }
    }
}

struct Settings: Codable, Hashable {
    var mode: RunMode = .tun
    var mixedPort = 17890
    var allowLAN = false
    var fakeIPDNS = true
    var bypassPrivate = true
    var directKnownProxyApps = true
    var ipv6 = false
    var logLevel = "warning"
    var dnsServers = "https://223.5.5.5/dns-query\nhttps://doh.pub/dns-query"
    var defaultTarget = Target.direct
    var stopOnQuit = true
    var resumeOnLaunch = true

    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Settings()
        mode = try c.v(.mode, d.mode); mixedPort = try c.v(.mixedPort, d.mixedPort)
        allowLAN = try c.v(.allowLAN, d.allowLAN); fakeIPDNS = try c.v(.fakeIPDNS, d.fakeIPDNS)
        bypassPrivate = try c.v(.bypassPrivate, d.bypassPrivate)
        directKnownProxyApps = try c.v(.directKnownProxyApps, d.directKnownProxyApps)
        ipv6 = try c.v(.ipv6, d.ipv6); logLevel = try c.v(.logLevel, d.logLevel)
        dnsServers = try c.v(.dnsServers, d.dnsServers); defaultTarget = try c.v(.defaultTarget, d.defaultTarget)
        stopOnQuit = try c.v(.stopOnQuit, d.stopOnQuit); resumeOnLaunch = try c.v(.resumeOnLaunch, d.resumeOnLaunch)
    }
}

struct Profile: Codable, Hashable {
    var proxies: [ProxyServer] = []
    var subscriptions: [Subscription] = []
    var chains: [ProxyChain] = []
    var rules: [Rule] = []
    var settings = Settings()

    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        proxies = try c.v(.proxies, []); subscriptions = try c.v(.subscriptions, [])
        chains = try c.v(.chains, []); rules = try c.v(.rules, []); settings = try c.v(.settings, Settings())
    }

    // Lookup helpers
    func proxy(_ id: UUID?) -> ProxyServer? { proxies.first { $0.id == id } }
    func chain(_ id: UUID?) -> ProxyChain? { chains.first { $0.id == id } }
    func subscription(_ id: UUID?) -> Subscription? { subscriptions.first { $0.id == id } }

    func label(for t: Target) -> String {
        switch t.kind {
        case .direct: return "直连"
        case .block: return "屏蔽"
        case .proxy: return proxy(t.ref).map { "代理：\($0.name)" } ?? "（已删除的代理）"
        case .chain: return chain(t.ref).map { "代理链：\($0.name)" } ?? "（已删除的代理链）"
        case .subscription: return subscription(t.ref).map { "订阅：\($0.name)" } ?? "（已删除的订阅）"
        }
    }

    /// All choices for a rule action picker.
    var targetChoices: [(String, Target)] {
        var out: [(String, Target)] = [("直连", .direct), ("屏蔽", .block)]
        out += proxies.map { ("代理：\($0.name)", .proxy($0.id)) }
        out += chains.map { ("代理链：\($0.name)", .chain($0.id)) }
        out += subscriptions.map { ("订阅：\($0.name)", .subscription($0.id)) }
        return out
    }
}
