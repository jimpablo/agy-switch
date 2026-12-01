import Foundation
import Testing
@testable import AgyCore

// CuaDriverClient 的测试：用假的命令运行器，检查"发出去的命令"和"对返回结果的处理"，不真的调用 cua-driver。

/// 假的命令运行器：记下收到的每条命令，按顺序返回事先准备好的结果。
/// 用 actor：测试和被测代码可能在不同的并发上下文里访问它，actor 保证同一时间只有一处在改 calls。
private actor FakeRunner: CommandRunner {
    private(set) var calls: [[String]] = []
    private var results: [CommandResult]

    init(_ results: [CommandResult]) {
        self.results = results
    }

    func run(_ executable: String, _ arguments: [String]) async throws -> CommandResult {
        calls.append([executable] + arguments)
        return results.removeFirst()
    }
}

private func ok(_ json: String) -> CommandResult {
    CommandResult(exitCode: 0, stdout: Data(json.utf8), stderr: "")
}

private let window = ChromeWindow(pid: 1001, windowID: 2002)

@Test func listsChromeWindows() async throws {
    let runner = FakeRunner([ok("""
        {"current_space_id": 1, "windows": [
          {"pid": 1001, "window_id": 2002, "title": "A", "is_on_screen": true},
          {"pid": 1001, "window_id": 2003, "title": "", "is_on_screen": false}
        ]}
        """)])
    let client = CuaDriverClient(executable: "/x/cua-driver", runner: runner)

    let windows = try await client.chromeWindows()

    #expect(windows == [ChromeWindow(pid: 1001, windowID: 2002), ChromeWindow(pid: 1001, windowID: 2003)])
    #expect(await runner.calls == [["/x/cua-driver", "call", "list_windows", #"{"app":"Google Chrome"}"#]])
}

/// 读取窗口：elements 格式、不要截图、带上 session；返回结果交给 ChromeWindowState。
@Test func readsWindowStateWithSession() async throws {
    let url = try #require(Bundle.module.url(forResource: "chrome-window-elements", withExtension: "json",
                                             subdirectory: "Fixtures"))
    let runner = FakeRunner([CommandResult(exitCode: 0, stdout: try Data(contentsOf: url), stderr: "")])
    let client = CuaDriverClient(executable: "/x/cua-driver", runner: runner)

    let state = try await client.windowState(of: window)

    #expect(state.tabs.map(\.title) == ["Inbox (3)", "Antigravity"])
    #expect(await runner.calls == [["/x/cua-driver", "call", "get_window_state",
        #"{"include_screenshot":false,"max_elements":3000,"pid":1001,"session":"agyswitch","tree_format":"elements","window_id":2002}"#]])
}

/// 点击必须用和读取相同的 session，否则 token 无效。
@Test func pressesWithTheSameSession() async throws {
    let runner = FakeRunner([ok(#"{"effect": "unverifiable", "summary": "Sent"}"#)])
    let client = CuaDriverClient(executable: "/x/cua-driver", runner: runner)

    try await client.press("s00000590:21", in: window)

    #expect(await runner.calls == [["/x/cua-driver", "call", "click",
        #"{"element_token":"s00000590:21","pid":1001,"session":"agyswitch","window_id":2002}"#]])
}

/// 工具级错误：退出码 1，stdout 里是 JSON，错误代码在 code 或 refusal.code（2026-11-30 实测）。
@Test(arguments: [
    (#"{"code": "window_id_not_found", "hint": "No window matches that target now."}"#, "window_id_not_found"),
    (#"{"refusal": {"code": "stale_element_token", "message": "element_token is stale"}}"#, "stale_element_token"),
])
func reportsToolErrors(stdout: String, code: String) async throws {
    let runner = FakeRunner([CommandResult(exitCode: 1, stdout: Data(stdout.utf8), stderr: "")])
    let client = CuaDriverClient(executable: "/x/cua-driver", runner: runner)

    await #expect(throws: CuaDriverError.toolError(code: code)) {
        try await client.press("s00000590:21", in: window)
    }
}

/// 命令级错误：stdout 为空，错误文字在 stderr（例如工具名写错时退出码 64）。
@Test func reportsCommandFailure() async throws {
    let runner = FakeRunner([CommandResult(exitCode: 64, stdout: Data(), stderr: "Unknown tool: click\n")])
    let client = CuaDriverClient(executable: "/x/cua-driver", runner: runner)

    await #expect(throws: CuaDriverError.commandFailed(exitCode: 64, message: "Unknown tool: click")) {
        try await client.press("s00000590:21", in: window)
    }
}

@Test func rejectsUnexpectedResponse() async throws {
    let runner = FakeRunner([ok("not json")])
    let client = CuaDriverClient(executable: "/x/cua-driver", runner: runner)

    await #expect(throws: CuaDriverError.invalidResponse) {
        try await client.chromeWindows()
    }
}

/// 在常见的安装位置里找 cua-driver：返回第一个存在且可执行的。
@Test func locatesFirstExecutableCandidate() throws {
    #expect(try CuaDriverClient.locate(candidates: ["/no/such/cua-driver", "/bin/echo"]) == "/bin/echo")
    #expect(throws: CuaDriverError.notInstalled) {
        try CuaDriverClient.locate(candidates: ["/no/such/cua-driver"])
    }
}
