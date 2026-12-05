import Foundation
import Testing
@testable import AgyCore

// WebQuotaProbe 的测试：用模拟的 Chrome（FakeChrome），不碰真实的浏览器。

// MARK: - 模拟的 Chrome

/// 模拟的 Chrome：记录每个窗口里的标签页，`open` 时新开一个标签页，它的内容随着每次读取逐步"加载"。
/// 和真实的 cua-driver 一样：每次读取都会让上一次读取发出的 token 失效。
private actor FakeChrome: QuotaBrowser {
    struct Tab {
        let id: Int
        var title: String
        var isSelected: Bool
        /// 依次显示的网页内容，每读一次往后走一步，走到最后一项就停住。nil = 还没有网页内容区
        var pages: [[PageElement]?]
    }

    private(set) var windowTabs: [ChromeWindow: [Tab]]
    /// 每次 open 时，新标签页依次显示的内容。用完之后 open 不再产生标签页
    private var pagesForEachOpen: [[[PageElement]?]]
    /// 新标签页出现在哪个窗口；nil = 新开一个窗口（该 profile 还没有窗口）
    private let openIn: ChromeWindow?
    /// 为 true 时，每次读取都会改变用户第一个标签页的标题（比如邮箱未读数在变）
    private let userTitleKeepsChanging: Bool
    /// 新标签页的标题
    private let openedTabTitle: String

    /// 读不出来的窗口（比如 cua-driver 读这个窗口出错）
    private var unreadable: Set<ChromeWindow> = []
    /// 接下来几次列窗口会失败
    private var windowListFailures = 0

    private(set) var openedEmails: [String] = []
    private(set) var pressCount = 0
    private var nextID = 100
    private var readCount = 0
    /// 最近一次读取发出的 token → (窗口, 标签页 id)
    private var validTokens: [String: (ChromeWindow, Int)] = [:]

    init(windows: [ChromeWindow: [String]], openIn: ChromeWindow?, pagesForEachOpen: [[[PageElement]?]],
         userTitleKeepsChanging: Bool = false, openedTabTitle: String = "Antigravity") {
        var id = 0
        windowTabs = windows.mapValues { titles in
            titles.map { title in
                id += 1
                return Tab(id: id, title: title, isSelected: false,
                           pages: [[PageElement(role: "AXStaticText", text: "Someone else's page")]])
            }
        }
        self.openIn = openIn
        self.pagesForEachOpen = pagesForEachOpen
        self.userTitleKeepsChanging = userTitleKeepsChanging
        self.openedTabTitle = openedTabTitle
    }

    func titles(of window: ChromeWindow) -> [String]? {
        windowTabs[window]?.map(\.title)
    }

    func setUnreadable(_ windows: Set<ChromeWindow>) {
        unreadable = windows
    }

    func failWindowList(times: Int) {
        windowListFailures = times
    }

    // MARK: QuotaBrowser

    func open(_ url: URL, profileEmail: String) async throws {
        #expect(url == WebQuotaProbe.quotaURL)
        openedEmails.append(profileEmail)
        guard !pagesForEachOpen.isEmpty else { return }   // 什么都没打开

        let window = openIn ?? ChromeWindow(pid: 1, windowID: 900 + openedEmails.count)
        var tabs = windowTabs[window] ?? []
        for index in tabs.indices { tabs[index].isSelected = false }
        nextID += 1
        tabs.append(Tab(id: nextID, title: openedTabTitle, isSelected: true, pages: pagesForEachOpen.removeFirst()))
        windowTabs[window] = tabs
    }

    func windows() async throws -> [ChromeWindow] {
        if windowListFailures > 0 {
            windowListFailures -= 1
            throw CuaDriverError.commandFailed(exitCode: 1, message: "")
        }
        return windowTabs.keys.sorted { $0.windowID < $1.windowID }
    }

    func state(of window: ChromeWindow) async throws -> ChromeWindowState {
        guard var tabs = windowTabs[window] else {
            throw CuaDriverError.toolError(code: "window_id_not_found")
        }
        guard !unreadable.contains(window) else {
            throw CuaDriverError.commandFailed(exitCode: 1, message: "")
        }
        readCount += 1
        validTokens = [:]   // 新的读取让旧 token 全部失效

        if userTitleKeepsChanging, let first = tabs.indices.first, tabs[first].title.hasPrefix("Inbox") {
            tabs[first].title = "Inbox (\(readCount))"
        }
        var webArea: [PageElement]?
        for index in tabs.indices where tabs[index].isSelected {
            webArea = tabs[index].pages[0]
            if tabs[index].pages.count > 1 { tabs[index].pages.removeFirst() }
        }
        windowTabs[window] = tabs

        let stateTabs = tabs.map { tab in
            let token = "s\(readCount):\(tab.id)"
            validTokens[token] = (window, tab.id)
            return ChromeWindowState.Tab(title: tab.title, isSelected: tab.isSelected, closeButtonToken: token)
        }
        return ChromeWindowState(tabs: stateTabs, webArea: webArea)
    }

    func press(_ token: String, in window: ChromeWindow) async throws {
        guard let (tokenWindow, tabID) = validTokens[token], tokenWindow == window else {
            throw CuaDriverError.toolError(code: "stale_element_token")
        }
        pressCount += 1
        windowTabs[window]?.removeAll { $0.id == tabID }
        if windowTabs[window]?.isEmpty == true {
            windowTabs[window] = nil   // 关掉最后一个标签页，窗口也跟着关闭
        }
    }
}

