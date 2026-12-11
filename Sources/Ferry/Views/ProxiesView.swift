import SwiftUI
import AppKit

// MARK: - Proxy editor

struct ProxyEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var proxy: ProxyServer
    var isNew: Bool
    var onSave: (ProxyServer) -> Void
    @State private var portText = ""

    init(proxy: ProxyServer, isNew: Bool, onSave: @escaping (ProxyServer) -> Void) {
        _proxy = State(initialValue: proxy)
        _portText = State(initialValue: String(proxy.port))
        self.isNew = isNew
        self.onSave = onSave
    }

    static let ciphers = ["aes-128-gcm", "aes-256-gcm", "chacha20-ietf-poly1305", "2022-blake3-aes-128-gcm",
                          "2022-blake3-aes-256-gcm", "2022-blake3-chacha20-poly1305", "xchacha20-ietf-poly1305"]

    var body: some View {
        SheetScaffold(
            title: isNew ? "添加代理服务器" : "编辑代理服务器",
            subtitle: "支持 SOCKS5、HTTP(S)、Shadowsocks、Trojan 及本机端口"
        ) {
            Form {
                Section {
                    TextField("名称", text: $proxy.name)
                    Picker("协议类型", selection: $proxy.kind) {
                        ForEach(ProxyKind.allCases) { Text($0.label).tag($0) }
                    }
                    .onChange(of: proxy.kind) { k in
                        if Int(portText) == nil || ProxyKind.allCases.map(\.defaultPort).contains(Int(portText) ?? -1) {
                            portText = String(k.defaultPort)
                        }
                    }
                    TextField("服务器地址", text: $proxy.host, prompt: Text("如 127.0.0.1 或 proxy.example.com"))
                    TextField("端口", text: $portText)
                }

                Section("认证与传输") {
                    switch proxy.kind {
                    case .socks5, .http, .https:
                        TextField("用户名（可选）", text: $proxy.username)
                        SecureField("密码（可选）", text: $proxy.password)
                    case .shadowsocks:
                        Picker("加密方式", selection: $proxy.cipher) {
                            ForEach(Self.ciphers, id: \.self) { Text($0).tag($0) }
                        }
                        SecureField("密码", text: $proxy.password)
                    case .trojan:
                        SecureField("密码", text: $proxy.password)
                    }
                    if proxy.kind == .https || proxy.kind == .trojan {
                        TextField("SNI（可选）", text: $proxy.sni)
                        Toggle("跳过证书验证（不安全）", isOn: $proxy.skipCertVerify)
                    }
                    if proxy.kind != .http && proxy.kind != .https {
                        Toggle("转发 UDP", isOn: $proxy.udp)
                    }
                }
            }
            .formStyle(.grouped)
        } footer: {
            Spacer()
            Button("取消") { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button("保存") {
                proxy.port = Int(portText) ?? proxy.port
                onSave(proxy)
                dismiss()
            }
            .keyboardShortcut(.defaultAction)
            .disabled(!valid)
        }
        .frame(width: 480, height: 470)
    }

    var valid: Bool {
        guard let p = Int(portText), (1...65535).contains(p) else { return false }
        return !proxy.host.trimmingCharacters(in: .whitespaces).isEmpty && !proxy.name.trimmingCharacters(in: .whitespaces).isEmpty
    }
}

// MARK: - Subscriptions

struct SubscriptionEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var sub: Subscription
    var isNew: Bool
    var onSave: (Subscription) -> Void

    var body: some View {
        SheetScaffold(
            title: isNew ? "添加订阅" : "编辑订阅",
            subtitle: "支持 Clash / YAML 订阅地址"
        ) {
            Form {
                Section {
                    TextField("名称", text: $sub.name)
                    TextField("订阅链接", text: $sub.url, prompt: Text("https://…"))
                    Picker("节点选择", selection: $sub.autoSelect) {
                        Text("自动选最快").tag(true)
                        Text("手动选择").tag(false)
                    }
                }
            }
            .formStyle(.grouped)
        } footer: {
            Spacer()
            Button("取消") { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button("保存") {
                onSave(sub)
                dismiss()
            }
            .keyboardShortcut(.defaultAction)
            .disabled(!sub.url.trimmingCharacters(in: .whitespaces).hasPrefix("http") || sub.name.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .frame(width: 480, height: 280)
    }
}
