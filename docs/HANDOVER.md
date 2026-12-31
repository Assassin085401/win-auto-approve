# 移交文档：auto-approve（Windows 桌面授权弹窗代按）

> 本文件来自一次真实交付，路径与个人标识已脱敏；文中「参考环境」指原作者实测的那台机器（Windows 11 / 2560×1440 @125% / PowerShell 5.1）。
> 交接日期：2026-12-31 ｜ 版本：v2（已含全部授权/单点授权/限时授权 × 单会话/多会话/全部会话 × 防崩保护）
> 交付形态：可喊名字调用的用户技能，纯 PowerShell，零第三方依赖
> 本文档面向「接手改造并开源发布」的人，不假设你看过任何历史对话。

---

## 0. 一句话概括

一个零依赖的纯 PowerShell 常驻守器：盯住豆包工作 / WorkBuddy 的桌面窗口，用系统 OCR + 像素判据认出「拒绝 esc / 允许一次 Ctrl+Enter」这类授权卡片，用**驱动级真实鼠标点击**把蓝底的「允许」按掉，让「人不在电脑前、只能用手机遥控」的用户不必跑到电脑前手点。

支持三个维度自由组合：

| 维度 | 取值 | 一句话 |
| --- | --- | --- |
| 授权策略 | `all` / `single` / `timed` | 一直批 / 只批一张 / 批 N 分钟后自动停 |
| 会话范围 | `session_all` / `session_current` / `session_multi` | 所有会话都批 / 只批当前这个 / 只批指定几个 |
| 运行开关 | `focus_on` / `focus_off`、`install` / `uninstall` | 是否抢前台 / 是否开机自启 |

---

## 1. 问题背景（为什么要做这个）

1. **两个客户端都是 Electron 自绘界面**（窗口类 `Chrome_WidgetWin_1`）。系统 UIAutomation 读不到它们的按钮：豆包主窗只暴露最小化/最大化/关闭，WorkBuddy 暴露 0 个。任何「按控件名点按钮」的路子在这里都无效。
2. **官方权限开关覆盖不到真正卡人的那一层**。豆包工作有三档权限（始终询问 / 按需确认 / 全部允许），它管的是文件、网络、发消息这类风险动作；用户实际遇到的是**每次工具调用单独弹的「允许一次」卡片**，点一次只对那一次命令生效，不会累积成「以后不再问」。所以用户把「全部允许」点满了仍然被卡。
3. **没有手机远程批准通道**。授权卡只弹在电脑端客户端窗口里，手机端界面不显示；WorkBuddy 的微信助理是它自己的功能，豆包没有对应物。
4. 结论：既然必须有人在电脑前点，那就让电脑自己点。

---

## 2. 交接时的真实状态（2026-12-31 19:15，全部实测）

**功能维度**

