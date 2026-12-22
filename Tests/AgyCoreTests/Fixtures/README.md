# 测试样例（fixtures）

额度页（`https://antigravity.google.com/remote?settingsOpen=true&settingsScreen=Usage`，
2026-12-21 改版前是 `settingsScreen=Models`）网页内容区的读取结果，用作 `QuotaPageParser` 的输入。

## 格式

JSON 数组。每一项是网页内容区（AXWebArea）里的一个元素，保持页面上的先后顺序：

```json
{ "role": "AXStaticText", "text": "Weekly Limit Remaining" }
```

- 采集时用的是 `cua-driver call get_window_state` 的 **markdown 树**，按缩进取 AXWebArea 下面那一块。
  这些页面上这样取的结果是对的，但这种方法后来证明不可靠（见 DESIGN §10）。
  现在的读取方式（elements 格式 + `parent_index`）在额度面板上得到的序列与样例相同，只是不会产生 AXGroup。
- `role`：无障碍角色（AXHeading、AXStaticText、AXGroup……）；`text`：元素上显示的文字（`= "…"` 的值优先，否则取名称）。
- 样例里有带名字的 AXGroup 容器（如 "Settings"、"Notifications"），解析器不依赖它们。
- 内容区的范围不固定：有时包含侧边栏、输入框等背景内容，有时只有设置面板。

## 各样例

### 改版后（2026-12-21）

额度单独成了设置里的 "Usage" 页，面板标题是 "Usage"，额度行的写法没变（DESIGN §10.3）。
用 cua-driver 0.82.1 的 elements 格式实际读取（脱敏后）：

| 文件 | 等级 | 覆盖的情况 |
|---|---|---|
| `quota-page-usage.json` | 5x | 两组都用了一部分；Claude/GPT 周额度显示 `100%` 但说明文字是 "used some"（四舍五入）。包含背景内容，末尾有加载完时的 "Usage settings loaded" |
| `quota-page-usage-20x-exhausted.json` | 20x | Claude/GPT 周额度用完（`0%`），5 小时额度"暂不适用"（没有百分比）。只有设置面板 |
| `quota-page-models-screen.json` | 5x | 反例：旧地址 `settingsScreen=Models` 现在打开的模型设置页。设置面板开着，但没有额度。解析器应报"不是额度页"，不能报"面板没打开" |

### 改版前（2026-11-30）

面板标题是 "Models & Usage"，解析器仍然认（以防新版分批上线）。
全部来自 2026-11-30 用 cua-driver 0.69.0 实际读取的页面（脱敏后）：

| 文件 | 等级 | 覆盖的情况 |
|---|---|---|
| `quota-page-in-use.json` | 5x | 两组都用了一部分；Claude/GPT 的 5 小时额度满额（没有说明文字）。包含背景内容 |
| `quota-page-both-exhausted.json` | 5x | 两组的周额度都用完（`0%`），5 小时额度都"暂不适用"（没有百分比）；时间有单数（"1 day, 1 hour"）。页面上方还有 "Model quota reached" 横幅 |
| `quota-page-20x-rounding.json` | 20x | 20x 的套餐文字；Claude/GPT 周额度显示 `0%` 但说明文字是 "used some"（四舍五入，并未用完）。只有设置面板，没有背景内容 |
| `quota-page-settings-not-open.json` | 5x | 反例：设置面板没有出现。由 `quota-page-in-use.json` 去掉设置面板那一块得到，即设置面板缺失时读取器拿到的内容。解析器应报"额度面板没有打开"，不能猜测 |

2026-12-06 实际读到的页面把 "Your plan:" 和套餐名合成了一个元素（DESIGN §10.3）。这种写法没有另存样例：
`QuotaPageParserTests` 把现有样例里的这两个元素合并成一个来测试。

## 窗口读取样例

`chrome-window-elements.json`：`ChromeWindowState` 的输入，即 `cua-driver call get_window_state`
（`tree_format: "elements"`）的一次返回。**手写**，内容是虚构的，但键名、角色和层级照 2026-11-30 实测的格式：

- 地址栏、扩展按钮（标题跨行）、网页内容区、标签栏、菜单栏，按真实顺序排列（标签栏在内容区后面）；
- 标题和链接下面各有一个文字相同的 AXStaticText；进度条的 `value` 是数字；
- 网页里有一个 "Close" 按钮（设置面板的），标签栏里每个标签页也有自己的 "Close" 按钮；
- 标签页标题带 " - Memory usage - …" 后缀，`value` 是 "0" / "1"。

## 脱敏规则

提交前必须替换所有个人信息，并人工检查一遍全部文字：

- 邮箱 → `alice@example.com`、`bob@example.com`、`carol@example.com`
- 姓名：从账号按钮（"姓名 姓名 邮箱"）中找出页面显示的全名，全文替换全名和名字 →
  `Alice Example` / `Alice` 等。问候语的写法有多种（"Hey …"、"Welcome back, …"、"Good to see you, …"），
  不能只靠匹配问候语格式。
- 侧边栏里的对话标题、远程电脑名（"…, Offline"）→ `Example Conversation`、`example-mac`。
- 替换后扫描：邮箱前缀、全名中的每个词都不能再出现。

页面改版后需要重新采集时，按同样的格式和规则生成新文件。

## agy statusLine

`agy-statusline.json`：agy 以交互模式启动约 3.5 秒后交给 statusLine 命令的 JSON（2026-11-30，agy 1.5.20，5x 号，脱敏后）。
Gemini 两条额度用了一部分；Claude/GPT 两条没用过（`reset_time` 为 1970 年 = 没有恢复时间）。
邮箱故意写成大小写混合，用来检查会被转成小写。刚启动时 `quota` 是 null，只有邮箱。
