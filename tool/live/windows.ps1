# Operates the finished app on Windows, for .github/workflows/live.yml:
#
#   powershell -File tool/live/windows.ps1 shot build/live/1.png
#   powershell -File tool/live/windows.ps1 click 500 500
#   powershell -File tool/live/windows.ps1 keys '^a'
#   powershell -File tool/live/windows.ps1 titles
param([string]$action, [string]$a, [string]$b)

Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type -Namespace Punktir -Name Mouse -MemberDefinition @'
[DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
[DllImport("user32.dll")] public static extern void mouse_event(uint flags, uint x, uint y, uint data, int extra);
'@

switch ($action) {
  'shot' {
    $area = [System.Windows.Forms.SystemInformation]::VirtualScreen
    $image = New-Object System.Drawing.Bitmap $area.Width, $area.Height
    [System.Drawing.Graphics]::FromImage($image).CopyFromScreen($area.Left, $area.Top, 0, 0, $image.Size)
    $image.Save((Join-Path (Get-Location) $a))
  }
  'click' {
    [void][Punktir.Mouse]::SetCursorPos([int]$a, [int]$b)
    Start-Sleep -Milliseconds 200
    [Punktir.Mouse]::mouse_event(2, 0, 0, 0, 0)
    Start-Sleep -Milliseconds 80
    [Punktir.Mouse]::mouse_event(4, 0, 0, 0, 0)
    Start-Sleep -Milliseconds 500
  }
  'keys' {
    [System.Windows.Forms.SendKeys]::SendWait($a)
    Start-Sleep -Seconds 1
  }
  'titles' {
    Get-Process punktir -ErrorAction SilentlyContinue | ForEach-Object { "Window: $($_.MainWindowTitle)" }
  }
}
