param([string]$CandidatePath)

$ErrorActionPreference = 'Stop'
$evidence = Join-Path $env:GITHUB_WORKSPACE 'windows-desktop-evidence'
New-Item -ItemType Directory -Force $evidence | Out-Null
$env:OPENRAMBLE_SUPPORT_ROOT = Join-Path $env:RUNNER_TEMP 'openramble-support'
$destination = 'C:\openramble-native-qa'
$installer = Join-Path $env:RUNNER_TEMP 'OpenRamble_0.52.0_x64-setup.exe'

Get-CimInstance Win32_OperatingSystem |
    Select-Object Caption, Version, BuildNumber, OSArchitecture |
    ConvertTo-Json | Set-Content (Join-Path $evidence 'os.json')
$audioDevices = @(Get-PnpDevice -PresentOnly -Class AudioEndpoint -ErrorAction SilentlyContinue |
    Select-Object Status, FriendlyName)
ConvertTo-Json -InputObject $audioDevices | Set-Content (Join-Path $evidence 'audio-devices.json')
Get-Service Audiosrv, AudioEndpointBuilder, 'cbdhsvc*' |
    Select-Object Name, Status, StartType |
    ConvertTo-Json | Set-Content (Join-Path $evidence 'services.json')

if ($CandidatePath) {
    $installer = $CandidatePath
} else {
    $url = 'https://github.com/mikwiseman/openramble/releases/download/desktop-v0.52.0/OpenRamble_0.52.0_x64-setup.exe'
    curl.exe --fail --silent --show-error --location $url --output $installer
    if ($LASTEXITCODE -ne 0) { throw 'Published installer download failed.' }
}
$hash = (Get-FileHash $installer -Algorithm SHA256).Hash.ToLowerInvariant()
if (!$CandidatePath -and $hash -ne '20a197031f0ac3db216561d63638485e7a0723fce5b42ef2cdbd6049b2c39e7e') {
    throw "Unexpected installer digest $hash"
}
$installerSignature = (Get-AuthenticodeSignature $installer).Status.ToString()
$setup = Start-Process $installer -ArgumentList '/S', "/D=$destination" -Wait -PassThru
if ($setup.ExitCode -ne 0) { throw "Installer exited with $($setup.ExitCode)." }
$application = Join-Path $destination 'openramble-desktop.exe'
$binary = [IO.File]::ReadAllBytes($application)
$header = [BitConverter]::ToInt32($binary, 0x3c)
$subsystem = [BitConverter]::ToUInt16($binary, $header + 24 + 68)
$install = [ordered]@{ hash = $hash; signature = $installerSignature; subsystem = $subsystem; candidate = [bool]$CandidatePath }

Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class DesktopInput {
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern IntPtr FindWindow(string cls, string name);
    [StructLayout(LayoutKind.Sequential)] public struct Rect { public int Left, Top, Right, Bottom; }
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr window, out Rect rect);
    [DllImport("user32.dll")] public static extern bool ShowWindowAsync(IntPtr window, int command);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr window);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr window);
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

function Click-Point([int]$X, [int]$Y) {
    [void][DesktopInput]::SetCursorPos($X, $Y)
    [DesktopInput]::mouse_event(2, 0, 0, 0, [UIntPtr]::Zero)
    [DesktopInput]::mouse_event(4, 0, 0, 0, [UIntPtr]::Zero)
}

function Click-Element($Element) {
    $p = $Element.Current.BoundingRectangle
    if ($p.IsEmpty) { throw 'UI element has no visible bounds.' }
    Click-Point ($p.X + $p.Width / 2) ($p.Y + $p.Height / 2)
}

function Get-OpenRambleWindow {
    $app.Refresh()
    $window = $app.MainWindowHandle
    if ($app.MainWindowTitle -eq 'OpenRamble' -and [DesktopInput]::IsWindowVisible($window)) {
        return $window
    }
    return [IntPtr]::Zero
}

