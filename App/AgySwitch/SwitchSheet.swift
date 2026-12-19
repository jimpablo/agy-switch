import AgyCore
import AppKit
import SwiftUI

/// 切换账号的窗口（DESIGN §8.1）。用户点"开始登录"才开始（接着会把 Chrome 切到前台）；关掉窗口 = 取消，原来的登录不变。
struct SwitchSheet: View {
    let flow: AccountSwitch

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(flow.target.map { "切换到 \($0)" } ?? "添加账号")
                .font(.title3.weight(.semibold))
            LoginFlowView(flow: flow)
            HStack {
                Spacer()
                LoginFlowButtons(flow: flow)
            }
        }
        .padding(20)
        .frame(width: 500)
        // 不管怎么关掉的，都交还"切换中"的锁、结束 agy 进程（已经结束的话什么也不做）
        .onDisappear { Task { await flow.cancel() } }
    }
}

/// 登录流程每一步显示的内容。切换账号和添加账号（AddAccountSheet）共用。
struct LoginFlowView: View {
    let flow: AccountSwitch
    /// 用户粘贴的授权码：只在内存里，交给 agy 后立刻清空（DESIGN §2）
    @State private var code = ""
    @State private var copied = false

    var body: some View {
        stepContent
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - 每一步显示什么

    @ViewBuilder
    private var stepContent: some View {
        switch flow.step {
        case .ready:
            VStack(alignment: .leading, spacing: 10) {
                Text(flow.isAdding
                     ? "点“开始登录”后，这里会给出 Google 登录链接。复制它，粘贴到要添加的那个号的 Chrome profile 里打开。"
                     : "点“开始登录”后，会在这个号的 Chrome profile 里打开 Google 登录页（在最前面）。")
                    .fixedSize(horizontal: false, vertical: true)
                Toggle("登录前先退出当前登录（agy logout）", isOn: Bindable(flow).logoutFirst)
                if flow.logoutFirst {
                    Text("会先清除本机当前登录，再开始新登录；如果中途取消，会保持未登录状态。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        case .checking, .starting:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在准备登录…")
            }
        case .loggingOut:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在退出当前登录…")
            }
        case .appsRunning(let names):
            Label {
                VStack(alignment: .leading, spacing: 4) {
                    Text("请先退出：\(names.joined(separator: "、"))")
                    Text("它们和本工具共用一份登录。开着的话，可能继续用旧账号，甚至把旧账号的登录写回去。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
        case .busy:
            Label("正在刷新额度。等刷新结束（或取消）后再\(flow.isAdding ? "添加" : "切换")。", systemImage: "clock")
        case .waitingForCode:
            waitingForCode
        case .submitting:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在登录…")
            }
        case .succeeded(let email):
            if flow.isAdding {
                VStack(alignment: .leading, spacing: 8) {
                    Label(flow.addedNewAccount
                          ? "已添加 \(email)。agy 和 Antigravity 现在登录的是这个号。"
                          : "\(email) 本来就在看板里，没有重复添加。agy 和 Antigravity 现在登录的是这个号。",
                          systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    addedQuotaStatus
                        .font(.caption)
                }
            } else if flow.loggedInOtherAccount {
                Label("登录的不是目标账号：现在登录的是 \(email)。", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            } else {
                Label("已切换到 \(email)。agy 和 Antigravity 下次启动时用的就是这个号。",
                      systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            }
        case .failed(let message):
            Label(message, systemImage: "xmark.octagon.fill")
                .foregroundStyle(.red)
                .textSelection(.enabled)
        }
    }

    /// 登录添加成功后，用 agy CLI 查额度的进度
    @ViewBuilder
    private var addedQuotaStatus: some View {
        if flow.isQueryingQuota {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在用 agy CLI 查额度（约 4 秒）。可以先点“完成”，查询会在后台继续。")
            }
        } else if flow.quotaOutcome == .fetched {
            Label("额度已查到，在看板里。", systemImage: "terminal")
                .foregroundStyle(.secondary)
        } else if flow.quotaOutcome == .failed {
            Label("没查到额度，可以在看板里点这一行的刷新重试。", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        }
    }

    private var waitingForCode: some View {
        VStack(alignment: .leading, spacing: 12) {
            if flow.isAdding {
                // 添加账号：还不知道是哪个号，没法按邮箱找 profile，让用户自己粘贴到那个号的 profile 里
                instruction(1, "复制登录链接，粘贴到要添加的那个号的 Chrome profile 里打开：")
                Button(copied ? "已复制" : "复制链接", action: copyLink)
                    .padding(.leading, 24)
                instruction(2, "确认页面上是要添加的账号，点“允许”，再在跳转后的页面点“复制授权码”。")
            } else {
                instruction(1, "已经在这个号的 Chrome 里打开了登录页。没看到的话：")
                HStack {
                    Button("重新打开") { Task { await flow.openInChrome() } }
                        .help("在这个号的 Chrome profile 里再打开一次登录页")
                    Button(copied ? "已复制" : "复制链接", action: copyLink)
                        .help("Chrome 打不开时，复制链接，粘贴到这个账号的 Chrome 里")
                }
                .padding(.leading, 24)
                if let error = flow.openError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .padding(.leading, 24)
                }
                instruction(2, "确认页面上是这个账号，点“允许”，再在跳转后的页面点“复制授权码”。")
            }
            instruction(3, "把授权码粘贴到这里：")
            HStack {
                // SecureField：输入的内容不显示在屏幕上
                SecureField("授权码", text: $code)
                    .onSubmit(submit)
                Button("登录", action: submit)
                    .disabled(code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.leading, 24)
        }
    }

    private func instruction(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(number)")
                .font(.caption.weight(.bold))
                .frame(width: 16, height: 16)
                .background(.quaternary, in: Circle())
            Text(text)
                .fixedSize(horizontal: false, vertical: true)   // 长文字换行，不截断
        }
    }

    // MARK: - 操作

    private func copyLink() {
        guard case .waitingForCode(let url) = flow.step else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
        copied = true
    }

    private func submit() {
        let code = self.code
        self.code = ""   // 交出去就清空
        Task { await flow.submit(code: code) }
    }
}

/// 登录流程底部的按钮（取消 / 重试 / 完成……）。切换账号和添加账号共用。
struct LoginFlowButtons: View {
    let flow: AccountSwitch
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        switch flow.step {
        case .ready:
            Button("取消") { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button("开始登录") { Task { await flow.start() } }
                .keyboardShortcut(.defaultAction)
                .help(flow.isAdding ? "启动 agy 登录，给出 Google 登录链接" : "启动 agy 登录，在这个号的 Chrome 里打开 Google 登录页")
        case .succeeded:
            Button("完成") { dismiss() }
                .keyboardShortcut(.defaultAction)
        case .appsRunning:
            Button("取消") { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button("重新检测") { Task { await flow.start() } }
                .keyboardShortcut(.defaultAction)
        case .busy, .failed:
            Button("取消") { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button("重试") { Task { await flow.start() } }
                .keyboardShortcut(.defaultAction)
        case .loggingOut, .submitting:
            // 正在退出登录或授权码已经交给 agy，等它给出结果
            Button("取消") {}
                .disabled(true)
        case .checking, .starting, .waitingForCode:
            Button("取消") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
    }
}

/// 单独的退出当前登录窗口（DESIGN §8.4）：调用官方 `agy logout` 清除本机保存的凭据。
struct LogoutSheet: View {
    let flow: AccountLogout
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("退出当前登录")
                .font(.title3.weight(.semibold))
            stepContent
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack {
                Spacer()
                buttons
            }
        }
        .padding(20)
        .frame(width: 480)
        .onDisappear { flow.cancel() }
    }

    @ViewBuilder
    private var stepContent: some View {
        switch flow.step {
        case .ready:
            Text(flow.currentEmail.map {
                "将运行官方 agy logout，退出当前账号（\($0)）并清除本机保存的登录凭据。agy 和 Antigravity 下次启动时需要重新登录。"
            } ?? "将运行官方 agy logout，清除本机保存的 agy 和 Antigravity 登录凭据。下次启动时需要重新登录。")
                .fixedSize(horizontal: false, vertical: true)
        case .checking:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在检查运行中的程序…")
            }
        case .appsRunning(let names):
            Label {
                VStack(alignment: .leading, spacing: 4) {
                    Text("请先退出：\(names.joined(separator: "、"))")
                    Text("它们和本工具共用一份登录。开着的话，可能继续沿用旧会话，甚至把旧登录写回去。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
        case .busy:
            Label("正在刷新额度或切换账号。等操作结束后再退出登录。", systemImage: "clock")
        case .loggingOut:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在退出登录…")
            }
        case .succeeded:
            Label("已退出当前登录。本机保存的 agy 和 Antigravity 登录凭据已清除。",
                  systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .failed(let message):
            Label(message, systemImage: "xmark.octagon.fill")
                .foregroundStyle(.red)
                .textSelection(.enabled)
        }
    }

    @ViewBuilder
    private var buttons: some View {
        switch flow.step {
        case .ready:
            Button("取消") { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button("退出登录", role: .destructive) { Task { await flow.start() } }
                .buttonStyle(.borderedProminent)
                .tint(.red)
        case .checking:
            Button("取消") { dismiss() }
                .keyboardShortcut(.cancelAction)
        case .appsRunning:
            Button("取消") { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button("重新检测") { Task { await flow.start() } }
                .keyboardShortcut(.defaultAction)
        case .busy, .failed:
            Button("取消") { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button("重试") { Task { await flow.start() } }
                .keyboardShortcut(.defaultAction)
        case .loggingOut:
            Button("取消") {}
                .disabled(true)
        case .succeeded:
            Button("完成") { dismiss() }
                .keyboardShortcut(.defaultAction)
        }
    }
}
