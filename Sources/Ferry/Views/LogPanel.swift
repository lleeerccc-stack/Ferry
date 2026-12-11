import SwiftUI
import AppKit

/// One line of the connection log at the bottom of the window.
struct LogEntry: Identifiable, Equatable {
    var id: Int
    var time: Date
    var app: String
    var host: String      // domain when known, otherwise IP
    var port: String
    var route: String     // already in the app's words: 直连 / 屏蔽 / line name
    var error: String?
    var count = 1
    /// Domain behind `host` when `host` is an IP, fixed once known (never rewritten by later connections).
    var domain: String?

    var blocked: Bool { route == "屏蔽" }

    /// Parses one payload line of the core's log stream. Returns nil for lines that are not about a connection.
    static func parse(_ payload: String, id: Int, now: Date = Date()) -> LogEntry? {
        let src = #"([^\s(]+)(?:\((.*?)\))?"#
        if let m = firstMatch(#"^\[(?:TCP|UDP)\] "# + src + #" --> (\S+) match .* using (.+)$"#, payload) {
            let (h, p) = split(m[3])
            return LogEntry(id: id, time: now, app: appName(m[2]), host: h, port: p, route: routeName(m[4]), error: nil)
        }
        if let m = firstMatch(#"^\[(?:TCP|UDP)\] dial (.+?) \(match .*?\) "# + src + #" --> (\S+) error: (.*)$"#, payload) {
            let (h, p) = split(m[4])
            return LogEntry(id: id, time: now, app: appName(m[3]), host: h, port: p, route: routeName(m[1]), error: errorText(m[5]))
        }
        return nil
    }

    private static func firstMatch(_ pattern: String, _ s: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        return (0..<m.numberOfRanges).map { i in
            Range(m.range(at: i), in: s).map { String(s[$0]) } ?? ""
        }
    }

    private static func appName(_ s: String) -> String { s.isEmpty ? "未知程序" : s }

    private static func split(_ hostPort: String) -> (String, String) {
        guard let i = hostPort.lastIndex(of: ":") else { return (hostPort, "") }
        var h = String(hostPort[..<i])
        if h.hasPrefix("["), h.hasSuffix("]") { h = String(h.dropFirst().dropLast()) }   // [IPv6]:端口
        return (h, String(hostPort[hostPort.index(after: i)...]))
    }

    static func routeName(_ s: String) -> String {
        switch s {
        case "DIRECT": return "直连"
        case "REJECT", "REJECT-DROP": return "屏蔽"
        default:
            // 代理链在内核里叫「链名·第几跳·代理名」，这里只显示链名
            if let r = s.range(of: #"·\d+·.*$"#, options: .regularExpression) { return String(s[..<r.lowerBound]) }
            return s
        }
    }

    private static func errorText(_ s: String) -> String {
        if s.contains("connection refused") { return "对方拒绝连接" }
        if s.contains("timeout") || s.contains("deadline exceeded") { return "连接超时" }
        if s.contains("no route to host") || s.contains("network is unreachable") { return "网络不通" }
        if s.contains("connection reset") { return "连接被重置" }
        if s.contains("no such host") { return "找不到网址" }
        return s.components(separatedBy: ": ").last ?? s
    }
}

/// Proxifier-style resizable log drawer at the bottom of the Apps view.
struct LogPanel: View {
    @EnvironmentObject var core: CoreManager
    @AppStorage("logCollapsed") private var collapsed = true
    @AppStorage("logPanelHeight") private var panelHeight: Double = 160
    @State private var hoveringList = false
    @State private var hoveringHandle = false
    @State private var dragStartHeight: Double?

    private static let timeFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    private var failedCount: Int {
        core.log.filter { $0.error != nil }.count
    }

    var body: some View {
        VStack(spacing: 0) {
            // Draggable resize bar when expanded
            if !collapsed {
                ZStack {
                    Divider()
                    Capsule()
                        .fill(Color.secondary.opacity(hoveringHandle || dragStartHeight != nil ? 0.55 : 0.22))
                        .frame(width: 34, height: 3)
                }
                .frame(height: 7)
                .contentShape(Rectangle())
                .onHover { inside in
                    hoveringHandle = inside
                    if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() }
                }
                .gesture(
                    DragGesture(coordinateSpace: .global)
                        .onChanged { v in
                            if dragStartHeight == nil { dragStartHeight = panelHeight }
                            let next = (dragStartHeight ?? panelHeight) - v.translation.height
                            panelHeight = min(320, max(100, next))
                        }
                        .onEnded { _ in dragStartHeight = nil }
                )
            } else {
                Divider()
            }

            // Header bar
            HStack(spacing: 8) {
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) { collapsed.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.secondary)
                            .frame(width: 10)
                        Text("连接记录")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if !core.log.isEmpty {
                    Text("\(core.log.count) 条")
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                if failedCount > 0 {
                    RoutePill(text: "失败 \(failedCount)", color: .red)
                }

                Spacer()

                if !collapsed {
                    Button("清空") { core.log.removeAll() }
                        .controlSize(.mini)
                        .disabled(core.log.isEmpty)
                } else if core.log.isEmpty {
                    Text(core.state.isRunning ? "仅记录走代理与屏蔽的连接" : "未接管")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, FerryTheme.pagePadding)
            .padding(.vertical, 6)
            .background(FerryTheme.subtleSurface)

            if !collapsed {
                Divider()
                if core.log.isEmpty {
                    Text(core.state.isRunning ? "暂无走代理或被屏蔽的连接（直连流量不在此显示）" : "开始接管后，走了代理或被屏蔽的连接会记在这里")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 82)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 2) {
                                ForEach(core.log) { e in
                                    LogRowView(entry: e, timeString: Self.timeFormat.string(from: e.time))
                                        .id(e.id)
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                        }
                        .frame(height: panelHeight)
                        .onHover { hoveringList = $0 }
                        .onAppear { if let last = core.log.last { proxy.scrollTo(last.id, anchor: .bottom) } }
                        .onChange(of: core.log.last) { last in
                            if !hoveringList, let last { proxy.scrollTo(last.id, anchor: .bottom) }
                        }
                    }
                }
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
    }
}

private struct LogRowView: View {
    var entry: LogEntry
    var timeString: String
    @State private var hovering = false

    var body: some View {
        let host = entry.domain ?? entry.host
        let routeColor = FerryTheme.routeColor(entry.route, hasError: entry.error != nil)
        HStack(spacing: 8) {
            Text(timeString)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.tertiary)
                .frame(width: 56, alignment: .leading)

            Text(entry.app)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
                .frame(width: 138, alignment: .leading)

            Image(systemName: "arrow.right")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.tertiary)

            Text(entry.port.isEmpty ? host : "\(host):\(entry.port)")
                .font(.system(size: 12))
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer(minLength: 8)

            if entry.count > 1 {
                Text("×\(entry.count)")
                    .font(.system(size: 10.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(Color.primary.opacity(0.06)))
            }

            if let err = entry.error {
                RoutePill(text: "\(entry.route) · \(err)", color: .red)
            } else {
                RoutePill(text: entry.route, color: routeColor)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(hovering ? FerryTheme.hoverFill : Color.clear)
        )
        .textSelection(.enabled)
        .onHover { hovering = $0 }
    }
}
