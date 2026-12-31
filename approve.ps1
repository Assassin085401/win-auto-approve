# approve.ps1 —— 「代按授权」技能的统一入口
# 只做四件事：启动 / 停止 / 看状态 / 校准，真正的识别逻辑在同目录 watch_approve.ps1

param(
    [ValidateSet('start', 'auto', 'all', 'single', 'timed',
        'session_all', 'session_current', 'session_multi',
        'stop', 'status', 'list', 'dump', 'focus_on', 'focus_off', 'install', 'uninstall')]
    [string]$Action = 'status',
    # 配 all / timed 用：>0 表示限时 N 分钟后自动退出（0 或省略 = 不限时）
    [int]$Minutes = 0,
    # 配 session_multi 用：逗号分隔的窗口标题片段（包含匹配）
    [string]$Titles = ''
)

$ErrorActionPreference = 'Stop'
$dir = $PSScriptRoot
$watch = Join-Path $dir 'watch_approve.ps1'
$logDir = Join-Path $dir 'logs'

# 首次 clone 时没有 config.json：从 config.example.json 复制一份，保证开箱能跑
$cfgFile = Join-Path $dir 'config.json'
if (-not (Test-Path -LiteralPath $cfgFile)) {
    $ex = Join-Path $dir 'config.example.json'
    if (Test-Path -LiteralPath $ex) { Copy-Item -LiteralPath $ex -Destination $cfgFile -Force }
}

function Get-Running {
    Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -and $_.CommandLine -like '*watch_approve.ps1*' }
}

function Start-Watcher {
    param([string]$WatchMode, [string]$Policy = 'all', [int]$ExpireMinutes = 0)
    # 注意：路径里可能有空格（User Data），必须自带引号，否则 -File 只收到半截路径
    $argStr = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $watch + '" -Mode ' + $WatchMode + ' -Policy ' + $Policy
    if ($ExpireMinutes -gt 0) { $argStr += ' -ExpireMinutes ' + $ExpireMinutes }
    $p = Start-Process -FilePath 'powershell.exe' -ArgumentList $argStr -WindowStyle Hidden -PassThru
    Start-Sleep -Milliseconds 1500
    if ($p.HasExited) {
        Write-Output ("FAILED: 进程启动后立刻退出，exit_code=" + $p.ExitCode)
        Write-Output ("  检查：路径是否正确 -> " + $watch)
        return $false
    }
    $tail = ''
    if ($ExpireMinutes -gt 0) { $tail = ' expire=' + $ExpireMinutes + 'min' }
    Write-Output ("started " + $WatchMode + "/policy=" + $Policy + $tail + " pid=" + $p.Id)
    return $true
}

function Set-FocusFlag {
    param([bool]$Value)
    $cfgPath = Join-Path $dir 'config.json'
    $cfg = (Get-Content -LiteralPath $cfgPath -Raw -Encoding UTF8) | ConvertFrom-Json
    $cfg | Add-Member -NotePropertyName steal_focus -NotePropertyValue $Value -Force
    ($cfg | ConvertTo-Json -Depth 6) | Set-Content -LiteralPath $cfgPath -Encoding UTF8
    Write-Output ("steal_focus=" + $Value.ToString().ToLower())
    if ($Value) { Write-Output '现在：豆包/WorkBuddy 不在前台时也会临时切到前面点一下，点完把焦点还回你原来的窗口。' }
    else { Write-Output '现在：只有窗口已经在前台时才点；后台弹框只记录不点。' }
    $rs = @(Get-Running)
    if ($rs.Count -gt 0) {
        $m = 'dry_run'
        $pl = 'all'
        if ($rs[0].CommandLine -match '-Mode\s+(\w+)') { $m = $Matches[1] }
        if ($rs[0].CommandLine -match '-Policy\s+(\w+)') { $pl = $Matches[1] }
        # 重启时把限时按"剩余分钟"接续，不能重新计时（否则每切一次焦点就偷偷延长）
        $exp = 0
        if ($rs[0].CommandLine -match '-ExpireMinutes\s+(\d+)') {
            $e = [int]$Matches[1]
            $left = [math]::Ceiling($e - ([datetime]::Now - $rs[0].CreationDate).TotalMinutes)
            if ($left -gt 0) { $exp = [int]$left }
        }
        foreach ($r in $rs) { try { Stop-Process -Id $r.ProcessId -Force -ErrorAction Stop } catch {} }
        Start-Sleep -Milliseconds 400
        [void](Start-Watcher -WatchMode $m -Policy $pl -ExpireMinutes $exp)
        Write-Output ("已按原模式重启：mode=" + $m + " policy=" + $pl + " expire=" + $exp + "min(剩余)")
    } else {
        Write-Output '（当前没有常驻在跑，下次 start/auto 生效）'
    }
}

