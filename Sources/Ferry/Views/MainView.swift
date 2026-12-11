import SwiftUI

enum Tab: String, CaseIterable, Identifiable {
    case apps, lines, activity
    var id: String { rawValue }
    var title: String {
        switch self {
        case .apps: return "应用"
        case .lines: return "线路"
        case .activity: return "实时连接"
        }
    }
}

final class Nav: ObservableObject {
    @Published var tab: Tab = .apps
    /// Set by the activity view: add a row for this app on the Apps tab.
    @Published var pendingRuleApp: AppRef?
    /// Set by the Apps tab when there is no line yet: open the "add proxy" sheet on the Lines tab.
    @Published var wantsNewLine = false
}

struct MainView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var core: CoreManager
    @StateObject private var nav = Nav()
    @State private var showSettings = false

    private var activeWarnings: [String] {
        core.warnings + [core.health].compactMap { $0 }
    }

    var body: some View {
        VStack(spacing: 0) {
            StatusDeck()
                .padding(.horizontal, FerryTheme.pagePadding)
                .padding(.top, 12)
                .padding(.bottom, activeWarnings.isEmpty ? 12 : 8)

            if !activeWarnings.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(activeWarnings, id: \.self) { w in
                        HStack(alignment: .top, spacing: 7) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 12))
                                .padding(.top, 1)
                            Text(w)
                                .font(.callout)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .foregroundStyle(.orange)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.orange.opacity(0.09))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.orange.opacity(0.24), lineWidth: 0.75)
                )
                .padding(.horizontal, FerryTheme.pagePadding)
                .padding(.bottom, 10)
            }

            Divider()

            Group {
                switch nav.tab {
                case .apps: AppsView()
                case .lines: LinesView()
                case .activity: ConnectionsView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .environmentObject(nav)

            // 连接记录常驻于「应用」页底部，支持拖拽调节高度与折叠
            if nav.tab == .apps { LogPanel() }
        }
        .navigationTitle("Ferry")
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("", selection: $nav.tab) {
                    ForEach(Tab.allCases) { t in
                        Text(t.title).tag(t)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 260)
            }
            ToolbarItem(placement: .automatic) {
                Spacer()
            }
            ToolbarItem(placement: .primaryAction) {
                Button { showSettings = true } label: {
                    Image(systemName: "gearshape")
                }
                .help("设置 (⌘,)")
                .keyboardShortcut(",", modifiers: .command)
            }
        }
        .sheet(isPresented: $showSettings) {
            SheetScaffold(title: "设置", subtitle: "接管模式、DNS 与后台服务") {
                SettingsView()
            } footer: {
                Spacer()
                Button("完成") { showSettings = false }
                    .keyboardShortcut(.defaultAction)
            }
            .frame(width: 600, height: 600)
            .environmentObject(store)
            .environmentObject(core)
        }
        .alert("设置文件读不出来", isPresented: Binding(get: { store.loadProblem != nil }, set: { if !$0 { store.loadProblem = nil } })) {
            Button("好") { store.loadProblem = nil }
        } message: { Text(store.loadProblem ?? "") }
        .alert("出错了", isPresented: Binding(get: { core.lastError != nil }, set: { if !$0 { core.lastError = nil } })) {
            Button("好") { core.lastError = nil }
        } message: {
            Text(core.lastError ?? "")
        }
    }
}

// MARK: - Top Status Deck

