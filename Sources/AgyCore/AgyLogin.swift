import Foundation
import os

// 切换账号 = 用官方流程重新登录一次（DESIGN §8.1）。
//
// `agy login --no-browser` 先打印登录链接，然后从标准输入读授权码；成功时输出 `Signed in as <邮箱>.`。
// --no-browser 是官方参数：agy 不自己打开浏览器，链接由本工具在目标账号的 Chrome profile 里打开。
// 以前用的 `agy acp --login` 从 agy 1.5.30 起不能用了：Antigravity.app 登录过（"unified Google session"）后，
// 它直接报错，让用户改用 `agy login`（DESIGN §10.6）。
// 链接里的 code_challenge 只对生成它的那个进程有效，所以进程要一直开着，直到用户粘贴授权码。
// 授权码只在内存里经过一次：写进 agy 的标准输入，不保存、不打印、不写日志（DESIGN §2）。

public enum LoginError: Error, Equatable, Sendable {
    /// 没找到 agy 命令行
    case agyNotFound
    /// agy 一直没打印登录链接
    case noLoginURL
    /// agy 报告失败（授权码错误、过期……），附带它的原话
    case failed(String)
    /// `agy logout` 失败，附带它的原话
    case logoutFailed(String)
    /// 这次登录已经取消
    case cancelled
}

/// 一次登录：对应一个还开着、等授权码的 agy login 进程。
public protocol LoginSession: Sendable {
    /// 这一轮的登录链接（只对这个进程有效）
    var url: URL { get }
    /// 把授权码交给 agy，等它结束，返回登录上的邮箱。
    func submit(code: String) async throws -> String
    /// 取消：关掉 agy 的标准输入，agy 输出 login cancelled 后退出，原来的登录不变。
    func cancel() async
}

/// agy login 输出的解析（纯函数）。
enum AgyLoginOutput {
    /// 登录链接。要求链接后面已经有换行或空格，免得只读到半个链接。
    static func loginURL(in output: String) -> URL? {
        guard let match = output.firstMatch(of: /(https:\/\/\S+)\s/) else { return nil }
        return URL(string: String(match.1))
    }

    /// 登录上的邮箱。两种写法：
    /// - 登录成功：`Signed in as <邮箱>.`
    /// - `agy login --status`：`Signed in as <邮箱> (Google OAuth).`（2026-12-14 实测 agy 1.5.30）
    static func signedInEmail(in output: String) -> String? {
        let prefix = "Signed in as "
        for line in lines(of: output) where line.hasPrefix(prefix) {
            // 邮箱后面紧跟句号，或者一个空格再接括号里的登录方式
            guard let word = line.dropFirst(prefix.count).split(separator: " ").first else { continue }
            let email = word.hasSuffix(".") ? word.dropLast() : word
            if email.contains("@") { return String(email) }
        }
        return nil
    }

    /// 失败原因：agy 最后说的一句话，去掉开头的 `Error: `。例如 `couldn't log in: token exchange failed: …`
    static func failureReason(in output: String) -> String? {
        guard let last = lines(of: output).last else { return nil }
        let prefix = "Error: "
        return last.hasPrefix(prefix) ? String(last.dropFirst(prefix.count)) : last
    }

    private static func lines(of output: String) -> [String] {
        output.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
}

/// 真实实现：启动 agy login --no-browser。
public struct AgyLogin: Sendable {
    let executable: String
    /// 等登录链接出现的最长时间
    var urlTimeout: Duration = .seconds(20)

    /// agy 常见的安装位置。用完整路径启动：从 Finder 打开的 App，PATH 里没有这些目录。
    static let candidates = [
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/agy").path,
        "/opt/homebrew/bin/agy",
        "/usr/local/bin/agy",
    ]

    static func locate(candidates: [String] = candidates) throws -> String {
        guard let path = candidates.first(where: FileManager.default.isExecutableFile(atPath:)) else {
            throw LoginError.agyNotFound
        }
        return path
    }

    func start() async throws -> any LoginSession {
        try await AgyLoginProcess.launch(executable: executable, urlTimeout: urlTimeout)
    }

