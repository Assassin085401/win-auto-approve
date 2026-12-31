# 一键闭环测试：守望器认弹窗 → 抢前台 → 点「允许」→ 按钮回调回执
# 用法：powershell.exe -NoProfile -ExecutionPolicy Bypass -File _run_loop_test.ps1

$ErrorActionPreference = 'Continue'
$skill = Split-Path $PSScriptRoot -Parent
$watch = Join-Path $skill 'watch_approve.ps1'
$ap = Join-Path $skill 'approve.ps1'
$tfCfg = Join-Path $PSScriptRoot '_test_config.json'
$form = Join-Path $PSScriptRoot '_test_dialog.ps1'
$result = Join-Path $PSScriptRoot '_test_result.txt'
$log = Join-Path $skill ("logs\watch_{0}.log" -f (Get-Date -Format 'yyyyMMdd'))

Remove-Item -LiteralPath $result -Force -ErrorAction SilentlyContinue
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $ap -Action stop | Out-Null

$w = Start-Process -FilePath 'powershell.exe' -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $watch + '" -ConfigPath "' + $tfCfg + '"') -WindowStyle Hidden -PassThru
Write-Output ("watcher pid=" + $w.Id)
Start-Sleep -Milliseconds 900

$f = Start-Process -FilePath 'powershell.exe' -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -STA -File "' + $form + '"') -PassThru
Write-Output ("test dialog pid=" + $f.Id)
Start-Sleep -Milliseconds 1500

Write-Output '--- 窗口矩形（物理？）---'
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $watch -ConfigPath $tfCfg -ListWindows 2>&1 | Select-String '授权测试' | ForEach-Object { Write-Output $_.Line }

$sw = [Diagnostics.Stopwatch]::StartNew()
while ($sw.Elapsed.TotalSeconds -lt 30 -and -not (Test-Path -LiteralPath $result)) { Start-Sleep -Milliseconds 300 }
$sw.Stop()

$res = '(无结果文件)'
if (Test-Path -LiteralPath $result) { $res = (Get-Content -LiteralPath $result -Raw -Encoding UTF8).Trim() }
Write-Output ("RESULT=" + $res)
Write-Output ("耗时=" + [math]::Round($sw.Elapsed.TotalSeconds, 1) + "s")
Write-Output ("测试窗已被点掉关闭=" + $f.HasExited)

Write-Output '--- 日志 ---'
Get-Content -LiteralPath $log -Encoding UTF8 | Where-Object { $_ -notmatch 'DEBUG' } | Select-Object -Last 10 | ForEach-Object { Write-Output $_ }

if (-not $f.HasExited) { try { Stop-Process -Id $f.Id -Force } catch { } }
Start-Sleep -Milliseconds 200
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $ap -Action stop | Out-Null
