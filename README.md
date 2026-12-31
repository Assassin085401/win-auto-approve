# auto-approve — Windows 桌面授权弹窗自动代按

> 一个零依赖的纯 PowerShell 常驻守器：认出豆包工作 / WorkBuddy 桌面客户端弹出的「拒绝 esc / 允许一次 Ctrl+Enter」授权卡片，用**驱动级真实鼠标点击**替你按下「允许」。
>
> 适用场景：人不在电脑前、只能用手机遥控电脑让 Agent 干活，但每个工具调用都要人回电脑点一次授权。

**English TL;DR** — A dependency-free PowerShell watcher that recognises approve/deny permission dialogs in Electron-based AI agent clients (Doubao Work, WorkBuddy) via system OCR + pixel heuristics, and clicks "Allow" using driver-level real mouse input. Three approval policies, three session scopes, optional time limit. Windows 10/11 + PowerShell 5.1 only.

---

## 为什么需要它

现在这些 AI Agent 客户端的「权限」有两层，很容易搞混：

| 层 | 是什么 | 官方能不能关掉 |
| --- | --- | --- |
| 风险动作授权 | 文件读写、联网、发消息这类 | 能。设置里有「始终询问 / 按需确认 / 全部允许」三档 |
| **单次工具调用确认** | 每次 Agent 跑命令都弹一张卡片，点一次只对**那一次**生效 | **不能**。没有「以后别再问」选项 |

所以会出现这个反直觉的现象：**你把「全部允许」点满了，Agent 每跑一条命令还是要你点一次。** 而且这些卡片只在电脑端客户端窗口里弹，手机端看不到、也没有远程批准入口。

这套工具就是补这一层：它盯着那两个窗口，认准卡片，自己点掉。

⚠️ 它**不是**绕过安全机制的工具：点击行为和你在电脑前手点完全一样，只是替代了你的手。UAC 提权弹窗、系统登录密码框它一律点不到（也不该点）。

它要认的就是这种东西（真实弹窗截图；请求正文里的本地路径与设备地址已隐去）：

![真实授权卡片](docs/img/real-card.png)

---

## 三种授权策略 × 三种会话范围

**策略**（批多久）

| 策略 | 行为 |
| --- | --- |
| `all` | 常驻，见一张批一张，直到你 `stop` |
| `single` | 只批眼前这一张，点完自动退出 |
| `timed` | 常驻 N 分钟后自动退出，`-Minutes` 指定 |

**会话范围**（批哪些会话）

| 范围 | 行为 |
| --- | --- |
| `session_all` | 两个客户端任何窗口弹的卡都批 |
| `session_current` | 只批当前这个会话窗口 |
| `session_multi` | 只批你列出来的几个会话（标题片段包含匹配） |

两者自由组合，例如「只批这个会话、批 30 分钟后停」：

```powershell
.\approve.ps1 -Action session_current
.\approve.ps1 -Action timed -Minutes 30
```

---

## 快速开始

**前提**：Windows 10/11 x64、PowerShell **5.1**（不是 pwsh 7）、系统已装中文 OCR 语言包 `zh-Hans-CN`。

```powershell
# 0) 判定语言包在不在（没有会认不出中文按钮）
Get-WindowsCapability -Online -Name '*OCR*' | Where-Object Name -like '*zh-Hans*'

# 1) 先干跑：只记录不点，确认它认对了目标窗口
.\approve.ps1 -Action start
.\approve.ps1 -Action list

# 2) 开真点
.\approve.ps1 -Action all

# 3) 开机自启（之后不用再管）
.\approve.ps1 -Action install

# 随时看状态
.\approve.ps1 -Action status
```

`-Action start` 是 dry-run：日志里会记「认到了哪张卡、按钮在哪」，但不点。建议新环境先这样跑一轮，确认判据在你这套界面/分辨率上成立。

> **配置默认也是干跑**：`config.example.json` 首次运行会被复制成 `config.json`，其中 `mode` 出厂是 `dry_run`（只记录不点击）。确认它认对了窗口和按钮，再自己改成 `"mode": "auto"`，或者直接用 `-Action all`。这一步别省。

---

## 日常怎么用