// MARK: - 测试数据

/// 查询时间带小数秒；快照里应该取整到秒（DESIGN §6）。
private let now = Date(timeIntervalSince1970: 1_796_000_000.6)
private let fetchedAt = Date(timeIntervalSince1970: 1_796_000_000)
private let userWindow = ChromeWindow(pid: 1, windowID: 10)

private func makeProbe(_ chrome: FakeChrome) -> WebQuotaProbe {
    WebQuotaProbe(
        browser: chrome,
        timing: .init(tabPolls: 5, tabInterval: .zero, pagePolls: 6, pageInterval: .zero,
                      closeChecks: 3, closeInterval: .zero, retryDelay: .zero),
        sleep: { _ in },     // 测试里不真的等待
        now: { now }
    )
}

// MARK: - 正常流程

@Test func fetchesQuotaAndClosesOwnTab() async throws {
    let inUse = try loadPageElements("quota-page-in-use")
    let notOpen = try loadPageElements("quota-page-settings-not-open")
    let chrome = FakeChrome(windows: [userWindow: ["Inbox", "Docs"]], openIn: userWindow,
                            pagesForEachOpen: [[nil, notOpen, inUse]])   // 页面逐步加载

    let result = try await makeProbe(chrome).fetch(email: "alice@example.com")

    let expected = try QuotaPageParser.parse(inUse, fetchedAt: fetchedAt)
    #expect(result.snapshot == QuotaSnapshot(
        email: "alice@example.com", fetchedAt: fetchedAt, source: .web,
        plan: "Google AI Ultra", detectedTier: .ultra5x, groups: expected.groups))
    #expect(result.closedOwnTab)
    #expect(await chrome.titles(of: userWindow) == ["Inbox", "Docs"])   // 用户的标签页原封不动
    #expect(await chrome.openedEmails == ["alice@example.com"])
}

/// 该 profile 没有窗口时，Chrome 新开一个窗口；关掉唯一的标签页，窗口也一起关闭。
@Test func closesTheNewWindowItOpened() async throws {
    let chrome = FakeChrome(windows: [userWindow: ["Inbox"]], openIn: nil,
                            pagesForEachOpen: [[try loadPageElements("quota-page-in-use")]])

    let result = try await makeProbe(chrome).fetch(email: "alice@example.com")

    #expect(result.closedOwnTab)
    #expect(try await chrome.windows() == [userWindow])
}

/// 别的标签页标题一直在变（比如未读数），仍然能认出并关掉自己的标签页。
@Test func toleratesOtherTabsChangingTitle() async throws {
    let chrome = FakeChrome(windows: [userWindow: ["Inbox", "Docs"]], openIn: userWindow,
                            pagesForEachOpen: [[nil, try loadPageElements("quota-page-in-use")]],
                            userTitleKeepsChanging: true)

    let result = try await makeProbe(chrome).fetch(email: "alice@example.com")

    #expect(result.closedOwnTab)
    #expect(await chrome.titles(of: userWindow)?.count == 2)
}

