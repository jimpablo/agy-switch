import Darwin
import Foundation
import Testing
@testable import AgyCore

// agy statusLine：解析 JSON（纯函数），以及在虚拟终端里启动 agy 读取（用假的 agy 脚本）。

// MARK: - 解析

private func payload(_ json: String) throws -> AgyStatusLine.Payload {
    try #require(AgyStatusLine.decode(Data(json.utf8)))
}

@Test func parsesStatusLineFixture() throws {
    let payload = try #require(AgyStatusLine.decode(Data(contentsOf: fixtureURL("agy-statusline"))))
    #expect(payload.normalizedEmail == "alice@example.com")

    let groups = try AgyStatusLine.groups(from: try #require(payload.quota))

    #expect(groups.map(\.name) == ["Gemini Models", "Claude and GPT models"])
    let gemini = groups[0].windows
    #expect(gemini.map(\.kind) == [.weekly, .fiveHour])
    // 比例原样保存，恢复时间是精确的时间点
    #expect(gemini[0] == QuotaWindow(
        kind: .weekly, remainingFraction: 0.95525706, status: .available, detail: nil,
        reset: ResetTime(date: Date(timeIntervalSince1970: 1_796_712_526), precision: .exact)))
    // 1970 年 = 没有恢复时间（还没用过）
    #expect(groups[1].windows.map(\.reset) == [nil, nil])
    #expect(groups[1].windows.map(\.status) == [.available, .available])
}