| 你说 / 你做 | 效果 |
| --- | --- |
| `approve.ps1 -Action all` | 全部授权，常驻 |
| `approve.ps1 -Action single` | 只批下一张 |
| `approve.ps1 -Action timed -Minutes 20` | 限时 20 分钟 |
| `approve.ps1 -Action session_current` | 只批当前会话 |
| `approve.ps1 -Action session_multi -Titles "会话A,会话B"` | 只批这几个会话 |
| `approve.ps1 -Action status` | 在不在跑、什么模式、会话范围、日志尾部 |
| `approve.ps1 -Action stop` | 停掉 |
| `approve.ps1 -Action uninstall` | 删自启并停掉 |

改任何参数后**会自动重启守器**，并按原策略和剩余限时接续。

---

## 验收：怎么证明它真的在工作

日志说「已点击」只是旁证，四条里至少跑前三条：

1. **仿真闭环**（不需要真实弹窗）：

```powershell
.\tests\_run_loop_test.ps1
```

它会弹一个仿真授权窗（「允许」+「拒绝」），等守器认出并点掉，按钮回调把回执写进 `tests\_test_result.txt`。判定标准只有一条：`RESULT=ALLOW_CLICKED`。仿真窗长这样（它只用来验链路，不是真实卡片）：

![仿真授权窗](docs/img/sim-dialog.png)

2. **会话范围过滤**：设一个必然匹配不上的会话名，日志里应持续出现「会话范围外，跳过」。
3. **限时到期**：`-Action timed -Minutes 1`，等 80 秒，日志应出现「限时授权到期」，`status` 应为 `running_count=0`。
4. **真实卡片**（唯一可信的验收）：验收标准不是日志说点掉了，而是**副作用真的发生**——`rustdesk` 进程起来、`adb` 起两个进程、目标文件出现。日志说「该窗口已不是授权框」只能算旁证。

改了任何 `.ps1` 之后两件事必做：存成 **UTF-8 带 BOM**（PS 5.1 按 GBK 读无 BOM 的 UTF-8 会把中文读崩），以及用 `[System.Management.Automation.Language.Parser]::ParseFile` 做语法自检（0 错误才允许执行）。

---

## 出问题先看这三步

```powershell
.\approve.ps1 -Action status          # 在不在跑
.\watch_approve.ps1 -Dump             # 这一轮认到了什么字
# 再看 logs\shots\ 里最新那张截图，对照是"没认到"还是"认到但没点"
```

| 症状 | 最可能原因 |
| --- | --- |
| 弹窗没人点 | 守器没在跑（`running_count=0`，被系统清理或被杀） |
| 日志刷「会话范围外，跳过」 | 会话被改名了，`session_titles` 对不上，改用 `session_current` 重记 |
| 频繁「蓝块兜底跳过」 | 拒绝类旁证读不出（常见只剩 `eSC`），或按钮不是蓝色 |
| 显示点了但没生效 | 真实输入被吞：看启动横幅 `驱动输入=True/False`，False 说明驱动级输入不可用 |
| 老报「切前台失败」 | 前台被全屏程序占着，`.\watch_approve.ps1 -Bring` 强制置前一次；玩游戏时先 `-Action focus_off` |
| 屏幕上窗口反复弹 | `restore_minimized=true` 在定时还原最小化窗口，人在电脑前设 `false` |
| 日志反复 `路径中具有非法字符` | 会话标题里有 `"` `<` `>` `\|` 这类字符，写调试截图的文件名被带坏，每轮被吞一次识别；可先改标题或关 `save_shots` |
| 脚本报错 / 中文乱码 | 文件没存 UTF-8 **带 BOM** |

---

## 怎么加自己的应用

改 `config.json` 的 `apps`：

```json
"apps": [
  { "process": "doubao" },
  { "process": "workbuddy" },
  { "process": "your-app" }
]
```

`process` 是进程名（小写、不带 `.exe`）。

**别把浏览器整类加进来** —— 网页里也有「允许」按钮，会误点。真要加，先把 `mode` 改成 `dry_run` 跑一段，看日志里它盯到的都是什么窗口。

**光加白名单不够，判据也要跟着改**：真正决定认不认得出按钮的是两条——① 蓝色块阈值（`Find-BlueButton`：`B≥140`、`B-R≥50`、`B-G≥25`，宽≥100、高≥28、宽高比 2.5~8）；② 拒绝类旁证词表（`deny_words` + `esc`）。目标应用的按钮是绿的、灰的、描边的，或者文案不是中文/不是这套词，它**永远不点**（不会误点，但也没用）。改之前先用 `-Action dump` 把目标弹窗的 OCR 全文和截图打出来，量颜色和尺寸再动阈值，改完必须用仿真回归验一遍。

