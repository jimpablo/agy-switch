import Foundation

// 查额度（WebQuotaProbe）时，在 Chrome 里认出自己打开的那个新标签页，并且只关它。
// 宁可认不出、不关，也不能关错用户的标签页（DESIGN §2）。

/// 打开前记下的标签页。
struct TabSnapshot: Sendable {
    /// 每个窗口的标签页标题
    var titles: [ChromeWindow: [String]] = [:]
}

/// 新多出来的那个标签页。
struct NewTab: Sendable {
    let window: ChromeWindow
    /// 在标签栏里的位置
    let index: Int
    /// 打开前这个窗口有几个标签页（新窗口为 0）
    let countBefore: Int
    /// 最近一次读到的标题（页面加载过程中标题会变）
    var title: String

    /// 在新读到的标签栏里找回它。
    /// 按位置找：别的标签页改标题（比如未读数变了）不影响；但标签页数量变了就不再相信位置。
    func locate(in tabs: [ChromeWindowState.Tab]) -> ChromeWindowState.Tab? {
        guard tabs.count == countBefore + 1, tabs.indices.contains(index) else { return nil }
        return tabs[index]
    }
}

struct ChromeTabs: Sendable {
    /// 关闭的结果
    enum CloseResult: Equatable, Sendable {
        case closed
        /// 没点：找不回这个标签页，或者标题对不上（页面可能还在加载）
        case notMatching
        /// 点了，但没能确认关掉
        case notConfirmed
    }

    let browser: any QuotaBrowser
    var sleep: @Sendable (Duration) async throws -> Void
    /// 找新标签页：最多读几轮、每轮间隔多久
    var findPolls: Int
    var findInterval: Duration
    /// 确认已关闭：最多读几次、间隔多久
    var closeChecks: Int
    var closeInterval: Duration

    /// 记下每个窗口现在的标签页标题。之后才认得出哪个是新的。
    /// 有窗口读不出来就报错，让用户知道（比如 CuaDriver.app 没在运行）。
    func snapshot() async throws -> TabSnapshot {
        var snapshot = TabSnapshot()
        for window in try await browser.windows() {
            snapshot.titles[window] = try await state(of: window)?.tabs.map(\.title)
        }
        return snapshot
    }

    /// 找出比 before 多出来的那个标签页。找不到时抛出 tabNotFound。
    func findNewTab(since before: TabSnapshot) async throws -> NewTab {
        for poll in 0..<findPolls {
            if poll > 0 { try await sleep(findInterval) }
            for window in try await browser.windows() {
                guard let tabs = try await state(of: window)?.tabs else { continue }
                let titlesBefore = before.titles[window] ?? []   // 新窗口：之前没有标签页
                if let index = Self.newTabIndex(before: titlesBefore, now: tabs) {
                    return NewTab(window: window, index: index, countBefore: titlesBefore.count,
                                  title: tabs[index].title)
                }
            }
        }
        throw WebQuotaError.tabNotFound
    }

    /// 认出新开的标签页，返回它的位置；认不出时返回 nil。宁可认不出，也不能认错。
    ///
    /// - 标签页数量必须正好多 1 个。
    /// - 按标题比较，只有 1 个对不上的，就是它。
    /// - 对不上的不止 1 个（别的标签页恰好改了标题，比如未读数变了）：取其中正在显示的那个——
    ///   新标签页是在前台打开的，实测 `selected` 为 true。
    static func newTabIndex(before: [String], now: [ChromeWindowState.Tab]) -> Int? {
        guard now.count == before.count + 1 else { return nil }
        // 每个标题在打开前出现了几次（标题可能重复，所以要计数，不能只看"有没有"）
        var remaining = before.reduce(into: [String: Int]()) { counts, title in counts[title, default: 0] += 1 }
        var added: [Int] = []
        for (index, tab) in now.enumerated() {
            if let count = remaining[tab.title], count > 0 {
                remaining[tab.title] = count - 1
            } else {
                added.append(index)
            }
        }
        if added.count == 1 { return added[0] }
        let selected = added.filter { now[$0].isSelected }
        return selected.count == 1 ? selected[0] : nil
    }

    /// 关掉这个标签页，并确认确实关掉了。只有位置、数量都对得上，而且标题满足 matching，才点。
    /// 先重新读一次拿到新 token，紧接着点击：token 在下一次读取后就失效（DESIGN §10）。
    func close(_ tab: NewTab, matching: (String) -> Bool) async -> CloseResult {
        guard let read = try? await state(of: tab.window),
              let current = tab.locate(in: read.tabs),
              matching(current.title),
              let token = current.closeButtonToken else {
            return .notMatching
        }
        do {
            try await browser.press(token, in: tab.window)
        } catch {
            return .notConfirmed
        }

        // cua-driver 无法确认点击效果，要自己再读一次：
        // 窗口整个消失（它只有这一个标签页），或者标签页数量回到打开前，才算关掉了
        for _ in 0..<closeChecks {
            try? await sleep(closeInterval)
            guard let windows = try? await browser.windows() else { continue }
            if !windows.contains(tab.window) { return .closed }
            if let after = try? await state(of: tab.window), after.tabs.count == tab.countBefore {
                return .closed
            }
        }
        return .notConfirmed
    }

    /// 读取窗口；窗口恰好在这期间关掉了就返回 nil。其他错误（比如 CuaDriver.app 没在运行）照常抛出。
    func state(of window: ChromeWindow) async throws -> ChromeWindowState? {
        do {
            return try await browser.state(of: window)
        } catch CuaDriverError.toolError(code: "window_id_not_found") {
            return nil
        }
    }
}
