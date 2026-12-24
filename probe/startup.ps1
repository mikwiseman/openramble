# Probe, not to be merged: a package that starts with the computer. Run inside the package.
param([string]$Out)
try {
    Add-Type -AssemblyName System.Runtime.WindowsRuntime
    [void][Windows.ApplicationModel.StartupTask, Windows.ApplicationModel, ContentType = WindowsRuntime]
    [void][Windows.ApplicationModel.StartupTaskState, Windows.ApplicationModel, ContentType = WindowsRuntime]
    $wait = [WindowsRuntimeSystemExtensions].GetMethods() | Where-Object { $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' } | Select-Object -First 1
    function Get-It($deed, $kind) { $task = $wait.MakeGenericMethod($kind).Invoke($null, @($deed)); [void]$task.Wait(8000); $task.Result }
    $task = Get-It ([Windows.ApplicationModel.StartupTask]::GetAsync('Ramble')) ([Windows.ApplicationModel.StartupTask])
    "before: $($task.State)" | Out-File $Out
    "asked: $(Get-It ($task.RequestEnableAsync()) ([Windows.ApplicationModel.StartupTaskState]))" | Out-File $Out -Append
    $task = Get-It ([Windows.ApplicationModel.StartupTask]::GetAsync('Ramble')) ([Windows.ApplicationModel.StartupTask])
    "after: $($task.State)" | Out-File $Out -Append
} catch { "FAULT $_" | Out-File $Out -Append }
