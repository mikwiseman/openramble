param([Parameter(Mandatory)][string]$Installer)

$ErrorActionPreference = 'Stop'
$folder = Join-Path $env:GITHUB_WORKSPACE 'windows-smartscreen'
New-Item -ItemType Directory -Force -Path $folder | Out-Null
$Installer = (Resolve-Path $Installer).Path
Set-Content -LiteralPath $Installer -Stream Zone.Identifier -Encoding Ascii -Value @("[ZoneTransfer]", "ZoneId=3")
$report = [ordered]@{
    installerSha256 = (Get-FileHash $Installer -Algorithm SHA256).Hash.ToLowerInvariant()
    signature = (Get-AuthenticodeSignature $Installer).Status.ToString()
    zone = @(Get-Content -LiteralPath $Installer -Stream Zone.Identifier | ForEach-Object { $_.ToString() })
    policy = (Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\System' -Name EnableSmartScreen -ErrorAction SilentlyContinue).EnableSmartScreen
    shell = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer' -Name SmartScreenEnabled -ErrorAction SilentlyContinue).SmartScreenEnabled
    warningSeen = $false
    runAnywayAvailable = $false
    setupStarted = $false
}

Add-Type -AssemblyName System.Windows.Forms, System.Drawing, UIAutomationClient, UIAutomationTypes
Add-Type @'
using System.Runtime.InteropServices;
public static class SmartScreenPointer {
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] public static extern void mouse_event(uint flags, uint x, uint y, uint data, System.UIntPtr extra);
    public static void Click(int x, int y) {
        SetCursorPos(x, y);
        mouse_event(2, 0, 0, 0, System.UIntPtr.Zero);
        mouse_event(4, 0, 0, 0, System.UIntPtr.Zero);
    }
}
'@

function Read-Desktop {
    $screen = [Windows.Forms.Screen]::PrimaryScreen.Bounds
    $image = [Drawing.Bitmap]::new($screen.Width, $screen.Height)
    $graphics = [Drawing.Graphics]::FromImage($image)
    try {
        $graphics.CopyFromScreen($screen.X, $screen.Y, 0, 0, $image.Size)
        return $image
    } finally {
        $graphics.Dispose()
    }
}

function Save-Desktop([string]$File) {
    $image = Read-Desktop
    try { $image.Save((Join-Path $folder $File)) } finally { $image.Dispose() }
}

function Test-ObservedPrompt([switch]$Expanded) {
    # The Server 2025 warning can be visible without exposing its controls
    # through UI Automation. Check the recorded dialog geometry before clicking.
    $image = Read-Desktop
    try {
        if ($image.Width -ne 1024 -or $image.Height -ne 768) { return $false }
        $blue = [Drawing.Color]::FromArgb(0, 103, 192).ToArgb()
        $white = [Drawing.Color]::White.ToArgb()
        $visible = $image.GetPixel(512, 384).ToArgb() -eq $blue -and
                   $image.GetPixel(247, 100).ToArgb() -eq $blue -and
                   $image.GetPixel(665, 538).ToArgb() -eq $white
        if ($Expanded) {
            return $visible -and $image.GetPixel(580, 538).ToArgb() -eq $white
        }
        return $visible
    } finally {
        $image.Dispose()
    }
}

function Find-SmartScreenControl([string]$Name) {
    foreach ($process in Get-Process smartscreen -ErrorAction SilentlyContinue) {
        if ($process.MainWindowHandle -eq [IntPtr]::Zero) { continue }
        $root = [Windows.Automation.AutomationElement]::FromHandle($process.MainWindowHandle)
        $filter = [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty, $Name)
        $match = $root.FindFirst([Windows.Automation.TreeScope]::Descendants, $filter)
        if ($match) { return $match }
    }
}

function Invoke-Control($Control) {
    $pattern = $Control.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern)
    $pattern.Invoke()
}

function Find-Setup {
    Get-Process | Where-Object { $_.MainWindowTitle -match 'OpenRamble.*Setup|Setup.*OpenRamble' } |
        Select-Object -First 1
}

try {
    Start-Process explorer.exe -ArgumentList ('"{0}"' -f $Installer)
    $more = $null
    $seen = $false
    for ($attempt = 0; $attempt -lt 35; $attempt++) {
        $more = Find-SmartScreenControl 'More info'
        $seen = $more -or (Test-ObservedPrompt)
        if ($seen -or (Find-Setup)) { break }
        Start-Sleep -Milliseconds 400
    }
    Save-Desktop 'initial.png'
    if ($seen) {
        $report.warningSeen = $true
        if ($more) { Invoke-Control $more } else { [SmartScreenPointer]::Click(298, 224) }
        $run = $null
        $canRun = $false
        for ($attempt = 0; $attempt -lt 20; $attempt++) {
            $run = Find-SmartScreenControl 'Run anyway'
            $canRun = $run -or (Test-ObservedPrompt -Expanded)
            if ($canRun) { break }
            Start-Sleep -Milliseconds 350
        }
        Save-Desktop 'expanded.png'
        if ($canRun) {
            $report.runAnywayAvailable = $true
            if ($run) { Invoke-Control $run } else { [SmartScreenPointer]::Click(601, 550) }
        }
    }
    for ($attempt = 0; $attempt -lt 22; $attempt++) {
        $setup = Find-Setup
        if ($setup) { break }
        Start-Sleep -Milliseconds 350
    }
    $report.setupStarted = [bool]$setup
    if ($setup) {
        $report.setupTitle = $setup.MainWindowTitle
        Save-Desktop 'setup.png'
        [void]$setup.CloseMainWindow()
    }
} catch {
    $report.error = $_.Exception.Message
} finally {
    $report | ConvertTo-Json -Depth 4 | Tee-Object -FilePath (Join-Path $folder 'result.json')
}