// MARK: - 设置面板没出现：重开一次

@Test func reopensOnceWhenPanelIsMissing() async throws {
    let chrome = FakeChrome(windows: [userWindow: ["Inbox"]], openIn: userWindow, pagesForEachOpen: [
        [try loadPageElements("quota-page-settings-not-open")],
        [try loadPageElements("quota-page-in-use")],
    ])

    let result = try await makeProbe(chrome).fetch(email: "alice@example.com")

    #expect(result.snapshot.groups.count == 2)
    #expect(await chrome.openedEmails.count == 2)
    #expect(await chrome.titles(of: userWindow) == ["Inbox"])   // 两次打开的标签页都关掉了
}

@Test func givesUpAfterSecondMissingPanel() async throws {
    let notOpen = try loadPageElements("quota-page-settings-not-open")
    let chrome = FakeChrome(windows: [userWindow: ["Inbox"]], openIn: userWindow,
                            pagesForEachOpen: [[notOpen], [notOpen], [notOpen]])

    await #expect(throws: WebQuotaError.panelNotOpen) {
        try await makeProbe(chrome).fetch(email: "alice@example.com")
    }
    #expect(await chrome.openedEmails.count == 2)   // 只重开一次
    #expect(await chrome.titles(of: userWindow) == ["Inbox"])
}

// MARK: - 其他失败：不重开，但一定关掉自己的标签页

/// 页面显示的是别的账号（Chrome 找不到这个邮箱的 profile，在最近用过的 profile 里打开了）。
@Test func rejectsPageOfAnotherAccount() async throws {
    let chrome = FakeChrome(windows: [userWindow: ["Inbox"]], openIn: userWindow,
                            pagesForEachOpen: [[try loadPageElements("quota-page-both-exhausted")]])   // bob

    await #expect(throws: WebQuotaError.accountMismatch) {
        try await makeProbe(chrome).fetch(email: "alice@example.com")
    }
    #expect(await chrome.titles(of: userWindow) == ["Inbox"])
}

@Test func reportsUnrecognizedPage() async throws {
    let changed = [
        PageElement(role: "AXHeading", text: "Models & Usage Refresh quota and credits data"),
        PageElement(role: "AXHeading", text: "Gemini Models"),
        PageElement(role: "AXStaticText", text: "Weekly quota left"),
    ]
    let chrome = FakeChrome(windows: [userWindow: ["Inbox"]], openIn: userWindow, pagesForEachOpen: [[changed]])

    await #expect(throws: WebQuotaError.page(.unrecognizedLayout)) {
        try await makeProbe(chrome).fetch(email: "alice@example.com")
    }
    #expect(await chrome.openedEmails.count == 1)
    #expect(await chrome.titles(of: userWindow) == ["Inbox"])
}

@Test func reportsMissingTab() async throws {
    let chrome = FakeChrome(windows: [userWindow: ["Inbox"]], openIn: userWindow, pagesForEachOpen: [])

    await #expect(throws: WebQuotaError.tabNotFound) {
        try await makeProbe(chrome).fetch(email: "alice@example.com")
    }
    #expect(await chrome.pressCount == 0)   // 没找到自己的标签页，就什么都不点
}

// MARK: - 认出新标签页

/// (打开前的标题, 现在的标题, 正在显示的标签页, 应认出的位置)
private let newTabCases: [(before: [String], now: [String], selected: Int?, expected: Int?)] = [
    (["A", "B"], ["A", "B", "Antigravity"], 2, 2),
    (["A", "A"], ["A", "Antigravity", "A"], 1, 1),     // 标题重复也能认出
    ([], ["Antigravity"], 0, 0),                       // 新窗口
    (["A"], ["A"], 0, nil),                            // 没有新标签页
    (["A"], ["A", "B", "C"], 2, nil),                  // 多了两个：认不出就不认
    (["A", "B"], ["X", "B", "Antigravity"], 2, 2),     // A 改了标题：取正在显示的那个
    (["A", "B"], ["X", "B", "Antigravity"], 1, nil),   // 正在显示的不在候选里
    (["A", "B"], ["X", "B", "Antigravity"], nil, nil), // 没有正在显示的
]

