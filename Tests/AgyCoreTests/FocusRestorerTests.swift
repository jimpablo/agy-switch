import Foundation
import Testing
@testable import AgyCore

// 查额度时 Chrome 会把自己切到前台（2026-11-30 实测，`open -g` 挡不住）。
// FocusRestorer 把焦点还给原来在最前面的程序。

private let terminal = FrontApp(pid: 100, bundleID: "com.mitchellh.ghostty")
private let chrome = FrontApp(pid: 200, bundleID: "com.google.Chrome")
private let editor = FrontApp(pid: 300, bundleID: "com.microsoft.VSCode")

/// 假的桌面：按顺序给出前台程序（最后一个一直重复），记下激活了谁。
private actor FakeDesktop {
    private var fronts: [FrontApp?]
    private(set) var activated: [Int32] = []
    private(set) var checks = 0

    init(_ fronts: [FrontApp?]) {
        self.fronts = fronts
    }

    func front() -> FrontApp? {
        checks += 1
        return fronts.count > 1 ? fronts.removeFirst() : fronts.first ?? nil
    }

    func activate(_ pid: Int32) {
        activated.append(pid)
    }
}

/// 盯 1 秒、每 0.1 秒看一次 = 最多看 10 次；还过之后再盯 0.5 秒。测试里不真的等。
private func restorer(_ desktop: FakeDesktop) -> FocusRestorer {
    FocusRestorer(frontmost: { await desktop.front() },
                  activate: { await desktop.activate($0.pid) },
                  sleep: { _ in },
                  watchFor: .seconds(1),
                  afterRestore: .milliseconds(500),
                  interval: .milliseconds(100))
}

@Test func givesFocusBackWhenChromeTakesIt() async {
    let desktop = FakeDesktop([terminal, terminal, chrome, terminal])

    #expect(await restorer(desktop).restore(to: terminal) == 1)
    #expect(await desktop.activated == [100])
}

/// 实测 Chrome 被还回去之后约 1.5 秒会再抢一次：再还一次。
@Test func givesFocusBackAgainWhenChromeGrabsTwice() async {
    let desktop = FakeDesktop([terminal, chrome, terminal, terminal, chrome, terminal])

    #expect(await restorer(desktop).restore(to: terminal) == 2)
    #expect(await desktop.activated == [100, 100])
}

/// 还过之后只再盯一小会儿：过后用户自己点开 Chrome，不能把用户拉回去。
@Test func stopsWatchingSoonAfterRestoring() async {
    let desktop = FakeDesktop([terminal, chrome] + Array(repeating: terminal, count: 10) + [chrome])

    #expect(await restorer(desktop).restore(to: terminal) == 1)
    #expect(await desktop.activated == [100])
}

/// Chrome 一直抢：最多还 3 次，不没完没了地抢。
@Test func givesUpAfterThreeRestores() async {
    let desktop = FakeDesktop([terminal, chrome])

    #expect(await restorer(desktop).restore(to: terminal) == 3)
    #expect(await desktop.activated == [100, 100, 100])
}

/// `open -n` 启动的 Chrome 中转进程会在前台闪一下，没有 bundleID：不能当成用户切走了（2026-11-30 实测）。
@Test func ignoresTransientAppWithoutBundleID() async {
    let launcher = FrontApp(pid: 500, bundleID: nil)
    let desktop = FakeDesktop([terminal, launcher, chrome, terminal])

    #expect(await restorer(desktop).restore(to: terminal) == 1)
    #expect(await desktop.activated == [100])
}

/// 本来就在 Chrome 里：不用还。
@Test func leavesFocusAloneWhenChromeWasAlreadyFront() async {
    let desktop = FakeDesktop([chrome])

    #expect(await restorer(desktop).restore(to: chrome) == 0)
    #expect(await desktop.activated.isEmpty)
}

/// 用户自己切到了别的程序：尊重用户的选择，不再盯着（之后 Chrome 抢到前台也不管）。
@Test func stopsWhenUserSwitchesElsewhere() async {
    let desktop = FakeDesktop([terminal, editor, chrome])

    #expect(await restorer(desktop).restore(to: terminal) == 0)
    #expect(await desktop.activated.isEmpty)
}

/// Chrome 一直没抢：到时间就停。
@Test func givesUpAfterWatchTime() async {
    let desktop = FakeDesktop([terminal])

    #expect(await restorer(desktop).restore(to: terminal) == 0)
    #expect(await desktop.activated.isEmpty)
    #expect(await desktop.checks == 10)
}

