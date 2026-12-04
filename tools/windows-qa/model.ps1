function Get-ModelFiles {
    $modelRoot = Join-Path $env:OPENRAMBLE_SUPPORT_ROOT 'Models'
    if (!(Test-Path $modelRoot)) { return }
    Get-ChildItem $modelRoot -File -Recurse -Force | Select-Object Length,
      @{Name='RelativePath'; Expression={$_.FullName.Substring($modelRoot.Length + 1)}}
}

function Get-ModelControls {
    @(Get-Elements $window | ForEach-Object { $_.Current.Name } |
        Where-Object { $_ } | Select-Object -Unique)
}

function Click-ModelControl([string]$Pattern, [int]$TimeoutSeconds = 12) {
    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
    do {
        $button = Get-Elements $window | Where-Object {
            $_.Current.ControlType -eq [Windows.Automation.ControlType]::Button -and
            !$_.Current.IsOffscreen -and $_.Current.Name -match $Pattern
        } | Select-Object -First 1
        if ($button) {
            Click-Element $button
            return $button.Current.Name
        }
        Start-Sleep -Milliseconds 140
    } while ([DateTime]::UtcNow -lt $deadline)
    return $null
}

function Wait-ForFiles([string]$NamePattern, [int]$TimeoutSeconds) {
    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
    do {
        $files = @(Get-ModelFiles)
        if ($files.RelativePath -match $NamePattern) { return $files }
        Start-Sleep -Milliseconds 120
    } while ([DateTime]::UtcNow -lt $deadline)
    return $files
}

$model = [ordered]@{}
try {
    $model.initialControls = @(Get-ModelControls)
    Save-Screen '03-first-run'
    $model.downloadButton = Click-ModelControl 'continue.*download|^download$'
    if (!$model.downloadButton -and [Windows.Forms.Screen]::PrimaryScreen.Bounds.Width -eq 1024) {
        Click-Point 804 688
        $model.downloadButton = 'Clicked the visible welcome download button.'
    }
    $model.partial = @(Wait-ForFiles '\.staging-' 18)
    $model.progressControls = @(Get-ModelControls)
    Save-Screen '04-downloading'
    $model.cancelButton = Click-ModelControl '^cancel$' 3
    Start-Sleep -Seconds 3
    $model.afterCancel = @(Get-ModelFiles)
    $model.canceledControls = @(Get-ModelControls)
    Save-Screen '05-canceled'

    $model.retryButton = Click-ModelControl '^download$|^try again$' 2
    if (!$model.retryButton) {
        $app.Refresh()
        if (!$app.HasExited) {
            Stop-Process -Id $app.Id
            $app.WaitForExit()
        }
        $app = Start-Process $application -PassThru
        Start-Sleep -Seconds 3
        $second = Start-Process $application -PassThru
        [void]$second.WaitForExit(8000)
        Start-Sleep -Seconds 2
        $window = Get-OpenRambleWindow
        if ($window -ne [IntPtr]::Zero) {
            [void][DesktopInput]::ShowWindowAsync($window, 3)
            Start-Sleep -Milliseconds 350
            $model.retryButton = Click-ModelControl 'continue.*download|^download$' 4
        }
    }
    if ($model.retryButton) {
        $model.installed = @(Wait-ForFiles '\.ready\.json$' 120)
    } else {
        $model.installed = @(Get-ModelFiles)
    }
    $model.completedControls = @(Get-ModelControls)
    Save-Screen '06-finished'
} catch {
    $model.diagnostic = $_.Exception.ToString()
} finally {
    $model | ConvertTo-Json -Depth 4 | Set-Content (Join-Path $evidence 'model.json')
}
