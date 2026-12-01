import AgyCore
import AppKit
import SwiftUI

/// 切换账号的窗口（DESIGN §8.1）。打开时自动开始；关掉窗口 = 取消，原来的登录不变。
struct SwitchSheet: View {
    let flow: AccountSwitch
    @Environment(\.dismiss) private var dismiss
    /// 用户粘贴的授权码：只在内存里，交给 agy 后立刻清空（DESIGN §2）
    @State private var code = ""
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("切换到 \(flow.target)")
                .font(.title3.weight(.semibold))
            stepContent
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack {
                Spacer()
                buttons
            }
        }
        .padding(20)
        .frame(width: 500)
        .task { await flow.start() }
        // 不管怎么关掉的，都交还"切换中"的锁、结束 agy 进程（已经结束的话什么也不做）
        .onDisappear { Task { await flow.cancel() } }
    }

    // MARK: - 每一步显示什么

    @ViewBuilder
    private var stepContent: some View {
        switch flow.step {
        case .checking, .starting:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在准备登录…")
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
            Label("正在刷新额度。等刷新结束（或取消）后再切换。", systemImage: "clock")
        case .waitingForCode:
            waitingForCode
        case .submitting:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在登录…")
            }
        case .succeeded(let email):
            if flow.loggedInOtherAccount {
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

    private var waitingForCode: some View {
        VStack(alignment: .leading, spacing: 12) {
            instruction(1, "在这个账号的 Chrome 里打开登录页：")
            HStack {
                Button("在 Chrome 里打开") { Task { await flow.openInChrome() } }
                    .buttonStyle(.borderedProminent)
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
        }
    }

    // MARK: - 底部按钮

    @ViewBuilder
    private var buttons: some View {
        switch flow.step {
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
        case .submitting:
            // 授权码已经交给 agy，等它给出结果
            Button("取消") {}
                .disabled(true)
        case .checking, .starting, .waitingForCode:
            Button("取消") { dismiss() }
                .keyboardShortcut(.cancelAction)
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
