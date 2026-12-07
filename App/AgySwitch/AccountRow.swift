import AgyCore
import AppKit
import SwiftUI

/// 看板的列宽：表头（DashboardHeader）和每一行用同一套，两边才能对齐。
enum DashboardLayout {
    static let spacing: CGFloat = 16
    /// 最左边的拖动把手
    static let handleWidth: CGFloat = 12
    static let accountWidth: CGFloat = 250
    /// 4 条额度平分剩下的宽度，最窄这么宽
    static let quotaMinWidth: CGFloat = 140
    /// 进度条最长这么长，和下面"剩余 100% ⏱ 5d23h"一行差不多宽。
    /// 窗口变宽时只是列间距变大，进度条不跟着拉长
    static let quotaBarMaxWidth: CGFloat = 132
    /// 右边：查询时间、刷新、复制、切换、更多
    static let queryWidth: CGFloat = 76
    static let refreshWidth: CGFloat = 22
    static let copyWidth: CGFloat = 22
    static let switchWidth: CGFloat = 60
    static let menuWidth: CGFloat = 26
    static let trailingSpacing: CGFloat = 8
    static var trailingWidth: CGFloat {
        queryWidth + refreshWidth + copyWidth + switchWidth + menuWidth + trailingSpacing * 4
    }
}

/// 看板最上面的表头：列名只写一次，不在每一行重复，行可以更矮。
struct DashboardHeader: View {
    var body: some View {
        HStack(spacing: DashboardLayout.spacing) {
            Color.clear.frame(width: DashboardLayout.handleWidth, height: 1)
            Text("账号")
                .frame(width: DashboardLayout.accountWidth, alignment: .leading)
            ForEach(QuotaDisplay.columns) { column in
                Text(column.label)
                    .frame(minWidth: DashboardLayout.quotaMinWidth, maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 0) {
                Text("查询时间")
                    .frame(width: DashboardLayout.queryWidth, alignment: .trailing)
                Spacer(minLength: 0)
            }
            .frame(width: DashboardLayout.trailingWidth)
        }
        .font(.subheadline.weight(.medium))
        .foregroundStyle(.secondary)
        .padding(.vertical, 4)
    }
}

/// 看板上的一行：一个账号。从左到右是拖动把手、账号、4 条额度、查询时间和操作。
struct AccountRow: View {
    let account: Account
    let dashboard: Dashboard
    /// 现在的时间，由外面的 TimelineView 定时更新，倒计时和"X 分钟前"跟着变
    let now: Date
    /// 点"切换"时调用：由看板打开切换窗口
    let onSwitch: () -> Void
    @State private var isConfirmingRemoval = false
    /// 别的行正被拖到这一行上方
    @State private var isDropTarget = false
    /// 刚点了复制：图标短暂变成对勾
    @State private var didCopy = false
    /// 把对勾变回复制图标的定时任务；连点时取消上一个，重新计时
    @State private var copyFeedback: Task<Void, Never>?

