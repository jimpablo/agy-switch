import Foundation

// 切换账号时，agy 自己在"最近用过的 profile"里打开的登录页（DESIGN §8.1）。
// agy 打开浏览器是它官方的做法，本工具不拦截；但这个标签页往往不在目标账号的 profile 里，
// 所以由本工具关掉，再在目标账号的 profile 里打开。它是我们启动的 agy 为这次登录打开的，算"自己的标签页"。
//
// 做法和查额度关自己的标签页一样（ChromeTabs）：启动 agy 之前记下 Chrome 的标签页，
// agy 打开之后找出新多出来的那一个；位置、数量对得上，标题也像 Google 登录页，才点它的关闭按钮。

/// 启动 agy 之前记下的 Chrome 标签页。
public struct LoginTabSnapshot: Sendable {
    let titles: [ChromeWindow: [String]]
}

/// 关掉 agy 自己打开的登录页。测试时换成假的。
public protocol LoginTabClosing: Sendable {
    /// 启动 agy 之前调用：记下现在的标签页。读不了（比如 CuaDriver.app 没在运行）时返回 nil，那就不关
    func snapshot() async -> LoginTabSnapshot?
    /// agy 打开登录页之后调用：找出新多出来的那一个，确认是 Google 登录页再关掉。返回是否确认关掉了
    func closeNewLoginTab(since snapshot: LoginTabSnapshot) async -> Bool
}

struct ChromeLoginTabCloser: LoginTabClosing {
    let tabs: ChromeTabs
    /// 标签页刚出现时标题可能还不是登录页（还在加载）：最多再看几次、间隔多久
    var titleChecks = 10
    var titleInterval: Duration = .milliseconds(300)

    func snapshot() async -> LoginTabSnapshot? {
        guard let titles = try? await tabs.titles() else { return nil }
        return LoginTabSnapshot(titles: titles)
    }

    func closeNewLoginTab(since snapshot: LoginTabSnapshot) async -> Bool {
        // 找不到（比如默认浏览器不是 Chrome，或者 agy 这次没打开）就什么也不做
        guard let tab = try? await tabs.findNewTab(since: snapshot.titles) else { return false }
        for check in 0..<titleChecks {
            if check > 0 { try? await tabs.sleep(titleInterval) }
            switch await tabs.close(tab, matching: Self.looksLikeGoogleSignIn) {
            case .closed: return true
            case .notConfirmed: return false
            case .notMatching: continue   // 页面可能还在加载，标题还不像登录页；或者用户动了标签页
            }
        }
        return false
    }

    /// 关闭前的最后一道保险：标题像 Google 登录页。
    /// 英文 "Sign in - Google Accounts"、中文 "登录 - Google 账号"，加载中时是网址 "accounts.google.com/…"。
    static func looksLikeGoogleSignIn(title: String) -> Bool {
        let title = title.lowercased()
        guard title.contains("google") else { return false }
        return ["account", "sign in", "登录", "账号", "帐号", "帳戶", "帳號"].contains { title.contains($0) }
    }

    /// 用真实的 Chrome 和 cua-driver。没装 cua-driver 时返回 nil（那就不关，让用户自己关）。
    static func live(runner: any CommandRunner) -> ChromeLoginTabCloser? {
        guard let executable = try? CuaDriverClient.locate() else { return nil }
        let browser = ChromeBrowser(runner: runner, cuaDriver: CuaDriverClient(executable: executable, runner: runner))
        // agy 打印链接后几乎立刻就打开（实测约 0.02 秒），通常第一轮就能找到；找不到也不要让用户等太久
        return ChromeLoginTabCloser(tabs: ChromeTabs(
            browser: browser, sleep: { try await Task.sleep(for: $0) },
            findPolls: 5, findInterval: .milliseconds(300),
            closeChecks: 6, closeInterval: .milliseconds(500)))
    }
}
