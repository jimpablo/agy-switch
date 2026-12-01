import Foundation

// 查额度时不打扰用户（DESIGN §4.2）。
// `open -g` 本应在后台打开，但 Chrome 收到网址后会自己切到前台（2026-11-30 实测，约 7 秒）。
// 做法：打开前记下最前面的程序，打开后盯一会儿；一旦 Chrome 抢到前台，就把焦点还回去。

/// 最前面（拿着键盘焦点）的程序。
struct FrontApp: Equatable, Sendable {
    let pid: Int32
    let bundleID: String?
}

extension FrontApp {
    /// 用系统自带的 lsappinfo 查前台程序：不需要任何权限，一次约 10 毫秒。
    /// 不用 NSWorkspace.frontmostApplication：它靠 run loop 更新，在后台任务里可能是旧值。
    static func current(runner: any CommandRunner) async -> FrontApp? {
        let lsappinfo = "/usr/bin/lsappinfo"
        // 第一步：front 输出前台程序的编号（ASN），例如 "ASN:0x0-0x4bb7bb3:"
        guard let front = try? await runner.run(lsappinfo, ["front"]), front.exitCode == 0 else { return nil }
        let asn = String(decoding: front.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard asn.hasPrefix("ASN:") else { return nil }
        // 第二步：只查这个程序的 bundleID 和 pid
        guard let info = try? await runner.run(lsappinfo, ["info", "-only", "bundleid,pid", asn]),
              info.exitCode == 0 else { return nil }
        return parse(lsappinfo: String(decoding: info.stdout, as: UTF8.self))
    }

    /// 从 lsappinfo info 的输出里取出 `bundleID="…"` 和 `pid = 123`。
    static func parse(lsappinfo output: String) -> FrontApp? {
        guard let pid = output.firstMatch(of: /pid = (\d+)/).flatMap({ Int32($0.1) }) else { return nil }
        let bundleID = output.firstMatch(of: /bundleID="([^"]*)"/).map { String($0.1) }
        return FrontApp(pid: pid, bundleID: bundleID)
    }
}

/// 把焦点还给原来最前面的程序。
/// 查前台、激活程序、等待都可以替换，测试时不用真的切换程序、也不用真的等。
struct FocusRestorer: Sendable {
    static let chromeBundleID = "com.google.Chrome"

    var frontmost: @Sendable () async -> FrontApp?
    var activate: @Sendable (FrontApp) async -> Void
    var sleep: @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    /// 等 Chrome 抢前台最多等多久：通常 1–4 秒内就抢，冷启动的 profile 会慢一些
    var watchFor: Duration = .seconds(10)
    /// 还过一次之后再盯多久：实测 Chrome 约 1.5 秒后会再抢一次
    var afterRestore: Duration = .seconds(3)
    /// 最多还几次，免得和 Chrome 没完没了地抢
    var maxRestores = 3
    var interval: Duration = .milliseconds(100)

    /// 盯着前台程序，Chrome 抢到前台就把焦点还给 `previous`。返回还了几次。
    /// - 原来就在 Chrome 里（或者查不到原来是谁）：什么也不做。
    /// - 用户自己切到了别的程序：尊重用户的选择，不再管。
    /// - 没有 bundleID 的临时程序：忽略，继续盯。
    func restore(to previous: FrontApp?) async -> Int {
        guard let previous, !Self.isChrome(previous) else { return 0 }
        var restores = 0
        var waited: Duration = .zero
        var deadline = watchFor
        while waited < deadline {
            // 查不到 bundleID 的不算：`open -n` 启动的 Chrome 中转进程会在前台闪约 0.1 秒（实测），
            // 把它当成"用户切走了"就会放手不管，结果 Chrome 抢到前台后一直留在那里
            if let front = await frontmost(), front.pid != previous.pid, front.bundleID != nil {
                guard Self.isChrome(front) else { return restores }   // 用户切走了
                await activate(previous)
                restores += 1
                if restores == maxRestores { return restores }
                // 还过之后只再盯一小会儿：之后用户自己点 Chrome，不能再把用户拉回去
                deadline = waited + afterRestore
            }
            await sleep(interval)
            waited += interval
        }
        return restores
    }

    private static func isChrome(_ app: FrontApp) -> Bool {
        app.bundleID == chromeBundleID
    }
}

extension FocusRestorer {
    /// 真实实现：lsappinfo 查前台，open -b 切回原来的程序。
    static func live(runner: any CommandRunner, cuaDriver: CuaDriverClient) -> FocusRestorer {
        FocusRestorer(frontmost: { await FrontApp.current(runner: runner) },
                      activate: { await activate($0, runner: runner, cuaDriver: cuaDriver) })
    }

    /// 把程序切回前台。
    /// - 首选 `open -b <bundleID>`：由系统切换，约 40 毫秒（2026-11-30 实测）。
    ///   普通程序自己调用 NSRunningApplication.activate 不行：macOS 14 起，只有当前前台程序
    ///   主动让出，别的程序才能被激活。
    /// - 没有 bundleID、或者 `open -b` 失败时，退回 cua-driver 的 bring_to_front：按 pid 切回，
    ///   但它要核对窗口，约 0.5–1.6 秒。
    ///   `open -b` 会失败的情况：系统里已经找不到这个 bundleID 对应的 App。比如程序还在运行，
    ///   但它的 App 文件被换成了另一个 bundleID 的新版本（2026-12-01 实测：改 Bundle ID 后重新编译）。
    static func activate(_ app: FrontApp, runner: any CommandRunner, cuaDriver: CuaDriverClient) async {
        if let bundleID = app.bundleID,
           let result = try? await runner.run("/usr/bin/open", ["-b", bundleID]), result.exitCode == 0 {
            return
        }
        try? await cuaDriver.bringToFront(pid: app.pid)
    }
}
