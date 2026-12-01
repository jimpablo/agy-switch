# AgySwitch 设计文档

> 状态：v1 设计中 · 最后更新：2026-11-30
> 平台：仅 macOS（Swift + SwiftUI），暂不考虑开源与跨平台。

## 1. 目标

v1 只做两件事：

1. **统一查看**多个 Google AI Ultra 账号的 Antigravity 额度：Gemini、Claude/GPT 两组，各自的周额度和 5 小时额度，并标注"查询于 X 前"。
2. **切换**本地 agy（CLI 与 Antigravity.app 共用登录态）的登录账号，走官方登出/登录流程。

明确**不做**：自动刷新、低额度提醒、额度用完自动切换。

**形态（用户决定，2026-11-30）**：

- 普通的窗口 App：打开后是一个看板，所有账号一目了然。**不做**菜单栏托盘。
- **不提供 agent 接口**：原计划的 `agyq` 命令行 + SKILL.md 取消。额度只在 App 里查，不交给 agent（agent 驱动浏览器查询不稳定，也没有必要）。

### 看板界面（用户确认，2026-11-30）

参考用户提供的截图：每个账号一行，从左到右是账号、4 条额度、查询时间和操作。具体约定：

- **账号**：邮箱；下面一行小字是会员等级（`5x` / `20x`，没识别出来时显示"等级未知"）。
  - 不放头像：Chrome profile 的头像存在 Chrome 自己的文件里，按 §2 不读取；也不向 Google 请求头像。
- **额度**：4 条，顺序和官方 agy 一致：`Gemini weekly`、`Gemini 5h`、`Claude/GPT weekly`、`Claude/GPT 5h`（用户决定，2026-11-30：标签用英文；曾短暂改成先 5h 再 weekly，后来改回和官方统一）。显示**剩余**（和官方一致），带进度条。
  - 正常：`剩余 56%`。
  - 数字和官方网页一样，只显示四舍五入后的整数；本地 agy 给的精确小数也同样四舍五入，两种来源一致。
    ~~四舍五入成 0% / 100% 时显示 `<1%` / `>99%`~~（2026-12-01 用户反馈"网页明明是 100，这里却是 >99"，改为和网页一致）。"已经用过一点"由恢复倒计时体现：没用过的窗口没有倒计时。
    待核对：网页是四舍五入还是向上 / 向下取整。可以在同一时刻对比当前账号的网页数字和 agy 的精确小数。
  - 已用完（按说明文字判断，不看数字）：红色"已用完"。
  - 周额度用完后的 5 小时额度：灰色"暂不适用"。
  - 剩余不到 20%：橙色。只是颜色提示，不弹提醒（v1 不做低额度提醒）。
  - 有恢复时间就显示倒计时：超过 1 天 `2d7h`，不到 1 天 `4h23m`，不到 1 小时 `23m`；鼠标停留时显示大概的恢复时刻。过了恢复时间显示"可能已恢复"。
  - 额度数值不推算，始终显示上次查到的值；倒计时只是"距离保存的恢复时间还有多久"。
- **右侧**："X 分钟前"，下面一行是额度的**来源**（带地球图标的"网页"，或带终端图标的"agy CLI"，用户要求，2026-12-01）；然后是刷新按钮、**切换按钮**（每行直接可点；当前登录的号显示灰色的"已登录"）、"…"菜单（修改等级、删除账号）。
- **顶部**：刷新全部、添加账号两个图标按钮。点 + 打开"添加账号"窗口，顶部分段选择"登录添加 · CLI 查额度"（默认）或"手动添加 · 网页查额度"（见 8.1 节）。刷新全部进行中，左边显示小转圈和"正在刷新 3/20"（不带按钮底），"刷新全部"换成"停止"按钮；启动时确认当前账号，显示"正在确认当前账号…"。
  - 刷新全部两次查询之间等 3–5 秒时，下一个要查的号在查询时间那里显示倒计时"3 秒后查询"（用户要求，2026-12-01："间隔等待的账号上显示倒计时更直观"）；其余排队的号显示时钟图标。
  - 2026-12-01 改：原来把进度条、文字和"取消"放在同一个工具栏胶囊里，显得挤，进度为 0 时进度条只剩一个蓝点（用户反馈）。
- **不排序**（用户决定，2026-11-30："先不做排序，简单点"）：账号固定按添加顺序显示。
- 当前登录的号整行淡色高亮，右边的按钮显示"已登录"（鼠标停留时显示确认时间），不置顶（同上，"标记上就行"）。
- 正在查额度的那一行整行淡黄色（用户要求，2026-12-01："全部刷新时正在刷新哪个给个颜色标记更直观"）。单个刷新也一样；正在查的就是当前号时，黄色优先于淡蓝色。
  ~~邮箱下面再加"当前"标记~~：2026-12-01 用户决定去掉，"切换那里已经显示了已登录"。
- 查询失败时，在该行写明原因和下一步。例如面板没打开 → "请先在该账号的 Chrome 里手动打开一次网页版 agy"，旁边是"在 Chrome 里打开"按钮。
- 不使用 Antigravity 的官方图标。

## 2. 合规与安全规则（硬性，不可配置）

- 不读、不复制、不写入任何 OAuth token、Keychain 条目、agy 的凭据文件。
- 不直接调用任何 Google 接口；网页上的数据只通过"打开官方页面并读取显示内容"获得。
- 不读取 Chrome 的任何文件（包括 `Local State`、Cookie），不开启 Chrome 远程调试；用哪个 profile 由 Chrome 根据 `--profile-email` 自己决定。
- 读取页面时只看网页内容区，不读菜单、书签、历史记录、profile 名称。
- 页面上任何按钮都不点（包括页面自带的刷新按钮），只做：打开 → 读取 → 关闭自己打开的标签页。
  - "自己的标签页"也包括：切换账号时，本工具启动的 agy 为这次登录打开的那个登录页（用户要求，2026-12-01，见 8.1 节）。只读标签栏、不读它的页面内容；同样按"打开前后对比、位置数量对得上、标题像 Google 登录页"认出来才关，认不准就不关。
