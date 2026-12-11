import Foundation

/// Turns a Ferry `Profile` into a mihomo (Clash.Meta) YAML configuration.
enum ConfigBuilder {

    struct Result {
        var yaml: String
        var warnings: [String]
        /// Ferry object id -> name used inside the core (for latency tests / node pickers)
        var names: [UUID: String]
    }

    static let reserved: Set<String> = ["DIRECT", "REJECT", "REJECT-DROP", "PASS", "COMPATIBLE", "GLOBAL"]

    /// Minimal config the background service runs while Ferry is "stopped": no TUN, no ports, everything direct.
    static func idleConfig(controllerPort: Int, secret: String) -> String {
        """
        mode: rule
        log-level: warning
        ipv6: false
        geo-auto-update: false
        find-process-mode: always
        external-controller: \(q("127.0.0.1:\(controllerPort)"))
        secret: \(q(secret))
        rules:
          - MATCH,DIRECT

        """
    }

    static func build(_ p: Profile, controllerPort: Int, secret: String) -> Result {
        var b = Builder(profile: p)
        return b.run(controllerPort: controllerPort, secret: secret)
    }

    // MARK: - Quoting

    /// YAML double-quoted scalar (JSON string syntax is valid YAML).
    static func q(_ s: String) -> String {
        if let d = try? JSONSerialization.data(withJSONObject: [s], options: [.withoutEscapingSlashes]),
           let arr = String(data: d, encoding: .utf8) {
            return String(arr.dropFirst().dropLast())
        }
        return "\"\(s)\""
    }

