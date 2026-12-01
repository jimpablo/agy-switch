import Foundation
import Testing
@testable import AgyCore

// 多个测试文件共用的辅助工具。

/// Fixtures 文件夹里某个样例文件的位置。
func fixtureURL(_ name: String, extension ext: String = "json") throws -> URL {
    try #require(Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Fixtures"))
}

/// 读取额度页样例：网页内容区的元素列表。
func loadPageElements(_ name: String) throws -> [PageElement] {
    try JSONDecoder().decode([PageElement].self, from: Data(contentsOf: fixtureURL(name)))
}

/// 假的命令运行器：记下收到的每条命令，按顺序返回事先准备好的结果（没准备时返回成功、空输出）。
/// 用 actor：测试和被测代码可能在不同的并发上下文里访问它，actor 保证同一时间只有一处在改 calls。
actor FakeRunner: CommandRunner {
    private(set) var calls: [[String]] = []
    private var results: [CommandResult]

    init(_ results: [CommandResult] = []) {
        self.results = results
    }

    func run(_ executable: String, _ arguments: [String]) async throws -> CommandResult {
        calls.append([executable] + arguments)
        return results.isEmpty ? CommandResult(exitCode: 0, stdout: Data(), stderr: "") : results.removeFirst()
    }
}
