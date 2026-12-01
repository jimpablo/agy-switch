import AppKit
import Foundation
import Observation

// 切换账号的流程（DESIGN §8.1）：
// 1. 检查 Antigravity.app 和 agy 有没有在运行（它们和本工具共用一份登录），在运行就请用户先退出；
// 2. 启动 agy acp --login，拿到这一轮的登录链接；
// 3. 用户在目标账号的 Chrome 里打开链接、点"允许"、复制授权码，粘贴回来；
// 4. 把授权码交给 agy；成功时以 agy 说的邮箱为准，记为当前账号。
// 每次切换都由用户发起，"允许"也由用户自己点（DESIGN §2）。

/// 切换流程用到的外部操作。测试时换成假的。
public struct SwitchEnvironment: Sendable {
    /// 正在运行、会和切换冲突的程序的名字
    public var runningApps: @Sendable () async -> [String]
    public var startLogin: @Sendable () async throws -> any LoginSession
    /// 在这个邮箱的 Chrome profile 里打开网址（切到前台）
    public var openInChrome: @Sendable (URL, String) async throws -> Void

    public init(runningApps: @escaping @Sendable () async -> [String],
                startLogin: @escaping @Sendable () async throws -> any LoginSession,
                openInChrome: @escaping @Sendable (URL, String) async throws -> Void) {
        self.runningApps = runningApps
        self.startLogin = startLogin
        self.openInChrome = openInChrome
    }

    /// 真实环境：真的 agy、真的 Chrome。
    public static func live() -> SwitchEnvironment {
        let runner = ProcessRunner()
        return SwitchEnvironment(
            runningApps: {
                var names: [String] = []
                if !NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.antigravity").isEmpty {
                    names.append("Antigravity")
                }
                // pgrep -x：进程名正好是 agy 的（终端里开着的 agy 会话）。找到时退出码是 0
                if let result = try? await runner.run("/usr/bin/pgrep", ["-x", "agy"]), result.exitCode == 0 {
                    names.append("agy 命令行")
                }
                return names
            },
            startLogin: {
                try await AgyLogin(executable: AgyLogin.locate()).start()
            },
            openInChrome: { url, email in
                // 和查额度不同，这里不加 -g：用户要在这个页面上选账号、点"允许"，所以切到前台
                let result = try await runner.run("/usr/bin/open", [
                    "-na", "Google Chrome", "--args", "--profile-email=\(email)", url.absoluteString,
                ])
                guard result.exitCode == 0 else { throw WebQuotaError.chromeOpenFailed }
            })
    }
}

/// 一次切换。界面上的切换窗口显示它的 step。
@MainActor
@Observable
public final class AccountSwitch {
    public enum Step: Equatable, Sendable {
        /// 正在检查有没有冲突的程序
        case checking
        /// 这些程序在运行，请用户先退出
        case appsRunning([String])
        /// 正在刷新额度（或已经有一个切换），稍后再试
        case busy
        /// 正在启动 agy 登录
        case starting
        /// 等用户在浏览器里授权，再把授权码粘贴回来
        case waitingForCode(URL)
        /// 正在把授权码交给 agy
        case submitting
        case succeeded(email: String)
        case failed(String)
    }

    /// 要切换到的账号
    public let target: String
    public private(set) var step: Step = .checking
    /// 打开 Chrome 失败时的提示（这时可以用"复制链接"）
    public private(set) var openError: String?

    /// 登录上的不是目标账号（用户在浏览器里选了别的号）
    public var loggedInOtherAccount: Bool {
        guard case .succeeded(let email) = step else { return false }
        return AccountList.normalize(email) != target
    }

    @ObservationIgnored private let dashboard: Dashboard
    @ObservationIgnored private let environment: SwitchEnvironment
    @ObservationIgnored private var session: (any LoginSession)?
    /// 是否拿着 Dashboard 的"切换中"锁（拿着时不能刷新额度）
    @ObservationIgnored private var holdsLock = false
    /// 用户已经关掉了切换窗口
    @ObservationIgnored private var closed = false

    public init(target: String, dashboard: Dashboard, environment: SwitchEnvironment) {
        self.target = AccountList.normalize(target)
        self.dashboard = dashboard
        self.environment = environment
    }

    /// 开始，或者失败后重试：检查冲突的程序，然后启动 agy 登录（每次都是新的链接）。
    public func start() async {
        guard session == nil, !holdsLock else { return }
        closed = false
        openError = nil
        step = .checking

        let running = await environment.runningApps()
        guard !closed else { return }
        guard running.isEmpty else {
            step = .appsRunning(running)
            return
        }
        guard dashboard.beginSwitch() else {
            step = .busy
            return
        }
        holdsLock = true
        step = .starting

        do {
            let session = try await environment.startLogin()
            if closed {
                // 等 agy 启动的时候，用户已经关掉了窗口
                await session.cancel()
                return
            }
            self.session = session
            step = .waitingForCode(session.url)
        } catch {
            finish(.failed(QuotaDisplay.message(for: error)))
        }
    }

    /// 在目标账号的 Chrome profile 里打开登录链接。
    public func openInChrome() async {
        guard case .waitingForCode(let url) = step else { return }
        do {
            try await environment.openInChrome(url, target)
            openError = nil
        } catch {
            openError = "打不开 Chrome，请用“复制链接”，粘贴到这个账号的 Chrome 里打开。"
        }
    }

    /// 把用户粘贴的授权码交给 agy。
    public func submit(code: String) async {
        guard case .waitingForCode = step, let session else { return }
        let code = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty else { return }
        step = .submitting
        do {
            let email = try await session.submit(code: code)
            dashboard.recordLogin(email: email)
            finish(.succeeded(email: email))
        } catch {
            finish(.failed(QuotaDisplay.message(for: error)))
        }
    }

    /// 取消（关掉切换窗口时调用）：原来的登录不变。
    public func cancel() async {
        closed = true
        let session = self.session
        finish(nil)
        await session?.cancel()
    }

    /// 结束这一轮：丢掉登录进程，交还"切换中"的锁。
    private func finish(_ next: Step?) {
        session = nil
        if holdsLock {
            dashboard.endSwitch()
            holdsLock = false
        }
        if let next { step = next }
    }
}
