# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

AgySwitch is a macOS-only tool (Swift 6 + SwiftUI, local use) for people who own several Google AI Ultra accounts. It does two things:

1. Shows each account's official Antigravity quota: the Gemini group and the Claude/GPT group, each with a weekly window and a 5-hour window. Every value carries the time it was queried. The account agy is logged into is queried through the local agy; all others through the web page.
2. Switches which account the local `agy` CLI and Antigravity.app are signed in to. They share one credential.

`docs/DESIGN.md` (in Chinese) is the source of truth for scope, hard rules, flows, data formats, the roadmap (§9) and verified test results (§10). Read it before changing behavior. Record new decisions and test findings there.

## Commands

The default toolchain is Xcode 27.2 (Swift 6.4.2) via `xcode-select`. If Swift Testing can't be found, prefix commands with `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`.

```sh
swift build
swift test                                   # all tests (Swift Testing: @Test / #expect, not XCTest)
swift test --filter snapshotSurvivesJSONRoundTrip   # single test by name
AGY_LIVE_EMAIL=<email> swift test --filter liveWebQuotaProbe   # opt-in: really opens Chrome
AGY_LIVE_STATUS=1 swift test --filter liveAgyStatusProbe        # opt-in: really starts agy
xcodebuild -project App/AgySwitch.xcodeproj -scheme AgySwitch build   # the app
scripts/package.sh                           # release DMG (universal, ad-hoc signed) in dist/
```

Releases are DMGs on GitHub Releases (no Homebrew yet, DESIGN §9). The version is `MARKETING_VERSION` and the build number `CURRENT_PROJECT_VERSION` in the project; bump both for every release (SemVer: fix → patch, feat → minor). The release steps and the version history are in DESIGN §9.1 and §9.3; add a row to §9.3 for every release. Bundle ID `io.github.jimpablo.AgySwitch`, deployment target macOS 26 (only run on 27.2). There is no Apple Developer Program membership, so builds are ad-hoc signed and not notarized; the README explains how users open the app the first time.

## Architecture

- **`AgyCore`** (library) holds all logic with no UI, so it can be tested without the app.
- The app is a regular window app with an account dashboard, not a menu bar extra (user decision).
- The app project is `App/AgySwitch.xcodeproj` (sources in `App/AgySwitch/`). It depends on AgyCore as a local package.
  - Xcode 27 stores it as `project.xcproj`, a readable JSON-like text file. Review project changes with `git diff`.
  - The package path is `..` (relative to `App/`). Never hard-code the repo folder name.
  - macOS only, Swift 6, default actor isolation `MainActor`, signed "Sign to Run Locally".
  - The development language is `zh-Hans`, so dates and system menus are Chinese.
  - App Sandbox is off on purpose (DESIGN §5): the app runs `/usr/bin/open`, `cua-driver` and `agy`.
  - Xcode auto-stages new files and can create a nested `.git`; check `git status` after Xcode adds files. Close any window that has `Package.swift` open before working in the app project.
- There is no CLI or agent interface. The planned `agyq` + SKILL.md was dropped (DESIGN §1.2).
- `Models.swift`:
  - `Account` stores only `email` + an optional `tier`. There is deliberately no Chrome profile field.
  - `QuotaSnapshot` → `QuotaGroup` → `QuotaWindow`.
  - Synthesized `Codable` omits nil keys; dates are ISO 8601.
- Web quota pipeline:
  - `QuotaPageParser`: page elements → quota (pure, fixture-tested).
  - `ChromeWindowState`: cua-driver elements → tabs + web content.
  - `CommandRunner` / `ProcessRunner`, `CuaDriverClient`: run `cua-driver call …`.
  - `WebQuotaProbe` (+ `QuotaBrowser` protocol, `ChromeBrowser`): the open → read → close flow, tested against a simulated Chrome.
  - `FocusRestorer`: Chrome comes to the front despite `open -g`. Before `open`, record the frontmost app (`lsappinfo`); when Chrome takes over, switch back with `open -b <bundleID>`, or with cua-driver `bring_to_front` by pid if that fails (DESIGN §4.2, §10.2). `open -b` fails when the running app's bundle on disk was replaced by one with another bundle ID, so don't rebuild the user's Debug app into the same DerivedData path while their instance runs.