- 切换账号只能由用户在界面上手动发起，每次都需要用户在浏览器里亲手授权；不向 agent 提供切换接口。
- 同一时间只有一个 agy 账号处于登录状态，不并行运行多个账号。
  - "自己的标签页"也包括：切换账号时，本工具启动的 agy 为这次登录打开的那个登录页（用户要求，2026-12-01，见 8.1 节）。只读标签栏、不读它的页面内容；同样按"打开前后对比、位置数量对得上、标题像 Google 登录页"认出来才关，认不准就不关。
- 代码仓库和测试数据只使用虚构邮箱（`@example.com`），不提交任何真实账号信息。

## 3. 额度数据来源

| 来源 | 能查哪个号 | 方式 |
|---|---|---|
| 官方网页 | 任意已登记账号 | 在该账号的 Chrome profile 打开 `https://antigravity.google.com/remote?settingsOpen=true&settingsScreen=Models`，读取页面文字 |
| 本地 agy | 仅当前登录的号 | 以交互模式启动 agy，临时挂一个 statusLine 命令，读它收到的 JSON（不消耗额度、不产生对话） |

网页额度页显示的是**浏览器 profile 登录的账号**，与本地 agy 当前登录哪个号无关。

**分工（用户决定，2026-11-30）**：当前登录的号走本地 agy，其他号走网页。

| | 网页 | 本地 agy（statusLine） |
|---|---|---|
| 速度 | 每个号约 10–15 秒，要开关浏览器标签 | 约 8 秒（约 4 秒拿到数据 + 约 4 秒等 agy 正常退出），不开浏览器 |
| 邮箱 | 页面上有 | 和额度在同一份 JSON 里（`email`） |
| 百分比 | 整数（`56%`） | 小数（`remaining_fraction: 0.8554`） |
| 恢复时间 | 相对文字，需推算 | 精确时间点（`reset_time`） |
| 套餐 / 等级 | 有 | 没有（`plan_tier` 实测为空） |

**本地 agy 用 statusLine，不用 `/usage`（2026-11-30 实测后决定）**：

- statusLine 是官方功能（文档：https://antigravity.google/docs/cli/statusline/）。agy 交互模式启动时，把状态 JSON 通过 stdin 交给 statusLine 命令，其中有 `email` 和 `quota`。
- `--settings` 临时指定 statusLine，只对这一次启动生效、不保存，用户自己的 statusLine 配置不受影响。
- `--log-file` 把这次启动的运行日志写进本工具的临时文件夹，用完一起删掉（用户决定，2026-12-01）。不加的话，agy 每次启动都在 `~/.gemini/antigravity-cli/log/` 留一个 `cli-*.log`，越积越多。
- 不会留下会话记录：只启动、不发消息，agy 不生成会话（2026-12-01 实测，`agy conversations list` 前后条数相同）。
- 邮箱和额度在同一份数据里，额度一定记到 agy 实际登录的号上。`agy -p "/usage" --output-format json` 不给邮箱，只能假设"当前账号"没变，而且要 8–11 秒。
- `quota` 的格式：`{"gemini-weekly": {"remaining_fraction": 0.955, "reset_time": "…", "reset_in_seconds": 601291}, …}`，四个编号 `gemini-weekly`、`gemini-5h`、`3p-weekly`、`3p-5h`，可能带 `disabled`。
- 还没用过的额度：`remaining_fraction: 1`，`reset_time` 为 `1970-01-01T00:00:00Z`，表示"没有恢复时间"，不能当真实时间使用。
- 查询本身会启动一个 agy 进程；刷新和切换互斥，切换前检测"agy 是否在运行"时，本工具自己的 agy 已经退出。

## 4. 网页额度查询流程（WebQuotaProbe）

每个账号都走同一套固定流程，不经过任何 AI 模型：

1. 取得全局锁（同一时间只查一个号）。
2. 检查冷却时间：最近查过则直接返回缓存（带查询时间），除非显式要求强制刷新；强制刷新仍有最小间隔。
3. 记录 Chrome 当前的窗口和标签页，然后执行
   `open -g -na "Google Chrome" --args --profile-email=<邮箱> <额度页 URL>`。
   - Chrome 按邮箱找到对应的 profile：已有窗口就在其中新开一个标签页，没有窗口就新开一个窗口。
   - 邮箱不属于任何 profile 时，Chrome 会忽略这个参数，在最近使用的 profile 里打开；第 6 步的邮箱核对会发现这种情况，此时标记"找不到该邮箱对应的 Chrome profile"。
   - **后台查询，不抢焦点（用户要求，2026-11-30）**：`-g` 挡不住 Chrome 自己切到前台，所以 `open` 前记下最前面的程序（`lsappinfo`），打开后每 0.1 秒看一次，Chrome 一抢到前台就用 `open -b <原程序的 bundleID>` 切回去（FocusRestorer）。
     - 最多等 10 秒；还过之后再盯 3 秒（Chrome 会再抢一次），最多还 3 次。
     - 原来就在 Chrome 里、或者用户自己切到了别的程序：不管。没有 bundleID 的临时程序忽略。
     - 仍会有不到半秒的闪动，这期间按下的键可能落进 Chrome。
     - 用户在 App 里实测通过（2026-11-30）。
4. 定位新开的标签页，轮询网页内容区，直到出现 "Models & Usage"（超时约 20 秒）。
   - 出现登录页、条款同意、验证码、身份验证等 → **立即中止**，标记"需要手动处理"，不做任何操作。
   - 超时仍没有出现设置面板 → 关闭自己的标签页，重新打开一次；仍失败则标记"额度面板没有打开"，并提示用户"请先在该账号的 Chrome 里手动打开一次网页版 agy，完成首次设置"。
     （原因：没登录过网页版 agy 的账号，第一次打开会先出现首次使用的弹窗 / 公告，设置面板不会自动打开；访问过一次后即恢复正常。）