/// 比例是精确值：0 就是用完了；disabled 是"暂不适用"。
@Test func judgesStatusByExactFraction() throws {
    let payload = try payload("""
        {"email": "a@example.com", "quota": {
          "gemini-weekly": {"remaining_fraction": 0, "reset_time": "2026-12-08T06:48:46Z"},
          "gemini-5h": {"remaining_fraction": 1, "reset_time": "1970-01-01T00:00:00Z", "disabled": true},
          "3p-weekly": {"remaining_fraction": 0.004, "reset_time": "2026-12-08T06:48:46Z"}
        }}
        """)

    let groups = try AgyStatusLine.groups(from: try #require(payload.quota))

    #expect(groups[0].windows.map(\.status) == [.exhausted, .notApplicable])
    // 只有一条的分组也保留；缺的那条不编造
    #expect(groups[1].windows.map(\.kind) == [.weekly])
    #expect(groups[1].windows[0].status == .available)
}

@Test func rejectsUnknownQuota() throws {
    let payload = try payload(#"{"email": "a@example.com", "quota": {"new-bucket": {"remaining_fraction": 1}}}"#)

    #expect(throws: AgyStatusError.unrecognized) {
        try AgyStatusLine.groups(from: try #require(payload.quota))
    }
}

/// 刚启动时只有邮箱，quota 是 null；空邮箱当作没有邮箱。
@Test func readsEarlyStatus() throws {
    #expect(try payload(#"{"email": "Bob@Example.com ", "quota": null}"#).normalizedEmail == "bob@example.com")
    #expect(try payload(#"{"email": "", "agent_state": "authenticating"}"#).normalizedEmail == nil)
}

/// statusLine 命令由 shell 执行：用环境变量里的路径写文件，先写 .part 再改名。
@Test func statusLineCommandWritesFile() async throws {
    struct Settings: Decodable {
        struct StatusLine: Decodable { let command: String }
        let statusLine: StatusLine
    }
    let command = try JSONDecoder().decode(Settings.self, from: Data(AgyStatusProbe.settings.utf8)).statusLine.command
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("status file.json")   // 路径里有空格也没问题

    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = ["-c", command]
    process.environment = [AgyStatusProbe.fileVariable: file.path, "PATH": "/usr/bin:/bin"]
    let input = Pipe()
    process.standardInput = input
    try process.run()
    try input.fileHandleForWriting.write(contentsOf: Data(#"{"email":"a@example.com"}"#.utf8))
    try input.fileHandleForWriting.close()
    process.waitUntilExit()

    #expect(process.terminationStatus == 0)
    #expect(try String(contentsOf: file, encoding: .utf8) == #"{"email":"a@example.com"}"#)
    #expect(!FileManager.default.fileExists(atPath: file.path + ".part"))
}

// MARK: - 在虚拟终端里读取（假的 agy）

private func temporaryFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("AgyStatusTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

/// 写一个假的 agy：检查参数、检查自己是在终端里运行，记下自己的 pid，然后执行 body。
/// loginStatus：`agy login --status` 时运行的命令。默认是真 agy 没登录时的样子（2026-12-14 实测）
private func fakeAgy(in folder: URL, _ body: String,
                     loginStatus: String = #"echo "Not signed in." >&2; exit 1"#) throws -> String {
    let script = folder.appendingPathComponent("agy")
    try """
        #!/bin/sh
        if [ "$1 $2" = "login --status" ]; then \(loginStatus); fi
        [ "$1" = "--settings" ] && [ "$3" = "--log-file" ] || exit 2
        [ -t 0 ] && [ -t 1 ] || exit 3
        echo $$ > '\(folder.path)/pid'
        \(body)
        """.write(to: script, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    return script.path
}

/// 假 agy 的 pid；读取结束后它应该已经被结束
private func fakePID(in folder: URL) throws -> pid_t {
    let text = try String(contentsOf: folder.appendingPathComponent("pid"), encoding: .utf8)
    return try #require(pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)))
}

private func isAlive(_ pid: pid_t) -> Bool {
    kill(pid, 0) == 0
}

/// 和真的 agy 一样（2026-11-30 实测）：先是 authenticating、没有邮箱，然后只给邮箱，
/// 最后给完整数据，之后一直开着。
private func statusScript() throws -> String {
    """
    printf '%s' '{"agent_state":"authenticating"}' > "$AGYSWITCH_STATUS_FILE"
    sleep 0.3
    printf '%s' '{"agent_state":"initializing","email":"Alice@Example.com","quota":null}' > "$AGYSWITCH_STATUS_FILE"
    sleep 0.3
    cat '\(try fixtureURL("agy-statusline").path)' > "$AGYSWITCH_STATUS_FILE"
    exec sleep 30
    """
}

@Test(.timeLimit(.minutes(1)))
func probeReadsEmailAndQuota() async throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixed = Date(timeIntervalSince1970: 1_796_000_000.6)
    let probe = AgyStatusProbe(executable: try fakeAgy(in: folder, try statusScript()), now: { fixed })

    let status = try await probe.read(includeQuota: true)

    #expect(status.email == "alice@example.com")
    let snapshot = try #require(status.snapshot)
    #expect(snapshot.email == "alice@example.com")
    #expect(snapshot.source == .agyCLI)
    #expect(snapshot.fetchedAt == Date(timeIntervalSince1970: 1_796_000_000))   // 取整到秒
    #expect(snapshot.groups.count == 2)
    await probe.waitUntilStopped()
    #expect(!isAlive(try fakePID(in: folder)))   // agy 已经被结束
}

/// 只确认账号：拿到邮箱就结束，不等额度。
@Test(.timeLimit(.minutes(1)))
func probeReadsEmailOnly() async throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let probe = AgyStatusProbe(executable: try fakeAgy(in: folder, try statusScript()))

    let status = try await probe.read(includeQuota: false)

    #expect(status == AgyStatus(email: "alice@example.com", snapshot: nil))
    await probe.waitUntilStopped()
    #expect(!isAlive(try fakePID(in: folder)))
}

/// 一直是 authenticating、没有邮箱，`agy login --status` 也说没登录：没登录。
@Test(.timeLimit(.minutes(1)))
func probeReportsNotLoggedIn() async throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    var probe = AgyStatusProbe(executable: try fakeAgy(in: folder, stuckAuthenticating))
    probe.loginGrace = .seconds(1)

    await #expect(throws: AgyStatusError.notLoggedIn) {
        try await probe.read(includeQuota: true)
    }
}

/// 一直停在 authenticating 的 statusLine（token 过期后联网刷新失败时就是这样）
private let stuckAuthenticating = """
    printf '%s' '{"agent_state":"authenticating"}' > "$AGYSWITCH_STATUS_FILE"
    exec sleep 30
    """

/// 卡在 authenticating，但 `agy login --status` 说登录着：不是没登录，是这次没验证完（2026-12-20 实测，网络不通）。
@Test(.timeLimit(.minutes(1)))
func probeReportsStalledAuthenticationWhenStillSignedIn() async throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    var probe = AgyStatusProbe(executable: try fakeAgy(
        in: folder, stuckAuthenticating,
        loginStatus: #"echo "Signed in as alice@example.com (Google OAuth)."; exit 0"#))
    probe.loginGrace = .seconds(1)

    await #expect(throws: AgyStatusError.authenticationStalled) {
        try await probe.read(includeQuota: true)
    }
}

/// 卡在 authenticating，`agy login --status` 校验凭据时报错：给出 agy 的原话，不说没登录。
@Test(.timeLimit(.minutes(1)))
func probeReportsLoginStatusErrorWhenAuthenticationStalls() async throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    var probe = AgyStatusProbe(executable: try fakeAgy(
        in: folder, stuckAuthenticating,
        loginStatus: #"echo 'Error: could not verify saved credentials: Post "https://oauth2.googleapis.com/token": EOF' >&2; exit 1"#))
    probe.loginGrace = .seconds(1)

    await #expect(throws: AgyStatusError.failed(
        #"could not verify saved credentials: Post "https://oauth2.googleapis.com/token": EOF"#)) {
        try await probe.read(includeQuota: true)
    }
}

@Test(.timeLimit(.minutes(1)))
func probeReportsEarlyExit() async throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let probe = AgyStatusProbe(executable: try fakeAgy(in: folder, "exit 1"))

    await #expect(throws: AgyStatusError.exited) {
        try await probe.read(includeQuota: true)
    }
}

