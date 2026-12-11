import SwiftUI
import AppKit
import ServiceManagement
import UniformTypeIdentifiers

struct SettingsView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var core: CoreManager
    @State private var portText = ""
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var confirmUninstall = false

    var s: Binding<Settings> { $store.profile.settings }

    var body: some View {
        Form {
            Section {
                Picker("工作模式", selection: s.mode) {
                    ForEach(RunMode.allCases) { Text($0.label).tag($0) }
                }
                Text(store.profile.settings.mode == .tun
                     ? "接管本机所有应用的流量（包括不支持代理设置的应用）。使用前请关闭其他代理软件的 TUN / 增强模式。"
                     : "只开放本地代理端口，需要在应用里手动把代理设置为 127.0.0.1:\(String(store.profile.settings.mixedPort))。")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    TextField("本地代理端口（HTTP + SOCKS5）", text: $portText)
                        .onSubmit(commitPort)
                    Button("应用", action: commitPort).disabled(Int(portText) == store.profile.settings.mixedPort)
                }
                Toggle("允许局域网设备连接本地端口", isOn: s.allowLAN)
            } header: { Text("接管方式") }

            Section {
                Toggle("DNS 通过 Ferry 解析（推荐，防止 DNS 泄露）", isOn: s.fakeIPDNS)
                TextField("上游 DNS 服务器", text: s.dnsServers, axis: .vertical).lineLimit(2...4)
                Toggle("启用 IPv6", isOn: s.ipv6)
            } header: { Text("DNS") }

            Section {
                Toggle("局域网和本机地址始终直连", isOn: s.bypassPrivate)
                Toggle("其他代理软件（Clash Verge、Proxifier 等）始终直连，防止流量绕圈", isOn: s.directKnownProxyApps)
            } header: { Text("内置规则") }

            Section {
                Toggle("登录时自动打开 Ferry", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { v in
                        do {
                            if v { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                        } catch {
                            core.lastError = "设置登录启动失败：\(error.localizedDescription)（请先把 Ferry 放到「应用程序」文件夹）"
                            launchAtLogin = SMAppService.mainApp.status == .enabled
                        }
                    }
                Toggle("打开 Ferry 时恢复上次的接管状态", isOn: s.resumeOnLaunch)
                Toggle("退出 Ferry 时停止接管", isOn: s.stopOnQuit)
                Picker("核心日志级别", selection: s.logLevel) {
                    ForEach(["silent", "error", "warning", "info", "debug"], id: \.self) { Text($0).tag($0) }
                }
            } header: { Text("启动") }

            Section {
                LabeledContent("状态", value: core.state.label)
                LabeledContent("核心版本", value: core.coreVersion ?? "-")
                LabeledContent("日志文件", value: CoreManager.logPath)
                HStack {
                    Button(core.isInstalled ? "重新安装后台服务" : "安装后台服务") { Task { await core.reinstall() } }
                    Button("打开日志") {
                        NSWorkspace.shared.open([URL(fileURLWithPath: CoreManager.logPath)],
                                                withApplicationAt: URL(fileURLWithPath: "/System/Applications/Utilities/Console.app"),
                                                configuration: .init())
                    }
                    Button("卸载后台服务", role: .destructive) { confirmUninstall = true }
                        .disabled(!core.isInstalled)
                }
            } header: { Text("后台服务") } footer: {
                Text("后台服务以管理员权限运行 mihomo 内核，用于创建虚拟网卡接管流量。安装和卸载各需要输入一次管理员密码。")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                HStack {
                    Button("导出配置…", action: exportProfile)
                    Button("导入配置…", action: importProfile)
                    Button("导出内核配置（YAML）…", action: exportYAML)
                }
            } header: { Text("备份") }
        }
        .formStyle(.grouped)
        .onAppear { portText = String(store.profile.settings.mixedPort) }
        .onChange(of: store.profile.settings.mixedPort) { portText = String($0) }   // 导入配置后跟着变
        .onDisappear { if Int(portText) != store.profile.settings.mixedPort { commitPort() } }   // 改了端口直接点「完成」也算数
        .confirmationDialog("卸载后台服务？", isPresented: $confirmUninstall) {
            Button("卸载", role: .destructive) { Task { await core.uninstall() } }
        } message: {
            Text("卸载后 Ferry 将无法接管流量，直到重新安装。你的代理和规则不会被删除。")
        }
    }

    private func commitPort() {
        if let p = Int(portText), (1024...65535).contains(p) {
            store.profile.settings.mixedPort = p
        } else {
            portText = String(store.profile.settings.mixedPort)
            core.lastError = "端口需要在 1024 到 65535 之间。"
        }
    }

    private func exportProfile() {
        let p = NSSavePanel()
        p.nameFieldStringValue = "Ferry 配置.json"
        p.allowedContentTypes = [.json]
        if p.runModal() == .OK, let u = p.url {
            do { try store.export(to: u) } catch { core.lastError = error.localizedDescription }
        }
    }

    private func importProfile() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.json]
        if p.runModal() == .OK, let u = p.url {
            do { try store.importProfile(from: u) } catch { core.lastError = "导入失败：\(error.localizedDescription)" }
        }
    }

    private func exportYAML() {
        let p = NSSavePanel()
        p.nameFieldStringValue = "ferry-core.yaml"
        if p.runModal() == .OK, let u = p.url {
            let r = ConfigBuilder.build(store.profile, controllerPort: 0, secret: "<hidden>")
            do { try r.yaml.write(to: u, atomically: true, encoding: .utf8) } catch { core.lastError = error.localizedDescription }
        }
    }
}
