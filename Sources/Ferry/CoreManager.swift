import Foundation
import AppKit
import CryptoKit

enum CoreState: Equatable {
    case checking
    case notInstalled
    case stopped
    case busy(String)
    case running
    case error(String)

    var label: String {
        switch self {
        case .checking: return "检查中…"
        case .notInstalled: return "未安装后台服务"
        case .stopped: return "已停止"
        case .busy(let s): return s
        case .running: return "运行中"
        case .error(let s): return "异常：\(s)"
        }
    }
    var isRunning: Bool { self == .running }
}

/// Installs / talks to the privileged background service (a LaunchDaemon running mihomo as root).
@MainActor
final class CoreManager: ObservableObject {
    static let label = "com.ferry.core"
    static let supportDir = "/Library/Application Support/Ferry"
    static let plistPath = "/Library/LaunchDaemons/com.ferry.core.plist"
    static let logPath = "/Library/Logs/Ferry/core.log"

    @Published var state: CoreState = .checking
    @Published var coreVersion: String?
    @Published var warnings: [String] = []
    @Published var connections: [Connection] = []
    @Published var history: [Connection] = []
    @Published var upRate: Int64 = 0
    @Published var downRate: Int64 = 0
    @Published var upTotal: Int64 = 0
    @Published var downTotal: Int64 = 0
    @Published var names: [UUID: String] = [:]
    @Published var lastError: String?
    /// Connection log shown at the bottom of the window (oldest first).
    @Published var log: [LogEntry] = []
    private var logTask: Task<Void, Never>?
    private var logSeq = 0

    private var endpoint: CoreEndpoint? { didSet { cachedAPI = nil } }
    private var cachedAPI: CoreAPI?
    /// One client (one URLSession) per endpoint. Creating a new one on every poll would leak sessions.
    private var api: CoreAPI? {
        if cachedAPI == nil, let endpoint { cachedAPI = CoreAPI(endpoint) }
        return cachedAPI
    }
    /// What the user last asked to run. Kept so Ferry can put it back if the background service restarts.
    private var lastProfile: Profile?
    private var recovering = false
    /// True from the moment the user (or launch-resume) starts Ferry until they stop it.
    private var wantRunning = false
    /// Bumped by every start/stop, so work that was in flight across one of them can tell it is stale.
    private var epoch = 0
    private var recoverTries = 0
    private var lastHostV6 = false
    private var applying = false
    private var queuedProfile: Profile?
    /// Set when the service is up but is not actually doing what the window says (e.g. no virtual network card).
    @Published var health: String?
    private var pollTask: Task<Void, Never>?
    private var lastTotals: (Int64, Int64)?
    private var lastAppliedYAML: String?

    private var endpointURL: URL { Store.dir.appendingPathComponent("core.json") }

