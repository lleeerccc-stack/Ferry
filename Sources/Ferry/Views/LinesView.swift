import SwiftUI

/// Proxies, subscriptions and chains in one clean grouped list.
struct LinesView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var core: CoreManager
    @EnvironmentObject var nav: Nav
    @State private var editingProxy: ProxyServer?
    @State private var isNewProxy = false
    @State private var editingSub: Subscription?
    @State private var isNewSub = false
    @State private var editingChain: ProxyChain?
    @State private var isNewChain = false
    @State private var showingNodes: IDBox?
    @State private var delays: [UUID: String] = [:]
    @State private var pendingDelete: PendingDelete?

    struct PendingDelete: Identifiable {
        let id: UUID
        let name: String
        let usedBy: String
        let action: () -> Void
    }

    var totalCount: Int {
        store.profile.proxies.count + store.profile.subscriptions.count + store.profile.chains.count
    }

    var isEmpty: Bool { totalCount == 0 }

    var body: some View {
        VStack(spacing: 0) {
            if isEmpty {
                EmptyHint(
                    icon: "point.topleft.down.to.point.bottomright.curvepath",
                    title: "还没有线路",
                    text: "可以添加代理服务器或订阅链接。正在用 Clash 的话，直接填本机端口（如 127.0.0.1:7897）即可。"
                ) {
                    addMenu(prominent: true)
                }
            } else {
                HStack(spacing: 8) {
                    Text("全部线路")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Text("\(totalCount)")
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.primary.opacity(0.06)))
                    Text("· 双击可编辑")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                    Spacer()
                    addMenu(prominent: false)
                }
                .padding(.horizontal, FerryTheme.pagePadding)
                .padding(.vertical, 8)

                List {
                    if !store.profile.proxies.isEmpty {
                        Section {
                            ForEach(store.profile.proxies) { p in
                                LineRow(
                                    icon: "server.rack",
                                    tint: .accentColor,
                                    name: p.name,
                                    detail: "\(p.kind.label) · \(p.addressText)",
                                    delay: delays[p.id],
                                    onTest: { test(p.id) },
                                    onEdit: { isNewProxy = false; editingProxy = p },
                                    onDelete: { delete(p.id, p.name) { store.profile.proxies.removeAll { $0.id == p.id } } }
                                )
                            }
                        } header: {
                            sectionTitle("代理服务器", count: store.profile.proxies.count)
                        }
                    }

                    if !store.profile.subscriptions.isEmpty {
                        Section {
                            ForEach(store.profile.subscriptions) { s in
                                LineRow(
                                    icon: "tray.and.arrow.down",
                                    tint: .indigo,
                                    name: s.name,
                                    detail: s.autoSelect ? "自动选择最快节点" : "手动选择节点",
                                    delay: nil,
                                    onTest: nil,
                                    extraTitle: "节点",
                                    onExtra: { showingNodes = IDBox(id: s.id) },
                                    onEdit: { isNewSub = false; editingSub = s },
                                    onDelete: { delete(s.id, s.name) { store.profile.subscriptions.removeAll { $0.id == s.id } } }
                                )
                            }
                        } header: {
                            sectionTitle("订阅", count: store.profile.subscriptions.count)
                        }
                    }

                    if !store.profile.chains.isEmpty {
                        Section {
                            ForEach(store.profile.chains) { c in
                                LineRow(
                                    icon: "link",
                                    tint: .teal,
                                    name: c.name,
                                    detail: chainText(c),
                                    delay: delays[c.id],
                                    onTest: c.hops.isEmpty ? nil : { test(c.id) },
                                    onEdit: { isNewChain = false; editingChain = c },
                                    onDelete: { delete(c.id, c.name) { store.profile.chains.removeAll { $0.id == c.id } } }
                                )
                            }
                        } header: {
                            sectionTitle("代理链", count: store.profile.chains.count)
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
        .sheet(item: $editingProxy) { p in
            ProxyEditor(proxy: p, isNew: isNewProxy) { saved in
                if let i = store.profile.proxies.firstIndex(where: { $0.id == saved.id }) {
                    store.profile.proxies[i] = saved
                } else {
                    store.profile.proxies.append(saved)
                }
            }
        }
        .sheet(item: $editingSub) { s in
            SubscriptionEditor(sub: s, isNew: isNewSub) { saved in
                if let i = store.profile.subscriptions.firstIndex(where: { $0.id == saved.id }) {
                    store.profile.subscriptions[i] = saved
                } else {
                    store.profile.subscriptions.append(saved)
                }
            }
        }
        .sheet(item: $editingChain) { c in
            ChainSheet(
                chain: c,
                isNew: isNewChain,
                delay: delays[c.id],
                onTest: isNewChain ? nil : { test(c.id) }
            ) { saved in
                if let i = store.profile.chains.firstIndex(where: { $0.id == saved.id }) {
                    store.profile.chains[i] = saved
                } else {
                    store.profile.chains.append(saved)
                }
            }
            .environmentObject(store)
        }
        .sheet(item: $showingNodes) { box in
            NodesSheet(id: box.id)
                .environmentObject(store)
                .environmentObject(core)
        }
        .alert(item: $pendingDelete) { d in
            Alert(
                title: Text("删除「\(d.name)」？"),
                message: Text("\(d.usedBy)正在使用这条线路。删除后对应流量将被屏蔽，直到改选其他线路。"),
                primaryButton: .destructive(Text("删除"), action: d.action),
                secondaryButton: .cancel(Text("取消"))
            )
        }
        .onAppear(perform: consumeWantsNew)
        .onChange(of: nav.wantsNewLine) { _ in consumeWantsNew() }
    }

    private func sectionTitle(_ title: String, count: Int) -> some View {
        HStack(spacing: 5) {
            Text(title)
            Text("\(count)").monospacedDigit().foregroundStyle(.tertiary)
        }
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(.secondary)
    }

    private func addMenu(prominent: Bool) -> some View {
        Menu {
            Button("代理服务器（SOCKS5、HTTP、本机端口等）") { newProxy() }
            Button("订阅链接") { isNewSub = true; editingSub = Subscription() }
            Divider()
            Button("代理链（串联多跳代理）") {
                var c = ProxyChain()
                c.name = "代理链 \(store.profile.chains.count + 1)"
                isNewChain = true
                editingChain = c
            }
            .disabled(store.profile.proxies.isEmpty && store.profile.subscriptions.isEmpty)
        } label: {
            Label("添加线路", systemImage: "plus")
        }
        .modifier(LinesMenuStyle(prominent: prominent))
        .fixedSize()
    }

    /// Deleting a line that something still uses would silently block that traffic, so ask first.
    private func delete(_ id: UUID, _ name: String, _ action: @escaping () -> Void) {
        var users: [String] = []
        let rules = store.profile.rules.filter { $0.target.ref == id }
        if !rules.isEmpty { users.append(rules.count == 1 ? "「\(rules[0].name)」" : "\(rules.count) 个应用") }
        if store.profile.settings.defaultTarget.ref == id { users.append("「其他所有应用」") }
        let chains = store.profile.chains.filter { c in c.hops.contains { $0.ref == id } }
        if !chains.isEmpty { users.append(chains.count == 1 ? "代理链「\(chains[0].name)」" : "\(chains.count) 条代理链") }
        if users.isEmpty { action() }
        else { pendingDelete = PendingDelete(id: id, name: name, usedBy: users.joined(separator: "、"), action: action) }
    }

    private func newProxy() { isNewProxy = true; editingProxy = ProxyServer() }

    private func consumeWantsNew() {
        if nav.wantsNewLine {
            nav.wantsNewLine = false
            newProxy()
        }
    }

    private func test(_ id: UUID) {
        delays[id] = "…"
        Task { delays[id] = await core.delay(for: id) }
    }

    private func chainText(_ c: ProxyChain) -> String {
        if c.hops.isEmpty { return "还没有添加代理" }
        let names = c.hops.map { hop -> String in
            switch hop.kind {
            case .proxy: return store.profile.proxy(hop.ref)?.name ?? "已删除"
            case .subscription: return store.profile.subscription(hop.ref)?.name ?? "已删除"
            default: return "?"
            }
        }
        return (["本机"] + names + ["目标"]).joined(separator: " → ")
    }
}

private struct LinesMenuStyle: ViewModifier {
    var prominent: Bool
    func body(content: Content) -> some View {
        if prominent {
            content.buttonStyle(.borderedProminent).controlSize(.large)
        } else {
            content.controlSize(.small)
        }
    }
}

struct LineRow: View {
    @EnvironmentObject var core: CoreManager
    var icon: String
    var tint: Color
    var name: String
    var detail: String
    var delay: String?
    var onTest: (() -> Void)?
    var extraTitle: String? = nil
    var onExtra: (() -> Void)? = nil
    var onEdit: () -> Void
    var onDelete: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 12) {
            IconBadge(systemName: icon, color: tint, size: 30, iconSize: 14)

            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                Text(detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 10)

            if let onTest {
                Button(action: onTest) {
                    if let delay {
                        let color = FerryTheme.delayColor(delay)
                        HStack(spacing: 4) {
                            if delay == "…" {
                                ProgressView().controlSize(.mini)
                            } else {
                                Circle().fill(color).frame(width: 6, height: 6)
                            }
                            Text(delay)
                                .font(.system(size: 11.5, weight: .medium))
                                .monospacedDigit()
                        }
                        .foregroundStyle(color)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(color.opacity(0.12)))
                        .overlay(Capsule().strokeBorder(color.opacity(0.24), lineWidth: 0.5))
                    } else {
                        HStack(spacing: 4) {
                            Image(systemName: "bolt.horizontal")
                                .font(.system(size: 10, weight: .medium))
                            Text("测速")
                                .font(.system(size: 11.5, weight: .medium))
                        }
                        .foregroundStyle(core.state.isRunning ? .secondary : .tertiary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Color.primary.opacity(0.05)))
                        .overlay(Capsule().strokeBorder(FerryTheme.hairline, lineWidth: 0.5))
                    }
                }
                .buttonStyle(.plain)
                .disabled(!core.state.isRunning)
                .help(core.state.isRunning ? "点击测试延迟" : "开始接管后才能测速")
            }

            if let extraTitle, let onExtra {
                Button(action: onExtra) {
                    HStack(spacing: 4) {
                        Image(systemName: "list.bullet")
                            .font(.system(size: 10, weight: .medium))
                        Text(extraTitle)
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .foregroundStyle(.indigo)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color.indigo.opacity(0.11)))
                    .overlay(Capsule().strokeBorder(Color.indigo.opacity(0.24), lineWidth: 0.5))
                }
                .buttonStyle(.plain)
            }

            Menu {
                Button("编辑…", action: onEdit)
                if let onTest, core.state.isRunning {
                    Button("测试延迟", action: onTest)
                }
                Divider()
                Button("删除", role: .destructive, action: onDelete)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(hovering ? FerryTheme.hoverFill : Color.clear)
                    )
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(width: 24)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .background(DoubleClickCatcher(action: onEdit))   // 不用 onTapGesture：它会让列表拖不动
    }
}