@Test(arguments: newTabCases)
func findsTheOneNewTab(before: [String], now: [String], selected: Int?, expected: Int?) {
    let tabs = now.enumerated().map { index, title in
        ChromeWindowState.Tab(title: title, isSelected: index == selected, closeButtonToken: nil)
    }
    #expect(ChromeTabs.newTabIndex(before: before, now: tabs) == expected)
}

/// 最后一道保险：标题看起来不是额度页（比如跳到了登录页），就不点关闭。
@Test func neverClosesATabThatDoesNotLookLikeOurs() async throws {
    let signIn = [PageElement(role: "AXHeading", text: "Sign in")]
    let chrome = FakeChrome(windows: [userWindow: ["Inbox"]], openIn: userWindow,
                            pagesForEachOpen: [[signIn], [signIn]], openedTabTitle: "Sign in - Google Accounts")

    await #expect(throws: WebQuotaError.panelNotOpen) {
        try await makeProbe(chrome).fetch(email: "alice@example.com")
    }
    #expect(await chrome.pressCount == 0)
    #expect(await chrome.titles(of: userWindow)?.first == "Inbox")
}

// MARK: - 真实浏览器的打开命令

@Test func opensQuotaPageInTheAccountsProfile() async throws {
    let runner = FakeRunner()
    let browser = ChromeBrowser(runner: runner, cuaDriver: CuaDriverClient(executable: "/x/cua-driver", runner: runner))

    try await browser.open(WebQuotaProbe.quotaURL, profileEmail: "alice@example.com")

    #expect(await runner.calls == [[
        "/usr/bin/open", "-g", "-na", "Google Chrome", "--args", "--profile-email=alice@example.com",
        "https://antigravity.google.com/remote?settingsOpen=true&settingsScreen=Models",
    ]])
}

// MARK: - 切换账号时关掉 agy 自己打开的登录页

private func makeCloser(_ chrome: FakeChrome) -> ChromeLoginTabCloser {
    ChromeLoginTabCloser(tabs: ChromeTabs(browser: chrome, sleep: { _ in }, findPolls: 3, findInterval: .zero,
                                          closeChecks: 3, closeInterval: .zero, skipsUnreadableWindows: true),
                         titleChecks: 3, titleInterval: .zero, snapshotRetryDelay: .zero)
}

private let otherWindow = ChromeWindow(pid: 1, windowID: 20)

/// agy 在用户的窗口里新开了 Google 登录页：认出来、关掉，用户原来的标签页不动。
@Test func closesTheLoginTabAgyOpened() async throws {
    let chrome = FakeChrome(windows: [userWindow: ["Inbox", "Docs"]], openIn: userWindow,
                            pagesForEachOpen: [[nil]], openedTabTitle: "Sign in - Google Accounts")
    let closer = makeCloser(chrome)

    let before = try #require(await closer.snapshot())
    try await chrome.open(WebQuotaProbe.quotaURL, profileEmail: "")   // 模拟 agy 打开登录页
    #expect(await closer.closeNewLoginTab(since: before))
    #expect(await chrome.titles(of: userWindow) == ["Inbox", "Docs"])
}

/// 新多出来的标签页不像 Google 登录页（比如用户恰好自己开了一个）：不关。
@Test func leavesANonLoginTabOpen() async throws {
    let chrome = FakeChrome(windows: [userWindow: ["Inbox"]], openIn: userWindow,
                            pagesForEachOpen: [[nil]], openedTabTitle: "YouTube")
    let closer = makeCloser(chrome)

    let before = try #require(await closer.snapshot())
    try await chrome.open(WebQuotaProbe.quotaURL, profileEmail: "")
    #expect(await !closer.closeNewLoginTab(since: before))
    #expect(await chrome.pressCount == 0)
}

