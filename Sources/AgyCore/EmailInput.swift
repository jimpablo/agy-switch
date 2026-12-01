import Foundation

/// 用户手动输入的邮箱：清理和格式检查（添加账号时用）。
public enum EmailInput {
    /// 整理成标准写法：
    /// - 全角转半角：中文输入法下打出的 `＠`、`．` 和全角字母（Unicode 的 NFKC 规范化）；
    /// - 中文句号 `。` 换成 `.`（NFKC 不会转它）；
    /// - 去掉所有空白，转小写。
    public static func clean(_ text: String) -> String {
        text.precomposedStringWithCompatibilityMapping
            .replacingOccurrences(of: "。", with: ".")
            .filter { !$0.isWhitespace }
            .lowercased()
    }

    /// 粗略检查：有且只有一个 @，@ 前面不为空，@ 后面有点、且点不在开头或结尾。
    public static func isValid(_ email: String) -> Bool {
        let parts = email.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty else { return false }
        let domain = parts[1]
        return domain.contains(".") && !domain.hasPrefix(".") && !domain.hasSuffix(".")
            && !email.contains(where: \.isWhitespace)
    }
}