| 项 | 状态 | 证据 |
| --- | --- | --- |
| 真实授权卡片自动批掉 | **102 次**（当日） | `logs\watch_20261231.log` 里 `[已点击]` 计数；副作用真实发生（`rustdesk`、`adb`、`scrcpy` 进程起来） |
| 全部授权模式 `all` | 已实测，常驻 | 当前运行的实例就是 `policy=all` |
| 单点授权模式 `single` | 已实测 **2 次** | 日志 `单点授权模式：已批 1 次，本次守候结束`，点完自动退出 |
| 限时授权 `timed` | **参数生效已验证，到期自动退出路径尚未实测** | 19:01:35 日志证明「限时 1 分钟，到点自动退出」参数进了循环；两次尝试一次被崩溃打断、一次被新消息中断，没走到时间点。**接手后请补这一条** |
| 会话范围过滤 | 已实测，**115 次**「会话范围外，跳过」 | 用一个必然匹配不上的白名单跑，日志逐轮拦住豆包窗口 |
| 整轮异常保护 | 已加 try/catch，日志 **0 次**触发 | 说明这段时间没有真实异常抛出；加它是为了修 19:02:08 那次静默崩溃（见 5.10） |
| 开机自启 | 已固定 | `HKCU\Software\Microsoft\Windows\CurrentVersion\Run\AutoApprove` |
| 截图证据 | 64 张 | `logs\shots\`（**开源前必删**，含用户屏幕内容） |

**当前运行参数**：`mode=auto`（真点）、`policy=all`（全部授权）、`session_scope=all`（全部会话）、`expire_minutes=0`（不限时）、`interval=0.6s`。

**挂载点**：只在豆包 `.user_skills\auto-approve`（原件）。**DSH 侧挂载已于 19:14 移除**（用户暂不需要），需要时按下文 3.3 一条命令接回。

**一个未解决的缺陷**：仿真回归脚本 `tests\_run_loop_test.ps1` 会出现「点了但没点中」（真实卡片则 102 次全通）。详见第 12 节第 1 条，这是接手后应优先定位的问题。

---

## 3. 目录与文件职责

### 3.1 根目录

`<安装目录>\`

| 文件 | 体量 | 职责 |
| --- | --- | --- |
| `SKILL.md` | 20.3 KB / 247 行 | 技能说明与操作口径（动作表、标准流程、判定规则、边界、踩坑记录）。Agent 读它决定怎么调 |
| `approve.ps1` | 14.2 KB / 283 行 | **统一入口**：动作分发、启动/停止常驻、改配置、写自启。见第 7 节动作表 |
| `watch_approve.ps1` | 53.6 KB / 1102 行 | **识别引擎 + 常驻循环**。全部核心算法在这里（窗口枚举、抓图、OCR、蓝块定位、DPI 换算、驱动级点击、会话过滤、限时、日志） |
| `config.json` | 1.6 KB / 54 行 | 白名单进程、允许词/拒绝词、关键词、节流、策略、会话范围、时限 |
| `HANDOVER.md` | 本文件 | 移交文档 |

### 3.2 子目录

| 路径 | 内容 |
| --- | --- |
| `tests\_run_loop_test.ps1` | 闭环回归：造仿真授权窗 → 等守器点掉 → 判 `RESULT=ALLOW_CLICKED` |
| `tests\_test_dialog.ps1` | 仿真授权窗本体（WinForms，两个 15pt 粗体按钮），按钮回调写回执 |
| `tests\_test_config.json` | 回归专用配置（把 `powershell` 临时加进白名单、轮询 0.8s） |
| `tests\_ocr_scale_probe.ps1` / `_probe_uia_buttons.ps1` / `_run_geom_probe.ps1` / `_test_geom.txt` | 当初做判据用的探测脚本（OCR 放大倍率、UIA 按钮可见性、几何标定），留作参考 |
| `logs\watch_YYYYMMDD.log` | 每日运行日志（窗口标题、命中行、点击坐标、模式变化） |
| `logs\shots\` | 命中时截图（**开源前必须删**） |
| `logs\tmp_blue.ps1` / `tmp_inv_probe.ps1` / `tmp_ocr.png` | 调试残留，整理或删除 |

### 3.3 DSH 侧挂载（当前已卸，需要时可接回）

DSH 技能目录格式与豆包一致（YAML frontmatter），**只维护一份**，用目录链接共享：

```powershell
New-Item -ItemType Junction `
  -Path '<DSH 技能目录>\auto-approve' `
  -Target '<用户目录>\AppData\Local\Doubao\User Data\Default\.doubao\agent_mode\workspace\.user_skills\auto-approve'
