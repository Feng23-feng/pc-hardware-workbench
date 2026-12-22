[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$SkillRoot,

    [switch]$AllowLiveCollector,

    [ValidateSet("Redacted", "Standard", "Both")]
    [string]$CollectorPrivacyMode = "Redacted"
)

$ErrorActionPreference = "Stop"
$resolvedRoot = (Resolve-Path -LiteralPath $SkillRoot).Path
$powershell = (Get-Command powershell.exe -ErrorAction Stop).Source
$failures = New-Object System.Collections.Generic.List[string]
$collectorArguments = @(
    "-SkillRoot", $resolvedRoot,
    "-PrivacyMode", $CollectorPrivacyMode
)
if ($AllowLiveCollector) {
    $collectorArguments += "-AllowLiveCollector"
}

$testCases = @(
    @{
        Name = "Contract"
        Script = Join-Path $resolvedRoot "tests/run-contract-tests.ps1"
        Arguments = @("-SkillRoot", $resolvedRoot)
    },
    @{
        Name = "Encoding"
        Script = Join-Path $resolvedRoot "tests/run-encoding-tests.ps1"
        Arguments = @("-SkillRoot", $resolvedRoot)
    },
    @{
        Name = "PowerShell 7 parse"
        Script = Join-Path $resolvedRoot "tests/run-pwsh7-parse-tests.ps1"
        Arguments = @("-SkillRoot", $resolvedRoot)
    },
    @{
        Name = "Device identity"
        Script = Join-Path $resolvedRoot "tests/run-device-identity-tests.ps1"
        Arguments = @("-HelperPath", (Join-Path $resolvedRoot "scripts/device-identity.ps1"))
    },
    @{
        Name = "Inventory context"
        Script = Join-Path $resolvedRoot "tests/run-inventory-context-tests.ps1"
        Arguments = @("-HelperPath", (Join-Path $resolvedRoot "scripts/inventory-context.ps1"))
    },
    @{
        Name = "Collector smoke"
        Script = Join-Path $resolvedRoot "tests/run-collector-smoke-tests.ps1"
        Arguments = $collectorArguments
    },
    @{
        Name = "Telemetry audit"
        Script = Join-Path $resolvedRoot "tests/run-telemetry-audit-tests.ps1"
        Arguments = @("-AnalyzerPath", (Join-Path $resolvedRoot "scripts/analyze-telemetry.ps1"))
    },
    @{
        Name = "VRAM knowledge"
        Script = Join-Path $resolvedRoot "tests/run-vram-knowledge-tests.ps1"
        Arguments = @("-SkillRoot", $resolvedRoot)
    },
    @{
        Name = "Telemetry analyzer"
        Script = Join-Path $resolvedRoot "tests/run-telemetry-analysis-tests.ps1"
        Arguments = @("-AnalyzerPath", (Join-Path $resolvedRoot "scripts/analyze-telemetry.ps1"))
    },
    @{
        Name = "Telemetry chart"
        Script = Join-Path $resolvedRoot "tests/run-telemetry-chart-tests.ps1"
        Arguments = @(
            "-AnalyzerPath", (Join-Path $resolvedRoot "scripts/analyze-telemetry.ps1"),
            "-RendererPath", (Join-Path $resolvedRoot "scripts/render-telemetry-chart.ps1")
        )
    },
    @{
        Name = "V/F comparison"
        Script = Join-Path $resolvedRoot "tests/run-vf-comparison-tests.ps1"
        Arguments = @("-RendererPath", (Join-Path $resolvedRoot "scripts/render-vf-comparison.ps1"))
    },
    @{
        Name = "Run comparison"
        Script = Join-Path $resolvedRoot "tests/run-comparison-tests.ps1"
        Arguments = @("-RendererPath", (Join-Path $resolvedRoot "scripts/render-run-comparison.ps1"))
    },
    @{
        Name = "Adjacent benefit"
        Script = Join-Path $resolvedRoot "tests/run-adjacent-benefit-tests.ps1"
        Arguments = @("-RendererPath", (Join-Path $resolvedRoot "scripts/render-adjacent-benefit.ps1"))
    },
    @{
        Name = "Performance and cost"
        Script = Join-Path $resolvedRoot "tests/run-performance-cost-tests.ps1"
        Arguments = @("-RendererPath", (Join-Path $resolvedRoot "scripts/render-performance-cost.ps1"))
    },
    @{
        Name = "Single-goal result"
        Script = Join-Path $resolvedRoot "tests/run-single-goal-result-tests.ps1"
        Arguments = @("-RendererPath", (Join-Path $resolvedRoot "scripts/render-single-goal-result.ps1"))
    },
    @{
        Name = "Telemetry pack"
        Script = Join-Path $resolvedRoot "tests/run-telemetry-pack-tests.ps1"
        Arguments = @(
            "-PackRendererPath", (Join-Path $resolvedRoot "scripts/render-telemetry-pack.ps1")
        )
    },
    @{
        Name = "Memory basis"
        Script = Join-Path $resolvedRoot "tests/run-memory-basis-tests.ps1"
        Arguments = @(
            "-RendererPath", (Join-Path $resolvedRoot "scripts/render-memory-basis.ps1"),
            "-ProfilePath", (Join-Path $resolvedRoot "references/tuning/memory-clock-profiles.json")
        )
    },
    @{
        Name = "Tuning conclusion"
        Script = Join-Path $resolvedRoot "tests/run-tuning-conclusion-tests.ps1"
        Arguments = @(
            "-RendererPath", (Join-Path $resolvedRoot "scripts/render-tuning-conclusion.ps1")
        )
    },
    @{
        Name = "Evidence pipeline"
        Script = Join-Path $resolvedRoot "tests/run-evidence-pipeline-tests.ps1"
        Arguments = @("-PipelinePath", (Join-Path $resolvedRoot "scripts/run-evidence-pipeline.ps1"))
    },
    @{
        Name = "Telemetry normalization"
        Script = Join-Path $resolvedRoot "tests/run-telemetry-normalization-tests.ps1"
        Arguments = @(
            "-AdapterPath", (Join-Path $resolvedRoot "scripts/normalize-telemetry.ps1"),
            "-RendererPath", (Join-Path $resolvedRoot "scripts/render-telemetry-chart.ps1")
        )
    },
    @{
        Name = "Hardware case"
        Script = Join-Path $resolvedRoot "tests/run-hardware-case-tests.ps1"
        Arguments = @("-CaseScriptPath", (Join-Path $resolvedRoot "scripts/hardware-case.ps1"))
    },
    @{
        Name = "Hardware case report"
        Script = Join-Path $resolvedRoot "tests/run-hardware-case-report-tests.ps1"
        Arguments = @(
            "-CaseScriptPath", (Join-Path $resolvedRoot "scripts/hardware-case.ps1"),
            "-ReportScriptPath", (Join-Path $resolvedRoot "scripts/export-hardware-case-html.ps1")
        )
    },
    @{
        Name = "RAG evidence"
        Script = Join-Path $resolvedRoot "tests/run-rag-evidence-tests.ps1"
        Arguments = @(
            "-RagScriptPath", (Join-Path $resolvedRoot "scripts/rag/rag-evidence.ps1")
        )
    },
    @{
        Name = "GPU automatic overclock"
        Script = Join-Path $resolvedRoot "tests/run-gpu-auto-oc-tests.ps1"
        Arguments = @(
            "-ScriptPath", (Join-Path $resolvedRoot "scripts/suggest-gpu-overclock.ps1")
        )
    },
    @{
        Name = "LHM adapter"
        Script = Join-Path $resolvedRoot "tests/run-lhm-adapter-tests.ps1"
        Arguments = @(
            "-FunctionsPath", (Join-Path $resolvedRoot "scripts/lhm/lhm-functions.ps1"),
            "-CollectorPath", (Join-Path $resolvedRoot "scripts/lhm/read-lhm-telemetry.ps1"),
            "-NormalizerPath", (Join-Path $resolvedRoot "scripts/normalize-telemetry.ps1")
        )
    },
    @{
        Name = "Doctor"
        Script = Join-Path $resolvedRoot "tests/run-doctor-tests.ps1"
        Arguments = @(
            "-DoctorPath", (Join-Path $resolvedRoot "scripts/doctor.ps1")
        )
    },
    @{
        Name = "PCWB CLI"
        Script = Join-Path $resolvedRoot "tests/run-pcwb-cli-tests.ps1"
        Arguments = @(
            "-CliPath", (Join-Path $resolvedRoot "scripts/pcwb.ps1"),
            "-SkillRoot", $resolvedRoot
        )
    },
    @{
        Name = "Interaction contract (static)"
        Script = Join-Path $resolvedRoot "tests/run-interaction-contract-tests.ps1"
        Arguments = @("-SkillRoot", $resolvedRoot)
    },
    @{
        Name = "Workbench surface contract"
        Script = Join-Path $resolvedRoot "tests/run-workbench-surface-tests.ps1"
        Arguments = @("-SkillRoot", $resolvedRoot)
    },
    @{
        Name = "Workbench runtime contract"
        Script = Join-Path $resolvedRoot "tests/run-workbench-runtime-tests.ps1"
        Arguments = @("-SkillRoot", $resolvedRoot)
    },
    @{
        Name = "Claim verification"
        Script = Join-Path $resolvedRoot "tests/run-claim-verification-tests.ps1"
        Arguments = @(
            "-VerifierPath", (Join-Path $resolvedRoot "scripts/verify-hardware-claim.ps1")
        )
    },
    @{
        Name = "3DMark local result reader"
        Script = Join-Path $resolvedRoot "tests/run-3dmark-result-tests.ps1"
        Arguments = @(
            "-ReaderPath", (Join-Path $resolvedRoot "scripts/read-3dmark-result.ps1")
        )
    },
    @{
        Name = "PresentMon frame-time analysis"
        Script = Join-Path $resolvedRoot "tests/run-presentmon-analysis-tests.ps1"
        Arguments = @(
            "-AnalyzerPath", (Join-Path $resolvedRoot "scripts/analyze-presentmon.ps1")
        )
    }
)

