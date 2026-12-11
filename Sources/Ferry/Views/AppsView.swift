import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// One row per app: which line does it use. The bottom dock covers every other app.
struct AppsView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var nav: Nav
    @State private var editing: Rule?
    @State private var isNew = false

    var hasLine: Bool {
        !store.profile.proxies.isEmpty || !store.profile.subscriptions.isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            if store.profile.rules.isEmpty {
                if hasLine {
                    EmptyHint(
                        icon: "app.badge",
                        title: "还没有单独设置的应用",
                        text: "目前所有应用都走底部的默认线路。把需要分流的应用加进来即可单独指定线路。"
                    ) {
                        addMenu(prominent: true)
                    }
                } else {
                    EmptyHint(
                        icon: "point.topleft.down.to.point.bottomright.curvepath",
                        title: "先添加一条线路",
                        text: "添加代理服务器、订阅链接或本机 Clash 端口（如 127.0.0.1:7897），然后就能按应用分流。"
                    ) {
                        Button("添加线路") { nav.tab = .lines; nav.wantsNewLine = true }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.large)
                    }
                }
            } else {
                HStack(spacing: 8) {
                    Text("分流规则")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Text("\(store.profile.rules.count)")
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.primary.opacity(0.06)))
                    Text("· 靠上优先，可拖动排序")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                    Spacer()
                    addMenu(prominent: false)
                }
                .padding(.horizontal, FerryTheme.pagePadding)
                .padding(.vertical, 8)

                List {
                    ForEach($store.profile.rules) { $rule in
                        RuleRow(
                            rule: $rule,
                            onEdit: { isNew = false; editing = rule },
                            onDelete: { store.profile.rules.removeAll { $0.id == rule.id } }
                        )
                    }
                    .onMove { store.profile.rules.move(fromOffsets: $0, toOffset: $1) }
                }
                .listStyle(.inset)
            }

            defaultTargetDock
        }
        .sheet(item: $editing) { r in
            RuleEditor(rule: r, isNew: isNew) { saved in
                if let i = store.profile.rules.firstIndex(where: { $0.id == saved.id }) {
                    store.profile.rules[i] = saved
                } else {
                    store.profile.rules.insert(saved, at: 0)
                }
            }
            .environmentObject(store)
        }
        .onAppear(perform: consumePending)
        .onChange(of: nav.pendingRuleApp) { _ in consumePending() }
    }

    private var defaultTargetDock: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 12) {
                IconBadge(systemName: "square.grid.2x2", color: .secondary, size: 28, iconSize: 13)
                VStack(alignment: .leading, spacing: 1) {
                    Text("其他所有应用")
                        .font(.system(size: 13, weight: .medium))
                    Text("未匹配上方规则的默认出口")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                HStack(spacing: 10) {
                    Circle()
                        .fill(FerryTheme.targetColor(store.profile.settings.defaultTarget, in: store.profile))
                        .frame(width: 7, height: 7)
                    TargetPicker(title: "", target: $store.profile.settings.defaultTarget, profile: store.profile)
                        .labelsHidden()
                        .frame(width: 184)
                    Color.clear.frame(width: 10, height: 1)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(FerryTheme.subtleSurface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(FerryTheme.hairline, lineWidth: 0.75)
            )
            .padding(.horizontal, FerryTheme.pagePadding)
            .padding(.vertical, 10)
        }
    }

    private func addMenu(prominent: Bool) -> some View {
        Menu {
            let apps = runningApps()
            if !apps.isEmpty {
                Section("正在运行的应用") {
                    ForEach(apps, id: \.self) { path in
                        Button { add(.bundle(path: path)) } label: {
                            Label {
                                Text((path as NSString).lastPathComponent.replacingOccurrences(of: ".app", with: ""))
                            } icon: {
                                Image(nsImage: smallIcon(path))
                            }
                        }
                    }
                }
                Divider()
            }
            Button("从「应用程序」选择…", action: pickApp)
            Button("自定义规则（网址、端口、命令行）…") {
                var r = Rule()
                r.target = preferredTarget
                isNew = true
                editing = r
            }
        } label: {
            Label("添加应用", systemImage: "plus")
        }
        .modifier(OptionalProminentMenu(prominent: prominent))
        .fixedSize()
    }

    /// A newly added app uses the first line the user has, so one click is enough in the common case.
    private var preferredTarget: Target {
        if let p = store.profile.proxies.first { return .proxy(p.id) }
        if let s = store.profile.subscriptions.first { return .subscription(s.id) }
        return .direct
    }

    private func consumePending() {
        guard let app = nav.pendingRuleApp else { return }
        nav.pendingRuleApp = nil
        // 从「实时连接」右键过来的：先打开编辑窗让用户确认线路，点了保存才生效。
        // 这个应用已经有一条单独的规则时，打开那一条。
        let existing = store.profile.rules.first { r in
            r.apps.count == 1 && r.apps[0].kind == app.kind && r.apps[0].value == app.value
                && ConfigBuilder.tokens(r.hosts).isEmpty && ConfigBuilder.tokens(r.ports).isEmpty
        }
        var r = existing ?? Rule()
        if existing == nil {
            r.name = app.display
            r.apps = [app]
            r.target = preferredTarget
        }
        DispatchQueue.main.async {
            isNew = existing == nil
            editing = r
        }
    }

    private func add(_ app: AppRef) {
        let exists = store.profile.rules.contains { r in
            r.apps.count == 1 && r.apps[0].kind == app.kind && r.apps[0].value == app.value
                && ConfigBuilder.tokens(r.hosts).isEmpty && ConfigBuilder.tokens(r.ports).isEmpty
        }
        guard !exists else { return }
        var r = Rule()
        r.name = app.display
        r.apps = [app]
        r.target = preferredTarget
        store.profile.rules.insert(r, at: 0)
    }

    private func pickApp() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.treatsFilePackagesAsDirectories = false
        panel.prompt = "选择"
        if panel.runModal() == .OK {
            for u in panel.urls.reversed() { add(.bundle(path: u.resolvingSymlinksInPath().path)) }
        }
    }

    private func runningApps() -> [String] {
        let me = Bundle.main.bundleURL.path
        let paths = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap { $0.bundleURL?.resolvingSymlinksInPath().path }
            .filter { $0 != me }
        return Array(Set(paths)).sorted {
            ($0 as NSString).lastPathComponent.localizedCompare(($1 as NSString).lastPathComponent) == .orderedAscending
        }
    }

    private func smallIcon(_ path: String) -> NSImage {
        let i = (IconCache.shared.icon(path).copy() as? NSImage) ?? NSImage()
        i.size = NSSize(width: 16, height: 16)
        return i
    }
}

