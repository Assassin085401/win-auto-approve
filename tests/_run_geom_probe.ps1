# 打印测试弹窗自报的真实几何（按钮屏幕坐标），用于核对 OCR 坐标映射
$tests = $PSScriptRoot
$form = Join-Path $tests '_test_dialog.ps1'
$geom = Join-Path $tests '_test_geom.txt'
Remove-Item -LiteralPath $geom -Force -ErrorAction SilentlyContinue

$f = Start-Process -FilePath 'powershell.exe' -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -STA -File "' + $form + '"') -PassThru
Start-Sleep -Seconds 3
Write-Output '=== 弹窗自己报出来的真实几何 ==='
if (Test-Path -LiteralPath $geom) {
    Get-Content -LiteralPath $geom -Encoding UTF8 | ForEach-Object { Write-Output $_ }
}
else {
    Write-Output '(没等到几何文件)'
}
if (-not $f.HasExited) { try { Stop-Process -Id $f.Id -Force } catch { } }
