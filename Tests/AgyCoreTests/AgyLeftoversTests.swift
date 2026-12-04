import Darwin
import Foundation
import Testing
@testable import AgyCore

// 以前的 AgySwitch 留下的查额度 agy：怎么认出来（纯函数），以及真的结束它（用假的 agy 脚本）。

// MARK: - 认出我们启动的 agy

@Test func findsOnlyAgyStartedByTheProbe() {
    let settings = AgyStatusProbe.settings
    let temp = "/var/folders/xx/T"
    let list = """
            1     0 /sbin/launchd
         4242     1 /Users/someone/.local/bin/agy --settings \(settings) --log-file \(temp)/AgySwitch-status-AAAA/agy.log
         4343   900 /opt/tools/agy --settings \(settings) --log-file \(temp)/AgySwitch-status-BBBB/agy.log
         4444     1 /Users/someone/.local/bin/agy
         4545     1 /Users/someone/.local/bin/agy --settings {"statusLine":{}} --log-file \(temp)/AgySwitch-status-CCCC/agy.log
         4646     1 /usr/bin/grep --settings \(settings) --log-file \(temp)/AgySwitch-status-DDDD/agy.log
         4747     1 /Users/someone/.local/bin/agy --settings \(settings) --log-file /Users/someone/AgySwitch-status-EEEE/agy.log
         4848     1 /Users/someone/My Tools/agy --settings \(settings) --log-file \(temp)/AgySwitch-status-FFFF/agy.log
         4949     1 /Users/someone/.local/bin/agy --settings \(settings) --log-file \(temp)/Other-GGGG/agy.log
        not a process line
        """

    let found = AgyLeftovers.probeProcesses(inProcessList: list, temporaryDirectory: URL(fileURLWithPath: temp + "/"))

    #expect(found.map { "\($0.pid) \($0.parentPID) \($0.folder.path)" } == [
        // 父进程是 launchd：启动它的 App 已经不在了
        "4242 1 \(temp)/AgySwitch-status-AAAA",
        // 另一个还在运行的 AgySwitch 启动的：认得出，但不算留下的
        "4343 900 \(temp)/AgySwitch-status-BBBB",
        // 路径里有空格也认得出
        "4848 1 \(temp)/AgySwitch-status-FFFF",
    ])
    #expect(found.map(\.isOrphaned) == [true, false, true])
    // 用户自己的 agy（4444）、别的配置（4545）、别的程序（4646）、别的文件夹（4747、4949）都不碰
}

// MARK: - 真的结束留下的 agy

private func temporaryFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("AgyLeftoversTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

private func isAlive(_ pid: pid_t) -> Bool {
    kill(pid, 0) == 0
}

/// 一个父进程已经不在的假 agy（和 App 崩溃后留下的一样，由 launchd 接管），参数和 AgyStatusProbe 启动时一样。
/// 收到 SIGTERM 时记下 "term"；返回它的 pid。
private func startOrphanedAgy(in folder: URL, probeFolder: URL) async throws -> pid_t {
    let bin = folder.appendingPathComponent("bin")
    try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
    let script = bin.appendingPathComponent("agy")
    try """
        #!/bin/sh
        trap 'kill $!; echo term > "\(folder.path)/exit"; exit 0' TERM
        echo $$ > "\(folder.path)/pid"
        sleep 30 &
        wait
        """.write(to: script, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

    // sh 把假 agy 放到后台就退出了：假 agy 没了父进程，由 launchd 接管
    let launcher = Process()
    launcher.executableURL = URL(fileURLWithPath: "/bin/sh")
    launcher.arguments = ["-c", #""$0" "$@" </dev/null >/dev/null 2>&1 &"#, script.path,
                          "--settings", AgyStatusProbe.settings,
                          "--log-file", probeFolder.appendingPathComponent("agy.log").path]
    try launcher.run()
    launcher.waitUntilExit()

    let pidFile = folder.appendingPathComponent("pid")
    while true {
        if let text = try? String(contentsOf: pidFile, encoding: .utf8),
           let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
            return pid
        }
        try await Task.sleep(for: .milliseconds(50))
    }
}

/// 留下的 agy 被正常结束（SIGTERM），它的临时文件夹和过期的临时文件夹删掉；
/// 刚建好的、不是本工具的文件夹不动。
@Test(.timeLimit(.minutes(1)))
func cleanUpStopsOrphanedAgyAndRemovesStaleFolders() async throws {
    // 这个测试文件夹当作"临时文件夹"：只会认出这里面的，不会碰到电脑上真的 agy
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let fileManager = FileManager.default
    func makeFolder(_ name: String, age: TimeInterval) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try fileManager.createDirectory(at: url, withIntermediateDirectories: true)
        try fileManager.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -age)], ofItemAtPath: url.path)
        return url
    }
    let orphanFolder = try makeFolder("AgySwitch-status-ORPHAN", age: 0)
    let stale = try makeFolder("AgySwitch-status-STALE", age: 120)
    let fresh = try makeFolder("AgySwitch-status-FRESH", age: 0)
    let other = try makeFolder("Other-OLD", age: 120)
    let pid = try await startOrphanedAgy(in: folder, probeFolder: orphanFolder)
    #expect(isAlive(pid))

    await AgyLeftovers.cleanUp(temporaryDirectory: folder)

    #expect(!isAlive(pid))
    #expect(fileManager.fileExists(atPath: folder.appendingPathComponent("exit").path))   // 是正常退出
    #expect(!fileManager.fileExists(atPath: orphanFolder.path))
    #expect(!fileManager.fileExists(atPath: stale.path))
    #expect(fileManager.fileExists(atPath: fresh.path))   // 可能是另一个 AgySwitch 刚建的
    #expect(fileManager.fileExists(atPath: other.path))
}
