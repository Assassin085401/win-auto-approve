# watch_approve.ps1  —— 豆包 / WorkBuddy 授权弹窗自动点「允许」  (零依赖 · 纯 PowerShell)
#
# 为什么长这样：豆包和 WorkBuddy 都是 Electron 自绘界面，系统 UIAutomation 读不到它们的按钮
# （实测：豆包主窗口只暴露 最小化/最大化/关闭，WorkBuddy 0 个按钮），所以只能靠"看屏幕"。
#
# 三层保险：
#   1. 只处理白名单进程的窗口（doubao / workbuddy），别的窗口一律不碰
#   2. 必须同时看到「允许类」和「拒绝类」两个按钮且在同一行带 —— 才认为这是确认框
#      （聊天记录里出现"允许"两个字不会被当成按钮）
#   3. 只有窗口在前台才会点；不在前台默认跳过（steal_focus=true 才会主动抢焦点）
#
# 用法：
#   powershell -File watch_approve.ps1 -ListWindows     看会盯哪些窗口
#   powershell -File watch_approve.ps1                  干跑观察（config.json 的 mode 决定）
#   powershell -File watch_approve.ps1 -Mode auto       真点
#   powershell -File watch_approve.ps1 -Once            只扫一轮

param(
    [ValidateSet('dry_run', 'auto')]
    [string]$Mode = '',
    # 授权策略：all=默认全部授权（一直守、见到就批）；single=单点授权（只批一张就退出）
    [ValidateSet('all', 'single')]
    [string]$Policy = '',
    # 限时授权：>0 表示 N 分钟后自动退出（0 = 不限时）
    [int]$ExpireMinutes = 0,
    [switch]$Once,
    [switch]$ListWindows,
    [switch]$Dump,
    [switch]$Bring,
    # 只输出当前 doubao/workbuddy 的可见窗口标题（给 approve.ps1 做"单会话授权"用）
    [switch]$SessionTitlesOnly,
    [string]$ConfigPath = ''
)

$ErrorActionPreference = 'Stop'
# -SessionTitlesOnly 要吐"干净的标题"给父进程解析，不能把日志行混进 stdout
$script:quietHost = $false
if ($SessionTitlesOnly) { $script:quietHost = $true }
$root = $PSScriptRoot
if (-not $ConfigPath) { $ConfigPath = Join-Path $root 'config.json' }
# 首次 clone 时没有 config.json：从 config.example.json 复制一份，保证开箱能跑
if (-not (Test-Path -LiteralPath $ConfigPath)) {
    $exPath = Join-Path $root 'config.example.json'
    if (Test-Path -LiteralPath $exPath) { Copy-Item -LiteralPath $exPath -Destination $ConfigPath -Force }
    else { throw ("找不到配置文件：{0}（同目录也没有 config.example.json 可复制）" -f $ConfigPath) }
}
$logDir = Join-Path $root 'logs'
$shotDir = Join-Path $logDir 'shots'
New-Item -ItemType Directory -Force -Path $logDir, $shotDir | Out-Null
$logFile = Join-Path $logDir ("watch_{0}.log" -f (Get-Date -Format 'yyyyMMdd'))

# 截图只留最近 40 张，避免长期运行把磁盘塞满
try {
    $oldShots = @(Get-ChildItem -LiteralPath $shotDir -Filter '*.png' -ErrorAction SilentlyContinue |
            Sort-Object LastWriteTime -Descending | Select-Object -Skip 40)
    foreach ($o in $oldShots) { Remove-Item -LiteralPath $o.FullName -Force -ErrorAction SilentlyContinue }
}
catch { }

# ------------------------------------------------------------------ 原生 DLL 搜索路径
# Interception（可选）是原生 DLL，需要驱动 + interception.dll 两个东西：
#   驱动：github.com/oblitum/Interception 的 install-interception.exe（需管理员安装一次）
#   DLL ：同项目 build 出来的 interception.dll
# 按序查找：config 的 interception_dll → .\lib\interception.dll → .\interception.dll
# 找到就把所在目录加进本进程 PATH，下面的 DllImport 只写文件名，不写死任何绝对路径。
# 找不到也不影响启动，RealClick 会抛 DllNotFoundException 并被内部 catch 吞掉，
# 调用方自动回落到注入式点击（点不到被前台锁挡住的窗口，但普通窗口没问题）。
$cfg0 = (Get-Content -LiteralPath $ConfigPath -Raw -Encoding UTF8) | ConvertFrom-Json
$interceptionDir = $null
$candDll = @()
if (($cfg0.PSObject.Properties.Name -contains 'interception_dll') -and $cfg0.interception_dll) {
    $candDll += [string]$cfg0.interception_dll
}
$candDll += (Join-Path $root 'lib\interception.dll')
$candDll += (Join-Path $root 'interception.dll')
foreach ($c in $candDll) {
    if ($c -and (Test-Path -LiteralPath $c -PathType Leaf)) { $interceptionDir = Split-Path -Parent $c; break }
}
$script:hasInterceptionDll = $false
if ($interceptionDir) {
    $env:PATH = $interceptionDir + ';' + $env:PATH
    $script:hasInterceptionDll = $true
}

# ------------------------------------------------------------------ 原生调用
Add-Type -MemberDefinition '[DllImport("shcore.dll")] public static extern int SetProcessDpiAwareness(int v); [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();' -Name DpiUtil -Namespace Native -ErrorAction SilentlyContinue
try { [void][Native.DpiUtil]::SetProcessDpiAwareness(2) } catch { try { [void][Native.DpiUtil]::SetProcessDPIAware() } catch {} }

Add-Type -MemberDefinition '[DllImport("user32.dll")] public static extern bool SetCursorPos(int X, int Y); [DllImport("user32.dll")] public static extern void mouse_event(uint f, int dx, int dy, uint d, int e); [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow(); [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h); [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int c); [DllImport("user32.dll")] public static extern IntPtr GetWindow(IntPtr h, uint c);' -Name UiNative -Namespace Native -ErrorAction SilentlyContinue

Add-Type -MemberDefinition '[DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr hwnd, IntPtr hdc, uint flags);' -Name PwNative -Namespace Native -ErrorAction SilentlyContinue