5. 读取网页内容区：账号邮箱、套餐、每个分组的周额度 / 5 小时额度（百分比 + 说明文字）。
   v1 只支持英文页面（用户的账号都是英文）：识别不到英文关键字时报"无法解析"，不猜测、不显示错误数据。
6. 核对页面邮箱与登记邮箱一致，不一致则丢弃结果。
7. 按下**该标签页自己的**关闭按钮（不使用 Cmd+W，避免误关）。
8. 保存快照，释放锁；"查询全部"时间隔几秒再查下一个号。

### 频率保护规则（用户决定，2026-11-30）

| 场景 | 规则 |
|---|---|
| App 里手动刷新某个号（网页） | 每次都真的去查；同一个号 1 分钟内重复点，直接显示刚才的结果 |
| App 里手动刷新当前登录的号（本地 agy） | 每次都真的去查；10 秒内重复点，直接显示刚才的结果（只为防止连点） |
| 刷新全部 | 按添加顺序逐个查，两次查询之间随机间隔 3–5 秒；1 分钟内查过的号跳过；可以中途取消 |

**刷新全部绝不并行**（用户决定，2026-11-30："尽可能安全地查"）：

- 安全：很多个账号在同一时刻、从同一台电脑访问，是最像"程序批量操作多账号"的样子，而这正是封号针对的。逐个查、有间隔，更接近正常人的节奏。
- 技术：cua-driver 每读一次就让旧 token 失效，并行读取会互相干扰，标签页关不掉；"打开后正好多出一个标签页"的认法也不成立；同时开二十个页面就要好几 GB 内存。
- 代价不大：20 个号约 4 分钟，在后台进行，每查完一个号那一行就更新。

**刷新和切换账号互斥**：查额度的流程靠"新出现的标签页"认出自己的标签页，切换时用户正在 Chrome 里登录，两件事同时做可能认错、甚至关掉登录用的标签页。所以切换窗口开着时不能刷新，刷新进行中也不能开始切换。

v1 不做自动刷新。App 启动时只确认"当前登录的是哪个号"（只看邮箱，不记额度，见 8.3 节）。以后可以在设置里加一个开关："当前登录的号定时自动刷新"（本地 agy，不消耗额度）。

## 5. 架构

```
AgyCore（Swift Package，纯逻辑 + 对外部程序的调用）
  ├ Models          账号、额度、快照等数据结构
  ├ AccountStore    账号表：邮箱 + 等级
  ├ QuotaPageParser 把页面文字解析成 QuotaSnapshot（纯逻辑，可单元测试）
  ├ PageReader      读取页面的接口（protocol）
  │   └ CuaDriverPageReader  v1 实现：调用 `cua-driver call ...`
  ├ WebQuotaProbe   第 4 节的固定流程
  ├ AgyStatusProbe  本地 agy 的 statusLine：当前登录的邮箱 + 额度
  └ SnapshotStore   快照存储

App/AgySwitch.xcodeproj   窗口 App（看板），依赖本地包 AgyCore
```

- App 工程（2026-11-30 建立，Xcode 27.2）：
  - 只做 macOS；Swift 6；默认在主线程（`MainActor`）上运行；签名用 "Sign to Run Locally"，不需要开发者账号。
  - 工程文件是 Xcode 27 的新格式 `project.xcproj`：纯文本，改了什么设置可以直接看 diff。
  - 本地包路径写成 `..`（相对 `App/`），不写死仓库文件夹名，换个文件夹名克隆也能用。
- **不开 App 沙盒**（2026-11-30）：
  - App 要运行 `/usr/bin/open`、`cua-driver`，以后还要运行 `agy`，并且要写 `~/Library/Application Support/AgySwitch/`。
  - 开着沙盒，这些操作会被拦住，或者被改到沙盒自己的文件夹里。
  - 本工具只在本机自用、不上架 App Store，不需要沙盒。

- 页面读取在 v1 交给 cua-driver 执行（依赖 CuaDriver.app 在后台运行，系统权限挂在它身上，本工具无需申请权限）。
- 通过 `PageReader` 接口隔离，以后可替换为自己用 `AXUIElement` 实现的读取。
- 数据存放于 `~/Library/Application Support/AgySwitch/`（`accounts.json`、`snapshots.json`）。

## 6. 数据格式示例

### 6.1 额度快照（`snapshots.json` 中的一条）

页面上有两个分组，每组各有周额度和 5 小时额度：

| 分组（页面原文） | 包含的模型 |
|---|---|
| `Gemini Models` | Gemini 系列与 Orchestrator |
| `Claude and GPT models` | Claude Opus 5.5、Claude Sonnet 5.5、GPT-OSS 120B |

下面的示例覆盖实测见过的三种情况：

1. **用了一部分**：有百分比，也有说明文字。
2. **满额、还没用过**：有百分比，没有说明文字。
3. **周额度用完**：周额度为 0%；5 小时那一行没有百分比，说明文字是 "the 5-hour limit does not currently apply"。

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

来自本地 agy 的快照格式相同，只是 `source` 为 `"agyCLI"`，比例保留原始小数（如 `0.95525706`），`reset.precision` 为 `"exact"`，并且没有 `plan`、`detectedTier` 和 `detail`（statusLine 不给套餐和说明文字）。

约定：