- `Storage.swift`: `AccountList` and `SnapshotList` are plain values; `JSONFile` saves them atomically to `~/Library/Application Support/AgySwitch/` (`AppData`).
  - `SnapshotList.record` keeps a reset time the page didn't give (the weekly row while the 5h limit is hit) from the previous snapshot, if it's still in the future and the remaining didn't go up (`QuotaSnapshot.carryingResets`). Reset times are fixed from a window's first use; using more doesn't move them (DESIGN §6.1, §10.5).
- Local agy: `AgyStatus` (statusLine JSON → email + `QuotaSnapshot`, pure) and `AgyStatusProbe` (runs agy in a pty, see "Quota sources").
- `Dashboard` (`@MainActor @Observable` view model): accounts, snapshots, current account, per-row status, refresh rules.
  - The current account is refreshed through agy, the others through the web. If agy reports another email, the current account is corrected and the clicked row falls back to the web.
  - `checkCurrentAccount()` uses `agy login --status` first (no MCP launch or log files; < 1 s when the token is valid, but refreshes expired `access_token`s online and exits 1 with `Error: could not verify saved credentials: …` on network/proxy errors, so exit code 1 is classified by output instead of assuming `.notLoggedIn`; falls back to statusLine `email` only when `--status` is unsupported). Auto-checking on launch and window activation (`autoCheckCurrentAccount`, stored in `@AppStorage`) defaults to off; the user clicks "确认当前账号" (⌘⇧K) on demand, or enables the setting in the toolbar menu (`recheckCurrentAccount()` keeps the 30 s cooldown when enabled).
  - If agy reports `notLoggedIn` (already confirmed by `agy login --status`, e.g. the user signed out in Antigravity.app, which shares the login), `current` becomes nil and `current.json` is removed with no notice; a refresh of that row falls back to the web. Other errors (`.failed`, `.authenticationStalled`, `.timedOut`) keep the record and show the banner.
  - If agy is logged in to an email that isn't on the board, `current` becomes nil and `current.json` is removed. No row is marked current. The app doesn't add the account, prompt about it, or store its email: the user often leaves accounts off on purpose (DESIGN §8.3).
  - Refresh-all is strictly sequential, in board order (user decision, DESIGN §4). Never parallelize it.
  - The user can reorder accounts by dragging or via the context menu (`Dashboard.moveAccounts`). The order is saved in `accounts.json`.
  - Refresh and switch are mutually exclusive (`beginSwitch` / `endSwitch`), because the quota probe identifies its tab as "the new window".