/// 一直不给状态：到时间就放弃，并结束 agy。
@Test(.timeLimit(.minutes(1)))
func probeTimesOut() async throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    var probe = AgyStatusProbe(executable: try fakeAgy(in: folder, "exec sleep 30"))
    probe.timeout = .seconds(2)   // 留够时间让假 agy 先启动、记下 pid

    await #expect(throws: AgyStatusError.timedOut) {
        try await probe.read(includeQuota: true)
    }
    await probe.waitUntilStopped()
    // 没有 pid 文件 = 测试并行跑得慢，假 agy 还没来得及记下 pid 就被结束了，也算已经结束
    if let pid = try? fakePID(in: folder) {
        #expect(!isAlive(pid))
    }
}

/// 拿到数据就返回，不等 agy 退出；agy 在后台正常退出（SIGTERM），之后才删临时文件夹。
/// 下一次读取会先等上一个 agy 退完。
@Test(.timeLimit(.minutes(1)))
func probeReturnsBeforeAgyExits() async throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    // 和真的 agy 一样，收到 SIGTERM 后要过一会儿才退出（真的约 4 秒，这里 1 秒）。
    // sleep 放到后台再 wait：sh 只有在 wait 时才能马上处理信号
    let probe = AgyStatusProbe(executable: try fakeAgy(in: folder, """
        pwd > '\(folder.path)/cwd'
        trap 'kill $!; sleep 1; exit 0' TERM
        printf '%s' '{"agent_state":"idle","email":"alice@example.com"}' > "$AGYSWITCH_STATUS_FILE"
        sleep 30 &
        wait
        """))

    let status = try await probe.read(includeQuota: false)

    #expect(status.email == "alice@example.com")
    let pid = try fakePID(in: folder)
    let temporary = try String(contentsOf: folder.appendingPathComponent("cwd"), encoding: .utf8)
        .trimmingCharacters(in: .whitespacesAndNewlines)
    #expect(isAlive(pid))   // 还在退出
    #expect(FileManager.default.fileExists(atPath: temporary))   // agy 退出前还会写日志，先不删

    await probe.waitUntilStopped()
    #expect(!isAlive(pid))
    #expect(!FileManager.default.fileExists(atPath: temporary))
}

