import Foundation
import Testing
@testable import AgyCore

// ProcessRunner 的测试：真的运行系统自带的小程序（echo、sh、sleep），不碰 Chrome。

@Test func capturesStandardOutput() async throws {
    let result = try await ProcessRunner().run("/bin/echo", ["hello"])
    #expect(result.exitCode == 0)
    #expect(String(decoding: result.stdout, as: UTF8.self) == "hello\n")
    #expect(result.stderr == "")
}

@Test func capturesExitCodeAndStandardError() async throws {
    let result = try await ProcessRunner().run("/bin/sh", ["-c", "echo oops >&2; exit 3"])
    #expect(result.exitCode == 3)
    #expect(result.stderr == "oops\n")
}

/// 输出很大时不能卡死：stdout 写 1 MB，stderr 再写 100 KB。
/// 如果先把 stdout 读完再读 stderr，子进程会卡在写 stderr 上（管道缓冲区只有约 64 KB），
/// stdout 永远等不到结束，两边互相等——这就是"死锁"。
@Test func readsLargeOutputWithoutDeadlock() async throws {
    let result = try await ProcessRunner().run("/bin/sh", [
        "-c", "head -c 1000000 /dev/zero; head -c 100000 /dev/zero >&2",
    ])
    #expect(result.exitCode == 0)
    #expect(result.stdout.count == 1_000_000)
    #expect(result.stderr.utf8.count == 100_000)
}

@Test func stopsCommandThatRunsTooLong() async throws {
    let runner = ProcessRunner(timeout: .milliseconds(200))
    await #expect(throws: CommandError.timedOut("/bin/sleep")) {
        try await runner.run("/bin/sleep", ["5"])
    }
}

@Test func reportsMissingExecutable() async throws {
    await #expect(throws: CommandError.notExecutable("/no/such/program")) {
        try await ProcessRunner().run("/no/such/program", [])
    }
}