- `remainingFraction` 是 0–1 的比例：网页上的 56% 存成 0.56，本地 agy 的值原样保存，显示时再换算成百分比。
- `status` 表示这条额度现在能不能用：`available`（满额或用了一部分）、`exhausted`（已用完）、`notApplicable`（周额度用完后 5 小时额度暂不适用）。网页来源**按说明文字判断，不看百分比**：百分比是四舍五入的，实测见过显示 `0%` 但说明文字是 "used some" 的情况（并未用完）。本地 agy 来源的比例是精确值，直接按数字判断：`disabled` 为 true → `notApplicable`；比例 ≤ 0 → `exhausted`；否则 `available`。
- 字段值为空（`nil`）时，JSON 里直接省略这个键。上例中满额那一行没有 `detail` 和 `reset`，周额度用完时 5 小时那一行没有 `remainingFraction`。
- 时间只精确到秒：ISO 8601 格式不保存毫秒，所以生成快照时要先把 `fetchedAt` 取整到秒，否则存盘再读回来会和原值对不上。
- `reset.precision`：`approximate` = 查询时间 + 说明文字里的相对时间，只精确到小时或分钟；`exact` = 本地 agy 给出的 `reset_time`。5 小时额度"暂不适用"时不推算恢复时间：那句话说的是周额度什么时候恢复，不是 5 小时额度。
- 周额度用完时，页面原文后面还有一句关于 AI credits 的说明，示例里省略了；实际存储时 `detail` 保留页面全文。

### 6.2 账号表（`accounts.json`）

```json
[
  { "email": "alice@example.com", "tier": "ultra5x" },
  { "email": "bob@example.com",   "tier": "ultra20x" }
]
```

账号表只存邮箱和等级，不存 Chrome profile 目录：打开页面时用 `--profile-email`，由 Chrome 自己找到对应的 profile。

会员等级（5x / 20x）**自动识别，用户可以手动改**（用户决定，2026-11-30，依据：实测所有号的识别结果全部正确）：

- 快照里记录页面显示的等级（`detectedTier`，由套餐说明文字判断，认不出则为空）。
- 账号表里的 `tier` 是最终采用的等级：还没设置时，用第一次查额度识别出的等级自动填入；用户手动改过以后以用户为准。还没设置时 JSON 里省略 `tier`，界面显示"等级未知"。
- 邮箱统一存成小写，比较时不区分大小写。
- 账号表的等级和最新快照识别出的等级不一致时，界面给出提示（例如订阅等级变了），但不自动覆盖。

## 7. ~~给 agent 的接口~~（已取消）

用户决定（2026-11-30）：不做 `agyq` 命令行和 SKILL.md，额度只在 App 里查。
由此简化：只有 App 一个进程会查额度，全局锁不需要跨进程；"agent 调用返回 15 分钟缓存"的规则也不再需要。

## 8. 添加账号与切换账号

**两者共用同一套登录流程**：添加账号 = 第一次登录这个号，切换账号 = 登录一个已经登记过的号。App 只有这一个入口，账号表只记录「邮箱 + 等级」。

### 8.1 登录流程 · 手动模式（v1）

1. 检测 Antigravity.app（bundle id `com.google.antigravity`）与 `agy` 进程是否在运行；在运行就提醒用户自行关闭，提供"重新检测 / 取消"。
   （实测：CLI 与 App 共用一份登录，CLI 登录后 App 设置页显示同一邮箱，所以登录会同时影响两者。）
2. 后台启动 `agy acp --login`，并保持这个进程不退出：链接里的 `code_challenge` 只对生成它的那个进程有效。
   **不需要先登出**：成功登录会直接覆盖旧登录；取消或失败时旧登录原样保留（实测）。
   **等用户点"开始登录"才启动**（2026-12-01）：agy 1.5.21 起，`acp --login` 一启动就会自己用 `open` 在默认浏览器（一般是最近用过的 Chrome 窗口）里打开登录链接。这是 agy 官方的做法，本工具不拦截（用户决定："官方 agy 自动跳那也不要给他改，要遵守官方"）；为了不在点 + 或"切换"的一瞬间就跳浏览器，窗口先说明接下来会发生什么，用户点"开始登录"才启动。取消、或在添加窗口里换到"手动添加"，回到这一步。
3. 从输出中取出官方登录链接，界面显示 [复制链接]。agy 打开的不是目标 profile 时，用户可以复制链接粘贴到对应 profile，或者（切换时）点下面的按钮在目标 profile 里重新打开。
   切换到已登记的账号时，拿到链接后**自动**在目标账号的 profile 里再打开一次（即 `open -na "Google Chrome" --args --profile-email=<邮箱> <链接>`，切到前台），界面上还有 [重新打开]（用户要求，2026-12-01："切换时 profile 和账号都能对应上，跳转时自动对应的账号 profile"）。
   抢不到 agy 前面：agy 打印链接和调用 `open` 几乎同时（实测相差约 0.02 秒），而我们要先读到链接才能打开。
   **agy 自己打开的那个登录页由本工具关掉**（用户要求，2026-12-01："避不开的打开了其他 profile 的 tab 可以帮忙自动关掉吗"）：
   - 点"开始登录"后、启动 agy 之前，记下 Chrome 每个窗口的标签页标题；
   - agy 打开登录页后，找出新多出来的那一个（和查额度认自己的标签页同一套规则，代码在 `ChromeTabs`）；
   - 位置、数量对得上，标题像 Google 登录页（`Sign in - Google Accounts`、`登录 - Google 账号`，或加载中的 `accounts.google.com/…`），才按它的关闭按钮；
   - 然后在目标 profile 里打开。最后只剩目标 profile 里的那一个登录页。
   - 认不准（标签页数量变了、标题不像登录页）、默认浏览器不是 Chrome、没装或没开 CuaDriver.app 时都不关，窗口里提示用户自己关。
   - 添加账号时不关：还不知道是哪个号，agy 打开的那个就是要用的。
4. 用户把链接粘贴到对应 profile 的标签页（或点上面的按钮），选账号、点"允许"，跳到 `https://antigravity.google/oauth-callback`，点"复制授权码"。
5. 用户把授权码粘贴到 App 的输入框，App 写入 agy 的标准输入。授权码只在内存中转交一次，不保存、不写日志。
6. 根据退出码和输出判断结果：

   | 结果 | 退出码 | 输出 |
   |---|---|---|
   | 成功 | 0 | `Logged in as <邮箱>.` |
   | 取消（没有输入授权码） | 1 | `login cancelled: no authorization code was entered` |
   | 授权码错误或过期 | 1 | `couldn't log in: token exchange failed: …` |

   失败时提示原因，旧账号保持登录，可以直接重试。
