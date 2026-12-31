param([string]$Out = (Join-Path $PSScriptRoot '_test_result.txt'))

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

if (Test-Path -LiteralPath $Out) { Remove-Item -LiteralPath $Out -Force }

$f = New-Object System.Windows.Forms.Form
$f.Text = '豆包 授权测试'
$f.ClientSize = New-Object System.Drawing.Size(560, 240)
$f.StartPosition = 'Manual'
$f.Location = New-Object System.Drawing.Point(320, 240)
$f.FormBorderStyle = 'FixedDialog'
$f.MaximizeBox = $false
$f.MinimizeBox = $false

$lbl = New-Object System.Windows.Forms.Label
$lbl.Text = "豆包工作 请求使用以下能力：`r`n读取并点击屏幕内容`r`n请确认是否允许"
$lbl.Font = New-Object System.Drawing.Font('Microsoft YaHei', 13)
$lbl.Location = New-Object System.Drawing.Point(24, 18)
$lbl.Size = New-Object System.Drawing.Size(510, 100)

$deny = New-Object System.Windows.Forms.Button
$deny.Text = '拒绝'
$deny.Font = New-Object System.Drawing.Font('Microsoft YaHei', 15, [System.Drawing.FontStyle]::Bold)
$deny.Location = New-Object System.Drawing.Point(70, 140)
$deny.Size = New-Object System.Drawing.Size(160, 58)

$allow = New-Object System.Windows.Forms.Button
$allow.Text = '允许'
$allow.Font = New-Object System.Drawing.Font('Microsoft YaHei', 15, [System.Drawing.FontStyle]::Bold)
$allow.Location = New-Object System.Drawing.Point(330, 140)
$allow.Size = New-Object System.Drawing.Size(160, 58)

$deny.Add_Click({
    Set-Content -LiteralPath $Out -Value 'DENY_CLICKED' -Encoding UTF8
    $f.Close()
})
$allow.Add_Click({
    Set-Content -LiteralPath $Out -Value 'ALLOW_CLICKED' -Encoding UTF8
    $f.Close()
})

# 60 秒没被点就自己关掉，别留孤儿窗口
$t = New-Object System.Windows.Forms.Timer
$t.Interval = 60000
$t.Add_Tick({
    if (-not (Test-Path -LiteralPath $Out)) { Set-Content -LiteralPath $Out -Value 'TIMEOUT_NOT_CLICKED' -Encoding UTF8 }
    $t.Stop()
    $f.Close()
})

$f.Controls.AddRange(@($lbl, $deny, $allow))
$t.Start()

# 窗口真正显示出来后，把自己的真实几何写出来，方便和 OCR 坐标对照（排查缩放/偏移）
$f.Add_Shown({
    $geo = @()
    $geo += "Form.Location=" + $f.Location
    $geo += "Form.Size=" + $f.Size
    $geo += "Form.ClientSize=" + $f.ClientSize
    $geo += "ClientOriginScreen=" + $f.PointToScreen((New-Object System.Drawing.Point(0, 0)))
    $geo += "Allow.Location=" + $allow.Location + "  Allow.Size=" + $allow.Size
    $geo += "AllowScreenTL=" + $allow.PointToScreen((New-Object System.Drawing.Point(0, 0)))
    $geo += "AllowScreenCenter=" + $allow.PointToScreen((New-Object System.Drawing.Point([int]($allow.Width / 2), [int]($allow.Height / 2))))
    $geo += "DenyScreenCenter=" + $deny.PointToScreen((New-Object System.Drawing.Point([int]($deny.Width / 2), [int]($deny.Height / 2))))
    $geo += "AutoScaleMode=" + $f.AutoScaleMode
    Set-Content -LiteralPath (Join-Path $PSScriptRoot '_test_geom.txt') -Value $geo -Encoding UTF8
})

[void]$f.ShowDialog()
