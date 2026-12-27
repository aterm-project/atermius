# Optional local reader. Start the planner inside the target user's interactive
# Windows session. Only inspect the visible foreground window. Never read Value,
# TextPattern, selection, browser history, edit names, or secure-desktop data.
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class DesktopView {
 [DllImport("user32")] public static extern IntPtr GetForegroundWindow();
 [DllImport("user32")] public static extern bool SetProcessDPIAware();
 [DllImport("user32")] public static extern int GetSystemMetrics(int index);
}
'@
[void][DesktopView]::SetProcessDPIAware()
$handle = [DesktopView]::GetForegroundWindow()
if ($handle -eq [IntPtr]::Zero) { throw 'No foreground window' }
$width = [DesktopView]::GetSystemMetrics(0)
$height = [DesktopView]::GetSystemMetrics(1)
$root = [System.Windows.Automation.AutomationElement]::FromHandle($handle)
$walker = [System.Windows.Automation.TreeWalker]::ControlViewWalker
$items = [System.Collections.Generic.List[object]]::new()
$protected = $false
$queue = [System.Collections.Generic.Queue[object]]::new()
$queue.Enqueue(@($root, -1))
$visited = 0
while ($queue.Count -gt 0 -and $visited -lt 480) {
    $entry = $queue.Dequeue()
    $node = $entry[0]
    $parentId = $entry[1]
    $visited++
    $c = $node.Current
    if ($c.IsOffscreen) { continue }
    if ($c.IsPassword) { $protected = $true; break }
    $role = $c.ControlType.ProgrammaticName.Split('.')[-1]
    if ($role -in @('Edit','Document')) {
        if ($role -eq 'Edit') { continue }
    } elseif ($role -in @('Button','CheckBox','ComboBox','Menu','MenuItem','RadioButton','TabItem','ListItem','TreeItem','Hyperlink','ToolBar','Tab','SplitButton','Group')) {
        $box = $c.BoundingRectangle
        if (!$box.IsEmpty -and $box.Width -ge 2 -and $box.Height -ge 2 -and $c.IsEnabled) {
            $x = [int]($box.Left+$box.Width/2)
            $y = [int]($box.Top+$box.Height/2)
            $label = $c.Name
            if ($x -ge 0 -and $y -ge 0 -and $x -lt $width -and $y -lt $height -and $label.Length -ge 1 -and $label.Length -le 96) {
                $id = $items.Count
                $items.Add(@{id=$id; parent=$parentId; role=$role; name=$label; x=$x; y=$y})
                $parentId = $id
            }
        }
    }
    $child = $walker.GetFirstChild($node)
    while ($null -ne $child -and $queue.Count -lt 480) {
        $queue.Enqueue(@($child, $parentId))
        $child = $walker.GetNextSibling($child)
    }
}
if ($handle -ne [DesktopView]::GetForegroundWindow()) { $protected = $true }
if ($protected) { $items.Clear() }
@{width=$width; height=$height; protected=$protected; items=$items.ToArray()} | ConvertTo-Json -Depth 4 -Compress
