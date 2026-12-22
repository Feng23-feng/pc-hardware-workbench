[CmdletBinding()]
param(
    [string]$GateEventName = "",
    [switch]$FunctionsOnly
)

$ErrorActionPreference = "Stop"
$utf8 = New-Object System.Text.UTF8Encoding($false)
[Console]::OutputEncoding = $utf8

$nativeSource = @'
using System;
using System.ComponentModel;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;

public sealed class PcwbOwnedJob : IDisposable
{
    const uint JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE = 0x00002000;
    const int JobObjectBasicAccountingInformation = 1;
    const int JobObjectExtendedLimitInformation = 9;

    [StructLayout(LayoutKind.Sequential)]
    struct JOBOBJECT_BASIC_LIMIT_INFORMATION
    {
        public long PerProcessUserTimeLimit;
        public long PerJobUserTimeLimit;
        public uint LimitFlags;
        public UIntPtr MinimumWorkingSetSize;
        public UIntPtr MaximumWorkingSetSize;
        public uint ActiveProcessLimit;
        public UIntPtr Affinity;
        public uint PriorityClass;
        public uint SchedulingClass;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct IO_COUNTERS
    {
        public ulong ReadOperationCount;
        public ulong WriteOperationCount;
        public ulong OtherOperationCount;
        public ulong ReadTransferCount;
        public ulong WriteTransferCount;
        public ulong OtherTransferCount;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct JOBOBJECT_EXTENDED_LIMIT_INFORMATION
    {
        public JOBOBJECT_BASIC_LIMIT_INFORMATION BasicLimitInformation;
        public IO_COUNTERS IoInfo;
        public UIntPtr ProcessMemoryLimit;
        public UIntPtr JobMemoryLimit;
        public UIntPtr PeakProcessMemoryUsed;
        public UIntPtr PeakJobMemoryUsed;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct JOBOBJECT_BASIC_ACCOUNTING_INFORMATION
    {
        public long TotalUserTime;
        public long TotalKernelTime;
        public long ThisPeriodTotalUserTime;
        public long ThisPeriodTotalKernelTime;
        public uint TotalPageFaultCount;
        public uint TotalProcesses;
        public uint ActiveProcesses;
        public uint TotalTerminatedProcesses;
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern IntPtr CreateJobObject(IntPtr lpJobAttributes, string lpName);

    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool SetInformationJobObject(
        IntPtr hJob,
        int infoClass,
        IntPtr info,
        uint infoLength);

    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool AssignProcessToJobObject(IntPtr hJob, IntPtr hProcess);

    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool TerminateJobObject(IntPtr hJob, uint exitCode);

    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool QueryInformationJobObject(
        IntPtr hJob,
        int infoClass,
        IntPtr info,
        uint infoLength,
        out uint returnLength);

    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool CloseHandle(IntPtr handle);

    IntPtr handle;

    public PcwbOwnedJob(uint activeProcessLimit)
    {
        handle = CreateJobObject(IntPtr.Zero, null);
        if (handle == IntPtr.Zero) throw LastError("CreateJobObject");

        var info = new JOBOBJECT_EXTENDED_LIMIT_INFORMATION();
        info.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
        info.BasicLimitInformation.ActiveProcessLimit = activeProcessLimit;
        int size = Marshal.SizeOf(typeof(JOBOBJECT_EXTENDED_LIMIT_INFORMATION));
        IntPtr buffer = Marshal.AllocHGlobal(size);
        try
        {
            Marshal.StructureToPtr(info, buffer, false);
            if (!SetInformationJobObject(handle, JobObjectExtendedLimitInformation, buffer, (uint)size))
                throw LastError("SetInformationJobObject");
        }
        finally
        {
            Marshal.FreeHGlobal(buffer);
        }
    }

    public void Assign(Process process)
    {
        if (process == null) throw new ArgumentNullException("process");
        if (!AssignProcessToJobObject(handle, process.Handle))
            throw LastError("AssignProcessToJobObject");
    }

    public uint ActiveProcesses()
    {
        int size = Marshal.SizeOf(typeof(JOBOBJECT_BASIC_ACCOUNTING_INFORMATION));
        IntPtr buffer = Marshal.AllocHGlobal(size);
        uint returned;
        try
        {
            if (!QueryInformationJobObject(handle, JobObjectBasicAccountingInformation, buffer, (uint)size, out returned))
                throw LastError("QueryInformationJobObject");
            var info = (JOBOBJECT_BASIC_ACCOUNTING_INFORMATION)Marshal.PtrToStructure(buffer, typeof(JOBOBJECT_BASIC_ACCOUNTING_INFORMATION));
            return info.ActiveProcesses;
        }
        finally
        {
            Marshal.FreeHGlobal(buffer);
        }
    }

    public void Terminate(uint exitCode)
    {
        if (handle != IntPtr.Zero && !TerminateJobObject(handle, exitCode))
            throw LastError("TerminateJobObject");
    }

    public void Dispose()
    {
        if (handle != IntPtr.Zero)
        {
            CloseHandle(handle);
            handle = IntPtr.Zero;
        }
    }

    static Exception LastError(string operation)
    {
        int code = Marshal.GetLastWin32Error();
        return new Win32Exception(code, operation + " failed with Win32 error " + code);
    }

    public static string JoinArguments(string[] values)
    {
        if (values == null) return "";
        var builder = new StringBuilder();
        for (int index = 0; index < values.Length; index++)
        {
            if (index > 0) builder.Append(' ');
            string value = values[index] ?? "";
            if (value.Length > 0 && value.IndexOfAny(new[] { ' ', '\t', '\n', '\v', '"' }) < 0)
            {
                builder.Append(value);
                continue;
            }
            builder.Append('"');
            int backslashes = 0;
            foreach (char character in value)
            {
                if (character == '\\')
                {
                    backslashes++;
                }
                else if (character == '"')
                {
                    builder.Append('\\', backslashes * 2 + 1);
                    builder.Append('"');
                    backslashes = 0;
                }
                else
                {
                    if (backslashes > 0) builder.Append('\\', backslashes);
                    backslashes = 0;
                    builder.Append(character);
                }
            }
            if (backslashes > 0) builder.Append('\\', backslashes * 2);
            builder.Append('"');
        }
        return builder.ToString();
    }
}
'@

if (-not ("PcwbOwnedJob" -as [type])) {
    Add-Type -TypeDefinition $nativeSource -Language CSharp
}

function Read-JobSpecification {
    $encoded = [Environment]::GetEnvironmentVariable("PCWB_JOB_SPEC_B64", "Process")
    if ([string]::IsNullOrWhiteSpace($encoded)) {
        throw "PCWB_JOB_SPEC_B64 is missing."
    }
    $json = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($encoded))
    $spec = $json | ConvertFrom-Json
    if ($null -eq $spec -or $spec -isnot [pscustomobject]) {
        throw "The owned-process specification must be a JSON object."
    }
    $file = [string]$spec.File
    if ([string]::IsNullOrWhiteSpace($file)) {
        throw "The requested child executable is empty."
    }
    $isPath = [IO.Path]::IsPathRooted($file) -or $file.Contains('\') -or $file.Contains('/')
    if ($isPath -and -not [IO.File]::Exists($file)) {
        throw "The requested child executable does not exist: $file"
    }
    if (-not $isPath -and $file -notmatch '\A[A-Za-z0-9._-]+\z') {
        throw "The requested child command name is invalid: $file"
    }
    $arguments = @($spec.Arguments | ForEach-Object { [string]$_ })
    $cleanupTimeoutMs = 8000
    $cleanupTimeoutProperty = $spec.PSObject.Properties["CleanupTimeoutMs"]
    if ($null -ne $cleanupTimeoutProperty) {
        $parsedCleanupTimeoutMs = 0
        if (-not [int]::TryParse([string]$cleanupTimeoutProperty.Value, [ref]$parsedCleanupTimeoutMs) -or
            $parsedCleanupTimeoutMs -lt 0 -or $parsedCleanupTimeoutMs -gt 3600000) {
            throw "The owned-process cleanup timeout is invalid."
        }
        $cleanupTimeoutMs = $parsedCleanupTimeoutMs
    }
    return [pscustomobject]@{
        File = $file
        Arguments = $arguments
        WorkingDirectory = [string]$spec.WorkingDirectory
        MetadataPath = [string]$spec.MetadataPath
        JobId = [string]$spec.JobId
        CleanupDirectory = [string]$spec.CleanupDirectory
        CleanupRoot = [string]$spec.CleanupRoot
        CleanupPrefix = [string]$spec.CleanupPrefix
        StandardInputPath = [string]$spec.StandardInputPath
        CleanupTimeoutMs = $cleanupTimeoutMs
    }
}

function Test-OwnedCleanupPath {
    param([string]$Directory, [string]$Root, [string]$Prefix)
    if ([string]::IsNullOrWhiteSpace($Directory)) { return $false }
    if ([string]::IsNullOrWhiteSpace($Root) -or [string]::IsNullOrWhiteSpace($Prefix)) {
        throw "Owned cleanup requires a root and prefix."
    }
    $resolvedRoot = [IO.Path]::GetFullPath($Root).TrimEnd('\', '/')
    $resolvedDirectory = [IO.Path]::GetFullPath($Directory).TrimEnd('\', '/')
    $parent = [IO.Path]::GetDirectoryName($resolvedDirectory).TrimEnd('\', '/')
    $leaf = [IO.Path]::GetFileName($resolvedDirectory)
    if (-not $parent.Equals($resolvedRoot, [StringComparison]::OrdinalIgnoreCase) -or
        -not $leaf.StartsWith($Prefix, [StringComparison]::Ordinal)) {
        throw "Refusing cleanup outside the owned temporary prefix."
    }
    if (Test-Path -LiteralPath $resolvedDirectory) {
        $item = Get-Item -LiteralPath $resolvedDirectory -Force
        if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
            throw "Refusing to clean a reparse-point resource."
        }
    }
    return $true
}

function Remove-OwnedCleanupDirectory {
    param($Spec, [int]$TimeoutMilliseconds = 8000)
    if (-not (Test-OwnedCleanupPath $Spec.CleanupDirectory $Spec.CleanupRoot $Spec.CleanupPrefix)) {
        return $true
    }
    $deadline = [DateTime]::UtcNow.AddMilliseconds([Math]::Max(0, $TimeoutMilliseconds))
    do {
        if (-not (Test-Path -LiteralPath $Spec.CleanupDirectory)) { return $true }
        try {
            Remove-Item -LiteralPath $Spec.CleanupDirectory -Recurse -Force -ErrorAction Stop
        }
        catch {
            if ([DateTime]::UtcNow -ge $deadline) {
                Write-JobError "Owned profile cleanup failed."
                return $false
            }
        }
        if (-not (Test-Path -LiteralPath $Spec.CleanupDirectory)) { return $true }
        $remainingMs = Get-RemainingWaitMilliseconds $deadline
        if ($remainingMs -le 0) { break }
        Start-Sleep -Milliseconds ([Math]::Min(150, $remainingMs))
    } while ([DateTime]::UtcNow -lt $deadline)
    Write-JobError "Owned profile cleanup deadline exceeded."
    return $false
}

function Write-JobError {
    param([string]$Message)
    try {
        [Console]::Error.WriteLine("PCWB_JOB_ERROR: $Message")
    }
    catch { }
}

function Get-CleanupPhaseBudgetMilliseconds {
    param([int]$CleanupTimeoutMs)
    if ($CleanupTimeoutMs -le 0) { return 0 }
    $reserve = [int][Math]::Min(250, [Math]::Floor($CleanupTimeoutMs / 10.0))
    return [Math]::Max(0, $CleanupTimeoutMs - $reserve)
}

function Get-ChildOutputDrainBudgetMilliseconds {
    param([int]$CleanupTimeoutMs)
    return [Math]::Min(1500, (Get-CleanupPhaseBudgetMilliseconds $CleanupTimeoutMs))
}

function Get-SupervisorRecoveryBudgetMilliseconds {
    param([int]$CleanupTimeoutMs)
    $phaseBudget = Get-CleanupPhaseBudgetMilliseconds $CleanupTimeoutMs
    $childDrainReserve = Get-ChildOutputDrainBudgetMilliseconds $CleanupTimeoutMs
    return [Math]::Max(0, $phaseBudget - $childDrainReserve)
}

function Get-RemainingWaitMilliseconds {
    param([DateTime]$Deadline)
    $remaining = ($Deadline - [DateTime]::UtcNow).TotalMilliseconds
    if ($remaining -le 0) { return 0 }
    if ($remaining -gt [int]::MaxValue) { return [int]::MaxValue }
    return [int][Math]::Floor($remaining)
}

function Get-OutputTaskOutcome {
    param(
        [System.Threading.Tasks.Task]$Task,
        [int]$WaitMilliseconds
    )
    if ($null -eq $Task) { return "faulted" }
    if ($Task.IsCanceled) { return "canceled" }
    if ($Task.IsFaulted) { return "faulted" }
    $boundedWait = [Math]::Max(0, [Math]::Min([int]::MaxValue, $WaitMilliseconds))
    $finished = $false
    try {
        $finished = $Task.Wait($boundedWait)
    }
    catch {
        if ($Task.IsCanceled) { return "canceled" }
        return "faulted"
    }
    if ($Task.IsCanceled) { return "canceled" }
    if ($Task.IsFaulted) { return "faulted" }
    if ($finished -and $Task.Status -eq [Threading.Tasks.TaskStatus]::RanToCompletion) {
        return "complete"
    }
    if ($finished) { return "faulted" }
    return "timeout"
}

function Wait-OutputDrain {
    param(
        [System.Threading.Tasks.Task]$StdoutTask,
        [System.Threading.Tasks.Task]$StderrTask,
        [DateTime]$Deadline
    )
    # Both copies run concurrently. Waiting stdout first against a shared
    # absolute deadline means a stalled stream cannot buy a second full window.
    $stdoutOutcome = Get-OutputTaskOutcome $StdoutTask (Get-RemainingWaitMilliseconds $Deadline)
    $stderrOutcome = Get-OutputTaskOutcome $StderrTask (Get-RemainingWaitMilliseconds $Deadline)
    return [pscustomobject]@{
        Stdout = $stdoutOutcome
        Stderr = $stderrOutcome
        Complete = ($stdoutOutcome -eq "complete" -and $stderrOutcome -eq "complete")
    }
}

function Write-OutputDrainFailure {
    param($Outcomes)
    if ($Outcomes.Stdout -ne "complete") {
        Write-JobError "Owned stdout drain ended with $($Outcomes.Stdout)."
    }
    if ($Outcomes.Stderr -ne "complete") {
        Write-JobError "Owned stderr drain ended with $($Outcomes.Stderr)."
    }
}

function Resolve-OutputDrainExitCode {
    param([int]$CurrentExitCode, $Outcomes)
    if (-not $Outcomes.Complete -and $CurrentExitCode -eq 0) { return 129 }
    return $CurrentExitCode
}

function Invoke-GatedChild {
    $spec = Read-JobSpecification
    $supervisorPid = 0
    [void][int]::TryParse(
        [Environment]::GetEnvironmentVariable("PCWB_JOB_SUPERVISOR_PID", "Process"),
        [ref]$supervisorPid
    )
    $event = [Threading.EventWaitHandle]::OpenExisting($GateEventName)
    try {
        if (-not $event.WaitOne(15000)) {
            throw "Timed out waiting for the parent supervisor to release the child gate."
        }
    }
    finally {
        $event.Dispose()
    }

    $startInfo = New-Object System.Diagnostics.ProcessStartInfo
    $startInfo.FileName = $spec.File
    $startInfo.Arguments = [PcwbOwnedJob]::JoinArguments([string[]]$spec.Arguments)
    if (-not [string]::IsNullOrWhiteSpace($spec.WorkingDirectory)) {
        if (-not [IO.Directory]::Exists($spec.WorkingDirectory)) {
            throw "Child working directory does not exist: $($spec.WorkingDirectory)"
        }
        $startInfo.WorkingDirectory = $spec.WorkingDirectory
    }
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $hasInputFile = -not [string]::IsNullOrWhiteSpace($spec.StandardInputPath)
    if ($hasInputFile -and -not [IO.File]::Exists($spec.StandardInputPath)) {
        throw "Child standard input file does not exist: $($spec.StandardInputPath)"
    }
    $startInfo.RedirectStandardInput = $hasInputFile

    [Environment]::SetEnvironmentVariable("PCWB_JOB_SPEC_B64", $null, "Process")
    [Environment]::SetEnvironmentVariable("PCWB_JOB_SUPERVISOR_PID", $null, "Process")

    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $startInfo
    try {
        if (-not $process.Start()) {
            throw "The child process could not be started."
        }
        $startedAt = [DateTimeOffset]::UtcNow.ToString("o")
        if (-not [string]::IsNullOrWhiteSpace($spec.MetadataPath)) {
            $metadata = [ordered]@{
                schemaVersion = 1
                jobId = $spec.JobId
                supervisorPid = $supervisorPid
                targetPid = $process.Id
                executableName = [IO.Path]::GetFileName($spec.File)
                startedAt = $startedAt
                argumentCount = $spec.Arguments.Count
            } | ConvertTo-Json -Compress
            [IO.File]::WriteAllText(
                $spec.MetadataPath,
                $metadata + "`n",
                $utf8
            )
        }

        $stdout = [Console]::OpenStandardOutput()
        $stderr = [Console]::OpenStandardError()
        $stdoutTask = $process.StandardOutput.BaseStream.CopyToAsync($stdout)
        $stderrTask = $process.StandardError.BaseStream.CopyToAsync($stderr)
        if ($hasInputFile) {
            $inputStream = [IO.File]::OpenRead($spec.StandardInputPath)
            try {
                $process.StandardInput.BaseStream.Flush()
                $inputStream.CopyTo($process.StandardInput.BaseStream)
                $process.StandardInput.BaseStream.Flush()
            }
            finally {
                try { $process.StandardInput.Close() } catch { }
                $inputStream.Dispose()
            }
        }
        $process.WaitForExit()
        $targetExitCode = [int]$process.ExitCode
        $drainBudgetMs = Get-ChildOutputDrainBudgetMilliseconds ([int]$spec.CleanupTimeoutMs)
        $drainDeadline = [DateTime]::UtcNow.AddMilliseconds($drainBudgetMs)
        $drainOutcomes = Wait-OutputDrain $stdoutTask $stderrTask $drainDeadline
        if (-not $drainOutcomes.Complete) {
            Write-OutputDrainFailure $drainOutcomes
        }
        exit (Resolve-OutputDrainExitCode $targetExitCode $drainOutcomes)
    }
    finally {
        $process.Dispose()
    }
}

function Invoke-OwnedSupervisor {
    if ($env:OS -ne "Windows_NT") {
        throw "pcwb-job-supervisor requires Windows Job Objects."
    }
    $spec = Read-JobSpecification
    $cleanupTimeoutMs = [int]$spec.CleanupTimeoutMs
    $recoveryBudgetMs = Get-SupervisorRecoveryBudgetMilliseconds $cleanupTimeoutMs
    $recoveryDeadline = $null
    $jobId = if ([string]::IsNullOrWhiteSpace($spec.JobId)) {
        [guid]::NewGuid().ToString("N")
    }
    else {
        $spec.JobId
    }
    $eventName = "Local\PCHW-Job-" + [guid]::NewGuid().ToString("N")
    $createdNew = $false
    $gateEvent = New-Object System.Threading.EventWaitHandle(
        $false,
        [System.Threading.EventResetMode]::ManualReset,
        $eventName,
        [ref]$createdNew
    )
    if (-not $createdNew) {
        throw "The private child gate event already exists."
    }

    $job = $null
    $gate = $null
    $stdoutTask = $null
    $stderrTask = $null
    $parentPipeClosed = $false
    $exitCode = 0
    try {
        $job = New-Object PcwbOwnedJob(128)
        $gateInfo = New-Object System.Diagnostics.ProcessStartInfo
        $gateInfo.FileName = [System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
        $gateInfo.Arguments = [PcwbOwnedJob]::JoinArguments([string[]]@(
            "-NoLogo",
            "-NoProfile",
            "-NonInteractive",
            "-ExecutionPolicy",
            "Bypass",
            "-File",
            $PSCommandPath,
            "-GateEventName",
            $eventName
        ))
        $gateInfo.UseShellExecute = $false
        $gateInfo.CreateNoWindow = $true
        $gateInfo.RedirectStandardOutput = $true
        $gateInfo.RedirectStandardError = $true
        $gateInfo.RedirectStandardInput = $false
        [Environment]::SetEnvironmentVariable("PCWB_JOB_SUPERVISOR_PID", [string]$PID, "Process")

        $gate = New-Object System.Diagnostics.Process
        $gate.StartInfo = $gateInfo
        if (-not $gate.Start()) {
            throw "The gated child launcher could not be started."
        }
        $job.Assign($gate)
        if (-not $gateEvent.Set()) {
            throw "The gated child launcher could not be released."
        }

        $stdoutTask = $gate.StandardOutput.BaseStream.CopyToAsync([Console]::OpenStandardOutput())
        $stderrTask = $gate.StandardError.BaseStream.CopyToAsync([Console]::OpenStandardError())

        $stdin = [Console]::OpenStandardInput()
        $stdinBuffer = New-Object byte[] 1
        $stdinTask = $stdin.ReadAsync($stdinBuffer, 0, 1)
        while (-not $gate.HasExited) {
            if ($stdinTask.IsCompleted) {
                $read = $stdinTask.GetAwaiter().GetResult()
                if ($read -eq 0) {
                    $parentPipeClosed = $true
                    break
                }
                $stdinTask = $stdin.ReadAsync($stdinBuffer, 0, 1)
            }
            Start-Sleep -Milliseconds 50
        }

        # Internal recovery starts when the command exits or the parent asks
        # for cleanup, never when a legitimate long-running task was launched.
        $recoveryDeadline = [DateTime]::UtcNow.AddMilliseconds($recoveryBudgetMs)

        if ($parentPipeClosed) {
            $job.Terminate(125)
            $exitCode = 125
        }
        else {
            $exitCode = [int]$gate.ExitCode
        }

        if (-not $parentPipeClosed) {
            # The launcher itself can remain visible in ActiveProcesses for a
            # short interval after HasExited becomes true. Let that normal
            # accounting drain before classifying remaining processes as
            # descendants that require explicit job termination.
            $drainDeadline = [DateTime]::UtcNow.AddMilliseconds(
                [Math]::Min(750, (Get-RemainingWaitMilliseconds $recoveryDeadline))
            )
            while ($job.ActiveProcesses() -gt 0 -and [DateTime]::UtcNow -lt $drainDeadline) {
                Start-Sleep -Milliseconds 50
            }
            if ($job.ActiveProcesses() -gt 0) {
                $job.Terminate(126)
                $exitCode = 126
                $parentPipeClosed = $true
            }
        }
        while ($job.ActiveProcesses() -gt 0 -and [DateTime]::UtcNow -lt $recoveryDeadline) {
            Start-Sleep -Milliseconds 50
        }
        $remaining = $job.ActiveProcesses()
        if ($remaining -ne 0) {
            throw "The owned job still reports $remaining active process(es)."
        }
        if (-not $gate.WaitForExit((Get-RemainingWaitMilliseconds $recoveryDeadline))) {
            throw "The owned child launcher did not exit after the job emptied."
        }
        # Remove the explicitly-owned temporary directory as soon as the job is
        # empty. Doing this before draining inherited stdio matters when the
        # Node parent has died and the original pipe readers no longer exist.
        if (-not (Remove-OwnedCleanupDirectory $spec (Get-RemainingWaitMilliseconds $recoveryDeadline))) {
            $exitCode = 128
        }
        $drainOutcomes = Wait-OutputDrain $stdoutTask $stderrTask $recoveryDeadline
        if (-not $drainOutcomes.Complete) {
            Write-OutputDrainFailure $drainOutcomes
        }
        $exitCode = Resolve-OutputDrainExitCode $exitCode $drainOutcomes
    }
    catch {
        Write-JobError $_.Exception.Message
        if ($null -ne $job) {
            try { $job.Terminate(127) } catch { }
            try {
                $confirmDeadline = if ($null -ne $recoveryDeadline) {
                    $recoveryDeadline
                }
                else {
                    [DateTime]::UtcNow.AddMilliseconds([Math]::Min(250, $cleanupTimeoutMs))
                }
                while ($job.ActiveProcesses() -gt 0 -and [DateTime]::UtcNow -lt $confirmDeadline) {
                    Start-Sleep -Milliseconds 50
                }
            }
            catch { }
        }
        try {
            $cleanupRemaining = if ($null -ne $recoveryDeadline) {
                Get-RemainingWaitMilliseconds $recoveryDeadline
            }
            else {
                $recoveryBudgetMs
            }
            [void](Remove-OwnedCleanupDirectory $spec $cleanupRemaining)
        }
        catch { }
        $exitCode = 127
    }
    finally {
        try { if ($null -ne $job) { $job.Dispose() } } catch { }
        try { if ($null -ne $gate) { $gate.Dispose() } } catch { }
        try { $gateEvent.Dispose() } catch { }
        [Environment]::SetEnvironmentVariable("PCWB_JOB_SUPERVISOR_PID", $null, "Process")
    }
    exit $exitCode
}

if ($FunctionsOnly) {
    return
}
elseif (-not [string]::IsNullOrWhiteSpace($GateEventName)) {
    try {
        Invoke-GatedChild
    }
    catch {
        Write-JobError $_.Exception.Message
        exit 127
    }
}
else {
    try {
        Invoke-OwnedSupervisor
    }
    catch {
        Write-JobError $_.Exception.Message
        exit 127
    }
}
