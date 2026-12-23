import Foundation
import os

// 查额度（WebQuotaProbe）时，在 Chrome 里认出自己打开的那个新窗口，并且只关它。
// 宁可认不出、不关，也不能关错用户的标签页（DESIGN §2）。
//
// 为什么用单独的窗口，不在用户的窗口里新开标签页（DESIGN §10.1）：
// 标签页很多时，Chrome 会收起标签页上的 "Close" 按钮，查完关不掉；
// 用户同时开关标签页，也会让"多出来的是哪一个"认不出来。

/// 我们打开的窗口，里面只有额度页这一个标签页。
struct OwnTab: Sendable {
    let window: ChromeWindow
    /// 最近一次读到的标题（页面加载过程中标题会变）
    var title: String

    /// 在新读到的标签栏里找回它。
    /// 窗口里不止一个标签页（用户往里加了别的）就不再认：关闭时不能误伤。
    static func locate(in tabs: [ChromeWindowState.Tab]) -> ChromeWindowState.Tab? {
        tabs.count == 1 ? tabs[0] : nil
    }
}

struct ChromeTabs: Sendable {
    /// 关闭的结果
    enum CloseResult: String, Equatable, Sendable {
        case closed
        /// 没点：窗口读不到，或者里面不止我们的标签页
        case notFound
        /// 没点：标题对不上（页面可能还在加载，或者跳到了别处）
        case titleMismatch
        /// 没点：标签页上没有 "Close" 按钮
        case noCloseButton
        /// 点了，但没能确认关掉
        case notConfirmed
    }

    let browser: any QuotaBrowser
    var sleep: @Sendable (Duration) async throws -> Void
    /// 找新窗口：最多读几轮、每轮间隔多久
    var findPolls: Int
    var findInterval: Duration
    /// 确认已关闭：最多读几次、间隔多久
    var closeChecks: Int
    var closeInterval: Duration

    /// 找出打开前不存在的那个窗口。只看新窗口，用户原有的窗口不读也不碰。
    /// 找不到时抛出 tabNotFound。
    func findNewWindow(since before: Set<ChromeWindow>) async throws -> OwnTab {
        // 最后一轮里各个新窗口的标签页数量，只用来写日志
        var tabCounts: [Int] = []
        for poll in 0..<findPolls {
            if poll > 0 { try await sleep(findInterval) }
            tabCounts = []
            for window in try await browser.windows() where !before.contains(window) {
                // Chrome 的气泡、菜单也算窗口，它们没有标签页，会被 locate 排除
                guard let tabs = try await state(of: window)?.tabs else { continue }
                if let tab = OwnTab.locate(in: tabs) {
                    return OwnTab(window: window, title: tab.title)
                }
                tabCounts.append(tabs.count)
            }
        }
        Logger.quota.notice("""
            No new window found: \(before.count) windows before, \
            tabs in new windows: \(tabCounts.description, privacy: .public)
            """)
        throw WebQuotaError.tabNotFound
    }

    /// 关掉这个标签页（窗口随之关闭），并确认确实关掉了。
    /// 只有窗口里仍然只有它一个标签页，而且标题满足 matching，才点。
    /// 先重新读一次拿到新 token，紧接着点击：token 在下一次读取后就失效（DESIGN §10）。
    func close(_ tab: OwnTab, matching: (String) -> Bool) async -> CloseResult {
        guard let read = try? await state(of: tab.window),
              let current = OwnTab.locate(in: read.tabs) else { return .notFound }
        guard matching(current.title) else { return .titleMismatch }
        guard let token = current.closeButtonToken else { return .noCloseButton }
        do {
            try await browser.press(token, in: tab.window)
        } catch {
            return .notConfirmed
        }

        // cua-driver 无法确认点击效果，要自己再读一次：窗口消失，或者里面没有标签页了，才算关掉了
        for _ in 0..<closeChecks {
            try? await sleep(closeInterval)
            guard let windows = try? await browser.windows() else { continue }
            if !windows.contains(tab.window) { return .closed }
            if let after = try? await state(of: tab.window), after.tabs.isEmpty {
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
