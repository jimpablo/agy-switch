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

/// 失败原因是 agy 最后说的一句话，去掉开头的 "Error: "；后面跟了 Usage 帮助时仍取 Error: 行。
@Test func failureReasonIsLastLine() {
    let reason = #"couldn't log in: token exchange failed: oauth2: "invalid_grant" "Malformed auth code.""#
    #expect(AgyLoginOutput.failureReason(in: prompt + reason + "\n") == reason)
    #expect(AgyLoginOutput.failureReason(in: prompt + "Error: " + reason + "\n") == reason)
    #expect(AgyLoginOutput.failureReason(in: "Error: \(reason)\nUsage:\n  agy login [flags]\n") == reason)
    #expect(AgyLoginOutput.failureReason(in: "Usage:\n  agy login [flags]\nError: \(reason)\n") == reason)
    #expect(AgyLoginOutput.failureReason(in: "error:14094410:SSL routines:ssl3_read_bytes:tlsv1 alert\n")
        == "error:14094410:SSL routines:ssl3_read_bytes:tlsv1 alert")
    #expect(AgyLoginOutput.failureReason(in: "Error:   \n") == nil)
    #expect(AgyLoginOutput.failureReason(in: "\n\n") == nil)
}

@Test func statusClassificationSeparatesNotLoggedInFromErrors() throws {
    // 成功
    #expect(try AgyLoginOutput.status(
        exitCode: 0, stdout: "Signed in as Bob@Example.com (Google OAuth).\n", stderr: "") == .signedIn("bob@example.com"))
    #expect(try AgyLoginOutput.status(
        exitCode: 0, stdout: "", stderr: "Signed in as bob@example.com.\n") == .signedIn("bob@example.com"))
    #expect(try AgyLoginOutput.status(exitCode: 0, stdout: "Signed in.\n", stderr: "") == .unsupported)
    #expect(try AgyLoginOutput.status(exitCode: 0, stdout: "", stderr: "") == .unsupported)

    // 旧版 agy 不支持 --status（含 agy 1.6.1 实测的复数 flags 与 unexpected argument 写法）
    #expect(try AgyLoginOutput.status(exitCode: 1, stdout: "", stderr: "Error: unknown flag: --status\n") == .unsupported)
    #expect(try AgyLoginOutput.status(exitCode: 2, stdout: "", stderr: "flag provided but not defined: -status\n") == .unsupported)
    #expect(try AgyLoginOutput.status(
        exitCode: 2,
        stdout: "",
        stderr: "Usage: agy login [flags]\n\nError: flags provided but not defined: -status\n") == .unsupported)
    #expect(try AgyLoginOutput.status(exitCode: 1, stdout: "", stderr: "Error: unknown command \"login\" for \"agy\"\n") == .unsupported)
    #expect(try AgyLoginOutput.status(
        exitCode: 2,
        stdout: "",
        stderr: "Error: unexpected argument \"login\".\nPrompts are read only from -p/--print, -i/--prompt-interactive, or stdin, so this argument would have been ignored.\n") == .unsupported)

    // 明确未登录（退出码 1，含 agy 1.6.1 真实文案模板）
    let notLoggedInOutputs = [
        ("Not signed in.\n", ""),
        ("", "Not signed in.\n"),
        ("Not signed in. Run 'agy login' to sign in.\n", ""),
        ("Not signed in; run 'agy login' to sign in.\n", ""),
        ("not signed in; run 'agy login' to sign in\n", ""),
        ("", "Error: not signed in; run 'agy login' to sign in\n"),
        ("not signed in (Google OAuth); run 'agy login' to sign in\n", ""),
        ("", "Error: not signed in (Google OAuth); run 'agy login' to sign in\n"),
        ("not signed in (token expired); run 'agy login' to sign in\n", ""),
        ("", "Error: not signed in (token expired); run 'agy login' to sign in\n"),
        ("not signed in (session expired); run 'agy login' to sign in\n", ""),
        ("not signed in (authentication expired); run 'agy login' to sign in\n", ""),
        ("not signed in; run `agy login` to sign in first\n", ""),
        ("", "Error: not signed in; run `agy login` to sign in first\n"),
        ("not signed in (Google OAuth); run '/Users/alice/.local/bin/agy login' to sign in\n", ""),
        ("not signed in (Google OAuth); run '/Users/Alice Smith/.local/bin/agy login' to sign in\n", ""),
        ("not signed in; run `/Users/Alice Smith/.local/bin/agy login` to sign in first\n", ""),
        ("not signed in (Google OAuth); run '/Users/测试用户/.local/bin/agy login' to sign in\n", ""),
        ("not signed in; run './agy login' to sign in\n", ""),
        ("not signed in; run '../bin/agy login' to sign in\n", ""),
        ("not signed in; run '~/bin/agy login' to sign in\n", ""),
        ("Not signed in (OAuth 2.0). Run 'agy login' to sign in.\n", ""),
        ("Not signed in (OAuth/OIDC); run 'agy login' to sign in\n", ""),
        ("Not signed in (cached credentials expired) - run 'agy login' to sign in\n", ""),
        ("Not signed in (Google OAuth).\nRun 'agy login' to sign in.\n", ""),
        ("", "Error: not signed in (token expired)\nRun 'agy login' to sign in.\n"),
        ("Not signed in, run 'agy login' to sign in.\n", ""),
        ("Not signed in (run 'agy login' to sign in).\n", ""),
        ("Not signed in (no saved credentials).\n", ""),
        ("Not signed in.\nRun 'agy login' to sign in.\n", ""),
        ("Not signed in.\nTo sign in, run `agy login`.\n", ""),
        ("", "Not logged in.\n"),
        ("You are not signed in.\n", ""),
        ("Not signed in to any account.\n", ""),
        ("Not authenticated.\n", ""),
        ("No saved credentials.\n", ""),
        ("No saved credentials found.\n", ""),
        ("No saved credentials. Run 'agy login' to sign in.\n", ""),
        ("", "Error: not signed in\n"),
        ("", "Error: not signed in. Run 'agy login' to sign in.\n"),
    ]
    for (stdout, stderr) in notLoggedInOutputs {
        #expect(try AgyLoginOutput.status(exitCode: 1, stdout: stdout, stderr: stderr) == .notLoggedIn)
    }

    // 退出码 1 的校验/存储/网络/代理/钥匙串错误：绝不能误判为未登录
    let verificationError = #"could not verify saved credentials: Post "https://oauth2.googleapis.com/token": dial tcp: lookup oauth2.googleapis.com: no such host"#
    #expect(throws: AgyStatusError.failed(verificationError)) {
        try AgyLoginOutput.status(exitCode: 1, stdout: "", stderr: "Error: \(verificationError)\n")
    }
    let storageError = "failed to initialize token storage: failed to open keyring"
    #expect(throws: AgyStatusError.failed(storageError)) {
        try AgyLoginOutput.status(exitCode: 1, stdout: "", stderr: "Error: \(storageError)\n")
    }
    let proxyError = #"could not verify saved credentials: Post "https://oauth2.googleapis.com/token": proxyconnect tcp: dial tcp 127.0.0.1:7897: connect: connection refused"#
    #expect(throws: AgyStatusError.failed(proxyError)) {
        try AgyLoginOutput.status(exitCode: 1, stdout: "", stderr: "Error: \(proxyError)\nUsage:\n  agy login [flags]\n")
    }
    let revokedError = #"could not verify saved credentials: oauth2: "invalid_grant" "Token has been expired or revoked.""#
    #expect(throws: AgyStatusError.failed(revokedError)) {
        try AgyLoginOutput.status(exitCode: 1, stdout: "", stderr: "Error: \(revokedError)\n")
    }
    #expect(throws: AgyStatusError.failed("not signed in: failed to open keyring")) {
        try AgyLoginOutput.status(exitCode: 1, stdout: "", stderr: "Error: not signed in: failed to open keyring\n")
    }
    #expect(throws: AgyStatusError.failed("not signed in (failed to read keychain)")) {
        try AgyLoginOutput.status(exitCode: 1, stdout: "", stderr: "Error: not signed in (failed to read keychain)\n")
    }
    // 括号里带网络/钥匙串/I/O 报错信号时，即使后面跟了 `; run 'agy login' to sign in` 也必须报错
    let parenthesizedErrorCases = [
        "not signed in (failed to read keychain); run 'agy login' to sign in",
        "not signed in (keychain locked); run 'agy login' to sign in",
        "not signed in (failed to initialize token storage); run 'agy login' to sign in",
        "not signed in (proxy failure); run 'agy login' to sign in",
        #"not signed in (proxyconnect tcp: dial tcp 127.0.0.1:7897: connect: connection refused); run 'agy login' to sign in"#,
        "not signed in (http://127.0.0.1:7897); run 'agy login' to sign in",
        "not signed in (https://oauth2.googleapis.com/token); run 'agy login' to sign in",
        "not signed in (EOF); run 'agy login' to sign in",
        "not signed in (unexpected EOF); run 'agy login' to sign in",
        "not signed in (io.EOF); run 'agy login' to sign in",
        "not signed in (net.err); run 'agy login' to sign in",
        "not signed in (ssl3_read_bytes); run 'agy login' to sign in",
        "not signed in (timeout); run 'agy login' to sign in",
        "not signed in (i/o timeout); run 'agy login' to sign in",
        "not signed in (permission denied); run 'agy login' to sign in",
        "not signed in (TLS handshake); run 'agy login' to sign in",
        "not signed in (ETIMEDOUT); run 'agy login' to sign in",
        "not signed in (ECONNREFUSED); run 'agy login' to sign in",
        "not signed in (syscall.ECONNREFUSED); run 'agy login' to sign in",
        "not signed in (os.ErrNotExist); run 'agy login' to sign in",
        "not signed in (net.ErrClosed); run 'agy login' to sign in",
        "not signed in (errSecInteractionNotAllowed); run 'agy login' to sign in",
        "not signed in (user interaction is not allowed); run 'agy login' to sign in",
        "not signed in (OSStatus -25308); run 'agy login' to sign in",
        "not signed in (502 Bad Gateway); run 'agy login' to sign in",
        "not signed in (429 Too Many Requests); run 'agy login' to sign in",
        "not signed in (403 Forbidden); run 'agy login' to sign in",
        "not signed in (context canceled); run 'agy login' to sign in",
        "not signed in (127.0.0.1); run 'agy login' to sign in",
        "not signed in (~/.gemini/creds.json); run 'agy login' to sign in",
        "not signed in (invalid character 'x' looking for beginning of value); run 'agy login' to sign in",
        "not signed in (无法读取钥匙串); run 'agy login' to sign in",
        "not signed in (); run 'agy login' to sign in",
        "not signed in (Google (OAuth)); run 'agy login' to sign in",
        "not signed in (Google OAuth) (extra); run 'agy login' to sign in",
        "not signed in (Google OAuth): failed to refresh",
        "not signed in (Google OAuth); failed to refresh token",
        "not signed in (Google OAuth); run 'agy login' to sign in (unexpected state)",
        "not signed in (Google OAuth)",
        "not signed in (corrupted store)",
    ]
    for message in parenthesizedErrorCases {
        #expect(throws: AgyStatusError.failed(message), "with Error: prefix: \(message)") {
            try AgyLoginOutput.status(exitCode: 1, stdout: "", stderr: "Error: \(message)\n")
        }
        #expect(throws: AgyStatusError.failed(message), "without Error: prefix: \(message)") {
            try AgyLoginOutput.status(exitCode: 1, stdout: "\(message)\n", stderr: "")
        }
    }
    #expect(throws: AgyStatusError.failed("not signed in (failed to read keychain)")) {
        try AgyLoginOutput.status(
            exitCode: 1, stdout: "", stderr: "Error: not signed in (failed to read keychain)\nRun 'agy login' to sign in.\n")
    }
    #expect(throws: AgyStatusError.failed("Run 'agy login' to sign in.")) {
        try AgyLoginOutput.status(
            exitCode: 1, stdout: "Not signed in (Google OAuth).\n", stderr: "Error: Run 'agy login' to sign in.\n")
    }
    #expect(throws: AgyStatusError.failed("Not signed in. Run 'agy login' to sign in, 502 bad gateway")) {
        try AgyLoginOutput.status(
            exitCode: 1, stdout: "", stderr: "Not signed in. Run 'agy login' to sign in, 502 bad gateway\n")
    }
    #expect(throws: AgyStatusError.failed("Not signed in. Run 'agy login' to sign in, context canceled")) {
        try AgyLoginOutput.status(
            exitCode: 1, stdout: "", stderr: "Not signed in. Run 'agy login' to sign in, context canceled\n")
    }
    #expect(throws: AgyStatusError.failed("Not signed in. Run 'agy login' to sign in, ETIMEDOUT")) {
        try AgyLoginOutput.status(
            exitCode: 1, stdout: "", stderr: "Not signed in. Run 'agy login' to sign in, ETIMEDOUT\n")
    }
    #expect(throws: AgyStatusError.failed("Not signed in. Run 'agy login' to sign in，但读取钥匙串失败")) {
        try AgyLoginOutput.status(
            exitCode: 1, stdout: "", stderr: "Not signed in. Run 'agy login' to sign in，但读取钥匙串失败\n")
    }
    #expect(throws: AgyStatusError.failed("not signed in due to proxy failure")) {
        try AgyLoginOutput.status(exitCode: 1, stdout: "", stderr: "Error: not signed in due to proxy failure\n")
    }
    #expect(throws: AgyStatusError.failed("not signed in - token refresh failed")) {
        try AgyLoginOutput.status(exitCode: 1, stdout: "", stderr: "Error: not signed in - token refresh failed\n")
    }
    #expect(throws: AgyStatusError.failed(#"Not signed in. Could not verify saved credentials: Post "https://oauth2.googleapis.com/token": EOF"#)) {
        try AgyLoginOutput.status(
            exitCode: 1,
            stdout: "",
            stderr: #"Not signed in. Could not verify saved credentials: Post "https://oauth2.googleapis.com/token": EOF"# + "\n")
    }
    #expect(throws: AgyStatusError.failed("Not signed in; failed to refresh token: dial tcp timeout")) {
        try AgyLoginOutput.status(
            exitCode: 1, stdout: "", stderr: "Not signed in; failed to refresh token: dial tcp timeout\n")
    }
    #expect(throws: AgyStatusError.failed(#"Post "https://oauth2.googleapis.com/token": EOF"#)) {
        try AgyLoginOutput.status(
            exitCode: 1, stdout: "Not signed in.\n", stderr: #"Post "https://oauth2.googleapis.com/token": EOF"# + "\n")
    }
    #expect(throws: AgyStatusError.failed("Not signed in (run 'agy login') (unexpected state)")) {
        try AgyLoginOutput.status(
            exitCode: 1, stdout: "", stderr: "Not signed in (run 'agy login') (unexpected state)\n")
    }
    #expect(throws: AgyStatusError.failed("Not signed in. Run 'agy login' to sign in. proxy failed")) {
        try AgyLoginOutput.status(
            exitCode: 1, stdout: "", stderr: "Not signed in. Run 'agy login' to sign in. proxy failed\n")
    }
    #expect(throws: AgyStatusError.failed("Run 'agy login' to sign in.")) {
        try AgyLoginOutput.status(exitCode: 1, stdout: "Run 'agy login' to sign in.\n", stderr: "")
    }
    #expect(throws: AgyStatusError.failed("unified Google session is active; run 'agy login' to sign in again")) {
        try AgyLoginOutput.status(
            exitCode: 1, stdout: "", stderr: "Error: unified Google session is active; run 'agy login' to sign in again\n")
    }
    #expect(throws: AgyStatusError.failed("could not verify saved credentials: EOF")) {
        try AgyLoginOutput.status(
            exitCode: 1, stdout: "Not signed in.\n", stderr: "Error: could not verify saved credentials: EOF\n")
    }
    #expect(throws: AgyStatusError.failed("no saved credentials could be verified")) {
        try AgyLoginOutput.status(exitCode: 1, stdout: "", stderr: "Error: no saved credentials could be verified\n")
    }
    #expect(throws: AgyStatusError.failed(#"Post "https://oauth2.googleapis.com/token": EOF"#)) {
        try AgyLoginOutput.status(exitCode: 1, stdout: "", stderr: #"Post "https://oauth2.googleapis.com/token": EOF"# + "\n")
    }
    #expect(throws: AgyStatusError.failed("error:14094410:SSL routines:ssl3_read_bytes:tlsv1 alert")) {
        try AgyLoginOutput.status(
            exitCode: 1, stdout: "", stderr: "error:14094410:SSL routines:ssl3_read_bytes:tlsv1 alert\n")
    }

    // 退出码非 0 但无有效输出、或退出码非 1、或认不出的非零输出：不猜未登录
    #expect(throws: AgyStatusError.exited) {
        try AgyLoginOutput.status(exitCode: 1, stdout: "", stderr: "")
    }
    #expect(throws: AgyStatusError.exited) {
        try AgyLoginOutput.status(exitCode: 1, stdout: "  \n\t\n", stderr: "Error:   \n")
    }
    #expect(throws: AgyStatusError.exited) {
        try AgyLoginOutput.status(exitCode: 2, stdout: "", stderr: "")
    }
    #expect(throws: AgyStatusError.failed("Not signed in.")) {
        try AgyLoginOutput.status(exitCode: 2, stdout: "", stderr: "Not signed in.\n")
    }
    #expect(throws: AgyStatusError.failed("Signed in as bob@example.com (Google OAuth).")) {
        try AgyLoginOutput.status(exitCode: 1, stdout: "Signed in as bob@example.com (Google OAuth).\n", stderr: "")
    }
}

