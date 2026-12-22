[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$SkillRoot
)

$ErrorActionPreference = "Stop"
$resolvedRoot = (Resolve-Path -LiteralPath $SkillRoot).Path
$testPath = Join-Path $resolvedRoot "tests/run-workbench-runtime-tests.mjs"
$brokerTestPath = Join-Path $resolvedRoot "tests/run-telemetry-broker-tests.mjs"
$processLifecycleTestPath = Join-Path $resolvedRoot "tests/run-process-lifecycle-tests.mjs"
$ownedClockTestPath = Join-Path $resolvedRoot "tests/run-owned-process-clock-tests.mjs"
$supervisorOutputTestPath = Join-Path $resolvedRoot "tests/run-supervisor-output-tests.mjs"
$brokerCleanupErrorTestPath = Join-Path $resolvedRoot "tests/run-broker-cleanup-error-tests.mjs"
$node = Get-Command "node.exe" -ErrorAction SilentlyContinue
if ($null -eq $node) {
    $node = Get-Command "node" -ErrorAction SilentlyContinue
}
if ($null -eq $node) {
    Write-Host "Workbench runtime contract: FAIL - Node.js was not found." -ForegroundColor Red
    exit 1
}

& $node.Source $testPath
if ($LASTEXITCODE -ne 0) {
    exit $LASTEXITCODE
}
& $node.Source $brokerTestPath
if ($LASTEXITCODE -ne 0) {
    exit $LASTEXITCODE
}
& $node.Source $processLifecycleTestPath
if ($LASTEXITCODE -ne 0) {
    exit $LASTEXITCODE
}
& $node.Source $ownedClockTestPath
if ($LASTEXITCODE -ne 0) {
    exit $LASTEXITCODE
}
& $node.Source $supervisorOutputTestPath
if ($LASTEXITCODE -ne 0) {
    exit $LASTEXITCODE
}
& $node.Source $brokerCleanupErrorTestPath
exit $LASTEXITCODE