- `EmailInput`: cleans a manually typed email (full-width `＠` / `。` from the Pinyin input method, whitespace, case) and checks its format. Users often type with a Chinese input method enabled.
- `QuotaDisplay`: pure display formatting (remaining text, the 4 columns in the official agy order `Gemini weekly`, `Gemini 5h`, `Claude/GPT weekly`, `Claude/GPT 5h`, tier, countdown, age, error messages, the copyable row `summary`, the header's per-column counts `columnSummary`, the click-to-open cell `details`). No automatic sorting (user decision): accounts are shown in the user's own order.
- `QuotaPace`: weekly usage pace (DESIGN §7.2.1). Compares the remaining with an even 7-day spend (`time to reset / 7 days`, measured against now) and grades it ahead / on track / over / far over. For weekly windows with a pace, the grade picks the color instead of the "below 20%" rule. The bar draws the even-pace marker; the cell's third line shows "富余 / 节奏正常 / 超支 N 天".
- Switch / logout flow:
  - `AgyLogin`: keeps `agy login --no-browser` running and parses its output; also runs `agy logout` and `agy login --status`. Tests use a fake `agy` shell script.
  - `AccountSwitch` (`@MainActor @Observable`): check conflicting apps → optional `agy logout` (`logoutFirst`) → start login → submit code → `Dashboard.recordLogin`.
  - `AccountLogout` (`@MainActor @Observable`): check conflicting apps → `agy logout` → `Dashboard.clearCurrentAccount()`.
    - Conflicting apps are Antigravity.app and any process named `agy` (`RunningAgy`), except agy's own `--bg-updater`, which runs for about 2 minutes after an agy session exits.
  - `target: nil` means "add an account": the logged-in email is added automatically.
  - The toolbar + opens `AddAccountSheet`, which offers two methods via a segmented picker. Both query quota once right after adding.
    - Login (default) uses `AccountSwitch(target: nil)`. It switches the login, so the account becomes current and is queried through agy. The user pastes the link into that account's Chrome profile (the email isn't known yet, so the app can't open the profile itself).
    - Manual email entry doesn't switch. The account is queried through the web, so Chrome needs a profile signed in to that email.
  - `SwitchSheet` and `AddAccountSheet` share `LoginFlowView` and `LoginFlowButtons`.
  - `Logger.switching` (`Log.swift`) writes notice-level switch steps to the system log; `Logger.quota` writes why the quota window wasn't found or closed. Never log emails, auth codes, links or tab titles. Read with `/usr/bin/log show --last 1h --predicate 'subsystem == "io.github.jimpablo.AgySwitch"'` (zsh's builtin `log` shadows it).
  - The current account is stored in `current.json`. It is set by a login through this tool, and corrected from agy's statusLine `email` (DESIGN §8.3).
- App (`App/AgySwitch/`): `DashboardView`, `AccountRow`, `SwitchSheet` (+ `LoginFlowView`), `AddAccountSheet`.
  - The app icon is `AppIcon.icon` (Icon Composer format, vector SVG layers; DESIGN §9.2). Its colored shadow is `"kind": "layer-color"`; other values make actool fail. `scripts/export-icon.swift` exports the system-rendered PNG for the README. If a Debug build shows the generic icon, the system icon cache is stale (incremental builds don't change the `.app` folder's date): `touch` the app and `lsregister -f` it.
  - The board is a plain `VStack` in a `ScrollView`, with the header (`DashboardHeader`) outside the scroll area. This keeps trackpad scrolling smooth.
    - Do not use a `List`: it re-renders rows while scrolling.
    - Do not use a `LazyVStack` with a pinned header: it scrolled even worse in testing.
    - Keep `.textSelection` on the email and error notices only. Hundreds of selectable texts make scrolling stutter.
  - Header and rows share column widths via `DashboardLayout`.
  - Clicking a quota cell or a column title opens a popover (`DetailPopover`): cell details, or the column's legend. They are plain-style `Button`s, not tap gestures, so VoiceOver and cua-driver can press them. No hover tooltips there: the user found them too slow.
  - Reordering is drag-and-drop from the row's handle (`.draggable` / `.dropDestination`). `SampleData` (Debug only) serves previews and the `-sampleData` launch argument: fake data, no Chrome, no agy. It also feeds the README screenshot (DESIGN §9.1, `scripts/frame-screenshot.swift`), so it shows only common states.

### Quota sources

**Web page (any account).** Fixed, deterministic flow; no AI model is involved.

```sh
open -g -na "Google Chrome" --args --new-window --profile-email=<email> \
  "https://antigravity.google.com/remote?settingsOpen=true&settingsScreen=Usage"
```

Since the 2026-12-21 redesign the quota is on the "Usage" settings screen (panel heading "Usage", formerly "Models & Usage"); `settingsScreen=Models` now shows model settings without quota (DESIGN §10.3).