    private var snapshot: QuotaSnapshot? { dashboard.snapshots.latest(for: account.email) }
    private var status: RowStatus { dashboard.status(of: account.email) }
    private var isCurrent: Bool { dashboard.isCurrent(account.email) }
    /// 正在刷新或切换时，别的刷新和切换都要等
    private var isBusy: Bool { dashboard.isRefreshing || dashboard.isSwitching }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: DashboardLayout.spacing) {
                // 拖动把手：按住它拖到别的行上松开，就排到那个位置。
                // 只有把手能拖：行里其他地方的文字要能选中复制，两件事不抢
                Image(systemName: "line.3.horizontal")
                    .font(.callout)
                    .foregroundStyle(.tertiary)
                    .frame(width: DashboardLayout.handleWidth, height: 28)
                    .contentShape(Rectangle())
                    // 不自定义拖动预览：macOS 会把预览裁成把手那么窄，只露出邮箱的头两个字母。
                    // 用默认预览（把手本身），拖到哪一行由那一行的蓝框提示
                    .draggable(account.email)
                    .help("按住拖动，调整顺序")
                accountInfo
                    .frame(width: DashboardLayout.accountWidth, alignment: .leading)
                ForEach(QuotaDisplay.columns) { column in
                    QuotaCell(window: column.window(in: snapshot), now: now)
                        .frame(minWidth: DashboardLayout.quotaMinWidth, maxWidth: .infinity, alignment: .leading)
                }
                trailing
            }
            if let notice {
                Label(notice.text, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(notice.color)
                    .textSelection(.enabled)   // 失败原因可以选中复制
                    .padding(.leading, DashboardLayout.handleWidth + DashboardLayout.spacing)
            }
        }
        .padding(.vertical, 8)
        // 接住拖过来的行：放到这一行的位置上
        .dropDestination(for: String.self) { emails, _ in
            guard let email = emails.first else { return false }
            return moveHere(email)
        } isTargeted: { isDropTarget = $0 }
        .background {
            if isDropTarget {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(Color.accentColor, lineWidth: 2)
                    .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                    .padding(.horizontal, -8)
            }
        }
        // 右键菜单：常用操作都在这里，和右边的"…"菜单一样
        .contextMenu { actions }
        .confirmationDialog("删除 \(account.email)？", isPresented: $isConfirmingRemoval) {
            Button("删除", role: .destructive) { dashboard.removeAccount(email: account.email) }
        } message: {
            Text("只从看板里删除这个号和它的额度记录。不会退出登录，也不影响 Chrome。")
        }
    }

    // MARK: - 左边：账号

    private var accountInfo: some View {
        VStack(alignment: .leading, spacing: 5) {
            // 只有邮箱和失败原因能直接选中复制。
            // 每个数字都能选中时，滚动明显变卡（macOS 上能选中的文字背后是一个较重的系统文本控件，二十几行就是两百多个）。
            // 数字要复制时，用行右边的复制按钮（或右键"复制额度"）一次复制整行
            Text(account.email)
                .font(.body.weight(.medium))
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
            // 当前登录的号不再单独标"当前"：右边的按钮已经显示"已登录"
            HStack(spacing: 6) {
                TierBadge(tier: account.tier)
                if let detected = mismatchedTier {
                    Text("页面显示 \(QuotaDisplay.tier(detected))")
                        .font(.callout)
                        .foregroundStyle(.orange)
                        .help("你设的等级和页面上识别出的不一样，可以在右键菜单里改")
                }
            }
        }
    }

    /// 用户设的等级和页面上识别出的不一样时，页面上的等级（DESIGN §6.2）
    private var mismatchedTier: Tier? {
        guard let snapshot, dashboard.accounts.tierMismatch(with: snapshot) else { return nil }
        return snapshot.detectedTier
    }

    // MARK: - 右边：查询时间和操作

    private var trailing: some View {
        HStack(spacing: DashboardLayout.trailingSpacing) {
            queryInfo
                .frame(width: DashboardLayout.queryWidth, alignment: .trailing)
            refreshControl
                .frame(width: DashboardLayout.refreshWidth)
            copyButton
                .frame(width: DashboardLayout.copyWidth)
            switchButton
                .frame(width: DashboardLayout.switchWidth)
            menu
                .frame(width: DashboardLayout.menuWidth)
        }
        .frame(width: DashboardLayout.trailingWidth, alignment: .trailing)
    }

    /// 查询时间和来源，分两行：上面"6 分钟前"，下面"网页"或"agy CLI"。
    /// 刷新全部时，下一个要查的号上面一行换成倒计时"3 秒后查询"
    private var queryInfo: some View {
        VStack(alignment: .trailing, spacing: 3) {
            if let pending = dashboard.pendingQuery, pending.email == account.email {
                // 每 0.2 秒重新算一次剩几秒（向上取整：还剩 2.3 秒显示 3 秒）
                TimelineView(.periodic(from: .now, by: 0.2)) { context in
                    let left = Int(pending.startsAt.timeIntervalSince(context.date).rounded(.up))
                    Text(left > 0 ? "\(left) 秒后查询" : "马上查询")
                        .font(.callout)
                        .foregroundStyle(Color.accentColor)
                        .monospacedDigit()
                }
            } else {
                Text(snapshot.map { QuotaDisplay.age(of: $0.fetchedAt, now: now) } ?? "未查询")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            if let snapshot {
                HStack(spacing: 3) {
                    Image(systemName: Self.sourceIcon(snapshot.source))
                    Text(QuotaDisplay.source(snapshot.source))
                }
                .font(.caption)
                .foregroundStyle(.tertiary)
            }
        }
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
            .disabled(isCurrent || isBusy)
            .help(isCurrent
                  ? dashboard.current.map {
                      "agy 和 Antigravity 现在登录的是这个号（\($0.since.formatted(date: .abbreviated, time: .shortened)) 确认）"
                  } ?? "agy 现在登录的就是这个号"
                  : "让 agy 和 Antigravity 改为登录这个号")
    }

    @ViewBuilder
    private var refreshControl: some View {
        switch status {
        case .refreshing:
            ProgressView().controlSize(.small)
        case .waiting:
            Image(systemName: "clock")
                .foregroundStyle(.secondary)
                .help("排队中：刷新全部按看板顺序一个一个查，两次之间隔 3–5 秒")
        default:
            Button {
                Task { await dashboard.refresh(account.email) }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .disabled(isBusy)
            .help(isCurrent
                  ? "用本地 agy 刷新（约 4 秒，不开网页；10 秒内查过的直接用上次的结果）"
                  : "用网页刷新（1 分钟内查过的，直接用上次的结果）")
        }
    }

    /// 复制这个号的额度摘要（和右键菜单的"复制额度"一样）。
    /// 复制后图标变成绿色对勾，1.5 秒后变回来，让人知道已经复制了
    private var copyButton: some View {
        Button {
            copyQuota()
        } label: {
            // 复制图标不指定颜色，和旁边的刷新按钮保持一致；复制后淡入一个绿色对勾
            ZStack {
                Image(systemName: "doc.on.doc")
                    .opacity(didCopy ? 0 : 1)
                Image(systemName: "checkmark")
                    .foregroundStyle(.green)
                    .opacity(didCopy ? 1 : 0)
            }
            .animation(.smooth(duration: 0.2), value: didCopy)
        }
        .buttonStyle(.borderless)
        .disabled(snapshot == nil)
        // 只有图标的按钮，给"旁白"等辅助功能一个明确的名字（不写的话系统会念成"拷贝"）
        .accessibilityLabel(didCopy ? "已复制" : "复制额度")
        .help(snapshot == nil ? "还没查过，没有额度可复制" : "复制额度：邮箱、等级、4 项额度和查询时间")
    }

    private func copyQuota() {
        copy(QuotaDisplay.summary(of: account, snapshot: snapshot, now: Date()))
        didCopy = true
        copyFeedback?.cancel()
        copyFeedback = Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            didCopy = false
        }
    }

    private var menu: some View {
        Menu {
            actions
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("更多")
    }

    /// 右键菜单和"…"菜单共用的操作
    @ViewBuilder
    private var actions: some View {
        Button("刷新", systemImage: "arrow.clockwise") {
            Task { await dashboard.refresh(account.email) }
        }
        .disabled(isBusy)
        Button(isCurrent ? "已登录" : "切换到这个号", systemImage: "arrow.left.arrow.right", action: onSwitch)
            .disabled(isCurrent || isBusy)
        Divider()
        // 拖动之外的另一种调整顺序的办法：比如把几个 20x 依次"移到最前面"
        Button("移到最前面", systemImage: "arrow.up.to.line") { move(to: 0) }
            .disabled(position == 0)
        Button("移到最后面", systemImage: "arrow.down.to.line") { move(to: dashboard.accounts.accounts.count) }
            .disabled(position == dashboard.accounts.accounts.count - 1)
        Divider()
        Button("复制邮箱", systemImage: "at") { copy(account.email) }
        // 和行里的复制按钮同一个图标、同一个动作
        Button("复制额度", systemImage: "doc.on.doc") { copyQuota() }
            .disabled(snapshot == nil)
        Divider()
        Picker("会员等级", selection: tierBinding) {
            Text("5x").tag(Tier?.some(.ultra5x))
            Text("20x").tag(Tier?.some(.ultra20x))
            Text("等级未知").tag(Tier?.none)
        }
        .pickerStyle(.menu)
        Divider()
        Button("删除账号…", systemImage: "trash", role: .destructive) { isConfirmingRemoval = true }
            // 正在查的时候删，查完会把这个号的结果又写回去
            .disabled(dashboard.isRefreshing)
    }

    /// 这个号在看板上是第几行
    private var position: Int? {
        dashboard.accounts.accounts.firstIndex { $0.email == account.email }
    }

    /// 拖过来的号放到这一行的位置：从上面拖下来就排在这一行后面，从下面拖上来就排在前面。
    /// 拖进来的不是看板上的号（比如从别的程序拖来一段文字）就不接。
    private func moveHere(_ email: String) -> Bool {
        let accounts = dashboard.accounts.accounts
        guard let from = accounts.firstIndex(where: { $0.email == email }),
              let to = position, from != to else { return false }
        withAnimation(.smooth) {
            dashboard.moveAccounts(fromOffsets: IndexSet(integer: from), toOffset: from < to ? to + 1 : to)
        }
        return true
    }

    /// destination 和拖动时一样：移动之前的表里，插到第几行前面
    private func move(to destination: Int) {
        guard let position else { return }
        withAnimation(.smooth) {
            dashboard.moveAccounts(fromOffsets: IndexSet(integer: position), toOffset: destination)
        }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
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

/// 会员等级的小标签：20x 紫色、5x 青色，一眼分得清；没设时灰色"等级未知"。
struct TierBadge: View {
    let tier: Tier?

    var body: some View {
        Text(QuotaDisplay.tier(tier))
            .font(.callout.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 1)
            .background(color.opacity(0.15), in: Capsule())
    }

    private var color: Color {
        switch tier {
        case .ultra20x: .purple
        case .ultra5x: .teal
        case nil: .secondary
        }
    }
}

/// 一条额度：进度条，下面是剩余和恢复倒计时。列名在表头里，这里不重复。
struct QuotaCell: View {
    /// nil：还没查过，或者页面上没有这一条
    let window: QuotaWindow?
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let window {
                let remaining = QuotaDisplay.remaining(window)
                QuotaBar(fraction: remaining.bar, color: Self.barColor(remaining.style))
                    .frame(maxWidth: DashboardLayout.quotaBarMaxWidth)
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(remaining.label)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Self.textColor(remaining.style))
                        .monospacedDigit()
                        // 数字变化时滚动过渡，不是生硬地跳
                        .contentTransition(.numericText())
                        .animation(.smooth, value: remaining.label)
                    // 周额度还有、但 5 小时额度用完了：注明"暂不适用"，鼠标停留时说明原因。
                    // 提示只加在这里：每格都加 .help 会多出上百个提示区域，可能拖慢滚动
                    if let note = remaining.note {
                        Text(note)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .help(QuotaDisplay.notApplicableReason(window.kind))
                    }
                    if let reset = window.reset {
                        HStack(spacing: 3) {
                            Image(systemName: "clock.arrow.circlepath")
                            Text(QuotaDisplay.countdown(to: reset.date, now: now))
                                .monospacedDigit()
                        }
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .help(Self.resetHelp(reset))
                    }
                }
            } else {
                QuotaBar(fraction: nil, color: .secondary)
                    .frame(maxWidth: DashboardLayout.quotaBarMaxWidth)
                Text("—").foregroundStyle(.secondary)
            }
        }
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

/// 细长的进度条。fraction 为 nil 时只画灰色底。数值变化时平滑过渡。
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
        .animation(.smooth(duration: 0.5), value: fraction)
    }
}
