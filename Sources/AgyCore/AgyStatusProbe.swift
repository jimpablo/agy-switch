import Darwin
import Foundation
import os

// 在一个虚拟终端（pty）里以交互模式启动 agy，临时挂一个 statusLine 命令，把状态 JSON 存进临时文件。
// - `--settings` 只对这一次启动生效、不保存，用户自己的 statusLine 配置不受影响。
// - `--log-file`（agy 官方参数）：这次启动的运行日志写进我们的临时文件夹，用完和它一起删掉，
//   不在 agy 自己的日志目录（~/.gemini/antigravity-cli/log/）里越积越多。
//   只启动、不发消息，不会生成会话记录（实测：前后都是同样多条）。
// - 不需要在终端里输入任何东西：拿到数据后结束 agy。
// - 拿到数据就返回，不等 agy 退出：它正常退出还要约 4 秒，界面不用跟着等。
//   退出在后台进行（AgyProcesses）；下一次启动 agy 之前先等它退完，同一时间只有一个我们启动的 agy。
// - App 退出前要结束所有我们启动的 agy（stopAll）。不然 App 一退出，agy 就没人管了：
//   它没有控制终端，收不到 SIGHUP，会带着用户的 MCP 服务一直开着（2026-12-04 实测，DESIGN §4.3）。
//   App 崩溃、被强制退出时来不及，下次启动 agy 之前再收拾（AgyLeftovers）。
// - `-p` 模式不会调用 statusLine（2026-11-30 实测），所以必须是交互模式，而交互模式要求 stdin/stdout 是终端。

public struct AgyStatusProbe: AgyStatusReading {
    /// 通过环境变量把临时文件的位置告诉 statusLine 命令：路径不用拼进命令里，不用操心引号
    static let fileVariable = "AGYSWITCH_STATUS_FILE"
    /// 先写到 .part，写完再改名：读的时候不会读到写了一半的 JSON
    static let settings = #"{"statusLine":{"type":"command","enabled":true,"command":"cat > \"$AGYSWITCH_STATUS_FILE.part\" && mv \"$AGYSWITCH_STATUS_FILE.part\" \"$AGYSWITCH_STATUS_FILE\""}}"#

    let executable: String
    /// 实测：登录很快时约 0.5 秒给出邮箱、约 3.5–4.7 秒给出额度；之后结束 agy 还要约 4 秒。
    /// 认证可能要 5 秒以上（见 loginGrace），所以总时限留宽一些
    var timeout: Duration = .seconds(30)
    var interval: Duration = .milliseconds(100)
    /// 刚启动时，即使已经登录，agent_state 也是 "authenticating"、没有邮箱。2026-11-30 实测只有约 0.4 秒。
    /// 但保存的 token 过期了（约 1 小时没用 agy）时，agy 要先联网刷新 token：2026-12-05 实测认证用了 5.1 秒，
    /// 以前的 5 秒界限会把已登录误报成"agy 没有登录"。一直这样超过这个时间，才算没登录
    var loginGrace: Duration = .seconds(15)
    var now: @Sendable () -> Date = { Date() }
    /// 启动 agy 之前、切换账号检查冲突之前：结束以前的 AgySwitch 留下的 agy（AgyLeftovers）。
    /// nil = 不做（测试用的假 agy 不该去动电脑上真的进程）
    var cleanUpLeftovers: (@Sendable () async -> Void)?
    /// 我们启动的 agy：还在运行的、正在后台退出的。复制这个 struct 时共用同一个（actor 是引用类型）
    let processes = AgyProcesses()

    public static func live() throws -> AgyStatusProbe {
        AgyStatusProbe(executable: try AgyLogin.locate(), cleanUpLeftovers: { await AgyLeftovers.cleanUp() })
    }

