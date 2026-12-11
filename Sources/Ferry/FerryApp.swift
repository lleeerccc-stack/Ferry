import SwiftUI
import AppKit
import Combine

@main
enum Entry {
    // Developer commands (used by scripts/dev-test.sh). The test core listens on 127.0.0.1:39198.
    static let testEndpoint = CoreEndpoint(port: 39198, secret: "selftest")

    static func loadProfile(_ args: [String], after i: Int) -> Profile {
        guard i + 1 < args.count else { return Profile() }
        guard let d = FileManager.default.contents(atPath: args[i + 1]) else {
            FileHandle.standardError.write("找不到文件 \(args[i + 1])\n".data(using: .utf8)!)
            exit(2)
        }
        do { return try JSONDecoder().decode(Profile.self, from: d) } catch {
            FileHandle.standardError.write("profile 解析失败: \(error)\n".data(using: .utf8)!)
            exit(2)
        }
    }

    final class Box: @unchecked Sendable { var code: Int32 = 0 }

    static func main() {
        let args = CommandLine.arguments
        let ep = testEndpoint
        if let i = args.firstIndex(of: "--print-config") {
            // Ferry --print-config [profile.json]  -> prints the generated core config
            let r = ConfigBuilder.build(loadProfile(args, after: i), controllerPort: ep.port, secret: ep.secret)
            print(r.yaml, terminator: "")
            for w in r.warnings { FileHandle.standardError.write("WARN: \(w)\n".data(using: .utf8)!) }
            exit(0)
        }
        if args.contains("--print-idle-config") {
            print(ConfigBuilder.idleConfig(controllerPort: ep.port, secret: ep.secret), terminator: "")
            exit(0)
        }
        if let i = args.firstIndex(of: "--apply") {
            // Ferry --apply profile.json  -> hot-loads the profile into the test core, same code path as the app
            let p = loadProfile(args, after: i)
            let box = Box()
            let sem = DispatchSemaphore(value: 0)
            Task.detached {
                do {
                    try await CoreAPI(ep).load(yaml: ConfigBuilder.build(p, controllerPort: ep.port, secret: ep.secret).yaml)
                    print("applied")
                } catch {
                    print("apply failed: \(error.localizedDescription)")
                    box.code = 1
                }
                sem.signal()
            }
            sem.wait()
            exit(box.code)
        }
        FerryApp.main()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    var stopOnQuit: () -> Void = {}
    func applicationWillTerminate(_ notification: Notification) { stopOnQuit() }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

struct FerryApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var store = Store()
    @StateObject private var core = CoreManager()

    var body: some Scene {
        Window("Ferry 摆渡", id: "main") {
            MainView()
                .environmentObject(store)
                .environmentObject(core)
                .frame(minWidth: 740, minHeight: 580)
                .onAppear { setup() }
        }
        .windowToolbarStyle(.unified)
        .defaultSize(width: 880, height: 680)

        MenuBarExtra {
            MenuContent()
                .environmentObject(store)
                .environmentObject(core)
        } label: {
            Image(systemName: core.state.isRunning ? "ferry.fill" : "ferry")
        }
    }

    @MainActor private func setup() {
        guard !Self.didSetup else { return }
        Self.didSetup = true
        let core = self.core
        let store = self.store
        delegate.stopOnQuit = {
            store.saveNow()
            if store.profile.settings.stopOnQuit, let ep = core.currentEndpoint {
                core.stopBlocking(endpoint: ep)
            }
        }
        // 只订阅一次。写在 body 里的话界面每刷新一次就重新订阅一次，流量大时修改会一直推迟生效。
        Self.profileSink = store.$profile.removeDuplicates().dropFirst()
            .debounce(for: .milliseconds(800), scheduler: RunLoop.main)
            .sink { p in Task { await core.applyIfRunning(p) } }
        Task {
            await core.refresh()
            // 设置没读出来时什么都不自动做：不自动开启，也不把空白设置推给正在运行的后台服务
            if store.loadFailed { return }
            if store.profile.settings.resumeOnLaunch,
               UserDefaults.standard.bool(forKey: "wasRunning"),
               core.state == .stopped {
                await core.start(store.profile)
            } else {
                await core.applyIfRunning(store.profile)
            }
        }
    }
    @MainActor static var didSetup = false
    @MainActor static var profileSink: AnyCancellable?
}

struct MenuContent: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var core: CoreManager
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text("Ferry：\(core.state.label)")
        if core.state.isRunning {
            Text("↑ \(fmtRate(core.upRate))   ↓ \(fmtRate(core.downRate))   连接 \(core.connections.count)")
        }
        Divider()
        if core.state.isRunning {
            Button("停止接管") { Task { await core.stop() } }
        } else {
            Button("开始接管") { Task { await core.start(store.profile) } }
        }
        Button("打开主窗口") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        Divider()
        Button("退出 Ferry") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}

// MARK: - Formatting helpers

func fmtBytes(_ n: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: n, countStyle: .binary)
}

func fmtRate(_ n: Int64) -> String { fmtBytes(n) + "/s" }
