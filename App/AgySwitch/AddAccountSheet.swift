import AgyCore
import SwiftUI

/// 添加账号（工具栏的 +）。两种方法，二选一，加好后都马上查一次额度（DESIGN §8.1）：
/// - 登录添加（默认）：用这个号登录一次，邮箱由 agy 识别，不用手输；agy 和 Antigravity 会改为登录这个号，
///   所以它成了当前账号，用 agy CLI 查额度。登录链接在哪个浏览器打开都行，不需要事先准备 Chrome profile。
/// - 手动添加：只加进看板，不改变当前登录，用网页查额度。
///   网页查询按邮箱找 Chrome profile，所以 Chrome 里要有一个登录了这个号的 profile。
struct AddAccountSheet: View {
    enum Method: Hashable {
        case login
        case manual
    }

    private let dashboard: Dashboard
    /// 登录添加用的流程：不指定目标账号，登录上哪个号就加哪个
    @State private var flow: AccountSwitch
    @State private var method: Method = .login
    @Environment(\.dismiss) private var dismiss

    init(dashboard: Dashboard, environment: SwitchEnvironment) {
        self.dashboard = dashboard
        _flow = State(initialValue: AccountSwitch(target: nil, dashboard: dashboard, environment: environment))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("添加账号")
                .font(.title3.weight(.semibold))
            Picker("添加方式", selection: $method) {
                Text("登录添加 · CLI 查额度").tag(Method.login)
                Text("手动添加 · 网页查额度").tag(Method.manual)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .disabled(loginIsFinishing)
            Text(methodDescription)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)   // 长文字换行，不截断
            switch method {
            case .login:
                LoginFlowView(flow: flow)
                HStack {
                    Spacer()
                    LoginFlowButtons(flow: flow)
                }
            case .manual:
                ManualEmailForm(isAdded: { dashboard.accounts.account(for: $0) != nil }) { email in
                    dashboard.addAccount(email: email)
                    // 马上查一次额度（不是当前登录的号，所以走网页）。窗口关掉后它在后台继续，进度显示在这一行上
                    Task { await dashboard.refresh(email) }
                    dismiss()
                }
            }
        }
        .padding(20)
        .frame(width: 500)
        // 选到"登录添加"才启动 agy 登录；切到"手动输入"就关掉它（切回来会重新拿一个新链接）
        .task(id: method) {
            switch method {
            case .login: await flow.start()
            case .manual: await flow.cancel()
            }
        }
        // 不管怎么关掉的，都交还"切换中"的锁、结束 agy 进程（已经结束的话什么也不做）
        .onDisappear { Task { await flow.cancel() } }
    }

    /// 分段选择下面的说明：两种方法的区别
    private var methodDescription: String {
        switch method {
        case .login:
            "用这个号登录一次：agy 和 Antigravity 会改为登录这个号，邮箱自动识别。登录链接在任何浏览器里打开都行。加好后用 agy CLI 查一次额度。"
        case .manual:
            "不改变 agy 当前登录的号，只加进看板。加好后用网页查一次额度：Chrome 会按邮箱找 profile，所以 Chrome 里要有一个登录了这个号的 profile。"
        }
    }

    /// 授权码已经交给 agy、或者已经登录成功：这时不能再换方法
    private var loginIsFinishing: Bool {
        switch flow.step {
        case .submitting, .succeeded: true
        default: false
        }
    }
}

/// 手动输入邮箱。
private struct ManualEmailForm: View {
    /// 账号表里是不是已经有这个邮箱
    let isAdded: (String) -> Bool
    let add: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    /// 输入框是否有键盘焦点；一切到这里就把光标放进去
    @FocusState private var isFocused: Bool

    /// 整理后的邮箱：中文输入法打出的全角字符会转成半角（见 EmailInput）
    private var email: String { EmailInput.clean(text) }

    /// 不能添加的原因；没输入时不提示
    private var problem: String? {
        if email.isEmpty { return nil }
        if !EmailInput.isValid(email) { return "格式不对，例如 name@example.com" }
        if isAdded(email) { return "这个号已经在看板里了" }
        return nil
    }

    private var canAdd: Bool { !email.isEmpty && problem == nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("邮箱", text: $text, prompt: Text("name@example.com"))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()   // 系统的自动纠正会"改正"邮箱里的单词
                .focused($isFocused)
                .onSubmit(submit)
            status
                .font(.caption)
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("添加", action: submit)
                    .keyboardShortcut(.defaultAction)   // 蓝色的默认按钮，回车就是它
                    .disabled(!canAdd)
            }
            .padding(.top, 6)
        }
        .onAppear { isFocused = true }
    }

    /// 输入框下面的一行：不能添加的原因，或者最终会存成什么
    @ViewBuilder
    private var status: some View {
        if let problem {
            Label(problem, systemImage: "exclamationmark.circle")
                .foregroundStyle(.red)
        } else if canAdd {
            Label("将添加：\(email)", systemImage: "checkmark.circle")
                .foregroundStyle(.secondary)
        } else {
            // 占住一行的高度，免得输入时窗口跳动
            Text(" ")
        }
    }

    private func submit() {
        guard canAdd else { return }
        add(email)
    }
}
