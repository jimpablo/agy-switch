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
private func fakeAgy(in folder: URL, _ body: String) throws -> String {
    let script = folder.appendingPathComponent("agy")
    try """
        #!/bin/sh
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
    #expect(!isAlive(try fakePID(in: folder)))
}

/// 一直是 authenticating、没有邮箱：没登录。
@Test(.timeLimit(.minutes(1)))
func probeReportsNotLoggedIn() async throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    var probe = AgyStatusProbe(executable: try fakeAgy(in: folder, """
        printf '%s' '{"agent_state":"authenticating"}' > "$AGYSWITCH_STATUS_FILE"
        exec sleep 30
        """))
    probe.loginGrace = .seconds(1)

    await #expect(throws: AgyStatusError.notLoggedIn) {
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
    // 没有 pid 文件 = 测试并行跑得慢，假 agy 还没来得及记下 pid 就被结束了，也算已经结束
    if let pid = try? fakePID(in: folder) {
        #expect(!isAlive(pid))
    }
}

@Test func probeReportsMissingAgy() async throws {
    let probe = AgyStatusProbe(executable: "/no/such/agy")

    await #expect(throws: LoginError.agyNotFound) {
        try await probe.read(includeQuota: true)
    }
}
