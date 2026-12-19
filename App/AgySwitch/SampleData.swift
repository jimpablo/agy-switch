#if DEBUG
import AgyCore
import Foundation

/// 演示数据：给 Xcode 预览和演示模式（-sampleData）用，只在 Debug 版本里有。
/// README 的截图也用它，所以只放常见的状态：当前账号、额度充足、快用完、已用完，
/// 以及周额度的几种节奏：多剩、正常、超支一点（黄）、超支较多（橙）。
/// 写进一个临时文件夹，不碰真实数据；查询一律失败，不会打开 Chrome。
enum SampleData {
    static func dashboard(now: Date = Date()) -> Dashboard {
        let data = AppData(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("AgySwitchSample-\(UUID().uuidString)"))
        try? data.accounts.save(AccountList([
            Account(email: "alice@example.com", tier: .ultra20x),
            Account(email: "bob@example.com", tier: .ultra5x),
            Account(email: "carol@example.com", tier: .ultra5x),
            Account(email: "dave@example.com", tier: .ultra20x),
        ]))
        try? data.snapshots.save(SnapshotList([
            // alice 是当前登录的号：额度来自 agy CLI
            snapshot("alice@example.com", fetchedMinutesAgo: 5, tier: .ultra20x, source: .agyCLI, now: now,
                     gemini: (window(.weekly, 0.82, resetIn: 3 * day + 4 * hour, now: now),
                              window(.fiveHour, 1.0, now: now)),
                     claude: (window(.weekly, 0.36, resetIn: 2 * day + 7 * hour, now: now),
                              window(.fiveHour, 0.15, resetIn: 2 * hour + 13 * 60, now: now))),
            snapshot("bob@example.com", fetchedMinutesAgo: 42, tier: .ultra5x, now: now,
                     gemini: (window(.weekly, 0.004, resetIn: 1 * day + 2 * hour, now: now),
                              window(.fiveHour, 0.9, resetIn: 23 * 60, now: now)),
                     claude: (window(.weekly, 0, status: .exhausted, resetIn: 4 * day, now: now),
                              window(.fiveHour, nil, status: .notApplicable, now: now))),
            snapshot("carol@example.com", fetchedMinutesAgo: 2 * 60 + 10, tier: .ultra5x, now: now,
                     gemini: (window(.weekly, 0.64, resetIn: 4 * day + 9 * hour, now: now),
                              window(.fiveHour, 0.88, resetIn: 3 * hour + 20 * 60, now: now)),
                     // 才过了两天，周额度就只剩 55%：超支，黄色
                     claude: (window(.weekly, 0.55, resetIn: 5 * day + 2 * hour, now: now),
                              window(.fiveHour, 0.72, resetIn: 1 * hour + 45 * 60, now: now))),
            snapshot("dave@example.com", fetchedMinutesAgo: 16 * 60, tier: .ultra20x, now: now,
                     gemini: (window(.weekly, 1.0, now: now), window(.fiveHour, 1.0, now: now)),
                     claude: (window(.weekly, 0.996, resetIn: 6 * day, now: now),
                              window(.fiveHour, 1.0, now: now))),
        ]))
        try? data.current.save(CurrentAccount(email: "alice@example.com", since: now.addingTimeInterval(-3_600)))
        let dashboard = Dashboard(data: data, fetcher: SampleFetcher())
        try? dashboard.load()
        return dashboard
    }

    /// 演示用的切换：不运行 agy、不打开 Chrome。授权码填一个邮箱，就当作登录了这个邮箱。
    static let switchEnvironment = SwitchEnvironment(
        runningApps: { [] },
        startLogin: { SampleLoginSession() },
        openInChrome: { _, _ in },
        logout: { try? await Task.sleep(for: .milliseconds(300)) })

    private static let hour: TimeInterval = 3_600
    private static let day: TimeInterval = 86_400

    private static func window(_ kind: QuotaWindowKind, _ fraction: Double?,
                               status: QuotaWindow.Status = .available,
                               resetIn: TimeInterval? = nil, now: Date) -> QuotaWindow {
        QuotaWindow(kind: kind, remainingFraction: fraction, status: status, detail: nil,
                    reset: resetIn.map { ResetTime(date: now.addingTimeInterval($0), precision: .approximate) })
    }

    private static func snapshot(_ email: String, fetchedMinutesAgo: Double, tier: Tier,
                                 source: QuotaSnapshot.Source = .web, now: Date,
                                 gemini: (QuotaWindow, QuotaWindow),
                                 claude: (QuotaWindow, QuotaWindow)) -> QuotaSnapshot {
        // agy CLI 不给套餐文字，也认不出等级
        QuotaSnapshot(email: email, fetchedAt: now.addingTimeInterval(-fetchedMinutesAgo * 60), source: source,
                      plan: source == .web ? "Google AI Ultra" : nil,
                      detectedTier: source == .web ? tier : nil, groups: [
                          QuotaGroup(name: "Gemini Models", windows: [gemini.0, gemini.1]),
                          QuotaGroup(name: "Claude and GPT models", windows: [claude.0, claude.1]),
                      ])
    }
}

/// 假的查询：等一秒，然后报错。用来看"刷新中""失败原因"长什么样。
/// nonisolated：App 里的代码默认在主线程上（MainActor），这个类型不需要
private nonisolated struct SampleFetcher: QuotaFetching {
    func fetch(email: String) async throws -> WebQuotaResult {
        try await Task.sleep(for: .seconds(1))
        throw SampleError()
    }
}

private nonisolated struct SampleLoginSession: LoginSession {
    let url = URL(string: "https://example.com/demo-login")!

    func submit(code: String) async throws -> String {
        try await Task.sleep(for: .seconds(1))
        guard code.contains("@") else {
            throw LoginError.failed("演示模式：授权码请填一个邮箱，当作登录了这个邮箱")
        }
        return code
    }

    func cancel() async {}
}

private nonisolated struct SampleError: LocalizedError {
    var errorDescription: String? { "演示数据不会真的去查。" }
}
#endif
