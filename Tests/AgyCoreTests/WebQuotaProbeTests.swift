import Foundation
import Testing
@testable import AgyCore

// WebQuotaProbe 的测试：用模拟的 Chrome（FakeChrome），不碰真实的浏览器。

// MARK: - 模拟的 Chrome

/// 模拟的 Chrome：记录每个窗口里的标签页，`open` 时新开一个窗口，页面内容随着每次读取逐步"加载"。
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
    /// 每次 open 时，新标签页依次显示的内容。用完之后 open 什么都不打开
    private var pagesForEachOpen: [[[PageElement]?]]
    /// 为 true 时，每次列出窗口，用户的窗口都会多一个标签页（用户正在用 Chrome）
    private let userKeepsOpeningTabs: Bool
    /// 新标签页上有没有 "Close" 按钮
    private let hasCloseButton: Bool
    /// 和新标签页在同一个窗口里的其他标签页（用户拖进来的）
    private let extraTabs: [String]
    /// 新标签页的标题
    private let openedTabTitle: String

    /// 读不出来的窗口（比如 cua-driver 读这个窗口出错）
    private var unreadable: Set<ChromeWindow> = []

    private(set) var openedEmails: [String] = []
    private(set) var pressCount = 0
    private var nextID = 100
    private var readCount = 0
    /// 最近一次读取发出的 token → (窗口, 标签页 id)
    private var validTokens: [String: (ChromeWindow, Int)] = [:]

    init(windows: [ChromeWindow: [String]], pagesForEachOpen: [[[PageElement]?]],
         userKeepsOpeningTabs: Bool = false, hasCloseButton: Bool = true, extraTabs: [String] = [],
         openedTabTitle: String = "Antigravity") {
        var id = 0
        windowTabs = windows.mapValues { titles in
            titles.map { title in
                id += 1
                return Tab(id: id, title: title, isSelected: false,
                           pages: [[PageElement(role: "AXStaticText", text: "Someone else's page")]])
            }
        }
        self.pagesForEachOpen = pagesForEachOpen
        self.userKeepsOpeningTabs = userKeepsOpeningTabs
        self.hasCloseButton = hasCloseButton
        self.extraTabs = extraTabs
        self.openedTabTitle = openedTabTitle
    }

    func titles(of window: ChromeWindow) -> [String]? {
        windowTabs[window]?.map(\.title)
    }

    func setUnreadable(_ windows: Set<ChromeWindow>) {
        unreadable = windows
    }

    // MARK: QuotaBrowser

    func open(_ url: URL, profileEmail: String) async throws {
        #expect(url == WebQuotaProbe.quotaURL)
        openedEmails.append(profileEmail)
        guard !pagesForEachOpen.isEmpty else { return }   // 什么都没打开

        let window = ChromeWindow(pid: 1, windowID: 900 + openedEmails.count)
        windowTabs[window] = extraTabs.map { makeTab($0, isSelected: false, pages: [nil]) }
            + [makeTab(openedTabTitle, isSelected: true, pages: pagesForEachOpen.removeFirst())]
    }

    private func makeTab(_ title: String, isSelected: Bool, pages: [[PageElement]?]) -> Tab {
        nextID += 1
        return Tab(id: nextID, title: title, isSelected: isSelected, pages: pages)
    }

    func windows() async throws -> [ChromeWindow] {
        if userKeepsOpeningTabs {
            windowTabs[userWindow]?.append(makeTab("New Tab", isSelected: false, pages: [nil]))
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

        var webArea: [PageElement]?
        for index in tabs.indices where tabs[index].isSelected {
            webArea = tabs[index].pages[0]
            if tabs[index].pages.count > 1 { tabs[index].pages.removeFirst() }
        }
        windowTabs[window] = tabs

        let stateTabs = tabs.map { tab in
            let token = "s\(readCount):\(tab.id)"
            validTokens[token] = (window, tab.id)
            return ChromeWindowState.Tab(title: tab.title, isSelected: tab.isSelected,
                                         closeButtonToken: hasCloseButton ? token : nil)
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
    let chrome = FakeChrome(windows: [userWindow: ["Inbox", "Docs"]],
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

/// 关掉唯一的标签页，窗口也一起关闭；没有别的 Chrome 窗口时也一样。
@Test(arguments: [[:], [userWindow: ["Inbox"]]])
func closesTheNewWindowItOpened(windows: [ChromeWindow: [String]]) async throws {
    let chrome = FakeChrome(windows: windows, pagesForEachOpen: [[try loadPageElements("quota-page-in-use")]])

    let result = try await makeProbe(chrome).fetch(email: "alice@example.com")

    #expect(result.closedOwnTab)
    #expect(try await chrome.windows() == Array(windows.keys))
}

/// 用户的窗口里标签页很多，而且查询期间一直在开新的：不影响认出和关掉自己的窗口。
/// 2026-12-23 以前在用户的窗口里新开标签页，这种情况会报"没找到"，或者查完关不掉。
@Test func ignoresWhatHappensInTheUsersWindow() async throws {
    let userTabs = (1...32).map { "Page \($0)" }
    let chrome = FakeChrome(windows: [userWindow: userTabs],
                            pagesForEachOpen: [[nil, try loadPageElements("quota-page-in-use")]],
                            userKeepsOpeningTabs: true)

    let result = try await makeProbe(chrome).fetch(email: "alice@example.com")

    #expect(result.closedOwnTab)
    let left = try #require(await chrome.titles(of: userWindow))
    #expect(Array(left.prefix(32)) == userTabs)
    #expect(left.dropFirst(32).allSatisfy { $0 == "New Tab" })
    #expect(await chrome.pressCount == 1)
}

/// 标签页上没有 Close 按钮：额度照样有效，只是如实说没关掉。
@Test func keepsTheQuotaWhenTheTabCannotBeClosed() async throws {
    let chrome = FakeChrome(windows: [:], pagesForEachOpen: [[try loadPageElements("quota-page-in-use")]],
                            hasCloseButton: false)

    let result = try await makeProbe(chrome).fetch(email: "alice@example.com")

    #expect(result.snapshot.groups.count == 2)
    #expect(!result.closedOwnTab)
    #expect(await chrome.pressCount == 0)
}

// MARK: - 设置面板没出现：重开一次

@Test func reopensOnceWhenPanelIsMissing() async throws {
    let chrome = FakeChrome(windows: [userWindow: ["Inbox"]], pagesForEachOpen: [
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
    let chrome = FakeChrome(windows: [userWindow: ["Inbox"]],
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
    let chrome = FakeChrome(windows: [userWindow: ["Inbox"]],
                            pagesForEachOpen: [[try loadPageElements("quota-page-both-exhausted")]])   // bob

    await #expect(throws: WebQuotaError.accountMismatch) {
        try await makeProbe(chrome).fetch(email: "alice@example.com")
    }
    #expect(await chrome.titles(of: userWindow) == ["Inbox"])
}

@Test func reportsUnrecognizedPage() async throws {
    let changed = [
        PageElement(role: "AXHeading", text: "Usage Refresh quota and credits data"),
        PageElement(role: "AXHeading", text: "Gemini Models"),
        PageElement(role: "AXStaticText", text: "Weekly quota left"),
    ]
    let chrome = FakeChrome(windows: [userWindow: ["Inbox"]], pagesForEachOpen: [[changed]])

    await #expect(throws: WebQuotaError.page(.unrecognizedLayout)) {
        try await makeProbe(chrome).fetch(email: "alice@example.com")
    }
    #expect(await chrome.openedEmails.count == 1)
    #expect(await chrome.titles(of: userWindow) == ["Inbox"])
}

/// 设置开在别的页面上（网页改版了）：重开也没用，直接报错，并关掉自己的标签页。
@Test func reportsOtherSettingsScreenWithoutReopening() async throws {
    let chrome = FakeChrome(windows: [userWindow: ["Inbox"]],
                            pagesForEachOpen: [[try loadPageElements("quota-page-models-screen")]])

    await #expect(throws: WebQuotaError.page(.otherSettingsScreen)) {
        try await makeProbe(chrome).fetch(email: "alice@example.com")
    }
    #expect(await chrome.openedEmails.count == 1)
    #expect(await chrome.titles(of: userWindow) == ["Inbox"])
}

@Test func reportsMissingTab() async throws {
    let chrome = FakeChrome(windows: [userWindow: ["Inbox"]], pagesForEachOpen: [])

    await #expect(throws: WebQuotaError.tabNotFound) {
        try await makeProbe(chrome).fetch(email: "alice@example.com")
    }
    #expect(await chrome.pressCount == 0)   // 没找到自己的标签页，就什么都不点
}

// MARK: - 认出自己的窗口

/// 新窗口里不止一个标签页：认不出哪个是我们的，不读也不关。
@Test func doesNotClaimAWindowWithOtherTabs() async throws {
    let chrome = FakeChrome(windows: [userWindow: ["Inbox"]],
                            pagesForEachOpen: [[try loadPageElements("quota-page-in-use")]], extraTabs: ["Docs"])

    await #expect(throws: WebQuotaError.tabNotFound) {
        try await makeProbe(chrome).fetch(email: "alice@example.com")
    }
    #expect(await chrome.pressCount == 0)
}

/// 最后一道保险：标题看起来不是额度页（比如跳到了登录页），就不点关闭。
@Test func neverClosesATabThatDoesNotLookLikeOurs() async throws {
    let signIn = [PageElement(role: "AXHeading", text: "Sign in")]
    let chrome = FakeChrome(windows: [userWindow: ["Inbox"]],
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
        "/usr/bin/open", "-g", "-na", "Google Chrome", "--args", "--new-window",
        "--profile-email=alice@example.com",
        "https://antigravity.google.com/remote?settingsOpen=true&settingsScreen=Usage",
    ]])
}

// MARK: - 读不出来的窗口

private let otherWindow = ChromeWindow(pid: 1, windowID: 20)

/// 用户的窗口读不出来：与我们无关，照常查询。
@Test func ignoresAnUnreadableUserWindow() async throws {
    let chrome = FakeChrome(windows: [userWindow: ["Inbox"], otherWindow: ["Mail"]],
                            pagesForEachOpen: [[try loadPageElements("quota-page-in-use")]])
    await chrome.setUnreadable([otherWindow])

    #expect(try await makeProbe(chrome).fetch(email: "alice@example.com").closedOwnTab)
}

/// 自己的窗口读不出来（比如 CuaDriver.app 停了）：报错让用户知道，不当成"没找到"。
@Test func reportsAnUnreadableNewWindow() async throws {
    let chrome = FakeChrome(windows: [userWindow: ["Inbox"]], pagesForEachOpen: [[nil]])
    await chrome.setUnreadable([ChromeWindow(pid: 1, windowID: 901)])

    await #expect(throws: CuaDriverError.commandFailed(exitCode: 1, message: "")) {
        try await makeProbe(chrome).fetch(email: "alice@example.com")
    }
}