    /// 退出当前登录：`agy logout`（agy ≥ 1.5.28 官方命令，清除本机保存的凭据，DESIGN §8.4）。
    func logout() async throws {
        guard FileManager.default.isExecutableFile(atPath: executable) else {
            throw LoginError.agyNotFound
        }
        let result = try await ProcessRunner(timeout: .seconds(20)).run(executable, ["logout"])
        guard result.exitCode == 0 else {
            let stdout = String(decoding: result.stdout, as: UTF8.self)
            let text = [stdout, result.stderr].joined(separator: "\n")
            throw LoginError.logoutFailed(AgyLoginOutput.failureReason(in: text) ?? "agy 退出码 \(result.exitCode)")
        }
    }

    /// `agy login --status` 的结果。
    enum Status: Equatable, Sendable {
        case signedIn(String)
        case notLoggedIn
        /// 旧版 agy 不支持 `--status`，或成功输出格式认不出来（调用方可退回到 statusLine）
        case unsupported
    }

    /// `agy login --status`（agy ≥ 1.5.28）：不到 1 秒，不启动 MCP、不写日志、不触发过期 token 刷新（DESIGN §10.6）。
    func checkStatus() async throws -> Status {
        guard FileManager.default.isExecutableFile(atPath: executable) else {
            throw LoginError.agyNotFound
        }
        let result = try await ProcessRunner(timeout: .seconds(10)).run(executable, ["login", "--status"])
        let stdout = String(decoding: result.stdout, as: UTF8.self)
        let combined = [stdout, result.stderr].joined(separator: "\n")
        if result.exitCode == 0 {
            if let email = AgyLoginOutput.signedInEmail(in: stdout) {
                return .signedIn(AccountList.normalize(email))
            }
            return .unsupported
        }
        if Self.looksUnsupported(combined) {
            return .unsupported
        }
        if result.exitCode == 1 {
            return .notLoggedIn
        }
        throw AgyStatusError.exited
    }

    private static func looksUnsupported(_ output: String) -> Bool {
        let lower = output.lowercased()
        return lower.contains("unknown flag")
            || lower.contains("unknown command")
            || lower.contains("flag provided but not defined")
    }
}

/// 收集子进程的输出。读取在后台线程，使用在别的线程，所以用锁保护。
/// @unchecked Sendable：编译器看不出锁的保护，由我们自己保证。
final class OutputBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    private var finished = false

    func append(_ chunk: Data) { lock.withLock { data.append(chunk) } }
    func finish() { lock.withLock { finished = true } }
    var text: String { lock.withLock { String(decoding: data, as: UTF8.self) } }
    var isFinished: Bool { lock.withLock { finished } }
}

/// 一个开着的 agy login --no-browser 进程。
final class AgyLoginProcess: LoginSession, @unchecked Sendable {
    let url: URL
    private let executable: String
    private let process: Process
    private let input: FileHandle
    private let output: OutputBuffer
    /// 进程结束时给出退出码
    private let exitStatus: Task<Int32, Never>
    private let lock = NSLock()
    private var inputClosed = false

    private init(url: URL, executable: String, process: Process, input: FileHandle, output: OutputBuffer,
                 exitStatus: Task<Int32, Never>) {
        self.url = url
        self.executable = executable
        self.process = process
        self.input = input
        self.output = output
        self.exitStatus = exitStatus
    }

    deinit {
        // 没提交也没取消就被丢掉了：结束进程，不留后台的 agy
        if process.isRunning { process.terminate() }
    }