struct StatusDeck: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var core: CoreManager

    private var isError: Bool {
        if case .error = core.state { return true }
        return false
    }

    private var statusColor: Color {
        if core.state.isRunning { return .green }
        if isError { return .red }
        return .secondary
    }

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(iconFill)
                    .frame(width: 42, height: 42)
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(core.state.isRunning ? Color.white.opacity(0.18) : FerryTheme.hairline, lineWidth: 0.75)
                    )
                Image(systemName: "ferry.fill")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(core.state.isRunning || isError ? Color.white : Color.secondary)
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    StatusDot(color: statusColor, active: core.state.isRunning)
                    Text(title)
                        .font(.system(size: 15, weight: .semibold))
                    if core.state.isRunning {
                        RoutePill(
                            text: store.profile.settings.mode == .tun
                                ? "全局接管"
                                : "端口 :\(store.profile.settings.mixedPort)",
                            color: .green
                        )
                    }
                }
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(isError ? .red : .secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 12)

            if core.state.isRunning {
                HStack(spacing: 14) {
                    VStack(alignment: .trailing, spacing: 2) {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.up")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.tertiary)
                            Text(fmtRate(core.upRate))
                        }
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.down")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.tertiary)
                            Text(fmtRate(core.downRate))
                        }
                    }
                    .font(.system(size: 11.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)

                    Divider().frame(height: 26)

                    VStack(alignment: .trailing, spacing: 1) {
                        Text("\(core.connections.count)")
                            .font(.system(size: 14, weight: .semibold))
                            .monospacedDigit()
                        Text("活跃连接")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                    .frame(minWidth: 42, alignment: .trailing)
                }
                .padding(.trailing, 4)
            }

            StartStopButton()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(
            RoundedRectangle(cornerRadius: FerryTheme.cardRadius, style: .continuous)
                .fill(FerryTheme.surfaceFill)
                .overlay(
                    RoundedRectangle(cornerRadius: FerryTheme.cardRadius, style: .continuous)
                        .fill(cardTint)
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: FerryTheme.cardRadius, style: .continuous)
                .strokeBorder(cardBorder, lineWidth: 0.75)
        )
    }

    private var iconFill: AnyShapeStyle {
        if core.state.isRunning { return AnyShapeStyle(FerryTheme.runningGradient) }
        if isError { return AnyShapeStyle(Color.red.opacity(0.85)) }
        return AnyShapeStyle(Color.primary.opacity(0.06))
    }

    private var cardTint: Color {
        if core.state.isRunning { return Color.green.opacity(0.045) }
        if isError { return Color.red.opacity(0.045) }
        return Color.clear
    }

    private var cardBorder: Color {
        if core.state.isRunning { return Color.green.opacity(0.24) }
        if isError { return Color.red.opacity(0.28) }
        return FerryTheme.hairline
    }

    var title: String {
        switch core.state {
        case .running: return "正在接管"
        case .busy(let s): return s
        case .error: return "服务异常"
        case .checking: return "检查中…"
        case .stopped, .notInstalled: return "未开启"
        }
    }

    var subtitle: String {
        let s = store.profile.settings
        switch core.state {
        case .running:
            return s.mode == .tun
                ? "所有应用流量按下方规则分流"
                : "请在应用内将代理设为 127.0.0.1:\(s.mixedPort)"
        case .notInstalled:
            return "点击右侧开始，首次启动需要输入一次管理员密码"
        case .stopped:
            return "点击右侧按钮启动接管"
        case .error(let e):
            return e
        case .busy, .checking:
            return "正在同步后台服务状态…"
        }
    }
}

struct StartStopButton: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var core: CoreManager

    var body: some View {
        if case .busy = core.state {
            ProgressView()
                .controlSize(.small)
                .frame(width: 88, height: 30)
        } else if core.state.isRunning {
            Button { Task { await core.stop() } } label: {
                Text("停止").frame(minWidth: 68)
            }
            .controlSize(.large)
            .keyboardShortcut("r")
        } else {
            Button { Task { await core.start(store.profile) } } label: {
                Text("开始接管").frame(minWidth: 74)
            }
            .controlSize(.large)
            .buttonStyle(.borderedProminent)
            .keyboardShortcut("r")
        }
    }
}

// MARK: - Shared

struct TargetPicker: View {
    var title: String
    @Binding var target: Target
    var profile: Profile

    var body: some View {
        Picker(title, selection: $target) {
            ForEach(profile.targetChoices, id: \.1) { item in
                Text(item.0).tag(item.1)
            }
            if !profile.targetChoices.contains(where: { $0.1 == target }) {
                Text(profile.label(for: target)).tag(target)
            }
        }
    }
}

/// Small helper for sheets that edit something identified only by its id.
struct IDBox: Identifiable { let id: UUID }

struct EmptyHint<Actions: View>: View {
    var icon: String
    var title: String
    var text: String
    var tint: Color = .accentColor
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        VStack(spacing: 12) {
            IconBadge(systemName: icon, color: tint, size: 54, iconSize: 24)
            VStack(spacing: 5) {
                Text(title)
                    .font(.system(size: 16, weight: .semibold))
                Text(text)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 400)
            }
            actions().padding(.top, 4)
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
