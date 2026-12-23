# AgySwitch 设计文档

本文档说明 AgySwitch 的目标与约束、额度数据的来源、查询与切换流程、数据格式，以及开发中验证过的外部行为。安装和使用方法见 [README](../README.md)。

## 1. 概述

### 1.1 目标

AgySwitch 面向同时拥有多个 Google AI Ultra 账号的用户，提供两项功能：

1. 查看所有账号的 Antigravity 额度。额度分 Gemini 和 Claude/GPT 两组，每组有每周额度和 5 小时额度。每个数值都记录查询时间和来源。
2. 切换本地 `agy` 命令行和 Antigravity.app 共用的登录账号。

### 1.2 不做的事

- 自动刷新、低额度提醒、额度用完后自动切换账号。
- 菜单栏常驻。AgySwitch 是普通的窗口 App。
- 面向 AI agent 的接口（命令行、SKILL.md 等）。额度只在 App 里查看。
- 让多个账号同时保持登录。

### 1.3 适用范围

- 本机 Chrome 中每个账号各有一个 profile，并且已经登录对应账号。网页查询依赖这一点；没有对应 profile 的账号，只有在它是当前登录账号时才能通过 agy 查询。
- 以下方式不在考虑范围内：
  - 在同一个 profile 中登录多个账号（`authuser=`）；
  - 在 App 内嵌浏览器（Google 会拦截登录）；
  - 同时保存多个账号的 agy 凭据（等同于凭据池）。
- 额度页只支持英文界面。

## 2. 安全与合规约束

以下规则是硬性约束，不提供开关。

- 不读取、复制或写入任何 OAuth token、钥匙串条目或 agy 的凭据（钥匙串服务 `gemini`，账户 `antigravity`）。
- 不直接调用任何 Google 接口（例如 `GetUserQuotaSummary`）。网页上的数据只通过打开官方页面、读取显示内容获得。
- 不读取 Chrome 的任何文件（`Local State`、Cookie、头像等），不使用 Chrome 远程调试，不使用 cua-driver 的 `browser_*` 工具。使用哪个 profile 由 Chrome 根据 `--profile-email` 决定。
- 读取页面时只看网页内容区，不读菜单、书签、历史记录或 profile 名称。
- 不点击页面上的任何控件，包括页面自带的刷新按钮。对页面的操作只有三步：打开、读取、关闭自己打开的标签页。
  - 关闭时使用该标签页在标签栏上的关闭按钮，不使用 ⌘W。
- 每次切换都由用户在界面上发起，并由用户在浏览器中点击"允许"。没有自动轮换。
- 授权码只在内存中转交一次，不记录、不保存、不回显。
- 不规避 agy 的官方行为。登录只用 agy 官方提供的命令和参数（`agy login --no-browser`，8.1），不删改 agy 的文件来绕过它的检查。
- 不把脱敏后的链接（参数被替换为"…"）作为可点击链接展示。
- 仓库和测试数据只使用 `@example.com` 邮箱。

## 3. 额度来源

| 来源 | 适用账号 | 方式 | 耗时 |
|---|---|---|---|
| 官方网页 | 任意账号 | 在该账号的 Chrome profile 中打开额度页，读取页面文字 | 约 10 秒 |
| 本地 agy | 当前登录的账号 | 以交互模式启动 agy，通过临时的 statusLine 读取状态 JSON | 约 4 秒 |

网页额度页显示的是浏览器 profile 所登录的账号，与本地 agy 当前登录的账号无关。当前登录的账号通过本地 agy 查询，其他账号通过网页查询。

两种来源的数据差异：

| | 网页 | 本地 agy |
|---|---|---|
| 邮箱 | 页面上显示 | JSON 中的 `email` |
| 百分比 | 四舍五入的整数 | 精确小数（`remaining_fraction`） |
| 恢复时间 | 相对时间文字，需结合查询时间推算 | 精确时间点（`reset_time`） |
| 套餐与等级 | 有 | 无（`plan_tier` 为空） |

### 3.1 选择 statusLine 的原因

