import SwiftUI
import AppKit

struct ConnectionsView: View {
    @EnvironmentObject var core: CoreManager
    @EnvironmentObject var nav: Nav
    @State private var showHistory = false
    @State private var proxiedOnly = false
    @State private var search = ""
    @State private var selection = Set<String>()

    var rows: [Connection] {
        let src = showHistory ? core.history : core.connections
        let filtered = proxiedOnly ? src.filter { !isDirect($0) } : src
        let s = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !s.isEmpty else { return filtered }
        return filtered.filter {
            $0.appName.lowercased().contains(s)
                || $0.destination.lowercased().contains(s)
                || $0.route.lowercased().contains(s)
                || routeLabel($0).lowercased().contains(s)
                || $0.ruleText.lowercased().contains(s)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                FilterPillButton(title: "正在连", count: core.connections.count, selected: !showHistory) {
                    showHistory = false
                }
                FilterPillButton(title: "已结束", count: core.history.count, selected: showHistory) {
                    showHistory = true
                }

                Divider().frame(height: 16).padding(.horizontal, 2)

                FilterPillButton(title: "仅看代理", selected: proxiedOnly, tint: .accentColor) {
                    proxiedOnly.toggle()
                }

                Spacer(minLength: 8)

                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    TextField("搜索应用、域名、线路", text: $search)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                    if !search.isEmpty {
                        Button { search = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .frame(width: 210)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(FerryTheme.subtleSurface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(FerryTheme.hairline, lineWidth: 0.75)
                )

                if showHistory {
                    Button("清空") { core.history.removeAll() }
                        .controlSize(.small)
                        .disabled(core.history.isEmpty)
                } else {
                    Button("断开全部") { Task { await core.closeAll() } }
                        .controlSize(.small)
                        .disabled(core.connections.isEmpty)
                }
            }
            .padding(.horizontal, FerryTheme.pagePadding)
            .padding(.vertical, 9)

            Divider()

            if !core.state.isRunning && core.connections.isEmpty && core.history.isEmpty {
                EmptyHint(
                    icon: "arrow.left.arrow.right",
                    title: "还没有连接",
                    text: "开始接管后，这里会实时展示每个应用的去向、命中线路与流量。",
                    tint: .secondary
                ) { EmptyView() }
            } else if rows.isEmpty {
                EmptyHint(
                    icon: "line.3.horizontal.decrease.circle",
                    title: proxiedOnly ? "没有走代理的连接" : "没有匹配的连接",
                    text: proxiedOnly ? "取消「仅看代理」可查看全部直连流量。" : "换个关键词试试。",
                    tint: .secondary
                ) {
                    if proxiedOnly || !search.isEmpty {
                        Button("重置筛选") { proxiedOnly = false; search = "" }
                    }
                }
            } else {
                Table(rows, selection: $selection) {
                    TableColumn("应用") { c in
                        HStack(spacing: 7) {
                            if let icon = icon(for: c) {
                                Image(nsImage: icon).resizable().frame(width: 16, height: 16)
                            } else {
                                Image(systemName: "terminal")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 16, height: 16)
                            }
                            Text(c.appName)
                                .font(.system(size: 12.5, weight: .medium))
                                .lineLimit(1)
                        }
                    }
                    .width(min: 120, ideal: 165)

                    TableColumn("目标") { c in
                        Text(c.destination)
                            .font(.system(size: 12))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .width(min: 170, ideal: 260)

                    TableColumn("线路") { c in
                        let label = routeLabel(c)
                        RoutePill(text: label, color: FerryTheme.routeColor(label))
                    }
                    .width(min: 100, ideal: 175)

                    TableColumn("流量") { c in
                        Text(fmtBytes(c.upload + c.download))
                            .font(.system(size: 12))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    .width(76)

                    TableColumn("时长") { c in
                        Text(timeText(c))
                            .font(.system(size: 12))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    .width(62)
                }
                .contextMenu(forSelectionType: String.self) { ids in
                    let picked = rows.filter { ids.contains($0.id) }
                    if let c = picked.first {
                        Button("给「\(c.appName)」单独选线路") {
                            nav.pendingRuleApp = AppRef.fromProcessPath(c.metadata.processPath, name: c.metadata.process)
                            nav.tab = .apps
                        }
                        Button("复制目标地址") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(c.destination, forType: .string)
                        }
                        if let p = c.metadata.processPath, !p.isEmpty {
                            Button("在访达中显示程序") { NSWorkspace.shared.selectFile(p, inFileViewerRootedAtPath: "") }
                        }
                    }
                    if !showHistory {
                        Divider()
                        Button("断开连接") { for c in picked { Task { await core.close(c) } } }
                    }
                }
            }
        }
    }

    private func isDirect(_ c: Connection) -> Bool {
        let label = routeLabel(c)
        return label.isEmpty || label == "直连"
    }

    /// The core reports its own names; show the words used elsewhere in the app.
    private func routeLabel(_ c: Connection) -> String {
        (c.chains ?? []).reversed().map { n -> String in
            switch n {
            case "DIRECT": return "直连"
            case "REJECT", "REJECT-DROP": return "屏蔽"
            default: return n
            }
        }.joined(separator: " → ")
    }

    private func timeText(_ c: Connection) -> String {
        guard let s = c.startDate else { return "-" }
        let end = c.endedAt ?? Date()
        let sec = max(0, Int(end.timeIntervalSince(s)))
        if sec < 60 { return "\(sec)s" }
        if sec < 3600 { return "\(sec / 60)m\(sec % 60)s" }
        return "\(sec / 3600)h\(sec % 3600 / 60)m"
    }

    private func icon(for c: Connection) -> NSImage? {
        guard let p = c.metadata.processPath, let r = p.range(of: ".app/") else { return nil }
        return IconCache.shared.icon(String(p[..<r.lowerBound]) + ".app")
    }
}

final class IconCache {
    static let shared = IconCache()
    private var cache: [String: NSImage] = [:]
    func icon(_ path: String) -> NSImage {
        if let i = cache[path] { return i }
        let i = NSWorkspace.shared.icon(forFile: path)
        cache[path] = i
        return i
    }
}