```

DSH 需重启（或新开会话）才会扫描到新技能。卸载时**只能用下面这条**（`Remove-Item` 递归删 junction 有删掉目标内容的风险）：

```powershell
[System.IO.Directory]::Delete('<DSH 技能目录>\auto-approve')
```

---

## 4. 运行环境前提

| 项 | 要求 | 说明 |
| --- | --- | --- |
| 系统 | Windows 10 / 11 x64 | 用到 `Windows.Media.Ocr`（WinRT）与 `PrintWindow` |
| PowerShell | **必须 5.1**（`C:\WINDOWS\System32\WindowsPowerShell\v1.0\powershell.exe`） | pwsh 7 里 `Add-Type -TypeDefinition` 编译含 `Bitmap`/`Graphics` 的 C# 会 CS1069 失败 |
| OCR 语言包 | `zh-Hans-CN` 已安装 | 可用 `Get-WindowsCapability -Online -Name '*OCR*'` 检查 |
| 输入驱动（可选） | [Interception](https://github.com/oblitum/Interception) 驱动 + `interception.dll` | 没有也能跑，点击会自动回落到注入式；见 5.6 |
| 权限 | **普通用户，不要管理员运行** | UAC 弹窗本来就点不到，用管理员跑只会扩大风险面 |
| 依赖 | 无 pip / 无第三方库 / 无 Python | 只用系统自带能力 |

---

## 5. 核心设计与踩过的坑（复用价值最高的部分）

### 5.1 取画面

- `PrintWindow(hwnd, hdc, PW_RENDERFULLCONTENT=2)` 能从**被遮挡的后台窗口**取到完整画面 —— 整个方案成立的基础。
- 但 Electron 窗口用 `PrintWindow` 有时抓到旧帧，**不能用来判断「界面现在是什么样」**；只适合做识别输入，判断「点掉没有」要靠别的手段（关键词消失 / 副作用）。
- 不要用 `CopyFromScreen` 抓屏去做识别：DPI 虚拟化后模糊拉伸，2x/3x 都认不全。

### 5.2 OCR

- **必须 2 倍放大后再识别**（`ocr_scale: 2`）。1 倍图里「框内居中粗体按钮字」会被整体漏掉，只认出正文；2 倍起「允许」「拒绝」稳定可读。
- 5.1 里做 WinRT OCR 必须先 `Add-Type -AssemblyName System.Runtime.WindowsRuntime`，否则 `System.WindowsRuntimeSystemExtensions` 找不到；`[ushort]` 在 5.1 报 `Unable to find type`，要用 `[UInt16]`。
- **反色识别「允许一次」已被证伪**：反色后连白底的「拒绝」都丢了，只剩一个 `esc`。别再走这条路。

### 5.3 坐标：两种 DPI 系数，不做就偏 80~100px

`PrintWindow` 图里的文字坐标是「应用自己的坐标」：

- **DPI 未适配的应用**（WinForms、PowerShell 造的窗口）给的是虚拟坐标，×1.25（125% 缩放）= 屏幕物理像素；
- **Per-Monitor 适配的**（Electron 系，豆包属这类）本身就是物理像素，系数 1.0。

用 `GetWindowDpiAwarenessContext` + `GetDpiForSystem` 自动判别（函数 `[Native.ForceFg]::CoordScale()`）。窗口矩形必须用 `GetWindowRect`（物理像素），不要用 UIAutomation 的 `BoundingRectangle`（给逻辑坐标）。

### 5.4 按钮怎么认：OCR 读不出，就按颜色找

真实卡片的两个按钮：左「拒绝 esc」白底描边，右「允许一次 Ctrl+Enter」**蓝底白字实心**。蓝底白字 OCR 正片读不出、反色也读不出。

改成**像素找蓝色实心块**（`Find-BlueButton`）：

- 蓝色判据：`B ≥ 140` 且 `B-R ≥ 50` 且 `B-G ≥ 25`
- 40×20 网格里密度 ≥ 55%、每格 ≥ 120 像素，八连通合并成块
- 块要求：宽 ≥ 100、高 ≥ 28、宽高比 2.5~8、块内像素 ≥ 2000，取面积最大的一块

实测定位到 `块(1020,940) 200x40 像素7296`，与截图里按钮位置完全吻合；聊天正文页面只会命中关键词、找不出这种块，所以不会误点。

⚠️ 这里有**一个真实变量名坑**：循环里的 `$h` 会覆盖图片高度变量 `$H`（PowerShell 变量名不区分大小写），曾导致算出 `h=-920`、中心 y 错到 460。改这段代码时务必改名。

### 5.5 三重安全判据（宁可漏，不许错）

同时满足才点，缺一不点：

1. 窗口属于 `apps` 白名单进程（默认 `doubao`、`workbuddy`）；
2. 窗口里有关键词（授权 / 允许 / 权限 / 申请 / 同意）；
3. **蓝块左侧、同一行带（±30px）内有一小段短文字**，且这段文字含拒绝类词 **或** 快捷键 `esc`。

第 3 条是防误点的关键，也踩过坑：真实卡片 OCR 经常把「拒绝」整个漏掉、只剩左边的 `eSC`。一开始死认「拒绝」两个字，结果卡了 4 分钟没点（十几条 `蓝块兜底跳过`）。改成「位置（左侧同带）+ 词或 esc」后立刻点通（日志 `左侧旁证「eSC」`）。

**若连 `esc` 都读不出，这条兜底会继续拦着不点 —— 这是故意的。**

另有文字路径（`允许类词 + 拒绝类词同一行带`）用于 WorkBuddy 那种白底描边按钮；两条路互为兜底。

### 5.6 抢前台：注入输入不算人操作

- 裸 `SetForegroundWindow` 会被系统前台锁挡住（日志 `切前台失败`）。
- `AttachThreadInput + keybd_event(ALT)` 那套也失效 —— 它发的是**注入型输入**。
- `SystemParametersInfo(SPI_SETFOREGROUNDLOCKTIMEOUT)` 传数值会 `0xC0000005` 崩；本机 `ForegroundLockTimeout = 200000`、`ForegroundFlashCount = 7`（保持原值别改）。
- **可行解：驱动级真实输入**。发一个 F24 后，系统「最后一次真实输入」的空闲时长从 `11265 ms` 变成 `203 ms`（`keybd_event` / `mouse_event` 前后这个数字一动不动 —— 这就是判据）。
- 实际做法 `[Native.ForceFg]::BringSmart(hwnd)`：先试 `Force()`，不行就 `HWND_TOPMOST` + **驱动级真实点击窗口标题栏**。实测能把占着前台的《群星》顶掉（日志 `置前成功：现前台 hwnd=...`）。
- 副作用：置顶约 0.16s、移动光标点标题栏、再还原，全程约 1 秒；跑全屏游戏时建议 `focus_off`。

### 5.7 最小化 / 托盘

- UIAutomation 的 `RootElement` **不枚举最小化窗口**，豆包一最小化守器整轮瞎。用 `EnumWindows + IsIconic`（`ListIconicWindows(pids,"Chrome_WidgetWin_1")`）自己找，主循环在 `visibleHits=0` 时 `ShowWindow(h, SW_RESTORE=9)` 还原。
- **被彻底收进托盘（主窗已销毁）救不回来**：`EnumWindows` 只剩一个 520×720 隐藏子窗，任何方法都无效，需要人点托盘图标。
- 找豆包主窗**不要信** `Get-Process doubao | MainWindowHandle`（常为 0），要按 pid + 窗口类 + 面积自己筛。

### 5.8 工程细节（每条都曾让脚本哑火）

- **PS 5.1 按 GBK 读 UTF-8 无 BOM 的 .ps1**，中文会崩 → 所有 .ps1/.md 必须 `[IO.File]::WriteAllText(path, text, UTF8Encoding($true))`（带 BOM）。
- `$pid`、`$h` 是保留/易撞变量，别拿来当自己的变量名。
- `Add-Type` 的 C# 里用 `StringBuilder` 必须写全 `System.Text.StringBuilder`，否则整个类编译失败（`Cannot add type. Compilation errors occurred`）。
- `Add-Content` 写日志撞上别的进程读同一文件会抛 IOException 并打断整轮 → `Write-Log` 已做失败重试 3 次。
- 路径里有 `User Data` 空格，`Start-Process -File` 不加引号会被截断 → 拼成带引号的单一参数串。
- 新窗口要等约 0.9 秒再认；看到关键词但没配成按钮对的窗口隔 2 秒重扫最多 6 次（按钮可能比正文晚一拍画出来）。
- 截图目录只留最近 40 张。

### 5.9 性能：快筛跳过 OCR

- `interval_seconds`：1.5 → **0.6 秒**。
- `Test-BlueHint`：抓图后在内存位图上按 4px 步长、只扫窗口下半部分（y ≥ 0.35H），攒够 250 个蓝色采样点才进 OCR；**没蓝块就整轮跳过 OCR**（2 倍放大 + 识别是最贵的一步）。
- 跳过时**故意不更新画面哈希**，下一轮重新判断，避免把「漏看」固化成「已看过」。
- 每 4 秒强制走一次完整 OCR 兜底（防 WorkBuddy 白底按钮被快筛漏掉）。
- 实测：`-Once` 单轮含启动与 `Add-Type` 编译 4.6 秒；常驻循环里单轮亚秒级。

### 5.10 整轮异常保护（v2 新增，修的是「守器静默死掉」）

**故障现象**（2026-12-31 19:02:08）：日志走到「文字按钮对配不上，改用蓝色主按钮…旁证「拒绝」」→「窗口不在前台，正在把它切到前台…」**之后断片，进程消失**。此后所有弹窗都变回要人手点，用户体感就是「怎么又开始让我授权」。

**原因**：主循环里任何一处未捕获异常都会直接终止整个 `while ($true)`。

**修法**：把整个主循环包进 `try/catch`，单轮任何未捕获异常只写一条 WARN 后继续：

```
本轮异常已拦下，守器继续：<异常信息>
```

`ErrorActionPreference` 保持 `Stop`（否则单条命令出错会静默变空值，更难查），异常边界统一收在主循环这一层。

**注意**：交接时该分支日志计数为 **0**，说明这段时间没再抛异常，**不等于**这条保护被验证过。做压力测试时可故意制造异常（例如临时把一个函数改成 `throw`）确认它会写 WARN 而不是退出。

---

## 6. 授权模型（三个维度 + 全部配置项）

### 6.1 维度一：授权策略 `approve_policy`

| 值 | 行为 | 适用场景 |
| --- | --- | --- |
| `all` | 常驻，见一张批一张，直到 `stop` | 人不在电脑前、长时间让 Agent 干活（默认） |
| `single` | 只批眼前这一张，点完**自动退出** | 只想放行当前这一步，之后恢复人工 |
| `timed` | 常驻，但到期后自动退出 | 临时开一段窗口（默认 30 分钟，可 `-Minutes` 指定） |

### 6.2 维度二：会话范围 `session_scope`

| 动作 | 写入 `config.json` | 含义 |
| --- | --- | --- |
| `session_all` | `session_scope=all`，`session_titles=[]` | 豆包/WorkBuddy **任何窗口**弹的卡都批 |
| `session_current` | `session_scope=only`，`session_titles=[当前会话标题]` | 只批**当前这个会话**窗口的卡 |
| `session_multi` | `session_scope=only`，`session_titles=[若干个标题片段]` | 只批**列出来的这几个会话** |

**匹配方式**：标题**包含**匹配（不是全等）。所以 `-Titles "DSH"` 能匹配 `<某个会话标题> - 豆包`。

**`session_current` 怎么定的**：「前台那个窗口（日志里标 ★）优先，否则取列表第一个」。所以切单会话时**建议先把目标会话窗口点一下放到前台**，否则可能选到另一个窗口。

**改会话范围会自动重启守器**，并按原模式/策略/剩余限时接续，不会重置计时。

**坑**：豆包窗口标题跟着会话名走，改会话名后白名单就对不上了（日志会一直刷「会话范围外，跳过」）。解决：重跑一次 `session_current`，或把标题片段写短一点（如只写关键词）。

**过滤生效时的日志**：`会话范围外，跳过 标题='...'`（DEBUG 级，只进文件不刷屏）。被过滤的窗口仍计入「可见窗口」，所以不会误触发「全部最小化 → 自动还原」的逻辑。

### 6.3 维度三：运行开关

| 动作 | 作用 |
| --- | --- |
| `focus_on` / `focus_off` | 是否抢前台（`steal_focus`）。跑全屏游戏时关掉 |
| `install` / `uninstall` | 写/删登录自启，`install` 会立刻起一份 |

### 6.4 配置项全表（`config.json`）

| 键 | 现值 | 含义 |
| --- | --- | --- |
| `mode` | `auto` | `auto` 真点 / `dry_run` 只记录 |
| `interval_seconds` | `0.6` | 轮询间隔 |
| `cooldown_seconds` | `6` | 同一目标点击后的冷却 |
| `apps` | `doubao`, `workbuddy` | 白名单进程名（小写、不带 .exe） |
| `allow_words` | 13 条 | 允许类按钮文字（允许一次 / 允许并继续 / 始终允许 / Allow once / Always allow ...） |
| `deny_words` | 9 条 | 拒绝类按钮文字（拒绝 / 取消 / 暂不 / Deny / Cancel ...） |
| `keywords` | 授权/允许/权限/申请/同意 | 窗口必须含其中之一才继续判断 |
| `require_foreground` | `true` | 是否要求目标窗口在前台（配合 `steal_focus`） |
| `require_pair` | `true` | 必须成对出现（**不要关**） |
| `max_button_text_len` | `14` | 「按钮」文字最长长度（超过就是正文，不是按钮） |
| `band_tolerance_px` | `45` | 同一行带的容差 |
| `ocr_scale` | `2` | OCR 放大倍率 |
| `steal_focus` | `true` | 后台窗口也抢前台来点 |
| `restore_focus` | `true` | 点完把焦点还给原窗口 |
| `restore_minimized` | `true` | 最小化窗口自动还原（无人值守需要；人在电脑前嫌烦可关） |
| `real_input` | `true` | 用驱动级真实点击（失败自动回落注入式） |
| `save_shots` | `true` | 命中时存截图 |
| `approve_policy` | `all` | 授权策略，见 6.1 |
| `single_timeout_seconds` | `180` | 单点模式下等不到卡片时的自动退出时间（秒） |
| `expire_minutes` | `0` | 限时授权分钟数，`0` = 不限时；也可由 `-Minutes` 覆盖 |
| `session_scope` | `all` | `all` / `only`，见 6.2 |
| `session_titles` | `[]` | 会话标题片段数组（`only` 时生效，包含匹配） |

---

## 7. 对外动作（`approve.ps1 -Action <x>`）

| 动作 | 参数 | 作用 |
| --- | --- | --- |
| `status` | — | 在不在跑、pid、模式、策略、**会话范围**、今日日志尾部、最近截图 |
| `start` | — | 后台常驻，`dry_run` 只记录不点 |
| `auto` | — | 后台常驻真点（先替掉已有实例） |
| `all` | `-Minutes N` | **全部授权**：常驻，见一张批一张；带 `-Minutes` 即限时版 |
| `single` | — | **单点授权**：只批一张就退出；等不到卡片 `single_timeout_seconds` 后退出 |
| `timed` | `-Minutes N`（默认 30） | **限时授权**：常驻 N 分钟后自动退出 |
| `session_all` | — | 会话范围 = 全部会话 |
| `session_current` | — | 会话范围 = 只看当前（前台）会话 |
| `session_multi` | `-Titles "A,B"` | 会话范围 = 只看列出的几个会话（标题片段） |
| `stop` | — | 停掉所有常驻实例 |
| `list` | — | 列出会监视哪些窗口（校准用） |
| `dump` | — | 单轮识别并把 OCR 全文打出来（排错用，**慢且会点击**） |
| `focus_on` / `focus_off` | — | 开关抢前台（改完自动按原模式重启） |
| `install` | — | 写登录自启并立刻以 `auto` 起一份 |
| `uninstall` | — | 删自启并停常驻（不删技能目录） |

**底层调试参数**（`watch_approve.ps1` 直接调）：

| 参数 | 作用 |
| --- | --- |
| `-Once` | 只跑一轮就退出（含启动与 Add-Type 编译约 4.6 秒） |
| `-ListWindows` | 列出全部可见窗口（exe / hwnd / 矩形 / 标题 / 是否前台） |
| `-Dump` | 单轮识别 + OCR 全文 |
| `-Bring` | 强制把目标窗口切到前台 |
| `-SessionTitlesOnly` | 只输出当前豆包/WorkBuddy 窗口标题（`TITLE|` 前缀，★=前台），给 `approve.ps1` 组装白名单用 |
| `-Mode` / `-Policy` / `-ExpireMinutes` / `-ConfigPath` | 由入口脚本传入，一般不手填 |

---

## 8. 实测证据（2026-12-31，可直接去日志核对）

| 场景 | 日志关键行 | 结论 |
| --- | --- | --- |
| 真实卡片连批 | `[已点击]` × 102 | 判据在真实界面上稳定命中 |
| 安装类授权 | `是否允许安装 RustDesk 服务模式...` → 已批 | `rustdesk` 进程真的起来了 |
| ADB 类授权 | `是否允许通过 ADB 执行滑动操作...` → 已批 | `adb` 常驻 2 进程、`scrcpy` 起来 |
| esc 旁证判据 | `左侧旁证「eSC」` | 只读到 `eSC` 也能安全点通 |
| 抢前台 | `置前成功：现前台 hwnd=...` | 能把占着前台的《群星》顶掉 |
| 单点模式 | `单点授权模式：已批 1 次，本次守候结束` × 2 | 批一张即退出，复核已通过后才退 |
| 会话过滤 | `会话范围外，跳过 标题='...'` × 115 | 白名单真能拦住别的会话 |
| 启动横幅 | `启动 \| auto 会真的点 \| 授权策略=... \| 会话范围=... \| 限时...` | 每次启动把三维参数打印清楚，排错先看这行 |

启动横幅长这样，一眼能看出当前是什么配置：

```
启动 | auto 会真的点 | 授权策略=全部授权（一直守，见到就批） | 会话范围=全部会话 | 不限时 | 轮询=0.6s | OCR=zh-Hans-CN | 放大=2.0x | 抢焦点=True | 驱动输入=True
```

---

## 9. 已知边界（做不到的，别承诺）

1. **要输 Windows 登录密码的授权**（豆包建虚拟桌面那一步）—— 不填密码，也不应代填。
2. **UAC 提权弹窗**（带盾牌）—— 在安全桌面上，任何脚本都点不了。
3. **手机 App 内部的确认** —— 不在电脑屏幕上。
4. **豆包彻底收进托盘**（主窗销毁）—— 只能人点托盘图标。
5. 卡片 OCR 读不出 `esc` 时兜底会保守不点（宁可漏）。
6. 白名单之外的软件弹窗不点（**别随手扩白名单**，会误点别的软件）。
7. **必须电脑端在跑**：手机只能发指令，执行仍在电脑上。电脑关机 / 注销 / 守器被杀，就等于没人批。

---

## 10. 开源前必改清单（逐条可执行）

### 10.1 必须脱敏

- [ ] 删 `logs\shots\`（现 64 张，含用户屏幕与聊天内容）
- [ ] 删 `logs\watch_*.log`（含窗口标题，例如用户自己的会话名）
- [ ] 删 `logs\tmp_ocr.png`、`logs\tmp_blue.ps1`、`logs\tmp_inv_probe.ps1`（调试残留）
- [ ] `SKILL.md` / `HANDOVER.md` 里含本机路径与实测时间线 —— 抽成通用版，把「本机实测」改写为「参考环境实测」

### 10.2 必须去硬编码

- [ ] `watch_approve.ps1` 里的 `[DllImport(@".\lib\interception.dll")]` —— 本机私有路径。改成从 `config.json` 读 `interception_dll`，或按 `$PSScriptRoot\lib\interception.dll` 探测；找不到就走注入式回落
- [ ] 注册表值名 `AutoApprove` 加前缀（如 `AutoApprove-<AppName>`），避免与他人冲突
- [ ] 默认 `apps` 白名单只留示例，README 说明怎么加自己的应用

### 10.3 建议的改造方向

1. **配置驱动多应用 profile**：把「5.4 蓝块判据 + 5.5 三重判据」抽成每 app 一段 profile（按钮配色、旁证词表、是否允许抢前台），现在只有一套通用规则。
2. **Interception 变可选插件**：默认注入式，检测到前台锁才提示装驱动；README 给出驱动安装与 `interception.dll` 的合法获取方式（**不要直接打包 DLL**）。
3. **托盘 UI / 全局热键**，比命令行友好；热键建议做成「点一下临时切全部授权 5 分钟」。
4. **加点击频率上限**：例如每分钟最多 N 次，防规则出错时连续误点（现在只有 6 秒冷却）。
5. **新用户默认 `dry_run`**：首装先干跑，确认认对了再开真点。
6. **把这套三维模型做成状态机**：策略 × 会话范围 × 时限，目前是三个独立参数，配置组合多时建议加一个"预设"概念（如 `preset=remote` / `preset=desk`）。

### 10.4 合规与免责（必须写进 README）

- 用途限定：**在自己拥有、且自己在场的电脑上，替代本人手点授权**。
- 明确禁止：用于绕过**他人**机器上的授权/安全确认，或作为提权/躲避审计工具。
- 提醒使用者：这类工具会被杀软/EDR 关注（模拟输入 + 常驻 + 读屏），开源时把行为写清楚（只读指定进程窗口、只发鼠标点击、不联网）。
- 建议加 LICENSE（MIT 最省事）与 `.gitignore`（`logs/`、`*.png`）。

---

## 11. 验收：怎么证明改造后没坏

**第一步：仿真闭环**

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "<技能目录>\tests\_run_loop_test.ps1"
```

