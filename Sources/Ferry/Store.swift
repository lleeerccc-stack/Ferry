import Foundation
import Combine

@MainActor
final class Store: ObservableObject {
    nonisolated static var dir: URL {
        // 开发调试用：FERRY_HOME 指向临时目录，不碰真实配置
        if let h = ProcessInfo.processInfo.environment["FERRY_HOME"], !h.isEmpty {
            return URL(fileURLWithPath: h, isDirectory: true)
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Ferry", isDirectory: true)
    }
    nonisolated static var profileURL: URL { dir.appendingPathComponent("profile.json") }

    @Published var profile: Profile {
        didSet { scheduleSave() }
    }

    private var saveWork: DispatchWorkItem?
    /// All writes go through one serial queue, so an older snapshot can never land after a newer one.
    private static let saveQueue = DispatchQueue(label: "com.ferry.store.save", qos: .utility)
    /// Set when the saved settings could not be read at launch; shown once, and Ferry does not auto-start.
    @Published var loadProblem: String?

    /// True for the whole run when the saved settings could not be loaded. While it is set and the user
    /// has not changed anything, Ferry neither pushes the blank settings to the core nor saves over the file.
    private(set) var loadFailed = false
    private var edited = false

    init() {
        let url = Self.profileURL
        if FileManager.default.fileExists(atPath: url.path) {
            do {
                profile = try JSONDecoder().decode(Profile.self, from: Data(contentsOf: url))
                return
            } catch {
                // keep the unreadable file instead of overwriting it
                loadFailed = true
                let bak = Self.dir.appendingPathComponent("profile-unreadable-\(Int(Date().timeIntervalSince1970)).json")
                let saved = (try? FileManager.default.copyItem(at: url, to: bak)) != nil
                loadProblem = "原来的设置文件读不出来"
                    + (saved ? "，已另存为「\(bak.lastPathComponent)」。" : "，而且没能另存一份（原文件还在原处，Ferry 不会去覆盖它，除非你改了设置）。")
                    + "现在显示的是一份空白设置，接管没有自动开启，正在运行的规则也没有被改动。"
            }
        }
        profile = Profile()
    }

    private func scheduleSave() {
        edited = true
        saveWork?.cancel()
        let snapshot = profile
        let w = DispatchWorkItem { Self.write(snapshot) }
        saveWork = w
        Self.saveQueue.asyncAfter(deadline: .now() + 0.4, execute: w)
    }

    func saveNow() {
        if loadFailed && !edited { return }   // 没读出来、用户也没改过：别拿空白设置盖掉原文件
        saveWork?.cancel()
        let snapshot = profile
        Self.saveQueue.sync { Self.write(snapshot) }
    }

    nonisolated static func write(_ p: Profile) {
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            try enc.encode(p).write(to: profileURL, options: .atomic)
            // 里面有代理密码和订阅链接，只让自己读
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: profileURL.path)
        } catch {
            NSLog("Ferry: save failed: \(error)")
        }
    }

    // MARK: - Import / export

    func export(to url: URL) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(profile).write(to: url, options: .atomic)
    }

    func importProfile(from url: URL) throws {
        profile = try JSONDecoder().decode(Profile.self, from: Data(contentsOf: url))
    }
}
