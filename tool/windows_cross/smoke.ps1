# Run on a disposable, elevated GitHub-hosted Windows runner.
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string] $InstallerPath,
    [string] $ReportPath,
    [ValidateRange(15, 240)]
    [int] $StartupTimeoutSeconds = 90
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Start-CapturedProcess([string] $File, [string[]] $Arguments = @(), [switch] $App) {
    $startInfo = [System.Diagnostics.ProcessStartInfo]::new($File)
    $startInfo.WorkingDirectory = [IO.Path]::GetDirectoryName($File)
    $startInfo.UseShellExecute = $false
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    foreach ($argument in $Arguments) {
        $startInfo.ArgumentList.Add($argument)
    }
    if ($App) {
        $startInfo.Environment['FLCLASH_ACCEPT_DISCLAIMER'] = '1'
    }
    $process = [System.Diagnostics.Process]::Start($startInfo)
    return [pscustomobject]@{
        Process = $process
        Output = $process.StandardOutput.ReadToEndAsync()
        ErrorOutput = $process.StandardError.ReadToEndAsync()
    }
}

function Stop-CapturedProcess($Capture) {
    if ($null -ne $Capture -and !$Capture.Process.HasExited) {
        $Capture.Process.Kill($true)
        if (!$Capture.Process.WaitForExit(10000)) {
            throw 'The process did not terminate.'
        }
    }
}

function Get-ApplicationProcesses {
    Get-CimInstance Win32_Process -Filter "Name = 'FlClash.exe' OR Name = 'FlClashCore.exe' OR Name = 'FlClashHelperService.exe'"
}

function Test-HelperService {
    return $null -ne (Get-CimInstance Win32_Service -Filter "Name = 'FlClashHelperService'")
}

