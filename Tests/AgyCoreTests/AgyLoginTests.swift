import Foundation
import Testing
@testable import AgyCore

// 登录进程的测试（DESIGN §8.1）。不运行真的 agy：用一个打印同样内容的小脚本代替。

/// agy acp --login 等待授权码时的输出（2026-11-30 实测 agy 1.5.20；链接参数换成了假的）。
private let prompt = """
    Open this link in a browser to log in with Google:

      https://accounts.google.com/o/oauth2/auth?client_id=test&state=abc

    Then paste the authorization code, or the full URL of the page you land on, and press Enter:


    """

// MARK: - 输出解析

@Test func findsLoginURL() {
    #expect(AgyLoginOutput.loginURL(in: prompt)?.absoluteString
        == "https://accounts.google.com/o/oauth2/auth?client_id=test&state=abc")
}

/// 链接后面还没有换行：可能只读到了一半，不算
@Test func ignoresUnfinishedURL() {
    #expect(AgyLoginOutput.loginURL(in: "Open this link:\n\n  https://accounts.google.com/o/oauth2/auth?cli") == nil)
}

@Test func findsLoggedInEmail() {
    #expect(AgyLoginOutput.loggedInEmail(in: prompt + "Logged in as bob@example.com.\n") == "bob@example.com")
    #expect(AgyLoginOutput.loggedInEmail(in: prompt + "login cancelled: no authorization code was entered\n") == nil)
}

@Test func failureReasonIsLastLine() {
    let reason = #"couldn't log in: token exchange failed: oauth2: "invalid_grant" "Malformed auth code.""#
    #expect(AgyLoginOutput.failureReason(in: prompt + reason + "\n") == reason)
    #expect(AgyLoginOutput.failureReason(in: "\n\n") == nil)
}

// MARK: - 登录进程（用假的 agy 脚本）

/// 假的 agy：和真的一样先打印链接，再从标准输入读授权码。good-code 算对。
private func fakeAgy(_ body: String = """
    printf 'Open this link in a browser to log in with Google:\\n\\n  https://accounts.google.com/o/oauth2/auth?client_id=test\\n\\nThen paste the authorization code, or the full URL of the page you land on, and press Enter:\\n\\n'
    if ! read -r code; then echo "login cancelled: no authorization code was entered"; exit 1; fi
    if [ "$code" = "good-code" ]; then echo "Logged in as bob@example.com."; exit 0; fi
    echo "couldn't log in: token exchange failed: invalid_grant" >&2
    exit 1
    """) throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("AgySwitchTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let script = directory.appendingPathComponent("agy")
    let check = #"[ "$1 $2" = "acp --login" ] || { echo "unexpected arguments: $*"; exit 2; }"#
    try "#!/bin/sh\n\(check)\n\(body)\n".write(to: script, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    return script
}

@Test(.timeLimit(.minutes(1)))
func loginSucceedsWithGoodCode() async throws {
    let agy = try fakeAgy()
    defer { try? FileManager.default.removeItem(at: agy.deletingLastPathComponent()) }

    let session = try await AgyLogin(executable: agy.path).start()

    #expect(session.url.host == "accounts.google.com")
    #expect(try await session.submit(code: "  good-code\n") == "bob@example.com")   // 首尾空白去掉再交给 agy
}

/// 授权码不对：报告 agy 的原话（不包含授权码本身）。
@Test(.timeLimit(.minutes(1)))
func badCodeReportsAgysReason() async throws {
    let agy = try fakeAgy()
    defer { try? FileManager.default.removeItem(at: agy.deletingLastPathComponent()) }
    let session = try await AgyLogin(executable: agy.path).start()

    await #expect(throws: LoginError.failed("couldn't log in: token exchange failed: invalid_grant")) {
        try await session.submit(code: "bad-code")
    }
}

/// 取消：关掉 agy 的标准输入，agy 输出 login cancelled 后退出。cancel 要等它真的退出才返回。
@Test(.timeLimit(.minutes(1)))
func cancelEndsTheProcess() async throws {
    let agy = try fakeAgy()
    defer { try? FileManager.default.removeItem(at: agy.deletingLastPathComponent()) }
    let session = try await AgyLogin(executable: agy.path).start()

    await session.cancel()

    await #expect(throws: LoginError.cancelled) {
        try await session.submit(code: "good-code")
    }
}

@Test func missingAgyIsReported() async {
    await #expect(throws: LoginError.agyNotFound) {
        try await AgyLogin(executable: "/nonexistent/agy").start()
    }
}

/// 没打印链接就退出了：报告它最后说的话。
@Test(.timeLimit(.minutes(1)))
func exitWithoutURLIsReported() async throws {
    let agy = try fakeAgy(#"echo "error: something went wrong"; exit 1"#)
    defer { try? FileManager.default.removeItem(at: agy.deletingLastPathComponent()) }

    await #expect(throws: LoginError.failed("error: something went wrong")) {
        try await AgyLogin(executable: agy.path).start()
    }
}

/// 一直不打印链接：到时间就结束它。
@Test(.timeLimit(.minutes(1)))
func silentAgyTimesOut() async throws {
    let agy = try fakeAgy("sleep 30")
    defer { try? FileManager.default.removeItem(at: agy.deletingLastPathComponent()) }

    await #expect(throws: LoginError.noLoginURL) {
        try await AgyLogin(executable: agy.path, urlTimeout: .milliseconds(500)).start()
    }
}
