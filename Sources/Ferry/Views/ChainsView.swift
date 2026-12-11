import SwiftUI

struct ChainEditor: View {
    @EnvironmentObject var store: Store
    @Binding var chain: ProxyChain
    var delay: String?
    var onTest: (() -> Void)?

    /// What can be added as the next hop. A subscription can only be the first hop.
    var nextHops: [(String, Target)] {
        hopChoices.filter { chain.hops.isEmpty || $0.1.kind != .subscription }
    }

    var hopChoices: [(String, Target)] {
        store.profile.proxies.map { ("代理：\($0.name)", Target.proxy($0.id)) }
            + store.profile.subscriptions.map { ("订阅：\($0.name)", Target.subscription($0.id)) }
    }

    var body: some View {
        Form {
            Section {
                TextField("名称", text: $chain.name)
            }

            Section("流量路径") {
                HopRow(index: 0, label: "本机", fixed: true)
                ForEach(Array(chain.hops.enumerated()), id: \.offset) { i, hop in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            HopRow(index: i + 1, label: store.profile.label(for: hop), fixed: false)
                            Spacer()
                            Button { move(i, -1) } label: { Image(systemName: "arrow.up") }
                                .disabled(i == 0)
                            Button { move(i, 1) } label: { Image(systemName: "arrow.down") }
                                .disabled(i == chain.hops.count - 1)
                            Button(role: .destructive) { chain.hops.remove(at: i) } label: {
                                Image(systemName: "minus.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.borderless)
                        if hop.kind == .subscription && i != 0 {
                            Text("订阅只能放在第 1 跳")
                                .font(.caption)
                                .foregroundStyle(.orange)
                                .padding(.leading, 30)
                        }
                    }
                }
                HopRow(index: chain.hops.count + 1, label: "目标网站", fixed: true)

                Menu {
                    // 订阅只能当第 1 跳，所以链里已经有内容时不再给出订阅
                    ForEach(nextHops, id: \.1) { item in
                        Button(item.0) { chain.hops.append(item.1) }
                    }
                } label: {
                    Label("添加一跳", systemImage: "plus")
                }
                .disabled(nextHops.isEmpty)

                if nextHops.isEmpty {
                    Text("请先在「线路」里添加代理。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if let onTest {
                Section {
                    HStack {
                        Button("测试整条链路延迟", action: onTest)
                            .disabled(chain.hops.isEmpty)
                        Spacer()
                        if let delay {
                            RoutePill(text: delay, color: FerryTheme.delayColor(delay))
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func move(_ i: Int, _ d: Int) {
        let j = i + d
        guard chain.hops.indices.contains(j) else { return }
        chain.hops.swapAt(i, j)
    }
}

private struct HopRow: View {
    var index: Int
    var label: String
    var fixed: Bool

    var body: some View {
        HStack(spacing: 10) {
            Text("\(index)")
                .font(.system(size: 11, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(fixed ? Color.secondary : Color.teal)
                .frame(width: 22, height: 22)
                .background(
                    Circle().fill(fixed ? Color.primary.opacity(0.07) : Color.teal.opacity(0.15))
                )
            Text(label)
                .font(.system(size: 13, weight: fixed ? .regular : .medium))
                .foregroundStyle(fixed ? .secondary : .primary)
        }
    }
}
