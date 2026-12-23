import Foundation
import os

// 网页额度查询的固定流程（DESIGN §4）：在单独的新窗口里打开 → 读取 → 关闭自己的标签页。
// 不经过任何 AI 模型，不点页面上的任何按钮，只点我们自己那个标签页的关闭按钮。
//
// 还不在这里的（由上层负责，第 4 / 5 步）：全局锁（同一时间只查一个号）、冷却时间、
// "刷新全部"时账号之间的间隔。

/// WebQuotaProbe 需要的浏览器操作。真实实现是 ChromeBrowser；测试时用模拟的 Chrome。
protocol QuotaBrowser: Sendable {
    /// 在该邮箱对应的 Chrome profile 里，新开一个窗口打开网址
    func open(_ url: URL, profileEmail: String) async throws
    func windows() async throws -> [ChromeWindow]
    /// 读取窗口。读取之后，之前拿到的 token 全部失效
    func state(of window: ChromeWindow) async throws -> ChromeWindowState
    func press(_ token: String, in window: ChromeWindow) async throws
}

enum WebQuotaError: Error, Equatable, Sendable {
    /// `open` 命令执行失败
    case chromeOpenFailed
    /// 打开后找不到只有一个标签页的新窗口
    case tabNotFound
    /// 重开一次后设置面板仍没有出现。提示用户：先在该账号的 Chrome 里手动打开一次网页版 agy
    case panelNotOpen
    /// 页面显示的不是这个邮箱：Chrome 没找到对应的 profile，在最近用过的 profile 里打开了
    case accountMismatch
    /// 页面内容认不出（没有额度信息、或者改版了）
    case page(QuotaPageError)
}

public struct WebQuotaResult: Sendable, Equatable {
    public let snapshot: QuotaSnapshot
    /// 是否确认关掉了自己的标签页。false 时界面要提示用户手动关掉
    public let closedOwnTab: Bool
}

struct WebQuotaProbe: Sendable {
    /// 2026-12-21 改版后额度在 "Usage" 页；原来的 `settingsScreen=Models` 现在打开的是模型设置，没有额度。
    static let quotaURL = URL(string: "https://antigravity.google.com/remote?settingsOpen=true&settingsScreen=Usage")!

    /// 各个等待环节的次数和间隔。实测：约 0.5–3 秒出现新窗口，约 11 秒面板就绪（DESIGN §10）。
    struct Timing: Sendable {
        /// 找新窗口：最多 20 秒
        var tabPolls = 40
        var tabInterval: Duration = .milliseconds(500)
        /// 等设置面板：最多约 25 秒
        var pagePolls = 25
        var pageInterval: Duration = .seconds(1)
        /// 确认标签页已关闭：最多 3 秒
        var closeChecks = 6
        var closeInterval: Duration = .milliseconds(500)
        /// 面板没出现时，隔一会儿再重开
        var retryDelay: Duration = .seconds(2)
    }

    let browser: any QuotaBrowser
    var timing = Timing()
    /// 等待和取当前时间都可以替换：测试里不真的等，时间也固定
    var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    var now: @Sendable () -> Date = { Date() }

    /// 查询一个账号的网页额度。设置面板没出现时重开一次（没访问过网页版的号，第一次打开常常这样）。
    func fetch(email: String) async throws -> WebQuotaResult {
        do {
            return try await attempt(email: email)
        } catch WebQuotaError.panelNotOpen {
            try await sleep(timing.retryDelay)
            return try await attempt(email: email)
        }
    }

    // MARK: - 一次完整的打开 → 读取 → 关闭

    /// 认自己的窗口、关标签页
    private var tabs: ChromeTabs {
        ChromeTabs(browser: browser, sleep: sleep,
                   findPolls: timing.tabPolls, findInterval: timing.tabInterval,
                   closeChecks: timing.closeChecks, closeInterval: timing.closeInterval)
    }

    private func attempt(email: String) async throws -> WebQuotaResult {
        // 1. 打开前记下已有的窗口，打开后才能认出哪个是新的
        let before = Set(try await browser.windows())

        // 2. 打开
        try await browser.open(Self.quotaURL, profileEmail: email)

        // 3. 找到自己的窗口
        var own = try await tabs.findNewWindow(since: before)

        // 4. 等设置面板出现并解析。不论成功失败，5. 都要关掉自己的标签页
        let outcome: Result<(page: QuotaPage, readAt: Date), any Error>
        do {
            outcome = .success(try await waitForPanel(&own))
        } catch {
            outcome = .failure(error)
        }
        // 窗口里只有这一个标签页，标题没变、也像额度页，才点，绝不误关用户的标签页
        let title = own.title
        let closing = await tabs.close(own) { $0 == title && Self.looksLikeQuotaPage(title: $0) }
        if closing != .closed {
            Logger.quota.notice("Own tab left open: \(closing.rawValue, privacy: .public)")
        }
        let (page, readAt) = try outcome.get()

        // 6. 核对邮箱：不一致就丢弃结果
        guard page.accountEmail?.lowercased() == email.lowercased() else {
            throw WebQuotaError.accountMismatch
        }
        let snapshot = QuotaSnapshot(email: email, fetchedAt: readAt, source: .web, plan: page.plan,
                                     detectedTier: page.detectedTier, groups: page.groups)
        return WebQuotaResult(snapshot: snapshot, closedOwnTab: closing == .closed)
    }

