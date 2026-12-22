import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { once } from "node:events";
import {
  existsSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import {
  createSpawnReadyPromise,
  describeOwnedExit,
  spawnInOwnedJob,
} from "../scripts/process-lifecycle.mjs";

const skillRoot = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const powershell = join(
  process.env.SystemRoot || "C:\\Windows",
  "System32",
  "WindowsPowerShell",
  "v1.0",
  "powershell.exe",
);
const testRoot = mkdtempSync(join(tmpdir(), "pchw-r2-output-tests-"));
const trackedOwned = new Set();

function quotePowerShell(value) {
  return `'${value.replaceAll("'", "''")}'`;
}

async function waitFor(predicate, timeoutMs, label) {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    if (await predicate()) return;
    await new Promise((resolvePromise) => setTimeout(resolvePromise, 40));
  }
  throw new Error(`Timed out waiting for ${label}`);
}

function processExists(pid) {
  try {
    process.kill(pid, 0);
    return true;
  } catch (error) {
    if (error.code === "EINVAL") return false;
    if (error.code === "ESRCH") return false;
    if (error.code === "EPERM") return true;
    throw error;
  }
}

async function runDrainUnitProbe() {
  const harness = join(testRoot, "drain-unit.ps1");
  const script = [
    "$ErrorActionPreference = 'Stop'",
    `. ${quotePowerShell(join(skillRoot, "scripts", "pcwb-job-supervisor.ps1"))} -FunctionsOnly`,
    "$complete = New-Object 'System.Threading.Tasks.TaskCompletionSource[object]'",
    "$complete.SetResult($null)",
    "$faulted = New-Object 'System.Threading.Tasks.TaskCompletionSource[object]'",
    "$faulted.SetException((New-Object System.InvalidOperationException('SENSITIVE_PATH_SHOULD_NOT_LEAK')))",
    "$canceled = New-Object 'System.Threading.Tasks.TaskCompletionSource[object]'",
    "$canceled.SetCanceled()",
    "$never = New-Object 'System.Threading.Tasks.TaskCompletionSource[object]'",
    "$delayed = [System.Threading.Tasks.Task]::Delay(30)",
    "$deadline = [DateTime]::UtcNow.AddSeconds(2)",
    "$normal = Wait-OutputDrain $complete.Task $complete.Task $deadline",
    "$mixed = Wait-OutputDrain $never.Task $canceled.Task $deadline",
    "$fault = Wait-OutputDrain $faulted.Task $delayed $deadline",
    "$zero = Wait-OutputDrain $never.Task $faulted.Task ([DateTime]::UtcNow)",
    "$resolvedZero = Resolve-OutputDrainExitCode 0 $fault",
    "$resolvedSeven = Resolve-OutputDrainExitCode 7 $fault",
    "$resolvedCleanup = Resolve-OutputDrainExitCode 128 $fault",
    "$resolvedNormal = Resolve-OutputDrainExitCode 0 $normal",
    "$validationMessage = ''",
    "try { [void](Test-OwnedCleanupPath 'C:\\private\\owned-secret' 'D:\\owned-root' 'owned-') } catch { $validationMessage = [string]$_.Exception.Message }",
    "$budgets = [pscustomobject]@{ phase8000 = (Get-CleanupPhaseBudgetMilliseconds 8000); child8000 = (Get-ChildOutputDrainBudgetMilliseconds 8000); supervisor8000 = (Get-SupervisorRecoveryBudgetMilliseconds 8000); phase10000 = (Get-CleanupPhaseBudgetMilliseconds 10000); child10000 = (Get-ChildOutputDrainBudgetMilliseconds 10000); supervisor10000 = (Get-SupervisorRecoveryBudgetMilliseconds 10000); phase1000 = (Get-CleanupPhaseBudgetMilliseconds 1000); child1000 = (Get-ChildOutputDrainBudgetMilliseconds 1000); supervisor1000 = (Get-SupervisorRecoveryBudgetMilliseconds 1000) }",
    "Write-OutputDrainFailure ([pscustomobject]@{ Stdout = 'faulted'; Stderr = 'canceled' })",
    "[pscustomobject]@{ normal = $normal; mixed = $mixed; fault = $fault; zero = $zero; resolvedZero = $resolvedZero; resolvedSeven = $resolvedSeven; resolvedCleanup = $resolvedCleanup; resolvedNormal = $resolvedNormal; budgets = $budgets; validationMessage = $validationMessage } | ConvertTo-Json -Compress -Depth 5",
  ].join("\r\n") + "\r\n";
  writeFileSync(harness, "\uFEFF" + script, "utf8");
  const child = spawn(
    powershell,
    ["-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", harness],
    { stdio: ["ignore", "pipe", "pipe"], windowsHide: true },
  );
  let stdout = "";
  let stderr = "";
  child.stdout.on("data", (chunk) => { stdout += chunk.toString("utf8"); });
  child.stderr.on("data", (chunk) => { stderr += chunk.toString("utf8"); });
  const [code] = await once(child, "close");
  assert.equal(code, 0, stderr);
  assert.equal(stdout.trim().split(/\r?\n/u).length, 1, "diagnostics must not be mixed into stdout JSON");
  const result = JSON.parse(stdout.trim());
  assert.equal(result.normal.Complete, true);
  assert.equal(result.normal.Stdout, "complete");
  assert.equal(result.mixed.Complete, false);
  assert.equal(result.mixed.Stdout, "timeout");
  assert.equal(result.mixed.Stderr, "canceled");
  assert.equal(result.fault.Stdout, "faulted");
  assert.equal(result.fault.Stderr, "complete");
  assert.equal(result.zero.Stdout, "timeout");
  assert.equal(result.zero.Stderr, "faulted");
  assert.equal(result.resolvedZero, 129);
  assert.equal(result.resolvedSeven, 7);
  assert.equal(result.resolvedCleanup, 128);
  assert.equal(result.resolvedNormal, 0);
  assert.equal(result.validationMessage, "Refusing cleanup outside the owned temporary prefix.");
  assert.deepEqual(result.budgets, {
    phase8000: 7750,
    child8000: 1500,
    supervisor8000: 6250,
    phase10000: 9750,
    child10000: 1500,
    supervisor10000: 8250,
    phase1000: 900,
    child1000: 900,
    supervisor1000: 0,
  });
  assert.doesNotMatch(stdout, /SENSITIVE_PATH_SHOULD_NOT_LEAK|C:\\|Exception/u);
  assert.doesNotMatch(stderr, /SENSITIVE_PATH_SHOULD_NOT_LEAK|C:\\|Exception/u);
  assert.match(stderr, /Owned stdout drain ended with faulted\./u);
  assert.match(stderr, /Owned stderr drain ended with canceled\./u);
}

