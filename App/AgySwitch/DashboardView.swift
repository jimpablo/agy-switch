import AgyCore
import AppKit
import SwiftUI

/// 看板：顶部工具栏 + 表头 + 每个账号一行，按用户排好的顺序（可以拖动调整，DESIGN §7）。
/// 这里只负责显示；刷新和切换的规则都在 AgyCore 里。
struct DashboardView: View {
    let dashboard: Dashboard
    let switchEnvironment: SwitchEnvironment
    @State private var isAddingAccount = false
    @State private var isCancelling = false
    /// 正在进行的切换；不为 nil 时显示切换窗口
    @State private var accountSwitch: AccountSwitch?

    var body: some View {
        content
            .frame(minWidth: 1_200, minHeight: 360)
            .toolbar { toolbar }
            .sheet(isPresented: $isAddingAccount) {
                AddAccountSheet(dashboard: dashboard, environment: switchEnvironment)
            }
            .sheet(item: $accountSwitch) { accountSwitch in
                SwitchSheet(flow: accountSwitch)
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 0) {
                    if let message = dashboard.currentCheckError {
                        banner(message, color: .orange)
                    }
                    if let error = dashboard.storageError {
                        banner(error, color: .red)
                    }
                }
            }
            // 窗口出现时确认一次 agy 现在登录的是谁（只看邮箱，约 1 秒）
            .task { await dashboard.checkCurrentAccount() }
            // 回到 App 时再确认一次：用户可能刚在终端或 Antigravity.app 里换了号（30 秒内确认过就跳过）
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                Task { await dashboard.recheckCurrentAccount() }
            }
    }

    private func banner(_ text: String, color: Color) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .foregroundStyle(color)
            .padding(8)
            .frame(maxWidth: .infinity)
            .background(.bar)
    }

    @ViewBuilder
    private var content: some View {
        let accounts = dashboard.accounts.accounts
        if accounts.isEmpty {
            ContentUnavailableView {
                Label("还没有账号", systemImage: "person.crop.circle.badge.plus")
            } description: {
                Text("点工具栏上的 + 添加第一个账号。")
            }
        } else {
            // TimelineView：每 30 秒用新的时间重画一次，倒计时和"X 分钟前"会自己走
            TimelineView(.periodic(from: .now, by: 30)) { context in
                VStack(spacing: 0) {
                    // 列名只在表头写一次。表头放在滚动区外面，自然固定在上面
                    DashboardHeader(dashboard: dashboard, now: context.date)
                        .padding(.horizontal, Self.sideInset)
                    Divider()
                    // ScrollViewReader：新加的号在最下面，加完自动滚过去
                    ScrollViewReader { proxy in
                        // 触控板滑动要顺：
                        // - 不用 List：它在 macOS 上边滚边复用、重画行，行里内容多时会卡；
                        // - 也不用 LazyVStack + 固定表头：滚动的每一帧都要重新算哪些行可见、表头放哪，用户试过更卡；
                        // - 用普通 VStack：二十几行一次画好，滚动时只是移动画面，SwiftUI 不用做任何事。
                        ScrollView {
                            VStack(spacing: 0) {
                                ForEach(accounts) { account in
                                    AccountRow(account: account, dashboard: dashboard, now: context.date) {
                                        accountSwitch = AccountSwitch(target: account.email, dashboard: dashboard,
                                                                      environment: switchEnvironment)
                                    }
                                    .padding(.horizontal, Self.sideInset)
                                    .background(rowBackground(for: account))
                                    .id(account.id)
                                    Divider()
                                        .padding(.horizontal, Self.sideInset)
                                }
                            }
                        }
                        .onChange(of: accounts.count) { oldCount, newCount in
                            guard newCount > oldCount, let last = accounts.last else { return }
                            withAnimation(.smooth) { proxy.scrollTo(last.id, anchor: .bottom) }
                        }
                    }
                }
            }
        }
    }

    /// 每一行的底色：
    /// - 正在查的那一行淡黄色：刷新全部时一眼看出查到哪了；
    /// - 当前登录的号淡蓝色。正在查当前号时，黄色优先。
    private func rowBackground(for account: Account) -> Color {
        if dashboard.status(of: account.email) == .refreshing {
            return Color.yellow.opacity(0.18)
        }
        return dashboard.isCurrent(account.email) ? Color.accentColor.opacity(0.08) : .clear
    }

    /// 行和表头左右留的边距
    private static let sideInset: CGFloat = 16

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if let status = toolbarStatus {
            ToolbarItem {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(status.text)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                .help(status.help)
            }
            .sharedBackgroundVisibility(.hidden)   // 只是状态文字，不要按钮那样的玻璃底
        }
        ToolbarItem {
            refreshAllButton
        }
        ToolbarItem {
            Button("添加账号", systemImage: "plus") { isAddingAccount = true }
                .keyboardShortcut("n", modifiers: .command)
                .help("添加账号：登录添加（会切换登录，用 CLI 查额度），或手动添加（不切换，用网页查额度）（⌘N）")
        }
    }

    /// 工具栏左边的状态文字；没事做时为 nil
    private var toolbarStatus: (text: String, help: String)? {
        if dashboard.isCheckingCurrent {
            return ("正在确认当前账号…", "问本地 agy 现在登录的是哪个号")
        }
        if let progress = dashboard.refreshAllProgress {
            if isCancelling {
                return ("正在停止…", "查完当前这个号就停下")
            }
            // done 是已经查完的个数，正在查的是下一个
            return ("正在刷新 \(min(progress.done + 1, progress.total))/\(progress.total)",
                    "按看板顺序逐个刷新，两个号之间等 3–5 秒")
        }
        return nil
    }

    /// 平时是"刷新全部"；刷新全部进行中换成"停止"
    @ViewBuilder
    private var refreshAllButton: some View {
        if dashboard.refreshAllProgress != nil {
            Button("停止刷新", systemImage: "stop.fill") {
                isCancelling = true
                dashboard.cancelRefreshAll()
            }
            .disabled(isCancelling)
            .keyboardShortcut(".", modifiers: .command)
            .help("停止刷新全部：查完当前这个号就停下（⌘.）")
        } else {
            Button("刷新全部", systemImage: "arrow.clockwise") {
                isCancelling = false
                Task { await dashboard.refreshAll() }
            }
            .disabled(dashboard.isRefreshing || dashboard.isSwitching || dashboard.accounts.accounts.isEmpty)
            .keyboardShortcut("r", modifiers: .command)
            .help("按看板顺序逐个刷新，两个号之间等 3–5 秒；1 分钟内查过的跳过（⌘R）")
        }
    }
}

// sheet(item:) 要求类型是 Identifiable。class 默认用对象本身的身份当 id
extension AccountSwitch: @retroactive Identifiable {}

#if DEBUG
#Preview {
    DashboardView(dashboard: SampleData.dashboard(), switchEnvironment: SampleData.switchEnvironment)
}
#endif