    init() {
        if let d = try? Data(contentsOf: endpointURL) {
            endpoint = try? JSONDecoder().decode(CoreEndpoint.self, from: d)
        }
        startPolling()
        startLogStream()
        // 睡眠唤醒后日志长连接可能已经断了但没报错，重新接一次
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.startLogStream()
                await self?.refresh()
            }
        }
    }

    var isInstalled: Bool {
        endpoint != nil && (FileManager.default.fileExists(atPath: Self.plistPath)
            || ProcessInfo.processInfo.environment["FERRY_DEV_CORE"] != nil)  // 后者仅开发调试用
    }

    // MARK: - Status

    func refresh() async {
        guard isInstalled, let api else { state = .notInstalled; return }
        let seen = epoch
        do {
            coreVersion = try await api.version()
            let cfg = try await api.configs()
            let mixed = (cfg["mixed-port"] as? Int) ?? 0
            let tunOn = ((cfg["tun"] as? [String: Any])?["enable"] as? Bool) ?? false
            // 等回答的这段时间里用户点过开始/停止：这份回答已经过时，不能拿来改状态
            guard seen == epoch else { return }
            if case .busy = state { return }
            if mixed > 0 {
                state = .running
                wantRunning = true
                recoverTries = 0
                // 全局接管模式下虚拟网卡没建起来：端口开着，但流量其实没被接管，必须告诉用户
                if let p = lastProfile, lastAppliedYAML != nil, p.settings.mode == .tun, !tunOn {
                    health = "虚拟网卡没有建起来，现在流量没有被接管。可以先停止再开始；还不行的话到设置里重新安装后台服务。"
                } else {
                    health = nil
                }
                // 换了网络（有/没有 IPv6 变了）：按新网络重新生成一次配置
                if let p = lastProfile, p.settings.ipv6, Self.hostHasIPv6() != lastHostV6 {
                    await applyIfRunning(p)
                }
            } else if wantRunning, let p = lastProfile, !recovering {
                // 用户没点停止、内核却是空配置：后台服务自己重启过。把配置放回去，不让流量悄悄变成直连。
                if recoverTries < 5 {
                    recoverTries += 1
                    recovering = true
                    await start(p)
                    recovering = false
                } else {
                    wantRunning = false
                    health = nil
                    state = .error("接管中断了，自动恢复没有成功，请点「开始接管」")
                }
            } else {
                state = .stopped
                health = nil
            }
        } catch {
            guard seen == epoch else { return }
            if case .busy = state { return }
            state = .error("后台服务没有响应，可在设置里重新安装")
        }
    }

    // MARK: - Start / stop / apply

    func start(_ profile: Profile) async {
        if case .busy = state { return }   // 正在安装/启动/停止，别再叠一次
        lastError = nil
        if !isInstalled {
            state = .busy("正在安装后台服务…")
            do { try await install() } catch {
                lastError = error.localizedDescription
                state = isInstalled ? .stopped : .notInstalled
                return
            }
        }
        wantRunning = true
        epoch += 1
        let mine = epoch
        state = .busy("正在启动…")
        do {
            try await push(profile, force: true)
            guard mine == epoch else { return }
            UserDefaults.standard.set(true, forKey: "wasRunning")
            state = .running
        } catch {
            guard mine == epoch else { return }
            lastAppliedYAML = nil
            if recovering {
                state = .error("接管中断了，正在重试恢复…")   // 保留 wantRunning，下一轮再试
            } else {
                lastError = error.localizedDescription
                wantRunning = false
                state = .error("启动失败")
            }
        }
        // 启动过程中用户又改了设置：启动完补上最新的那份
        if state.isRunning, let p = queuedProfile {
            queuedProfile = nil
            await applyIfRunning(p)
        }
        queuedProfile = nil
        if !recovering { await refresh() }
    }

    func stop() async {
        guard let api, let ep = endpoint else { return }
        wantRunning = false
        epoch += 1
        queuedProfile = nil
        state = .busy("正在停止…")
        do {
            try await api.load(yaml: ConfigBuilder.idleConfig(controllerPort: ep.port, secret: ep.secret))
            try? await api.closeAll()   // 已经建立的连接也断掉，停止就是真的停止
            lastAppliedYAML = nil
            health = nil
            UserDefaults.standard.set(false, forKey: "wasRunning")
            state = .stopped
            connections = []
            upRate = 0; downRate = 0; lastTotals = nil
        } catch {
            lastError = error.localizedDescription
            state = .error("停止失败")
        }
    }

    /// Re-applies the profile if Ferry is running (called after edits, debounced).
    func applyIfRunning(_ profile: Profile) async {
        // 正在启动：记下来，启动完再应用（否则这次修改会丢，界面和实际不一致）
        if case .busy = state { if wantRunning { queuedProfile = profile }; return }
        guard state.isRunning else {
            // Still compute warnings so the UI can show them before starting.
            let ep = endpoint ?? CoreEndpoint(port: 0, secret: "")
            warnings = ConfigBuilder.build(profile, controllerPort: ep.port, secret: ep.secret).warnings
            return
        }
        // 一次只推一份，后来的排队；保证最后生效的一定是最新的那份
        if applying { queuedProfile = profile; return }
        applying = true
        defer { applying = false }
        var next: Profile? = profile
        while let p = next {
            do { try await push(p, force: false) } catch {
                if wantRunning { lastError = error.localizedDescription }
            }
            next = queuedProfile
            queuedProfile = nil
            if !wantRunning || !state.isRunning { break }
        }
    }

    private func push(_ profile: Profile, force: Bool) async throws {
        guard let api, let ep = endpoint else { throw CoreAPIError(message: "后台服务未安装") }
        // 这台电脑的网络没有 IPv6 时，绝不能让内核接管 IPv6：它会把所有 IPv6 连接收进来再失败，
        // 大量应用（包括走 IPv6 优先的）会反复断线。打开了开关也按关闭处理，并告诉用户。
        var effective = profile
        var extra: [String] = []
        let v6 = Self.hostHasIPv6()
        lastHostV6 = v6
        if profile.settings.ipv6, !v6 {
            effective.settings.ipv6 = false
            extra.append("当前网络没有 IPv6，「启用 IPv6」已自动按关闭处理。")
        }
        let r = ConfigBuilder.build(effective, controllerPort: ep.port, secret: ep.secret)
        warnings = r.warnings + extra
        if !force && r.yaml == lastAppliedYAML { names = r.names; lastProfile = profile; return }
        let mine = epoch
        try await api.load(yaml: r.yaml)
        // 内核收下了才算数：线路名字对照表、「出事后要放回去的配置」都以实际生效的为准
        names = r.names
        lastProfile = profile
        // 这份配置在路上的时候用户点了停止：它可能比「停止」晚到，把接管又打开了。再停一次。
        if mine != epoch, !wantRunning {
            _ = try? await api.load(yaml: ConfigBuilder.idleConfig(controllerPort: ep.port, secret: ep.secret))
            lastAppliedYAML = nil
            return
        }
        lastAppliedYAML = r.yaml
    }

    /// Synchronous best-effort stop used while the app quits.
    nonisolated func stopBlocking(endpoint ep: CoreEndpoint) {
        let sem = DispatchSemaphore(value: 0)
        Task.detached {
            _ = try? await CoreAPI(ep).load(yaml: ConfigBuilder.idleConfig(controllerPort: ep.port, secret: ep.secret))
            sem.signal()
        }
        _ = sem.wait(timeout: .now() + 3)
    }
    var currentEndpoint: CoreEndpoint? { endpoint }

    // MARK: - Connections polling

    func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                guard let self else { return }
                if tick % 5 == 0 { await self.refresh() }
                if self.state.isRunning { await self.pollConnections() }
                tick += 1
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    /// Follows the core's log stream while Ferry is running; reconnects if the stream drops.
    func startLogStream() {
        logTask?.cancel()
        logTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if self.state.isRunning, let api = self.api {
                    do {
                        for try await line in try await api.logLines() {
                            if Task.isCancelled || !self.state.isRunning { break }
                            self.appendLog(line: line)
                        }
                    } catch {}
                }
                try? await Task.sleep(nanoseconds: 1_500_000_000)
            }
        }
    }

    private func appendLog(line: String) {
        guard let d = line.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let payload = obj["payload"] as? String else { return }
        logSeq += 1
        guard var e = LogEntry.parse(payload, id: logSeq) else { return }
        // 只记 Ferry 动过手的连接：走了代理线路的，和被屏蔽的。直连的不记，否则全是噪音。
        guard e.route != "直连" else { return }
        // The same failing connection retried many times a second becomes one line with a counter.
        if var last = log.last, last.app == e.app, last.host == e.host, last.port == e.port,
           last.route == e.route, last.error == e.error, e.error != nil {
            last.count += 1
            last.time = e.time
            log[log.count - 1] = last
            return
        }
        let isIP = ConfigBuilder.isIPv4(e.host) || e.host.contains(":")
        log.append(e)
        // 记录里只有 IP 时，趁这条连接还开着马上问一次内核它连的是哪个域名
        if isIP { lookupHosts() }
        if log.count > 2000 { log.removeFirst(log.count - 2000) }
    }

    private var lookingUpHosts = false
    private func lookupHosts() {
        guard !lookingUpHosts, let api else { return }
        lookingUpHosts = true
        Task { [weak self] in
            let snap = try? await api.connections()
            guard let self else { return }
            // 只用这一刻真实存在的连接来补域名：先按「IP+端口」对，对不上再按 IP。
            // 不用以前攒下的对照表，免得把别的网站的域名安到这条记录上。
            var byIPPort: [String: String] = [:], byIP: [String: String] = [:]
            for c in snap?.connections ?? [] {
                let m = c.metadata
                let h = (m.host?.isEmpty == false ? m.host : nil) ?? (m.sniffHost?.isEmpty == false ? m.sniffHost : nil)
                guard let h, let ip = m.destinationIP, !ip.isEmpty, ip != h else { continue }
                byIP[ip] = h
                if let port = m.destinationPort?.value { byIPPort["\(ip):\(port)"] = h }
            }
            let now = Date()
            for i in self.log.indices.suffix(30) where self.log[i].domain == nil && now.timeIntervalSince(self.log[i].time) < 5 {
                let e = self.log[i]
                if let h = byIPPort["\(e.host):\(e.port)"] ?? byIP[e.host] { self.log[i].domain = h }
            }
            self.lookingUpHosts = false
        }
    }

    private func pollConnections() async {
        guard let api else { return }
        guard let snap = try? await api.connections() else { return }
        let current = snap.connections ?? []
        let currentIDs = Set(current.map(\.id))
        let ended = connections.filter { !currentIDs.contains($0.id) }.map { c -> Connection in
            var c = c; c.endedAt = Date(); return c
        }
        if !ended.isEmpty {
            history.insert(contentsOf: ended.reversed(), at: 0)
            if history.count > 1000 { history.removeLast(history.count - 1000) }
        }
        connections = current.sorted { ($0.start ?? "") > ($1.start ?? "") }
        if let (u, d) = lastTotals {
            upRate = max(0, snap.uploadTotal - u)
            downRate = max(0, snap.downloadTotal - d)
        }
        lastTotals = (snap.uploadTotal, snap.downloadTotal)
        upTotal = snap.uploadTotal
        downTotal = snap.downloadTotal
    }

    func close(_ c: Connection) async { try? await api?.close(connection: c.id) }
    func closeAll() async { try? await api?.closeAll() }

    func delay(for id: UUID) async -> String {
        guard state.isRunning else { return "需先启动" }
        guard let n = names[id], let api else { return "-" }
        do {
            let ms = try await api.delay(proxy: n)
            return ms > 0 ? "\(ms) ms" : "超时"
        } catch { return "失败" }
    }

    func group(for id: UUID) async -> GroupInfo? {
        guard state.isRunning, let n = names[id], let api else { return nil }
        return try? await api.group(n)
    }

    func select(groupID: UUID, node: String) async {
        guard let n = names[groupID], let api else { return }
        try? await api.select(group: n, node: node)
    }

    // MARK: - Install / uninstall (one admin password prompt)

    func install() async throws {
        guard let bin = Bundle.main.url(forResource: "mihomo", withExtension: nil) else {
            throw CoreAPIError(message: "安装包里缺少核心文件 mihomo，请重新打包 Ferry。")
        }
        let ep = endpoint ?? CoreEndpoint(port: 39098, secret: Self.randomSecret())
        try FileManager.default.createDirectory(at: Store.dir, withIntermediateDirectories: true)

        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("ferry-install-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let cfgURL = tmp.appendingPathComponent("config.yaml")
        try ConfigBuilder.idleConfig(controllerPort: ep.port, secret: ep.secret).write(to: cfgURL, atomically: true, encoding: .utf8)

        let plist: [String: Any] = [
            "Label": Self.label,
            "ProgramArguments": ["\(Self.supportDir)/mihomo", "-d", "\(Self.supportDir)/home", "-f", "\(Self.supportDir)/home/config.yaml"],
            "RunAtLoad": true,
            "KeepAlive": true,
            "Umask": 0o077,   // 内核写出的文件（订阅缓存里有节点密码）只有 root 能读
            "StandardOutPath": Self.logPath,
            "StandardErrorPath": Self.logPath,
        ]
        let plistURL = tmp.appendingPathComponent("core.plist")
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: plistURL)

        // 这三个文件在输密码期间放在当前用户能写的地方。把它们此刻的校验和写进安装脚本，
        // root 装完后核对；对不上说明中途被别的程序换过，直接中止并撤掉。
        let sums = try [bin, cfgURL, plistURL].map { try Self.sha256(of: $0) }
        let D = Self.supportDir
        let B = sh(D + "/mihomo"), C = sh(D + "/home/config.yaml"), P = sh(Self.plistPath)
        let Bn = sh(D + "/mihomo.new"), Cn = sh(D + "/home/config.yaml.new"), Pn = sh(D + "/core.plist.new")
        let Bb = sh(D + "/mihomo.bak"), Cb = sh(D + "/home/config.yaml.bak"), Pb = sh(D + "/core.plist.bak")
        // 先把新文件放到旁边、核对无误，再停旧服务、换文件、起新服务；
        // 中途任何一步失败都把旧文件放回去并重新拉起旧服务，不会停在「没有后台服务」的状态。
        let script = """
        check() { [ "$(/usr/bin/shasum -a 256 "$1" | /usr/bin/cut -d' ' -f1)" = "$2" ]; }
        mkdir -p \(sh(D + "/home")) /Library/Logs/Ferry || exit 1
        touch \(sh(Self.logPath)) && chmod 644 \(sh(Self.logPath))   # 设置里的「打开日志」要能读
        cp -f \(sh(bin.path)) \(Bn) && cp -f \(sh(cfgURL.path)) \(Cn) && cp -f \(sh(plistURL.path)) \(Pn) || { rm -f \(Bn) \(Cn) \(Pn); exit 1; }
        if ! check \(Bn) \(sums[0]) || ! check \(Cn) \(sums[1]) || ! check \(Pn) \(sums[2]); then
          rm -f \(Bn) \(Cn) \(Pn)
          echo "安装文件在授权期间被改动，已中止" >&2
          exit 1
        fi
        chown root:wheel \(Bn) \(Cn) \(Pn); chmod 755 \(Bn); chmod 600 \(Cn); chmod 644 \(Pn)
        xattr -c \(Bn) 2>/dev/null || true
        launchctl bootout system/\(Self.label) 2>/dev/null || true
        sleep 1
        rm -f \(Bb) \(Cb) \(Pb)
        [ -f \(B) ] && cp -pf \(B) \(Bb)
        [ -f \(C) ] && cp -pf \(C) \(Cb)
        [ -f \(P) ] && cp -pf \(P) \(Pb)
        if mv -f \(Bn) \(B) && mv -f \(Cn) \(C) && mv -f \(Pn) \(P) \\
           && chown -R root:wheel \(sh(D)) && chmod 755 \(sh(D)) && chmod -R go-rwx \(sh(D + "/home")) \\
           && launchctl bootstrap system \(P); then
          rm -f \(Bb) \(Cb) \(Pb)
          exit 0
        fi
        launchctl bootout system/\(Self.label) 2>/dev/null || true
        rm -f \(Bn) \(Cn) \(Pn)
        if [ -f \(Bb) ]; then mv -f \(Bb) \(B); else rm -f \(B); fi
        if [ -f \(Cb) ]; then mv -f \(Cb) \(C); else rm -f \(C); fi
        if [ -f \(Pb) ]; then mv -f \(Pb) \(P); launchctl bootstrap system \(P) 2>/dev/null || true; else rm -f \(P); fi
        echo "安装没有成功，已恢复成安装前的状态" >&2
        exit 1
        """
        try await runAsAdmin(script, prompt: "Ferry 需要安装一个后台服务来接管网络流量（只需要一次）。")

        endpoint = ep
        // 先建好只有自己能读的空文件再写内容，密钥不会有一瞬间是别人可读的
        FileManager.default.createFile(atPath: endpointURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
        try JSONEncoder().encode(ep).write(to: endpointURL)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: endpointURL.path)

        // wait for the controller to come up
        let api = CoreAPI(ep)
        for _ in 0..<40 {
            if let v = try? await api.version() { coreVersion = v; state = .stopped; return }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        throw CoreAPIError(message: "后台服务已安装，但没有启动成功。日志：\(Self.logPath)")
    }

    func uninstall() async {
        let script = """
        launchctl bootout system/\(Self.label) 2>/dev/null || true
        rm -f \(sh(Self.plistPath))
        rm -rf \(sh(Self.supportDir))
        """
        do {
            try await runAsAdmin(script, prompt: "Ferry 将卸载后台服务。")
            state = .notInstalled
            connections = []
            coreVersion = nil
            lastAppliedYAML = nil; lastProfile = nil; health = nil; wantRunning = false; epoch += 1
            upRate = 0; downRate = 0; lastTotals = nil
            UserDefaults.standard.set(false, forKey: "wasRunning")
        } catch {
            lastError = error.localizedDescription
        }
    }

    func reinstall() async {
        if case .busy = state { return }   // 已经在安装/启动/停止
        state = .busy("正在重新安装…")
        do { try await install() } catch {
            lastError = error.localizedDescription
            state = isInstalled ? .stopped : .notInstalled   // 不能停在「正在重新安装」
        }
        if case .busy = state { state = .stopped }
        await refresh()
    }

    // MARK: - Helpers

    private func sh(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    /// True when a real network interface has a public IPv6 address (2000::/3).
    static func hostHasIPv6() -> Bool {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0 else { return false }
        defer { freeifaddrs(head) }
        var p = head
        while let a = p {
            defer { p = a.pointee.ifa_next }
            guard let sa = a.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET6) else { continue }
            let name = String(cString: a.pointee.ifa_name)
            if name.hasPrefix("utun") || name.hasPrefix("lo") { continue }   // 虚拟网卡和回环不算
            let first = sa.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee.sin6_addr.__u6_addr.__u6_addr8.0 }
            if first & 0xE0 == 0x20 { return true }
        }
        return false
    }

    static func sha256(of url: URL) throws -> String {
        SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
    }

    static func randomSecret() -> String {
        (0..<32).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
    }

    private func runAsAdmin(_ script: String, prompt: String) async throws {
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        }
        let apple = "do shell script \"\(esc(script))\" with prompt \"\(esc(prompt))\" with administrator privileges"
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            DispatchQueue.global().async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                p.arguments = ["-e", apple]
                let err = Pipe()
                p.standardError = err
                p.standardOutput = Pipe()
                do {
                    try p.run()
                    p.waitUntilExit()
                    if p.terminationStatus == 0 {
                        cont.resume()
                    } else {
                        let msg = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                        if msg.contains("-128") {
                            cont.resume(throwing: CoreAPIError(message: "已取消授权。"))
                        } else {
                            cont.resume(throwing: CoreAPIError(message: "安装失败：\(msg.trimmingCharacters(in: .whitespacesAndNewlines))"))
                        }
                    }
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }
}
