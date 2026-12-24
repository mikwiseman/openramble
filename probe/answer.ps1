# Probe, not to be merged: a press at a place of the screen.
param([int]$X, [int]$Y)
Add-Type -Namespace Probe -Name Win -MemberDefinition '[DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y); [DllImport("user32.dll")] public static extern void mouse_event(uint flags, int x, int y, uint data, UIntPtr extra);'
[void][Probe.Win]::SetCursorPos($X, $Y); Start-Sleep -Milliseconds 200
[Probe.Win]::mouse_event(2, 0, 0, 0, [UIntPtr]::Zero); [Probe.Win]::mouse_event(4, 0, 0, 0, [UIntPtr]::Zero)