它会弹一个仿真授权窗（「允许」+「拒绝」），等守器认出来、点掉，按钮回调把回执写进 `tests\_test_result.txt`。判定标准只有一条：**`RESULT=ALLOW_CLICKED`**。

**第二步：会话范围过滤**

```powershell
# 设一个必然匹配不上的白名单，跑几秒，然后去日志里找「会话范围外，跳过」
powershell.exe ... -File "<技能目录>\approve.ps1" -Action session_multi -Titles "绝不可能匹配XYZ"
powershell.exe ... -File "<技能目录>\approve.ps1" -Action session_all     # 测完立刻恢复
```

**第三步：限时到期**（交接时未完成，请补）

```powershell
powershell.exe ... -File "<技能目录>\approve.ps1" -Action timed -Minutes 1
Start-Sleep 80
# 日志应出现「限时授权到期」，随后 -Action status 应为 running_count=0
```

⚠️ 这一步会让守器在计时期间**照常批卡**，到期后自动停 —— 如果使用者指望它一直守着，测完记得 `-Action all` 恢复。

**第四步：真实卡片（唯一可信的验收）**

找一个真实会弹卡的场景（让 Agent 装个小软件 / 跑一条 adb 命令）。验收标准不是日志说「点掉了」，而是**副作用真的发生**：进程起来、文件出现。