    /// Names end up inside comma separated rule strings, so commas and parentheses are not allowed.
    static func cleanName(_ s: String) -> String {
        s.replacingOccurrences(of: ",", with: "，")
            .replacingOccurrences(of: "(", with: "（")
            .replacingOccurrences(of: ")", with: "）")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespaces)
    }

    // MARK: - Rule condition parsing (also used by the UI for validation)

    static func tokens(_ text: String) -> [String] {
        let seps = CharacterSet(charactersIn: ",;，；\n\t ")
        return text.components(separatedBy: seps).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    static func isIPv4(_ s: String) -> Bool {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        // 每段必须是规范写法（不能有前导零、正负号），否则内核会拒绝整份配置
        return parts.allSatisfy { p in Int(p).map { (0...255).contains($0) && String($0) == p } ?? false }
    }

    static func isIP(_ s: String, v6: Bool) -> Bool {
        if v6 { var a = in6_addr(); return inet_pton(AF_INET6, s, &a) == 1 }
        return isIPv4(s)
    }

    /// One "目标主机" entry → a mihomo condition, or nil when it is not something we understand.
    static func hostCondition(_ raw: String) -> String? {
        var h = raw.lowercased()
        if h.hasPrefix("http://") || h.hasPrefix("https://") {
            h = URL(string: h)?.host ?? h
        }
        if h.contains("/") {
            let parts = h.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count == 2, let bits = Int(parts[1]), String(bits) == parts[1] else { return nil }
            let ip = String(parts[0])
            if ip.contains(":") { return isIP(ip, v6: true) && (0...128).contains(bits) ? "IP-CIDR6,\(h)" : nil }
            return isIPv4(ip) && (0...32).contains(bits) ? "IP-CIDR,\(h)" : nil
        }
        if isIPv4(h) { return "IP-CIDR,\(h)/32" }
        if h.contains(":") { return isIP(h, v6: true) ? "IP-CIDR6,\(h)/128" : nil }
        let plain = #"^[a-z0-9_]([a-z0-9\-\._]*[a-z0-9_])?$"#
        func ok(_ x: Substring) -> Bool { x.range(of: plain, options: .regularExpression) != nil }
        if h.hasPrefix("*.") && !h.dropFirst(2).contains("*") { return ok(h.dropFirst(2)) ? "DOMAIN-SUFFIX,\(h.dropFirst(2))" : nil }
        if h.hasPrefix(".") { return ok(h.dropFirst()) ? "DOMAIN-SUFFIX,\(h.dropFirst())" : nil }
        if h.contains("*") {
            return h.range(of: #"^[a-z0-9\-\._\*]+$"#, options: .regularExpression) != nil ? "DOMAIN-WILDCARD,\(h)" : nil
        }
        return ok(Substring(h)) ? "DOMAIN-SUFFIX,\(h)" : nil
    }

    static func portCondition(_ raw: String) -> String? {
        let parts = raw.split(separator: "-", omittingEmptySubsequences: false).map { Int($0) }
        guard (1...2).contains(parts.count), parts.allSatisfy({ $0 != nil && (1...65535).contains($0!) }),
              raw.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == "-") }), !raw.split(separator: "-").contains(where: { $0.hasPrefix("0") }) else { return nil }
        if parts.count == 2, parts[0]! > parts[1]! { return nil }
        return "DST-PORT,\(raw)"
    }

    /// Exact regex for a literal string. Commas and parentheses are written as \\xNN so they cannot be
    /// mistaken for the separators of mihomo's rule syntax.
    static func exactPattern(_ text: String) -> String {
        NSRegularExpression.escapedPattern(for: text)
            .replacingOccurrences(of: "\\(", with: "\\x28")
            .replacingOccurrences(of: "\\)", with: "\\x29")
            .replacingOccurrences(of: ",", with: "\\x2c")
    }

    /// Matches every executable inside the bundle (the app itself and its helpers).
    static func pathPattern(_ path: String) -> String {
        "^" + exactPattern(path) + "/"
    }

    static func appCondition(_ a: AppRef) -> String? {
        switch a.kind {
        case .bundle:
            // 必须是一个像样的绝对路径；空的或 "/" 会变成「匹配所有程序」
            let path = a.value.trimmingCharacters(in: .whitespaces)
            guard path.hasPrefix("/"), path.count > 1, !path.hasSuffix("/"), !path.contains("\n") else { return nil }
            return "PROCESS-PATH-REGEX,\(pathPattern(path))"
        case .process:
            let n = a.value.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
            if n.isEmpty { return nil }
            // 逗号、括号会破坏规则语法（比如 "Code Helper (Renderer)"），这类名字改用正则整名匹配
            if n.contains(where: { ",()".contains($0) }) { return "PROCESS-NAME-REGEX,^\(exactPattern(n))$" }
            return "PROCESS-NAME,\(n)"
        }
    }

    static func combine(_ groups: [[String]]) -> String? {
        let g = groups.filter { !$0.isEmpty }
        guard !g.isEmpty else { return nil }
        func orExpr(_ items: [String]) -> String {
            items.count == 1 ? items[0] : "OR,(" + items.map { "(\($0))" }.joined(separator: ",") + ")"
        }
        if g.count == 1 { return orExpr(g[0]) }
        return "AND,(" + g.map { "(\(orExpr($0)))" }.joined(separator: ",") + ")"
    }

    static let knownProxyApps =
        #"PROCESS-PATH-REGEX,^/Applications/(Clash Verge[^/]*|FlClash|ClashX[^/]*|Surge[^/]*|Proxifier[^/]*|Stash|Shadowrocket|V2rayU|V2RayX|Quantumult X|Hiddify[^/]*|sing-box[^/]*|SFM|Loon|Tailscale|Ferry)\.app/"#
}

// MARK: - Builder

private struct Builder {
    let profile: Profile
    var warnings: [String] = []
    var used = ConfigBuilder.reserved
    var names: [UUID: String] = [:]
    var proxyBlocks: [String] = []
    var providerBlocks: [String] = []
    var groupBlocks: [String] = []
    var chainExit: [UUID: String] = [:]

    init(profile: Profile) { self.profile = profile }

    mutating func unique(_ raw: String, fallback: String) -> String {
        var base = ConfigBuilder.cleanName(raw)
        if base.isEmpty { base = fallback }
        var n = base
        var i = 2
        while used.contains(n) || used.contains(n.uppercased()) { n = "\(base) \(i)"; i += 1 }
        used.insert(n)
        return n
    }

    func q(_ s: String) -> String { ConfigBuilder.q(s) }