    public func read(includeQuota: Bool) async throws -> AgyStatus {
        // 上一个 agy 可能还在退出：等它退完再启动新的；以前留下的 agy 也先结束掉
        await waitUntilStopped()
        // App 正在退出：不再启动新的 agy
        guard await processes.isOpen else { throw CancellationError() }

        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("AgySwitch-status-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let statusFile = folder.appendingPathComponent("status.json")
        let logFile = folder.appendingPathComponent("agy.log")

        var environment = ProcessInfo.processInfo.environment
        environment[Self.fileVariable] = statusFile.path
        environment["TERM"] = "xterm-256color"   // 从 Finder 打开的 App 没有 TERM
        let terminal: PseudoTerminalProcess
        do {
            terminal = try PseudoTerminalProcess.launch(
                executable: executable, arguments: ["--settings", Self.settings, "--log-file", logFile.path],
                environment: environment, directory: folder)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        guard await processes.register(terminal, folder: folder) else {
            // 启动的同时 App 开始退出了：马上结束它
            await terminal.stop()
            try? FileManager.default.removeItem(at: folder)
            throw CancellationError()
        }

        let result: Result<AgyStatus, any Error>
        do {
            result = .success(try await waitForStatus(in: statusFile, terminal: terminal, includeQuota: includeQuota))
        } catch {
            result = .failure(error)
        }
        // 不论结果如何都要结束 agy，但不等它：在后台等它正常退出，再删临时文件夹（agy 退出前还会写日志）。
        // 放在单独的任务里还有一个好处：调用方被取消（比如关掉了窗口）也不影响，
        // 不会因为等待被打断而直接 SIGKILL、留下用户的 MCP 子进程。
        await processes.stopInBackground(terminal, folder: folder)
        do {
            return try result.get()
        } catch AgyStatusError.notLoggedIn {
            throw await confirmNotLoggedIn()
        }
    }

    /// 一直停在 authenticating 不等于没登录：保存的 token 过期后，agy 要先联网刷新、确认身份，
    /// 网络或代理不通时就一直卡在这里（2026-12-20 实测：Clash 的中转节点超时，看板误报"agy 没有登录"，
    /// 同一时间 Antigravity.app 也显示欢迎登录页，DESIGN §10.7）。
    /// 所以先用官方的 `agy login --status` 再确认一次：真没登录才报没登录；它报错就给出它的原话。
    private func confirmNotLoggedIn() async -> any Error {
        let login = AgyLogin(executable: executable, statusTimeout: min(timeout, .seconds(15)))
        do {
            switch try await login.checkStatus() {
            case .signedIn:
                return AgyStatusError.authenticationStalled
            case .notLoggedIn, .unsupported:
                // 旧版 agy 没有 --status，确认不了：保持原来的判断
                return AgyStatusError.notLoggedIn
            }
        } catch {
            return error
        }
    }

    public func readCurrentEmail() async throws -> String {
        let login = AgyLogin(executable: executable, statusTimeout: min(timeout, .seconds(15)))
        switch try await login.checkStatus() {
        case .signedIn(let email):
            return email
        case .notLoggedIn:
            throw AgyStatusError.notLoggedIn
        case .unsupported:
            return try await read(includeQuota: false).email
        }
    }

    public func waitUntilStopped() async {
        await processes.wait()
        await cleanUpLeftovers?()
    }

    public func stopAll() async {
        await processes.stopAll()
    }

    /// 每隔一会儿读一次临时文件，直到拿到需要的数据。
    private func waitForStatus(in file: URL, terminal: PseudoTerminalProcess,
                               includeQuota: Bool) async throws -> AgyStatus {
        var waited: Duration = .zero
        while waited < timeout {
            if let data = try? Data(contentsOf: file), let payload = AgyStatusLine.decode(data) {
                if let email = payload.normalizedEmail {
                    if !includeQuota {
                        return AgyStatus(email: email, snapshot: nil)
                    }
                    if let quota = payload.quota, !quota.isEmpty {
                        let snapshot = QuotaSnapshot(
                            email: email, fetchedAt: WebQuotaProbe.wholeSeconds(now()), source: .agyCLI,
                            plan: nil, groups: try AgyStatusLine.groups(from: quota))
                        return AgyStatus(email: email, snapshot: snapshot)
                    }
                } else if payload.agentState == "authenticating", waited >= loginGrace {
                    throw AgyStatusError.notLoggedIn
                }
            }
            if !terminal.isRunning {
                throw AgyStatusError.exited
            }
            try await Task.sleep(for: interval)
            waited += interval
        }
        throw AgyStatusError.timedOut
    }
}

/// 我们启动的 agy：还在运行的（包括还在读数据的），和正在后台退出的。
/// 后台退出一个接一个排队；wait() 等它们全部做完。stopAll() 在 App 退出前结束所有还开着的。
/// actor：登记、退出、等待可能同时从不同的任务调用，actor 保证这些记录不会被同时读写。
actor AgyProcesses {
    /// 还没结束的 agy 和它的临时文件夹
    private var running: [ObjectIdentifier: (terminal: PseudoTerminalProcess, folder: URL)] = [:]
    /// 最后一个后台退出；新的排在它后面
    private var last: Task<Void, Never>?
    /// false = App 要退出了，不再启动新的 agy
    private(set) var isOpen = true

    /// 登记刚启动的 agy。App 正在退出时返回 false，调用方要马上结束它。
    func register(_ terminal: PseudoTerminalProcess, folder: URL) -> Bool {
        guard isOpen else { return false }
        running[ObjectIdentifier(terminal)] = (terminal, folder)
        return true
    }

    /// 在后台结束 agy，退完再删临时文件夹（agy 退出前还会写日志）。
    func stopInBackground(_ terminal: PseudoTerminalProcess, folder: URL) {
        let previous = last
        // 新建的 Task 不继承调用方的取消状态：调用方被取消了，退出也照常做完
        last = Task {
            await previous?.value
            await terminal.stop()
            try? FileManager.default.removeItem(at: folder)
            forget(terminal)
        }
    }

    private func forget(_ terminal: PseudoTerminalProcess) {
        running[ObjectIdentifier(terminal)] = nil
    }

    func wait() async {
        await last?.value
    }

    /// App 退出前：不再启动新的 agy，结束所有还开着的（同时进行），等它们全部退完。
    func stopAll() async {
        isOpen = false
        let entries = Array(running.values)
        await withTaskGroup(of: Void.self) { group in
            for entry in entries {
                group.addTask {
                    await entry.terminal.stop()
                    try? FileManager.default.removeItem(at: entry.folder)
                }
            }
        }
        await last?.value
    }
}

/// 在虚拟终端里运行的一个进程。
/// @unchecked Sendable：Process 和 FileHandle 本身不是 Sendable，这里只在 launch / stop 里操作它们。
final class PseudoTerminalProcess: @unchecked Sendable {
    private let process: Process
    private let master: FileHandle
    /// 正在进行（或已经做完）的结束。stop() 可能被调用两次（读完数据时、App 退出时），只结束一次
    private let stopping = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)

    private init(process: Process, master: FileHandle) {
        self.process = process
        self.master = master
    }

    static func launch(executable: String, arguments: [String], environment: [String: String],
                       directory: URL) throws -> PseudoTerminalProcess {
        guard FileManager.default.isExecutableFile(atPath: executable) else {
            throw LoginError.agyNotFound
        }
        // openpty 创建一对相连的端点：master 是"终端窗口"这一端，slave 交给 agy 当作它的终端
        var masterFD: Int32 = -1
        var slaveFD: Int32 = -1
        var size = winsize(ws_row: 40, ws_col: 160, ws_xpixel: 0, ws_ypixel: 0)
        guard openpty(&masterFD, &slaveFD, nil, nil, &size) == 0 else {
            throw CommandError.notExecutable(executable)
        }
        let master = FileHandle(fileDescriptor: masterFD, closeOnDealloc: true)
        let slave = FileHandle(fileDescriptor: slaveFD, closeOnDealloc: true)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = directory
        process.standardInput = slave
        process.standardOutput = slave
        process.standardError = slave

        // agy 会不停地往终端里画界面。必须一直读走，否则缓冲区满了 agy 就卡住。
        // 用 read(upToCount:)：出错时抛 Swift 错误；availableData 出错会直接让程序崩溃。
        master.readabilityHandler = { handle in
            let data = try? handle.read(upToCount: 65_536)
            if data?.isEmpty ?? true {
                handle.readabilityHandler = nil   // agy 退出了（读到结尾或出错）
            }
        }

        do {
            try process.run()
        } catch {
            master.readabilityHandler = nil
            throw LoginError.agyNotFound
        }
        try? slave.close()   // agy 已经拿到了自己的一份；我们这边不再需要
        return PseudoTerminalProcess(process: process, master: master)
    }

    var isRunning: Bool { process.isRunning }

    /// 结束 agy：先 SIGTERM，等它自己退出，10 秒还不退才 SIGKILL。
    /// - 要等它正常退出：agy 启动时会带起用户配置的 MCP 服务（子进程），正常退出时会一起关掉，
    ///   直接 SIGKILL 会把它们留下来（2026-11-30 实测：SIGTERM 后约 3.9 秒退出，子进程都关掉了）。
    /// - 只按一次 Ctrl-C（SIGINT）在启动阶段退不掉（实测）。
    /// 可以调用多次：后来的调用等第一次的结束做完。
    func stop() async {
        let task = stopping.withLock { task in
            if let task { return task }
            let started = Task { await self.terminateAndWait() }
            task = started
            return started
        }
        await task.value
    }

    private func terminateAndWait() async {
        if process.isRunning {
            process.terminate()
            for _ in 0..<100 where process.isRunning {
                try? await Task.sleep(for: .milliseconds(100))
            }
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
                for _ in 0..<10 where process.isRunning {
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
        }
        master.readabilityHandler = nil
        try? master.close()
    }
}