/// agy 这次没在 Chrome 里打开（比如默认浏览器不是 Chrome）：什么也不做。
@Test func doesNothingWhenNoLoginTabAppears() async throws {
    let chrome = FakeChrome(windows: [userWindow: ["Inbox"]], openIn: userWindow, pagesForEachOpen: [])
    let closer = makeCloser(chrome)

    let before = try #require(await closer.snapshot())
    #expect(await !closer.closeNewLoginTab(since: before))
    #expect(await chrome.pressCount == 0)
}

/// 别的窗口读不出来：跳过它，照样在用户的窗口里找到并关掉登录页（以前会整个放弃，留下两个登录页）。
@Test func closesTheLoginTabWhenAnotherWindowCannotBeRead() async throws {
    let chrome = FakeChrome(windows: [userWindow: ["Inbox", "Docs"], otherWindow: ["Mail"]], openIn: userWindow,
                            pagesForEachOpen: [[nil]], openedTabTitle: "Sign in - Google Accounts")
    await chrome.setUnreadable([otherWindow])
    let closer = makeCloser(chrome)

    let before = try #require(await closer.snapshot())
    try await chrome.open(WebQuotaProbe.quotaURL, profileEmail: "")
    #expect(await closer.closeNewLoginTab(since: before))
    #expect(await chrome.titles(of: userWindow) == ["Inbox", "Docs"])
    #expect(await chrome.titles(of: otherWindow) == ["Mail"])
}

/// 记下标签页时读不出来的窗口，之后读得出来了也不在里面找：不知道它原来有哪些标签页，
/// 它原有的标签页（哪怕是用户自己开着的 Google 登录页）不能被当成新的。
@Test func neverClosesATabInAWindowThatWasUnreadableBefore() async throws {
    let chrome = FakeChrome(windows: [userWindow: ["Inbox"], otherWindow: ["Sign in - Google Accounts"]],
                            openIn: userWindow, pagesForEachOpen: [])   // agy 这次什么都没打开
    await chrome.setUnreadable([otherWindow])
    let closer = makeCloser(chrome)

    let before = try #require(await closer.snapshot())
    await chrome.setUnreadable([])
    #expect(await !closer.closeNewLoginTab(since: before))
    #expect(await chrome.pressCount == 0)
}

/// 连窗口都列不出来：隔一会儿再试一次。
@Test func snapshotRetriesWhenChromeWindowsCannotBeListed() async throws {
    let chrome = FakeChrome(windows: [userWindow: ["Inbox"]], openIn: userWindow,
                            pagesForEachOpen: [[nil]], openedTabTitle: "Sign in - Google Accounts")
    await chrome.failWindowList(times: 1)
    let closer = makeCloser(chrome)

    let before = try #require(await closer.snapshot())
    try await chrome.open(WebQuotaProbe.quotaURL, profileEmail: "")
    #expect(await closer.closeNewLoginTab(since: before))

    await chrome.failWindowList(times: 2)
    #expect(await closer.snapshot() == nil)
}

/// 查额度不跳过读不出来的窗口：报错让用户知道，不当成"没找到"。
@Test func quotaProbeReportsAnUnreadableWindow() async throws {
    let chrome = FakeChrome(windows: [userWindow: ["Inbox"], otherWindow: ["Mail"]], openIn: userWindow,
                            pagesForEachOpen: [[nil]])
    await chrome.setUnreadable([otherWindow])

    await #expect(throws: CuaDriverError.commandFailed(exitCode: 1, message: "")) {
        try await makeProbe(chrome).fetch(email: "alice@example.com")
    }
    #expect(await chrome.openedEmails.isEmpty)
}

@Test(arguments: [
    ("Sign in - Google Accounts", true),
    ("登录 - Google 账号", true),
    ("accounts.google.com/o/oauth2/auth?client_id=x", true),
    ("Google", false),           // Google 首页
    ("Inbox - Gmail", false),
    ("Antigravity", false),
])
func recognizesGoogleSignInTitles(title: String, expected: Bool) {
    #expect(ChromeLoginTabCloser.looksLikeGoogleSignIn(title: title) == expected)
}
