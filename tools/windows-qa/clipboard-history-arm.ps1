$ErrorActionPreference = 'Stop'
$evidence = Join-Path $pwd 'windows-clipboard-history'
$crate = Join-Path $env:RUNNER_TEMP 'openramble-clipboard-native'
$settings = 'HKCU:\Software\Microsoft\Clipboard'
$settingName = 'EnableClipboardHistory'
$policy = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\System'
$policyName = 'AllowClipboardHistory'
$originalPolicy = Get-ItemProperty -Path $policy -Name $policyName -ErrorAction SilentlyContinue
$normal = 'OpenRamble QA ordinary copy 4dafe4'
$excluded = 'OpenRamble QA transient dictation 3e42f4'
New-Item -ItemType Directory -Path $evidence, "$crate\src" -Force | Out-Null
$result = [ordered]@{
    os = Get-CimInstance Win32_OperatingSystem | Select-Object Caption,Version,OSArchitecture
    session = [Diagnostics.Process]::GetCurrentProcess().SessionId
}
$originalSetting = Get-ItemProperty -Path $settings -Name $settingName -ErrorAction SilentlyContinue
Add-Type -AssemblyName System.Windows.Forms,System.Runtime.WindowsRuntime

function Read-WinRT($Operation, [Type]$Type) {
    $asTask = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
        $_.Name -eq 'AsTask' -and $_.IsGenericMethodDefinition -and
        $_.GetParameters().Length -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'
    } | Select-Object -First 1
    $task = $asTask.MakeGenericMethod($Type).Invoke($null, @($Operation))
    if (!$task.Wait(8000)) { throw 'Windows clipboard history timed out.' }
    $task.Result
}
try {
    $source = Get-Content 'candidate-source/apps/desktop/src-tauri/src/adapters/inject.rs' -Raw
    $start = $source.IndexOf('pub fn write_excluded_from_history(')
    $last = $source.IndexOf('#[derive(Debug)]', $start)
    if ($start -lt 0 -or $last -le $start) { throw 'Cannot locate the application clipboard writer.' }
    @"
#[derive(Debug)]
pub enum InjectError { Clipboard(String) }

$($source.Substring($start, $last - $start))

fn main() {
    write_excluded_from_history("$excluded").expect("could not write app clipboard formats");
}
"@ | Set-Content -Path "$crate\src\main.rs" -Encoding UTF8
    @'
[package]
name = "openramble-clipboard-native"
version = "0.1.0"
edition = "2021"

[dependencies]
clipboard-win = { path = "vendor/clipboard-win-5.4.1" }
'@ | Set-Content -Path "$crate\Cargo.toml" -Encoding ASCII
    $vendor = Join-Path $crate 'vendor'
    New-Item -ItemType Directory $vendor -Force | Out-Null
    $archive = Join-Path $vendor 'clipboard-win-5.4.1.crate'
    Invoke-WebRequest -UseBasicParsing 'https://static.crates.io/crates/clipboard-win/clipboard-win-5.4.1.crate' -OutFile $archive
    if ((Get-FileHash -Algorithm SHA256 $archive).Hash -ne 'BDE03770D3DF201D4FB868F2C9C59E66A3E4E2BD06692A0FE701E7103C7E84D4') {
        throw 'The clipboard driver failed the release Cargo.lock checksum.'
    }
    tar.exe -xzf $archive -C $vendor
    if ($LASTEXITCODE -ne 0) { throw 'The clipboard dependency failed to extract.' }
    cargo build --manifest-path "$crate\Cargo.toml"
    if ($LASTEXITCODE -ne 0) { throw 'The app clipboard writer failed to compile.' }

    $clipboard = [Windows.ApplicationModel.DataTransfer.Clipboard,Windows.ApplicationModel.DataTransfer,ContentType=WindowsRuntime]
    $historyType = [Windows.ApplicationModel.DataTransfer.ClipboardHistoryItemsResult,Windows.ApplicationModel.DataTransfer,ContentType=WindowsRuntime]
    $result.historyInitiallyEnabled = $clipboard::IsHistoryEnabled()
    New-Item -Path $settings -Force | Out-Null
    New-ItemProperty -Path $settings -Name $settingName -Value 1 -PropertyType DWord -Force | Out-Null
    $result.initialHistoryPolicy = if ($originalPolicy) { $originalPolicy.$policyName } else { $null }
    New-Item -Path $policy -Force | Out-Null
    New-ItemProperty -Path $policy -Name $policyName -Value 1 -PropertyType DWord -Force | Out-Null
    $services = @(Get-Service 'cbdhsvc*' -ErrorAction SilentlyContinue)
    foreach ($service in $services) {
        if ($service.Name -notmatch '^cbdhsvc_') { continue }
        try {
            if ($service.Status -eq 'Stopped') {
                Start-Service $service.Name
            } else {
                Restart-Service $service.Name -Force
            }
            $result.historyServiceRefreshed = $true
        } catch {
            $result.historyServiceError = $_.Exception.Message
        }
    }
    $result.services = @(Get-Service 'cbdhsvc*' -ErrorAction SilentlyContinue |
        Select-Object Name, Status)
    Start-Sleep -Seconds 2
    $result.historyEnabled = $clipboard::IsHistoryEnabled()
    $result.roamingEnabled = $clipboard::IsRoamingEnabled()
    [Windows.Forms.Clipboard]::SetText($normal)
    Start-Sleep -Seconds 2
    & "$crate\target\debug\openramble-clipboard-native.exe"
    if ($LASTEXITCODE -ne 0) { throw 'The application clipboard writer failed.' }
    $result.excludedIsCurrentClipboard = [Windows.Forms.Clipboard]::GetText() -ceq $excluded
    Start-Sleep -Seconds 2
    $history = Read-WinRT ($clipboard::GetHistoryItemsAsync()) $historyType
    $result.status = $history.Status.ToString()
    $result.controlInHistory = $false
    $result.excludedInHistory = $false
    foreach ($item in $history.Items) {
        if (!$item.Content.Contains('Text')) { continue }
        $value = Read-WinRT ($item.Content.GetTextAsync()) ([string])
        if ($value -ceq $normal) { $result.controlInHistory = $true }
        if ($value -ceq $excluded) { $result.excludedInHistory = $true }
    }
    $result.pass = $result.excludedIsCurrentClipboard -and $result.controlInHistory -and !$result.excludedInHistory
} catch {
    $result.error = $_.Exception.ToString()
} finally {
    if ($originalPolicy) {
        Set-ItemProperty -Path $policy -Name $policyName -Value $originalPolicy.$policyName
    } else {
        Remove-ItemProperty -Path $policy -Name $policyName -ErrorAction SilentlyContinue
    }
    if ($originalSetting) {
        Set-ItemProperty -Path $settings -Name $settingName -Value $originalSetting.$settingName
    } else {
        Remove-ItemProperty -Path $settings -Name $settingName -ErrorAction SilentlyContinue
    }
    $result | ConvertTo-Json -Depth 6 | Set-Content (Join-Path $evidence 'result.json')
    $result | ConvertTo-Json -Depth 6 | Write-Host
}
if (!$result.pass) { exit 1 }
