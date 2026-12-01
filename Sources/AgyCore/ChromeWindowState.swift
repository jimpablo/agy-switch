import Foundation

// 把 cua-driver `get_window_state`（tree_format: "elements"）的结果分成两部分：
// 标签栏（用来认出并关闭我们自己开的标签页）和网页内容区（交给 QuotaPageParser）。
//
// 为什么靠 parent_index 判断内容区（DESIGN §10 "读取方式定稿"）：
// depth 和 markdown 缩进都会省略中间容器，不代表真实层级，曾经把标签栏混进内容区。
// parent_index 是每个元素真实的上级，顺着它往上走能到 AXWebArea，才是网页里的元素。

/// get_window_state 返回的一个元素。只解码用得到的字段，其余字段（frame、actions……）忽略。
struct AXElement: Sendable, Equatable {
    /// element_index：在列表中的位置
    let index: Int
    /// parent_index：上级元素的编号；窗口、菜单栏这类顶层元素没有
    let parent: Int?
    let role: String
    let subrole: String?
    let title: String?
    let label: String?
    /// 只保留文字类型的值；数字等其他类型当作没有
    let value: String?
    let description: String?
    let isSelected: Bool
    /// element_token：点击时用，只在下一次读取之前有效
    let token: String?

    init(index: Int, parent: Int? = nil, role: String, subrole: String? = nil,
         title: String? = nil, label: String? = nil, value: String? = nil, description: String? = nil,
         isSelected: Bool = false, token: String? = nil) {
        self.index = index
        self.parent = parent
        self.role = role
        self.subrole = subrole
        self.title = title
        self.label = label
        self.value = value
        self.description = description
        self.isSelected = isSelected
        self.token = token
    }

    /// 元素显示的文字：AXStaticText 的文字在 value，标题、按钮、链接的文字在 title。
    var text: String {
        [value, title, label, description].lazy.compactMap { $0 }.first { !$0.isEmpty } ?? ""
    }
}

// 解码写在 extension 里：这样上面手写的 init 和下面的 init(from:) 互不影响。
extension AXElement: Decodable {
    private enum CodingKeys: String, CodingKey {
        case index = "element_index"
        case parent = "parent_index"
        case role, subrole, title, label, value, description, selected
        case token = "element_token"
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        index = try container.decode(Int.self, forKey: .index)
        parent = try container.decodeIfPresent(Int.self, forKey: .parent)
        role = try container.decode(String.self, forKey: .role)
        subrole = try container.decodeIfPresent(String.self, forKey: .subrole)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        label = try container.decodeIfPresent(String.self, forKey: .label)
        // value 可能是文字、数字或布尔值（例如进度条的 0.56）。try?：不是文字就当作没有，而不是让整次解码失败。
        value = try? container.decode(String.self, forKey: .value)
        description = try container.decodeIfPresent(String.self, forKey: .description)
        isSelected = try container.decodeIfPresent(Bool.self, forKey: .selected) ?? false
        token = try container.decodeIfPresent(String.self, forKey: .token)
    }
}

/// get_window_state 的返回值里我们用到的部分。
struct WindowStateResponse: Decodable, Sendable {
    let elements: [AXElement]
}

enum ChromeWindowError: Error, Equatable, Sendable {
    /// "网页内容区"里出现了浏览器自己的界面（标签页、菜单栏）：范围判断出错，结果不能用。
    case browserUIInWebArea
}

/// 一次读取到的 Chrome 窗口：标签栏 + 当前标签页的网页内容区。
struct ChromeWindowState: Sendable, Equatable {
    struct Tab: Sendable, Equatable {
        /// 标签页标题，已去掉 " - Memory usage - …" 后缀
        let title: String
        /// 是否是窗口里当前显示的标签页
        let isSelected: Bool
        /// 这个标签页自己的 "Close" 按钮；没有时为 nil
        let closeButtonToken: String?
    }

    let tabs: [Tab]
    /// 网页内容区的元素；窗口里还没有网页内容区时为 nil
    let webArea: [PageElement]?

    /// 防漏检查：这些角色只属于浏览器界面，绝不应该出现在网页内容区里。
    /// （AXMenuItem 不在其中：网页自己的下拉菜单也用这个角色。）
    static let browserUIRoles: Set<String> = ["AXRadioButton", "AXMenuBar", "AXMenuBarItem", "AXTabGroup"]

    init(tabs: [Tab], webArea: [PageElement]?) {
        self.tabs = tabs
        self.webArea = webArea
    }

    init(elements: [AXElement]) throws {
        let tabs = elements
            .filter { $0.role == "AXRadioButton" && $0.subrole == "AXTabButton" }
            .map { tab in
                // 关闭按钮：上级正好是这个标签页的 "Close" 按钮
                let close = elements.first { $0.parent == tab.index && $0.role == "AXButton" && $0.text == "Close" }
                // 标签页的 value 是 "0" / "1"（是否选中），标题要从 title 取，不能用 text
                return Tab(title: Self.tabTitle(tab.title ?? tab.label ?? ""),
                           isSelected: tab.isSelected,
                           closeButtonToken: close?.token)
            }
        self.init(tabs: tabs, webArea: try Self.webArea(in: elements))
    }

    /// "Antigravity - Memory usage - 271 MB" → "Antigravity"。
    /// Chrome 会在标签页标题后面附上内存占用，这个数字随时在变，比较标题前要去掉。
    static func tabTitle(_ raw: String) -> String {
        guard let suffix = raw.range(of: " - Memory usage") else { return raw }
        return String(raw[..<suffix.lowerBound])
    }

    private static func webArea(in elements: [AXElement]) throws -> [PageElement]? {
        guard let area = elements.first(where: { $0.role == "AXWebArea" }) else { return nil }

        // 按编号查元素。uniquingKeysWith：万一编号重复，保留第一个（正常不会发生）。
        let byIndex = Dictionary(elements.map { ($0.index, $0) }, uniquingKeysWith: { first, _ in first })

        /// 顺着 parent_index 往上走，能不能走到内容区。
        /// 最多走 elements.count 步：防止数据异常（上级链成环）时死循环。
        func isInsideWebArea(_ element: AXElement) -> Bool {
            var parent = element.parent
            var steps = 0
            while let current = parent, steps < elements.count {
                if current == area.index { return true }
                parent = byIndex[current]?.parent
                steps += 1
            }
            return false
        }

        var result: [PageElement] = []
        for element in elements where isInsideWebArea(element) {
            if browserUIRoles.contains(element.role) {
                throw ChromeWindowError.browserUIInWebArea
            }
            // 标题、链接下面的 AXStaticText 是上级自己的文字，重复了，跳过
            if element.role == "AXStaticText",
               let parentRole = element.parent.flatMap({ byIndex[$0]?.role }),
               parentRole == "AXHeading" || parentRole == "AXLink" {
                continue
            }
            result.append(PageElement(role: element.role, text: element.text))
        }
        return result
    }
}