/// 查不到原来的前台程序：什么也不做。
@Test func doesNothingWithoutPreviousApp() async {
    let desktop = FakeDesktop([chrome])

    #expect(await restorer(desktop).restore(to: nil) == 0)
    #expect(await desktop.activated.isEmpty)
}

// MARK: - 切回原来的程序

/// 有 bundleID 用 open -b（快）；没有才用 cua-driver 按 pid 切（慢，要核对窗口）。
@Test func activatesWithOpenOrCuaDriver() async {
    let runner = FakeRunner()
    let cuaDriver = CuaDriverClient(executable: "/x/cua-driver", runner: runner)

    await FocusRestorer.activate(terminal, runner: runner, cuaDriver: cuaDriver)
    await FocusRestorer.activate(FrontApp(pid: 400, bundleID: nil), runner: runner, cuaDriver: cuaDriver)

    #expect(await runner.calls == [
        ["/usr/bin/open", "-b", "com.mitchellh.ghostty"],
        ["/x/cua-driver", "call", "bring_to_front", #"{"pid":400}"#],
    ])
}

/// open -b 失败（系统里找不到这个 bundleID 的 App）：改用 cua-driver 按 pid 切回。
@Test func fallsBackToCuaDriverWhenOpenFails() async {
    let runner = FakeRunner([CommandResult(exitCode: 1, stdout: Data(), stderr: "Unable to find application")])
    let cuaDriver = CuaDriverClient(executable: "/x/cua-driver", runner: runner)

    await FocusRestorer.activate(FrontApp(pid: 300, bundleID: "com.example.moved"), runner: runner, cuaDriver: cuaDriver)

    #expect(await runner.calls == [
        ["/usr/bin/open", "-b", "com.example.moved"],
        ["/x/cua-driver", "call", "bring_to_front", #"{"pid":300}"#],
    ])
}

// MARK: - 用 lsappinfo 查前台程序

private func ok(_ text: String) -> CommandResult {
    CommandResult(exitCode: 0, stdout: Data(text.utf8), stderr: "")
}

/// lsappinfo 的真实输出（2026-11-30，macOS 27）
@Test func parsesLsappinfoOutput() {
    let output = """
        [ NULL ]  ASN:0x0-0x4bb7bb3: (in front)
            bundleID="com.mitchellh.ghostty"
            bundle path=[ NULL ]
            executable path=[ NULL ]
            pid = 15071 !cgsConnection !signalled type=[ NULL ]  flavor=[ NULL ]  Version=[ NULL ]  Arch=!!none
        """
    #expect(FrontApp.parse(lsappinfo: output) == FrontApp(pid: 15071, bundleID: "com.mitchellh.ghostty"))
    #expect(FrontApp.parse(lsappinfo: "") == nil)
}

/// 先用 front 拿到前台程序的编号，再用 info 查它的 bundleID 和 pid。
@Test func asksLsappinfoForFrontApp() async {
    let runner = FakeRunner([ok("ASN:0x0-0x4bb7bb3:\n"), ok("bundleID=\"com.google.Chrome\"\npid = 200 !cgsConnection\n")])

    let front = await FrontApp.current(runner: runner)

    #expect(front == chrome)
    #expect(await runner.calls == [
        ["/usr/bin/lsappinfo", "front"],
        ["/usr/bin/lsappinfo", "info", "-only", "bundleid,pid", "ASN:0x0-0x4bb7bb3:"],
    ])
}

// MARK: - 接进 ChromeBrowser

/// 打开额度页：先记下前台程序，open 之后 Chrome 抢到前台，焦点被还回去。
@Test(.timeLimit(.minutes(1)))
func chromeBrowserGivesFocusBackAfterOpening() async throws {
    let desktop = FakeDesktop([terminal, chrome, terminal])
    let runner = FakeRunner()
    let browser = ChromeBrowser(runner: runner,
                                cuaDriver: CuaDriverClient(executable: "/x/cua-driver", runner: runner),
                                focus: restorer(desktop))

    try await browser.open(WebQuotaProbe.quotaURL, profileEmail: "alice@example.com")

    // 还焦点是在另一个任务里做的，等它做完
    while await desktop.activated.isEmpty {
        await Task.yield()
    }
    #expect(await desktop.activated == [100])
    #expect(await runner.calls.map(\.first) == ["/usr/bin/open"])
}