    /// 关闭前的最后一道保险：标题里必须有 "antigravity"（页面标题 "Antigravity"，
    /// 或者加载中 / 出错时显示的网址）。万一认错了标签页，也不会关掉用户的。
    static func looksLikeQuotaPage(title: String) -> Bool {
        title.localizedCaseInsensitiveContains("antigravity")
    }

    /// 每隔一段时间读一次，直到设置面板出现并解析成功。
    private func waitForPanel(_ own: inout OwnTab) async throws -> (page: QuotaPage, readAt: Date) {
        var lastError = QuotaPageError.settingsPanelNotOpen
        for poll in 0..<timing.pagePolls {
            if poll > 0 { try await sleep(timing.pageInterval) }
            guard let state = try await tabs.state(of: own.window),
                  let tab = OwnTab.locate(in: state.tabs) else {
                continue   // 窗口或标签页暂时对不上，等下一次
            }
            own.title = tab.title
            // 只有我们的标签页正在显示时，内容区才是我们打开的页面
            guard tab.isSelected, let elements = state.webArea else { continue }

            let readAt = Self.wholeSeconds(now())
            do {
                return (try QuotaPageParser.parse(elements, fetchedAt: readAt), readAt)
            } catch let error as QuotaPageError {
                lastError = error   // 页面可能还没加载完，继续等
            }
        }
        if lastError == .settingsPanelNotOpen {
            throw WebQuotaError.panelNotOpen
        }
        throw WebQuotaError.page(lastError)
    }

    // MARK: - 小工具

    /// 取整到秒：快照用 ISO 8601 存盘，不保存毫秒，取整后存盘再读回来才和原值一致（DESIGN §6）。
    static func wholeSeconds(_ date: Date) -> Date {
        Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
    }
}

// MARK: - 真实的浏览器

/// 用 macOS 的 open 命令打开页面，用 cua-driver 读取和点击。
struct ChromeBrowser: QuotaBrowser {
    let runner: any CommandRunner
    let cuaDriver: CuaDriverClient
    /// Chrome 抢到前台后把焦点还给用户；nil = 不管
    var focus: FocusRestorer? = nil

    func open(_ url: URL, profileEmail: String) async throws {
        // 先记下用户正在用的程序
        let previous = await focus?.frontmost()
        // -g：请求在后台打开。但 Chrome 收到网址后仍会自己切到前台，所以还要靠 focus 还回去
        // -n -a "Google Chrome" --args …：Chrome 已在运行时，新进程会把参数转交给它，然后自己退出
        // --new-window：不管该 profile 有没有窗口，都单独开一个，不挤进用户的标签栏（原因见 ChromeTabs）
        // --profile-email：由 Chrome 按邮箱找到对应的 profile，本工具不读 Chrome 的任何文件（DESIGN §2）
        let result = try await runner.run("/usr/bin/open", [
            "-g", "-na", "Google Chrome", "--args", "--new-window", "--profile-email=\(profileEmail)",
            url.absoluteString,
        ])
        guard result.exitCode == 0 else { throw WebQuotaError.chromeOpenFailed }
        if let focus {
            // 不等它：查额度照常往下走，焦点在另一个任务里还
            Task { _ = await focus.restore(to: previous) }
        }
    }

    func windows() async throws -> [ChromeWindow] {
        try await cuaDriver.chromeWindows()
    }

    func state(of window: ChromeWindow) async throws -> ChromeWindowState {
        try await cuaDriver.windowState(of: window)
    }

    func press(_ token: String, in window: ChromeWindow) async throws {
        try await cuaDriver.press(token, in: window)
    }
}

extension WebQuotaProbe {
    /// 用真实的 Chrome 和 cua-driver。
    static func live() throws -> WebQuotaProbe {
        let runner = ProcessRunner()
        let cuaDriver = CuaDriverClient(executable: try CuaDriverClient.locate(), runner: runner)
        let focus = FocusRestorer.live(runner: runner, cuaDriver: cuaDriver)
        return WebQuotaProbe(browser: ChromeBrowser(runner: runner, cuaDriver: cuaDriver, focus: focus))
    }
}