    /// 启动 agy，等它打印出登录链接。
    static func launch(executable: String, urlTimeout: Duration) async throws -> AgyLoginProcess {
        guard FileManager.default.isExecutableFile(atPath: executable) else {
            throw LoginError.agyNotFound
        }
        // agy 提前退出后再往它的输入里写，系统默认会发 SIGPIPE 结束整个 App。
        // 忽略这个信号，写入失败就只是一个普通的错误。
        signal(SIGPIPE, SIG_IGN)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["login", "--no-browser"]
        let inputPipe = Pipe()
        let outputPipe = Pipe()
        process.standardInput = inputPipe
        // 标准输出和标准错误合在一起读：失败原因可能在任何一个里
        process.standardOutput = outputPipe
        process.standardError = outputPipe

        let exitCodes = AsyncStream<Int32> { continuation in
            process.terminationHandler = { finished in
                continuation.yield(finished.terminationStatus)
                continuation.finish()
            }
        }
        let exitStatus = Task {
            var code: Int32 = -1
            for await value in exitCodes { code = value }
            return code
        }
        do {
            try process.run()
        } catch {
            exitStatus.cancel()
            throw LoginError.agyNotFound
        }

        // 后台线程一直读，直到管道关闭（进程退出）
        let output = OutputBuffer()
        let handle = outputPipe.fileHandleForReading
        DispatchQueue.global().async {
            while true {
                let chunk = handle.availableData   // 没有新内容时在这里等；管道关闭时返回空
                if chunk.isEmpty { break }
                output.append(chunk)
            }
            output.finish()
        }

        // 等登录链接出现
        let deadline = ContinuousClock.now.advanced(by: urlTimeout)
        while true {
            if let url = AgyLoginOutput.loginURL(in: output.text) {
                return AgyLoginProcess(url: url, executable: executable, process: process,
                                       input: inputPipe.fileHandleForWriting, output: output, exitStatus: exitStatus)
            }
            if output.isFinished {
                // 没打印链接就退出了
                _ = await exitStatus.value
                throw AgyLoginOutput.failureReason(in: output.text).map(LoginError.failed) ?? LoginError.noLoginURL
            }
            if ContinuousClock.now >= deadline {
                process.terminate()
                _ = await exitStatus.value
                throw LoginError.noLoginURL
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    func submit(code: String) async throws -> String {
        // 授权码只写进 agy 的标准输入，不保存、不打印
        let line = Data((code.trimmingCharacters(in: .whitespacesAndNewlines) + "\n").utf8)
        guard closeInput(writing: line) else { throw LoginError.cancelled }

        let exitCode = await waitForExit(timeout: .seconds(60))
        let text = output.text
        if exitCode == 0 {
            if let email = AgyLoginOutput.signedInEmail(in: text) {
                Logger.switching.notice("Read the email from agy's success line")
                return email
            }
            // 成功了，但那句话里没认出邮箱（agy 改了措辞）：问 agy 现在登录的是谁
            if let email = await statusEmail() {
                Logger.switching.notice("agy's success line had no email; read it from agy login --status")
                return email
            }
        }
        throw LoginError.failed(AgyLoginOutput.failureReason(in: text) ?? "agy 退出码 \(exitCode)")
    }

    /// `agy login --status`：不到 1 秒，只读不改（DESIGN §10.6）。
    private func statusEmail() async -> String? {
        guard case .signedIn(let email) = try? await AgyLogin(executable: executable).checkStatus() else {
            return nil
        }
        return email
    }

    func cancel() async {
        // 关掉输入 = 告诉 agy "没有授权码了"，它会输出 login cancelled 并退出
        _ = closeInput()
        _ = await waitForExit(timeout: .seconds(5))
    }

    /// 写入（可选）并关闭 agy 的标准输入。只做一次；已经关过就返回 false。
    private func closeInput(writing data: Data? = nil) -> Bool {
        lock.withLock {
            guard !inputClosed else { return false }
            inputClosed = true
            if let data { try? input.write(contentsOf: data) }
            try? input.close()
            return true
        }
    }

    /// 等进程结束（超时就结束它），再等后台线程把最后的输出读完。
    private func waitForExit(timeout: Duration) async -> Int32 {
        let watchdog = Task { [self] in
            try await Task.sleep(for: timeout)
            if process.isRunning { process.terminate() }
        }
        let code = await exitStatus.value
        watchdog.cancel()
        // 进程结束后管道很快就会关闭；最多再等 2 秒
        var waited = 0
        while !output.isFinished && waited < 100 {
            try? await Task.sleep(for: .milliseconds(20))
            waited += 1
        }
        return code
    }
}