- statusLine 是 agy 的官方功能（[文档](https://antigravity.google/docs/cli/statusline)）。在交互模式下，agy 通过 stdin 把状态 JSON 交给 statusLine 命令，其中包含 `email` 和 `quota`。
- 邮箱和额度在同一份数据中，额度一定记到 agy 实际登录的账号上。`agy -p "/usage" --output-format json` 也能取得额度，但不含邮箱，且需要 8–11 秒。
- 只启动、不发送消息：不消耗额度，也不产生会话记录（`agy conversations list` 前后条数相同）。
- 启动参数只对这一次生效：
  - `--settings` 临时指定 statusLine，不保存，不影响用户自己的 statusLine 配置；
  - `--log-file` 把运行日志写进本工具的临时文件夹，用完删除。不指定时，agy 每次启动都会在 `~/.gemini/antigravity-cli/log/` 留下一个 `cli-*.log`。

## 4. 查询流程

### 4.1 网页查询（WebQuotaProbe）

每个账号都走同一套固定流程，不经过任何 AI 模型。

1. 记录 Chrome 已有的窗口。
2. 执行 `open -g -na "Google Chrome" --args --new-window --profile-email=<邮箱> <额度页地址>`。额度页地址是 `https://antigravity.google.com/remote?settingsOpen=true&settingsScreen=Usage`（2026-12-21 改版前是 `settingsScreen=Models`，见 10.3）。
   - Chrome 按邮箱找到对应的 profile，并单独新开一个窗口，不管该 profile 是否已有窗口。不在用户的窗口中新开标签页，原因见 10.1。
   - 邮箱不属于任何 profile 时，Chrome 忽略该参数，在最近使用的 profile 中打开。第 5 步的邮箱核对会发现这种情况。
3. 找出打开前不存在、并且只有一个标签页的窗口。用户原有的窗口不读取，也不操作。
4. 轮询网页内容区，直到设置面板的额度页 "Usage"（改版前是 "Models & Usage"）出现并解析成功，最多等待约 25 秒。
   - 面板没有出现时，关闭标签页并重新打开一次。仍然失败时，提示用户先在该账号的 Chrome 中手动打开一次网页版 Antigravity，完成首次设置。
   - 设置面板打开了，显示的却是别的设置页（侧栏里有账号按钮，但没有额度页的标题）时，不重开，提示网页可能改版了。2026-12-21 改版后的旧地址就是这样（10.3）。
   - 页面出现登录、条款确认、身份验证等内容时，解析失败，按失败处理，不做任何操作。
5. 解析邮箱、套餐和两组额度。页面上的邮箱必须与登记的邮箱一致，否则丢弃结果。
6. 点击该标签页在标签栏上的关闭按钮，窗口随之关闭；再读取一次，确认已经关闭。窗口中不止一个标签页，或标题中不含 "antigravity" 时不点击。
   - 找不到窗口、没能关闭时，系统日志（category `quota`）记录窗口和标签页的数量、没关闭的原因，不记标题和邮箱。
7. 保存快照。

### 4.2 查询时的焦点（FocusRestorer）

`open -g` 并不能阻止 Chrome 在收到网址后切到前台。为了不打断用户：

- 调用 `open` 之前，用 `lsappinfo` 记录当前的前台程序。
- 之后每 0.1 秒检查一次。Chrome 切到前台时，用 `open -b <原程序的 bundleID>` 切回。`open -b` 失败或没有 bundleID 时，改用 cua-driver 的 `bring_to_front` 按 pid 切回。
- 最多观察 10 秒；切回后再观察 3 秒，因为 Chrome 可能再切一次。最多切回 3 次。
- 原来的前台程序就是 Chrome，或者用户主动切到了其他程序时，不做处理。没有 bundleID 的短暂进程忽略。
- 仍会有不到半秒的闪动，这期间的按键可能落进 Chrome。

### 4.3 本地 agy 查询（AgyStatusProbe）

1. 在虚拟终端（`openpty`，160×40）中以交互模式启动 agy，参数为 `--settings <statusLine 配置> --log-file <临时文件夹>/agy.log`。
2. statusLine 命令把收到的 JSON 写入环境变量 `AGYSWITCH_STATUS_FILE` 指定的文件。先写入 `.part` 文件再改名，避免读到不完整的内容。
3. 轮询该文件。只确认账号时，取得 `email` 即可（约 0.5 秒）；查询额度时，等待 `quota` 出现（约 4 秒）。
   - 刚启动时，即使已经登录，`agent_state` 也是 `authenticating` 且没有邮箱：通常约 0.4 秒，保存的 token 过期时要先刷新，约 5 秒。这个状态持续 15 秒以上时，再用 `agy login --status` 确认一次：它也说未登录，才判定为未登录；它说已登录，提示"这次没能及时完成登录验证"；它报错（如联网校验凭据失败），显示它的原话（§10.7）。整次查询最多等 30 秒。
4. 取得数据后立即返回。agy 在后台通过 SIGTERM 正常退出（1–4 秒），之后删除临时文件夹。
   - 不直接使用 SIGKILL：agy 启动时会带起用户配置的 MCP 服务，只有正常退出才会一并关闭它们。10 秒后仍未退出才发送 SIGKILL。
   - 再次启动 agy，以及切换账号时检查"agy 是否在运行"之前，先等待上一个 agy 退出。
   - 退出在独立的任务中进行，调用方被取消（例如关闭窗口）也不影响。
5. App 退出前（⌘Q，或关闭窗口；看板只有一个窗口，关闭即退出）结束所有本工具启动的 agy，包括还在读取数据的，等它们正常退出后再退出 App。窗口先收起，退出期间不再启动新的 agy。
   - agy 没有控制终端，App 退出后收不到 SIGHUP，会一直运行，并带着用户的 MCP 服务（§10.5）。
6. App 崩溃、被强制退出时来不及做第 5 步。因此每次启动 agy 之前、切换账号检查冲突之前，先结束以前留下的 agy（`AgyLeftovers`）：
   - 识别条件：父进程是 launchd（pid 1），参数正好是本工具的 `--settings` 配置，`--log-file` 在本工具临时文件夹（`AgySwitch-status-…`）中。用户自己启动的 agy，以及另一个仍在运行的 AgySwitch 启动的 agy，都不受影响。
   - 和第 4 步一样先发 SIGTERM，10 秒后仍未退出才发 SIGKILL。之后删除它的临时文件夹。
   - 同时删除没有 agy 使用、超过 1 分钟未修改的临时文件夹（App 退得太快时没来得及删；其中的 `status.json` 含邮箱）。

### 4.4 刷新规则

| 操作 | 规则 |
|---|---|
| 刷新单个账号（网页） | 同一账号 1 分钟内再次刷新，直接使用上次的结果 |
| 刷新当前账号（本地 agy） | 10 秒内再次刷新，直接使用上次的结果，防止连续点击 |
| 刷新全部 | 按看板顺序逐个查询，两次查询之间随机等待 3–5 秒；1 分钟内查询过的账号跳过；可以随时停止 |

- 刷新全部不并行查询，原因如下：
  - 多个账号在同一时刻从同一台电脑访问，最接近"程序批量操作多账号"的特征；
  - cua-driver 每次读取都会让之前的元素 token 失效，并行读取会互相干扰，"打开后新增一个窗口"的判断也不再成立；
  - 逐个查询的耗时可以接受：每个账号约 12 秒（含间隔），20 个账号约 4 分钟。
- 刷新与切换互斥。查询流程依靠"新增的窗口"识别自己的标签页，而切换时用户正在 Chrome 中登录，两者同时进行可能认错标签页。
- App 启动时、以及之后回到 App 时，只向 agy 确认当前登录的账号（约 1 秒），不查询额度，不属于自动刷新。回到 App 时，30 秒内确认过就跳过。

## 5. 架构

```
Sources/AgyCore/            核心逻辑（Swift Package，不依赖界面，可以单独测试）
  Models.swift              账号、额度快照等数据结构
  Storage.swift             账号表、快照、当前账号的读写（JSON 文件，原子写入）
  QuotaPageParser.swift     页面元素 → 额度（纯函数）
  ChromeWindowState.swift   cua-driver 返回的元素 → 标签页列表和网页内容
  CuaDriverClient.swift     调用 `cua-driver call …`
  CommandRunner.swift       运行外部命令
  ChromeTabs.swift          识别自己打开的新窗口，只关闭自己的标签页
  WebQuotaProbe.swift       网页查询流程（4.1）
  FocusRestorer.swift       查询时把焦点还给用户（4.2）
  AgyStatus.swift           statusLine JSON → 邮箱和额度（纯函数）
  AgyStatusProbe.swift      本地 agy 查询流程（4.3）；在后台等 agy 退出（AgyProcesses）
  AgyLeftovers.swift        结束以前留下的 agy，删除残留的临时文件夹（4.3 第 6 步）
  AgyLogin.swift            运行 `agy login --no-browser` 并解析输出
  AccountSwitch.swift       切换账号和登录添加的流程；检查冲突程序（RunningAgy）
  Dashboard.swift           看板的视图模型：账号、快照、当前账号、刷新规则
  QuotaDisplay.swift        显示格式：百分比、倒计时、错误信息、复制用的摘要、表头汇总
  QuotaPace.swift           周额度的使用节奏：和 7 天平均进度比，多剩还是超支（7.2）
  EmailInput.swift          手动输入邮箱的清理和校验
  Log.swift                 切换流程的系统日志（8.1 第 4 步）

App/AgySwitch/              窗口 App（SwiftUI）
  AgySwitchApp.swift        App 入口；退出前结束 agy（AppDelegate，4.3 第 5 步）
  DashboardView.swift       看板
  AccountRow.swift          看板中的一行，以及表头
  SwitchSheet.swift         切换账号窗口
  AddAccountSheet.swift     添加账号窗口
  SampleData.swift          预览和 `-sampleData` 启动参数用的示例数据（仅 Debug）

Tests/AgyCoreTests/         单元测试（Swift Testing）；Fixtures/ 是脱敏后的页面样例
scripts/
  package.sh                打包 DMG（9.1）
  export-icon.swift         导出 README 用的图标效果图（9.2）
  frame-screenshot.swift    给 README 截图加窗口阴影（9.1）
```

- App 工程 `App/AgySwitch.xcodeproj` 以本地包的方式依赖 AgyCore，包路径写作 `..`。工程文件是 Xcode 27 的文本格式 `project.xcproj`，可以直接审阅改动。
- Swift 6，App 的默认 actor 隔离为 `MainActor`，开发语言为简体中文（`zh-Hans`）。
- 不启用 App 沙盒：App 需要运行 `/usr/bin/open`、`cua-driver` 和 `agy`，沙盒会拦截这些操作。App 不上架 App Store。
- 页面读取由 cua-driver 完成。系统的辅助功能权限授予 CuaDriver.app，AgySwitch 本身不需要。
- 数据位于 `~/Library/Application Support/AgySwitch/`：`accounts.json`、`snapshots.json`、`current.json`。

## 6. 数据格式

所有文件都是 JSON，日期为 ISO 8601 格式，精确到秒。值为空的字段直接省略。

### 6.1 额度快照（`snapshots.json`）

`snapshots.json` 是一个数组，每个账号保留最近一次的快照。额度页上有两个分组：

| 分组（页面原文） | 包含的模型 |
|---|---|
| `Gemini Models` | Gemini 系列与 Orchestrator |
| `Claude and GPT models` | Claude Opus 5.5、Claude Sonnet 5.5、GPT-OSS 120B |

下面的示例包含三种情况：用了一部分（有百分比和说明文字）、满额（有百分比，没有说明文字）、周额度用完（5 小时额度没有百分比，暂不适用）。

```json
{
  "email": "alice@example.com",
  "fetchedAt": "2026-11-30T00:58:00Z",
  "source": "web",
  "plan": "Google AI Ultra",
  "detectedTier": "ultra5x",
  "groups": [
    {
      "name": "Gemini Models",
      "windows": [
        { "kind": "weekly", "remainingFraction": 0.56, "status": "available",
          "detail": "You have used some of your weekly limit, it will fully refresh in 2 days, 14 hours.",
          "reset": { "date": "2026-12-02T14:58:00Z", "precision": "approximate" } },
        { "kind": "fiveHour", "remainingFraction": 1, "status": "available" }
      ]
    },
    {
      "name": "Claude and GPT models",
      "windows": [
        { "kind": "weekly", "remainingFraction": 0, "status": "exhausted",
          "detail": "You have hit your weekly limit, it refreshes in 2 days, 8 hours.",
          "reset": { "date": "2026-12-02T08:58:00Z", "precision": "approximate" } },
        { "kind": "fiveHour", "status": "notApplicable",
          "detail": "You have hit your weekly limit, the 5-hour limit does not currently apply. Your weekly limit will fully refresh in 2 days, 8 hours." }
      ]
    }
  ]
}
```

字段说明：

- `source`：`web` 或 `agyCLI`。来自本地 agy 的快照保留原始小数（如 `0.95525706`），`reset.precision` 为 `exact`，没有 `plan`、`detectedTier` 和 `detail`。
- `remainingFraction`：剩余比例，取值 0–1。网页上的 56% 存为 0.56。
- `status`：这一条额度自己的状态。`available`（满额或用了一部分）、`exhausted`（已用完）、`notApplicable`（周额度用完后，5 小时额度暂不适用，没有 `remainingFraction`）。
  - 5 小时额度用完时，周额度自己没用完，是 `available`，保留页面上的百分比，但没有恢复时间。"现在用不了"由同组的 5 小时额度体现，见 7.2。
  - 网页来源按说明文字判断，不看百分比：百分比是四舍五入的，说明文字为 "used some" 时也可能显示 `0%`。说明文字只认 10.3 列出的六种开头，而且要和所在的行对应，其他写法一律报错。
  - 本地 agy 来源按数值判断：`disabled` 为 true 时是 `notApplicable`，比例小于等于 0 时是 `exhausted`，其余为 `available`。
- `reset.precision`：`approximate` 表示由查询时间加上说明文字中的相对时间推算，只精确到小时或分钟；`exact` 表示 agy 给出的 `reset_time`。说明文字里的时间是另一条额度的恢复时间时（两句 "does not currently apply"），不推算恢复时间。
  - 页面没给周额度自己的恢复时间时（5 小时额度用完），沿用同一个号上一次查到的周额度恢复时间（`QuotaSnapshot.carryingResets`，在 `SnapshotList.record` 中进行）。恢复时间从这一轮第一次使用起固定，之后再用也不变（10.5），所以只要还没到就仍然有效。条件：这一条有剩余、有说明文字但没有恢复时间；上一次的同一条有恢复时间且还没到；剩余没有变多（允许 0.5 个百分点的四舍五入误差）。不满足时不显示倒计时。
- `fetchedAt` 在生成快照时取整到秒，保证存盘后再读回与原值一致。
- `detail` 保存页面原文。周额度用完时，原文末尾还有一句关于 AI credits 的说明，示例中省略。

### 6.2 账号表（`accounts.json`）

```json
[
  { "email": "alice@example.com", "tier": "ultra5x" },
  { "email": "bob@example.com", "tier": "ultra20x" }
]
```

- 数组顺序就是看板上的顺序，也是刷新全部的顺序。
- 只保存邮箱和等级，不保存 Chrome profile 信息。打开页面时用 `--profile-email`，由 Chrome 找到对应的 profile。
- 邮箱统一保存为小写，比较时不区分大小写。
- 等级（`tier`）：未设置时，用第一次网页查询识别出的等级（`detectedTier`）自动填入；用户手动修改后以用户设置为准。仍未知时省略该字段，界面显示"等级未知"。
- 账号表中的等级与最新快照识别出的等级不一致时（例如订阅变了），界面给出提示，但不自动覆盖。

### 6.3 当前账号（`current.json`）

```json
{ "email": "alice@example.com", "since": "2026-12-01T09:30:00Z" }
```

`since` 是确认该账号为当前账号的时间。来源见 8.3。

## 7. 界面

### 7.1 看板

- 工具栏：左侧为状态文字（"正在确认当前账号…"、"正在刷新 3/20"），右侧为"确认当前账号"（手动点按确认）、"退出当前登录"、"刷新全部"（刷新时变为"停止刷新"）、"添加账号"和设置菜单（含"启动和切回时自动确认当前账号"开关，默认关闭）。
- 表头位于滚动区域之外，始终可见。每一列的列名下面是所有号的汇总：周额度列为多剩、超支（黄）、超支较多（橙）、用完的号数，5 小时额度列为用完的号数（`QuotaDisplay.columnSummary`）。只显示图标和数字（四列并排放不下文字），图标与格子里的相同；点一下列名弹出文字说明，周额度列的说明同时是竖线和颜色的图例。没有可汇总的内容时留空，但保留这一行的高度。
  - 超支和超支较多分开计数，各用格子里的颜色。0.3.0 曾合成一个数、按最严重的一档上色，结果黄色的号也显示成橙色，看不出各有几个（用户反馈，2026-12-08）。
  - 用完但已过恢复时间的号不计入"用完"（多半已经恢复，只是还没重新查），没查过的号不计入任何一项。
- 每个账号占一行，从左到右依次为：拖动把手、账号（邮箱和等级标签）、四列额度、查询时间和来源、刷新按钮、复制按钮、切换按钮、更多菜单。刷新和复制都针对这一行的额度，所以放在一起，紧挨着查询时间。
- 四列额度的顺序与官方 agy 一致：`Gemini weekly`、`Gemini 5h`、`Claude/GPT weekly`、`Claude/GPT 5h`。
- 等级标签：20x 为紫色，5x 为青色，未知为灰色。

### 7.2 额度显示

- 显示剩余额度和进度条。数字与官方网页一致，显示四舍五入后的整数；本地 agy 的精确小数同样四舍五入。
- 进度条最长 132pt，与下方的文字行差不多宽。窗口变宽时只增加列间距，进度条不随之拉长。
- 已用完显示红色"已用完"；剩余不到 20% 时显示为橙色，不弹出提醒。周额度能算出使用节奏时按节奏选颜色，不再看 20%，见 7.2.1。
- 同组的另一条额度用完时，这一组现在用不了，这一格显示为灰色：
  - 周额度（5 小时额度用完）：和网页一样显示"剩余 41%"和进度条，只是变灰，不加文字说明。何时能用看旁边 5 小时额度的倒计时；
  - 5 小时额度（周额度用完）：页面上没有百分比，显示灰色"暂不适用"，不画进度条。
  - 是否变灰由同组两条额度的状态推出（`QuotaDisplay.Column.isBlocked`），不看说明文字，所以网页和本地 agy 两种来源表现一致。本地 agy 只给数字，没有"暂不适用"这句话。
  - 0.2.5 曾把这种周额度显示为灰色百分比加"暂不适用"注释。用户看网页时发现那里只是普通的百分比，注释反而让人疑惑，0.2.6 改为现在的做法（用户决定）。
  - 0.2.5 把这种周额度存成带百分比的 `notApplicable`。这样的旧快照、以及本地 agy 带数字的 `disabled` 额度，同样显示为灰色的百分比，不必重新查询。
- 有恢复时间时显示倒计时：`2d7h`、`4h23m`、`23m`。超过恢复时间后显示"可能已恢复"。
  - 倒计时按当前时间每 30 秒重算一次，不刷新也会走。
  - 四舍五入到显示的最小单位（有天数时到小时，否则到分钟）。以前直接舍去零头：网页写 "5 days, 4 hours"，刚刷新几秒就显示成 5d3h，比网页少 1 小时（2026-12-12 用户发现，刷新前看板显示的 5d4h 反而和网页一致）。
- 不推算额度数值，始终显示上次查询的结果。

#### 7.2.1 周额度的使用节奏

用户有二十几个号轮流用，希望每个号的周额度都能撑满一周：前几天用得太多，后几天就不够用；一直不用，恢复时剩下的就浪费了（2026-12-07 用户提出）。所以把周额度和"按 7 天平均分配的进度"比较（`QuotaPace`）：

- 周额度的长度按 7 天计算，从这一轮第一次使用起算（恢复时间从第一次使用起固定，10.5）。按平均速度，现在应该剩 `离恢复的时间 / 7 天`（超过 7 天按满格算：网页按"几天几小时"推算的恢复时间可能多出一点）。
- 只有"有剩余、有恢复时间、还没到恢复时间"的周额度才有节奏。满额还没用过的没有恢复时间，这一轮还没开始；用完的看倒计时就够了；过了恢复时间的，上次的数字已经作废。5 小时额度太短，不算节奏。
- 用现在的时间算"应该剩多少"，剩余仍是上次查到的数字。没再用的号剩余不变，竖线随时间往左走，多剩的越来越多，与实际一致。
- 差几天的量 = (实际剩余 − 应该剩余) × 7，一天的量是周额度的 1/7（约 14%）。分为四档：

  | 节奏 | 条件 | 进度条 | 小字 |
  |---|---|---|---|
  | 多剩 | 多剩半天以上的量 | 绿色 | 绿色向上箭头，"多剩 2.6 天" |
  | 正常 | 相差不到半天 | 绿色 | 灰色对勾，"节奏正常" |
  | 超支 | 多用了半天以上 | 黄色 | 黄色向下箭头，"超支 1.2 天" |
  | 超支较多 | 多用了一天半以上，或者到恢复前每天能用的不到平均速度的一半 | 橙色（剩余数字也是橙色） | 橙色向下箭头 |

  - "每天能用的不到平均速度的一半"（剩余 / 应该剩余 < 0.5）管快到恢复时的情况：只剩一天时，只差 1 天的量也意味着剩余见底，只按天数算会被判成轻微超支。
  - 有节奏时不再按"不到 20%"变橙：还剩 15% 但半天后恢复，按平均速度绰绰有余，是绿色；还剩 60% 但才过了半天，已经用快了，是橙色。
- 进度条上画一条竖线，位置是"按平均速度现在应该剩多少"。进度条超过竖线是多剩；没到竖线是超支，进度条末端到竖线之间用同色浅色标出，就是多用的量。
- 格子第三行是节奏的小字。颜色只在图标上，文字用次要颜色；正常时图标为灰色。扫一眼时，有颜色的就是要留意的号：绿色是比平均多剩，黄色、橙色要省着用。没有节奏的格子（包括 5 小时额度）也保留这一行的高度，四个格子一样高，进度条才对齐。
- 点一下格子弹出详情（7.4），其中有应剩多少、实际剩多少、差几天的量，以及剩余平摊到恢复前是每天多少（平均速度是每天 14%）。
  - 文字只陈述数字，不劝人多用。用户用这个工具管理家庭组成员共用的额度，会把截图发给成员看；0.3.1 的富余说明写着"可以多用一些；到恢复前平均每天可用 19%"，成员看了会用得更快（用户反馈，2026-12-11）。现在写成"比平均进度多剩约 0.5 天的量；剩余平摊到恢复前是每天 19%"。超支时的"要省着用"保留，它和管理的目的一致。
  - 同一天把格子里的"富余 N 天"改成"多剩 N 天"（表头说明、复制的摘要跟着改）。"富余"读起来像"还有多的可以用"，"多剩"只说比平均进度多剩了多少。图标和颜色不变：绿色向上箭头只表示进度条超过了竖线。
- 同组另一条额度用完时（变灰），仍然画竖线、显示小字，图标变灰，不画浅色的超支段。
- 复制的摘要在周额度那一行末尾加上节奏，例如"Gemini weekly 剩余 82%，3d3h 后恢复，多剩 2.6 天"。
- 节奏是本工具推算的，网页上没有。这是用户要求的新信息，只用颜色、竖线和一行小字表达，不改动网页上的数字（参见 7.2 中 0.2.6 的取舍）。

### 7.3 状态标识

| 状态 | 显示方式 |
|---|---|
| 当前登录的账号 | 整行淡蓝色背景，切换按钮显示为"已登录" |
| 正在查询 | 整行淡黄色背景（优先于淡蓝色） |
| 刷新全部中排队 | 查询时间处显示时钟图标 |
| 刷新全部中等待间隔 | 下一个账号显示"N 秒后查询" |
| 查询失败 | 保留上次结果，在该行显示原因和建议操作 |

### 7.4 交互

- 账号不自动排序。拖动把手，或使用右键菜单中的"移到最前面 / 移到最后面"调整顺序。新添加的账号排在最后。
- 邮箱和错误信息可以直接选中复制。行内的复制按钮（或右键菜单中的"复制额度"）复制该账号的完整摘要：邮箱和等级、四项额度及恢复倒计时、查询时间。复制后图标短暂变为绿色对勾。
- 右键菜单与更多菜单内容相同：刷新、切换、移动、复制邮箱、复制额度、会员等级、删除。
- 点一下额度格子，弹出这一条的详情（`QuotaDisplay.details`）：剩余、具体的恢复时刻和倒计时（网页来源标"大约"）、变灰的原因、周额度的节奏说明。点一下表头的列名，弹出这一列的说明和图例。鼠标移到能点的地方时变成手形。
  - 原来用鼠标停留的提示，要等一会儿才出来，用户希望点一下就能看到（2026-12-07），改为点击弹出。格子和列名用无边框的按钮实现，外观不变，旁白（VoiceOver）和键盘也能按下。
  - 弹出框里的文字可以选中复制。弹出框只在点开时存在，不影响 7.5 中滚动的取舍。
- 快捷键：⌘R 刷新全部，⌘. 停止刷新，⌘N 添加账号。

### 7.5 实现上的取舍

- 看板使用放在 `ScrollView` 中的普通 `VStack`。`List` 在滚动时会复用并重绘行，`LazyVStack` 加固定表头需要在每一帧重新计算布局，两者在触控板滚动时都不够流畅。
- 只有邮箱和错误信息启用文字选择。每个可选中的文字背后都是一个较重的系统文本控件，二十几行会产生两百多个，明显影响滚动。
- 拖动排序使用系统默认的拖动预览。自定义预览会被裁成把手的宽度。
- 不使用 Antigravity 的官方图标，也不显示账号头像（头像只能从 Chrome 的文件或 Google 获取）。

## 8. 登录与切换

### 8.1 登录流程

添加账号和切换账号共用一套登录流程：添加账号即首次登录该账号，切换账号即登录一个已登记的账号。

1. 用户点击"开始登录"后才启动。切换时接下来会把 Chrome 切到前台，因此不在打开窗口时立即启动。
2. 检查冲突：
   - 正在确认当前账号时（例如回到 App 时的确认），等它完成再继续。App 不在前台时，点击"开始登录"本身就会先把 App 切到前台、触发这次确认，不能因此提示"正在刷新"（2026-12-05 实测）；
   - 本工具正在刷新时，提示稍后再试；
   - 不在刷新时立即取得"切换中"的锁，再检查在运行的程序。持有锁期间不会开始新的刷新或确认，它们启动的 agy 也就不会被误报为"agy 命令行"。发现冲突时交还锁；
   - Antigravity.app（bundle ID `com.google.antigravity`）或 `agy` 进程正在运行时，请用户先退出。它们与本工具共用一份登录，继续运行可能沿用甚至写回旧账号。此时只提供"重新检测"和"取消"。
     - agy 自己的后台更新程序（参数含 `--bg-updater`）不算：它几分钟内自己退出，用户也找不到它（§10.6）。
3. 启动 `agy login --no-browser` 并保持运行。登录链接中的 PKCE challenge 只对生成它的进程有效。
   - `--no-browser` 是 agy 的官方参数：只打印链接、等待粘贴授权码，不自己打开浏览器。agy 没有选择 profile 的参数，自己打开的话多半落在最近使用的 profile 里。
   - 以前用的 `agy acp --login` 自行打开浏览器，本工具再关掉它的标签页、改在目标 profile 中打开。agy 1.5.30 起，Antigravity.app 登录过后它直接报错（§10.6），于是改用 `agy login`，关标签页这一步也随之去掉。
4. 从输出中取出登录链接。
   - 切换时：在目标账号的 profile 中打开链接并切到前台。界面另提供"重新打开"和"复制链接"。
     - 每一步以 notice 级别写入系统日志（subsystem `io.github.jimpablo.AgySwitch`，category `switch`）：agy 何时给出链接、是否打开了目标账号的登录页。不记邮箱、授权码和链接。查看：`/usr/bin/log show --last 1h --predicate 'subsystem == "io.github.jimpablo.AgySwitch"'`。
   - 添加时：还不知道是哪个账号，只提供"复制链接"，由用户粘贴到对应的 profile 中打开。
5. 用户在浏览器中选择账号、点击"允许"，在回调页复制授权码，粘贴回 App。授权码写入 agy 的 stdin 后，输入框立即清空。
6. 根据退出码和输出判断结果：

   | 结果 | 退出码 | 输出 |
   |---|---|---|
   | 成功 | 0 | `Signed in as <邮箱>.` |
   | 取消（未输入授权码） | 1 | `Error: login cancelled: no authorization code was entered` |
   | 授权码错误或过期 | 1 | `Error: couldn't log in: token exchange failed: …` |

   成功时直接覆盖旧的登录，不需要先登出。失败时旧的登录保持不变，可以直接重试。界面显示失败原因时去掉开头的 `Error: `。
7. 成功后，以 `Signed in as` 中的邮箱为准记为当前账号；新邮箱自动加入账号表。退出码为 0 但认不出邮箱时（agy 改了措辞），运行 `agy login --status` 取邮箱。从某一行发起切换、但登录的不是该账号时，明确提示用户。

关闭窗口即取消：关闭 agy 的 stdin，agy 输出 `login cancelled` 后退出。

### 8.2 添加账号的两种方式

| | 登录添加（默认） | 手动添加 |
|---|---|---|
| 是否切换登录 | 是，添加后即为当前账号 | 否 |
| 添加后的首次查询 | 通过本地 agy | 通过网页 |
| 前提 | 无，链接可以在任何浏览器中打开 | Chrome 中已有登录该账号的 profile |

- 两种方式添加后都会立即查询一次额度。这由用户的操作触发，不属于自动刷新。
- 通过登录添加的账号，切换到其他账号后再查询它，同样需要对应的 Chrome profile。
- 手动输入邮箱时，把中文输入法产生的全角字符（`＠`、`。`、`．`、全角字母）转为半角，去掉空白并转为小写，并关闭系统的自动纠正。

### 8.3 确认当前登录的账号

- 当前账号保存在 `current.json`，有两个来源：通过本工具登录成功时输出的 `Signed in as`，以及确认当前账号（优先 `agy login --status`，旧版退回 statusLine `email`）或本地 agy 查额度时返回的邮箱。
- 默认不在启动或回到 App 时自动启动 agy，避免无意中触发过期 token 刷新或拉起 MCP 服务；用户需要确认现在登录的是哪个号时，点击工具栏的"确认当前账号"（⌘⇧K）。
- 确认当前账号优先运行官方 `agy login --status`（不启动交互式界面或 MCP、不写日志；token 有效时不到 1 秒，但 `access_token` 过期时仍会联网校验/刷新凭据）；仅在旧版 agy 不支持 `--status` 或输出认不出时退回到交互式 statusLine。
- 如仍希望恢复旧行为，可在工具栏的设置菜单中开启"启动和切回时自动确认当前账号"（回到 App 时 30 秒内确认过会跳过）。
- 刷新当前账号时，邮箱和额度一起返回。邮箱与记录不一致时，更正当前账号，额度记到实际登录的账号上，被点击的账号改用网页查询。
- 确认出的邮箱不在账号表中时，当作"当前登录的号不在看板里"：看板上没有账号标为当前，`current.json` 删除。不自动添加，不提示，也不记录这个邮箱和它的额度。用户常常故意不把某些号放进看板。
- 删除当前账号时同样处理。
- 确认出没有登录（`agy login --status` 说未登录；statusLine 停在 `authenticating` 时也先经它确认，§4.3）时，同样删除 `current.json`，看板上没有账号标为当前，不显示提示。常见情形是用户在 Antigravity.app 里退出了登录：两者共用一份登录（§10.6）。刷新当前账号时遇到这种情况，被点击的账号改用网页查询。
- 确认失败（校验/网络报错、登录验证超时、超时）时保留原来的记录，在看板底部提示原因（可手动关闭）：这时无法断定是否还登录着。

### 8.4 登出

- 提供单独的"退出当前登录"入口（工具栏按钮、设置菜单、当前账号行的更多/右键菜单），与切换一样先检查 `Antigravity.app` 和 `agy` 是否在运行，再调用官方 `agy logout`（agy ≥ 1.5.28）清除本机保存的凭据，并清空 `current.json`。
- 切换账号 / 登录添加窗口的准备页也提供可选开关"登录前先退出当前登录（`agy logout`）"（默认关闭；开启后先清除旧凭据再发起 `agy login --no-browser`，若中途取消则保持未登录状态）。

## 9. 发布与路线图

### 9.1 发布

- 通过 GitHub Releases 提供 DMG 安装包，由 `scripts/package.sh` 生成：Release 配置，同时支持 Intel 和 Apple Silicon，用 `diskutil image create from` 打包（`hdiutil create` 已被标为过时）。
- 未加入 Apple Developer Program，App 只有 ad-hoc 签名，没有经过公证。用户第一次打开时，需要在"系统设置 → 隐私与安全性"中选择"仍要打开"。
- 版本号取自工程的 `MARKETING_VERSION`。Bundle ID 为 `io.github.jimpablo.AgySwitch`。最低系统版本为 macOS 26（可以编译，但只在 macOS 27.2 上实际运行过）。
- 版本号遵循 SemVer，1.0 之前为 0.x：修复升补丁号，新功能升次版本号。
- 发版步骤：
  1. 同时提高 `MARKETING_VERSION` 和 `CURRENT_PROJECT_VERSION`（构建号，每次加 1），在 9.3 的版本表中加一行，单独提交 `chore: bump version to X.Y.Z`。
  2. 运行 `scripts/package.sh`，确认 DMG 中 App 的版本号。
  3. 推送 main，再推送附注标签 `vX.Y.Z`。
  4. 用 `gh release create` 发布，附上 DMG。说明用中文，按"新增 / 改进 / 修复 / 升级方法 / SHA-256"组织，没有的部分省略。
  5. 检查发布页的说明不为空，附件的摘要与本地 DMG 一致。
  - 已发布的 DMG 不替换。发现问题就发一个新版本。
- App 图标的源文件是 `App/AgySwitch/AppIcon.icon`（Icon Composer 格式），见 9.2。
- README 截图 `docs/images/screenshot.png` 的做法：
  1. 用演示模式运行 Debug 版：`open -n <Debug 版 AgySwitch.app> --args -sampleData`。演示数据只包含常见状态，没有真实邮箱。用 `open` 启动的 App 一开始就在前台，直接运行 App 里的可执行文件则不会，cua-driver 的 `bring_to_front` 也没能把它切到前台（2026-12-07）。
  2. 把窗口调到最小尺寸（1200×412），并确认它在前台，这样标题栏的按钮才是彩色的。
  3. 用 cua-driver 的 `get_window_state`（`screenshot_out_file`）截取窗口。
  4. 用 `swift scripts/frame-screenshot.swift <截图> docs/images/screenshot.png` 裁掉底部空白（保留圆角）并加上窗口阴影。

### 9.2 App 图标

- 图案：两个同心的额度环。外环（蓝）代表 Gemini 额度，末端的箭头表示切换账号；内环（橙）代表 Claude/GPT 额度；底下的浅色轨道表示额度总量。
- 格式：Icon Composer 的 `.icon`，图层都是矢量 SVG（`Assets/outer-ring.svg`、`inner-ring.svg`、`tracks.svg`）。底色、玻璃质感和阴影写在 `icon.json` 里。可以用 Xcode 自带的 Icon Composer 打开编辑。
- 编译时由 Xcode 生成各种尺寸，以及浅色、深色、着色、透明等外观；圆角形状由系统裁切。
- `icon.json` 中彩色阴影的写法是 `"kind": "layer-color"`。写成其他值时 actool 会报错 "Icon export exited with status 255"。
- 不使用 SF Symbols：Apple 的许可不允许把它们用在 App 图标里。
- 换图标后，Xcode 运行的 App 仍可能显示默认的网格图标（2026-12-01 实测）。这是因为增量编译只替换包内的文件，不更新 `.app` 目录本身的修改时间，系统的图标缓存因此一直沿用旧结果，包里的图标其实是对的。对这个 `.app` 执行 `touch`，再用 `lsregister -f` 重新注册即可。下载安装的用户不受影响。
- README 中的 `docs/images/icon.png` 是系统渲染的效果图，用 `swift scripts/export-icon.swift <编译好的 AgySwitch.app> docs/images/icon.png` 导出。

### 9.3 已完成

开发顺序：

1. 数据模型与额度页解析。
2. 通过 cua-driver 的网页查询。
3. 看板 App。
4. 本地 agy 查询、登录与切换账号。
5. 开源发布准备（0.1.0）。

各版本（日期为北京时间，详细说明见 GitHub Releases）：

| 版本 | 日期 | 内容 |
|---|---|---|
| 0.1.0 | 2026-12-01 | 第一个公开版本 |
| 0.2.0 | 2026-12-01 | 行内复制按钮；进度条定长；没有命令行链接时也能找到 cua-driver |
| 0.2.1 | 2026-12-02 | 回到 App 时重新确认当前账号（8.3）；当前登录的号不在看板里时不记录 |
| 0.2.2 | 2026-12-04 | 退出前结束本工具启动的 agy，启动前清理以前留下的（4.3 第 5、6 步） |
| 0.2.3 | 2026-12-05 | 切换的四项修复：等账号确认完成、认证等待放宽到 15 秒、忽略 agy 的后台更新程序、跳过读不出的 Chrome 窗口并写系统日志（8.1） |
| 0.2.4 | 2026-12-06 | 套餐名与 "Your plan:" 在同一元素时也能识别等级（10.3） |
| 0.2.5 | 2026-12-07 | 5 小时额度用完时，周额度不再误显示为"已用完"，改为灰色显示剩余百分比并注明"暂不适用"（7.2、10.3） |
| 0.2.6 | 2026-12-07 | 同组有一条额度用完时，另一格照常显示数字但变灰，去掉"暂不适用"注释；网页和本地 agy 来源一致（7.2） |
| 0.2.7 | 2026-12-07 | 5 小时额度用完时，周额度沿用上次查到的恢复时间，继续显示还剩几天（6.1、10.5） |
| 0.3.0 | 2026-12-07 | 周额度和 7 天平均进度对比：节奏线、按节奏上色、"富余 / 超支 N 天"，表头汇总；点格子或列名弹出详情（7.2.1、7.4） |
| 0.3.1 | 2026-12-08 | 表头的超支（黄）和超支较多（橙）分开计数，不再合成一个橙色的数（7.1） |
| 0.3.2 | 2026-12-11 | 节奏文字只陈述数字，不劝人多用："富余 N 天"改为"多剩 N 天"，去掉"可以多用一些"和"每天可用"（7.2.1） |
| 0.3.3 | 2026-12-12 | 倒计时四舍五入，不再舍去零头：刚刷新时和网页一致，不会少 1 小时（7.2） |
| 0.3.4 | 2026-12-14 | 改用 `agy login --no-browser` 登录：agy 1.5.30 起，Antigravity.app 登录过后 `agy acp --login` 会拒绝，切换全部失败；不再关 agy 打开的登录页（8.1、10.6） |
| 0.4.0 | 2026-12-19 | 新增单独"退出当前登录"（`agy logout`）与切号前可选先登出；默认关闭启动和切回自动启动 `agy`，改为工具栏手动点击"确认当前账号"（优先 `agy login --status`），可在设置菜单按需开启自动确认（7.1、8.3、8.4） |
| 0.4.1 | 2026-12-19 | 修复 `agy login --status` 在过期 token 联网校验失败（退出码 1）时误判为未登录的问题，改为按输出区分未登录与代理/网络报错；补齐 `agy 1.6.1` 不支持参数回退、ANSI 序列剥离与长错误提示条换行（8.3、10.6） |
| 0.4.2 | 2026-12-20 | 修复 token 过期后网络不稳时，刷新当前账号误报"agy 没有登录"：先用 `agy login --status` 确认，已登录时改为提示验证超时，报错时显示 agy 的原话（4.3、10.7） |
| 0.4.3 | 2026-12-20 | 修复在 Antigravity.app 中退出登录后，看板提示"agy 没有登录"却仍把原账号标为"已登录"：确认出未登录时清除当前账号，刷新时改用网页查询（8.3、10.6） |
| 0.4.4 | 2026-12-22 | 适配 2026-12-21 网页改版：额度移到设置里的 "Usage" 页，旧地址不再有额度，每个号的网页查询都失败；设置停在别的页面时提示"网页可能改版了"（4.1、10.3） |
| 0.4.5 | 2026-12-23 | 网页查询总是单独开一个 Chrome 窗口，查完关掉：修复标签页很多的窗口里，查完关不掉标签页、再查时提示"没找到新打开的标签页"；没找到或没关掉时写系统日志（4.1、10.1） |

### 9.4 计划

- 登录的自动模式，免去粘贴授权码。候选方案：
  - 使用 agy 的本机回调登录，App 完全不接触授权码；
  - 从回调页读取授权码，再转交给 agy。
  
  无论哪种方案，Google 授权页上的"允许"仍由用户点击。
- 直接用 `AXUIElement` 读取页面，去掉对 cua-driver 的依赖。
- Homebrew 安装。
- 可选的"定时刷新当前账号"（本地 agy，不消耗额度）。

## 10. 实测记录

开发过程中验证过的外部行为。测试环境：macOS 27、Chrome 158–159、cua-driver 0.69.0–0.84.1、agy 1.5.20–1.5.30、Antigravity.app 2.36.0–2.40.0。

### 10.1 Chrome 与 `--profile-email`

- `open -g -na "Google Chrome" --args --profile-email=<邮箱> <地址>` 在该邮箱对应 profile 的已有窗口中新开一个标签页；该 profile 没有窗口时新开一个窗口，里面只有这一个标签页。
- 邮箱不属于任何 profile 时，Chrome 不报错，在最近使用的 profile 中打开。
- 用这个参数打开 `chrome://` 内部页面不可靠，不用于任何判断。
- 两次查询同时进行时，会同时新增两个窗口，无法识别哪个是自己的。查询必须串行。
- 加上 `--new-window` 后，总是单独新开一个窗口，里面只有这一个标签页（2026-12-23，Chrome 159）。目标 profile 有没有窗口都一样，不会多出空窗口；与 `--profile-email` 一起使用有效。
- 改用单独窗口的原因：2026-12-23，一个窗口中有 30 多个标签页的账号，第一次查询成功但标签页没有关掉，15 分钟后再查提示"没找到新打开的标签页"。
  - 没关掉：标签页很窄时，Chrome 不再提供标签页的 "Close" 按钮。窗口宽 1512 时，12 个标签页都有按钮，16 个时只有选中的有；用户的窗口中（32 个以上）连选中的也没有，原因未查明。
  - 没找到：当时要求标签页数量正好比打开前多 1 个，但 40 轮读取都不满足。可能是同时有标签页被关闭；当时没有日志，无法证实。

### 10.2 查询时的焦点

- `open -g` 之后，Chrome 收到网址仍会切到前台，并一直停留到标签页关闭（约 7 秒）。有时会切两次，间隔约 1.5 秒。
- `open -n` 启动的 Chrome 中转进程会在前台出现约 0.1 秒，`lsappinfo` 查不到它的名称和 bundleID。
- 切回原程序的方式：
  - `open -b <bundleID>`：约 40 毫秒。
  - cua-driver `bring_to_front`：约 0.5–1.6 秒（需要核对窗口）。
  - App 自己调用 `NSRunningApplication.activate` 无效：macOS 14 起，只有当前前台程序主动让出，其他程序才能被激活。
- `open -b` 会在系统找不到该 bundleID 对应的 App 时失败。例如程序仍在运行，但它所在位置的 App 已被替换为另一个 bundleID 的版本。此时需要改用 `bring_to_front`。
- 查询前台程序用 `lsappinfo front` 加 `lsappinfo info -only bundleid,pid <ASN>`，共约 10 毫秒，不需要权限。不使用 `NSWorkspace.frontmostApplication`，因为没有 run loop 时它可能返回旧值。
- Chrome 在后台时，点击标签页的关闭按钮同样有效。

### 10.3 额度页结构

样例见 `Tests/AgyCoreTests/Fixtures/`。

- 网页内容区的范围不固定：有时包含侧边栏、对话输入框等背景内容（约 62 个元素，改版后约 72 个），有时只有设置面板（约 33 个，改版后约 34 个）。解析时以额度面板的标题（"Usage"，改版前是 "Models & Usage"）为锚点，不依赖位置。
- 每个分组的结构：标题（AXHeading）→ "Weekly Limit Remaining" →（说明文字）→ "NN%" → "Five Hour Limit Remaining" →（说明文字）→（"NN%"）。满额时没有说明文字；周额度用完时，5 小时那一行没有百分比。
- 说明文字的六种开头（必须出现在对应的行）：

  | 行 | 开头 | 状态 | 句中的时间 |
  |---|---|---|---|
  | 周额度 | `You have used some of your weekly limit, it will fully refresh in` | 用了一部分 | 周额度恢复 |
  | 周额度 | `You have hit your weekly limit, it refreshes in` | 已用完 | 周额度恢复 |
  | 周额度 | `You have hit your 5-hour limit, so the weekly limit does not currently apply.` | 有剩余（照常有百分比，看板上变灰） | 5 小时额度恢复 |
  | 5 小时 | `You have used some of your 5-hour limit, it will fully refresh in` | 用了一部分 | 5 小时额度恢复 |
  | 5 小时 | `You have hit your 5-hour limit, it will refresh in` | 已用完 | 5 小时额度恢复 |
  | 5 小时 | `You have hit your weekly limit, the 5-hour limit does not currently apply.` | 暂不适用（没有百分比） | 周额度恢复 |

  - 两句 "does not currently apply" 也以 "You have hit your" 开头。以前只看这个开头就判为用完，2026-12-07 两个号 5 小时额度用完时，还剩 41% 和 50% 的周额度被显示成"已用完"，倒计时也是 5 小时额度的。现在逐句核对，并核对所在的行，没见过的写法一律报错。
- 百分比四舍五入：说明文字为 "used some" 时也可能显示 `0%` 或 `100%`。判断是否用完要看说明文字（"You have hit your weekly limit"）。
- 相对时间的写法包括 `6 days, 10 hours`、`1 day, 1 hour`、`4 hours, 4 minutes`、`1 hour, 20 minutes` 和只有分钟的 `23 minutes`。
- 套餐说明文字可以区分等级：
  - 5x："You can upgrade to a higher Google AI Ultra plan to receive the highest rate limits."
  - 20x："You are subscribed to the best Google AI plan."
- 套餐名的读法有两种，解析器都认：
  - 2026-11-30 的样例："Your plan:" 和 "Google AI Ultra" 是两个元素；
  - 2026-12-06 用 elements 格式实际读到的：合成一个元素 "Your plan: Google AI Ultra"，前面多了标题 "Plan"。
  - 之前只认第一种，所以网页查询一直识别不出等级（快照里没有 `plan` / `detectedTier`），等级只能靠手动标记，等级不一致的提示也不会出现。修复后实测一个 20x、一个 5x 号都识别正确。
- 两组额度都用完时，页面顶部有 "Model quota reached" 横幅，带绝对日期的恢复时间，格式随系统区域设置变化。未使用。
- "选择模型"下拉菜单中的 "View Usage" 是紧凑格式，没有套餐信息和说明文字，无法区分四舍五入的 0% 和真正用完。未使用。
- 首次访问：没有打开过网页版的账号，第一次打开时设置面板常常不出现（有时会弹出公告，或展开"选择模型"菜单），重新打开一次即正常。实测约七成账号需要重开一次。之后每次都能一次成功。
- 页面上的问候语和账号按钮包含真实姓名。采集样例时，姓名和邮箱都要脱敏。
- 页面上有 "Refresh quota and credits data" 按钮，按约束不点击。
- 2026-12-21 改版（实测两个 5x 号、一个 20x 号）：
  - 设置面板的侧栏改为分组（PREFERENCES / AGENT / SYSTEM），原来的 "Models" 拆成 "Models" 和 "Usage" 两页。额度在 "Usage" 页，地址改为 `settingsScreen=Usage`。
  - 旧地址 `settingsScreen=Models` 现在打开模型设置（Orchestrator / Executor 模型），没有额度。0.4.3 及之前的版本因此找不到额度面板，每个号都报"额度面板没有打开"。
  - 面板标题从 "Models & Usage" 改为 "Usage"（读到的标题连着刷新按钮的文字："Usage Refresh quota and credits data"），说明文字改为 "Manage your plan, model quota, and credits."。
  - 分组标题、额度行、说明文字、百分比、套餐文字都没有变化。账号按钮仍在面板标题前面，再往前的标题变成侧栏的 "SYSTEM"。
  - 加载过程中，侧栏和 "Usage" 标题出现时，额度分组的位置先是一个 "Model Quota" 标题，额度数据到了才换成两个分组。页面加载完时，末尾会短暂多出一句 "Usage settings loaded"（读屏播报）。都不影响解析。
  - 解析器两个标题都认，以防新版是分批上线的。去掉刷新按钮的文字后必须和标题完全一致，不按前缀判断：设置里还有一页就叫 "Models"。

### 10.4 页面读取方式

- 使用 `get_window_state` 的 `tree_format: "elements"`。输出是标准 JSON；每个元素有 `element_index`（在列表中的位置）和 `parent_index`（真实的上级元素）。
- 网页内容区：顺着 `parent_index` 向上能到达 AXWebArea 的元素。结果与 cua-driver 自带的 `in_web_content` 标记一致；标签页的上级是窗口本身，不会被算进来。
  - 不能用 `depth` 或 markdown 树的缩进判断：两种格式都省略没有名称的容器，标签栏和内容区的元素可能处于相同层级。
  - 交叉核对：算进内容区的每个元素，`in_web_content` 都必须为 true，否则这次读取作废。不能按角色排除元素，因为网页本身也会包含 AXRadioButton。
- 标题（AXHeading）和链接（AXLink）下各有一个文字相同的 AXStaticText，解析时跳过。
- 元素文字：AXStaticText 的文字在 `value` 中，标题、按钮和链接的文字在 `title` 中。其他元素的 `value` 不一定是字符串。
- 标签页是 `subrole` 为 AXTabButton 的 AXRadioButton。新开的标签页 `selected` 为 true。标题形如 "Antigravity - Memory usage - 271 MB"，比较前要去掉 " - Memory usage" 及之后的部分。网页内的 ARIA 选项卡也可能是这种角色，识别浏览器标签页时要排除网页内容中的元素。
- 识别自己的标签页：打开前不存在、并且只有一个标签页的窗口。Chrome 的气泡、菜单也会列为窗口，但其中没有标签页。
- 关闭标签页：
  - 关闭按钮是 `parent_index` 指向该标签页的 AXButton "Close"，用它的 `element_token` 点击，后台点击即可。
  - token 只在同一 session 的下一次 `get_window_state` 之前有效。读取后要立即点击；`get_window_state` 和 `click` 必须使用相同的 `session`。
  - 点击返回 `"effect": "unverifiable"`，需要重新读取，确认标签页（或整个窗口）已经消失。
- cua-driver 返回 `elements_complete: false` 时，额度部分仍然完整。
- 读取一个 Chrome 窗口约 0.1–0.2 秒（不截图）。一次网页查询约 0.5–3 秒出现新窗口，其余时间主要花在页面加载上。

### 10.5 本地 agy 的 statusLine

- `agy -p` 模式不调用 statusLine，只有交互模式会调用；交互模式要求 stdin 和 stdout 是终端。
- statusLine 命令由 shell 执行，继承 agy 的环境变量。
- JSON 的变化过程：
  - 约 0.13 秒：`agent_state` 为 `authenticating`，没有邮箱（已登录也是如此）；
    - 保存的 token 已过期（约 1 小时没用 agy）时，agy 先联网刷新 token，`authenticating` 会持续约 5 秒：2026-12-05 实测，0.2 秒读到 token（已过期），5.1 秒刷新完成并认证。日志依次为 `keyringAuth: loaded token … expired=true`、`token refreshed`、`ChainedAuth: authenticated via keyring`；
  - 约 0.5 秒：`initializing`，有邮箱，`quota` 为 null；
  - 约 3.4–4.7 秒：出现 `quota`，四个编号齐全，`plan_tier` 为空。
- `quota` 的格式：`{"gemini-weekly": {"remaining_fraction": 0.955, "reset_time": "…", "reset_in_seconds": 601291}, …}`。编号为 `gemini-weekly`、`gemini-5h`、`3p-weekly`、`3p-5h`，可能带 `disabled`。
- 未使用过的额度：`remaining_fraction` 为 1，`reset_time` 为 `1970-01-01T00:00:00Z`，表示没有恢复时间。
- 恢复时间从这一轮第一次使用起固定，之后再用也不往后推。2026-12-07 实测同一个号：04:33 读到 Gemini 周额度剩 77.9%、`reset_time` 为 12-13 02:45:51，5 小时额度剩 41.0%、06:26:43；中间一直在用 agy，05:09 再读，剩余降到 75.0% 和 27.4%，两个 `reset_time` 都没变（按 `reset_in_seconds` 推回去为同一时刻）。所以上次查到的恢复时间在到达之前一直有效（6.1）。
- 结束 agy：
  - 只发送一次 SIGINT 无法退出；在终端中按两次 Ctrl-C 约 5.4 秒退出；
  - SIGTERM 后 1–4 秒正常退出，用户配置的 MCP 子进程一并关闭；SIGKILL 会让这些子进程残留；
  - 正常退出时，日志以 `Language server shutting down`、`CLI program exited, shutting down` 结尾；
  - 启动 agy 的进程退出、虚拟终端的 master 端关闭后，agy 和它的 MCP 子进程继续运行（由 launchd 接管），不会自己退出。此时发送 SIGTERM，约 0.8 秒正常退出，子进程一并关闭（2026-12-04 实测）；
  - 2026-12-04 发现：App 在查询期间退出，留下的 agy 最长运行了近两天，日志里没有退出记录（从未收到 SIGTERM）。切换账号时它被检测为"agy 命令行"，用户找不到对应的终端。因此加了 §4.3 第 5、6 步；
  - 官方没有只对单次启动关闭 MCP 的设置。`agy mcp disable` 会永久修改用户配置，不使用。
- 实测耗时：只确认账号 0.7 秒，确认账号并查询额度 3.7 秒（之后 agy 在后台退出）。结束后没有残留的 agy 进程、MCP 子进程或临时文件夹。读到的额度与 `/usage` 一致。
- `agy -p "/usage" --output-format json` 需要 8–11 秒，结果在 `command.data.groups[].buckets[]` 中，包含 `remaining_fraction`、`reset_time` 和与网页相同的英文说明，但没有邮箱。ACP 的 `initialize` 返回中也没有邮箱。

### 10.6 登录与登出

现在用的 `agy login --no-browser`（2026-12-14 实测 agy 1.5.30、Antigravity.app 2.40.0）：

- 当天上午在 Antigravity.app 中登录后，`~/.gemini/` 下多了一个空文件 `antigravity-unified-session`（"unified Google session" 的标记，Antigravity.app 的日志写着 `Unified sign-in chose "g1-ultra-tier"`）。此后 `agy acp --login` 不打印链接，直接输出 `Error: unified Google session is active; run 'agy login' to sign in again`，退出码 1。本工具当时的切换因此失败。不删这个文件来绕过（§2）。
- agy 1.5.28 起有顶层的 `agy login`（参数 `--no-browser`、`--status`）和 `agy logout`。
- `agy login --no-browser` 的输出：先是 `Open this URL in a browser to sign in with Google:`，空一行后是缩进两格的链接，再空一行是 `Paste the authorization code (or full callback URL) and press Enter:`，然后等待输入。不打开浏览器。链接和 `acp --login` 的一样：`accounts.google.com/o/oauth2/auth`，带 `prompt=consent`，回调地址 `https://antigravity.google/oauth-callback`。
- 不输入授权码（EOF）：输出 `Error: login cancelled: no authorization code was entered`，退出码 1，原来的登录不变。
- `agy login --status`：不启动 MCP、不写日志文件。token 有效时约 0.9 秒，已登录输出 `Signed in as <邮箱> (Google OAuth).`（退出码 0）；未登录时退出码 1。2026-12-19 实测与程序字符串核对（agy 1.6.1）：
  - 真实的未登录模板包括 `not signed in; run '%s login' to sign in`、`not signed in (%s); run '%s login' to sign in` 与 ``not signed in; run `%s login` to sign in first``；
  - 当保存的 `access_token` 过期时，`agy login --status` 会联网请求 `https://oauth2.googleapis.com/token` 校验/刷新凭据；代理波动、断网或凭据存储初始化失败时同样以退出码 1 退出，错误模板包括 `could not verify saved credentials: %w`（如 `Error: could not verify saved credentials: Post "https://oauth2.googleapis.com/token": ...`）与 `failed to initialize token storage: %w`。因此不能把所有退出码 1 一律判为未登录，须按输出区分未登录与报错：允许 `not signed in (<非报错限定语>)` 搭配同句或换行 `run agy login` 引导提示（如 `Google OAuth`、`token expired`，不论是否带 `Error: ` 前缀）判为未登录，但无引导提示的未知括号内容，或括号/提示中含网络、代理、钥匙串、I/O、HTTP 4xx/5xx、OSStatus、Go/POSIX 哨兵错误或非 ASCII 报错信号时仍按报错处理；
  - 不支持参数/子命令格式为退出码 2 + `Error: flags provided but not defined: ...`（复数 `flags`）与 `Error: unexpected argument "<name>".`；
  - 解析 `agy login` / `agy login --status` / `agy logout` 输出前先按 Unicode 标量语义剥离 ANSI 终端控制序列（7/8 位 CSI、OSC 与 `tput sgr0` 等 nF 序列），并在提取登录链接时拒收仍含控制字符的半截输出，避免 `CLICOLOR_FORCE=1` 等强制着色输出干扰链接、邮箱、错误原因提取与状态分类。
- 同日用本工具（改用 `agy login --no-browser` 后的 Debug 版）切换成功：在目标账号的 profile 中授权、粘贴授权码，之后 `agy login --status` 显示目标账号。`antigravity-unified-session` 一直在，没有变化：有这个标记时 `agy login` 照常可以换号。`agy login` 不在 agy 的日志文件夹中写日志。
- 成功时 agy 打印的那一句没有直接看到，按 agy 程序中的字符串推断为 `Signed in as <邮箱>.`。退出码为 0 但认不出邮箱时，改用 `--status` 取邮箱（8.1 第 7 步）。系统日志会写明这次走的是哪一种（`Read the email from agy's success line` 或 `… read it from agy login --status`），下次切换后据此确认。

以下是 v0.3.3 及以前使用的 `agy acp --login`：

- `agy acp --login` 的输出：stdout 先输出 `Open this link in a browser to log in with Google:`，空一行后是缩进两格的链接，再空一行是 `Then paste the authorization code, or the full URL of the page you land on, and press Enter:`，然后等待输入。stderr 为空。
- 链接为 `accounts.google.com/o/oauth2/auth`，带 `prompt=consent`，回调地址为 `https://antigravity.google/oauth-callback`。回调页有"复制授权码"按钮。
- agy 1.5.21 起，`acp --login` 打印链接后约 0.02 秒，会通过 PATH 中的 `open` 在默认浏览器中打开链接。它不读取 `BROWSER` 环境变量，也没有选择 profile 的参数。
- 已登录 A 账号时运行 `agy acp --login`：

  | 操作 | 输出 | 退出码 | 之后的登录 |
  |---|---|---|---|
  | 不输入授权码（EOF） | `login cancelled: …` | 1 | 仍是 A |
  | 输入错误的授权码 | `couldn't log in: token exchange failed: oauth2: "invalid_grant" "Malformed auth code."` | 1 | 仍是 A |
  | 在 B 账号的 profile 中授权，粘贴正确的授权码 | `Logged in as <B>.` | 0 | B |

- CLI 登录后，Antigravity.app 的设置页显示同一个邮箱：两者共用一份登录。
- 2026-12-04 一次切换后，目标账号的窗口里有两个登录页：用户用过的在前，没动过的在后。2026-12-05 实测没有复现（agy 的登录页开在别的窗口，被认出并关掉）。可能的经过：没读出 Chrome 的标签栏（当时任何一个窗口读失败都会整体放弃），或者 agy 的页面在约 1.5 秒的查找时间之后才出现；于是我们的页面先打开，agy 的页面随后落进刚用过的目标账号窗口。当时没有日志，无法证实，因此当时加了读不出的窗口就跳过、以及系统日志。现在 agy 不再自己打开登录页，关标签页这一步已经去掉，这个问题也就不存在了。
- agy 会话退出后，会在后台启动更新程序 `agy --bg-updater --app_data_dir=antigravity-cli --gemini_dir=.gemini`（父进程为 launchd），约 2 分钟后自己退出（2026-12-05 实测 113 秒）。它把新版本下载到 `~/.local/bin/.new.tar.gz`；下次启动 agy 时，旧程序改名为 `agy.<数字>.old`，换上新版本（同日从 1.5.24 更新到 1.5.25）。冲突检查原来只看进程名，把它误报为"agy 命令行"。
- 终端中输入的授权码不会出现在 agy 的输出中。
- 交互模式中的 `/logout` 立即清除凭据，没有二次确认。ACP 的 `logout`（`initialize` 之后发送）返回 `{"result":{}}`，同样立即清除。
- 未登录时运行 `agy -p`：打印登录链接，等待 60 秒（浏览器回调或粘贴授权码），超时后退出。
- 脱敏后的链接（参数替换为"…"）被点开会得到 Google 的 400 错误。只能展示当前这一轮的真实链接。
- 2026-12-20 实测（agy 1.6.1）：在 Antigravity.app 中退出登录后，`agy login --status` 也显示未登录，`~/.gemini/antigravity-unified-session` 也不在了。v0.4.2 及以前把"未登录"当成确认失败、保留原记录，于是看板底部提示"agy 没有登录"，那一行却仍标着"已登录"。之后改为确认出未登录就清除当前账号（8.3）。
- Antigravity.app 的网页控件只响应前台点击：cua-driver 的后台点击无效，需要 `"delivery_mode": "foreground"`。

### 10.7 网络不稳时的"未登录"（2026-12-20）

- 现象：Antigravity.app 有时一打开就是欢迎登录页，⌘Q 重开又显示已登录；同一晚，看板刷新当前账号时显示"agy 没有登录"，而 `agy login --status` 显示已登录。
- Antigravity.app 两次显示欢迎页的启动（语言服务器日志每次启动都会被覆盖，用后台脚本逐次复制下来）过程相同：`has_token=true`（本机的登录还在）→ 请求 `https://www.googleapis.com/oauth2/v2/userinfo` 得到 `EOF` → `get_auth_status valid=false` → 欢迎页。同一秒，Clash 的日志里这条请求经 `Google` 分组的中转节点连接超时。网络正常的那次启动是 `valid=true`。
- 这两次启动时，没有本工具启动的 agy 在运行。本工具不结束 Antigravity 的进程，也不读写凭据。
- agy 同理：保存的 token 约 1 小时过期，之后启动要先联网刷新、确认身份。网络不通时 statusLine 一直停在 `authenticating`，超过 15 秒就被判为未登录，是误报。因此 §4.3 第 3 步改为先用 `agy login --status` 确认。
- 排查方法：出现欢迎页时先别关 App，复制 `~/Library/Logs/Antigravity/language_server.log`，看有没有 `userinfo` 的 `EOF` 和 `valid=false`，再对照 Clash 同一时刻的报错。
