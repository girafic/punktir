# Operates the finished app on Windows, for .github/workflows/live.yml:
#
#   powershell -File tool/live/windows.ps1 shot build/live/1.png
#   powershell -File tool/live/windows.ps1 click 500 500
#   powershell -File tool/live/windows.ps1 ctrl a
#   powershell -File tool/live/windows.ps1 key '{ENTER}'
#   powershell -File tool/live/windows.ps1 titles
param([string]$action, [string]$a, [string]$b)

Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type -Namespace Punktir -Name Input -MemberDefinition @'
[DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
[DllImport("user32.dll")] public static extern void mouse_event(uint flags, uint x, uint y, uint data, int extra);
[DllImport("user32.dll")] public static extern void keybd_event(byte key, byte scan, uint flags, int extra);
[DllImport("user32.dll")] public static extern uint MapVirtualKey(uint key, uint type);
'@

switch ($action) {
  'shot' {
    $area = [System.Windows.Forms.SystemInformation]::VirtualScreen
    $image = New-Object System.Drawing.Bitmap $area.Width, $area.Height
    [System.Drawing.Graphics]::FromImage($image).CopyFromScreen($area.Left, $area.Top, 0, 0, $image.Size)
    $image.Save((Join-Path (Get-Location) $a))
  }
  'click' {
    [void][Punktir.Input]::SetCursorPos([int]$a, [int]$b)
    Start-Sleep -Milliseconds 200
    [Punktir.Input]::mouse_event(2, 0, 0, 0, 0)
    Start-Sleep -Milliseconds 80
    [Punktir.Input]::mouse_event(4, 0, 0, 0, 0)
    Start-Sleep -Milliseconds 500
  }
  'ctrl' {
    # SendKeys leaves out the scan codes, and Flutter does not see Ctrl then.
    $keys = 0x11, [int][char]$a.ToUpper()
    foreach ($key in $keys) {
      [Punktir.Input]::keybd_event($key, [Punktir.Input]::MapVirtualKey($key, 0), 0, 0)
      Start-Sleep -Milliseconds 50
    }
    foreach ($key in $keys[1], $keys[0]) {
      [Punktir.Input]::keybd_event($key, [Punktir.Input]::MapVirtualKey($key, 0), 2, 0)
      Start-Sleep -Milliseconds 50
    }
    Start-Sleep -Seconds 1
  }
  'key' {
    # For everything but the app, see above.
    [System.Windows.Forms.SendKeys]::SendWait($a)
    Start-Sleep -Milliseconds 500
  }
  'titles' {
    Get-Process punktir -ErrorAction SilentlyContinue | ForEach-Object { "Window: $($_.MainWindowTitle)" }
  }
}