7. 成功时，邮箱以 `Logged in as` 为准，不需要用户输入：
   - **新邮箱**（添加账号）：记入账号表，等级先留空，随后自动查一次额度，用识别出的等级填入（见 6.2 节）；认不出时再请用户选择。
   - **已登记的邮箱**：直接记为当前账号。如果这次是从某个账号点的"切换"，而登录上的邮箱不同，就明确提示"登录的不是目标账号"。

说明：

- 不需要选 Chrome profile。以后查额度、切换时，用 `--profile-email=<邮箱>` 打开页面，由 Chrome 自己找到对应的 profile。
- 添加一个号就是登录一次这个号。所以第一次登记 N 个号要走 N 次登录，最后登录的那个号会保持登录状态。可以按需逐个添加，不必一次加完。

- v1 的切换流程不包含登出。以后如果需要"登出"按钮，用 ACP 协议的 `logout` 方法：启动 `agy acp`，先发 `initialize`，再发 `{"method":"logout","params":{}}`，返回 `{}` 即成功。这比操控交互界面输入 `/logout` 更稳定（两者都已实测，都会立即清除凭据）。

**实现（2026-11-30）**：

- `AgyLogin` 启动 `agy acp --login` 并一直开着，`AccountSwitch` 管整个流程；每行的"切换"按钮打开切换窗口。
- 第 1 步检测到 Antigravity.app 或 `agy` 进程（`pgrep -x agy`）在运行时，只提供"重新检测 / 取消"，不提供"仍然继续"：开着的程序可能继续用旧账号，甚至把旧账号的登录写回去。
- 授权码输入框不显示内容（SecureField），交给 agy 后立即清空。
- 关掉切换窗口 = 取消：关闭 agy 的标准输入，agy 输出 `login cancelled` 后退出。
- 当前账号存在 `current.json`；第一次通过本工具切换之前，看板上没有"已登录"标记。
- **添加账号有两种方法，都在 + 打开的同一个窗口里，顶部分段二选一**（用户要求，2026-12-01："手输入有些麻烦"；两种方法是做同一件事，并列放，不把手动输入藏进菜单）：
  - 两种方法的区别是**会不会切换登录**，查额度的方式也跟着不同（用户确认，2026-12-01："一个是直接切换登录了顺便就用 CLI 查额度，一个是不切换登录只通过 web 查额度，但都加到看板中"）。分段的名字直接写明："登录添加 · CLI 查额度"、"手动添加 · 网页查额度"，下面一行说明会不会切换。两种方法加好后都**马上查一次额度**（用户刚点了添加，不算自动刷新）。
  - **登录添加（默认）**：一次不指定目标账号的登录。
    - 只给"复制链接"：还不知道是哪个号，没法按邮箱打开 profile，由用户粘贴到这个号的 Chrome profile 里。窗口里不说"任何浏览器都行"：用户的习惯是每个 profile 登录各自的号（用户反馈，2026-12-01）。
    - 登录成功后按 `Logged in as` 的邮箱加进账号表，不用手输；邮箱本来就在表里时不重复添加，只是切换过去。
    - 登录后它就是当前账号，接着用 agy CLI 查额度（约 8 秒）。窗口里显示进度；可以先点"完成"，查询在后台继续。
  - **手动添加**：只加进看板，不改变当前登录；加好后关掉窗口，用网页查一次额度（不是当前账号，所以走网页，进度显示在那一行上）。
  - **前提不同**（用户提问后确认，2026-12-01）：
    - 手动添加要求 Chrome 里**已经有一个登录了这个号的 profile**：网页查询靠 `--profile-email` 让 Chrome 按邮箱找 profile，找不到时 Chrome 会悄悄用上次的 profile，页面上的邮箱对不上，查询报错。
    - 登录添加没有这个前提：链接在任何浏览器（甚至别的设备）里打开、登录这个号都行，当前账号的额度也只靠本地 agy。
    - 但切换走之后，这个号就不是当前账号了，再查它的额度要走网页，仍然需要对应的 Chrome profile。所以"每个号一个 Chrome profile"是查所有号额度的前提；没有的话，只能查到当前登录的那个号。开源时要在 README 里写明。
    - **目前只考虑这个理想情况**（用户决定，2026-12-01）：本机 Chrome 里每个号都有对应的 profile。没有 profile 的用户怎么用（比如同一个 profile 登录多个号、用 `authuser=` 区分）以后再说；App 里内嵌浏览器、或同时保存多个号的 agy 登录都不考虑（前者 Google 会拦截登录，两者实质上都是在保存多个号的登录凭据）。
  - 开始登录时先看本工具是不是正在刷新，再查"agy 是否在运行"（2026-12-01 全面检查时修正）：用 agy 查当前号额度时，`pgrep -x agy` 也会找到本工具自己的 agy，原来的顺序会误报"请先退出 agy 命令行"，应该提示"等刷新结束"。
  - 选到"登录添加"才启动 `agy acp --login`；切到"手动添加"就结束它，切回来重新拿新链接。授权码交出后不能再换方法。
  - 输入框会把中文输入法打出的全角字符（`＠`、`。`、`．`、全角字母）转成半角，去掉空白、转小写，并关闭系统的自动纠正（2026-11-30 用户反馈输入有问题后修正）。

### 8.2 登录流程 · 自动模式（以后做，设置里的开关）

- 自动在目标 profile 打开登录链接（与查额度同一机制，已实测可用；只适用于已登记的账号）。
- 免去粘贴授权码，有两个候选：
  - (a) 使用 agy 的本机回调登录：浏览器授权后直接回调到本机，App 完全不接触授权码，优先考虑。待确认哪个入口使用本机回调（`agy -p` 未登录时会显示 "Waiting for authentication"，可能就是）。
  - (b) 从回调页读取授权码，再转交给 agy。