**第五步：别忘收尾**

跑完 `-Once` 或回归测试后，守器可能被停掉，务必 `-Action status` 看到 `running_count=1`；否则 `-Action all` 重启。

**改动任何 .ps1 之后**，必须先做两件事再跑：转 UTF-8 BOM、用 `[System.Management.Automation.Language.Parser]::ParseFile` 做语法自检（0 错误才允许执行）。

---

## 12. 未解决问题（留给接手人）

| # | 问题 | 现状与线索 |
| --- | --- | --- |
| 1 | 仿真回归「点了但没点中」 | 18:44、18:58 两次复现：点击落在 `(924,549)`（DPI 系数 1.25，与按钮中心误差 2px），复核仍见按钮对、`_test_result.txt` 未生成。真实卡片 102 次全通。怀疑：① 全屏 `NVIDIA GeForce Overlay` 窗口可能吞点击；② `RealClick` 静默回落到注入式被吞。**优先定位这条** |
| 2 | 限时授权到期退出未实测 | 代码路径已实现（主循环按 `expire_minutes` 自行退出并写「限时授权到期」），参数生效已验证（19:01:35 启动日志），但两次都没走到时间点（一次被崩溃打断、一次被中断）。按第 11 节第三步补测 |
| 3 | 单点 / 限时的「剩余时间」接续 | `Set-FocusFlag` 等重启路径会按剩余分钟接续而不是重新计时；多参数组合（timed + session_multi + 重启）没做矩阵测试 |
| 4 | OCR 读不出 `esc` 时保守不点 | 刻意保留的「宁漏不误」，是否加别的旁证（如按钮像素形状）未定 |
| 5 | `restore_minimized=true` 会让窗口反复弹出 | 无人值守需要它；人在电脑前玩游戏时嫌烦，需提供「按时间段关」或「仅托盘提示」策略 |
| 6 | 多显示器 / 非 125% 缩放 / 非 2560×1440 未验证 | 坐标换算逻辑本身通用，但没在多配置实测 |
| 7 | 其它 Electron 应用（VS Code、微信、QQ）未验证 | 判据通用，但蓝块配色 / 旁证词表未必适配 |
| 8 | 会话标题会被用户改 | 改会话名后白名单失配，只能重设；可考虑改成按 hwnd 锁定 + 标题兜底 |
| 9 | 弹窗频次治本在上游 | 让 Agent 把多条命令合并成一条执行，弹窗数能少一半以上 |