function Get-SessionTitles {
    # 拿当前 doubao/workbuddy 的可见窗口标题（TITLE| 前缀行，★ = 前台那个）
    $out = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $watch -SessionTitlesOnly 2>$null
    $lines = @()
    foreach ($l in $out) {
        $s = ([string]$l).Trim()
        if ($s.StartsWith('TITLE|')) { $lines += $s.Substring(6) }
    }
    return $lines
}

function Set-SessionScope {
    param([string]$Scope, [string[]]$List)
    $cfgPath = Join-Path $dir 'config.json'
    $cfg = (Get-Content -LiteralPath $cfgPath -Raw -Encoding UTF8) | ConvertFrom-Json
    $cfg | Add-Member -NotePropertyName session_scope -NotePropertyValue $Scope -Force
    $cfg | Add-Member -NotePropertyName session_titles -NotePropertyValue @($List) -Force
    ($cfg | ConvertTo-Json -Depth 6) | Set-Content -LiteralPath $cfgPath -Encoding UTF8
    if ($Scope -eq 'only') { Write-Output ('会话范围=只批 ' + $List.Count + ' 个：' + ($List -join ' ｜ ')) }
    else { Write-Output '会话范围=全部会话（豆包/WorkBuddy 任何窗口都批）' }
    # 配置改了必须重启才生效，按原模式/策略/限时接续
    $rs = @(Get-Running)
    if ($rs.Count -gt 0) {
        $m = 'auto'; $pl = 'all'; $exp = 0
        if ($rs[0].CommandLine -match '-Mode\s+(\w+)') { $m = $Matches[1] }
        if ($rs[0].CommandLine -match '-Policy\s+(\w+)') { $pl = $Matches[1] }
        if ($rs[0].CommandLine -match '-ExpireMinutes\s+(\d+)') {
            $e = [int]$Matches[1]
            $left = [math]::Ceiling($e - ([datetime]::Now - $rs[0].CreationDate).TotalMinutes)
            if ($left -gt 0) { $exp = [int]$left }
        }
        foreach ($r in $rs) { try { Stop-Process -Id $r.ProcessId -Force -ErrorAction Stop } catch {} }
        Start-Sleep -Milliseconds 400
        [void](Start-Watcher -WatchMode $m -Policy $pl -ExpireMinutes $exp)
    } else {
        [void](Start-Watcher -WatchMode 'auto' -Policy 'all')
    }
}