# 抢前台专用：AttachThreadInput + ALT 解锁，绕过"后台进程不许抢焦点"的限制；
# 附带 PointBelongsTo，点之前确认坐标真的落在目标窗口上，防点歪。
Add-Type -MemberDefinition @'
[StructLayout(LayoutKind.Sequential)] public struct PT { public int X; public int Y; }
[StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left; public int Top; public int Right; public int Bottom; }
[DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
public static int[] RectOf(IntPtr h) {
    RECT r;
    if (!GetWindowRect(h, out r)) { return null; }
    int w = r.Right - r.Left; int hh = r.Bottom - r.Top;
    if (w <= 0 || hh <= 0) { return null; }
    return new int[] { r.Left, r.Top, w, hh };
}
[DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
[DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, IntPtr pid);
[DllImport("kernel32.dll")] public static extern uint GetCurrentThreadId();
[DllImport("user32.dll")] public static extern bool AttachThreadInput(uint a, uint b, bool f);
[DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
[DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int c);
[DllImport("user32.dll")] public static extern bool BringWindowToTop(IntPtr h);
[DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
[DllImport("user32.dll")] public static extern IntPtr WindowFromPoint(PT p);
[DllImport("user32.dll")] public static extern IntPtr GetAncestor(IntPtr h, uint flags);
public static bool Force(IntPtr h) {
    try {
        IntPtr fg = GetForegroundWindow();
        uint tidFg = GetWindowThreadProcessId(fg, IntPtr.Zero);
        uint tidMe = GetCurrentThreadId();
        bool attached = false;
        if (tidFg != 0 && tidFg != tidMe) { attached = AttachThreadInput(tidMe, tidFg, true); }
        ShowWindow(h, 9);
        BringWindowToTop(h);
        keybd_event(0x12, 0, 0, UIntPtr.Zero);
        keybd_event(0x12, 0, 2, UIntPtr.Zero);
        bool ok = SetForegroundWindow(h);
        if (attached) { AttachThreadInput(tidMe, tidFg, false); }
        return ok && (GetForegroundWindow() == h);
    } catch { return false; }
}
public static bool PointBelongsTo(int x, int y, IntPtr target) {
    try {
        IntPtr h = WindowFromPoint(new PT { X = x, Y = y });
        if (h == IntPtr.Zero) { return false; }
        if (h == target) { return true; }
        return (GetAncestor(h, 2) == target);
    } catch { return false; }
}
[DllImport("user32.dll")] public static extern IntPtr GetWindowDpiAwarenessContext(IntPtr h);
[DllImport("user32.dll")] public static extern int GetAwarenessFromDpiAwarenessContext(IntPtr ctx);
[DllImport("user32.dll")] public static extern uint GetDpiForSystem();
// PrintWindow 图里文字的位置是"应用自己的坐标"：DPI 未适配的窗口（很多老 Win32/WinForms 程序）
// 是虚拟坐标，换算到屏幕要乘系统缩放；Per-Monitor 适配的（Electron 系）本身就是物理像素。
public static double CoordScale(IntPtr h) {
    try {
        IntPtr ctx = GetWindowDpiAwarenessContext(h);
        int aware = GetAwarenessFromDpiAwarenessContext(ctx);
        if (aware == 2) { return 1.0; }          // PER_MONITOR_AWARE
        return GetDpiForSystem() / 96.0;
    } catch { return 1.0; }
}

// ================= 驱动级真实输入（Interception） =================
// 为什么需要它：SetForegroundWindow / mouse_event / keybd_event 发的是"注入型输入"，
// Windows 前台锁只认真实 HID 输入，所以后台进程抢前台一定失败（实测 Force() 也失效）。
// Interception 走驱动层，系统把它当真人按键，实测发送后"最后真实输入空闲时长"立刻归零。
[StructLayout(LayoutKind.Sequential)] public struct ICSK { public ushort code; public ushort state; public uint information; }
[StructLayout(LayoutKind.Sequential)] public struct ICSM { public ushort flags; public ushort state; public short rolling; public int x; public int y; public uint information; }
[StructLayout(LayoutKind.Sequential)] public struct CPT { public int X; public int Y; }
[DllImport("interception.dll")] public static extern IntPtr interception_create_context();
[DllImport("interception.dll")] public static extern void interception_destroy_context(IntPtr c);
[DllImport("interception.dll")] public static extern int interception_send(IntPtr c, int device, ref ICSM s, uint n);
[DllImport("interception.dll")] public static extern int interception_send(IntPtr c, int device, ref ICSK s, uint n);
[DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);
[DllImport("user32.dll")] public static extern int GetSystemMetrics(int i);
[DllImport("user32.dll")] public static extern bool GetCursorPos(out CPT p);
[DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);

// 驱动可用性自检：能拿到非零 context 才算可用
public static bool RealInputAlive() {
    try {
        IntPtr c = interception_create_context();
        if (c == IntPtr.Zero) { return false; }
        interception_destroy_context(c);
        return true;
    } catch { return false; }
}

// 真实鼠标点击（绝对屏幕物理像素 → 0..65535 归一化）
public static bool RealClick(int sx, int sy) {
    try {
        IntPtr c = interception_create_context();
        if (c == IntPtr.Zero) { return false; }
        int sw = GetSystemMetrics(0), sh = GetSystemMetrics(1);
        if (sw <= 0 || sh <= 0) { interception_destroy_context(c); return false; }
        ICSM m = new ICSM();
        m.flags = 3;                       // MOVE_ABSOLUTE | VIRTUAL_DESKTOP
        m.x = (int)((long)sx * 65535L / sw);
        m.y = (int)((long)sy * 65535L / sh);
        int a = interception_send(c, 11, ref m, 1);   // 移过去
        System.Threading.Thread.Sleep(70);
        m.state = 1; int b = interception_send(c, 11, ref m, 1);   // 左键按下
        System.Threading.Thread.Sleep(45);
        m.state = 2; int d = interception_send(c, 11, ref m, 1);   // 左键抬起
        interception_destroy_context(c);
        return (a == 1 && b == 1 && d == 1);
    } catch { return false; }
}

// 真实按键（scancode），用来刷新"最后输入时间"
public static bool RealKey(ushort scan) {
    try {
        IntPtr c = interception_create_context();
        if (c == IntPtr.Zero) { return false; }
        ICSK k = new ICSK(); k.code = scan; k.state = 0;
        int a = interception_send(c, 1, ref k, 1);
        System.Threading.Thread.Sleep(50);
        k.state = 1; int b = interception_send(c, 1, ref k, 1);
        interception_destroy_context(c);
        return (a == 1 && b == 1);
    } catch { return false; }
}

// 列出"被最小化"的目标窗口。
// 为什么需要：UIAutomation 的 RootElement 不枚举最小化窗口，所以豆包一最小化整轮就瞎，
// 授权框明明在里面也抓不到。这里走 EnumWindows 把最小化的主窗找出来还原。
[DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr l);
public delegate bool EnumProc(IntPtr h, IntPtr l);
[DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
[DllImport("user32.dll")] public static extern bool IsIconic(IntPtr h);
[DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassName(IntPtr h, System.Text.StringBuilder s, int n);
public static IntPtr[] ListIconicWindows(int[] pids, string clsPrefix) {
    var res = new System.Collections.Generic.List<IntPtr>();
    try {
        EnumWindows(delegate(IntPtr h, IntPtr l) {
            uint p; GetWindowThreadProcessId(h, out p);
            if (System.Array.IndexOf(pids, (int)p) < 0) { return true; }
            var sb = new System.Text.StringBuilder(64);
            GetClassName(h, sb, 64);
            if (!sb.ToString().StartsWith(clsPrefix)) { return true; }
            if (IsIconic(h)) { res.Add(h); }
            return true;
        }, IntPtr.Zero);
    } catch { }
    return res.ToArray();
}

// 智能置前：先说理（Force），说不通就用真实点击"人手"把窗口点活。
// 置顶是为了让点击必定落在目标窗口上（被别的窗口遮住时也不点错）。
public static bool BringSmart(IntPtr h) {
    try {
        if (GetForegroundWindow() == h) { return true; }
        ShowWindow(h, 9);
        BringWindowToTop(h);
        System.Threading.Thread.Sleep(120);
        if (GetForegroundWindow() == h) { return true; }
        if (Force(h)) { return true; }
        int[] r = RectOf(h);
        if (r == null) { return false; }
        CPT old; GetCursorPos(out old);
        SetWindowPos(h, (IntPtr)(-1), 0, 0, 0, 0, 0x0003);   // HWND_TOPMOST | NOSIZE | NOMOVE
        System.Threading.Thread.Sleep(160);
        bool clicked = RealClick(r[0] + r[2] / 2, r[1] + 12);  // 点标题栏中部（不碰任何按钮）
        System.Threading.Thread.Sleep(220);
        SetWindowPos(h, (IntPtr)(-2), 0, 0, 0, 0, 0x0003);   // 取消置顶
        SetCursorPos(old.X, old.Y);                           // 光标还原
        System.Threading.Thread.Sleep(120);
        return clicked && (GetForegroundWindow() == h);
    } catch { return false; }
}
'@ -Name ForceFg -Namespace Native -ErrorAction SilentlyContinue

Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Runtime.WindowsRuntime
Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
Add-Type -AssemblyName System.Windows.Forms

# ------------------------------------------------------------------ 日志
function Write-Log {
    param([string]$Level, [string]$Text)
    $line = "{0} | {1,-5} | {2}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level, $Text
    # 多实例/别的工具同时读日志时会锁文件，Add-Content 抛 IOException 会把整轮扫描打断，所以重试三次后放弃
    for ($i = 0; $i -lt 3; $i++) {
        try { Add-Content -LiteralPath $logFile -Value $line -Encoding UTF8 -ErrorAction Stop; break }
        catch { Start-Sleep -Milliseconds 60 }
    }
    if ($Level -ne 'DEBUG' -and -not $script:quietHost) { Write-Host $line }
}

# ------------------------------------------------------------------ 配置
function Get-Config {
    $def = [ordered]@{
        mode                = 'dry_run'
        interval_seconds    = 1.5
        cooldown_seconds    = 8
        save_shots          = $true
        save_unknown_shots  = $true
        steal_focus         = $false
        restore_focus       = $true
        ocr_scale           = 2.0
        apps                = @(@{ process = 'doubao' }, @{ process = 'workbuddy' })
        allow_words         = @('允许访问', '允许本次', '允许一次', '允许', '同意', '授权', 'Allow access', 'Allow')
        deny_words          = @('不允许', '拒绝', '取消', '暂不', '稍后', 'Deny', 'Cancel')
        keywords            = @('授权', '允许', '权限', '申请', '同意')
        max_button_text_len = 8
        require_pair        = $true
        band_tolerance_px   = 45
        real_input          = $true
        restore_minimized   = $false
        approve_policy      = 'all'
        single_timeout_seconds = 180
        expire_minutes      = 0
        # 会话范围：all=豆包/WorkBuddy 的全部窗口都算；only=只认 session_titles 里列出的会话
        session_scope       = 'all'
        session_titles      = @()
    }
    if (Test-Path -LiteralPath $ConfigPath) {
        $user = Get-Content -LiteralPath $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($p in $user.PSObject.Properties) {
            if ($p.Name -eq 'apps') {
                $arr = @()
                foreach ($a in $p.Value) { $arr += @{ process = ([string]$a.process).ToLower() } }
                $def.apps = $arr
            }
            elseif ($p.Value -is [array]) { $def[$p.Name] = @($p.Value) }
            else { $def[$p.Name] = $p.Value }
        }
    }
    return [pscustomobject]$def
}

# ------------------------------------------------------------------ OCR
[void][Windows.Media.Ocr.OcrEngine, Windows.Foundation, ContentType=WindowsRuntime]
[void][Windows.Storage.StorageFile, Windows.Storage, ContentType=WindowsRuntime]
[void][Windows.Graphics.Imaging.BitmapDecoder, Windows.Graphics, ContentType=WindowsRuntime]

$script:asTaskGeneric = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
        $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and
        $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'
    })[0]

function Await($WinRtTask, $ResultType) {
    $asTask = $script:asTaskGeneric.MakeGenericMethod($ResultType)
    $netTask = $asTask.Invoke($null, @($WinRtTask))
    $netTask.Wait(-1) | Out-Null
    $netTask.Result
}

$script:ocrEngine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromUserProfileLanguages()
if (-not $script:ocrEngine) {
    $script:ocrEngine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromLanguage((New-Object Windows.Globalization.Language 'zh-Hans-CN'))
}
if (-not $script:ocrEngine) { throw '系统没有可用 OCR 引擎（缺中文语言包）' }

# 反色 + 放大另存：主按钮是蓝底白字时正片 OCR 会完全认不出按钮文字
# （2026-12-31 实测：豆包「允许一次」蓝底实心按钮，正片只认出旁边的「拒绝」），
# 反色成浅底黑字后能识别出来。
function New-InvertedPng {
    param([string]$PngPath, [double]$Scale = 2.0)
    $src = $null; $big = $null; $gg = $null; $ia = $null
    try {
        $src = [System.Drawing.Image]::FromFile($PngPath)
        $nw = [int]([math]::Round($src.Width * $Scale)); $nh = [int]([math]::Round($src.Height * $Scale))
        $big = New-Object System.Drawing.Bitmap($nw, $nh)
        $gg = [System.Drawing.Graphics]::FromImage($big)
        $gg.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
        $cm = New-Object System.Drawing.Imaging.ColorMatrix
        $cm.Matrix00 = -1.0; $cm.Matrix11 = -1.0; $cm.Matrix22 = -1.0
        $cm.Matrix33 = 1.0; $cm.Matrix44 = 1.0
        $cm.Matrix40 = 1.0; $cm.Matrix41 = 1.0; $cm.Matrix42 = 1.0
        $ia = New-Object System.Drawing.Imaging.ImageAttributes
        $ia.SetColorMatrix($cm)
        $dst = New-Object System.Drawing.Rectangle(0, 0, $nw, $nh)
        $gg.DrawImage($src, $dst, 0, 0, $src.Width, $src.Height, [System.Drawing.GraphicsUnit]::Pixel, $ia)
        $p = [IO.Path]::ChangeExtension($PngPath, ".inv.png")
        $big.Save($p, [System.Drawing.Imaging.ImageFormat]::Png)
        return $p
    }
    catch { return $null }
    finally {
        if ($ia) { $ia.Dispose() }
        if ($gg) { $gg.Dispose() }
        if ($big) { $big.Dispose() }
        if ($src) { $src.Dispose() }
    }
}

function Get-OcrFromPng {
    param([string]$PngPath, [double]$Scale = 2.0)

    # 实测：125% 缩放 + 小窗口时，1 倍图里"框内居中粗体按钮字"会被 OCR 整体漏掉；
    # 放大 2 倍后按钮稳定可读。这里先放大再识别，最后把坐标除回来。
    $feed = $PngPath
    $big = $null
    if ($Scale -gt 1.01) {
        $src = $null
        try {
            $src = [System.Drawing.Image]::FromFile($PngPath)
            $nw = [int]([math]::Round($src.Width * $Scale)); $nh = [int]([math]::Round($src.Height * $Scale))
            $big = New-Object System.Drawing.Bitmap($nw, $nh)
            $gg = [System.Drawing.Graphics]::FromImage($big)
            $gg.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
            $gg.DrawImage($src, 0, 0, $nw, $nh)
            $gg.Dispose()
            $src.Dispose(); $src = $null
            $feed = [IO.Path]::ChangeExtension($PngPath, ".x$([int]$Scale).png")
            $big.Save($feed, [System.Drawing.Imaging.ImageFormat]::Png)
            $big.Dispose(); $big = $null
        }
        catch {
            if ($src) { $src.Dispose() }
            if ($big) { $big.Dispose() }
            $feed = $PngPath
        }
    }

    try {
        $file = Await ([Windows.Storage.StorageFile]::GetFileFromPathAsync($feed)) ([Windows.Storage.StorageFile])
        $stream = Await ($file.OpenAsync([Windows.Storage.FileAccessMode]::Read)) ([Windows.Storage.Streams.IRandomAccessStream])
        $decoder = Await ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($stream)) ([Windows.Graphics.Imaging.BitmapDecoder])
        $sbmp = Await ($decoder.GetSoftwareBitmapAsync()) ([Windows.Graphics.Imaging.SoftwareBitmap])
        $res = Await ($script:ocrEngine.RecognizeAsync($sbmp)) ([Windows.Media.Ocr.OcrResult])
        $stream.Dispose()
    }
    finally {
        if ($feed -ne $PngPath) { Remove-Item -LiteralPath $feed -Force -ErrorAction SilentlyContinue }
    }

    $out = @()
    foreach ($line in @($res.Lines)) {
        $words = @($line.Words)
        if ($words.Count -eq 0) { continue }
        $x1 = [double]::MaxValue; $y1 = [double]::MaxValue; $x2 = 0.0; $y2 = 0.0
        foreach ($w in $words) {
            $r = $w.BoundingRect
            if ($r.X -lt $x1) { $x1 = $r.X }
            if ($r.Y -lt $y1) { $y1 = $r.Y }
            if (($r.X + $r.Width) -gt $x2) { $x2 = $r.X + $r.Width }
            if (($r.Y + $r.Height) -gt $y2) { $y2 = $r.Y + $r.Height }
        }
        $out += [pscustomobject]@{
            Text = ($line.Text -replace '\s+', '')
            X = [int]($x1 / $Scale); Y = [int]($y1 / $Scale)
            W = [int](($x2 - $x1) / $Scale); H = [int](($y2 - $y1) / $Scale)
            CX = [int](($x1 + $x2) / 2 / $Scale); CY = [int](($y1 + $y2) / 2 / $Scale)
        }
    }
    return $out
}

# 取 OCR 行。-AlsoInvert 时把"原图"和"反色图"两次识别结果合并：
# 蓝底白字的主按钮只有反色后才能认出来，白底黑字的正文只有正片才准，两边都要。
function Get-OcrLines {
    param([string]$PngPath, [double]$Scale = 2.0, [switch]$AlsoInvert)

    $out = @(Get-OcrFromPng -PngPath $PngPath -Scale $Scale)
    if ($AlsoInvert) {
        $inv = $null
        try {
            $inv = New-InvertedPng -PngPath $PngPath -Scale $Scale
            if ($inv) { $out += @(Get-OcrFromPng -PngPath $inv -Scale $Scale) }
        }
        catch { }
        finally { if ($inv -and (Test-Path -LiteralPath $inv)) { Remove-Item -LiteralPath $inv -Force -ErrorAction SilentlyContinue } }
    }
    return $out
}

# ------------------------------------------------------------------ 窗口
$AE = [System.Windows.Automation.AutomationElement]
$script:procCache = @{}

function Get-ProcName {
    param([int]$ProcId)
    if ($script:procCache.ContainsKey($ProcId)) { return $script:procCache[$ProcId] }
    $p = Get-Process -Id $ProcId -ErrorAction SilentlyContinue
    $n = ''
    if ($p) { $n = $p.ProcessName.ToLower() }
    $script:procCache[$ProcId] = $n
    return $n
}

function Get-TopWindows {
    $rootEl = $AE::RootElement
    $kids = $rootEl.FindAll([System.Windows.Automation.TreeScope]::Children, [System.Windows.Automation.Condition]::TrueCondition)
    $list = @()
    foreach ($w in $kids) {
        try {
            $c = $w.Current
            $r = $c.BoundingRectangle
            # 主窗口大，授权弹窗可能是独立小窗口，所以门槛放宽；但要排掉工具提示/浮层
            if ($r.Width -lt 260 -or $r.Height -lt 150) { continue }
            $isChrome = ($c.ClassName -like 'Chrome_WidgetWin*')
            if ([string]::IsNullOrWhiteSpace($c.Name) -and -not $isChrome) { continue }
            $t = $c.Name
            if ([string]::IsNullOrWhiteSpace($t)) { $t = '(无标题)' }
            # 用 GetWindowRect 取物理像素（PrintWindow 的图也是物理像素）；
            # UIAutomation 的 BoundingRectangle 在这台 125% 缩放的机器上会给逻辑坐标，混用会点偏。
            $hnd = [IntPtr]$c.NativeWindowHandle
            $pr = $null
            try { $pr = [Native.ForceFg]::RectOf($hnd) } catch { $pr = $null }
            $wx = [int]$r.X; $wy = [int]$r.Y; $ww = [int]$r.Width; $wh = [int]$r.Height
            if ($pr) { $wx = $pr[0]; $wy = $pr[1]; $ww = $pr[2]; $wh = $pr[3] }
            if ($ww -lt 260 -or $wh -lt 150) { continue }
            $list += [pscustomobject]@{
                Handle = $hnd
                ProcId = $c.ProcessId
                Exe    = (Get-ProcName -ProcId $c.ProcessId)
                Title  = $t
                X = $wx; Y = $wy; W = $ww; H = $wh
            }
        } catch { continue }
    }
    # 每个进程最多留 6 个窗口（按面积从大到小），避免一轮里 OCR 几十个 Electron 子窗口
    $capped = @()
    foreach ($g in ($list | Group-Object Exe)) {
        $capped += @($g.Group | Sort-Object { $_.W * $_.H } -Descending | Select-Object -First 6)
    }
    return $capped
}

function Test-IsForeground {
    param([IntPtr]$Handle)
    return ([Native.UiNative]::GetForegroundWindow() -eq $Handle)
}

function Set-WindowForeground {
    param([IntPtr]$Handle)
    if (Test-IsForeground $Handle) { return $true }
    [void][Native.ForceFg]::ShowWindow($Handle, 9)   # SW_RESTORE
    # BringSmart：先按老办法 Force（AttachThreadInput + ALT），不行就置顶 + 驱动级真实点击标题栏。
    # 后者是唯一能突破 Windows 前台锁的办法 —— 注入输入不算真人操作，驱动级输入算。
    $ok = [Native.ForceFg]::BringSmart($Handle)
    Start-Sleep -Milliseconds 300
    return (Test-IsForeground $Handle)
}

# ------------------------------------------------------------------ 抓图（PrintWindow，后台也能拿到内容）
function Get-WindowBitmap {
    param([IntPtr]$Handle, [int]$W, [int]$H)
    $bmp = New-Object System.Drawing.Bitmap $W, $H
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $hdc = $g.GetHdc()
    $ok = $false
    try { $ok = [Native.PwNative]::PrintWindow($Handle, $hdc, 2) } catch { $ok = $false }
    $g.ReleaseHdc($hdc)
    $g.Dispose()
    if (-not $ok) {
        $bmp.Dispose()
        $bmp = New-Object System.Drawing.Bitmap $W, $H
        $g2 = [System.Drawing.Graphics]::FromImage($bmp)
        try { $g2.CopyFromScreen(0, 0, 0, 0, (New-Object System.Drawing.Size $W, $H)) } catch {}
        $g2.Dispose()
    }
    return $bmp
}

function Get-BitmapHash {
    param([System.Drawing.Bitmap]$Bmp)
    $sum = 0L
    for ($i = 0; $i -lt $Bmp.Width; $i += [math]::Max(1, [int]($Bmp.Width / 40))) {
        for ($j = 0; $j -lt $Bmp.Height; $j += [math]::Max(1, [int]($Bmp.Height / 24))) {
            $c = $Bmp.GetPixel($i, $j)
            $sum += [long]$c.R * 3 + [long]$c.G * 5 + [long]$c.B * 7
        }
    }
    return $sum
}

# ------------------------------------------------------------------ 判定
function Find-AllowButton {
    param($Lines, $Cfg)
    $allow = @(); $deny = @()
    foreach ($l in $Lines) {
        $t = $l.Text
        if (-not $t) { continue }
        if ($t.Length -gt $Cfg.max_button_text_len) { continue }
        $isDeny = $false
        foreach ($d in $Cfg.deny_words) { if ($t.Contains($d)) { $isDeny = $true; break } }
        if ($isDeny) { $deny += $l; continue }
        foreach ($a in $Cfg.allow_words) { if ($t -eq $a -or $t.Contains($a)) { $allow += $l; break } }
    }
    if ($allow.Count -eq 0) { return $null }
    if (-not $Cfg.require_pair) { return [pscustomobject]@{ AllowText = $allow[0].Text; DenyText = ''; LX = $allow[0].CX; LY = $allow[0].CY } }
    foreach ($a in $allow) {
        foreach ($d in $deny) {
            if ([math]::Abs($a.CY - $d.CY) -le $Cfg.band_tolerance_px) {
                return [pscustomobject]@{ AllowText = $a.Text; DenyText = $d.Text; LX = $a.CX; LY = $a.CY }
            }
        }
    }
    return $null
}

function Test-HasKeyword {
    param($Lines, $Cfg)
    foreach ($l in $Lines) {
        foreach ($k in $Cfg.keywords) { if ($l.Text.Contains($k)) { return $l.Text } }
    }
    return $null
}

function Invoke-Click {
    param([int]$X, [int]$Y, [switch]$PreferReal)
    # 优先走驱动级真实点击：系统认它是真人操作，被前台锁保护的窗口也吃得下
    if ($PreferReal) {
        $real = $false
        try { $real = [Native.ForceFg]::RealClick($X, $Y) } catch { $real = $false }
        if ($real) { return $true }
        Write-Log 'DEBUG' '驱动级点击没成功，回落到注入式点击'
    }
    [void][Native.UiNative]::SetCursorPos($X, $Y)
    Start-Sleep -Milliseconds 60
    [Native.UiNative]::mouse_event(0x02, 0, 0, 0, 0)
    Start-Sleep -Milliseconds 40
    [Native.UiNative]::mouse_event(0x04, 0, 0, 0, 0)
    return $false
}

# 找"蓝色实心主按钮"。
# 为什么需要：豆包的主按钮是蓝底白字，系统 OCR 在正片、反色里都读不出按钮文字
# （2026-12-31 实测："允许一次 Ctrl+Enter" 正片认不出、反色后连旁边的"拒绝"也丢了），
# 只能改成按颜色找：蓝色像素聚成密度够高的块 + 按钮形状（宽>=100 高>=28 宽高比 3~8）。
function Find-BlueButton {
    param([string]$PngPath)
    $bmp = $null
    try {
        $bmp = New-Object System.Drawing.Bitmap($PngPath)
        $iw = $bmp.Width; $ih = $bmp.Height
        if ($iw -lt 160 -or $ih -lt 100) { return $null }
        $ld = $bmp.LockBits((New-Object System.Drawing.Rectangle(0, 0, $iw, $ih)),
            [System.Drawing.Imaging.ImageLockMode]::ReadOnly,
            [System.Drawing.Imaging.PixelFormat]::Format24bppRgb)
        $stride = $ld.Stride
        $bytes = New-Object byte[] ($stride * $ih)
        [System.Runtime.InteropServices.Marshal]::Copy($ld.Scan0, $bytes, 0, $bytes.Length)
        $bmp.UnlockBits($ld); $ld = $null
        $bmp.Dispose(); $bmp = $null

        $cw = 40; $ch = 20
        $cx = [int][math]::Ceiling($iw / $cw); $cy = [int][math]::Ceiling($ih / $ch)
        $hit = New-Object 'int[,]' $cx, $cy
        $tot = New-Object 'int[,]' $cx, $cy
        for ($yy = 0; $yy -lt $ih; $yy++) {
            $rowOff = $yy * $stride
            $gyy = [int][math]::Floor($yy / $ch)
            for ($xx = 0; $xx -lt $iw; $xx++) {
                $i = $rowOff + $xx * 3
                $bv = $bytes[$i]; $gv = $bytes[$i + 1]; $rv = $bytes[$i + 2]
                $gxx = [int][math]::Floor($xx / $cw)
                $tot[$gxx, $gyy] = $tot[$gxx, $gyy] + 1
                if ($bv -ge 140 -and ($bv - $rv) -ge 50 -and ($bv - $gv) -ge 25) {
                    $hit[$gxx, $gyy] = $hit[$gxx, $gyy] + 1
                }
            }
        }

        $cells = @()
        for ($gyy = 0; $gyy -lt $cy; $gyy++) {
            for ($gxx = 0; $gxx -lt $cx; $gxx++) {
                $hn = $hit[$gxx, $gyy]; $tn = $tot[$gxx, $gyy]
                if ($tn -gt 0 -and ($hn / $tn) -ge 0.55 -and $hn -ge 120) {
                    $cells += [pscustomobject]@{ GX = $gxx; GY = $gyy; N = $hn }
                }
            }
        }
        if ($cells.Count -eq 0) { return $null }

        $seen = @{}
        $best = $null
        foreach ($c in $cells) {
            $k0 = "$($c.GX),$($c.GY)"
            if ($seen.ContainsKey($k0)) { continue }
            $stack = New-Object System.Collections.Stack
            $stack.Push($c); $seen[$k0] = $true
            $minX = 99999; $maxX = -1; $minY = 99999; $maxY = -1; $sumN = 0
            while ($stack.Count -gt 0) {
                $cur = $stack.Pop()
                if ($cur.GX -lt $minX) { $minX = $cur.GX }
                if ($cur.GX -gt $maxX) { $maxX = $cur.GX }
                if ($cur.GY -lt $minY) { $minY = $cur.GY }
                if ($cur.GY -gt $maxY) { $maxY = $cur.GY }
                $sumN += $cur.N
                for ($dx = -1; $dx -le 1; $dx++) {
                    for ($dy = -1; $dy -le 1; $dy++) {
                        $nx = $cur.GX + $dx; $ny = $cur.GY + $dy
                        $nk = "$nx,$ny"
                        if ($seen.ContainsKey($nk)) { continue }
                        $found = $cells | Where-Object { $_.GX -eq $nx -and $_.GY -eq $ny } | Select-Object -First 1
                        if ($found) { $seen[$nk] = $true; $stack.Push($found) }
                    }
                }
            }
            $px = $minX * $cw
            $pw = ($maxX - $minX + 1) * $cw
            $py = $minY * $ch
            $ph = ($maxY - $minY + 1) * $ch
            if ($px + $pw -gt $iw) { $pw = $iw - $px }
            if ($py + $ph -gt $ih) { $ph = $ih - $py }
            if ($pw -lt 100 -or $ph -lt 28) { continue }
            $ratio = $pw / [double]$ph
            if ($ratio -lt 2.5 -or $ratio -gt 8.0) { continue }
            if ($sumN -lt 2000) { continue }
            if (-not $best -or $sumN -gt $best.Px) {
                $best = [pscustomobject]@{
                    X = $px; Y = $py; W = $pw; H = $ph
                    CX = [int]($px + $pw / 2); CY = [int]($py + $ph / 2); Px = $sumN
                }
            }
        }
        return $best
    }
    catch { return $null }
    finally { if ($bmp) { $bmp.Dispose() } }
}

# 超轻量预筛：直接在内存位图上按 4px 步长数"够蓝"的像素，只扫窗口下半部分（卡片都在下面）。
# 用途是把空闲轮次从"每轮 2~3 秒 OCR"降到"每轮 ~0.1 秒"，只有真可能有按钮时才去做完整 OCR。
function Test-BlueHint {
    param([System.Drawing.Bitmap]$Bmp)
    $ld = $null
    try {
        $iw = $Bmp.Width; $ih = $Bmp.Height
        if ($iw -lt 160 -or $ih -lt 100) { return $false }
        $ld = $Bmp.LockBits((New-Object System.Drawing.Rectangle(0, 0, $iw, $ih)),
            [System.Drawing.Imaging.ImageLockMode]::ReadOnly,
            [System.Drawing.Imaging.PixelFormat]::Format24bppRgb)
        $stride = $ld.Stride
        $bytes = New-Object byte[] ($stride * $ih)
        [System.Runtime.InteropServices.Marshal]::Copy($ld.Scan0, $bytes, 0, $bytes.Length)
        $Bmp.UnlockBits($ld); $ld = $null
        $startY = [int]($ih * 0.35)
        $cnt = 0
        for ($yy = $startY; $yy -lt $ih; $yy += 4) {
            $rowOff = $yy * $stride
            for ($xx = 0; $xx -lt $iw; $xx += 4) {
                $i = $rowOff + $xx * 3
                $bv = $bytes[$i]; $gv = $bytes[$i + 1]; $rv = $bytes[$i + 2]
                if ($bv -ge 140 -and ($bv - $rv) -ge 50 -and ($bv - $gv) -ge 25) {
                    $cnt++
                    if ($cnt -ge 250) { return $true }
                }
            }
        }
        return $false
    }
    catch { return $false }
    finally { if ($ld) { try { $Bmp.UnlockBits($ld) } catch { } } }
}

# 屏幕实拍一块区域：坐标是绝对物理像素，1:1，不需要任何窗口偏移换算
function Get-ScreenCrop {
    param([int]$X, [int]$Y, [int]$W, [int]$H)
    $bmp = New-Object System.Drawing.Bitmap($W, $H)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.CopyFromScreen($X, $Y, 0, 0, (New-Object System.Drawing.Size($W, $H)))
    $g.Dispose()
    return $bmp
}

# 会话范围过滤：session_scope=all 全部放行；=only 只认 session_titles 里列的标题片段（包含匹配）
function Test-SessionInScope {
    param([string]$Title, $Cfg)
    if ($Cfg.session_scope -ne 'only') { return $true }
    $list = @($Cfg.session_titles)
    if ($list.Count -eq 0) { return $true }   # 配了 only 却没给标题，退化成全部，免得一个都不批
    $t = [string]$Title
    foreach ($s in $list) {
        $s = [string]$s
        if ($s -and $t -like ('*' + $s + '*')) { return $true }
    }
    return $false
}

# ------------------------------------------------------------------ 主流程
$cfg = Get-Config
if ($Mode) { $cfg.mode = $Mode }
if ($Policy) { $cfg.approve_policy = $Policy }
if ($ExpireMinutes -gt 0) { $cfg.expire_minutes = $ExpireMinutes }
$dry = ($cfg.mode -ne 'auto')
$tmpPng = Join-Path $logDir 'tmp_ocr.png'

$modeText = 'dry_run 只看不点'
if (-not $dry) { $modeText = 'auto 会真的点' }
$policyText = '全部授权（一直守，见到就批）'
if ($cfg.approve_policy -eq 'single') { $policyText = '单点授权（只批一张就退出）' }
$expireText = '不限时'
if ([int]$cfg.expire_minutes -gt 0) { $expireText = ('限时 ' + $cfg.expire_minutes + ' 分钟，到点自动退出') }
$scopeText = '全部会话'
if ($cfg.session_scope -eq 'only') {
    $tl = @($cfg.session_titles)
    if ($tl.Count -gt 0) { $scopeText = ('限会话 ' + $tl.Count + ' 个：' + ($tl -join ' ｜ ')) }
}
Write-Log 'INFO' ('=' * 72)
Write-Log 'INFO' ("启动 | {0} | 授权策略={1} | 会话范围={2} | {3} | 轮询={4}s | OCR={5} | 放大={6}x | 抢焦点={7} | 驱动输入={8}" -f $modeText, $policyText, $scopeText, $expireText, $cfg.interval_seconds, $script:ocrEngine.RecognizerLanguage.LanguageTag, $cfg.ocr_scale, $cfg.steal_focus, $cfg.real_input)
Write-Log 'INFO' ("白名单进程：" + (($cfg.apps | ForEach-Object { $_.process }) -join ', '))
Write-Log 'INFO' ("允许词：" + ($cfg.allow_words -join ' / '))
Write-Log 'INFO' ("拒绝词：" + ($cfg.deny_words -join ' / '))
Write-Log 'INFO' ('=' * 72)

if ($SessionTitlesOnly) {
    # 只吐标题，给 approve.ps1 组装"单会话/多会话"白名单；★ 标前台那个
    foreach ($w in Get-TopWindows) {
        $hit = $false
        foreach ($a in $cfg.apps) { if ($w.Exe -eq $a.process) { $hit = $true } }
        if (-not $hit) { continue }
        $mark = '  '
        if (Test-IsForeground $w.Handle) { $mark = '★ ' }
        Write-Output ('TITLE|' + $mark + $w.Title)
    }
    exit 0
}

if ($ListWindows) {
    foreach ($w in Get-TopWindows) {
        $hit = $false
        foreach ($a in $cfg.apps) { if ($w.Exe -eq $a.process) { $hit = $true } }
        $mark = '  '
        if ($hit) { $mark = '★ ' }
        Write-Log 'INFO' ("{0}exe={1} hwnd={2} rect=({3},{4},{5},{6}) fg={7} title='{8}'" -f $mark, $w.Exe, $w.Handle, $w.X, $w.Y, $w.W, $w.H, (Test-IsForeground $w.Handle), $w.Title)
    }
    exit 0
}

$cooldown = @{}
$lastHash = @{}
$unknownLogged = @{}
$startedAt = Get-Date
$script:singleDone = $false
$firstSeen = @{}
$kwRetry = @{}
$noWindowHintAt = $null
$restoreAt = $null
$lastOcrAt = $null
$newWindowDelay = 0.9
$retryGapSec = 2
$retryMax = 6
if ($Once) { $newWindowDelay = 0 }

# ---------------------------------------------------------------- 置前动作
# 只把白名单窗口带到前台，不点击任何控件。用来解决"窗口拿不到前台就无法输入"的卡点。
if ($Bring) {
    $targets = @()
    foreach ($w in Get-TopWindows) {
        foreach ($a in $cfg.apps) { if ($w.Exe -eq $a.process) { $targets += $w } }
    }
    if ($targets.Count -eq 0) {
        Write-Log 'WARN' '置前失败：没有可见的白名单窗口。'
        exit 2
    }
    $t = $targets | Sort-Object { $_.W * $_.H } -Descending | Select-Object -First 1
    Write-Log 'INFO' ("置前尝试：{0} hwnd={1} 标题='{2}' 尺寸={3}x{4}" -f $t.Exe, $t.Handle, $t.Title, $t.W, $t.H)
    $real = [Native.ForceFg]::RealInputAlive()
    Write-Log 'INFO' ("驱动级输入可用={0}" -f $real)
    # BringSmart：Force 说不通就置顶 + 驱动级真实点击标题栏（真实 HID 输入才能解前台锁）
    $ok = [Native.ForceFg]::BringSmart([IntPtr]$t.Handle)
    $fgNow = [Native.ForceFg]::GetForegroundWindow()
    if ($ok -or $fgNow -eq [IntPtr]$t.Handle) {
        Write-Log 'INFO' ("置前成功：现前台 hwnd={0}（驱动输入={1}）" -f $fgNow, $real)
        exit 0
    }
    Write-Log 'WARN' ("置前失败：前台仍是 hwnd={0}（驱动输入={1}）" -f $fgNow, $real)
    exit 1
}

while ($true) {
    # 整轮异常保护：单轮里任何未捕获异常都不许杀死常驻进程。
    # 2026-12-31 19:02 抢前台那一步硬崩过一次，脚本静默退出，之后所有弹窗都变回要人手点。
    try {
    $visibleHits = 0
    foreach ($w in Get-TopWindows) {
        $hit = $false
        foreach ($a in $cfg.apps) { if ($w.Exe -eq $a.process) { $hit = $true } }
        if (-not $hit) { continue }
        # 会话范围：配成 only 时只批列出来的会话，别的会话弹卡一律不碰
        if (-not (Test-SessionInScope -Title $w.Title -Cfg $cfg)) {
            Write-Log 'DEBUG' ("会话范围外，跳过 标题='{0}'" -f $w.Title)
            # 窗口是可见的，只是不批它；不计入 visibleHits 会误触发"全部被最小化"的还原逻辑
            $visibleHits++
            continue
        }
        $visibleHits++

        # 刚出现的窗口先等它画完，别在半绘制状态下认一次就下结论
        # -Once 是单轮快照，等不了第二轮，直接扫（否则所有已存在的窗口都会被当成"新窗口"跳过）
        if (-not $firstSeen.ContainsKey($w.Handle)) {
            $firstSeen[$w.Handle] = Get-Date
            if ($newWindowDelay -gt 0) { continue }
        }
        if (((Get-Date) - $firstSeen[$w.Handle]).TotalSeconds -lt $newWindowDelay) { continue }

        $bmp = $null
        try {
            $bmp = Get-WindowBitmap -Handle $w.Handle -W $w.W -H $w.H
            $h = Get-BitmapHash -Bmp $bmp
            if ($lastHash.ContainsKey($w.Handle) -and $lastHash[$w.Handle] -eq $h) {
                # 画面没变：默认跳过；但"看到关键词却配不成按钮对"的窗口要隔几秒重扫几次
                $st = $null
                if ($kwRetry.ContainsKey($w.Handle)) { $st = $kwRetry[$w.Handle] }
                if (-not $st -or $st.Left -le 0 -or ((Get-Date) - $st.Last).TotalSeconds -lt $retryGapSec) { continue }
                $st.Last = Get-Date
                $st.Left = $st.Left - 1
            }
            $lastHash[$w.Handle] = $h
            # 快筛：没有蓝色实心块候选就先不做 OCR（关键又省 2~3 秒）；但每 4 秒仍强制整窗 OCR 一次，
            # 兜底"白底描边按钮"的确认框（WorkBuddy 那类）。跳过时故意不写 lastHash，下一轮才会重新判断。
            $blueHint = Test-BlueHint -Bmp $bmp
            if (-not $Dump -and -not $blueHint -and $lastOcrAt -and ((Get-Date) - $lastOcrAt).TotalSeconds -lt 4) {
                continue
            }
            $bmp.Save($tmpPng, [System.Drawing.Imaging.ImageFormat]::Png)
        }
        catch { if ($bmp) { $bmp.Dispose() }; Write-Log 'DEBUG' "抓图失败: $_"; continue }
        finally { if ($bmp) { $bmp.Dispose() } }

        $lines = @()
        try { $lines = @(Get-OcrLines -PngPath $tmpPng -Scale $cfg.ocr_scale) } catch { Write-Log 'WARN' "OCR 失败: $_"; continue }
        $lastOcrAt = Get-Date

        if ($Dump) {
            Write-Log 'INFO' ("[dump] {0} 标题='{1}' 识别到 {2} 行" -f $w.Exe, $w.Title, $lines.Count)
            foreach ($l in $lines) { Write-Log 'INFO' ("        ({0},{1}) [{2}x{3}] {4}" -f $l.CX, $l.CY, $l.W, $l.H, $l.Text) }
        }
        else {
            Write-Log 'DEBUG' ("{0} 标题='{1}' OCR {2} 行" -f $w.Exe, $w.Title, $lines.Count)
        }

        $btn = Find-AllowButton -Lines $lines -Cfg $cfg

        # 文字配不上按钮对时，退回"蓝色实心主按钮"定位：豆包主按钮蓝底白字，OCR 读不出文字。
        # 三重安全条件：①窗口里有关键词 ②有拒绝类词 ③关键词下方存在按钮形状的蓝色实心块。
        if (-not $btn) {
            $kwLine = $null
            foreach ($l in $lines) {
                foreach ($k in $cfg.keywords) { if ($l.Text.Contains($k)) { $kwLine = $l; break } }
                if ($kwLine) { break }
            }
            if ($kwLine) {
                try {
                    $bb = Find-BlueButton -PngPath $tmpPng
                    if ($bb) {
                        # 拒绝旁证不再死认"拒绝"两个字（实际 OCR 常把它丢成空、只剩快捷键 eSC）：
                        # 改判"蓝块左侧、同一行带内有一小段文字"，且这段文字含拒绝词或快捷键 esc。
                        # 依据是豆包卡片的固定布局：左边白底描边「拒绝」，右边蓝底实心「允许一次」。
                        $denyLine = $null
                        foreach ($l in $lines) {
                            $t = ([string]$l.Text).Trim()
                            if (-not $t -or $t.Length -gt 20) { continue }
                            if ([math]::Abs($l.CY - $bb.CY) -gt 30) { continue }
                            if ($l.CX -ge $bb.X) { continue }
                            $isDeny = $false
                            foreach ($d in $cfg.deny_words) { if ($t.Contains($d)) { $isDeny = $true; break } }
                            if (-not $isDeny -and $t -match '(?i)esc') { $isDeny = $true }
                            if ($isDeny) { $denyLine = $l; break }
                        }
                        if ($denyLine -and $bb.CY -gt $kwLine.CY) {
                            $btn = [pscustomobject]@{ AllowText = '蓝色主按钮'; DenyText = $denyLine.Text; LX = $bb.CX; LY = $bb.CY }
                            Write-Log 'INFO' ("文字按钮对配不上，改用蓝色主按钮：块({0},{1}) {2}x{3} 像素{4} | 左侧旁证「{5}」| {6}" -f $bb.CX, $bb.CY, $bb.W, $bb.H, $bb.Px, $denyLine.Text, $w.Title)
                        }
                        elseif (-not $denyLine) {
                            Write-Log 'DIAG' ("蓝块找到了(块({0},{1}))，但它左侧同一行带没有任何拒绝旁证，按安全规则不点" -f $bb.CX, $bb.CY)
                        }
                        else {
                            Write-Log 'DIAG' ("蓝块中心 y={0} 不高于关键词 y={1}，按安全规则不点" -f $bb.CY, $kwLine.CY)
                        }
                    }
                    else {
                        Write-Log 'DIAG' ("关键词「{0}」在，但截图里找不出按钮形状的蓝色实心块" -f $kwLine.Text)
                    }
                }
                catch { Write-Log 'WARN' "蓝块定位失败: $_" }
            }
        }

        if (-not $btn) {
            # 诊断：看到了关键词但没配成按钮对，也留一张图，方便事后核对
            $kw = Test-HasKeyword -Lines $lines -Cfg $cfg
            if ($kw) {
                # 记下来：这个窗口隔几秒再重扫几次（按钮可能比正文晚一拍才画出来）
                if (-not $kwRetry.ContainsKey($w.Handle)) {
                    $kwRetry[$w.Handle] = [pscustomobject]@{ Last = Get-Date; Left = $retryMax }
                }
            }
            if ($kw -and $cfg.save_unknown_shots) {
                $ukey = "$($w.Handle)|$h"
                if (-not $unknownLogged.ContainsKey($ukey)) {
                    $unknownLogged[$ukey] = $true
                    $dst = Join-Path $shotDir ((Get-Date -Format 'yyyyMMdd-HHmmss') + "_关键词_$kw.png")
                    Copy-Item -LiteralPath $tmpPng -Destination $dst -Force
                    Write-Log 'DIAG' ("看到关键词「{0}」但未配成按钮对，已存图 {1} | {2} | 标题='{3}'" -f $kw, (Split-Path $dst -Leaf), $w.Exe, $w.Title)
                    $hits = @()
                    foreach ($l in $lines) { if ($l.Text.Contains($kw)) { $hits += ("'{0}'@({1},{2})" -f $l.Text, $l.CX, $l.CY) } }
                    Write-Log 'DIAG' ("  命中行：" + ($hits -join ' ; '))
                }
            }
            continue
        }

        if ($kwRetry.ContainsKey($w.Handle)) { $kwRetry.Remove($w.Handle) }

        $key = "$($w.Handle)|$($btn.AllowText)"
        $now = [int](([datetime]::Now - [datetime]::Today).TotalSeconds)
        if ($cooldown.ContainsKey($key) -and ($now - $cooldown[$key]) -lt $cfg.cooldown_seconds) { continue }
        $cooldown[$key] = $now

        $sx = $w.X + $btn.LX
        $sy = $w.Y + $btn.LY
        if ($cfg.save_shots) {
            Copy-Item -LiteralPath $tmpPng -Destination (Join-Path $shotDir ((Get-Date -Format 'yyyyMMdd-HHmmss') + "_按钮对_$($btn.AllowText).png")) -Force
        }

        if ($dry) {
            Write-Log 'INFO' ("[dry_run] 按钮对「{0}」/「{1}」→ 会点屏幕({2},{3}) | {4} | 标题='{5}'" -f $btn.AllowText, $btn.DenyText, $sx, $sy, $w.Exe, $w.Title)
            continue
        }

        $prevFg = [Native.UiNative]::GetForegroundWindow()
        $stole = $false
        if (-not (Test-IsForeground $w.Handle)) {
            if (-not $cfg.steal_focus) {
                Write-Log 'WARN' ("发现授权按钮「{0}」但窗口不在前台，已跳过（要自动点请把 steal_focus 设为 true）" -f $btn.AllowText)
                continue
            }
            Write-Log 'INFO' ("窗口不在前台，正在把它切到前台…")
            if (-not (Set-WindowForeground -Handle $w.Handle)) {
                Write-Log 'WARN' '切前台失败（可能被系统焦点保护拦了），本轮跳过。'
                continue
            }
            $stole = $true
        }

        # PrintWindow 图里的文字位置是"应用自己的坐标"：DPI 未适配的窗口要乘系统缩放才等于屏幕像素
        $scale = 1.0
        try { $scale = [Native.ForceFg]::CoordScale($w.Handle) } catch { $scale = 1.0 }
        $sx = $w.X + [int][math]::Round($btn.LX * $scale)
        $sy = $w.Y + [int][math]::Round($btn.LY * $scale)
        Write-Log 'INFO' ("坐标换算：DPI 系数={0} 图内({1},{2}) → 屏幕({3},{4})" -f $scale, $btn.LX, $btn.LY, $sx, $sy)

        # 最后一道保险：确认这个坐标确实压在目标窗口上，否则宁可不动
        if (-not [Native.ForceFg]::PointBelongsTo($sx, $sy, $w.Handle)) {
            [void](Set-WindowForeground -Handle $w.Handle)
            Start-Sleep -Milliseconds 250
            if (-not [Native.ForceFg]::PointBelongsTo($sx, $sy, $w.Handle)) {
                Write-Log 'WARN' ("坐标({0},{1})不落在目标窗口上，为避免点歪到别的程序，本轮放弃 | 标题='{2}'" -f $sx, $sy, $w.Title)
                continue
            }
        }

        Invoke-Click -X $sx -Y $sy -PreferReal:$cfg.real_input | Out-Null
        Write-Log 'INFO' ("[已点击]「{0}」(配对「{1}」) at ({2},{3}) | {4} | 标题='{5}'" -f $btn.AllowText, $btn.DenyText, $sx, $sy, $w.Exe, $w.Title)
        Start-Sleep -Milliseconds 600
        # 点完用清晰图复核：按钮对是否消失 —— 这是"真的点中了"的硬证据
        try {
            $bmp3 = Get-WindowBitmap -Handle $w.Handle -W $w.W -H $w.H
            $bmp3.Save($tmpPng, [System.Drawing.Imaging.ImageFormat]::Png)
            $bmp3.Dispose()
            $l3 = @(Get-OcrLines -PngPath $tmpPng -Scale $cfg.ocr_scale)
            if (Find-AllowButton -Lines $l3 -Cfg $cfg) {
                Write-Log 'WARN' '点击后核对：按钮对还在，可能没点中（下一轮按冷却重试）。'
            }
            elseif (Test-HasKeyword -Lines $l3 -Cfg $cfg) {
                Write-Log 'INFO' '点击后核对：按钮对已消失。'
            }
            else {
                Write-Log 'INFO' '点击后核对：该窗口已不是授权框（关闭或跳转）。'
            }
        }
        catch { Write-Log 'WARN' ("点击后核对失败：" + $_) }
        # 点完把焦点还给原来那个窗口，尽量不打断你正在用的程序
        if ($stole -and $cfg.restore_focus -and $prevFg -ne [IntPtr]::Zero) {
            [void][Native.UiNative]::SetForegroundWindow($prevFg)
            Start-Sleep -Milliseconds 200
            Write-Log 'INFO' '已把焦点还原给原窗口。'
        }

        # 单点模式：批掉这一张就收工，不再继续守（下次要授权再喊一次）
        if ($cfg.approve_policy -eq 'single') {
            Write-Log 'INFO' '单点授权模式：已批 1 次，本次守候结束。要再授权请再喊一次。'
            $script:singleDone = $true
            break
        }
    }

    if ($script:singleDone) { break }

    if ($cfg.approve_policy -eq 'single' -and ((Get-Date) - $startedAt).TotalSeconds -ge $cfg.single_timeout_seconds) {
        Write-Log 'WARN' ("单点授权模式：{0} 秒内没等到授权框，自动退出（没有替你点任何东西）。" -f $cfg.single_timeout_seconds)
        break
    }

    # 限时授权：到点自己收工，不需要任何外部看门狗
    if ([int]$cfg.expire_minutes -gt 0 -and ((Get-Date) - $startedAt).TotalMinutes -ge [int]$cfg.expire_minutes) {
        Write-Log 'INFO' ("限时授权到期（{0} 分钟），自动退出。之后弹出的授权框不会再自动点。" -f $cfg.expire_minutes)
        break
    }

    if ($visibleHits -eq 0) {
        # 目标窗口被最小化时，UIA 枚举不到它。开了 restore_minimized 就把最小化的主窗还原，
        # 让下一轮能拍到授权框（无人值守时最有用；在电脑前用电脑时嫌它跳出来就保持 false）。
        if ($cfg.restore_minimized -and ($null -eq $restoreAt -or ((Get-Date) - $restoreAt).TotalSeconds -ge 1.2)) {
            $restoreAt = Get-Date
            $pidsArr = @()
            foreach ($a in $cfg.apps) {
                foreach ($pr in @(Get-Process -Name $a.process -ErrorAction SilentlyContinue)) { $pidsArr += $pr.Id }
            }
            if ($pidsArr.Count -gt 0) {
                try {
                    $iconics = @([Native.ForceFg]::ListIconicWindows([int[]]$pidsArr, 'Chrome_WidgetWin_1'))
                    foreach ($h in $iconics) {
                        [void][Native.ForceFg]::ShowWindow($h, 9)
                        Write-Log 'INFO' ("检测到最小化的目标窗口 hwnd={0}，已还原以免漏掉授权框" -f $h)
                    }
                    if ($iconics.Count -gt 0) { Start-Sleep -Milliseconds 250 }
                } catch { Write-Log 'WARN' "还原最小化窗口失败: $_" }
            }
        }
        if ($null -eq $noWindowHintAt -or ((Get-Date) - $noWindowHintAt).TotalSeconds -ge 300) {
            $noWindowHintAt = Get-Date
            $alive = @()
            foreach ($a in $cfg.apps) {
                if (@(Get-Process -Name $a.process -ErrorAction SilentlyContinue).Count -gt 0) { $alive += $a.process }
            }
            if ($alive.Count -gt 0) {
                Write-Log 'WARN' ("{0} 进程在跑，但桌面上没有它的可见窗口（最小化/关到托盘/被隐藏）——这种状态下弹授权框抓不到，请把窗口开着放后台。" -f ($alive -join '/'))
            }
        }
    } else {
        $noWindowHintAt = $null
    }

    if ($Once) { break }
    Start-Sleep -Milliseconds ([int]($cfg.interval_seconds * 1000))
    }
    catch {
        # 吞掉单轮异常继续守，而不是静默死掉（死掉就等于回到"每次都要人手点"）
        Write-Log 'WARN' ("本轮异常已拦下，守器继续：" + $_.Exception.Message)
        Start-Sleep -Milliseconds 800
    }
}

Write-Log 'INFO' '扫描结束。'