---

## 13. 三分钟上手

```powershell
$d = "<技能目录>"

# 1) 先干跑，确认认对了目标窗口
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$d\approve.ps1" -Action start
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$d\approve.ps1" -Action list

# 2) 开真点（默认全部授权 + 全部会话 + 不限时）
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$d\approve.ps1" -Action all

# 3) 只想批当前这个会话
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$d\approve.ps1" -Action session_current

# 4) 只想临时开 30 分钟
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$d\approve.ps1" -Action timed -Minutes 30

# 5) 固定成开机自启（之后不用再管）
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$d\approve.ps1" -Action install

# 随时看状态
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$d\approve.ps1" -Action status
```

---

## 14. 日常怎么用（给最终使用者，不是接手人）

对着 Agent 说这几句就行，不需要记脚本：

| 说 | 效果 |
| --- | --- |
| 开授权 | 切全部授权常驻（`session_all` + `all`） |
| 单点授权 | 只批下一张 |
| 限时授权 20 分钟 | 常驻 20 分钟后自动停 |
| 授权只批这个会话 / 授权这几个会话 | 切换会话范围 |
| 授权状态 | 报进程、模式、会话范围 |
| 关授权 | 停掉常驻 |

---

## 15. 给接手人的一句话

这套东西真正的价值不是「能点按钮」，而是**第 5 节那十来条踩出来的结论**：哪条路是死路（UIA 读控件、反色 OCR、注入式输入绕前台锁、`PrintWindow` 判现状）、哪条是活路（PRINTFULLCONTENT 取图、2x OCR、双 DPI 系数、蓝块 + 位置旁证、驱动级真实输入）。改造时把这些当约束，别重新试一遍死路。

第二条价值是**第 6 节那套三维授权模型**：授权不是「开/关」二元，而是「批多久（策略）× 批哪些会话（范围）× 谁在不在场（限时）」。这是从一个真实远程办公场景里长出来的，比任何通用设计都贴合。
