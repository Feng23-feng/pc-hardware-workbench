function Invoke-PcwbManagedProcess {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [string[]]$Arguments = @(),
        [string]$WorkingDirectory = "",
        [ValidateRange(1, 2147483647)][int]$TimeoutMilliseconds = 300000,
        [ValidateRange(500, 60000)][int]$CleanupTimeoutMilliseconds = 10000,
        [string]$MetadataPath = "",
        [string]$StandardInputPath = ""
    )

    $supervisorPath = Join-Path $PSScriptRoot "pcwb-job-supervisor.ps1"
    if (-not (Test-Path -LiteralPath $supervisorPath -PathType Leaf)) {
        throw "Owned-process supervisor is missing: $supervisorPath"
    }
    $powershell = Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe"
    if (-not (Test-Path -LiteralPath $powershell -PathType Leaf)) {
        $powershell = (Get-Command "powershell.exe" -ErrorAction Stop).Source
    }
    $resolvedMetadata = if ([string]::IsNullOrWhiteSpace($MetadataPath)) {
        ""
    }
    else {
        [IO.Path]::GetFullPath($MetadataPath)
    }
    $resolvedWorkingDirectory = if ([string]::IsNullOrWhiteSpace($WorkingDirectory)) {
        ""
    }
    else {
        [IO.Path]::GetFullPath($WorkingDirectory)
    }
    $resolvedInputPath = if ([string]::IsNullOrWhiteSpace($StandardInputPath)) {
        ""
    }
    else {
        [IO.Path]::GetFullPath($StandardInputPath)
    }
    $specification = [ordered]@{
        File = $FilePath
        Arguments = @($Arguments | ForEach-Object { [string]$_ })
        WorkingDirectory = $resolvedWorkingDirectory
        MetadataPath = $resolvedMetadata
        JobId = [guid]::NewGuid().ToString("N")
        CleanupDirectory = ""
        CleanupRoot = ""
        CleanupPrefix = ""
        StandardInputPath = $resolvedInputPath
        CleanupTimeoutMs = $CleanupTimeoutMilliseconds
    } | ConvertTo-Json -Compress -Depth 5
    $encoded = [Convert]::ToBase64String(
        [Text.Encoding]::UTF8.GetBytes($specification)
    )

    $startInfo = New-Object System.Diagnostics.ProcessStartInfo
    $startInfo.FileName = $powershell
    $startInfo.Arguments = @(
        "-NoLogo",
        "-NoProfile",
        "-NonInteractive",
        "-ExecutionPolicy",
        "Bypass",
        "-File",
        ('"' + $supervisorPath.Replace('"', '\"') + '"')
    ) -join " "
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    $startInfo.RedirectStandardInput = $true
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $startInfo.StandardOutputEncoding = New-Object System.Text.UTF8Encoding($false)
    $startInfo.StandardErrorEncoding = New-Object System.Text.UTF8Encoding($false)
    if (-not [string]::IsNullOrWhiteSpace($resolvedWorkingDirectory)) {
        $startInfo.WorkingDirectory = $resolvedWorkingDirectory
    }
    $startInfo.EnvironmentVariables["PCWB_JOB_SPEC_B64"] = $encoded

    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $startInfo
    $started = [DateTime]::UtcNow
    if (-not $process.Start()) {
        $process.Dispose()
        throw "Could not start the owned-process supervisor."
    }
    try {
        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()
        $timedOut = $false
        $cleanupStatus = "complete"
        $cleanupError = ""
        if (-not $process.WaitForExit($TimeoutMilliseconds)) {
            $timedOut = $true
            $cleanupStatus = "requested"
            try {
                $process.StandardInput.Close()
            }
            catch {
                $cleanupError = "Owned supervisor cleanup channel close failed."
            }
            if (-not $process.WaitForExit($CleanupTimeoutMilliseconds)) {
                try {
                    if (-not $process.HasExited) { $process.Kill() }
                    if (-not $process.WaitForExit(5000)) {
                        $cleanupStatus = "failed"
                        $cleanupError = "Owned supervisor did not exit after direct termination."
                    }
                    else {
                        $cleanupStatus = "forced_supervisor_termination"
                    }
                }
                catch {
                    $cleanupStatus = "failed"
                    $cleanupError = "Owned supervisor termination request failed."
                }
            }
        }
        $stdout = ""
        $stderr = ""
        $stdioDrained = $true
        try {
            if ($stdoutTask.Wait(5000)) { $stdout = [string]$stdoutTask.GetAwaiter().GetResult() }
            else { $stdioDrained = $false }
        }
        catch {
            $stdioDrained = $false
            if ([string]::IsNullOrWhiteSpace($cleanupError)) { $cleanupError = "Owned supervisor stdout drain failed." }
        }
        try {
            if ($stderrTask.Wait(5000)) { $stderr = [string]$stderrTask.GetAwaiter().GetResult() }
            else { $stdioDrained = $false }
        }
        catch {
            $stdioDrained = $false
            if ([string]::IsNullOrWhiteSpace($cleanupError)) { $cleanupError = "Owned supervisor stderr drain failed." }
        }
        if (-not $stdioDrained) {
            $cleanupStatus = "failed"
            if ([string]::IsNullOrWhiteSpace($cleanupError)) {
                $cleanupError = "Owned supervisor stdio pipes did not drain within 5000 ms per stream."
            }
        }
        $exitCode = if ($process.HasExited) { [int]$process.ExitCode } else { $null }
        if ($exitCode -in 127, 128, 129) {
            $cleanupStatus = "failed"
            if ([string]::IsNullOrWhiteSpace($cleanupError)) {
                $cleanupError = ($stderr -replace "\s+", " ").Trim()
            }
        }
        elseif ($exitCode -eq 126 -and $cleanupStatus -ne "failed") {
            $cleanupStatus = "descendants_terminated"
        }
        elseif ($exitCode -eq 125 -and -not $timedOut) {
            $cleanupStatus = "failed"
            if ([string]::IsNullOrWhiteSpace($cleanupError)) {
                $cleanupError = "Owned supervisor observed an unexpected parent-channel close."
            }
        }
        elseif ($timedOut -and $cleanupStatus -eq "requested") {
            $cleanupStatus = if ($exitCode -eq 125) { "complete" } else { "forced_supervisor_termination" }
        }
        $metadata = $null
        if (-not [string]::IsNullOrWhiteSpace($resolvedMetadata) -and
            (Test-Path -LiteralPath $resolvedMetadata -PathType Leaf)) {
            try {
                $metadata = Get-Content -Raw -LiteralPath $resolvedMetadata -Encoding UTF8 |
                    ConvertFrom-Json
            }
            catch { }
        }
        return [pscustomobject]@{
            ExitCode = $exitCode
            Stdout = [string]$stdout
            Stderr = [string]$stderr
            TimedOut = $timedOut
            CleanupStatus = $cleanupStatus
            CleanupError = $cleanupError
            DurationMilliseconds = [int][math]::Min(
                [int]::MaxValue,
                ([DateTime]::UtcNow - $started).TotalMilliseconds
            )
            Metadata = $metadata
        }
    }
    finally {
        try { $process.StandardInput.Dispose() } catch { }
        $process.Dispose()
    }
}