async function runLargeOutput({ delayed }) {
  const stdoutBytes = 2 * 1024 * 1024;
  const stderrBytes = 512 * 1024;
  const target = join(testRoot, delayed ? "delayed-output.mjs" : "large-output.mjs");
  const source = delayed
    ? `const out = Buffer.alloc(${stdoutBytes}, 0x4f); const err = Buffer.alloc(${stderrBytes}, 0x45);\nawait new Promise((r,j)=>process.stdout.write(out, e=>e?j(e):r())); await new Promise(r=>setTimeout(r, 40));\nawait new Promise((r,j)=>process.stderr.write(err, e=>e?j(e):r()));\n`
    : `const out = Buffer.alloc(${stdoutBytes}, 0x4f); const err = Buffer.alloc(${stderrBytes}, 0x45);\nawait Promise.all([new Promise((r,j)=>process.stdout.write(out, e=>e?j(e):r())), new Promise((r,j)=>process.stderr.write(err, e=>e?j(e):r()))]);\n`;
  writeFileSync(target, source, "utf8");
  const owned = spawnInOwnedJob({
    command: process.execPath,
    args: [target],
    cleanupTimeoutMs: 8_000,
    finalConfirmationTimeoutMs: 2_000,
  });
  trackedOwned.add(owned);
  const stdoutChunks = [];
  const stderrChunks = [];
  owned.child.stdout.on("data", (chunk) => stdoutChunks.push(chunk));
  owned.child.stderr.on("data", (chunk) => stderrChunks.push(chunk));
  await createSpawnReadyPromise(owned);
  const result = await owned.waitForCloseWithin(15_000);
  assert.equal(result.exited, true, "large normal output must close within the test deadline");
  assert.equal(result.result.code, 0);
  const stdout = Buffer.concat(stdoutChunks);
  const stderr = Buffer.concat(stderrChunks);
  assert.equal(stdout.length, stdoutBytes, "stdout must be complete and isolated");
  assert.equal(stderr.length, stderrBytes, "stderr must be complete and isolated");
  assert.equal(stdout.every((value) => value === 0x4f), true);
  assert.equal(stderr.every((value) => value === 0x45), true);
  trackedOwned.delete(owned);
}

