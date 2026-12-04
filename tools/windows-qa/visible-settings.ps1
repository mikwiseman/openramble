param([string]$Installer)
$ErrorActionPreference = 'Stop'
$folder = Join-Path $env:GITHUB_WORKSPACE 'windows-visible-settings'
New-Item -ItemType Directory -Force $folder | Out-Null
Get-CimInstance Win32_OperatingSystem | Select-Object Caption, Version, BuildNumber, OSArchitecture |
    ConvertTo-Json | Set-Content (Join-Path $folder 'os.json')
if (!$Installer) {
    $Installer = Join-Path $env:RUNNER_TEMP 'OpenRamble_0.52.0_x64-setup.exe'
    curl.exe -fLsS 'https://github.com/mikwiseman/openramble/releases/download/desktop-v0.52.0/OpenRamble_0.52.0_x64-setup.exe' -o $Installer
    if ($LASTEXITCODE -ne 0) { throw 'Could not download the published package' }
}
$destination = 'C:\openramble-visibility-qa'
$env:OPENRAMBLE_SUPPORT_ROOT = Join-Path $env:RUNNER_TEMP 'openramble-visibility-data'
$env:RUST_BACKTRACE = '1'
$sha = (Get-FileHash -Algorithm SHA256 $Installer).Hash.ToLowerInvariant()
Write-Host "Installer SHA-256 $sha"
$setup = Start-Process $Installer -ArgumentList '/S', "/D=$destination" -Wait -PassThru
if ($setup.ExitCode -ne 0) { throw "Installer exit $($setup.ExitCode)" }
$binary = Join-Path $destination 'openramble-desktop.exe'
Write-Host "App SHA-256 $((Get-FileHash -Algorithm SHA256 $binary).Hash)"
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
public static class WindowProbe {
    public struct Rect { public int Left, Top, Right, Bottom; }
    public class Entry {
        public long Handle;
        public bool Visible;
        public string Caption, ClassName;
        public Rect Frame;
    }
    private delegate bool Observer(IntPtr hwnd, IntPtr lparam);
    [DllImport("user32.dll")] private static extern bool EnumWindows(Observer fn, IntPtr lparam);
    [DllImport("user32.dll")] private static extern bool GetWindowRect(IntPtr hwnd, out Rect r);
    [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(IntPtr window, out uint pid);
    [DllImport("user32.dll")] private static extern bool IsWindowVisible(IntPtr w);
    [DllImport("user32.dll",CharSet=CharSet.Unicode)] private static extern int GetWindowText(IntPtr w,StringBuilder text,int max);
    [DllImport("user32.dll",CharSet=CharSet.Unicode)] private static extern int GetClassName(IntPtr w,StringBuilder text,int max);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr w);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr w, int n);
    [DllImport("dwmapi.dll")] private static extern int DwmGetWindowAttribute(IntPtr hwnd, int attr, out Rect r, int size);
    public static List<Entry> List(uint pid) {
        var result = new List<Entry>();
        EnumWindows(delegate(IntPtr hwnd, IntPtr lparam) {
            uint owner;
            GetWindowThreadProcessId(hwnd, out owner);
            if (pid != owner) return true;
            var title = new StringBuilder(512);
            var cls = new StringBuilder(512);
            GetWindowText(hwnd, title, title.Capacity);
            GetClassName(hwnd, cls, cls.Capacity);
            Rect rect;
            if (DwmGetWindowAttribute(hwnd,9,out rect,16) != 0) GetWindowRect(hwnd,out rect);
            result.Add(new Entry { Handle=hwnd.ToInt64(), Visible=IsWindowVisible(hwnd), Caption=title.ToString(), ClassName=cls.ToString(), Frame=rect });
            return true;
        }, IntPtr.Zero);
        return result;
    }
}
'@
$err = Join-Path $folder 'app-stderr.log'
$app = Start-Process $binary -PassThru -RedirectStandardError $err
try {
    Start-Sleep -Seconds 3
    @([WindowProbe]::List($app.Id)) | ConvertTo-Json -Depth 4 |
        Set-Content (Join-Path $folder 'window-before-relaunch.json')
    $second = Start-Process $binary -PassThru
    if (!$second.WaitForExit(12000)) { throw 'Second instance did not exit' }
    $match = $null
    for ($attempt=0; $attempt -lt 34; $attempt++) {
        $windows = @([WindowProbe]::List($app.Id))
        $match = $windows | Where-Object { $_.Visible -and $_.Caption -eq 'OpenRamble' } | Select-Object -First 1
        if ($match) { break }
        Start-Sleep -Milliseconds 350
    }
    $windows | ConvertTo-Json -Depth 4 | Set-Content (Join-Path $folder 'windows-after-relaunch.json')
    $windows | Select-Object Handle, Caption, ClassName, Visible | Format-Table
    if ($match) { [void][WindowProbe]::SetForegroundWindow([IntPtr]$match.Handle) }
    $screen = [Windows.Forms.Screen]::PrimaryScreen.Bounds
    $bitmap = [Drawing.Bitmap]::new($screen.Width, $screen.Height)
    $graphics = [Drawing.Graphics]::FromImage($bitmap)
    try {
        $graphics.CopyFromScreen($screen.X, $screen.Y, 0, 0, $bitmap.Size)
        $bitmap.Save((Join-Path $folder 'desktop.png'))
    } finally {
        $graphics.Dispose()
        $bitmap.Dispose()
    }
    if (!$match) { if (Test-Path $err) { Get-Content $err }; throw 'No visible Settings window titled OpenRamble' }
    $work = [Windows.Forms.Screen]::FromHandle([IntPtr]$match.Handle).WorkingArea
    $fits = $match.Frame.Left -ge $work.Left -and $match.Frame.Top -ge $work.Top -and
            $match.Frame.Right -le $work.Right -and $match.Frame.Bottom -le $work.Bottom
    [ordered]@{ installerSha256=$sha; visible=$match.Visible; frame=$match.Frame; workArea=$work; fits=$fits } |
        ConvertTo-Json -Depth 4 | Set-Content (Join-Path $folder 'placement.json')
    Write-Host "Visible Settings fits the work area: $fits"
    if (!$fits) { throw 'The visible Settings frame overflows the work area' }
} finally {
    if (!$app.HasExited) { Stop-Process -Id $app.Id -Force }
}
