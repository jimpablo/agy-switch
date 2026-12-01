import Foundation

// 通过 `cua-driver call <工具> '<JSON 参数>'` 使用 CuaDriver.app。
// 系统的辅助功能权限挂在 CuaDriver.app 上，所以本工具自己不需要申请权限（DESIGN §5）。
// 只用到四个工具：list_windows、get_window_state、click、bring_to_front。不使用 browser_* 工具（DESIGN §2）。

/// Chrome 的一个窗口。所有 profile 的窗口都属于同一个 Chrome 进程（pid 相同）。
struct ChromeWindow: Sendable, Hashable {
    let pid: Int
    let windowID: Int
}

enum CuaDriverError: Error, Equatable, Sendable {
    /// 常见位置都找不到 cua-driver
    case notInstalled
    /// cua-driver 拒绝或报错，例如 "window_id_not_found"、"stale_element_token"
    case toolError(code: String)
    /// 命令本身失败（例如参数错误、CuaDriver.app 没在运行），message 是 stderr 的内容
    case commandFailed(exitCode: Int32, message: String)
    /// 返回的不是预期格式的 JSON
    case invalidResponse
}

struct CuaDriverClient: Sendable {
    /// 先找安装时建的命令行链接：Apple 芯片在 /opt/homebrew/bin，Intel 在 /usr/local/bin。
    /// 都没有时，直接用 CuaDriver.app 里的程序（那两个链接指向的就是它）。
    static let defaultCandidates = [
        "/opt/homebrew/bin/cua-driver",
        "/usr/local/bin/cua-driver",
        "/Applications/CuaDriver.app/Contents/MacOS/cua-driver",
    ]

    static func locate(candidates: [String] = defaultCandidates) throws -> String {
        guard let path = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            throw CuaDriverError.notInstalled
        }
        return path
    }

    let executable: String
    let runner: any CommandRunner
    /// 读取和点击要用同一个 session：element_token 只在本 session 里有效（DESIGN §10）。
    var session = "agyswitch"

    // MARK: - 三个工具

    func chromeWindows() async throws -> [ChromeWindow] {
        let data = try await call("list_windows", ListWindowsArguments(app: "Google Chrome"))
        return try decode(WindowList.self, from: data).windows.map {
            ChromeWindow(pid: $0.pid, windowID: $0.windowID)
        }
    }

    /// 读取窗口。注意：读取之后，之前拿到的 element_token 全部失效。
    func windowState(of window: ChromeWindow) async throws -> ChromeWindowState {
        let data = try await call("get_window_state", WindowStateArguments(
            pid: window.pid, windowID: window.windowID, session: session))
        return try ChromeWindowState(elements: decode(WindowStateResponse.self, from: data).elements)
    }

    /// 点击一个元素。cua-driver 无法确认点击效果（"effect": "unverifiable"），调用方要重新读取确认。
    func press(_ token: String, in window: ChromeWindow) async throws {
        _ = try await call("click", ClickArguments(
            pid: window.pid, windowID: window.windowID, elementToken: token, session: session))
    }

    /// 把某个程序切回前台（查额度时 Chrome 会抢走焦点，见 FocusRestorer）。
    func bringToFront(pid: Int32) async throws {
        _ = try await call("bring_to_front", BringToFrontArguments(pid: pid))
    }

    // MARK: - 调用和错误处理

    private func call(_ tool: String, _ arguments: some Encodable) async throws -> Data {
        let encoder = JSONEncoder()
        // sortedKeys：每次生成的 JSON 键顺序固定，测试才能逐字比较
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let json = String(decoding: try encoder.encode(arguments), as: UTF8.self)

        let result = try await runner.run(executable, ["call", tool, json])
        guard result.exitCode == 0 else {
            // 工具级错误：stdout 里是带错误代码的 JSON
            if let failure = try? JSONDecoder().decode(ToolFailure.self, from: result.stdout),
               let code = failure.code ?? failure.refusal?.code {
                throw CuaDriverError.toolError(code: code)
            }
            // 命令级错误：错误文字在 stderr
            throw CuaDriverError.commandFailed(
                exitCode: result.exitCode,
                message: result.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return result.stdout
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw CuaDriverError.invalidResponse
        }
    }
}

// MARK: - 参数和返回值的 JSON 格式
// CodingKeys 把 Swift 习惯的驼峰命名（windowID）对应到 cua-driver 用的下划线命名（window_id）。

private struct ListWindowsArguments: Encodable {
    let app: String
}

private struct WindowStateArguments: Encodable {
    let pid: Int
    let windowID: Int
    let session: String
    /// 用 elements 格式：每个元素带 parent_index，才能可靠地判断网页内容区
    let treeFormat = "elements"
    let includeScreenshot = false
    let maxElements = 3000

    enum CodingKeys: String, CodingKey {
        case pid, session
        case windowID = "window_id"
        case treeFormat = "tree_format"
        case includeScreenshot = "include_screenshot"
        case maxElements = "max_elements"
    }
}

private struct ClickArguments: Encodable {
    let pid: Int
    let windowID: Int
    let elementToken: String
    let session: String

    enum CodingKeys: String, CodingKey {
        case pid, session
        case windowID = "window_id"
        case elementToken = "element_token"
    }
}

private struct BringToFrontArguments: Encodable {
    let pid: Int32
}

private struct WindowList: Decodable {
    struct Window: Decodable {
        let pid: Int
        let windowID: Int

        enum CodingKeys: String, CodingKey {
            case pid
            case windowID = "window_id"
        }
    }

    let windows: [Window]
}

/// 工具级错误的格式（2026-11-30 实测）：
/// {"code": "window_id_not_found", ...} 或 {"refusal": {"code": "stale_element_token", ...}, ...}
private struct ToolFailure: Decodable {
    struct Refusal: Decodable {
        let code: String
    }

    let code: String?
    let refusal: Refusal?
}
