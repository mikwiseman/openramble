$ErrorActionPreference = 'Stop'
$evidence = Join-Path $env:GITHUB_WORKSPACE 'windows-desktop-evidence'
New-Item -ItemType Directory -Force $evidence | Out-Null
$env:OPENRAMBLE_SUPPORT_ROOT = Join-Path $env:RUNNER_TEMP 'openramble-support'
$env:WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS = '--remote-debugging-port=9222 --remote-debugging-address=127.0.0.1'
$env:OPENRAMBLE_QA_EVIDENCE = $evidence
$destination = 'C:\openramble-native-qa'
$installer = Join-Path $env:RUNNER_TEMP 'OpenRamble_0.52.0_x64-setup.exe'

Get-CimInstance Win32_OperatingSystem |
    Select-Object Caption, Version, BuildNumber, OSArchitecture |
    ConvertTo-Json | Set-Content (Join-Path $evidence 'os.json')
Get-PnpDevice -PresentOnly -Class AudioEndpoint -ErrorAction SilentlyContinue |
    Select-Object Status, FriendlyName |
    ConvertTo-Json | Set-Content (Join-Path $evidence 'audio-devices.json')
Get-Service Audiosrv, AudioEndpointBuilder, 'cbdhsvc*' |
    Select-Object Name, Status, StartType |
    ConvertTo-Json | Set-Content (Join-Path $evidence 'services.json')

$url = 'https://github.com/mikwiseman/openramble/releases/download/desktop-v0.52.0/OpenRamble_0.52.0_x64-setup.exe'
curl.exe --fail --silent --show-error --location $url --output $installer
if ($LASTEXITCODE -ne 0) { throw 'Published installer download failed.' }
$hash = (Get-FileHash $installer -Algorithm SHA256).Hash.ToLowerInvariant()
if ($hash -ne '20a197031f0ac3db216561d63638485e7a0723fce5b42ef2cdbd6049b2c39e7e') {
    throw "Unexpected installer digest $hash"
}
$installerSignature = (Get-AuthenticodeSignature $installer).Status.ToString()
$setup = Start-Process $installer -ArgumentList '/S', "/D=$destination" -Wait -PassThru
if ($setup.ExitCode -ne 0) { throw "Installer exited with $($setup.ExitCode)." }
$application = Join-Path $destination 'openramble-desktop.exe'
$binary = [IO.File]::ReadAllBytes($application)
$header = [BitConverter]::ToInt32($binary, 0x3c)
$subsystem = [BitConverter]::ToUInt16($binary, $header + 24 + 68)
$install = [ordered]@{ hash = $hash; signature = $installerSignature; subsystem = $subsystem }

Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class DesktopInput {
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern IntPtr FindWindow(string cls, string name);
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] public static extern void mouse_event(uint flags, uint x, uint y, uint data, UIntPtr extra);
}
'@

function Save-Screen([string]$Name) {
    $screen = [Windows.Forms.Screen]::PrimaryScreen.Bounds
    $bitmap = [Drawing.Bitmap]::new($screen.Width, $screen.Height)
    $graphics = [Drawing.Graphics]::FromImage($bitmap)
    try {
        $graphics.CopyFromScreen($screen.X, $screen.Y, 0, 0, $bitmap.Size)
        $bitmap.Save((Join-Path $evidence "$Name.png"))
    } finally {
        $graphics.Dispose()
        $bitmap.Dispose()
    }
}

function Get-Elements([IntPtr]$Window) {
    if ($Window -eq [IntPtr]::Zero) { return }
    $root = [Windows.Automation.AutomationElement]::FromHandle($Window)
    $root.FindAll([Windows.Automation.TreeScope]::Descendants, [Windows.Automation.Condition]::TrueCondition)
}

function Click-Element($Element) {
    $p = $Element.Current.BoundingRectangle
    if ($p.IsEmpty) { throw 'UI element has no visible bounds.' }
    [void][DesktopInput]::SetCursorPos([int]($p.X + $p.Width / 2), [int]($p.Y + $p.Height / 2))
    [DesktopInput]::mouse_event(2, 0, 0, 0, [UIntPtr]::Zero)
    [DesktopInput]::mouse_event(4, 0, 0, 0, [UIntPtr]::Zero)
}

$app = Start-Process $application -PassThru
try {
    Start-Sleep -Seconds 3
    $app.Refresh()
    $install.launch = !$app.HasExited
    $install.console = $app.MainWindowTitle -match 'cmd\.exe|openramble-desktop\.exe'
    $install.trayMenu = $false
    try {
        $taskbar = [DesktopInput]::FindWindow('Shell_TrayWnd', $null)
        $elements = @(Get-Elements $taskbar)
        $icon = $elements | Where-Object { $_.Current.Name -match '^OpenRamble' } | Select-Object -First 1
        $hidden = $elements | Where-Object { $_.Current.Name -match 'show hidden icons|notification chevron' } | Select-Object -First 1
        if (!$icon -and $hidden) {
            Click-Element $hidden
            Start-Sleep -Milliseconds 350
            foreach ($class in 'NotifyIconOverflowWindow', 'TopLevelWindowForOverflowXamlIsland') {
                $overflow = [DesktopInput]::FindWindow($class, $null)
                $elements += @(Get-Elements $overflow)
            }
            $icon = $elements | Where-Object { $_.Current.Name -match '^OpenRamble' } | Select-Object -First 1
        }
        $elements | ForEach-Object { $_.Current.Name } | Where-Object { $_ } |
            Sort-Object -Unique | Set-Content (Join-Path $evidence 'taskbar.txt')
        if ($icon) {
            $install.trayIcon = $icon.Current.Name
            Click-Element $icon
            Start-Sleep -Milliseconds 300
            Save-Screen '01-tray-menu'
            $menu = [DesktopInput]::FindWindow('#32768', $null)
            $menuItems = @(Get-Elements $menu)
            $settings = $menuItems | Where-Object { $_.Current.Name -eq 'Settings' } | Select-Object -First 1
            $quit = $menuItems | Where-Object { $_.Current.Name -eq 'Quit OpenRamble' } | Select-Object -First 1
            $install.trayMenu = [bool]($settings -and $quit)
            if ($settings) { Click-Element $settings }
        }
    } catch {
        $install.trayDiagnostic = $_.Exception.Message
    }

    $app.Refresh()
    if ($app.MainWindowHandle -eq [IntPtr]::Zero) {
        [Windows.Forms.SendKeys]::SendWait('{ESC}')
        $second = Start-Process $application -PassThru
        if (!$second.WaitForExit(8000) -or $second.ExitCode -ne 0) { throw 'Second launch failed.' }
    }
    Start-Sleep -Seconds 2
    $app.Refresh()
    $install.settings = $app.MainWindowHandle -ne [IntPtr]::Zero
    Save-Screen '02-settings'
    node "$PSScriptRoot/model.mjs"
    $install.modelChecksExit = $LASTEXITCODE
    $app.Refresh()
    $install.closeRequested = $app.CloseMainWindow()
    Start-Sleep -Seconds 1
    $app.Refresh()
    $install.aliveAfterClose = !$app.HasExited
    $install.settingsHidden = $app.MainWindowHandle -eq [IntPtr]::Zero
    Save-Screen '07-settings-closed'
} finally {
    $install | ConvertTo-Json | Set-Content (Join-Path $evidence 'install.json')
    if (!$app.HasExited) { Stop-Process -Id $app.Id -Force }
}
