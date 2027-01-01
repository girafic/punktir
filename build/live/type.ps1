Add-Type -AssemblyName System.Windows.Forms
Add-Type @"
using System; using System.Runtime.InteropServices;
public struct Spot { public int X; public int Y; }
public static class Native {
  [DllImport("user32.dll")] public static extern bool ClientToScreen(IntPtr window, ref Spot spot);
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr window);
  [DllImport("user32.dll")] public static extern void mouse_event(uint flags, uint x, uint y, uint data, UIntPtr extra);
}
"@
$window = (Get-Process -Id 1568).MainWindowHandle
[Native]::SetForegroundWindow($window)
$spot = New-Object Spot
$spot.X = 453; $spot.Y = 569
[Native]::ClientToScreen($window, [ref]$spot)
[Native]::SetCursorPos($spot.X, $spot.Y)
Start-Sleep -Milliseconds 300
[Native]::mouse_event(2, 0, 0, 0, [UIntPtr]::Zero)
[Native]::mouse_event(4, 0, 0, 0, [UIntPtr]::Zero)
Start-Sleep -Milliseconds 500
[System.Windows.Forms.SendKeys]::SendWait("r")