    func proxyBlock(_ p: ProxyServer, name: String, dialer: String?) -> String {
        var l: [String] = ["  - name: \(q(name))"]
        func add(_ s: String) { l.append("    " + s) }
        switch p.kind {
        case .socks5: add("type: socks5")
        case .http, .https: add("type: http")
        case .shadowsocks: add("type: ss")
        case .trojan: add("type: trojan")
        }
        add("server: \(q(p.host.trimmingCharacters(in: .whitespaces)))")
        add("port: \(p.port)")
        switch p.kind {
        case .socks5, .http, .https:
            if !p.username.isEmpty { add("username: \(q(p.username))") }
            if !p.password.isEmpty { add("password: \(q(p.password))") }
            if p.kind == .https {
                add("tls: true")
                if !p.sni.isEmpty { add("sni: \(q(p.sni))") }
                add("skip-cert-verify: \(p.skipCertVerify)")
            }
            if p.kind == .socks5 { add("udp: \(p.udp)") }
        case .shadowsocks:
            add("cipher: \(q(p.cipher))")
            add("password: \(q(p.password))")
            add("udp: \(p.udp)")
        case .trojan:
            add("password: \(q(p.password))")
            if !p.sni.isEmpty { add("sni: \(q(p.sni))") }
            add("skip-cert-verify: \(p.skipCertVerify)")
            add("udp: \(p.udp)")
        }
        if let dialer { add("dialer-proxy: \(q(dialer))") }
        return l.joined(separator: "\n")
    }

    mutating func target(_ t: Target, context: String) -> String {
        switch t.kind {
        case .direct: return "DIRECT"
        case .block: return "REJECT"
        case .proxy, .subscription:
            if let ref = t.ref, let n = names[ref] { return n }
        case .chain:
            if let ref = t.ref, let n = chainExit[ref] { return n }
        }
        warnings.append("\(context)：目标线路不存在或不可用，已改为屏蔽，防止流量直连泄露。")
        return "REJECT"
    }