private struct OptionalProminentMenu: ViewModifier {
    var prominent: Bool
    func body(content: Content) -> some View {
        if prominent {
            content.buttonStyle(.borderedProminent).controlSize(.large)
        } else {
            content.controlSize(.small)
        }
    }
}

struct RuleRow: View {
    @EnvironmentObject var store: Store
    @Binding var rule: Rule
    var onEdit: () -> Void
    var onDelete: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.tertiary)
                .frame(width: 12)
                .opacity(hovering ? 0.9 : 0.2)

            Group {
                if rule.apps.count == 1 {
                    AppIcon(app: rule.apps[0], size: 28)
                } else {
                    IconBadge(
                        systemName: rule.apps.isEmpty ? "globe" : "square.stack",
                        color: .secondary,
                        size: 28,
                        iconSize: 13
                    )
                }
            }
            .frame(width: 28, height: 28)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            Toggle("", isOn: $rule.enabled)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
                .help(rule.enabled ? "暂停这条规则" : "启用这条规则")

            Circle()
                .fill(rule.enabled ? FerryTheme.targetColor(rule.target, in: store.profile) : Color.secondary.opacity(0.4))
                .frame(width: 7, height: 7)

            TargetPicker(title: "", target: $rule.target, profile: store.profile)
                .labelsHidden()
                .frame(width: 184)

            Menu {
                Button("编辑条件…", action: onEdit)
                Button(rule.enabled ? "暂停规则" : "启用规则") { rule.enabled.toggle() }
                Divider()
                Button("移除", role: .destructive, action: onDelete)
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
        .opacity(rule.enabled ? 1 : 0.48)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .background(DoubleClickCatcher(action: onEdit))   // 不用 onTapGesture：它会让列表拖不动
    }

    /// Respect custom rule name when the user renamed a single-app rule.
    private var hasCustomName: Bool {
        guard rule.apps.count == 1 else { return false }
        let n = rule.name.trimmingCharacters(in: .whitespaces)
        return !n.isEmpty && n != "新规则" && n != rule.apps[0].display
    }

    var title: String {
        if hasCustomName { return rule.name }
        return rule.apps.count == 1 ? rule.apps[0].display : rule.name
    }

    var subtitle: String {
        var parts: [String] = []
        if !rule.enabled { parts.append("已暂停") }
        if hasCustomName { parts.append(rule.apps[0].display) }
        if rule.apps.count > 1 { parts.append(rule.apps.map(\.display).joined(separator: "、")) }
        let hosts = ConfigBuilder.tokens(rule.hosts)
        if !hosts.isEmpty { parts.append(hosts.joined(separator: "、")) }
        let ports = ConfigBuilder.tokens(rule.ports)
        if !ports.isEmpty { parts.append("端口 " + ports.joined(separator: "、")) }
        return parts.joined(separator: " · ")
    }
}
