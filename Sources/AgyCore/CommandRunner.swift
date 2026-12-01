import Foundation

// 运行外部程序（cua-driver、open……）。
// 先定义一个接口（protocol），真实实现用 Process；测试时换成假的实现，
// 这样上层逻辑不用真的打开 Chrome 也能测试。

/// 一次运行的结果。
struct CommandResult: Sendable, Equatable {
    let exitCode: Int32
    let stdout: Data
    let stderr: String
}

enum CommandError: Error, Equatable, Sendable {
    /// 路径上没有这个程序，或者它不能执行
    case notExecutable(String)
    /// 超过时间还没结束，已被强制结束
    case timedOut(String)
}

/// 运行外部程序的接口。
protocol CommandRunner: Sendable {
    func run(_ executable: String, _ arguments: [String]) async throws -> CommandResult
}

/// 真实实现：用 Foundation 的 Process 启动子进程。
struct ProcessRunner: CommandRunner {
    /// 单条命令最长运行时间。cua-driver 读一次窗口通常不到 1 秒。
    var timeout: Duration = .seconds(60)

    func run(_ executable: String, _ arguments: [String]) async throws -> CommandResult {
        // 用完整路径启动，不依赖 PATH：从菜单栏 App 启动时，PATH 里没有 /opt/homebrew/bin。
        guard FileManager.default.isExecutableFile(atPath: executable) else {
            throw CommandError.notExecutable(executable)
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        // 进程结束时由系统回调通知，而不是用 waitUntilExit() 卡住一个线程干等。
        // AsyncStream 把"回调"变成可以 await 的序列。
        let exitCodes = AsyncStream<Int32> { continuation in
            process.terminationHandler = { finished in
                continuation.yield(finished.terminationStatus)
                continuation.finish()
            }
        }
        try process.run()

        // 超时保护：到点还没结束就结束它。正常结束时会被取消，sleep 抛出取消错误，不会执行 terminate。
        let watchdog = Task {
            try await Task.sleep(for: timeout)
            process.terminate()
        }
        defer { watchdog.cancel() }

        // stdout 和 stderr 必须同时读（async let 让两个读取并行进行）：
        // 只读一个的话，另一个管道的缓冲区（约 64 KB）写满后，子进程会卡住等我们读，形成死锁。
        async let stdout = Self.readAll(stdoutPipe.fileHandleForReading)
        async let stderr = Self.readAll(stderrPipe.fileHandleForReading)
        let (output, errors) = await (stdout, stderr)

        var exitCode: Int32 = -1
        for await code in exitCodes {
            exitCode = code
        }

        // watchdog 正常跑完（没被取消）= 超时了、进程是被我们结束的
        watchdog.cancel()
        if (try? await watchdog.value) != nil {
            throw CommandError.timedOut(executable)
        }
        return CommandResult(exitCode: exitCode, stdout: output, stderr: String(decoding: errors, as: UTF8.self))
    }

    /// 一直读到管道关闭（子进程退出时会关闭它的那一端）。
    ///
    /// 在 GCD 的系统线程上阻塞读取，每个管道各占一个线程，互不影响。
    /// 不用 `FileHandle.bytes`：实测几个命令同时运行时，读取会互相卡住约 60 秒，直到超时保护结束进程。
    private static func readAll(_ handle: FileHandle) async -> Data {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(returning: handle.readDataToEndOfFile())
            }
        }
    }
}
