param([Parameter(Mandatory)][string]$Installer)

$ErrorActionPreference = 'Stop'
$folder = Join-Path $env:GITHUB_WORKSPACE 'windows-smartscreen'
New-Item -ItemType Directory -Force -Path $folder | Out-Null
$Installer = (Resolve-Path $Installer).Path
Set-Content -LiteralPath $Installer -Stream Zone.Identifier -Encoding Ascii -Value @("[ZoneTransfer]", "ZoneId=3")
$report = [ordered]@{
    installerSha256 = (Get-FileHash $Installer -Algorithm SHA256).Hash.ToLowerInvariant()
    signature = (Get-AuthenticodeSignature $Installer).Status.ToString()
    zone = @(Get-Content -LiteralPath $Installer -Stream Zone.Identifier)
    policy = (Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\System' -Name EnableSmartScreen -ErrorAction SilentlyContinue).EnableSmartScreen
    shell = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer' -Name SmartScreenEnabled -ErrorAction SilentlyContinue).SmartScreenEnabled
    warningSeen = $false
    runAnywayAvailable = $false
    setupStarted = $false
}

Add-Type -AssemblyName System.Windows.Forms, System.Drawing, UIAutomationClient, UIAutomationTypes

function Save-Desktop([string]$File) {
    $screen = [Windows.Forms.Screen]::PrimaryScreen.Bounds
    $image = [Drawing.Bitmap]::new($screen.Width, $screen.Height)
    $graphics = [Drawing.Graphics]::FromImage($image)
    try {
        $graphics.CopyFromScreen($screen.X, $screen.Y, 0, 0, $image.Size)
        $image.Save((Join-Path $folder $File))
    } finally {
        $graphics.Dispose()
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
    for ($attempt = 0; $attempt -lt 35; $attempt++) {
        $more = Find-SmartScreenControl 'More info'
        if ($more -or (Find-Setup)) { break }
        Start-Sleep -Milliseconds 400
    }
    Save-Desktop 'initial.png'
    if ($more) {
        $report.warningSeen = $true
        Invoke-Control $more
        $run = $null
        for ($attempt = 0; $attempt -lt 20; $attempt++) {
            $run = Find-SmartScreenControl 'Run anyway'
            if ($run) { break }
            Start-Sleep -Milliseconds 350
        }
        Save-Desktop 'expanded.png'
        if ($run) {
            $report.runAnywayAvailable = $true
            Invoke-Control $run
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
