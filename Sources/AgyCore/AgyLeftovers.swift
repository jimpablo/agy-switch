import Darwin
import Foundation

// 以前的 AgySwitch 留下的查额度 agy（DESIGN §4.3）。
//
// App 正常退出时会先结束自己启动的 agy（Dashboard.stopAgy）。但 App 崩溃、被强制退出、被 kill 时来不及，
// agy 就会一直开着：它没有控制终端，App 没了也收不到 SIGHUP。它还登录着原来的号、带着用户的 MCP 服务，
// 切换账号时被当成"agy 命令行在运行"，用户却找不到是哪个终端（2026-12-04 实测：留下的 agy 跑了两天）。
// 父进程和终端都没了的 agy，收到 SIGTERM 后照样正常退出（约 1 秒），MCP 子进程一起关掉（同日实测）。
//
// 所以启动 agy 之前、切换账号检查冲突之前，先找出这些 agy 并正常结束，再删掉残留的临时文件夹。
// 怎么认出是我们留下的：
// - 参数正好是 AgyStatusProbe 启动 agy 时用的：--settings 是我们的 statusLine 配置，
//   --log-file 在本工具临时文件夹（AgySwitch-status-…）里。用户自己开的 agy 不会带这样的参数；
// - 父进程是 launchd（pid 1）：启动它的 App 已经不在了。另一个还在运行的 AgySwitch 启动的 agy，父进程是那个 App，不碰。

enum AgyLeftovers {
    /// 一个由 AgyStatusProbe 启动的 agy 进程
    struct ProbeProcess: Equatable, Sendable {
        let pid: pid_t
        let parentPID: pid_t
        /// 它的临时文件夹（--log-file 所在的文件夹）
        let folder: URL

        /// 启动它的 App 已经不在了
        var isOrphaned: Bool { parentPID == 1 }
    }

    /// 临时文件夹名字的开头（AgyStatusProbe 创建）
    static let folderPrefix = "AgySwitch-status-"
    /// 没有 agy 在用的临时文件夹，这么久没改过才删：另一个 AgySwitch 可能刚建好、还没启动 agy
    static let staleFolderAge: TimeInterval = 60

    /// 从 `ps -axww -o pid=,ppid=,args=` 的输出里找出我们启动的 agy。纯函数，方便测试。
    /// ps 把参数用空格连起来显示，所以按"我们给的参数原文"整段匹配。
    static func probeProcesses(inProcessList text: String, temporaryDirectory: URL) -> [ProbeProcess] {
        let marker = " --settings \(AgyStatusProbe.settings) --log-file "
        let temporaryPath = temporaryDirectory.resolvingSymlinksInPath().path
        return text.split(separator: "\n").compactMap { line -> ProbeProcess? in
            // 一行：pid、ppid、完整的命令行，前两项前面可能有空格对齐
            let fields = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard fields.count == 3, let pid = pid_t(fields[0]), let parentPID = pid_t(fields[1]) else { return nil }
            let arguments = fields[2]
            guard let range = arguments.range(of: marker) else { return nil }
            // marker 前面是程序路径，后面是日志文件路径
            let executable = URL(fileURLWithPath: String(arguments[..<range.lowerBound]))
            let logFile = URL(fileURLWithPath: String(arguments[range.upperBound...]))
            let folder = logFile.deletingLastPathComponent()
            guard executable.lastPathComponent == "agy",
                  logFile.lastPathComponent == "agy.log",
                  folder.lastPathComponent.hasPrefix(folderPrefix),
                  folder.deletingLastPathComponent().resolvingSymlinksInPath().path == temporaryPath
            else { return nil }
            return ProbeProcess(pid: pid, parentPID: parentPID, folder: folder)
        }
    }

    /// 结束以前留下的 agy，删掉没有 agy 在用的临时文件夹。出错就算了：只是收尾，不影响接下来要做的事。
    static func cleanUp(runner: any CommandRunner = ProcessRunner(),
                        temporaryDirectory: URL = FileManager.default.temporaryDirectory,
                        now: Date = Date()) async {
        guard let result = try? await runner.run("/bin/ps", ["-axww", "-o", "pid=,ppid=,args="]),
              result.exitCode == 0 else { return }
        let processes = probeProcesses(inProcessList: String(decoding: result.stdout, as: UTF8.self),
                                       temporaryDirectory: temporaryDirectory)

        // 留下的 agy 同时结束：每个最多要等 10 秒
        let orphans = processes.filter(\.isOrphaned)
        await withTaskGroup(of: Void.self) { group in
            for orphan in orphans {
                group.addTask {
                    await stop(orphan.pid)
                    try? FileManager.default.removeItem(at: orphan.folder)
                }
            }
        }

        // 以前的 App 退得太快、没来得及删的临时文件夹（里面的 status.json 有邮箱，不留着）
        let inUse = Set(processes.filter { !$0.isOrphaned }.map(\.folder.lastPathComponent))
        let folders = (try? FileManager.default.contentsOfDirectory(
            at: temporaryDirectory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for folder in folders where folder.lastPathComponent.hasPrefix(folderPrefix)
            && !inUse.contains(folder.lastPathComponent) {
            let modified = (try? folder.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let modified, now.timeIntervalSince(modified) > staleFolderAge {
                try? FileManager.default.removeItem(at: folder)
            }
        }
    }

    /// 和 PseudoTerminalProcess.stop 一样：先 SIGTERM，让 agy 关掉 MCP 子进程再退出；10 秒还不退才 SIGKILL。
    /// 它不是我们的子进程，退出后由 launchd 收尾，所以用 kill(pid, 0) 看它还在不在。
    static func stop(_ pid: pid_t) async {
        guard kill(pid, SIGTERM) == 0 else { return }
        for _ in 0..<100 {
            if kill(pid, 0) != 0 { return }
            try? await Task.sleep(for: .milliseconds(100))
        }
        kill(pid, SIGKILL)
    }
}