switch ($Action) {

    'start' {
        if (Start-Watcher -WatchMode 'dry_run') {
            Write-Output 'MODE=dry_run  只记录不点击。确认日志命中后再执行 auto。'
        }
    }

    'auto' {
        $old = Get-Running
        foreach ($o in $old) { try { Stop-Process -Id $o.ProcessId -Force -ErrorAction Stop } catch {} }
        if (Start-Watcher -WatchMode 'auto' -Policy 'all') {
            Write-Output 'MODE=auto  策略=全部授权（默认）  见到授权框就点，一直在守。停止请执行 stop。'
        }
    }

    'all' {
        $old = Get-Running
        foreach ($o in $old) { try { Stop-Process -Id $o.ProcessId -Force -ErrorAction Stop } catch {} }
        if (Start-Watcher -WatchMode 'auto' -Policy 'all' -ExpireMinutes $Minutes) {
            if ($Minutes -gt 0) {
                Write-Output ("MODE=auto  策略=全部授权  限时 " + $Minutes + " 分钟，到点自动退出（之后不再自动放行）。")
            } else {
                Write-Output 'MODE=auto  策略=全部授权（默认）  见到授权框就点，一直在守。'
            }
        }
    }

    'timed' {
        # 限时授权：默认 30 分钟，到点自己收工，不需要任何外部看门狗
        $m = $Minutes
        if ($m -le 0) { $m = 30 }
        $old = Get-Running
        foreach ($o in $old) { try { Stop-Process -Id $o.ProcessId -Force -ErrorAction Stop } catch {} }
        if (Start-Watcher -WatchMode 'auto' -Policy 'all' -ExpireMinutes $m) {
            Write-Output ("MODE=auto  策略=全部授权  限时 " + $m + " 分钟（到点自动退出）。")
            Write-Output ('  提前结束：-Action stop    改成不限时：-Action all')
        }
    }

    'single' {
        # 单点授权：只批当前这一张，批完自动退出，不会长期替你放行
        $old = Get-Running
        foreach ($o in $old) { try { Stop-Process -Id $o.ProcessId -Force -ErrorAction Stop } catch {} }
        if (Start-Watcher -WatchMode 'auto' -Policy 'single') {
            Write-Output 'MODE=auto  策略=单点授权  只点掉眼前这一张就自动退出（180 秒内没等到也会退出，不点任何东西）。'
            Write-Output '  想改成长期全自动：执行 -Action all'
        }
    }

    'session_current' {
        # 单会话授权：只批当前这个会话窗口弹的卡
        $all = Get-SessionTitles
        $fg = @($all | Where-Object { $_ -like '★*' })
        $pick = $null
        if ($fg.Count -gt 0) { $pick = ($fg[0] -replace '^\★\s*', '').Trim() }
        elseif ($all.Count -gt 0) { $pick = $all[0].Trim() }
        if (-not $pick) {
            Write-Output '没找到开着的豆包/WorkBuddy 窗口。请先把目标会话窗口打开（可以放在后台），再执行一次。'
            break
        }
        Set-SessionScope -Scope 'only' -List @($pick)
        Write-Output ('  单会话授权已生效：只有标题包含「' + $pick + '」的窗口会被自动批')
        Write-Output '  想放开：-Action session_all（全部会话）'
    }

    'session_multi' {
        if (-not $Titles -or $Titles.Trim().Length -eq 0) {
            Write-Output '缺标题。用法：-Action session_multi -Titles "会话A,会话B"（标题片段即可，包含匹配）'
            Write-Output '当前开着的窗口标题：'
            foreach ($t in (Get-SessionTitles)) { Write-Output ('  ' + $t) }
            break
        }
        $list = @($Titles.Split(',') | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        Set-SessionScope -Scope 'only' -List $list
        Write-Output '  多会话授权已生效（标题包含匹配，任一命中就批）'
    }

    'session_all' {
        Set-SessionScope -Scope 'all' -List @()
        Write-Output '  已切回全部会话：豆包/WorkBuddy 任何窗口弹的卡都会批'
    }

    'stop' {
        $rs = Get-Running
        if (-not $rs) { Write-Output 'not_running'; break }
        foreach ($r in $rs) {
            try { Stop-Process -Id $r.ProcessId -Force -ErrorAction Stop; Write-Output ("stopped pid=" + $r.ProcessId) }
            catch { Write-Output ("failed pid=" + $r.ProcessId) }
        }
        Start-Sleep -Milliseconds 400
        Write-Output ("remaining=" + (@(Get-Running)).Count)
    }

    'status' {
        $rs = @(Get-Running)
        Write-Output ("running_count=" + $rs.Count)
        foreach ($r in $rs) {
            $mode = 'unknown'
            $pl = 'all'
            if ($r.CommandLine -match '-Mode\s+(\w+)') { $mode = $Matches[1] }
            if ($r.CommandLine -match '-Policy\s+(\w+)') { $pl = $Matches[1] }
            $plText = '全部授权'
            if ($pl -eq 'single') { $plText = '单点授权' }
            $expText = ''
            if ($r.CommandLine -match '-ExpireMinutes\s+(\d+)') {
                $exp = [int]$Matches[1]
                if ($exp -gt 0) {
                    $usedMin = ([datetime]::Now - $r.CreationDate).TotalMinutes
                    $leftMin = [math]::Round($exp - $usedMin, 1)
                    if ($leftMin -lt 0) { $leftMin = 0 }
                    $expText = ("  限时=" + $exp + "min  剩余=" + $leftMin + "min")
                }
            }
            Write-Output ("  pid=" + $r.ProcessId + "  mode=" + $mode + "  policy=" + $pl + "(" + $plText + ")" + $expText + "  since=" + $r.CreationDate)
        }
        if ($rs.Count -eq 0) { Write-Output '  提示：当前没有常驻进程，授权框不会被自动处理。' }
        # 会话范围是写在配置文件里的，跟进程无关，单独显示一行
        try {
            $cfgNow = (Get-Content -LiteralPath (Join-Path $dir 'config.json') -Raw -Encoding UTF8) | ConvertFrom-Json
            $sc = '全部会话'
            if ($cfgNow.session_scope -eq 'only') {
                $sl = @($cfgNow.session_titles)
                if ($sl.Count -gt 0) { $sc = '限会话 ' + $sl.Count + ' 个：' + ($sl -join ' ｜ ') }
                else { $sc = '全部会话（only 但没给标题，已退化成全部）' }
            }
            Write-Output ('session_scope=' + $cfgNow.session_scope + '  -> ' + $sc)
        } catch { }
        $today = Join-Path $logDir ("watch_{0}.log" -f (Get-Date -Format 'yyyyMMdd'))
        if (Test-Path -LiteralPath $today) {
            Write-Output "--- 今日日志尾部 ---"
            Get-Content -LiteralPath $today -Encoding UTF8 | Where-Object { $_ -notmatch 'DEBUG' } | Select-Object -Last 8
        }
        $shots = Join-Path $logDir 'shots'
        if (Test-Path -LiteralPath $shots) {
            $recent = @(Get-ChildItem -LiteralPath $shots | Sort-Object LastWriteTime -Descending | Select-Object -First 3)
            if ($recent.Count -gt 0) {
                Write-Output "--- 最近截图 ---"
                foreach ($s in $recent) { Write-Output ("  " + $s.Name) }
            }
        }
    }

    'list' { & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $watch -ListWindows }
    'dump' { & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $watch -Dump -Once }
    'focus_on' { Set-FocusFlag -Value $true }
    'focus_off' { Set-FocusFlag -Value $false }

    'install' {
        # 固定：登录 Windows 后自动以 auto 模式常驻，不用每次喊"开授权"
        $runKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
        if (-not (Test-Path -LiteralPath $runKey)) { New-Item -Path $runKey -Force | Out-Null }
        $argStr = 'powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $watch + '" -Mode auto -Policy all -ConfigPath "' + (Join-Path $dir 'config.json') + '"'
        New-ItemProperty -Path $runKey -Name 'AutoApprove' -Value $argStr -PropertyType String -Force | Out-Null
        Write-Output '已固定：登录后自动以 auto/全部授权常驻（注册表 HKCU\Software\Microsoft\Windows\CurrentVersion\Run\AutoApprove）'
        Write-Output ('  启动命令: ' + $argStr)
        $old = @(Get-Running)
        foreach ($o in $old) { try { Stop-Process -Id $o.ProcessId -Force -ErrorAction Stop } catch {} }
        if (Start-Watcher -WatchMode 'auto' -Policy 'all') { Write-Output 'MODE=auto  策略=全部授权  已在跑（会真的点击）。' }
        Write-Output '  想改成"单点授权"：执行 -Action single（一次只点一张，点完自动退出）'
    }

    'uninstall' {
        $runKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
        Remove-ItemProperty -Path $runKey -Name 'AutoApprove' -ErrorAction SilentlyContinue
        $rs = @(Get-Running)
        foreach ($r in $rs) { try { Stop-Process -Id $r.ProcessId -Force -ErrorAction Stop } catch {} }
        Start-Sleep -Milliseconds 400
        Write-Output ('已取消开机自启并停掉常驻，remaining=' + (@(Get-Running)).Count)
    }
}