- 无论哪种模式，Google 授权页上的"允许"都由用户亲手点击。

### 8.3 查询当前登录的账号

~~v1 的约定：当前账号 = 最后一次通过本工具成功登录的账号，不做额外检测。~~
**改为向 agy 确认（2026-11-30）**：用户在本工具之外登录过（agy 已经登录着一个号，看板上却没有标记成当前登录的号），只靠本工具的登录记录不够。

- App 启动时问一次 agy 现在登录的是谁（statusLine 的 `email`，见第 3 节）：只看邮箱、不记额度，约 5 秒。工具栏显示"正在确认当前账号…"，这期间刷新和切换都要等。
- 用本地 agy 刷新当前号时，邮箱和额度一起拿到；邮箱和记录的不一样，就改正当前账号的标记，额度记到实际登录的号上，点的那个号改用网页查。
- 通过本工具登录成功时，仍按 `Logged in as` 记为当前账号。
- 确认不了（agy 没登录、超时）时，保留原来的记录，在看板底部提示原因。
- 确认出的邮箱不在账号表里时，不自动添加。

## 9. 开发路线

1. 项目骨架、数据模型、设计文档 ✅
2. 页面文字解析器 + 单元测试（用实测内容脱敏后的样例）✅
3. 用 `cua-driver call` 实现 WebQuotaProbe ✅（全局锁、冷却时间放到第 4 步，由 App 负责）
4. 窗口 App（Xcode 工程）：账号看板 ✅（2026-11-30 用户用真实账号添加、查询成功）
5. 切换流程 ✅（2026-12-01 用户录入了全部账号，真实验证了刷新全部和切换账号，"基本没问题了"）
   - 当前登录的号用本地 agy（statusLine）查额度、启动时确认当前账号 ✅（2026-11-30，真实 agy 实测通过）
   - 登录添加 / 手动添加、切换时自动关掉 agy 打开的登录页、刷新全部的倒计时 ✅（2026-12-01）
   - 2026-12-01 全面检查：账号表和用户的清单一致，页面识别的等级都和设置一致，每个号都有完整快照；修了一处误报（见 8.1 节）
6. （可选）用 Swift 自己实现页面读取，替换 cua-driver

~~`agyq` 命令行 + SKILL.md~~：已取消（见第 7 节）。

## 10. 实测记录（2026-11-30，cua-driver 0.69.0）

- 两个账号各测一次，均成功读到邮箱、套餐、两组的周 / 5 小时额度，并只关闭了自己打开的标签页；每个号约 10–15 秒。
- 页面上的恢复时间是相对文字（如 "fully refresh in 2 days, 14 hours"），需结合查询时间推算。
- 周额度用完时，5 小时额度那一行没有百分比，只有说明文字。
- cua-driver 的 `query` 只按文字过滤，会混入 Chrome 菜单内容；正式实现必须按层级只保留网页内容区（AXWebArea）的子元素。
- cua-driver 的 `browser_*` 工具通过 Chrome 远程调试接入，**不使用**。

### `--profile-email` 实测（2026-11-30，Chrome 158）

- `open -g -na "Google Chrome" --args --profile-email=<邮箱> <额度页 URL>`：在该邮箱的 profile 已有窗口里新开了一个标签页，页面显示的邮箱与指定的一致。
- 用这个参数打开 `chrome://` 内部页面不可靠：只弹出了一个空白新标签页的窗口，不用它做判断。
- ~~用 `tree_format: "elements"` 的 `depth` 判断网页内容区~~ **不可靠（2026-11-30 批量调研时发现）**：elements 格式会省略中间容器，内容区结束后，标签栏元素的 `depth` 并不回落，导致其他标签页的标题被混进结果。
- ~~用 markdown 树按缩进取 AXWebArea 子树~~ **同样不可靠（2026-11-30 第 3 步实测发现）**：markdown 树也省略没有名字的容器，缩进同样不代表真实层级。在一个普通窗口里，标签栏和内容区的子元素缩进相同，按缩进会把标签栏算进内容区（防漏检查会拦下，但读取失败）。批量调研时没出问题，只是那些页面的结构刚好分得开。
- **定稿做法（2026-11-30 实测）：elements 格式 + `parent_index`**，见下一节。

### 查额度时的焦点（2026-11-30 实测）

- `open -g -na "Google Chrome" …` 之后，Chrome 收到网址仍会自己切到前台，一直待到标签页关掉（一次约 7 秒）。查询期间用户的按键会落进 Chrome。
- 有时 Chrome 会抢两次：第一次后约 1.5 秒再抢一次。也有一次完全没抢（前台是 Antigravity.app 时），原因不明。
- `open -n` 启动的 Chrome 中转进程会在前台闪约 0.1 秒，`lsappinfo` 查不到它的名字和 bundleID。
- 把焦点切回原程序：
  - `open -b <bundleID>`：约 40 毫秒。
  - cua-driver `bring_to_front {pid}`：约 1.6 秒（它要核对窗口），只在没有 bundleID 时用。
  - App 自己调 `NSRunningApplication.activate` 不行：macOS 14 起只有当前前台程序主动让出，别的程序才能被激活。
- Chrome 在后台时，点标签页的关闭按钮照样有效（后台点击），查询结果和用时不受影响（10.8 秒）。
- 查前台程序用 `lsappinfo front` + `lsappinfo info -only bundleid,pid <ASN>`，两次共约 10 毫秒，不需要权限。不用 `NSWorkspace.frontmostApplication`：没有 run loop 时可能是旧值。
- **两次查询不能同时进行**：同一个 profile 同时多出两个新标签页，两边都认不出自己的标签页（`tabNotFound`），都不会关。实测撞过一次（开发中手动跑实测时，App 也在查），留下两个标签页要手动关。App 内有全局锁；开发时跑实测要避开 App 正在查的时候。

