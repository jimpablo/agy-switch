import AgyCore
import AppKit
import SwiftUI

// App 的入口。@main 表示程序从这里开始运行。

@main
struct AgySwitchApp: App {
    /// 看板放在 AppDelegate 里：退出 App 前要用它结束本工具启动的 agy。
    @NSApplicationDelegateAdaptor private var appDelegate: AppDelegate

    var body: some Scene {
        // Window（不是 WindowGroup）：看板只需要一个窗口，⌘N 不会再开一个。
        // 只有一个 Window 时，关掉窗口就是退出 App（也会经过 AppDelegate）。
        Window("AgySwitch", id: "dashboard") {
            switch appDelegate.startup {
            case .ready(let dashboard, let switchEnvironment):
                DashboardView(dashboard: dashboard, switchEnvironment: switchEnvironment)
            case .failed(let message):
                ContentUnavailableView("无法启动", systemImage: "exclamationmark.triangle",
                                       description: Text(message))
                    .frame(minWidth: 480, minHeight: 300)
            }
        }
    }
}

/// 管 App 的启动和退出。
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// 整个 App 只有这一个 Dashboard。所有刷新都经过它，"同一时间只查一个号"才成立。
    /// 放在这里：App 活多久，它就活多久，不会因为界面重画而重新创建。
    let startup = Startup.load()

    /// 退出前（⌘Q，或者关掉窗口）先结束本工具启动的 agy（包括还在查的），等它们正常退出（约 1–4 秒）。
    /// 不等的话，App 一退出 agy 就没人管了：它会带着用户的 MCP 服务一直开着，
    /// 下次切换账号时被当成"agy 命令行在运行"（2026-12-04 实测，DESIGN §4.3）。
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard case .ready(let dashboard, _) = startup else { return .terminateNow }
        // 先把窗口收起来，用户看到的是已经退出了；agy 在后台退完再真正退出
        for window in sender.windows {
            window.orderOut(nil)
        }
        Task {
            await dashboard.stopAgy()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

/// 启动时准备看板：找到 cua-driver、读取存盘的数据。任何一步失败都显示原因，不进入看板。
enum Startup {
    /// switchEnvironment：切换账号时用的 agy 和 Chrome（演示模式里是假的）
    case ready(Dashboard, SwitchEnvironment)
    case failed(String)

    static func load() -> Startup {
        #if DEBUG
        // 演示模式：用假数据，不碰真实数据，也不会打开 Chrome。
        // 在 Xcode 里打开：Product › Scheme › Edit Scheme… › Run › Arguments，加上 -sampleData
        if ProcessInfo.processInfo.arguments.contains("-sampleData") {
            return .ready(SampleData.dashboard(), SampleData.switchEnvironment)
        }
        #endif

        let dashboard: Dashboard
        do {
            dashboard = try Dashboard.live()
        } catch {
            return .failed(QuotaDisplay.message(for: error))
        }
        do {
            try dashboard.load()
        } catch {
            // 文件坏了就停下：如果当成"没有账号"继续用，下一次保存会把原来的账号表覆盖掉
            return .failed("""
                读取已保存的数据失败：\(error.localizedDescription)
                数据在 ~/Library/Application Support/AgySwitch/。为了不覆盖它，App 先不继续。
                """)
        }
        return .ready(dashboard, .live())
    }
}