    mutating func run(controllerPort: Int, secret: String) -> ConfigBuilder.Result {
        let s = profile.settings

        // 1. plain proxies
        for p in profile.proxies {
            if p.host.trimmingCharacters(in: .whitespaces).isEmpty || !(1...65535).contains(p.port) {
                warnings.append("代理「\(p.name)」地址或端口无效，用到它的应用会被屏蔽。")
                continue
            }
            let n = unique(p.name, fallback: "代理")
            names[p.id] = n
            proxyBlocks.append(proxyBlock(p, name: n, dialer: nil))
        }

        // 2. subscriptions -> provider + group
        for sub in profile.subscriptions {
            let url = sub.url.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let u = URL(string: url), let scheme = u.scheme?.lowercased(), ["http", "https"].contains(scheme),
                  u.host?.isEmpty == false else {
                warnings.append("订阅「\(sub.name)」没有有效的链接，已跳过。")
                continue
            }
            let key = "sub-" + sub.id.uuidString.lowercased()   // 用完整编号，取前几位可能重名
            providerBlocks.append("""
              \(key):
                type: http
                url: \(q(url))
                interval: 43200
                path: \(q("./providers/\(key).yaml"))
                health-check:
                  enable: true
                  url: https://www.gstatic.com/generate_204
                  interval: 600
            """)
            let g = unique(sub.name, fallback: "订阅")
            names[sub.id] = g
            var block = "  - name: \(q(g))\n    type: \(sub.autoSelect ? "url-test" : "select")\n    use:\n      - \(key)"
            // 订阅还没拉到节点（首次下载失败等）时，内核默认拿「直连」顶上；这里改成屏蔽，不让流量漏出去
            block += "\n    empty-fallback: REJECT"
            if sub.autoSelect {
                block += "\n    url: https://www.gstatic.com/generate_204\n    interval: 300\n    tolerance: 50"
            }
            groupBlocks.append(block)
        }

        // 3. chains -> copies of proxies linked by dialer-proxy
        for c in profile.chains {
            var prev: String? = nil
            var ok = true
            var blocks: [String] = []
            for (i, hop) in c.hops.enumerated() {
                switch hop.kind {
                case .subscription:
                    guard i == 0 else {
                        warnings.append("代理链「\(c.name)」：订阅只能作为第一跳。")
                        ok = false; break
                    }
                    guard let ref = hop.ref, let g = names[ref] else {
                        warnings.append("代理链「\(c.name)」第 1 跳的订阅已被删除或链接无效。")
                        ok = false; break
                    }
                    prev = g
                case .proxy:
                    guard let p = profile.proxy(hop.ref), names[p.id] != nil else {
                        warnings.append("代理链「\(c.name)」第 \(i + 1) 跳的代理已被删除或无效。")
                        ok = false; break
                    }
                    if i == 0 {
                        prev = names[p.id]
                    } else {
                        let n = unique("\(c.name)·\(i + 1)·\(p.name)", fallback: "链")
                        blocks.append(proxyBlock(p, name: n, dialer: prev))
                        prev = n
                    }
                default:
                    warnings.append("代理链「\(c.name)」包含无效的一跳。")
                    ok = false
                }
                if !ok { break }
            }
            if c.hops.isEmpty { warnings.append("代理链「\(c.name)」是空的。"); ok = false }
            if ok, let prev { chainExit[c.id] = prev; names[c.id] = prev; proxyBlocks += blocks }
        }

        // 4. rules
        var rules: [String] = []
        if s.bypassPrivate {
            rules += [
                "IP-CIDR,127.0.0.0/8,DIRECT,no-resolve",
                "IP-CIDR,10.0.0.0/8,DIRECT,no-resolve",
                "IP-CIDR,172.16.0.0/12,DIRECT,no-resolve",
                "IP-CIDR,192.168.0.0/16,DIRECT,no-resolve",
                "IP-CIDR,169.254.0.0/16,DIRECT,no-resolve",
                "IP-CIDR,100.64.0.0/10,DIRECT,no-resolve",
                "IP-CIDR6,::1/128,DIRECT,no-resolve",
                "IP-CIDR6,fc00::/7,DIRECT,no-resolve",
                "IP-CIDR6,fe80::/10,DIRECT,no-resolve",
                "DOMAIN-SUFFIX,local,DIRECT",
            ]
        }
        if s.directKnownProxyApps {
            rules.append(ConfigBuilder.knownProxyApps + ",DIRECT")
        }
        for r in profile.rules where r.enabled {
            var apps: [String] = []
            for a in r.apps {
                if let c = ConfigBuilder.appCondition(a) { apps.append(c) }
            }
            var hosts: [String] = []
            var bad: [String] = []
            for t in ConfigBuilder.tokens(r.hosts) {
                if let c = ConfigBuilder.hostCondition(t) { hosts.append(c) } else { bad.append(t) }
            }
            var ports: [String] = []
            for t in ConfigBuilder.tokens(r.ports) {
                if let c = ConfigBuilder.portCondition(t) { ports.append(c) } else { bad.append(t) }
            }
            // 填了网址或端口但一个都认不出来：整条规则不生效。绝不能悄悄当成「没填」，那会把规则放大到整个应用。
            let lostHosts = hosts.isEmpty && !ConfigBuilder.tokens(r.hosts).isEmpty
            let lostPorts = ports.isEmpty && !ConfigBuilder.tokens(r.ports).isEmpty
            let lostApps = apps.isEmpty && !r.apps.isEmpty
            if lostHosts || lostPorts || lostApps {
                warnings.append("规则「\(r.name)」没有生效：\(bad.isEmpty ? "应用" : "「" + bad.joined(separator: "、") + "」")认不出来，请改一下。")
                continue
            }
            if !bad.isEmpty {
                warnings.append("规则「\(r.name)」：「\(bad.joined(separator: "、"))」认不出来，已忽略这一项。")
            }
            guard let cond = ConfigBuilder.combine([apps, hosts, ports]) else {
                warnings.append("规则「\(r.name)」没有任何条件，已跳过（要匹配全部流量请用「其他所有应用」）。")
                continue
            }
            let t = target(r.target, context: "规则「\(r.name)」")
            rules.append(cond + "," + t)
            // 线路带不了 UDP（比如 HTTP 代理）时，内核会跳过上面这条规则继续往下匹配，
            // UDP（浏览器的 QUIC 等）就会漏到后面的规则甚至直连。紧跟一条兜底：屏蔽它，
            // 应用会自动退回 TCP，仍然走指定的线路。线路能带 UDP 时上面那条先命中，这条不起作用。
            if t != "DIRECT" && t != "REJECT" {
                rules.append("AND,((\(cond)),(NETWORK,UDP)),REJECT")
            }
        }
        let fallback = target(s.defaultTarget, context: "默认规则")
        rules.append("MATCH," + fallback)
        if fallback != "DIRECT" && fallback != "REJECT" {
            rules.append("NETWORK,UDP,REJECT")   // 同上：默认线路带不了 UDP 时不让它漏成直连
        }

        // 5. assemble
        var y: [String] = []
        y.append("# Generated by Ferry — do not edit by hand")
        y.append("mixed-port: \(s.mixedPort)")
        y.append("allow-lan: \(s.allowLAN)")
        if s.allowLAN { y.append("bind-address: \"*\"") }
        y.append("mode: rule")
        y.append("log-level: \(["silent", "error", "warning", "info", "debug"].contains(s.logLevel) ? s.logLevel : "warning")")
        // 严格遵循设置里的「启用 IPv6」：在纯 IPv4 出口环境下若强行对 TUN 开启 ipv6: true，
        // 内核会给虚拟网卡注入全局 IPv6 路由，stack: mixed 又会先本地完成 TCP 握手再外拨，
        // 外拨 no route to host 后直接掐断连接，导致 Happy Eyeballs 失效（ECONNRESET）。
        y.append("ipv6: \(s.ipv6)")
        y.append("unified-delay: true")
        y.append("tcp-concurrent: true")
        y.append("geo-auto-update: false")
        y.append("find-process-mode: always")
        y.append("external-controller: \(q("127.0.0.1:\(controllerPort)"))")
        y.append("secret: \(q(secret))")
        y.append("profile:\n  store-selected: true\n  store-fake-ip: true")

        if s.mode == .tun {
            y.append("""
            tun:
              enable: true
              stack: mixed
              auto-route: true
              auto-detect-interface: true
              dns-hijack:
                - any:53
                - tcp://any:53
            """)
        }

        // 从连接本身读出域名（TLS SNI / HTTP Host / QUIC），不依赖 DNS 劫持。
        // Tailscale、公司 VPN 这类软件会把系统 DNS 接走，那时内核只看得到 IP，
        // 带「目标主机」条件的规则就匹配不上。只用于匹配规则，不改写连接的目标地址。
        y.append("""
        sniffer:
          enable: true
          force-dns-mapping: true
          parse-pure-ip: true
          override-destination: false
          sniff:
            HTTP:
              ports: [80, 8080-8880]
            TLS:
              ports: [443, 8443]
            QUIC:
              ports: [443, 8443]
        """)

        var dnsServers = ConfigBuilder.tokens(s.dnsServers)
        if dnsServers.isEmpty { dnsServers = ["https://223.5.5.5/dns-query"] }
        y.append("""
        dns:
          enable: true
          ipv6: \(s.ipv6)
          enhanced-mode: \(s.fakeIPDNS ? "fake-ip" : "redir-host")
          fake-ip-range: 198.18.0.1/16
          fake-ip-filter:
            - "*.lan"
            - "*.local"
            - "localhost.ptlocalhost"
            - "+.msftconnecttest.com"
            - "+.msftncsi.com"
            - "time.*.com"
            - "+.ntp.org"
            - "+.stun.*.*"
            - "stun.*.*"
          default-nameserver:
            - 223.5.5.5
            - 119.29.29.29
          nameserver:
        \(dnsServers.map { "    - \(q($0))" }.joined(separator: "\n"))
          proxy-server-nameserver:
            - https://223.5.5.5/dns-query
            - https://doh.pub/dns-query
        """)

        if proxyBlocks.isEmpty {
            y.append("proxies: []")
        } else {
            y.append("proxies:\n" + proxyBlocks.joined(separator: "\n"))
        }
        if !providerBlocks.isEmpty {
            y.append("proxy-providers:\n" + providerBlocks.joined(separator: "\n"))
        }
        if !groupBlocks.isEmpty {
            y.append("proxy-groups:\n" + groupBlocks.joined(separator: "\n"))
        }
        y.append("rules:\n" + rules.map { "  - \(q($0))" }.joined(separator: "\n"))

        return .init(yaml: y.joined(separator: "\n") + "\n", warnings: warnings, names: names)
    }
}
