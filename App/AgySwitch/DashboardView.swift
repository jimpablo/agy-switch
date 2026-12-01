import AgyCore
import SwiftUI

/// 看板：顶部工具栏 + 每个账号一行，按添加顺序（DESIGN §1 "看板界面"）。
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
            .frame(minWidth: 1_160, minHeight: 360)
            .toolbar { toolbar }
            .sheet(isPresented: $isAddingAccount) {
                AddAccountSheet(isAdded: { dashboard.accounts.account(for: $0) != nil }) {
                    dashboard.addAccount(email: $0)
                }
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
            // 窗口出现时确认一次 agy 现在登录的是谁（只看邮箱，约 5 秒）
            .task { await dashboard.checkCurrentAccount() }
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
                List(accounts) { account in
                    AccountRow(account: account, dashboard: dashboard, now: context.date) {
                        accountSwitch = AccountSwitch(target: account.email, dashboard: dashboard,
                                                      environment: switchEnvironment)
                    }
                    // 当前登录的号整行淡淡地高亮
                    .listRowBackground(dashboard.isCurrent(account.email) ? Color.accentColor.opacity(0.08) : nil)
                }
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem {
            refreshAllControl
        }
        ToolbarItem {
            Button("添加账号", systemImage: "plus") { isAddingAccount = true }
                .help("添加账号")
        }
    }

    /// 没在刷新时是"刷新全部"按钮；刷新中显示进度和"取消"。
    @ViewBuilder
    private var refreshAllControl: some View {
        if dashboard.isCheckingCurrent {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("正在确认当前账号…")
                    .foregroundStyle(.secondary)
            }
            .help("问本地 agy 现在登录的是哪个号")
        } else if let progress = dashboard.refreshAllProgress {
            HStack(spacing: 8) {
                ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1)))
                    .frame(width: 80)
                // done 是已经查完的个数，正在查的是下一个
                Text("正在刷新 \(min(progress.done + 1, progress.total))/\(progress.total)")
                    .monospacedDigit()
                Button(isCancelling ? "正在停止…" : "取消") {
                    isCancelling = true
                    dashboard.cancelRefreshAll()
                }
                .disabled(isCancelling)
                .help("查完当前这个号就停下")
            }
        } else {
            Button("刷新全部", systemImage: "arrow.clockwise") {
                isCancelling = false
                Task { await dashboard.refreshAll() }
            }
            .disabled(dashboard.isRefreshing || dashboard.isSwitching || dashboard.accounts.accounts.isEmpty)
            .help("按顺序逐个刷新，两个号之间等 3–5 秒；1 分钟内查过的跳过")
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
