<p align="center">
  <img src="docs/images/icon.png" width="128" height="128" alt="AgySwitch 图标">
</p>

<h1 align="center">AgySwitch</h1>

<p align="center">在一个窗口里查看多个 Google AI Ultra 账号的 Antigravity 额度，并切换本机登录的账号。</p>

<p align="center">macOS 26+ · Intel / Apple Silicon · MIT License</p>

---

**English:** AgySwitch is an unofficial macOS app for people who pay for several Google AI Ultra accounts. It shows the Antigravity quota of every account (Gemini and Claude/GPT, weekly and 5-hour windows) on one dashboard, and switches the account that the local `agy` CLI and Antigravity.app are signed in to. Quota is read only from official sources, credentials are never touched, and nothing is switched or refreshed automatically. The user interface is in Chinese.

## 功能

- **额度看板**：每个账号一行，显示 Gemini 和 Claude/GPT 两组额度，每组包括每周额度和 5 小时额度，附带恢复倒计时、查询时间和数据来源。
- **两种查询方式**：
  - 当前登录的账号通过本地 agy 查询，约 4 秒，不打开浏览器；
  - 其他账号在各自的 Chrome profile 中打开官方额度页读取，约 10 秒，读完自动关闭该标签页。
- **刷新全部**：按看板顺序逐个查询，两次查询之间间隔 3–5 秒，可以随时停止。
- **切换账号**：切换 agy 命令行和 Antigravity.app 共用的登录。App 在目标账号的 Chrome profile 中打开官方登录页，由你点击"允许"并粘贴授权码。
- **整理与复制**：拖动调整账号顺序，设置 5x / 20x 等级，复制邮箱或某个账号的完整额度摘要。

## 系统要求

