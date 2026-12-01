import AgyCore
import SwiftUI

/// 看板上的一行：一个账号。从左到右是账号、4 条额度、查询时间和操作。
struct AccountRow: View {
    let account: Account
    let dashboard: Dashboard
    /// 现在的时间，由外面的 TimelineView 定时更新，倒计时和"X 分钟前"跟着变
    let now: Date
    /// 点"切换"时调用：由看板打开切换窗口
    let onSwitch: () -> Void
    @State private var isConfirmingRemoval = false

    private var snapshot: QuotaSnapshot? { dashboard.snapshots.latest(for: account.email) }
    private var status: RowStatus { dashboard.status(of: account.email) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 16) {
                accountInfo
                    .frame(width: 240, alignment: .leading)
                ForEach(QuotaDisplay.columns) { column in
                    QuotaCell(label: column.label, window: column.window(in: snapshot), now: now)
                }
                Spacer(minLength: 0)
                trailing
            }
            if let notice {
                Label(notice.text, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(notice.color)
                    .textSelection(.enabled)
            }
        }
        .padding(.vertical, 6)
        .confirmationDialog("删除 \(account.email)？", isPresented: $isConfirmingRemoval) {
            Button("删除", role: .destructive) { dashboard.removeAccount(email: account.email) }
        } message: {
            Text("只从看板里删除这个号和它的额度记录。不会退出登录，也不影响 Chrome。")
        }
    }

    // MARK: - 左边：账号

    private var accountInfo: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(account.email)
                .fontWeight(.medium)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
            HStack(spacing: 6) {
                Text(tierText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if isCurrent {
                    Text("当前")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Color.accentColor, in: Capsule())
                        .help(dashboard.current.map {
                            "agy 和 Antigravity 现在登录的是这个号（\($0.since.formatted(date: .abbreviated, time: .shortened)) 确认）"
                        } ?? "")
                }
            }
        }
    }

    private var isCurrent: Bool { dashboard.isCurrent(account.email) }

    /// 等级；用户设的和页面上识别出的不一样时，一起显示出来（DESIGN §6.2）
    private var tierText: String {
        let text = QuotaDisplay.tier(account.tier)
        guard let snapshot, let detected = snapshot.detectedTier,
              dashboard.accounts.tierMismatch(with: snapshot) else { return text }
        return "\(text) · 页面显示 \(QuotaDisplay.tier(detected))"
    }

    // MARK: - 右边：查询时间和操作

    private var trailing: some View {
        HStack(spacing: 10) {
            queryInfo
            refreshControl
                .frame(width: 20)
            switchButton
            menu
        }
    }

    /// 查询时间和来源，分两行：上面"6 分钟前"，下面"网页"或"agy CLI"。
    /// 刷新全部时，下一个要查的号上面一行换成倒计时"3 秒后查询"
    private var queryInfo: some View {
        VStack(alignment: .trailing, spacing: 2) {
            if let pending = dashboard.pendingQuery, pending.email == account.email {
                // 每 0.2 秒重新算一次剩几秒（向上取整：还剩 2.3 秒显示 3 秒）
                TimelineView(.periodic(from: .now, by: 0.2)) { context in
                    let left = Int(pending.startsAt.timeIntervalSince(context.date).rounded(.up))
                    Text(left > 0 ? "\(left) 秒后查询" : "马上查询")
                        .font(.caption)
                        .foregroundStyle(Color.accentColor)
                        .monospacedDigit()
                }
            } else {
                Text(snapshot.map { QuotaDisplay.age(of: $0.fetchedAt, now: now) } ?? "未查询")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            if let snapshot {
                Label(QuotaDisplay.source(snapshot.source), systemImage: Self.sourceIcon(snapshot.source))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 80, alignment: .trailing)
        .help(snapshot.map {
            "查询于 \($0.fetchedAt.formatted(date: .abbreviated, time: .shortened))，来源：\(QuotaDisplay.source($0.source))"
        } ?? "")
    }

    private static func sourceIcon(_ source: QuotaSnapshot.Source) -> String {
        switch source {
        case .web: "globe"
        case .agyCLI: "terminal"
        }
    }

    /// 切换到这个号。当前登录的号不需要切换；刷新额度时不能切换（两者互斥，见 Dashboard）
    private var switchButton: some View {
        Button(isCurrent ? "已登录" : "切换", action: onSwitch)
            .controlSize(.small)
            .frame(width: 64)
            .disabled(isCurrent || dashboard.isRefreshing || dashboard.isSwitching)
            .help(isCurrent ? "agy 现在登录的就是这个号" : "让 agy 和 Antigravity 改为登录这个号")
    }

    @ViewBuilder
    private var refreshControl: some View {
        switch status {
        case .refreshing:
            ProgressView().controlSize(.small)
        case .waiting:
            Image(systemName: "clock")
                .foregroundStyle(.secondary)
                .help("排队中：刷新全部按添加顺序一个一个查，两次之间隔 3–5 秒")
        default:
            Button {
                Task { await dashboard.refresh(account.email) }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .disabled(dashboard.isRefreshing || dashboard.isSwitching)
            .help(isCurrent
                  ? "用本地 agy 刷新（约 8 秒，不开网页；10 秒内查过的直接用上次的结果）"
                  : "用网页刷新（1 分钟内查过的，直接用上次的结果）")
        }
    }

    private var menu: some View {
        Menu {
            Picker("会员等级", selection: tierBinding) {
                Text("5x").tag(Tier?.some(.ultra5x))
                Text("20x").tag(Tier?.some(.ultra20x))
                Text("等级未知").tag(Tier?.none)
            }
            .pickerStyle(.menu)
            Divider()
            Button("删除账号…", role: .destructive) { isConfirmingRemoval = true }
                // 正在查的时候删，查完会把这个号的结果又写回去
                .disabled(dashboard.isRefreshing)
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("更多")
    }

    /// 菜单里的等级选择：读的是账号表，改的时候交给 Dashboard（它负责存盘）
    private var tierBinding: Binding<Tier?> {
        Binding(get: { account.tier }, set: { dashboard.setTier($0, for: account.email) })
    }

    // MARK: - 下面一行：失败原因

    private var notice: (text: String, color: Color)? {
        switch status {
        case .failed(let message):
            return (message, .red)
        case .tabLeftOpen:
            return ("额度已更新，但没能确认关掉打开的标签页，请在 Chrome 里手动关掉。", .orange)
        case .idle, .waiting, .refreshing:
            return nil
        }
    }
}

/// 一条额度：名字、进度条、剩余和倒计时。
struct QuotaCell: View {
    let label: String
    /// nil：还没查过，或者页面上没有这一条
    let window: QuotaWindow?
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            if let window {
                let remaining = QuotaDisplay.remaining(window)
                QuotaBar(fraction: remaining.bar, color: Self.barColor(remaining.style))
                HStack(spacing: 6) {
                    Text(text(for: window, remaining: remaining))
                        .fontWeight(.semibold)
                        .foregroundStyle(Self.textColor(remaining.style))
                        .monospacedDigit()
                    if let reset = window.reset {
                        Text(QuotaDisplay.countdown(to: reset.date, now: now))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .help(Self.resetHelp(reset))
                    }
                }
            } else {
                QuotaBar(fraction: nil, color: .secondary)
                Text("—").foregroundStyle(.secondary)
            }
        }
        .frame(width: 130, alignment: .leading)
    }

    /// 有百分比时写成"剩余 56%"；"已用完""暂不适用"原样显示
    private func text(for window: QuotaWindow, remaining: QuotaDisplay.Remaining) -> String {
        window.status == .available && window.remainingFraction != nil ? "剩余 \(remaining.text)" : remaining.text
    }

    private static func barColor(_ style: QuotaDisplay.Style) -> Color {
        switch style {
        case .normal: .green
        case .low: .orange
        case .exhausted: .red
        case .notApplicable: .gray
        }
    }

    private static func textColor(_ style: QuotaDisplay.Style) -> Color {
        switch style {
        case .normal: .primary
        case .low: .orange
        case .exhausted: .red
        case .notApplicable: .secondary
        }
    }

    /// 鼠标停在倒计时上时显示恢复时刻。网页上只有"几天几小时后"，所以是大概的时间
    private static func resetHelp(_ reset: ResetTime) -> String {
        let time = reset.date.formatted(date: .abbreviated, time: .shortened)
        return reset.precision == .approximate ? "大约 \(time) 恢复" : "\(time) 恢复"
    }
}

/// 细长的进度条。fraction 为 nil 时只画灰色底。
struct QuotaBar: View {
    let fraction: Double?
    let color: Color

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                if let fraction {
                    Capsule()
                        .fill(color)
                        .frame(width: geometry.size.width * min(max(fraction, 0), 1))
                }
            }
        }
        .frame(height: 6)
    }
}
