param([string]$TitlePattern = '授权测试')

Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes

$AE = [System.Windows.Automation.AutomationElement]
$root = $AE::RootElement
$kids = $root.FindAll([System.Windows.Automation.TreeScope]::Children, [System.Windows.Automation.Condition]::TrueCondition)
foreach ($w in $kids) {
    $c = $w.Current
    if ($c.Name -notlike "*$TitlePattern*") { continue }
    $r = $c.BoundingRectangle
    Write-Output ("窗口 '{0}'  hwnd={1}  rect=({2},{3}) {4}x{5}" -f $c.Name, $c.NativeWindowHandle, [int]$r.X, [int]$r.Y, [int]$r.Width, [int]$r.Height)
    $btnCond = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::Button)
    $btns = $w.FindAll([System.Windows.Automation.TreeScope]::Descendants, $btnCond)
    foreach ($b in $btns) {
        $bc = $b.Current
        $br = $bc.BoundingRectangle
        $cx = [int]($br.X + $br.Width / 2); $cy = [int]($br.Y + $br.Height / 2)
        Write-Output ("  按钮 '{0}'  rect=({1},{2}) {3}x{4}  中心=({5},{6})  窗口内相对=({7},{8})" -f `
                $bc.Name, [int]$br.X, [int]$br.Y, [int]$br.Width, [int]$br.Height, $cx, $cy, ($cx - [int]$r.X), ($cy - [int]$r.Y))
    }
}