function Get-ProxyState {
    # Compare the LAN connection settings as well as the legacy values.
    $root = 'Software\Microsoft\Windows\CurrentVersion\Internet Settings'
    $locations = [ordered]@{
        $root = @('ProxyEnable', 'ProxyServer', 'ProxyOverride', 'AutoConfigURL')
        "$root\Connections" = @('DefaultConnectionSettings', 'SavedLegacySettings')
    }
    $values = [ordered]@{}
    foreach ($path in $locations.Keys) {
        $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($path)
        try {
            foreach ($name in $locations[$path]) {
                $values[$name] = $null
                if ($null -ne $key) {
                    $values[$name] = $key.GetValue($name, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
                }
            }
        } finally {
            if ($null -ne $key) {
                $key.Dispose()
            }
        }
    }
    return $values
}

function Get-ErrorDetails([System.Management.Automation.ErrorRecord] $ErrorRecord) {
    $errorId = $ErrorRecord.FullyQualifiedErrorId
    return [ordered]@{
        line = $ErrorRecord.InvocationInfo.ScriptLineNumber
        errorId = if ($errorId -cmatch '^[A-Za-z0-9_.:-]+(?:,[A-Za-z0-9_.:-]+)*$' -and $errorId.Length -le 160) { $errorId } else { $null }
        category = $ErrorRecord.CategoryInfo.Category.ToString()
        exceptionType = $ErrorRecord.Exception.GetType().Name
    }
}

function Get-AdapterIds {
    Get-NetAdapter -IncludeHidden | Select-Object -ExpandProperty InterfaceGuid | Sort-Object
}

function Test-SocksGreeting([int] $Port) {
    $client = [Net.Sockets.TcpClient]::new()
    try {
        if (!$client.ConnectAsync([Net.IPAddress]::Loopback, $Port).Wait(500)) {
            return $false
        }
        $stream = $client.GetStream()
        $stream.ReadTimeout = 1000
        # SOCKS5 method negotiation only. No CONNECT or destination is sent.
        [byte[]] $greeting = 5, 1, 0
        $stream.Write($greeting, 0, $greeting.Length)
        return ($stream.ReadByte() -eq 5 -and $stream.ReadByte() -eq 0)
    } catch [System.Management.Automation.MethodInvocationException] {
        return $false
    } finally {
        $client.Dispose()
    }
}

$report = [ordered]@{
    passed = $false
    stage = 'preflight'
    failure = $null
    failureDetails = $null
    installerSha256 = $null
    installerSignature = $null
    installerExitCode = $null
    runnerVersion = $null
    runnerSignature = $null
    coreSha256 = $null
    coreManifestMatches = $false
    processesBefore = @()
    processesRunning = @()
    processesAfter = @()
    windowVisible = $false
    loadedModules = @()
    aotFilePresent = $false
    socks5Greeting = $false
    coreOwnsListener = $false
    survivedSeconds = 0
    proxySettingsUnchanged = $null
    networkAdaptersUnchanged = $null
    uninstallExitCode = $null
    cleanupPassed = $false
    cleanupErrors = @()
    diagnostics = @()
}
$tempRoot = $null
$installDir = $null
$roamingData = $null
$localData = $null
$installer = $null
$app = $null
$uninstaller = $null
$proxyBefore = $null
$adaptersBefore = $null

try {
    if (!$IsWindows -or $env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted') {
        throw [InvalidOperationException]::new('hosted-windows-required')
    }
    $principal = [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
    if (!$principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw [InvalidOperationException]::new('runner-must-be-elevated')
    }
    $existing = @(Get-ApplicationProcesses)
    $report.processesBefore = @($existing | Select-Object -ExpandProperty Name)
    $dataSuffix = 'com.follow\clash'
    $roamingPath = Join-Path ([Environment]::GetFolderPath('ApplicationData')) $dataSuffix
    $localPath = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) $dataSuffix
    if ($existing.Count -or (Test-Path -LiteralPath $roamingPath) -or (Test-Path -LiteralPath $localPath) -or
        (Test-HelperService)) {
        throw [InvalidOperationException]::new('existing-installation-or-user-data')
    }

    $proxyState = Get-ProxyState
    $flags = $proxyState['DefaultConnectionSettings']
    if ($proxyState['ProxyEnable'] -or $proxyState['AutoConfigURL'] -or ($null -ne $flags -and $flags.Length -ge 12 -and
        ([BitConverter]::ToUInt32($flags, 8) -band 6))) {
        throw [InvalidOperationException]::new('existing-system-proxy')
    }
    $proxyBefore = $proxyState | ConvertTo-Json -Compress
    $adaptersBefore = @(Get-AdapterIds) -join '|'
    $installerFile = (Get-Item -LiteralPath $InstallerPath).FullName
    $report.installerSha256 = (Get-FileHash -LiteralPath $installerFile -Algorithm SHA256).Hash.ToLowerInvariant()
    $report.installerSignature = (Get-AuthenticodeSignature -LiteralPath $installerFile).Status.ToString()

    $tempRoot = [IO.Directory]::CreateDirectory((Join-Path $env:RUNNER_TEMP "flclash-smoke-$([guid]::NewGuid())")).FullName
    $installDir = Join-Path $tempRoot 'program'
    $report.stage = 'install'
    $silentArgs = @('/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART')
    $installer = Start-CapturedProcess $installerFile ($silentArgs + "/DIR=$installDir")
    if (!$installer.Process.WaitForExit(180000)) {
        throw [InvalidOperationException]::new('installer-timeout')
    }
    $report.installerExitCode = $installer.Process.ExitCode
    if ($report.installerExitCode -ne 0) {
        throw [InvalidOperationException]::new('installer-failed')
    }

    $report.stage = 'inventory'
    $runnerFile = Join-Path $installDir 'FlClash.exe'
    $coreFile = Join-Path $installDir 'FlClashCore.exe'
    $manifest = Get-Content -Raw -LiteralPath (Join-Path $installDir 'manifest.json') | ConvertFrom-Json
    $report.coreSha256 = (Get-FileHash -LiteralPath $coreFile -Algorithm SHA256).Hash.ToLowerInvariant()
    $report.coreManifestMatches = $manifest.coreSha256 -ceq $report.coreSha256
    if (!$report.coreManifestMatches) {
        throw [InvalidOperationException]::new('core-manifest-mismatch')
    }
    $report.runnerSignature = (Get-AuthenticodeSignature -LiteralPath $runnerFile).Status.ToString()
    $runnerVersion = [Diagnostics.FileVersionInfo]::GetVersionInfo($runnerFile).ProductVersion
    if ($runnerVersion -match '^\d+\.\d+\.\d+(?:-[a-zA-Z0-9.-]+)?(?:\+[0-9]+)?$') {
        $report.runnerVersion = $runnerVersion
    }
    $aotFile = Get-Item -LiteralPath (Join-Path $installDir 'data\app.so')
    $report.aotFilePresent = !$aotFile.PSIsContainer -and $aotFile.Length -gt 0
    if (!$report.aotFilePresent) {
        throw [InvalidOperationException]::new('missing-aot-snapshot')
    }

    $report.stage = 'launch'
    $reservation = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
    $reservation.Start()
    try {
        $port = $reservation.LocalEndpoint.Port
    } finally {
        $reservation.Stop()
    }
    # The release builds SAFE_MODE into Dart. The installed application gets
    # an empty account/profile state and only starts a local test listener.
    $config = @{
        appSettingProps = @{ autoRun = $true; autoLaunch = $false; autoCheckUpdate = $false }
        networkProps = @{ systemProxy = $false }
        patchClashConfig = @{
            'allow-lan' = $false
            'mixed-port' = $port
            'geo-auto-update' = $false
            tun = @{ enable = $false }
        }
    }
    $roamingData = [IO.Directory]::CreateDirectory($roamingPath).FullName
    $localData = $localPath
    @{
        'flutter.config' = ($config | ConvertTo-Json -Depth 6 -Compress)
    } | ConvertTo-Json -Compress | Set-Content -LiteralPath (Join-Path $roamingData 'shared_preferences.json') -Encoding utf8NoBOM
    $app = Start-CapturedProcess $runnerFile -App

    $report.stage = 'startup'
    $clock = [Diagnostics.Stopwatch]::StartNew()
    do {
        $app.Process.Refresh()
        if ($app.Process.HasExited) {
            $report.diagnostics += "runner-exit-code:$($app.Process.ExitCode)"
            throw [InvalidOperationException]::new('runner-exited')
        }
        $report.windowVisible = $app.Process.MainWindowHandle -ne [IntPtr]::Zero
        $report.socks5Greeting = Test-SocksGreeting $port
        if ($report.windowVisible -and $report.socks5Greeting) {
            break
        }
        Start-Sleep -Milliseconds 500
    } while ($clock.Elapsed.TotalSeconds -lt $StartupTimeoutSeconds)
    if (!$report.windowVisible -or !$report.socks5Greeting) {
        throw [InvalidOperationException]::new('window-or-core-listener-timeout')
    }

    $running = @(Get-ApplicationProcesses)
    $report.processesRunning = @($running | Select-Object -ExpandProperty Name)
    $childCore = @($running | Where-Object {
        $_.ExecutablePath -ieq $coreFile -and $_.ParentProcessId -eq $app.Process.Id
    })
    $listeners = @(Get-NetTCPConnection -State Listen -LocalPort $port)
    $report.coreOwnsListener = $childCore.Count -eq 1 -and $listeners.Count -gt 0 -and
        (@($listeners | Where-Object { $_.OwningProcess -ne $childCore[0].ProcessId -or $_.LocalAddress -ne '127.0.0.1' }).Count -eq 0)
    if (!$report.coreOwnsListener) {
        throw [InvalidOperationException]::new('unexpected-core-process-or-listener-owner')
    }
    $modules = @('flutter_windows.dll', 'dynamic_color_plugin.dll', 'file_selector_windows_plugin.dll',
        'url_launcher_windows_plugin.dll', 'rust_api.dll')
    $loadedPaths = @($app.Process.Modules | Select-Object -ExpandProperty FileName)
    $report.loadedModules = @($modules | Where-Object { (Join-Path $installDir $_) -in $loadedPaths })
    if ($report.loadedModules.Count -ne $modules.Count) {
        throw [InvalidOperationException]::new('required-module-not-loaded')
    }

    $report.stage = 'stability'
    Start-Sleep -Seconds 5
    $app.Process.Refresh()
    if ($app.Process.HasExited -or $app.Process.MainWindowHandle -eq [IntPtr]::Zero -or !(Test-SocksGreeting $port)) {
        throw [InvalidOperationException]::new('window-or-core-lost-after-startup')
    }
    $report.survivedSeconds = 5
    $report.passed = $true
} catch {
    $report.failureDetails = Get-ErrorDetails $_
    if ($_.Exception -is [InvalidOperationException] -and $_.Exception.Message -cmatch '^[a-z0-9]+(?:-[a-z0-9]+)+$') {
        $report.failure = $_.Exception.Message
    } else {
        $report.failure = $_.Exception.GetType().Name
    }
} finally {
    if ($null -ne $tempRoot) {
        try {
            Stop-CapturedProcess $installer
            Stop-CapturedProcess $app
            if ($null -ne $app) {
                foreach ($stream in @($app.Output, $app.ErrorOutput)) {
                    if ($stream.Wait(3000)) {
                        $output = $stream.Result
                        if ($output -match '(?m)^\[APP\] Startup failed:') {
                            $report.diagnostics += 'flutter-bootstrap-error'
                        }
                        if ($output -match '(?m)^\[APP\] IPC Connected(?:\s|:)') {
                            $report.diagnostics += 'rust-ipc-connected'
                        }
                        if ($output -match '(?m)^\[APP\] Failed to get (?:core palette|accent color):') {
                            $report.diagnostics += 'dynamic-color-call-failed'
                        }
                    }
                }
                $report.diagnostics = @($report.diagnostics | Select-Object -Unique)
            }

            # Inno removes its shortcuts, registry registrations and package files.
            $uninstallFile = Join-Path $installDir 'unins000.exe'
            if (Test-Path -LiteralPath $uninstallFile -PathType Leaf) {
                $uninstaller = Start-CapturedProcess $uninstallFile $silentArgs
                if (!$uninstaller.Process.WaitForExit(120000)) {
                    Stop-CapturedProcess $uninstaller
                    throw [InvalidOperationException]::new('uninstaller-timeout')
                }
                $report.uninstallExitCode = $uninstaller.Process.ExitCode
                if ($report.uninstallExitCode -ne 0) {
                    throw [InvalidOperationException]::new('uninstaller-failed')
                }
            } elseif ($report.installerExitCode -eq 0) {
                throw [InvalidOperationException]::new('uninstaller-missing')
            }
            $report.cleanupPassed = $true
        } catch {
            $report.diagnostics += 'cleanup-uninstall-failed'
            $report.cleanupErrors += Get-ErrorDetails $_
        }

        try {
            foreach ($directory in @($tempRoot, $roamingData, $localData)) {
                if ($null -ne $directory -and (Test-Path -LiteralPath $directory)) {
                    Remove-Item -LiteralPath $directory -Recurse -Force
                }
            }
        } catch {
            $report.cleanupPassed = $false
            $report.diagnostics += 'cleanup-files-failed'
            $report.cleanupErrors += Get-ErrorDetails $_
        }
    }

    if ($null -ne $proxyBefore) {
        try {
            $report.processesAfter = @(Get-ApplicationProcesses | Select-Object -ExpandProperty Name)
            $report.proxySettingsUnchanged = ((Get-ProxyState | ConvertTo-Json -Compress) -ceq $proxyBefore)
            $report.networkAdaptersUnchanged = ((@(Get-AdapterIds) -join '|') -ceq $adaptersBefore)
            $report.cleanupPassed = $report.cleanupPassed -and $report.processesAfter.Count -eq 0 -and
                !(Test-HelperService)
        } catch {
            $report.cleanupPassed = $false
            $report.diagnostics += 'cleanup-state-check-failed'
            $report.cleanupErrors += Get-ErrorDetails $_
        }
    }

    if ($report.passed -and (!$report.cleanupPassed -or !$report.proxySettingsUnchanged -or !$report.networkAdaptersUnchanged)) {
        $report.passed = $false
        $report.stage = 'cleanup'
        $report.failure = 'cleanup-or-network-state-check-failed'
    }
    if ($report.passed) {
        $report.stage = 'complete'
    }
    $json = $report | ConvertTo-Json -Depth 6
    if ($ReportPath) {
        try {
            Set-Content -LiteralPath $ReportPath -Encoding utf8NoBOM -Value $json
        } catch {
            Write-Host 'Smoke report file could not be written.'
            $report.passed = $false
        }
    }
    Write-Host $json
}

if (!$report.passed) {
    exit 1
}