struct ChainSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @State var chain: ProxyChain
    var isNew: Bool
    var delay: String?
    var onTest: (() -> Void)?
    var onSave: (ProxyChain) -> Void

    private var invalidSubPosition: Bool {
        chain.hops.enumerated().contains { i, h in h.kind == .subscription && i != 0 }
    }

    private var valid: Bool {
        !chain.name.trimmingCharacters(in: .whitespaces).isEmpty && !chain.hops.isEmpty && !invalidSubPosition
    }

    var body: some View {
        SheetScaffold(
            title: isNew ? "新建代理链" : "编辑代理链",
            subtitle: "流量将按顺序依次经过每一跳代理"
        ) {
            ChainEditor(chain: $chain, delay: delay, onTest: onTest)
        } footer: {
            if invalidSubPosition {
                Text("订阅只能放在第 1 跳")
                    .font(.caption)
                    .foregroundStyle(.orange)
            } else if chain.hops.isEmpty {
                Text("请至少添加一跳代理")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("取消") { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button("保存") {
                onSave(chain)
                dismiss()
            }
            .keyboardShortcut(.defaultAction)
            .disabled(!valid)
        }
        .frame(width: 520, height: 500)
    }
}

/// Nodes inside a subscription (only known while the core is running).
struct NodesSheet: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var core: CoreManager
    @Environment(\.dismiss) private var dismiss
    var id: UUID
    @State private var group: GroupInfo?
    @State private var loaded = false
    @State private var search = ""

    private var filteredNodes: [String] {
        let all = group?.all ?? []
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return all }
        return all.filter { $0.lowercased().contains(q) }
    }

    var body: some View {
        SheetScaffold(
            title: store.profile.subscription(id)?.name ?? "订阅节点",
            subtitle: subtitleText
        ) {
            VStack(spacing: 0) {
                if let all = group?.all, all.count > 8 {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        TextField("筛选节点", text: $search)
                            .textFieldStyle(.plain)
                        if !search.isEmpty {
                            Button { search = "" } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.tertiary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(FerryTheme.subtleSurface)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(FerryTheme.hairline, lineWidth: 0.75)
                    )
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    Divider()
                }

                Group {
                    if !core.state.isRunning {
                        EmptyHint(
                            icon: "bolt.slash",
                            title: "尚未开始接管",
                            text: "开始接管后，这里会列出订阅里的所有可用节点。",
                            tint: .secondary
                        ) { EmptyView() }
                    } else if let g = group, g.all != nil {
                        List(filteredNodes, id: \.self) { n in
                            let isCurrent = n == g.now
                            HStack(spacing: 10) {
                                Image(systemName: isCurrent ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(isCurrent ? Color.accentColor : Color.secondary.opacity(0.5))
                                Text(n)
                                    .font(.system(size: 13, weight: isCurrent ? .medium : .regular))
                                    .lineLimit(1)
                                Spacer()
                                if isCurrent {
                                    RoutePill(text: "当前", color: .accentColor)
                                }
                            }
                            .padding(.vertical, 2)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                guard g.type == "Selector" else { return }
                                Task { await core.select(groupID: id, node: n); await load() }
                            }
                        }
                        .listStyle(.inset)
                    } else if loaded {
                        VStack(spacing: 10) {
                            Text("暂未拉取到节点，订阅下载可能需要几秒。")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                            Button("重新获取") { Task { await load() } }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ProgressView()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
        } footer: {
            if let g = group, g.type != "Selector", g.all != nil {
                Text("自动测速模式（当前：\(g.now ?? "-")），可在编辑里切换为手动")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Button("完成") { dismiss() }
                .keyboardShortcut(.defaultAction)
        }
        .frame(width: 480, height: 500)
        .task { await load() }
    }

    private var subtitleText: String? {
        guard let g = group, let all = g.all else { return nil }
        return "共 \(all.count) 个节点 · \(g.type == "Selector" ? "点击即可切换" : "自动选择最快")"
    }

    private func load() async {
        group = await core.group(for: id)
        loaded = true
    }
}
