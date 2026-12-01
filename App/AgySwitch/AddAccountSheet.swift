import AgyCore
import SwiftUI

/// 添加账号：手动输入邮箱。
/// 临时入口：第 5 步的登录流程登录上新邮箱时也会自动加入（DESIGN §8）。
struct AddAccountSheet: View {
    /// 账号表里是不是已经有这个邮箱
    let isAdded: (String) -> Bool
    let add: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    /// 输入框是否有键盘焦点；窗口一打开就把光标放进去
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
            Text("添加账号")
                .font(.headline)
            TextField("邮箱", text: $text, prompt: Text("name@example.com"))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()   // 系统的自动纠正会"改正"邮箱里的单词
                .focused($isFocused)
                .onSubmit(submit)
            status
                .font(.caption)
            Text("要和 Chrome 里这个账号的 profile 登录的邮箱一致：查额度时 Chrome 按邮箱找 profile。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)   // 长文字换行，不截断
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
        .padding(20)
        .frame(width: 420)
        .defaultFocus($isFocused, true)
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
        dismiss()
    }
}