/// `CLICOLOR_FORCE=1` 等强制着色场景下，先剥离 CSI / OSC 终端控制序列再提取链接、邮箱、错误原因或分类状态。
@Test func stripsANSISequencesBeforeParsing() throws {
    let esc = "\u{1B}"

    // 纯剥离：7/8 位 CSI（SGR、256 色、真彩色、冒号 SGR、私有模式/清行）、OSC 8 超链接、macOS `tput sgr0` 的 nF 序列
    #expect(AgyLoginOutput.strippingANSI("plain text") == "plain text")
    #expect(AgyLoginOutput.strippingANSI("\(esc)[1;38;5;196mError:\(esc)[0m \(esc)[38;2;255;100;0mboom\(esc)[m")
        == "Error: boom")
    #expect(AgyLoginOutput.strippingANSI("\(esc)[38:2::255:0:0mRed\(esc)[0m \(esc)[?25l\(esc)[2K\(esc)[2 qOK\(esc)[?25h")
        == "Red OK")
    #expect(AgyLoginOutput.strippingANSI("\u{9B}31mC1 CSI\u{9B}0m \u{9D}8;;https://example.com\u{9C}C1 OSC\u{9D}8;;\u{9C}")
        == "C1 CSI C1 OSC")
    #expect(AgyLoginOutput.strippingANSI("\(esc)(B\(esc)[mSigned in as bob@example.com.\(esc)(B\(esc)[m")
        == "Signed in as bob@example.com.")
    #expect(AgyLoginOutput.strippingANSI("\(esc)]8;;https://example.com\(esc)\\link\(esc)]8;;\(esc)\\") == "link")
    #expect(AgyLoginOutput.strippingANSI("\(esc)]8;;https://example.com\u{07}link\(esc)]8;;\u{07}") == "link")
    // 未闭合的 OSC 不应跨 CRLF 吞掉下一行
    #expect(AgyLoginOutput.strippingANSI("\(esc)]8;;https://example.com\r\nSigned in as bob@example.com.\r\n\u{07}")
        .contains("Signed in as bob@example.com."))

    // 登录链接（带颜色、OSC 8 超链接或 tput sgr0；半截转义序列不返回带 `%1B` 的坏链接）
    let coloredURL = "Open this URL:\n\n  \(esc)[4;36mhttps://accounts.google.com/o/oauth2/auth?client_id=test&state=abc\(esc)(B\(esc)[0m\n"
    #expect(AgyLoginOutput.loginURL(in: coloredURL)?.absoluteString
        == "https://accounts.google.com/o/oauth2/auth?client_id=test&state=abc")
    let oscURL = "Open:\n  \(esc)]8;;https://accounts.google.com/o/oauth2/auth?client_id=test\(esc)\\https://accounts.google.com/o/oauth2/auth?client_id=test\(esc)]8;;\(esc)\\\n"
    #expect(AgyLoginOutput.loginURL(in: oscURL)?.absoluteString
        == "https://accounts.google.com/o/oauth2/auth?client_id=test")
    #expect(AgyLoginOutput.loginURL(in: "Open:\n  \(esc)[36mhttps://accounts.google.com/o/oauth2/auth?cli") == nil)
    #expect(AgyLoginOutput.loginURL(in: "Open:\n  https://accounts.google.com/o/oauth2/auth?client_id=test\(esc)[2 ") == nil)

    // 邮箱提取
    #expect(AgyLoginOutput.signedInEmail(in: "\(esc)[32mSigned in as \(esc)[1mBob@Example.com\(esc)[0m\(esc)[32m (Google OAuth).\(esc)[0m\n")
        == "Bob@Example.com")
    #expect(AgyLoginOutput.signedInEmail(in: "Signed in as \(esc)[1mbob@example.com\(esc)(B\(esc)[0m.\n")
        == "bob@example.com")
    #expect(AgyLoginOutput.signedInEmail(in: "Signed in as bob@example.com.\(esc)(B\(esc)[m\n")
        == "bob@example.com")

    // 错误原因提取（去掉 ANSI 后不再残留转义码）
    #expect(AgyLoginOutput.failureReason(in: "\(esc)[31mError:\(esc)[0m \(esc)[1mkeyring locked\(esc)[0m\n")
        == "keyring locked")
    #expect(AgyLoginOutput.failureReason(in: "\(esc)[31mError:\(esc)[0m   \n") == nil)

    // 状态分类：已登录 / 不支持 / 未登录 / 报错 / 空输出
    #expect(try AgyLoginOutput.status(
        exitCode: 0,
        stdout: "\(esc)[32mSigned in as \(esc)[1mBob@Example.com\(esc)[0m (Google OAuth).\(esc)[0m\n",
        stderr: "") == .signedIn("bob@example.com"))
    #expect(try AgyLoginOutput.status(
        exitCode: 2,
        stdout: "",
        stderr: "\(esc)[31mError:\(esc)[0m \(esc)[1mflags provided but not defined\(esc)[0m: -status\n") == .unsupported)
    #expect(try AgyLoginOutput.status(
        exitCode: 2,
        stdout: "",
        stderr: "\(esc)[31mError:\(esc)[0m unexpected argument \(esc)[1m\"login\"\(esc)[0m.\n") == .unsupported)
    #expect(try AgyLoginOutput.status(
        exitCode: 1,
        stdout: "",
        stderr: "\(esc)(B\(esc)[31mError:\(esc)[0m not signed in (\(esc)[36mGoogle OAuth\(esc)[0m); run '\(esc)[1magy login\(esc)[0m' to sign in\n")
        == .notLoggedIn)
    #expect(try AgyLoginOutput.status(
        exitCode: 1,
        stdout: "\(esc)[33mnot signed in (token expired); run 'agy login' to sign in\(esc)[0m\n",
        stderr: "") == .notLoggedIn)
    #expect(try AgyLoginOutput.status(
        exitCode: 1,
        stdout: "\(esc)[33mnot signed in; run `\(esc)[1magy login\(esc)[0m` to sign in first\(esc)[0m\n",
        stderr: "") == .notLoggedIn)

    #expect(throws: AgyStatusError.failed("could not verify saved credentials: EOF")) {
        try AgyLoginOutput.status(
            exitCode: 1,
            stdout: "",
            stderr: "\(esc)[31mError:\(esc)[0m could not verify saved credentials: \(esc)[33mEOF\(esc)[0m\n")
    }
    #expect(throws: AgyStatusError.failed("failed to initialize token storage: keychain locked")) {
        try AgyLoginOutput.status(
            exitCode: 1,
            stdout: "",
            stderr: "\(esc)[1;31mError:\(esc)[0m failed to initialize token storage: keychain locked\n")
    }
    #expect(throws: AgyStatusError.failed("not signed in (failed to read keychain); run 'agy login' to sign in")) {
        try AgyLoginOutput.status(
            exitCode: 1,
            stdout: "",
            stderr: "\(esc)[31mError:\(esc)[0m not signed in (\(esc)[31mfailed to read keychain\(esc)[0m); run 'agy login' to sign in\n")
    }
    #expect(throws: AgyStatusError.exited) {
        try AgyLoginOutput.status(exitCode: 1, stdout: "\(esc)[0m  \n", stderr: "\(esc)[31mError:\(esc)[0m   \n")
    }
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