/// 调用方被取消（比如关掉了窗口）：agy 照样正常退出，不会因为等待被打断而直接 SIGKILL。
@Test(.timeLimit(.minutes(1)))
func cancelledReadStillStopsAgyGently() async throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    // 正常退出时记下 "term"；被 SIGKILL 就来不及记
    let probe = AgyStatusProbe(executable: try fakeAgy(in: folder, """
        trap 'kill $!; sleep 0.5; echo term > "\(folder.path)/exit"; exit 0' TERM
        sleep 30 &
        wait
        """))

    let reading = Task { try await probe.read(includeQuota: true) }
    // 等假 agy 启动、记下 pid，再取消
    while (try? fakePID(in: folder)) == nil {
        try await Task.sleep(for: .milliseconds(50))
    }
    reading.cancel()
    _ = await reading.result

    await probe.waitUntilStopped()
    #expect(!isAlive(try fakePID(in: folder)))
    #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("exit").path))
}

@Test func probeReportsMissingAgy() async throws {
    let probe = AgyStatusProbe(executable: "/no/such/agy")

    await #expect(throws: LoginError.agyNotFound) {
        try await probe.read(includeQuota: true)
    }
}

/// App 退出前（stopAll）：还在读数据的 agy 也要正常结束（SIGTERM，不是 SIGKILL），临时文件夹删掉；
/// 之后不再启动新的 agy。不这样做，App 一退出 agy 就没人管了（DESIGN §4.3）。
@Test(.timeLimit(.minutes(1)))
func stopAllStopsAgyThatIsStillReading() async throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    // 一直不给状态，模拟还在读；正常退出时记下 "term"
    let probe = AgyStatusProbe(executable: try fakeAgy(in: folder, """
        trap 'kill $!; sleep 0.5; echo term > "\(folder.path)/exit"; exit 0' TERM
        pwd > '\(folder.path)/cwd'
        sleep 30 &
        wait
        """))

    let reading = Task { try await probe.read(includeQuota: true) }
    // 等假 agy 设好 trap、记下临时文件夹
    let cwdFile = folder.appendingPathComponent("cwd")
    while (try? String(contentsOf: cwdFile, encoding: .utf8))?.isEmpty ?? true {
        try await Task.sleep(for: .milliseconds(50))
    }
    let pid = try fakePID(in: folder)
    let temporary = try String(contentsOf: cwdFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)

    await probe.stopAll()

    #expect(!isAlive(pid))
    #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("exit").path))
    #expect(!FileManager.default.fileExists(atPath: temporary))
    await #expect(throws: AgyStatusError.exited) {
        try await reading.value
    }
    // App 正在退出：不再启动 agy
    try FileManager.default.removeItem(at: folder.appendingPathComponent("pid"))
    await #expect(throws: CancellationError.self) {
        try await probe.read(includeQuota: false)
    }
    #expect((try? fakePID(in: folder)) == nil)
}

/// 启动 agy 之前、等 agy 退出时（切换账号检查冲突之前），都先收拾以前的 AgySwitch 留下的 agy。
@Test(.timeLimit(.minutes(1)))
func probeCleansUpLeftoversFirst() async throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let calls = CallCounter()
    var probe = AgyStatusProbe(executable: try fakeAgy(in: folder, try statusScript()))
    probe.cleanUpLeftovers = { await calls.increment() }

    await probe.waitUntilStopped()
    #expect(await calls.count == 1)
    _ = try await probe.read(includeQuota: false)
    #expect(await calls.count == 2)
    await probe.waitUntilStopped()
}

private actor CallCounter {
    private(set) var count = 0
    func increment() { count += 1 }
}

/// 只确认当前账号：优先走 `agy login --status`，不启动交互式 PTY。
@Test(.timeLimit(.minutes(1)))
func readCurrentEmailUsesLoginStatusWithoutPTY() async throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let script = folder.appendingPathComponent("agy")
    try """
        #!/bin/sh
        if [ "$1 $2" = "login --status" ]; then
          echo "Signed in as Alice@Example.com (Google OAuth)."
          exit 0
        fi
        exit 9
        """.write(to: script, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

    let email = try await AgyStatusProbe(executable: script.path).readCurrentEmail()

    #expect(email == "alice@example.com")
}

