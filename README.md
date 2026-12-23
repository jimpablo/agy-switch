<p align="center">
  <img src="docs/images/icon.png" width="128" height="128" alt="AgySwitch 图标">
</p>

<h1 align="center">AgySwitch</h1>

<p align="center">多个 Google AI Ultra 账号的 Antigravity 额度看板和账号切换工具</p>

<p align="center">
  <a href="../../releases/latest"><img src="https://img.shields.io/github/v/release/jimpablo/agy-switch" alt="最新版本"></a>
  <img src="https://img.shields.io/badge/macOS-26%2B-blue" alt="macOS 26+">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-green" alt="MIT License"></a>
</p>

AgySwitch 在一个窗口里显示你每个 Ultra 账号的额度：Gemini 和 Claude/GPT 两组，各有每周和 5 小时两个窗口。它也能切换本机 agy 命令行和 Antigravity.app 登录的账号。

额度从官方网页读取，不使用 OAuth token。

*A macOS dashboard for the Antigravity quota of several Google AI Ultra accounts. Quota is read from the official web page in each account's own Chrome profile, never through OAuth tokens or private APIs. The UI is in Chinese.*

<p align="center">
  <img src="docs/images/screenshot.png" alt="AgySwitch 看板：每个账号一行，显示四项额度、恢复倒计时和查询时间">
</p>

## 安全

常见的额度工具会先提取账号的 OAuth token，再拿它调用 Google 的内部接口。在第三方工具里使用 Antigravity 的登录凭据，正是服务条款禁止的做法。AgySwitch 的做法不同：

| | 基于 OAuth 的工具 | AgySwitch |
|---|---|---|
| 额度来源 | 用 token 调用内部接口 | 在该账号自己的 Chrome profile 里打开官方额度页，读取页面上的文字 |
| 当前登录的账号 | 同上 | 运行官方 `agy login --status` 确认邮箱（仅在刷新当前号额度时读 statusLine） |
| 登录凭据 | 需要提取 | 不读取、不保存 |

此外：

- 它不是反代、号池或自动轮换工具：不转发请求，不共享账号，额度用完也不会自动换号。
- 切换账号始终由你发起，并在 Google 授权页上亲手点"允许"。
- 查询按顺序逐个进行，每两个账号之间间隔 3–5 秒。同一账号 1 分钟内不会重复查询，也没有后台自动刷新。
- App 本身不联网，也没有统计或遥测。访问 Google 的只有 Chrome 和 agy。

**对 Google 来说，AgySwitch 查额度和你自己打开网页查看是同一件事**：同一个浏览器、同一个账号、同一个官方页面。

## 功能

- 每个账号一行，显示四项额度、恢复倒计时和查询时间。
- 每周额度和"7 天平均用"的进度对比：进度条上的竖线是现在应该剩多少，用快了显示黄色或橙色，比平均多剩显示绿色。表头汇总各有几个号，点格子看详情。
- 当前登录的账号通过本地 agy 查询，约 4 秒，不需要打开浏览器。其他账号通过网页查询，约 10 秒，会单独开一个 Chrome 窗口，读完就关掉。
- 切换账号时，App 在目标账号的 Chrome profile 里打开官方登录页。你点"允许"，再粘贴授权码即可；支持独立退出当前登录（`agy logout`）以及切号前先登出。
- 工具栏提供"确认当前账号"按钮（⌘⇧K），默认不在启动或切回窗口时自动运行 `agy`，可在设置菜单按需开启。
- 可以拖动调整顺序、标记 5x / 20x 等级，也可以一键复制某个账号的额度摘要。

## 安装

需要：

- macOS 26 或更新
- Google Chrome，每个账号各有一个 profile，并已登录对应账号。额度页需要是英文界面
- [agy 命令行](https://antigravity.google/docs/cli) 1.5.28 或更新（切换、退出与状态检查要用 `agy login` / `agy logout`）
- [cua-driver](https://github.com/trycua/cua)，用来读取页面文字。CuaDriver.app 需要保持运行，并获得辅助功能权限

从 [Releases](../../releases/latest) 下载 DMG，把 AgySwitch 拖进"应用程序"文件夹。

App 没有经过 Apple 公证，第一次打开会被系统拦截。到"系统设置 → 隐私与安全性"里点"仍要打开"，或者在终端执行：

```sh
xattr -dr com.apple.quarantine /Applications/AgySwitch.app
```

数据保存在 `~/Library/Application Support/AgySwitch/`。卸载时删除 App 和这个文件夹即可，不影响 agy 的登录。

升级时先退出 AgySwitch，再用新版本替换"应用程序"里的旧版，账号和额度数据都会保留。新下载的版本第一次打开时，同样需要点"仍要打开"。

## 使用

1. 点工具栏的 +（⌘N）添加账号。有两种方式：登录添加，会同时切换到这个账号；或者直接输入邮箱。
2. 按 ⌘R 刷新全部账号，按 ⌘. 停止。
3. 点某一行的"切换"即可换账号（可在准备页勾选"登录前先退出当前登录"），也可点工具栏的"退出当前登录"单独登出。操作前请先退出 Antigravity.app 和终端里的 agy，它们与 AgySwitch 共用同一份登录。
4. 在别处换过号后，点工具栏的"确认当前账号"（⌘⇧K）同步看板状态；如果想切回窗口时自动同步，可在工具栏的设置菜单里打开"启动和切回时自动确认当前账号"。

## 常见问题

**提示"额度面板没有打开"**
这个账号可能是第一次访问网页版 Antigravity，页面先显示了欢迎页。在它的 Chrome profile 里手动打开一次 [antigravity.google.com](https://antigravity.google.com)，然后再刷新。如果每个账号都这样，多半是网页改版了，请升级到最新版本。

**提示"设置面板打开了，但不是额度页"**
Antigravity 网页改版了，AgySwitch 找不到额度在哪一页。请升级到最新版本；最新版本也这样时，请在 Issues 里反馈。

**提示"页面上的账号不是这个邮箱"**
Chrome 里没有登录这个邮箱的 profile，于是用了最近使用的那个。先为这个账号建一个 profile 并登录。

**提示"没有找到 agy 命令行"**
AgySwitch 只在 `~/.local/bin`、`/opt/homebrew/bin` 和 `/usr/local/bin` 里找 agy。装在别处时，在其中一个位置建一个指向它的链接（`ln -s`）。

**为什么现在打开或切回 App 时不会自动确认当前账号？**
为了避免在后台自动拉起 `agy`（或顺带触发过期 token 刷新 / MCP 启动），现在默认改为手动点击工具栏的"确认当前账号"（⌘⇧K），且优先使用轻量的 `agy login --status`（不启动 MCP、不写日志）。如果你仍希望启动或切回窗口时自动确认，可以在工具栏的设置菜单里重新打开"启动和切回时自动确认当前账号"。

**为什么不同时查询多个账号？**
一台电脑同时访问多个账号，最像在批量操作。逐个查询更稳妥。

**切换账号出了问题**
请在 Issues 里描述经过，并附上出问题前后的系统日志。日志只记录切换的步骤，不含邮箱、授权码和链接：

```sh
/usr/bin/log show --last 1h --predicate 'subsystem == "io.github.jimpablo.AgySwitch"'
```

## 从源码构建

需要 Xcode 27。

```sh
swift test                                                            # 测试
xcodebuild -project App/AgySwitch.xcodeproj -scheme AgySwitch build   # 编译 App
scripts/package.sh                                                    # 打包 DMG，输出到 dist/
```

设计说明和实测记录见 [docs/DESIGN.md](docs/DESIGN.md)。

## 许可证

[MIT](LICENSE)
