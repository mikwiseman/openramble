param([Parameter(Mandatory)][string]$Installer)
$ErrorActionPreference = 'Stop'
$folder = Join-Path $env:GITHUB_WORKSPACE 'windows-visible-settings'
New-Item -ItemType Directory -Force $folder | Out-Null
Get-CimInstance Win32_OperatingSystem | Select-Object Caption, Version, BuildNumber, OSArchitecture |
    ConvertTo-Json | Set-Content (Join-Path $folder 'os.json')
$destination = 'C:\openramble-visibility-qa'
$env:OPENRAMBLE_SUPPORT_ROOT = Join-Path $env:RUNNER_TEMP 'openramble-visibility-data'
$env:RUST_BACKTRACE = '1'
$sha = (Get-FileHash -Algorithm SHA256 $Installer).Hash.ToLowerInvariant()
Write-Host "Installer SHA-256 $sha"
if ([IO.Path]::GetExtension($Installer) -eq '.msi') {
    $log = Join-Path $folder 'msiexec.log'
    $arguments = '/i "{0}" /qn /norestart /l*vx "{1}"' -f $Installer,$log
    $setup = Start-Process -FilePath "$env:WINDIR\System32\msiexec.exe" -ArgumentList $arguments -Wait -PassThru
    if ($setup.ExitCode -notin 0,3010) { throw "MSI exit $($setup.ExitCode)" }
    $roots = @($env:ProgramFiles, $env:ProgramW6432, ${env:ProgramFiles(x86)}, $env:LOCALAPPDATA) |
        Where-Object { $_ -and (Test-Path $_) } | Select-Object -Unique
    $found = @(foreach ($root in $roots) {
        Get-ChildItem -LiteralPath $root -Filter 'openramble-desktop.exe' -Recurse -Depth 3 -ErrorAction SilentlyContinue
    })
    $installed = @($found | Sort-Object -Property FullName -Unique)
    if ($installed.Count -ne 1) { throw "Expected one installed MSI executable, found $($installed.Count)" }
    $binary = $installed[0].FullName
} else {
    $setup = Start-Process $Installer -ArgumentList '/S', "/D=$destination" -Wait -PassThru
    if ($setup.ExitCode -ne 0) { throw "NSIS exit $($setup.ExitCode)" }
    $binary = Join-Path $destination 'openramble-desktop.exe'
}
$appSha = (Get-FileHash -Algorithm SHA256 $binary).Hash.ToLowerInvariant()
$bytes = [IO.File]::ReadAllBytes($binary)
$peOffset = [BitConverter]::ToInt32($bytes, 0x3c)
$subsystem = [BitConverter]::ToUInt16($bytes, $peOffset + 24 + 68)
[ordered]@{
    installer = Split-Path $Installer -Leaf
    installerSha256 = $sha
    installerExit = $setup.ExitCode
    appPath = $binary
    appSha256 = $appSha
    subsystem = $subsystem
    osArchitecture = [System.Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString()
} | ConvertTo-Json | Set-Content (Join-Path $folder 'install.json')
Write-Host "Installed app SHA-256 $appSha"
if ($subsystem -ne 2) { throw 'The app does not use the Windows GUI subsystem' }
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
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
function Wait-VisibleControl([IntPtr]$Window, [string]$Name) {
    $root = [Windows.Automation.AutomationElement]::FromHandle($Window)
    $condition = [Windows.Automation.PropertyCondition]::new(
        [Windows.Automation.AutomationElement]::NameProperty, $Name
    )
    $deadline = [DateTime]::UtcNow.AddSeconds(12)
    do {
        $element = $root.FindFirst([Windows.Automation.TreeScope]::Descendants, $condition)
        if ($element -and !$element.Current.IsOffscreen) { return $element }
        Start-Sleep -Milliseconds 200
    } while ([DateTime]::UtcNow -lt $deadline)
    throw "Could not find the visible OpenRamble control '$Name'."
}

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
    if (!$match) { if (Test-Path $err) { Get-Content $err }; throw 'No visible OpenRamble window' }
    $handle = [IntPtr]$match.Handle
    [void][WindowProbe]::SetForegroundWindow($handle)
    $skip = Wait-VisibleControl $handle 'skip to settings'
    $invoked = $skip.Current.Name
    $invoke = $skip.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern)
    $invoke.Invoke()
    $settings = Wait-VisibleControl $handle 'settings'
    $dictating = Wait-VisibleControl $handle 'dictating'
    [ordered]@{
        invoked = $invoked
        settings = $settings.Current.Name
        dictating = $dictating.Current.Name
    } | ConvertTo-Json | Set-Content (Join-Path $folder 'settings.json')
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
