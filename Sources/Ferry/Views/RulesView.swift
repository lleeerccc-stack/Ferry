import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - Rule editor

struct RuleEditor: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @State var rule: Rule
    var isNew: Bool
    var onSave: (Rule) -> Void
    @State private var processName = ""

    var body: some View {
        SheetScaffold(
            title: isNew ? "添加分流规则" : "编辑分流规则",
            subtitle: "按应用、域名、IP 或端口精细分流"
        ) {
            Form {
                Section {
                    TextField("规则名称", text: $rule.name)
                    Toggle("启用此规则", isOn: $rule.enabled)
                }

                Section {
                    if rule.apps.isEmpty {
                        Text("任意应用")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(rule.apps) { a in
                        HStack(spacing: 10) {
                            AppIcon(app: a, size: 24)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(a.display).font(.system(size: 13, weight: .medium))
                                Text(a.kind == .bundle ? a.value : "进程名")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Spacer()
                            Button(role: .destructive) { rule.apps.removeAll { $0.id == a.id } } label: {
                                Image(systemName: "minus.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                    HStack(spacing: 8) {
                        Button("选择应用…", action: pickApp)
                        Menu("正在运行的应用") {
                            ForEach(runningApps(), id: \.self) { path in
                                Button((path as NSString).lastPathComponent.replacingOccurrences(of: ".app", with: "")) {
                                    addApp(.bundle(path: path))
                                }
                            }
                        }
                        .fixedSize()
                    }
                    HStack(spacing: 8) {
                        TextField("或输入进程名（如 curl、git、ssh）", text: $processName)
                            .onSubmit(commitProcessName)
                        Button("添加", action: commitProcessName)
                            .disabled(processName.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                } header: {
                    Text("应用")
                } footer: {
                    Text("选择 .app 时会自动覆盖它的所有子进程（如浏览器 Helper）。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section {
                    TextField("目标主机", text: $rule.hosts, prompt: Text("留空表示任意，如 *.google.com; github.com; 8.8.8.0/24"), axis: .vertical)
                        .lineLimit(2...5)
                    TextField("目标端口", text: $rule.ports, prompt: Text("留空表示任意，如 443; 8000-9000"))
                } header: {
                    Text("目标（可选）")
                } footer: {
                    Text("多个条目用分号或换行分隔；填写 google.com 同时匹配其子域名。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("线路") {
                    TargetPicker(title: "走哪条线路", target: $rule.target, profile: store.profile)
                }
            }
            .formStyle(.grouped)
        } footer: {
            if !hasCondition {
                Text("至少需要一个条件（应用、主机或端口）")
                    .font(.caption)
                    .foregroundStyle(.orange)
            } else if !badTokens.isEmpty {
                Text("无法识别：\(badTokens.joined(separator: "、"))")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .lineLimit(2)
            }
            Spacer()
            Button("取消") { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button("保存") {
                commitProcessName()   // 进程名输了没点「添加」也算数
                onSave(rule)
                dismiss()
            }
            .keyboardShortcut(.defaultAction)
            .disabled(!hasCondition || !badTokens.isEmpty)
        }
        .frame(width: 560, height: 620)
    }

    private func commitProcessName() {
        let n = processName.trimmingCharacters(in: .whitespaces)
        if !n.isEmpty { addApp(.process(n)); processName = "" }
    }

    /// Host / port entries the config builder would not understand; saving is blocked until they are fixed.
    var badTokens: [String] {
        ConfigBuilder.tokens(rule.hosts).filter { ConfigBuilder.hostCondition($0) == nil }
            + ConfigBuilder.tokens(rule.ports).filter { ConfigBuilder.portCondition($0) == nil }
    }

    var hasCondition: Bool {
        !processName.trimmingCharacters(in: .whitespaces).isEmpty
            || !rule.apps.isEmpty
            || !ConfigBuilder.tokens(rule.hosts).isEmpty
            || !ConfigBuilder.tokens(rule.ports).isEmpty
    }

    private func addApp(_ a: AppRef) {
        guard !rule.apps.contains(where: { $0.kind == a.kind && $0.value == a.value }) else { return }
        rule.apps.append(a)
        if rule.name == "新规则" { rule.name = a.display }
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
            for u in panel.urls { addApp(.bundle(path: u.resolvingSymlinksInPath().path)) }
        }
    }

    private func runningApps() -> [String] {
        let paths = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .filter { $0.bundleIdentifier != Bundle.main.bundleIdentifier }
            .compactMap { $0.bundleURL?.resolvingSymlinksInPath().path }
        return Array(Set(paths)).sorted { ($0 as NSString).lastPathComponent.localizedCompare(($1 as NSString).lastPathComponent) == .orderedAscending }
    }
}

struct AppIcon: View {
    var app: AppRef
    var size: CGFloat = 24

    var body: some View {
        Group {
            if app.kind == .bundle {
                Image(nsImage: IconCache.shared.icon(app.value))
                    .resizable()
                    .interpolation(.high)
            } else {
                IconBadge(systemName: "terminal", color: .secondary, size: size, iconSize: size * 0.46)
            }
        }
        .frame(width: size, height: size)
    }
}
