import Foundation
import Testing
@testable import AgyCore

// 登录进程的测试（DESIGN §8.1）。不运行真的 agy：用一个打印同样内容的小脚本代替。

/// agy login --no-browser 等待授权码时的输出（2026-12-14 实测 agy 1.5.30；链接参数换成了假的）。
private let prompt = """
    Open this URL in a browser to sign in with Google:

      https://accounts.google.com/o/oauth2/auth?client_id=test&state=abc

    Paste the authorization code (or full callback URL) and press Enter:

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

@Test func findsSignedInEmail() {
    #expect(AgyLoginOutput.signedInEmail(in: prompt + "Signed in as bob@example.com.\n") == "bob@example.com")
    // agy login --status 的写法
    #expect(AgyLoginOutput.signedInEmail(in: "Signed in as bob@example.com (Google OAuth).\n") == "bob@example.com")
    #expect(AgyLoginOutput.signedInEmail(in: prompt + "Error: login cancelled: no authorization code was entered\n") == nil)
    #expect(AgyLoginOutput.signedInEmail(in: "Signed in.\n") == nil)
}

/// 失败原因是 agy 最后说的一句话，去掉开头的 "Error: "。
@Test func failureReasonIsLastLine() {
    let reason = #"couldn't log in: token exchange failed: oauth2: "invalid_grant" "Malformed auth code.""#
    #expect(AgyLoginOutput.failureReason(in: prompt + reason + "\n") == reason)
    #expect(AgyLoginOutput.failureReason(in: prompt + "Error: " + reason + "\n") == reason)
    #expect(AgyLoginOutput.failureReason(in: "\n\n") == nil)
}

// MARK: - 登录进程（用假的 agy 脚本）

/// 假的 agy：和真的一样先打印链接，再从标准输入读授权码。good-code 算对。
private func fakeAgy(signedIn: String = "Signed in as bob@example.com.", _ body: String? = nil) throws -> URL {
    let body = body ?? """
        printf 'Open this URL in a browser to sign in with Google:\\n\\n  https://accounts.google.com/o/oauth2/auth?client_id=test\\n\\nPaste the authorization code (or full callback URL) and press Enter:\\n'
        if ! read -r code; then echo "Error: login cancelled: no authorization code was entered" >&2; exit 1; fi
        if [ "$code" = "good-code" ]; then echo "\(signedIn)"; exit 0; fi
        echo "Error: couldn't log in: token exchange failed: invalid_grant" >&2
        exit 1
        """
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("AgySwitchTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let script = directory.appendingPathComponent("agy")
    // agy login --status：和真的一样，报告现在登录的号
    let status = #"[ "$1 $2" = "login --status" ] && { echo "Signed in as bob@example.com (Google OAuth)."; exit 0; }"#
    let check = #"[ "$1 $2" = "login --no-browser" ] || { echo "unexpected arguments: $*"; exit 2; }"#
    try "#!/bin/sh\n\(status)\n\(check)\n\(body)\n".write(to: script, atomically: true, encoding: .utf8)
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

/// 登录成功了，但 agy 那句话里认不出邮箱（改了措辞）：用 agy login --status 问现在登录的是谁。
@Test(.timeLimit(.minutes(1)))
func loginAsksStatusWhenSuccessLineHasNoEmail() async throws {
    let agy = try fakeAgy(signedIn: "Signed in.")
    defer { try? FileManager.default.removeItem(at: agy.deletingLastPathComponent()) }
    let session = try await AgyLogin(executable: agy.path).start()

    #expect(try await session.submit(code: "good-code") == "bob@example.com")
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
    let agy = try fakeAgy(#"echo "Error: something went wrong" >&2; exit 1"#)
    defer { try? FileManager.default.removeItem(at: agy.deletingLastPathComponent()) }

    await #expect(throws: LoginError.failed("something went wrong")) {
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

// MARK: - 退出登录与状态检查（agy logout / agy login --status）

private func fakeCLI(_ scriptBody: String) throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("AgySwitchTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let script = directory.appendingPathComponent("agy")
    try "#!/bin/sh\n\(scriptBody)\n".write(to: script, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    return script
}

@Test(.timeLimit(.minutes(1)))
func logoutRunsOfficialSubcommand() async throws {
    let agy = try fakeCLI(#"[ "$1" = "logout" ] && [ "$#" -eq 1 ] && exit 0; echo "unexpected: $*" >&2; exit 2"#)
    defer { try? FileManager.default.removeItem(at: agy.deletingLastPathComponent()) }

    try await AgyLogin(executable: agy.path).logout()
}

@Test(.timeLimit(.minutes(1)))
func logoutReportsFailureReason() async throws {
    let agy = try fakeCLI(#"echo "Error: keyring locked" >&2; exit 1"#)
    defer { try? FileManager.default.removeItem(at: agy.deletingLastPathComponent()) }

    await #expect(throws: LoginError.logoutFailed("keyring locked")) {
        try await AgyLogin(executable: agy.path).logout()
    }
    #expect(QuotaDisplay.message(for: LoginError.logoutFailed("keyring locked")) == "退出登录失败：keyring locked")
}

@Test func logoutMissingAgyIsReported() async {
    await #expect(throws: LoginError.agyNotFound) {
        try await AgyLogin(executable: "/nonexistent/agy").logout()
    }
}

@Test(.timeLimit(.minutes(1)))
func checkStatusReadsSignedInNotLoggedInAndUnsupported() async throws {
    let signedIn = try fakeCLI(#"[ "$1 $2" = "login --status" ] && { echo "Signed in as Bob@Example.com (Google OAuth)."; exit 0; }; exit 2"#)
    defer { try? FileManager.default.removeItem(at: signedIn.deletingLastPathComponent()) }
    #expect(try await AgyLogin(executable: signedIn.path).checkStatus() == .signedIn("bob@example.com"))

    let loggedOut = try fakeCLI(#"echo "Not signed in." >&2; exit 1"#)
    defer { try? FileManager.default.removeItem(at: loggedOut.deletingLastPathComponent()) }
    #expect(try await AgyLogin(executable: loggedOut.path).checkStatus() == .notLoggedIn)

    let unsupported = try fakeCLI(#"echo "flag provided but not defined: -status" >&2; exit 2"#)
    defer { try? FileManager.default.removeItem(at: unsupported.deletingLastPathComponent()) }
    #expect(try await AgyLogin(executable: unsupported.path).checkStatus() == .unsupported)
}
