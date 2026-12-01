import Foundation
import Testing
@testable import AgyCore

// ChromeWindowState 的测试：把 cua-driver get_window_state（elements 格式）的结果，
// 分成"标签栏"和"网页内容区"两部分。
// 样例 chrome-window-elements.json 是手写的，但键名和结构照实测格式（DESIGN §10 "读取方式定稿"）。

private func loadWindow() throws -> ChromeWindowState {
    let response = try JSONDecoder().decode(WindowStateResponse.self,
                                            from: Data(contentsOf: fixtureURL("chrome-window-elements")))
    return try ChromeWindowState(elements: response.elements)
}

/// 只有顺着 parent_index 能走到 AXWebArea 的元素才算网页内容；
/// 标题、链接下面重复的文字被跳过；地址栏、标签栏、菜单栏都不在里面。
@Test func webAreaFollowsParentChain() throws {
    let window = try loadWindow()

    #expect(window.webArea == [
        PageElement(role: "AXButton", text: "Close"),
        PageElement(role: "AXHeading", text: "Settings"),
        PageElement(role: "AXButton", text: "Alice Example Alice Example alice@example.com"),
        PageElement(role: "AXHeading", text: "Models & Usage Refresh quota and credits data"),
        PageElement(role: "AXButton", text: "Refresh quota and credits data"),
        PageElement(role: "AXStaticText", text: "Your plan:"),
        PageElement(role: "AXLink", text: "Upgrade"),
        PageElement(role: "AXStaticText", text: "Weekly Limit Remaining"),
        // value 是数字，不是文字：当作没有文字
        PageElement(role: "AXLevelIndicator", text: ""),
        PageElement(role: "AXStaticText", text: "56%"),
    ])
}

/// 标签页：标题去掉内存后缀；关闭按钮是挂在标签页下面的那个 "Close"，
/// 不是网页里的 "Close"（element 5）。
@Test func tabsComeWithTheirOwnCloseButtons() throws {
    let window = try loadWindow()

    #expect(window.tabs == [
        ChromeWindowState.Tab(title: "Inbox (3)", isSelected: false, closeButtonToken: "s00000590:19"),
        ChromeWindowState.Tab(title: "Antigravity", isSelected: true, closeButtonToken: "s00000590:21"),
    ])
}

@Test func tabWithoutCloseButtonHasNoToken() throws {
    let window = try ChromeWindowState(elements: [
        AXElement(index: 0, role: "AXWindow"),
        AXElement(index: 1, parent: 0, role: "AXRadioButton", subrole: "AXTabButton", title: "Pinned"),
    ])
    #expect(window.tabs == [ChromeWindowState.Tab(title: "Pinned", isSelected: false, closeButtonToken: nil)])
    #expect(window.webArea == nil)   // 页面还没加载出内容区
}

/// 防漏检查：两种独立的判断必须一致——顺着 parent_index 算进内容区的元素，
/// cua-driver 自己的 in_web_content 标记也必须是 true。对不上说明范围判断出了错，
/// 整个结果都不能用：宁可失败，也不能把其他标签页的标题当成页面内容。
@Test func webAreaMustAgreeWithCuaDriverFlag() {
    #expect(throws: ChromeWindowError.webAreaMismatch) {
        try ChromeWindowState(elements: [
            AXElement(index: 0, role: "AXWindow"),
            AXElement(index: 1, parent: 0, role: "AXWebArea", isInWebContent: true),
            AXElement(index: 2, parent: 1, role: "AXStaticText", value: "Some other tab", isInWebContent: false),
        ])
    }
}

/// 网页自己的单选框、选项卡也用 AXRadioButton 这个角色，不能因为角色就拒绝。
/// （2026-11-30 实测：按角色检查时，用户另一个窗口里的网页触发了误报。）
@Test func pageRadioButtonsAreFine() throws {
    let window = try ChromeWindowState(elements: [
        AXElement(index: 0, role: "AXWindow"),
        AXElement(index: 1, parent: 0, role: "AXWebArea", isInWebContent: true),
        AXElement(index: 2, parent: 1, role: "AXRadioButton", subrole: "AXTabButton", title: "Monthly",
                  isInWebContent: true),
    ])
    #expect(window.webArea == [PageElement(role: "AXRadioButton", text: "Monthly")])
    #expect(window.tabs.isEmpty)   // 网页里的选项卡不是浏览器的标签页
}

/// 元素文字：优先 value（必须是文字），然后 title、label、description。
@Test func elementTextFallsBackInOrder() {
    #expect(AXElement(index: 0, role: "AXStaticText", title: "t", value: "v").text == "v")
    #expect(AXElement(index: 0, role: "AXButton", title: "t", label: "l").text == "t")
    #expect(AXElement(index: 0, role: "AXButton", label: "l", description: "d").text == "l")
    #expect(AXElement(index: 0, role: "AXButton", description: "d").text == "d")
    #expect(AXElement(index: 0, role: "AXImage").text == "")
}