### 本地 agy 的 statusLine（2026-11-30 实测，agy 1.5.20）

- `agy -p` 模式不会调用 statusLine，只有交互模式会；交互模式要求 stdin/stdout 是终端，所以在虚拟终端（`openpty`）里启动，窗口设成 160×40。
- statusLine 命令由 shell 执行，继承 agy 的环境变量：临时文件的路径通过环境变量 `AGYSWITCH_STATUS_FILE` 传给它，命令里不用拼路径。先写 `.part` 再改名，读的时候不会读到半份 JSON。
- 时间线（每次 JSON 变化时记录）：
  - 0.13 秒：`agent_state` 为 `authenticating`，没有邮箱（已经登录也这样）；
  - 约 0.5 秒：`initializing`，有邮箱，`quota` 为 null；
  - 约 3.4–4.7 秒：有 `quota`（四个编号都在），`plan_tier` 为空。
  - 所以"没登录"要等 `authenticating` 持续 5 秒以上才算。
- 结束 agy：
  - 只发一次 SIGINT 退不掉；在终端里按两次 Ctrl-C 约 5.4 秒退出。
  - SIGTERM 约 3.9 秒正常退出。
  - agy 启动时会带起用户配置的 MCP 服务（实测：本地 MCP 服务的子进程），正常退出时会一起关掉；直接 SIGKILL 会把子进程留下。所以用 SIGTERM 并等它退出（最多 10 秒才 SIGKILL）。
  - 官方没有"只对这一次关闭 MCP"的设置（`agy mcp disable` 会永久改用户配置，不用）。
- Swift 实现实测：只认账号用时约 5.8 秒，账号 + 额度约 8.5 秒；两次邮箱一致，额度与 `/usage` 一致；结束后没有残留的 agy 或 MCP 子进程，临时文件夹已删除。
- 对比 `agy -p "/usage" --output-format json`：约 8–11 秒，`command.data.groups[].buckets[]` 里有 `remaining_fraction`、`reset_time` 和和网页一样的英文说明文字，但没有邮箱。
- ACP 的 `initialize` 返回里也没有邮箱（只有能力列表和登录方式）。

### 额度页结构（2026-11-30 采集，见 `Tests/AgyCoreTests/Fixtures/`）

- 网页内容区的元素数量和范围不固定：有时包含侧边栏、对话输入框等背景内容（约 62 个元素），有时只有设置面板（约 33 个）。解析时必须以 "Models & Usage" 为锚点，不能依赖位置。
- 百分比是四舍五入的整数：说明文字为 "used some"（并未用完）时也可能显示 `0%` 或 `100%`。判断"是否用完"必须看说明文字（"You have hit your weekly limit"），不能看数字。
- 相对时间有单数形式："1 day, 23 hours"、"1 hour, 20 minutes"。
- 两个 20x 号第一次打开时，设置面板都没有出现（其中一个还弹出 "Remote Control has moved" 公告）；第二次打开都正常。原因（用户确认）：这些账号之前没登录过网页版 agy，第一次访问会先出现首次使用的弹窗。
- 每个分组的结构：标题（AXHeading）→ "Weekly Limit Remaining" →（说明文字）→ "NN%" → "Five Hour Limit Remaining" →（说明文字）→（"NN%"）。满额时没有说明文字；周额度用完时 5 小时那一行没有百分比。
- 页面上有真实姓名（问候语、账号按钮），采集样例时必须连同邮箱一起脱敏。
- 页面上有 "Refresh quota and credits data" 按钮，按规则不点击。
- 套餐说明文字可以区分等级（4 个号验证，2 个 5x、2 个 20x，结果一致）：
  - 5x："You can upgrade to a higher Google AI Ultra plan to receive the highest rate limits."
  - 20x："You are subscribed to the best Google AI plan."
- cua-driver 返回 `elements_complete: false`，但额度部分完整读到。

### 多账号批量调研（2026-11-30）

用户的全部 Ultra 号（5x 和 20x 都有）都查到了额度页：

- **等级识别全部正确**：套餐说明文字与用户记录的 5x / 20x 完全一致。
- **首次访问**：没访问过网页版的号，第一次打开时设置面板不出现（有时页面反而自己展开了"选择模型"下拉菜单）；重开一次即正常。访问过一次之后，之后都是第一次打开就成功，约 5 秒。约七成的号需要重开。
- **"选择模型"下拉菜单里的 "View Usage"**：紧凑格式（"Weekly limit" / "0" / "% left" / "Resets in 2d 2h"），没有套餐文字，也没有 used some / hit 的说明，无法区分"四舍五入的 0%"和"真用完"。v1 不解析，只认设置面板。
- 见到的状态：两组都用了一部分；某一组满额；Gemini 组用完；Claude/GPT 组用完；**两组都用完**；四舍五入的 `0%` / `100%`（说明文字是 "used some"）。
- 相对时间的写法：`6 days, 10 hours`、`1 day, 1 hour`、`4 hours, 4 minutes`、`1 hour, 20 minutes`，还有**只有分钟**的 `23 minutes`。
- 两组都用完时，页面上方有 "Model quota reached" 横幅，带绝对日期的恢复时间（"…will refresh on 12/3/2026, 3…"，格式随系统区域设置变化）。v1 不使用。
- 问候语有多种写法（"Hey …"、"Welcome back, …"、"Good to see you, …"），都含真实姓名。

### 读取方式定稿（2026-11-30，第 3 步实测）

先在用户当前的一个普通 Chrome 窗口上对比结构（所有文字打码），再在一个访问过网页版的 5x 号上完整跑了一次"打开 → 读取 → 关闭"。