foreach ($testCase in $testCases) {
    $arguments = @($testCase.Arguments)
    & $powershell -NoProfile -ExecutionPolicy Bypass -File $testCase.Script @arguments
    if ($LASTEXITCODE -ne 0) {
        $failures.Add("$($testCase.Name) failed with exit code $LASTEXITCODE.") | Out-Null
    }
}

# This contract exercises the actual PowerShell 7 entry points.
$routingHost = Get-Command pwsh.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
if ($null -eq $routingHost) {
    Write-Warning "SKIP routing candidate tests (PowerShell 7 unavailable). CI requires PowerShell 7."
    if ($env:GITHUB_ACTIONS -eq 'true') { $failures.Add("PowerShell 7 required for routing tests.") | Out-Null }
} else {
    & $routingHost.Source -NoProfile -NonInteractive -File (Join-Path $resolvedRoot "tests/run-routing-candidate-tests.ps1")
    if ($LASTEXITCODE -ne 0) { $failures.Add("Routing contract failed with exit code $LASTEXITCODE.") | Out-Null }
}

if ($failures.Count -gt 0) {
    Write-Host "All Skill tests: FAIL" -ForegroundColor Red
    foreach ($failure in $failures) {
        Write-Host "- $failure" -ForegroundColor Red
    }
    exit 1
}

if ($AllowLiveCollector) {
    Write-Host "All automated Skill tests, including live collector smoke ($CollectorPrivacyMode): PASS" -ForegroundColor Green
}
else {
    Write-Host "All baseline automated Skill tests: PASS (contract test used one redacted local collection)" -ForegroundColor Green
    Write-Host "Live collector smoke: SKIP (use -AllowLiveCollector and -CollectorPrivacyMode Redacted|Standard|Both)" -ForegroundColor Yellow
}
Write-Host "Manual behavioral acceptance is tracked separately in tests/manual-acceptance-template.md." -ForegroundColor Yellow