1. Chrome picks the profile itself. An unknown email is silently ignored and the page opens in the last-used profile, so always verify the email shown on the page.
2. Read the page via `cua-driver call get_window_state` with `tree_format: "elements"`. An element belongs to the web content only if its `parent_index` chain reaches the AXWebArea.
   - Do NOT judge by `depth` or by markdown indentation. Both trees omit containers, and both put the tab strip inside the web area's range.
   - Skip an AXStaticText whose parent is an AXHeading or AXLink; it repeats the parent's text.
   - Cross-check: every element counted as web content must also have `in_web_content: true`, or the read is rejected. Do not reject by role: web pages contain AXRadioButton too.
   - Only the settings panel counts as "ready". The first visit of a profile may not open it, so reopen once.
   - If settings is open on another screen (the sidebar's account button is there but no "Usage" heading), report `otherSettingsScreen` ("网页可能改版了") without reopening; that is how the old URL failed after the redesign.
3. Close only our own tab by pressing its tab-strip "Close" button. Never use Cmd+W.
   - Always open a separate window (`--new-window`), even if the profile already has one. Never open the page inside a user's window: with many tabs Chrome drops the tabs' "Close" buttons, and tabs the user opens or closes meanwhile break the detection (DESIGN §10.1).
   - Our tab is the only tab of a window that wasn't there before `open`. The user's existing windows are never read. Strip the ` - Memory usage …` suffix from titles.
   - Only press Close if the tab title contains "antigravity".
   - The button is the AXButton "Close" whose `parent_index` is the tab (AXRadioButton, subrole AXTabButton).
4. Parse English text only:
   - group headings `Gemini Models` and `Claude and GPT models`;
   - row labels `Weekly Limit Remaining` and `Five Hour Limit Remaining`;
   - `NN%` and the relative "fully refresh in …" text.
5. When the weekly limit is exhausted, the 5h row has no percentage (`notApplicable`). When the 5h limit is exhausted, the weekly row says it "does not currently apply" but keeps its percentage; it is parsed as `available` with no reset time.
   - The board dims a window whose group sibling is exhausted (`QuotaDisplay.Column.isBlocked`), derived from status, not wording, so web and agy snapshots look the same (DESIGN §7.2).
   - Both of these sentences start with "You have hit your". Match the full known openings per row (`QuotaPageParser.details`, DESIGN §10.3), never a bare prefix; anything else is an error.

**Current account only: agy's official statusLine** (DESIGN §3, §10).
- `-p` mode never calls statusLine. So start agy in interactive mode inside a pty, with `--settings '{"statusLine":{…}}'` (this session only; never saved).
  - Also pass `--log-file` pointing into the probe's temp folder, which is deleted afterwards. This keeps a `cli-*.log` from piling up in agy's own log folder.
  - Starting agy without sending a message creates no conversation record.
- The statusLine command writes its stdin JSON to the file named by `$AGYSWITCH_STATUS_FILE`. The JSON has `email` (after about 0.5 s) and `quota` (after about 4 s).
  - Buckets: `gemini-weekly`, `gemini-5h`, `3p-weekly`, `3p-5h`, each with `remaining_fraction`, `reset_time`, and an optional `disabled`.
  - `reset_time` of `1970-01-01T00:00:00Z` means "no reset time".
  - At start, `agent_state` is `authenticating` with no email even when logged in: about 0.4 s, or about 5 s when the saved token has expired and agy refreshes it first. After 15 s of this the probe asks `agy login --status`: only if that also says signed out is it "not logged in"; if signed in, it's `authenticationStalled` (token refresh blocked by network/proxy, DESIGN §10.7); if it errors, agy's own message is shown.
- Stop agy with SIGTERM and let it exit normally (about 1–4 s). It shuts down the user's MCP child processes; SIGKILL would orphan them.
  - The probe returns as soon as it has the data; agy exits in the background (`AgyProcesses`). The next agy probe, and a switch before it checks running apps, first wait for it (`waitUntilStopped` / `Dashboard.waitForAgyToExit`).
  - agy has no controlling terminal, so it outlives the app if not stopped. Before quitting, `AppDelegate.applicationShouldTerminate` calls `Dashboard.stopAgy()` (stops every running probe agy, even mid-read). After a crash or force quit, `AgyLeftovers` SIGTERMs probe agy processes whose parent is launchd and whose arguments match ours. It runs before every probe and switch check (DESIGN §4.3).
- `agy -p "/usage" --output-format json` also works, but it has no email and takes 8–11 s.

### Login / switch

Adding an account means its first login; there is no separate add flow. The app plays the role of a terminal:

1. Wait until the user clicks "开始登录": when switching, the next step brings Chrome to the front.
2. Spawn `agy login --no-browser` (agy ≥ 1.5.28) and keep it alive, because the URL's PKCE challenge is bound to that process.
   - `--no-browser` is agy's official flag: it prints the URL and reads the code without opening a browser.
   - Don't go back to `agy acp --login`. Since agy 1.5.30 it refuses once Antigravity.app has signed in ("unified Google session is active; run 'agy login' …", flag file `~/.gemini/antigravity-unified-session`). Never touch that file to get around it (DESIGN §10.6).
3. Show the URL printed on stdout, with "复制链接".
   - When switching, the target is known: open the URL in the target profile with `--profile-email`.
   - When adding, the email isn't known yet: the user copies the link into the right profile.
4. Write the user-pasted auth code to stdin.

Results:

| Result | Exit code | Output |
|---|---|---|
| Success | 0 | `Signed in as <email>.` (inferred from agy's strings; the system log says which path a switch took) |
| Cancel or bad code | 1 | `Error: …` (shown without the `Error: ` prefix) |

- If the exit code is 0 but no email is recognized, the email comes from `agy login --status` (`Signed in as <email> (Google OAuth).`, about 0.9 s).
- A success overwrites the old login with no logout needed unless the user enables "登录前先退出当前登录" (`logoutFirst`), which runs `agy logout` first. A failure keeps the old login when `logoutFirst` is off.
- The "current account" is the last successful login through this tool, updated when the user checks via `agy login --status` or refreshes via agy's statusLine (DESIGN §8.3).
- Standalone logout (`LogoutSheet` / `AccountLogout`) checks conflicting apps and runs `agy logout`, then clears `current.json` (DESIGN §8.4).

## Hard rules (DESIGN §2)

- Never read, copy or write agy credentials (Keychain service `gemini` / account `antigravity`).
- Never call Google APIs directly (e.g. `GetUserQuotaSummary`).
- Never read any Chrome file (`Local State`, cookies).
- Never use cua-driver `browser_*` tools or Chrome remote debugging.
- On the quota page: open, read, and close our own tab only. Never click page controls.
- Every switch is started by the user, and the user clicks "Allow" in the browser.
- No auto-rotation, and no auto-refresh in v1.
- Auth codes stay in memory only: never log, persist or echo them.
- Never show "…"-redacted URLs as clickable links.
- Repo and fixtures use only `@example.com` emails. Never commit real emails or Chrome profile names; profile names can contain private notes.
- Refresh guards:
  - web: at most once per minute per account;
  - CLI: at most once per 10 s;
  - refresh-all: wait 3–5 s between accounts.

## cua-driver gotchas (0.69.0, run as `cua-driver call <tool> '<json>'`)

- It requires the CuaDriver.app daemon to be running. That app holds the Accessibility permission, so this tool doesn't need it.
- Element tokens belong to a session: pass the same `"session"` label to `get_window_state` and `click`.
- A token works only until the next `get_window_state` in that session. Click right after the read that produced it.
- `click` returns `"effect": "unverifiable"`; read again to confirm the change.
- Antigravity.app web controls ignore background presses; use `"delivery_mode": "foreground"`.

## Conventions

- Code comments and docs are written in Chinese. Keep the explanatory comments, and work in small, verifiable steps.
- Commits use Conventional Commits:
  - subject: `type: imperative summary`, at most 50 chars (types: feat / fix / docs / test / refactor / chore);
  - then a blank line and a body explaining why.
  - One logical change per commit, with tests passing.
