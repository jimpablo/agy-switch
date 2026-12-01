import Testing
@testable import AgyCore

// 添加账号时输入的邮箱：清理和格式检查。

/// 中文输入法下打出来的全角字符、句号，以及多余的空白和大写，都整理成标准写法。
private let cleanCases: [(String, String)] = [
    (" Alice@Example.com\n", "alice@example.com"),
    ("alice＠example。com", "alice@example.com"),     // 拼音输入法：全角 @、中文句号
    ("ａｌｉｃｅ@example．com", "alice@example.com"),   // 全角字母、全角点
    ("alice @ example.com", "alice@example.com"),     // 中间的空格
]

@Test(arguments: cleanCases)
func cleansTypedEmail(typed: String, cleaned: String) {
    #expect(EmailInput.clean(typed) == cleaned)
}

private let formatCases: [(String, Bool)] = [
    ("alice@example.com", true),
    ("alice.smith@mail.example.com", true),
    ("", false),
    ("alice", false),
    ("alice@example", false),        // @ 后面没有点
    ("@example.com", false),         // @ 前面是空的
    ("alice@@example.com", false),
    ("alice@.com", false),
    ("alice@example.", false),
]

@Test(arguments: formatCases)
func checksEmailFormat(email: String, valid: Bool) {
    #expect(EmailInput.isValid(email) == valid)
}
