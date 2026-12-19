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
    /// 剥离终端控制序列（7/8 位 CSI、OSC 超链接以及 `tput sgr0` 等 nF 字符集序列），
    /// 避免 `CLICOLOR_FORCE=1` 等带色输出干扰解析。
    static func strippingANSI(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: { $0 == "\u{1B}" || $0 == "\u{9B}" || $0 == "\u{9D}" }) else {
            return text
        }
        let pattern = /(?:\u{1B}\[|\u{9B})[\u{30}-\u{3F}]*[\u{20}-\u{2F}]*[\u{40}-\u{7E}]|(?:\u{1B}\]|\u{9D})[^\u{07}\u{1B}\u{9C}\r\n]*(?:\u{07}|\u{1B}\\|\u{9C})|\u{1B}[\u{20}-\u{2F}]+[\u{30}-\u{7E}]/
            .matchingSemantics(.unicodeScalar)
        return text.replacing(pattern, with: "")
    }

    /// 登录链接。要求链接后面已经有换行或空格，免得只读到半个链接。
    static func loginURL(in output: String) -> URL? {
        let plain = strippingANSI(output)
        guard let match = plain.firstMatch(of: /(https:\/\/\S+)\s/) else { return nil }
        let candidate = match.1
        // 流式读取时可能截断在半个转义序列处；`URL(string:)` 会把 ESC 编码成 `%1B`，须直接拒收等待后续输出
        guard !candidate.unicodeScalars.contains(where: { $0.value < 0x20 || ($0.value >= 0x7F && $0.value <= 0x9F) }) else {
            return nil
        }
        return URL(string: String(candidate))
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

    /// 失败原因：优先取最后一条 `Error: …` 里的内容，没有时取 agy 最后说的一句话。
    /// 例如 `couldn't log in: token exchange failed: …`
    static func failureReason(in output: String) -> String? {
        let lines = lines(of: output)
        if let reason = lines.reversed().compactMap(errorBody(of:)).first {
            return reason
        }
        return lines.reversed().first { !hasErrorPrefix($0) }
    }

    /// 根据 `agy login --status` 的退出码和输出判断状态（纯函数）。
    ///
    /// 退出码 1 不等于未登录：access_token 过期时 `agy login --status` 会联网校验/刷新凭据，
    /// 代理或网络异常时同样以退出码 1 输出 `Error: could not verify saved credentials: …`。
    static func status(exitCode: Int32, stdout: String, stderr: String) throws -> AgyLogin.Status {
        let cleanStdout = strippingANSI(stdout)
        let cleanStderr = strippingANSI(stderr)
        if exitCode == 0 {
            if let email = signedInEmail(in: cleanStdout) ?? signedInEmail(in: cleanStderr) {
                return .signedIn(AccountList.normalize(email))
            }
            return .unsupported
        }
        let combined = [cleanStdout, cleanStderr].joined(separator: "\n")
        if looksUnsupported(combined) {
            return .unsupported
        }
        if exitCode == 1, looksNotLoggedIn(in: combined) {
            return .notLoggedIn
        }
        if let reason = failureReason(in: combined) {
            throw AgyStatusError.failed(reason)
        }
        throw AgyStatusError.exited
    }

    private static func looksUnsupported(_ output: String) -> Bool {
        let lower = strippingANSI(output).lowercased()
        return lower.contains("unknown flag")
            || lower.contains("unknown command")
            || lower.contains("flag provided but not defined")
            || lower.contains("flags provided but not defined")
            || lower.contains(#"unexpected argument "login""#)
    }

    private enum NotLoggedInLineMatch {
        /// 自身即可成立的未登录句（裸未登录句，或句内已带无害 `agy login` 引导提示）
        case complete
        /// 带非报错括号限定语、但本行尚未给出引导提示（如 `not signed in (Google OAuth).`），须与提示行配对
        case needsHint
    }

    /// 只有输出明确说明未登录、且不包含任何报错或无法识别的附加行时，才判定为未登录。
    /// 允许同句或换行附带引导登录的提示（如 `Run 'agy login' to sign in.`、`not signed in (Google OAuth); run 'agy login' to sign in`）。
    static func looksNotLoggedIn(in output: String) -> Bool {
        let lines = lines(of: output)
        guard !lines.isEmpty else { return false }

        var matchedComplete = false
        var matchedNeedsHint = false
        var sawHint = false
        for line in lines {
            let hasError = hasErrorPrefix(line)
            let body: String
            if hasError {
                guard let stripped = errorBody(of: line) else { return false }
                body = stripped.lowercased()
            } else {
                body = line.lowercased()
            }
            if let match = notLoggedInStatementMatch(body) {
                switch match {
                case .complete: matchedComplete = true
                case .needsHint: matchedNeedsHint = true
                }
            } else if !hasError && isSignInHint(body) {
                sawHint = true
            } else {
                return false
            }
        }
        return (matchedComplete || matchedNeedsHint) && (!matchedNeedsHint || sawHint)
    }

    private static let notLoggedInPhrases = [
        "you are not signed in to any account",
        "not signed in to any account",
        "you are not currently signed in",
        "not currently signed in",
        "currently not signed in",
        "you are not signed in",
        "not signed in",
        "you are not logged in to any account",
        "not logged in to any account",
        "you are not currently logged in",
        "not currently logged in",
        "currently not logged in",
        "you are not logged in",
        "not logged in",
        "not authenticated",
        "no saved credentials found",
        "no saved credentials",
        "no credentials found",
    ]

    private static func notLoggedInStatementMatch(_ body: String) -> NotLoggedInLineMatch? {
        var best: NotLoggedInLineMatch?
        for phrase in notLoggedInPhrases where body.hasPrefix(phrase) {
            let rest = body.dropFirst(phrase.count)
            switch allowedNotLoggedInTailMatch(rest) {
            case .complete:
                return .complete
            case .needsHint:
                best = .needsHint
            case nil:
                continue
            }
        }
        return best
    }

    private static func allowedNotLoggedInTailMatch(_ rest: Substring) -> NotLoggedInLineMatch? {
        guard let first = rest.first else { return .complete }
        switch first {
        case ".", "!":
            let after = rest.dropFirst().trimmingCharacters(in: .whitespaces)
            return (after.isEmpty || isBenignFollowUp(after)) ? .complete : nil
        case ";", ",":
            let after = rest.dropFirst().trimmingCharacters(in: .whitespaces)
            return (!after.isEmpty && isBenignFollowUp(after)) ? .complete : nil
        case " ", "\t":
            let after = rest.trimmingCharacters(in: .whitespaces)
            if after.hasPrefix("(") {
                return parenthesizedTailMatch(after)
            }
            return isDashedFollowUp(after) ? .complete : nil
        default:
            // 明确拒绝冒号（例如 "Error: not signed in: failed to open keyring"）以及其他任意后缀
            return nil
        }
    }

    private static func isDashedFollowUp(_ text: String, allowParenthesized: Bool = true) -> Bool {
        for dash in ["—", "–", "- "] where text.hasPrefix(dash) {
            let tail = text.dropFirst(dash.count).trimmingCharacters(in: .whitespaces)
            guard !tail.isEmpty else { return false }
            return allowParenthesized ? isBenignFollowUp(tail) : isSignInHint(tail)
        }
        return false
    }

    /// 把 `(<inner>)<rest>` 拆成首对括号里的内容和右括号之后的剩余文本；拒绝空括号或嵌套左括号。
    private static func splitParenthesizedPrefix(_ text: String) -> (inner: String, rest: Substring)? {
        guard text.hasPrefix("("), let closeIndex = text.firstIndex(of: ")") else { return nil }
        let innerStart = text.index(after: text.startIndex)
        let inner = text[innerStart..<closeIndex].trimmingCharacters(in: .whitespaces)
        guard !inner.isEmpty, !inner.contains("(") else { return nil }
        return (inner, text[text.index(after: closeIndex)...])
    }

    /// 解析紧跟在未登录短语之后的括号片段：
    /// - 括号位于句尾时：引导登录提示或等价的未登录短语可直接成立（如 `(run 'agy login' to sign in)`、`(no saved credentials)`）；
    ///   非报错限定语（如 `(Google OAuth).`）返回 `.needsHint`，仅在后续另起一行给出无害 `agy login` 提示时才成立；
    /// - 括号后紧跟分隔符与 `agy login` 引导提示时（对应 agy 1.6.1 的 `not signed in (%s); run '%s login' to sign in`），
    ///   允许非报错限定语（如 `Google OAuth`、`token expired`），同时拒绝括号内含网络/钥匙串/I/O 报错信号的内容。
    private static func parenthesizedTailMatch(_ text: String) -> NotLoggedInLineMatch? {
        guard let (inner, afterParen) = splitParenthesizedPrefix(text) else { return nil }
        if isEmptyOrSentencePunctuation(afterParen) {
            if isSignInHint(inner) || isBareNotLoggedInPhrase(inner) {
                return .complete
            }
            return isBenignNotLoggedInQualifier(inner) ? .needsHint : nil
        }
        return (isBenignNotLoggedInQualifier(inner) && isHintAfterQualifier(afterParen)) ? .complete : nil
    }

    private static func isEmptyOrSentencePunctuation(_ text: Substring) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        return trimmed.allSatisfy { $0 == "." || $0 == "!" }
    }

    private static func isHintAfterQualifier(_ text: Substring) -> Bool {
        guard let first = text.first else { return false }
        switch first {
        case ";", ",", ".", "!":
            let after = text.dropFirst().trimmingCharacters(in: .whitespaces)
            return !after.isEmpty && isSignInHint(after)
        case " ", "\t":
            let after = text.trimmingCharacters(in: .whitespaces)
            return isDashedFollowUp(after, allowParenthesized: false)
        default:
            return false
        }
    }

    private static func isParenthesizedFollowUp(_ text: String) -> Bool {
        guard let (inner, afterParen) = splitParenthesizedPrefix(text),
              isEmptyOrSentencePunctuation(afterParen) else {
            return false
        }
        return isSignInHint(inner) || isBareNotLoggedInPhrase(inner)
    }

    private static func isBenignFollowUp(_ text: String) -> Bool {
        if isSignInHint(text) { return true }
        if text.hasPrefix("(") { return isParenthesizedFollowUp(text) }
        return false
    }

    private static func isBareNotLoggedInPhrase(_ text: String) -> Bool {
        var trimmed = text.trimmingCharacters(in: .whitespaces)
        while trimmed.hasSuffix(".") || trimmed.hasSuffix("!") {
            trimmed.removeLast()
        }
        return notLoggedInPhrases.contains(trimmed)
    }

    private static let errorSignalSubstrings = [
        "://",
        "error",
        "fail",
        "could not",
        "couldn't",
        "cannot",
        "can't",
        "unable",
        "unavailable",
        "timeout",
        "timed out",
        "deadline",
        "canceled",
        "cancelled",
        "refused",
        "reset by peer",
        "connection reset",
        "connection closed",
        "closed connection",
        "connection aborted",
        "broken pipe",
        "proxy",
        "localhost",
        "keyring",
        "keychain",
        "token storage",
        "credential store",
        "secitem",
        "osstatus",
        "keybag",
        "locked",
        "denied",
        "permission",
        "not permitted",
        "not allowed",
        "unreachable",
        "network",
        "offline",
        "disconnected",
        "no such host",
        "no such file",
        "no route",
        "bad file descriptor",
        "too many open files",
        "is a directory",
        "certificate",
        "handshake",
        "x509",
        "unknown authority",
        "server misbehaving",
        "bad gateway",
        "too many requests",
        "forbidden",
        "i/o",
        "input/output",
        "corrupt",
        "unexpected",
        "malformed",
        "unmarshal",
        "invalid character",
        "invalid json",
        "read-only",
        "no space left",
    ]

    private static let errorSignalWords: Set<Substring> = [
        "eof", "http", "https", "socks", "dial", "tcp", "udp", "dns", "lookup",
        "tls", "ssl", "socket", "io", "panic", "syscall", "dbus",
        "etimedout", "econnrefused", "econnreset", "econnaborted", "enoent",
        "eacces", "eperm", "epipe", "eio", "enetunreach", "ehostunreach",
        "ehostdown", "enetdown", "ebadf", "emfile", "enospc", "erofs",
        "eagain", "einval",
    ]

    private static func isPrintableASCII(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy { $0 == "\t" || ($0.value >= 0x20 && $0.value <= 0x7E) }
    }

    /// 识别网络、代理、钥匙串、I/O、HTTP 4xx/5xx、OSStatus 与 Go/POSIX 哨兵错误信号。
    private static func containsErrorSignal(_ text: String) -> Bool {
        if errorSignalSubstrings.contains(where: text.contains) {
            return true
        }
        // 按非 ASCII 字母切分单词，避免 `io.eof`、`net.err`、`ssl3_read_bytes` 被整体视为一个词而漏判，
        // 同时用 `hasPrefix("err")` 捕获 `os.ErrNotExist`、`net.ErrClosed`、`errSecInteractionNotAllowed` 等哨兵错误，
        // 且不会误杀 `session`、`authentication` 里的 `io`。
        let words = text.split { !($0.isASCII && $0.isLetter) }
        if words.contains(where: { $0.hasPrefix("err") || errorSignalWords.contains($0) }) {
            return true
        }
        // 拒绝 HTTP 4xx/5xx 状态码（如 `502 bad gateway`）、负整数错误码（如 `OSStatus -25308`）、IPv4 与文件路径
        return text.firstMatch(of: /(?:^|[^0-9])[45][0-9]{2}(?:$|[^0-9])/) != nil
            || text.firstMatch(of: /(?:^|\s)-[0-9]{2,}(?:$|[^0-9])/) != nil
            || text.firstMatch(of: /(?:^|[^0-9])\d{1,3}(?:\.\d{1,3}){3}(?:$|[^0-9])/) != nil
            || text.firstMatch(of: /(?:^|\s)(?:~\/|\.\.?\/|\/[a-z0-9._-])/) != nil
    }

    /// 括号内允许出现非报错限定语（如 `Google OAuth`、`token expired`、`no saved credentials`），
    /// 但只要包含非 ASCII 本地化报错、冒号/分号/双引号或网络、代理、钥匙串、I/O 等报错信号就一律拒绝。
    private static func isBenignNotLoggedInQualifier(_ text: String) -> Bool {
        guard !text.isEmpty,
              isPrintableASCII(text),
              !text.contains(":"),
              !text.contains(";"),
              !text.contains("\""),
              !text.contains("("),
              !text.contains(")") else {
            return false
        }
        return !containsErrorSignal(text)
    }

    /// `%s` 若展开为完整路径或相对路径（如 `/Users/Alice Smith/.local/bin/agy login`、`./agy login`），
    /// 先归一为 `agy login`，免得路径里的 `.local`、空格或非 ASCII 用户名被误杀。
    private static func normalizeAgyExecutablePath(in text: String) -> String {
        var normalized = text
        normalized = normalized.replacing(/'(?:~\/|\.\.?\/|\/)(?:[^'`":;()]*\/)?agy login(?=[ '])/, with: "'agy login")
        normalized = normalized.replacing(/`(?:~\/|\.\.?\/|\/)(?:[^'`":;()]*\/)?agy login(?=[ `])/, with: "`agy login")
        normalized = normalized.replacing(/"(?:~\/|\.\.?\/|\/)(?:[^'`":;()]*\/)?agy login(?=[ "])/, with: "\"agy login")
        return normalized.replacing(/(^|\s)(?:~\/|\.\.?\/|\/)(?:[^\s'`":;()]*\/)?agy login(?=$|\s)/) { match in
            "\(match.1)agy login"
        }
    }

    /// 引导用户运行 `agy login` 的单句无害提示，排除携带错误详情的句子。
    private static func isSignInHint(_ text: String) -> Bool {
        var cleaned = text.trimmingCharacters(in: .whitespaces)
        while cleaned.hasSuffix(".") || cleaned.hasSuffix("!") {
            cleaned.removeLast()
        }
        cleaned = normalizeAgyExecutablePath(in: cleaned)
        guard isPrintableASCII(cleaned),
              cleaned.firstMatch(of: /(?:^|[\s'`"])agy login(?:$|[\s'`"])/) != nil,
              !cleaned.contains(":"),
              !cleaned.contains("."),
              !cleaned.contains(";"),
              !cleaned.contains("("),
              !cleaned.contains(")") else {
            return false
        }
        let starters = [
            "run ",
            "please run ",
            "use ",
            "to sign in",
            "to log in",
            "sign in with ",
            "log in with ",
        ]
        guard starters.contains(where: cleaned.hasPrefix) else { return false }
        let hintErrorSignals = ["invalid", "expired", "revoked"]
        return !containsErrorSignal(cleaned) && !hintErrorSignals.contains(where: cleaned.contains)
    }

    private static func hasErrorPrefix(_ line: String) -> Bool {
        let lower = line.lowercased()
        guard lower.hasPrefix("error:") else { return false }
        let rest = lower.dropFirst("error:".count)
        return rest.first.map(\.isWhitespace) ?? true
    }

    private static func errorBody(of line: String) -> String? {
        guard hasErrorPrefix(line) else { return nil }
        let body = line.dropFirst("error:".count).trimmingCharacters(in: .whitespaces)
        return body.isEmpty ? nil : body
    }

    private static func lines(of output: String) -> [String] {
        strippingANSI(output).split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
}

/// 真实实现：启动 agy login --no-browser。
public struct AgyLogin: Sendable {
    let executable: String
    /// 等登录链接出现的最长时间
    var urlTimeout: Duration = .seconds(20)
    /// 等 `agy login --status` 结束的最长时间（access_token 过期时会联网校验/刷新）
    var statusTimeout: Duration = .seconds(15)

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

    /// `agy login --status`（agy ≥ 1.5.28）：不启动交互式界面或 MCP、不写日志；
    /// token 有效时不到 1 秒，但 access_token 过期时会联网向 Google 校验/刷新凭据，
    /// 代理或网络异常时也会以退出码 1 报错（DESIGN §10.6）。
    func checkStatus() async throws -> Status {
        guard FileManager.default.isExecutableFile(atPath: executable) else {
            throw LoginError.agyNotFound
        }
        let result: CommandResult
        do {
            result = try await ProcessRunner(timeout: statusTimeout).run(executable, ["login", "--status"])
        } catch CommandError.timedOut {
            throw AgyStatusError.timedOut
        } catch CommandError.notExecutable {
            throw LoginError.agyNotFound
        }
        let stdout = String(decoding: result.stdout, as: UTF8.self)
        return try AgyLoginOutput.status(exitCode: result.exitCode, stdout: stdout, stderr: result.stderr)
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
            if let email = try await statusEmail() {
                Logger.switching.notice("agy's success line had no email; read it from agy login --status")
                return email
            }
        }
        throw LoginError.failed(AgyLoginOutput.failureReason(in: text) ?? "agy 退出码 \(exitCode)")
    }

    /// `agy login --status`：不启动交互式界面或 MCP、不写日志（DESIGN §10.6）。
    private func statusEmail() async throws -> String? {
        switch try await AgyLogin(executable: executable).checkStatus() {
        case .signedIn(let email):
            return email
        case .notLoggedIn, .unsupported:
            return nil
        }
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