/// 登录成功了，但 agy 那句话里认不出邮箱，再问 `--status` 又报错：把真实报错透传出来，不误报成 `LoginError.failed("Signed in.")`。
@Test(.timeLimit(.minutes(1)))
func loginPropagatesStatusErrorWhenSuccessLineHasNoEmail() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("AgySwitchTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let script = directory.appendingPathComponent("agy")
    let scriptBody = #"""
        #!/bin/sh
        if [ "$1 $2" = "login --status" ]; then
          echo 'Error: could not verify saved credentials: Post "https://oauth2.googleapis.com/token": EOF' >&2
          exit 1
        fi
        printf 'Open this URL in a browser to sign in with Google:\n\n  https://accounts.google.com/o/oauth2/auth?client_id=test\n\nPaste the authorization code (or full callback URL) and press Enter:\n'
        read -r code || exit 1
        echo "Signed in."
        exit 0
        """#
    try scriptBody.write(to: script, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

    let session = try await AgyLogin(executable: script.path).start()

    await #expect(throws: AgyStatusError.failed(#"could not verify saved credentials: Post "https://oauth2.googleapis.com/token": EOF"#)) {
        try await session.submit(code: "good-code")
    }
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

    let coloredLoggedOut = try fakeCLI(#"printf '\033[31mError:\033[0m not signed in (\033[36mGoogle OAuth\033[0m); run '\''agy login'\'' to sign in\n' >&2; exit 1"#)
    defer { try? FileManager.default.removeItem(at: coloredLoggedOut.deletingLastPathComponent()) }
    #expect(try await AgyLogin(executable: coloredLoggedOut.path).checkStatus() == .notLoggedIn)

    let unsupported = try fakeCLI(#"echo "flag provided but not defined: -status" >&2; exit 2"#)
    defer { try? FileManager.default.removeItem(at: unsupported.deletingLastPathComponent()) }
    #expect(try await AgyLogin(executable: unsupported.path).checkStatus() == .unsupported)

    let networkError = try fakeCLI(#"echo 'Error: could not verify saved credentials: Post "https://oauth2.googleapis.com/token": EOF' >&2; exit 1"#)
    defer { try? FileManager.default.removeItem(at: networkError.deletingLastPathComponent()) }
    await #expect(throws: AgyStatusError.failed(#"could not verify saved credentials: Post "https://oauth2.googleapis.com/token": EOF"#)) {
        try await AgyLogin(executable: networkError.path).checkStatus()
    }

    let coloredStorageError = try fakeCLI(#"printf '\033[31mError:\033[0m failed to initialize token storage: keychain locked\n' >&2; exit 1"#)
    defer { try? FileManager.default.removeItem(at: coloredStorageError.deletingLastPathComponent()) }
    await #expect(throws: AgyStatusError.failed("failed to initialize token storage: keychain locked")) {
        try await AgyLogin(executable: coloredStorageError.path).checkStatus()
    }

    let silentExit1 = try fakeCLI("exit 1")
    defer { try? FileManager.default.removeItem(at: silentExit1.deletingLastPathComponent()) }
    await #expect(throws: AgyStatusError.exited) {
        try await AgyLogin(executable: silentExit1.path).checkStatus()
    }
}

@Test(.timeLimit(.minutes(1)))
func checkStatusTimesOutAsAgyStatusError() async throws {
    let hanging = try fakeCLI("exec sleep 30")
    defer { try? FileManager.default.removeItem(at: hanging.deletingLastPathComponent()) }

    await #expect(throws: AgyStatusError.timedOut) {
        try await AgyLogin(executable: hanging.path, statusTimeout: .milliseconds(300)).checkStatus()
    }
}

@Test func checkStatusMissingAgyIsReported() async {
    await #expect(throws: LoginError.agyNotFound) {
        try await AgyLogin(executable: "/nonexistent/agy").checkStatus()
    }
}