---

## 它怎么认出按钮的（三段，缺一不点）

1. 窗口属于 `apps` 白名单；
2. 窗口里出现关键词（授权 / 允许 / 权限 / 申请 / 同意）；
3. **蓝色实心块**（像素判据：`B≥140 且 B-R≥50 且 B-G≥25`，成块、宽≥100、高≥28）+ 它**左侧同一行带**有一小段短文字，含拒绝类词或 `esc`。

第 3 条是防误点的关键：授权卡的按钮恒定为「左白底拒绝 / 右蓝底允许」，而聊天正文里不会出现这种结构的蓝块 + 左侧短旁证。

落到图上就是这两个框（图为真实弹窗截图）：

![判据落在图上](docs/img/real-card-detected.png)

实现细节、踩过的坑（为什么不能用 UIAutomation、为什么注入式输入绕不过前台锁、两种 DPI 系数怎么判）都在 [`docs/HANDOVER.md`](docs/HANDOVER.md)。

---

## 依赖与边界

| 项 | 说明 |
| --- | --- |
| PowerShell | **必须 5.1**。pwsh 7 里 `Add-Type` 编译含 `Bitmap`/`Graphics` 的 C# 会报 CS1069 |
| 权限 | **普通用户即可，不要管理员运行** |
| 第三方库 | 无。不需要 Python、不需要 pip |
| Interception（可选） | 装了才能顶掉占着前台的全屏程序（游戏等）。**不装也能用**，普通窗口能直接点；装了不生效会自动回落到注入式 |
| 多显示器 / 非 100%/125% 缩放 | 逻辑通用，但只在一套 2560×1440 @125% 上实测过 |

**做不到的**：UAC 提权弹窗、要输 Windows 登录密码的框、手机 App 内部的确认、被彻底收进托盘（主窗口已销毁）的客户端。

---

## 卸载

```powershell
.\approve.ps1 -Action uninstall    # 删开机自启 + 停常驻
```

技能目录本身不会被删，手动删文件夹即可。

---

## 合规与免责

- **用途限定**：在你自己拥有、且你自己在场的电脑上，替代你本人手点授权。
- **禁止**：用于绕过他人机器上的授权/安全确认，或作为提权、躲避审计的工具。
- 这类工具会被杀软 / EDR 关注（模拟鼠标输入 + 常驻 + 读屏）。它的行为边界是明确的：**只读 `apps` 白名单里进程的窗口画面，只往自己屏幕发鼠标点击，不联网、不上传任何东西**。源码不长，建议自己读一遍再跑。
- 使用风险自负。它按规则判断，规则可能判错 —— 这也是为什么默认只认「蓝块 + 左侧拒绝旁证」这种很窄的结构。

---

## 目录结构

```
approve.ps1            统一入口（启动/停止/状态/模式切换/自启）
watch_approve.ps1      识别引擎 + 常驻循环（核心算法）
config.example.json    配置示例（首次运行会自动复制成 config.json）
docs/HANDOVER.md       移交文档：设计、踩坑、验收方法、未解决问题
docs/SKILL.md          给 AI Agent 读的技能说明（怎么调这套脚本）
docs/img/              README 配图（真实弹窗截图，正文已脱敏）
tests/                 仿真授权窗 + 闭环回归脚本
logs/                  运行日志与命中截图（已在 .gitignore 里）
```

---

## 已知问题

- 仿真回归脚本偶发「点了但没点中」（真实卡片则稳定通过），怀疑是全屏 Overlay 类窗口吞点击，未定位。
- 限时授权的「到期自动退出」路径代码已实现，但只在很短的时限上验证过参数生效，长时限未做耐久测试。
- OCR 读不出 `esc` 时会保守不点（宁可漏，不许错）。
- 会话标题含 Windows 非法文件名字符（`"` `<` `>` `|`）时，写调试截图会失败，日志出现 `本轮异常已拦下，守器继续：路径中具有非法字符`，每轮空转一次识别；治本要净化文件名。
- 多显示器 / 非 125% 缩放 / 其他 Electron 应用（VS Code、微信、QQ）未验证：判据通用，但蓝块配色与旁证词表未必适配。

详见 [`docs/HANDOVER.md`](docs/HANDOVER.md) 第 12 节。

---

## License

MIT，见 [LICENSE](LICENSE)。
