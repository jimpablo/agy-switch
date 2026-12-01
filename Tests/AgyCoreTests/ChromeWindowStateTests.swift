import Foundation
import Testing
@testable import AgyCore

// ChromeWindowState 的测试：把 cua-driver get_window_state（elements 格式）的结果，
// 分成"标签栏"和"网页内容区"两部分。
// 样例 chrome-window-elements.json 是手写的，但键名和结构照实测格式（DESIGN §10 "读取方式定稿"）。

private func loadWindow() throws -> ChromeWindowState {
    let url = try #require(Bundle.module.url(forResource: "chrome-window-elements", withExtension: "json",
                                             subdirectory: "Fixtures"))
    let response = try JSONDecoder().decode(WindowStateResponse.self, from: Data(contentsOf: url))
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

/// 防漏检查：如果"内容区"里出现了浏览器自己的界面元素，说明判断范围出了错，
/// 整个结果都不能用——宁可失败，也不能把其他标签页的标题当成页面内容。
@Test func browserUIInsideWebAreaIsRejected() {
    #expect(throws: ChromeWindowError.browserUIInWebArea) {
        try ChromeWindowState(elements: [
            AXElement(index: 0, role: "AXWindow"),
            AXElement(index: 1, parent: 0, role: "AXWebArea"),
            AXElement(index: 2, parent: 1, role: "AXRadioButton", title: "Some other tab"),
        ])
    }
}

/// 元素文字：优先 value（必须是文字），然后 title、label、description。
@Test func elementTextFallsBackInOrder() {
    #expect(AXElement(index: 0, role: "AXStaticText", title: "t", value: "v").text == "v")
    #expect(AXElement(index: 0, role: "AXButton", title: "t", label: "l").text == "t")
    #expect(AXElement(index: 0, role: "AXButton", label: "l", description: "d").text == "l")
    #expect(AXElement(index: 0, role: "AXButton", description: "d").text == "d")
    #expect(AXElement(index: 0, role: "AXImage").text == "")
}