- `cua-driver call` 的输出是标准 JSON，可以直接用 `JSONDecoder` 解析。
- elements 格式里每个元素都有 `element_index`（就是它在列表里的位置）和 `parent_index`（真实上级的编号，上级一定也在列表里）。
- **网页内容区 = 顺着 `parent_index` 往上能走到 AXWebArea 的元素。** 实测与 cua-driver 自带的 `in_web_content` 标记完全一致；标签页的上级是窗口本身，不会被算进来。
- 标题（AXHeading）和链接（AXLink）下面各有一个文字相同的 AXStaticText，跳过它们之后，额度面板的元素序列与样例（Fixtures）完全一致（样例里的 AXGroup 除外，elements 格式不含 AXGroup）。
- 元素文字：AXStaticText 的文字在 `value`，标题、按钮、链接的文字在 `title`；`value` 在别的元素上可能不是字符串。
- markdown 树里，带引号的文字可以跨行（文字里有换行时，下一行不以 `- ` 开头）。
- 认出自己的标签页：
  - 标签页是 `subrole` 为 AXTabButton 的 AXRadioButton。新开的标签页 `selected` 为 true，标题形如 "Antigravity - Memory usage - 271 MB"：比较标题前要去掉 " - Memory usage" 及后面的部分。
  - 打开前记下每个窗口的标签页标题，打开后多出来的那一个就是新标签页。
  - 该账号的 profile 没有窗口时，Chrome 会新开一个窗口，里面只有这一个标签页。
- 关闭自己的标签页：
  - "Close" 按钮是 `parent_index` 指向该标签页的 AXButton，用它的 `element_token` 点击（后台点击即可）。
  - **token 只在下一次读取之前有效**：读取后又在同一个 session 里调用了一次 `get_window_state`，再用之前的 token 点击，标签页没有关闭；改为读取后立即点击就成功了。返回里也有 `invalidated_snapshot_ids` 字段。
  - 点击返回 `"effect": "unverifiable"`，要重新读取，确认标签页（或窗口）已经消失。窗口里只有这一个标签页时，整个窗口一起关闭。
- 耗时：约 3 秒出现新标签页，约 11 秒设置面板就绪。
- ~~防漏检查按角色拦截（AXRadioButton、AXMenuBar……）~~ **会误报**：打开前要读取所有 Chrome 窗口，用户另一个窗口里的网页本身含有 AXRadioButton（网页的单选框、选项卡也用这个角色），查询还没开始就失败了。
  **改为交叉核对**：顺着 `parent_index` 算进内容区的每个元素，cua-driver 的 `in_web_content` 也必须是 true，否则判定失败。
  同理，网页里的 ARIA 选项卡可能也是 AXRadioButton + AXTabButton，认浏览器标签页时要排除网页内容里的。
- 认出新标签页时，别的标签页可能恰好改了标题（比如未读数变了），按标题比较会多出不止一个。此时取其中正在显示（`selected`）的那个；关闭前还要求标题里含 "antigravity"，万一认错也不会关掉用户的标签页。
- **Swift 实现（WebQuotaProbe）实测**：一个 5x 号（该 profile 没有窗口，走新开窗口这条路）用时 9.4 秒，读到的额度与脚本一致，等级识别正确，标签页确认已关闭。"在已有窗口里新开标签页"这条路目前只有模拟测试。

### 登录 / 登出实测（2026-11-30，agy 1.5.20，Antigravity.app 2.36.0）

- 交互式 `/logout`：立即清除凭据，无二次确认。
- 未登录时 `agy -p`：打印登录链接，等待 60 秒（浏览器回调或粘贴授权码），超时退出。
- `agy acp --login`：打印官方链接（`prompt=consent`，回调地址 `https://antigravity.google/oauth-callback`），然后从标准输入读授权码；收到 EOF 时输出 "login cancelled"。
- 在目标 profile 打开链接 → 用户点"允许" → 回调页有"复制授权码"按钮 → 粘贴回终端 → 输出 `Logged in as <邮箱>.`，凭据写入。
- 登录后打开 Antigravity.app，设置页显示同一邮箱：CLI 与 App 共用登录。
- 输出格式（2026-11-30 用 EOF 取消一次实测，退出码 1，登录不变）：标准输出先是 `Open this link in a browser to log in with Google:`，空一行后是缩进两格的链接，再空一行是 `Then paste the authorization code, or the full URL of the page you land on, and press Enter:`，然后等输入。标准错误为空。
- agy 1.5.21（2026-12-01 实测）：`acp --login` 打印链接后，还会自己调用 `open <链接>`（按 PATH 找 `open`）在默认浏览器里打开。输出格式、链接（`accounts.google.com/o/oauth2/auth`，回调 `https://antigravity.google/oauth-callback`）都没变。1.5.20 时没注意到这个行为。agy 不认 `BROWSER` 环境变量（设了以后照样调用 `open`），也没有选 profile 的选项。
- 坑：对外展示链接时把参数替换成 "…" 做了脱敏，这个假链接被点开后 Google 返回 400。App 只能展示当前这一轮的真实链接。

### 覆盖登录与登出实测（2026-11-30）

已登录 A 号时运行 `agy acp --login`：

| 测试 | 结果 | 退出码 | 之后的登录状态 |
|---|---|---|---|
| 不输入授权码（EOF） | `login cancelled: …` | 1 | 仍是 A 号 |
| 输入错误的授权码 | `couldn't log in: token exchange failed: oauth2: "invalid_grant" "Malformed auth code."` | 1 | 仍是 A 号 |
| 在 B 号的 Chrome 中授权并粘贴正确授权码 | `Logged in as <B 号>.` | 0 | B 号；Antigravity.app 设置页也显示 B 号 |

- 登录链接用 `--profile-email=<B 号>` 打开，页面上显示的正是 B 号。
- 终端回显的授权码不会出现在 agy 的标准输出里（用 `tee` 记录输出检查过）。
- ACP `logout`：`initialize` 之后发送 `{"method":"logout","params":{}}`，返回 `{"result":{}}`，凭据立即清除，变为未登录。
- Antigravity.app 的网页控件只响应前台点击：cua-driver 后台点击 Settings 无效，需要 `delivery_mode: "foreground"`。