| 项目 | 要求 |
|---|---|
| 系统 | macOS 26 或更新 |
| 浏览器 | Google Chrome。每个账号各有一个 profile，并且已在其中登录对应的 Google 账号 |
| agy | [Antigravity 命令行](https://antigravity.google/docs/cli)，安装在 `~/.local/bin`、`/opt/homebrew/bin` 或 `/usr/local/bin` |
| cua-driver | [Cua Driver](https://github.com/trycua/cua)（[安装说明](https://cua.ai/docs/cua-driver/quickstart)），用于读取页面文字。CuaDriver.app 需要保持运行，并在"系统设置 → 隐私与安全性 → 辅助功能"中获得授权 |

补充说明：

- 网页查询通过 Chrome 的 `--profile-email` 参数找到对应的 profile。如果某个账号在 Chrome 中没有 profile，只有在它是当前登录账号时才能查询。
- 目前只支持英文界面的额度页。
- AgySwitch 本身不需要辅助功能权限。

## 安装

1. 从 [Releases](../../releases) 下载最新的 `AgySwitch-x.y.z.dmg`。
2. 打开 DMG，将 AgySwitch 拖入"应用程序"文件夹。
3. 首次打开。AgySwitch 没有经过 Apple 公证，macOS 第一次会阻止它运行：
   1. 在提示框中点击"完成"；
   2. 打开"系统设置 → 隐私与安全性"，在页面下方找到关于 AgySwitch 的提示，点击"仍要打开"并确认。

   之后即可正常打开。也可以在终端中执行以下命令，移除下载文件的隔离标记：

   ```sh
   xattr -dr com.apple.quarantine /Applications/AgySwitch.app
   ```

每个版本的 SHA-256 校验值列在对应的发布页上，可以用 `shasum -a 256 AgySwitch-x.y.z.dmg` 核对。

## 使用

### 添加账号

点击工具栏上的 +（⌘N），选择一种方式：

| | 登录添加（默认） | 手动添加 |
|---|---|---|
| 操作 | 点击"开始登录"，在浏览器中完成登录 | 输入邮箱 |
| 是否切换本机登录 | 是，添加后即为当前账号 | 否 |
| 前提 | 无 | Chrome 中已有登录该账号的 profile |

登录添加时，agy 会自动打开登录页。请将链接放到该账号的 Chrome profile 中打开，点击"允许"，再把回调页上的授权码粘贴回 AgySwitch。

两种方式添加后都会立即查询一次额度。

### 刷新额度

- 每一行的刷新按钮只查询该账号。同一账号 1 分钟内重复刷新时，直接显示上次的结果（当前账号为 10 秒）。
- "刷新全部"（⌘R）按看板顺序逐个查询；"停止刷新"（⌘.）在当前账号查完后停止。

### 切换账号

点击某一行的"切换"，然后点击"开始登录"。AgySwitch 会在该账号的 Chrome profile 中打开登录页，并关闭 agy 在其他 profile 中打开的多余标签页。点击"允许"后，把授权码粘贴回来即可。

如果 Antigravity.app 或终端中的 agy 正在运行，AgySwitch 会提示你先退出它们，因为它们与 AgySwitch 共用一份登录。

### 其他操作

- 拖动行首的把手调整顺序，或在右键菜单中选择"移到最前面 / 移到最后面"。"刷新全部"也按这个顺序进行。
- 邮箱可以直接选中复制；右键菜单中的"复制额度"会复制该账号的完整额度摘要。
- 右键菜单中可以修改会员等级或删除账号。

## 工作原理

- **网页查询**：执行 `open -g -na "Google Chrome" --args --profile-email=<邮箱> <额度页地址>`，在该账号的 profile 中打开官方额度页。通过 cua-driver 读取页面的辅助功能信息，核对页面上的邮箱后解析额度，然后只关闭自己打开的标签页。查询期间 Chrome 会短暂切到前台，AgySwitch 会立即把焦点切回原来的程序。
- **本地 agy 查询**：在虚拟终端中以交互模式启动 agy，通过只对本次启动生效的 `--settings` 配置一个 statusLine 命令，读取 agy 传给它的官方状态数据（包含邮箱和额度）。不发送消息，不消耗额度，不产生会话记录。
- **切换账号**：运行官方的 `agy acp --login`，在浏览器中完成授权后，把授权码交给它。

完整的设计和实测记录见 [docs/DESIGN.md](docs/DESIGN.md)。

## 安全与隐私

- 不读取、复制或修改 agy 的登录凭据，不直接调用任何 Google 接口。
- 不读取 Chrome 的任何文件（Cookie、配置、profile 名称等），不使用远程调试。只读取自己打开的标签页中的文字，不点击页面上的任何控件。
- 不自动切换、不自动轮换、不自动刷新。每次切换都由你发起，授权也由你在浏览器中完成。
- 授权码只在内存中转交一次，不记录、不保存。
- 同一时间只查询一个账号。
- 所有数据保存在本机的 `~/Library/Application Support/AgySwitch/`：

  | 文件 | 内容 |
  |---|---|
  | `accounts.json` | 账号列表和等级 |
  | `snapshots.json` | 每个账号最近一次的额度 |
  | `current.json` | 当前登录的账号 |

  卸载时删除 App 和这个文件夹即可，agy 的登录不受影响。

## 常见问题

**提示"额度面板没有打开"**
没有访问过网页版 Antigravity 的账号，第一次打开时可能会先出现欢迎页或公告。请在该账号的 Chrome profile 中手动打开一次 [antigravity.google.com](https://antigravity.google.com)，完成首次设置后再刷新。

**提示"页面上的账号不是这个邮箱"**
Chrome 中没有登录这个邮箱的 profile，Chrome 改用了最近使用的 profile。请先在 Chrome 中为该账号创建 profile 并登录。

**提示没有找到 cua-driver，或 cua-driver 出错**
请确认已安装 cua-driver，CuaDriver.app 正在运行，并且在"辅助功能"中获得了授权。

**切换时提示先退出 Antigravity 或 agy**
它们与 AgySwitch 共用一份登录，继续运行可能沿用旧账号。退出后点击"重新检测"。

**为什么"刷新全部"要逐个查询？**
同一时刻从一台电脑访问多个账号，最像程序在批量操作账号。逐个查询并保持间隔更稳妥，每个账号大约需要 12 秒。

## 从源码构建

需要 Xcode 27（Swift 6）。

```sh
swift test                                                              # 运行核心逻辑的测试
xcodebuild -project App/AgySwitch.xcodeproj -scheme AgySwitch build     # 编译 App
scripts/package.sh                                                      # 生成 DMG 安装包，输出到 dist/
```

核心逻辑位于 Swift 包 `AgyCore`（`Sources/AgyCore`），不依赖界面，可以单独测试；App 位于 `App/`。

## 免责声明

AgySwitch 是非官方工具，与 Google 没有任何关联。Google、Antigravity 等名称归其所有者所有。请只将它用于你本人独立付费、未与他人共享的账号，并遵守 Google Antigravity 的服务条款。使用本工具的风险由你自行承担。

## 许可证

[MIT](LICENSE)