/// `agy login --status` 明确报告未登录（退出码 1）时立即报未登录，不用等 15 秒。
@Test(.timeLimit(.minutes(1)))
func readCurrentEmailReportsNotLoggedInImmediately() async throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let script = folder.appendingPathComponent("agy")
    try """
        #!/bin/sh
        [ "$1 $2" = "login --status" ] && { echo "Not signed in." >&2; exit 1; }
        exit 9
        """.write(to: script, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

    await #expect(throws: AgyStatusError.notLoggedIn) {
        try await AgyStatusProbe(executable: script.path).readCurrentEmail()
    }
}

/// 旧版 agy 不支持 `login --status` 时，退回到交互式 statusLine。
@Test(.timeLimit(.minutes(1)))
func readCurrentEmailFallsBackToStatusLineWhenUnsupported() async throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let script = folder.appendingPathComponent("agy")
    try """
        #!/bin/sh
        if [ "$1 $2" = "login --status" ]; then
          echo "unknown flag: --status" >&2
          exit 1
        fi
        [ "$1" = "--settings" ] && [ "$3" = "--log-file" ] || exit 2
        [ -t 0 ] && [ -t 1 ] || exit 3
        \(try statusScript())
        """.write(to: script, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    let probe = AgyStatusProbe(executable: script.path)

    let email = try await probe.readCurrentEmail()

    #expect(email == "alice@example.com")
    await probe.waitUntilStopped()
}

/// `agy login --status` 因代理/网络异常以退出码 1 报错时，直接抛出错误：
/// 既不误判为未登录，也不退回启动交互式 PTY。
@Test(.timeLimit(.minutes(1)))
func readCurrentEmailPropagatesVerificationErrorWithoutPTYFallback() async throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let ptyMarker = folder.appendingPathComponent("pty-launched")
    let script = folder.appendingPathComponent("agy")
    try """
        #!/bin/sh
        if [ "$1 $2" = "login --status" ]; then
          echo 'Error: could not verify saved credentials: Post "https://oauth2.googleapis.com/token": EOF' >&2
          exit 1
        fi
        touch '\(ptyMarker.path)'
        exit 9
        """.write(to: script, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

    await #expect(throws: AgyStatusError.failed(#"could not verify saved credentials: Post "https://oauth2.googleapis.com/token": EOF"#)) {
        try await AgyStatusProbe(executable: script.path).readCurrentEmail()
    }
    #expect(!FileManager.default.fileExists(atPath: ptyMarker.path))
}

/// `agy login --status` 卡住超时时抛出 `AgyStatusError.timedOut`，不误判为未登录。
@Test(.timeLimit(.minutes(1)))
func readCurrentEmailReportsStatusTimeout() async throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let script = folder.appendingPathComponent("agy")
    try """
        #!/bin/sh
        [ "$1 $2" = "login --status" ] && exec sleep 30
        exit 9
        """.write(to: script, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    var probe = AgyStatusProbe(executable: script.path)
    probe.timeout = .milliseconds(300)

    await #expect(throws: AgyStatusError.timedOut) {
        try await probe.readCurrentEmail()
    }
}

/// 旧版 agy 输出真实格式的 `Error: flags provided but not defined: -status`（复数 flags）时，仍正常退回到交互式 statusLine。
@Test(.timeLimit(.minutes(1)))
func readCurrentEmailFallsBackWhenFlagsProvidedButNotDefined() async throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let script = folder.appendingPathComponent("agy")
    try """
        #!/bin/sh
        if [ "$1 $2" = "login --status" ]; then
          echo "Usage: agy login [flags]" >&2
          echo "Error: flags provided but not defined: -status" >&2
          exit 2
        fi
        [ "$1" = "--settings" ] && [ "$3" = "--log-file" ] || exit 2
        [ -t 0 ] && [ -t 1 ] || exit 3
        \(try statusScript())
        """.write(to: script, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    let probe = AgyStatusProbe(executable: script.path)

    let email = try await probe.readCurrentEmail()

    #expect(email == "alice@example.com")
    await probe.waitUntilStopped()
}