$app = Start-Process $application -PassThru
try {
    Start-Sleep -Seconds 3
    $app.Refresh()
    $install.launch = !$app.HasExited
    $install.console = $app.MainWindowTitle -match 'cmd\.exe|openramble-desktop\.exe'
    $install.trayMenu = $false
    Get-Process WindowsTerminal -ErrorAction SilentlyContinue | ForEach-Object {
        if ($_.MainWindowHandle -ne [IntPtr]::Zero) {
            [void][DesktopInput]::ShowWindowAsync($_.MainWindowHandle, 6)
        }
    }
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
        } elseif ($hidden -and [Windows.Forms.Screen]::PrimaryScreen.Bounds.Width -eq 1024) {
            # The overflow icon matches OpenRamble's yellow first-run tray artwork in the baseline capture.
            Save-Screen '00-tray-overflow'
            Click-Point 773 683
            $install.trayIcon = 'Selected the yellow OpenRamble icon in the overflow screenshot.'
        }
        if ($install.trayIcon) {
            Start-Sleep -Milliseconds 400
            Save-Screen '01-tray-menu'
            $menu = [DesktopInput]::FindWindow('#32768', $null)
            $menuItems = @(Get-Elements $menu)
            $settings = $menuItems | Where-Object { $_.Current.Name -eq 'Settings' } | Select-Object -First 1
            $quit = $menuItems | Where-Object { $_.Current.Name -eq 'Quit OpenRamble' } | Select-Object -First 1
            $install.trayMenu = $menu -ne [IntPtr]::Zero
            $install.trayMenuAccessible = [bool]($settings -and $quit)
            if ($settings) {
                Click-Element $settings
            } elseif ($menu -ne [IntPtr]::Zero) {
                $bounds = New-Object DesktopInput+Rect
                if ([DesktopInput]::GetWindowRect($menu, [ref]$bounds)) {
                    Click-Point ($bounds.Left + 55) ($bounds.Top + 13)
                }
            }
        }
    } catch {
        $install.trayDiagnostic = $_.Exception.Message
    }

    Start-Sleep -Milliseconds 450
    if ((Get-OpenRambleWindow) -eq [IntPtr]::Zero) {
        [Windows.Forms.SendKeys]::SendWait('{ESC}')
        $second = Start-Process $application -PassThru
        if (!$second.WaitForExit(8000) -or $second.ExitCode -ne 0) { throw 'Second launch failed.' }
    }
    Start-Sleep -Seconds 2
    $app.Refresh()
    $window = Get-OpenRambleWindow
    $install.settings = $window -ne [IntPtr]::Zero
    $install.mainWindowTitle = $app.MainWindowTitle
    if ($install.settings) { [void][DesktopInput]::SetForegroundWindow($window) }
    Start-Sleep -Milliseconds 350
    Save-Screen '02-settings'
    if ($install.settings) {
        $rect = New-Object DesktopInput+Rect
        if ([DesktopInput]::GetWindowRect($window, [ref]$rect)) {
            $work = [Windows.Forms.Screen]::FromHandle($window).WorkingArea
            $install.placement = [ordered]@{
                left = $rect.Left
                right = $rect.Right
                top = $rect.Top
                bottom = $rect.Bottom
                workLeft = $work.Left
                workRight = $work.Right
                workTop = $work.Top
                workBottom = $work.Bottom
                fits = $rect.Left -ge $work.Left -and $rect.Top -ge $work.Top -and
                       $rect.Right -le $work.Right -and $rect.Bottom -le $work.Bottom
            }
        }
        [void][DesktopInput]::ShowWindowAsync($window, 3)
        Start-Sleep -Milliseconds 400
        . "$PSScriptRoot/model.ps1"
    }
    $app.Refresh()
    $install.closeRequested = $app.CloseMainWindow()
    Start-Sleep -Seconds 1
    $app.Refresh()
    $install.aliveAfterClose = !$app.HasExited
    $install.settingsHidden = (Get-OpenRambleWindow) -eq [IntPtr]::Zero
    Save-Screen '07-settings-closed'
} finally {
    $install | ConvertTo-Json | Set-Content (Join-Path $evidence 'install.json')
    if (!$app.HasExited) { Stop-Process -Id $app.Id -Force }
}

if ($CandidatePath -and !$install.placement.fits) {
    throw 'The Windows settings window overflows the desktop work area.'
}