async function runParentChannelEarlyClose() {
  const descendantPidPath = join(testRoot, "early-close-descendant.pid");
  const target = join(testRoot, "early-close.mjs");
  writeFileSync(target, `import { spawn } from 'node:child_process'; import { writeFileSync } from 'node:fs';\nconst child = spawn(process.execPath, ['-e', 'setInterval(() => process.stdout.write("child\\n"), 25)'], { stdio: ['ignore', 'inherit', 'inherit'] }); writeFileSync(${JSON.stringify(descendantPidPath)}, String(child.pid)); process.stdout.write('READY\\n'); setInterval(() => process.stdout.write('parent\\n'), 25);\n`, "utf8");
  const owned = spawnInOwnedJob({
    command: process.execPath,
    args: [target],
    cleanupTimeoutMs: 8_000,
    finalConfirmationTimeoutMs: 2_000,
  });
  trackedOwned.add(owned);
  let stdout = "";
  let stderr = "";
  owned.child.stdout.on("data", (chunk) => { stdout += chunk.toString("utf8"); });
  owned.child.stderr.on("data", (chunk) => { stderr += chunk.toString("utf8"); });
  await createSpawnReadyPromise(owned);
  await waitFor(() => stdout.includes("READY") && existsSync(descendantPidPath), 5_000, "synthetic parent and descendant");
  const descendantPid = Number(readFileSync(descendantPidPath, "utf8"));
  const started = Date.now();
  owned.child.stdin.end();
  const result = await owned.waitForCloseWithin(8_000);
  assert.equal(result.exited, true);
  assert.equal(result.result.code, 125, `early parent-channel close should request Job termination: ${stderr}`);
  assert.ok(Date.now() - started < 8_000);
  await waitFor(() => !processExists(descendantPid), 5_000, "early-close descendant exit");
  assert.doesNotMatch(stderr, /Owned stdout drain ended with faulted\./u);
  trackedOwned.delete(owned);
}

try {
  assert.equal(describeOwnedExit({ code: 129, signal: null }), "owned_output_drain_failed");
  await runDrainUnitProbe();
  console.log("PASS supervisor drain task classification (complete/delayed/timeout/canceled/faulted)");
  await runLargeOutput({ delayed: false });
  console.log("PASS large stdout/stderr remain complete and isolated");
  await runLargeOutput({ delayed: true });
  console.log("PASS delayed normal output drains completely");
  await runParentChannelEarlyClose();
  console.log("PASS early parent-channel close still reclaims descendant tree");
  console.log("Supervisor output-drain regression: PASS");
} finally {
  for (const owned of trackedOwned) {
    try { await owned.terminateOwnedTree(); } catch {}
    try { await owned.waitForCloseWithin(1_000); } catch {}
  }
  rmSync(testRoot, { recursive: true, force: true });
}
