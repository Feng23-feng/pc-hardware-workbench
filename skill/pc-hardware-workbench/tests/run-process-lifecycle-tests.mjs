import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { once } from "node:events";
import {
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import {
  createSpawnReadyPromise,
  describeOwnedExit,
  spawnInOwnedJob,
} from "../scripts/process-lifecycle.mjs";
import { TelemetryBroker } from "../telemetry-broker.mjs";

const skillRoot = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const powershell = join(
  process.env.SystemRoot || "C:\\Windows",
  "System32",
  "WindowsPowerShell",
  "v1.0",
  "powershell.exe",
);
const tempRoot = mkdtempSync(join(tmpdir(), "pcwb-process-lifecycle-tests-"));
const trackedChildren = new Set();
const trackedOwned = new Set();

function processExists(pid) {
  try {
    process.kill(pid, 0);
    return true;
  } catch (error) {
    if (error.code === "ESRCH") return false;
    if (error.code === "EPERM") return true;
    throw error;
  }
}

async function waitFor(predicate, timeoutMs, label) {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    if (await predicate()) return;
    await new Promise((resolvePromise) => setTimeout(resolvePromise, 50));
  }
  throw new Error(`Timed out waiting for ${label}`);
}

function ownedDir(prefix) {
  return mkdtempSync(join(tempRoot, prefix));
}

async function startOwned(scriptPath, {
  cleanupDirectory = "",
  cleanupPrefix = "",
  metadataPath = "",
  cleanupTimeoutMs = 8_000,
} = {}) {
  const owned = spawnInOwnedJob({
    command: powershell,
    args: ["-NoProfile", "-File", scriptPath],
    cleanupDirectory,
    cleanupRoot: tempRoot,
    cleanupPrefix,
    metadataPath,
    cleanupTimeoutMs,
  });
  trackedOwned.add(owned);
  await createSpawnReadyPromise(owned);
  return owned;
}

function startDetachedSynthetic(scriptPath) {
  const child = spawn(powershell, ["-NoProfile", "-File", scriptPath], {
    stdio: "ignore",
    windowsHide: true,
  });
  trackedChildren.add(child);
  return child;
}

function powerShellQuote(value) {
  return `'${value.replaceAll("'", "''")}'`;
}

async function runManagedPowerShellHarness(harnessPath, expectedExitCode = 0) {
  const child = spawn(
    powershell,
    ["-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", harnessPath],
    { stdio: ["ignore", "pipe", "pipe"], windowsHide: true },
  );
  trackedChildren.add(child);
  let stdout = "";
  let stderr = "";
  child.stdout.on("data", (chunk) => { stdout += chunk.toString("utf8"); });
  child.stderr.on("data", (chunk) => { stderr += chunk.toString("utf8"); });
  const timer = setTimeout(() => {
    try { child.kill(); } catch {}
  }, 20_000);
  const [code, signal] = await once(child, "close");
  clearTimeout(timer);
  trackedChildren.delete(child);
  assert.equal(code, expectedExitCode, `PowerShell lifecycle harness failed (${signal}): ${stderr}`);
  const lines = stdout.trim().split(/\r?\n/u).filter(Boolean);
  return JSON.parse(lines.at(-1));
}

async function stopDetachedSynthetic(child) {
  if (!child || child.exitCode !== null || child.signalCode !== null) return;
  try { child.kill(); } catch {}
  await waitFor(
    () => child.exitCode !== null || child.signalCode !== null,
    5_000,
    `synthetic sentinel ${child.pid} exit`,
  );
  trackedChildren.delete(child);
}

try {
  // Normal completion: output is drained, metadata identifies the owned tree,
  // and the supervisor removes only its registered cleanup directory.
  {
    const script = join(tempRoot, "normal.ps1");
    writeFileSync(script, [
      "$utf8 = New-Object System.Text.UTF8Encoding($false)",
      "[Console]::OutputEncoding = $utf8",
      "Write-Output (([char]0x6B63) + ([char]0x5E38) + '-stdout')",
      "[Console]::Error.WriteLine('stderr-value')",
      "exit 7",
    ].join("\r\n"), "utf8");
    const directory = ownedDir("owned-normal-");
    const metadata = join(tempRoot, "normal-owner.json");
    const owned = await startOwned(script, { cleanupDirectory: directory, cleanupPrefix: "owned-normal-", metadataPath: metadata });
    let stdout = "";
    let stderr = "";
    owned.child.stdout.on("data", (chunk) => { stdout += chunk.toString("utf8"); });
    owned.child.stderr.on("data", (chunk) => { stderr += chunk.toString("utf8"); });
    const result = await owned.waitForClose();
    assert.equal(result.code, 7);
    assert.match(stdout, /正常-stdout/u);
    assert.match(stderr, /stderr-value/u);
    assert.equal(existsSync(directory), false);
    assert.ok(Number.isInteger(JSON.parse(readFileSync(metadata, "utf8")).targetPid));
    trackedOwned.delete(owned);
  }

  // Timeout-style cancellation: one write to the private parent channel kills
  // the complete Job Object, including a descendant process.
  {
    const leaf = join(tempRoot, "timeout-leaf.ps1");
    writeFileSync(leaf, "Start-Sleep -Seconds 120\r\n", "utf8");
    const script = join(tempRoot, "timeout-root.ps1");
    writeFileSync(script, [
      `$p = Start-Process '${powershell.replaceAll("'", "''")}' -ArgumentList @('-NoProfile','-File','${leaf.replaceAll("'", "''")}') -PassThru -WindowStyle Hidden`,
      "Write-Output ('DESC=' + $p.Id)",
      "$p.WaitForExit()",
    ].join("\r\n"), "utf8");
    const directory = ownedDir("owned-timeout-");
    const owned = await startOwned(script, { cleanupDirectory: directory, cleanupPrefix: "owned-timeout-" });
    let stdout = "";
    owned.child.stdout.on("data", (chunk) => { stdout += chunk.toString(); });
    await waitFor(() => /DESC=(\d+)/u.test(stdout), 5_000, "timeout descendant PID");
    const descendantPid = Number(stdout.match(/DESC=(\d+)/u)[1]);
    const started = Date.now();
    const termination = await owned.terminateOwnedTree();
    const result = await owned.waitForClose();
    assert.equal(termination.exited, true);
    assert.equal(result.code, 125);
    assert.equal(describeOwnedExit(result), "parent_channel_closed");
    await waitFor(() => !processExists(descendantPid), 5_000, "timeout descendant exit");
    assert.ok(Date.now() - started < 8_000);
    assert.equal(existsSync(directory), false);
    trackedOwned.delete(owned);
  }

  // If the owned root exits while a descendant is still alive, the supervisor
  // detects ActiveProcesses > 0, terminates the remaining job and makes that
  // cleanup outcome visible as exit code 126.
  {
    const leaf = join(tempRoot, "orphan-leaf.ps1");
    const pidFile = join(tempRoot, "orphan-descendant.pid");
    writeFileSync(leaf, `Set-Content -LiteralPath '${pidFile.replaceAll("'", "''")}' -Value $PID\r\nStart-Sleep -Seconds 120\r\n`, "utf8");
    const script = join(tempRoot, "orphan-root.ps1");
    writeFileSync(script, [
      `$p = Start-Process '${powershell.replaceAll("'", "''")}' -ArgumentList @('-NoProfile','-File','${leaf.replaceAll("'", "''")}') -PassThru -WindowStyle Hidden`,
      "Start-Sleep -Milliseconds 300",
      "exit 0",
    ].join("\r\n"), "utf8");
    const directory = ownedDir("owned-orphan-");
    const owned = await startOwned(script, { cleanupDirectory: directory, cleanupPrefix: "owned-orphan-" });
    const result = await owned.waitForClose();
    assert.equal(result.code, 126);
    assert.equal(describeOwnedExit(result), "descendant_cleanup_required");
    const descendantPid = Number(readFileSync(pidFile, "utf8").trim());
    await waitFor(() => !processExists(descendantPid), 5_000, "orphaned descendant exit");
    assert.equal(existsSync(directory), false);
    trackedOwned.delete(owned);
  }

  // Abrupt parent death closes the private stdin pipe; the supervisor must
  // terminate the complete job without relying on Node exit handlers.
  {
    const leaf = join(tempRoot, "abrupt-leaf.ps1");
    const pidFile = join(tempRoot, "abrupt-descendant.pid");
    writeFileSync(leaf, `Set-Content -LiteralPath '${pidFile.replaceAll("'", "''")}' -Value $PID\r\nStart-Sleep -Seconds 120\r\n`, "utf8");
    const target = join(tempRoot, "abrupt-target.ps1");
    writeFileSync(target, [
      `$p = Start-Process '${powershell.replaceAll("'", "''")}' -ArgumentList @('-NoProfile','-File','${leaf.replaceAll("'", "''")}') -PassThru -WindowStyle Hidden`,
      "$p.WaitForExit()",
    ].join("\r\n"), "utf8");
    const abruptDirectory = ownedDir("abrupt-parent-owned-");
    const helper = join(tempRoot, "abrupt-parent.mjs");
    const moduleUrl = pathToFileURL(join(skillRoot, "scripts", "process-lifecycle.mjs")).href;
    writeFileSync(helper, `import { existsSync } from "node:fs";\nimport { spawnInOwnedJob, createSpawnReadyPromise } from ${JSON.stringify(moduleUrl)};\nconst owned = spawnInOwnedJob({ command: ${JSON.stringify(powershell)}, args: ["-NoProfile", "-File", ${JSON.stringify(target)}], cleanupDirectory: ${JSON.stringify(abruptDirectory)}, cleanupRoot: ${JSON.stringify(tempRoot)}, cleanupPrefix: "abrupt-parent-owned-" });\nawait createSpawnReadyPromise(owned);\nprocess.stdout.write(String(owned.pid));\nconst deadline = Date.now() + 5000;\nwhile (!existsSync(${JSON.stringify(pidFile)}) && Date.now() < deadline) await new Promise(r => setTimeout(r, 50));\nif (!existsSync(${JSON.stringify(pidFile)})) process.exit(3);\nawait new Promise(r => setTimeout(r, 100));\nthrow new Error("simulated abrupt parent failure");\n`, "utf8");
    const helperChild = spawn(process.execPath, [helper], { stdio: ["ignore", "pipe", "pipe"], windowsHide: true });
    trackedChildren.add(helperChild);
    await new Promise((resolvePromise, rejectPromise) => {
      helperChild.once("close", resolvePromise);
      helperChild.once("error", rejectPromise);
    });
    trackedChildren.delete(helperChild);
    await waitFor(() => existsSync(pidFile), 5_000, "abrupt-parent descendant PID file");
    const descendantPid = Number(readFileSync(pidFile, "utf8").trim());
    await waitFor(() => !processExists(descendantPid), 10_000, "abrupt-parent descendant exit");
    // A hard process-group/console termination can also stop the supervisor
    // before it removes the profile directory. The Job Object still closes and
    // kills every descendant; the test cleans this registered fixture itself.
    if (existsSync(abruptDirectory)) rmSync(abruptDirectory, { recursive: true, force: true });
  }

  // A non-owned process and a non-owned directory must survive an owned-tree
  // termination unchanged.
  {
    const sentinelScript = join(tempRoot, "sentinel.ps1");
    writeFileSync(sentinelScript, "Start-Sleep -Seconds 120\r\n", "utf8");
    const sentinel = startDetachedSynthetic(sentinelScript);
    const sentinelDirectory = ownedDir("sentinel-not-owned-");
    const leaf = join(tempRoot, "protected-leaf.ps1");
    writeFileSync(leaf, "Start-Sleep -Seconds 120\r\n", "utf8");
    const script = join(tempRoot, "protected-root.ps1");
    writeFileSync(script, [
      `$p = Start-Process '${powershell.replaceAll("'", "''")}' -ArgumentList @('-NoProfile','-File','${leaf.replaceAll("'", "''")}') -PassThru -WindowStyle Hidden`,
      "$p.WaitForExit()",
    ].join("\r\n"), "utf8");
    const ownedDirectory = ownedDir("owned-protected-");
    const owned = await startOwned(script, { cleanupDirectory: ownedDirectory, cleanupPrefix: "owned-protected-" });
    await owned.terminateOwnedTree();
    await owned.waitForClose();
    assert.equal(processExists(sentinel.pid), true, "non-owned process must remain alive");
    assert.equal(existsSync(sentinelDirectory), true, "non-owned directory must remain");
    assert.equal(existsSync(ownedDirectory), false, "owned directory must be removed");
    trackedOwned.delete(owned);
    await stopDetachedSynthetic(sentinel);
  }

  // Cleanup failure is visible (exit 128 + stderr) and leaves the occupied
  // directory intact. The lock holder is deliberately outside the owned job.
  {
    const ready = join(tempRoot, "lock-ready.txt");
    const lockScript = join(tempRoot, "lock-holder.ps1");
    const lockedDirectory = ownedDir("owned-locked-");
    const lockedFile = join(lockedDirectory, "held.txt");
    writeFileSync(lockedFile, "held", "utf8");
    writeFileSync(lockScript, [
      `$stream = [IO.File]::Open('${lockedFile.replaceAll("'", "''")}','Open','ReadWrite','None')`,
      `[IO.File]::WriteAllText('${ready.replaceAll("'", "''")}','ready')`,
      "try { Start-Sleep -Seconds 120 } finally { $stream.Dispose() }",
    ].join("\r\n"), "utf8");
    const holder = startDetachedSynthetic(lockScript);
    await waitFor(() => existsSync(ready), 5_000, "lock holder ready");
    const quick = join(tempRoot, "locked-child.ps1");
    writeFileSync(quick, "Write-Output 'done'\r\n", "utf8");
    const owned = await startOwned(quick, { cleanupDirectory: lockedDirectory, cleanupPrefix: "owned-locked-", cleanupTimeoutMs: 8_000 });
    let supervisorStderr = "";
    owned.child.stderr.on("data", (chunk) => { supervisorStderr += chunk.toString("utf8"); });
    const result = await owned.waitForClose();
    assert.equal(result.code, 128);
    assert.equal(describeOwnedExit(result), "owned_profile_cleanup_failed");
    assert.match(supervisorStderr, /Owned profile cleanup (?:failed|deadline exceeded)\./u);
    assert.doesNotMatch(supervisorStderr, /owned-locked-|held\.txt|pchw-process-lifecycle-tests|Exception|System\./u);
    assert.equal(existsSync(lockedDirectory), true);
    assert.equal(processExists(holder.pid), true);
    trackedOwned.delete(owned);
    await stopDetachedSynthetic(holder);
  }

  // Five sequential synthetic owned runs leave zero owned directories behind.
  {
    const quick = join(tempRoot, "repeat.ps1");
    writeFileSync(quick, "exit 0\r\n", "utf8");
    for (let index = 0; index < 5; index += 1) {
      const directory = ownedDir("owned-repeat-");
      const owned = await startOwned(quick, { cleanupDirectory: directory, cleanupPrefix: "owned-repeat-" });
      const result = await owned.waitForClose();
      assert.equal(result.code, 0);
      assert.equal(existsSync(directory), false);
      trackedOwned.delete(owned);
    }
  }

  // Broker: both pipes are drained concurrently; timeout kills descendants
  // before rejection, preserves UTF-8 boundaries, and completes only once.
  {
    const brokerRoot = join(tempRoot, "broker");
    const attachmentRoot = join(brokerRoot, "attachments");
    const artifactRoot = join(brokerRoot, "artifacts");
    mkdirSync(attachmentRoot, { recursive: true });
    mkdirSync(artifactRoot, { recursive: true });
    const outputBroker = new TelemetryBroker({
      attachmentRoot,
      artifactRoot,
      scriptsDir: join(skillRoot, "scripts"),
    });
    const outputScript = join(tempRoot, "broker-output.ps1");
    writeFileSync(outputScript, [
      "$utf8 = New-Object System.Text.UTF8Encoding($false)",
      "[Console]::OutputEncoding = $utf8",
      "$cn = ([char]0x4E2D) + ([char]0x6587)",
      "for ($i = 0; $i -lt 600; $i++) { [Console]::Out.WriteLine('OUT-' + $i + '-' + $cn); [Console]::Error.WriteLine('ERR-' + $i) }",
      "exit 0",
    ].join("\r\n"), "utf8");
    const output = await outputBroker.runPowerShell(outputScript, []);
    assert.match(output.stdout, /OUT-599-中文/u);
    assert.match(output.stderr, /ERR-599/u);

    const intentionalTimeoutMs = 8_000;
    const lateOutputDelayMs = intentionalTimeoutMs + 2_000;
    const timeoutBroker = new TelemetryBroker({
      attachmentRoot,
      artifactRoot,
      scriptsDir: join(skillRoot, "scripts"),
      timeoutMs: intentionalTimeoutMs,
    });
    const leaf = join(tempRoot, "broker-timeout-leaf.ps1");
    writeFileSync(leaf, "Start-Sleep -Seconds 120\r\n", "utf8");
    const brokerDescendantPid = join(tempRoot, "broker-timeout-descendant.pid");
    const timeoutScript = join(tempRoot, "broker-timeout.ps1");
    writeFileSync(timeoutScript, [
      `$p = Start-Process '${powershell.replaceAll("'", "''")}' -ArgumentList @('-NoProfile','-File','${leaf.replaceAll("'", "''")}') -PassThru -WindowStyle Hidden`,
      `Set-Content -LiteralPath '${brokerDescendantPid.replaceAll("'", "''")}' -Value $p.Id`,
      `Start-Sleep -Milliseconds ${lateOutputDelayMs}`,
      "Write-Output 'LATE-OUTPUT'",
      "$p.WaitForExit()",
    ].join("\r\n"), "utf8");
    let settlementCount = 0;
    let timeoutError = null;
    try {
      await timeoutBroker.runPowerShell(timeoutScript, []).finally(() => { settlementCount += 1; });
    } catch (error) {
      timeoutError = error;
    }
    assert.equal(timeoutError?.code, "analysis_timeout");
    assert.equal(settlementCount, 1);
    await waitFor(() => existsSync(brokerDescendantPid), 5_000, "broker timeout descendant PID file");
    const descendantPid = Number(readFileSync(brokerDescendantPid, "utf8").trim());
    await waitFor(() => !processExists(descendantPid), 5_000, "broker timeout descendant exit");
    await new Promise((resolvePromise) => setTimeout(resolvePromise, 700));
    assert.equal(settlementCount, 1, "late output must not complete twice");
  }

  // The PowerShell runner keeps stdout/stderr draining while the child runs,
  // propagates a target exit code, observes a timeout, and lets the Job Object
  // terminate a descendant before returning to the caller.
  {
    const target = join(tempRoot, "runner-normal.ps1");
    writeFileSync(target, "[Console]::Out.WriteLine('managed-normal-ok')\r\nexit 7\r\n", "utf8");
    const harness = join(tempRoot, "runner-normal-harness.ps1");
    writeFileSync(harness, "\uFEFF" + [
      `. ${powerShellQuote(join(skillRoot, "scripts", "pcwb-process-lifecycle.ps1"))}`,
      `$result = Invoke-PcwbManagedProcess -FilePath ${powerShellQuote(powershell)} -Arguments @('-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-File',${powerShellQuote(target)}) -TimeoutMilliseconds 8000 -CleanupTimeoutMilliseconds 6000`,
      "$result | ConvertTo-Json -Compress -Depth 6",
    ].join("\r\n") + "\r\n", "utf8");
    const normal = await runManagedPowerShellHarness(harness);
    assert.equal(normal.ExitCode, 7);
    assert.equal(normal.TimedOut, false);
    assert.equal(normal.CleanupStatus, "complete");
    assert.match(normal.Stdout, /managed-normal-ok/u);

    const leaf = join(tempRoot, "runner-timeout-leaf.ps1");
    const descendantPidFile = join(tempRoot, "runner-timeout-descendant.pid");
    writeFileSync(leaf, [
      `Set-Content -LiteralPath ${powerShellQuote(descendantPidFile)} -Value $PID`,
      "Start-Sleep -Seconds 120",
    ].join("\r\n") + "\r\n", "utf8");
    const timeoutTarget = join(tempRoot, "runner-timeout-target.ps1");
    writeFileSync(timeoutTarget, [
      `$p = Start-Process ${powerShellQuote(powershell)} -ArgumentList @('-NoProfile','-ExecutionPolicy','Bypass','-File',${powerShellQuote(leaf)}) -PassThru -WindowStyle Hidden`,
      "$p.WaitForExit()",
    ].join("\r\n") + "\r\n", "utf8");
    const timeoutHarness = join(tempRoot, "runner-timeout-harness.ps1");
    writeFileSync(timeoutHarness, "\uFEFF" + [
      `. ${powerShellQuote(join(skillRoot, "scripts", "pcwb-process-lifecycle.ps1"))}`,
      `$result = Invoke-PcwbManagedProcess -FilePath ${powerShellQuote(powershell)} -Arguments @('-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-File',${powerShellQuote(timeoutTarget)}) -TimeoutMilliseconds 3000 -CleanupTimeoutMilliseconds 6000`,
      "$result | ConvertTo-Json -Compress -Depth 6",
    ].join("\r\n") + "\r\n", "utf8");
    const started = Date.now();
    const timedOut = await runManagedPowerShellHarness(timeoutHarness);
    assert.equal(timedOut.TimedOut, true);
    assert.equal(timedOut.CleanupStatus, "complete");
    assert.ok(Date.now() - started < 12_000, "PowerShell runner timeout must include bounded cleanup");
    assert.equal(existsSync(descendantPidFile), true, "the timed-out target must have started its descendant");
    const descendantPid = Number(readFileSync(descendantPidFile, "utf8").trim());
    await waitFor(() => !processExists(descendantPid), 5_000, "PowerShell runner descendant exit");

    const missingHarness = join(tempRoot, "runner-missing-harness.ps1");
    writeFileSync(missingHarness, "\uFEFF" + [
      `. ${powerShellQuote(join(skillRoot, "scripts", "pcwb-process-lifecycle.ps1"))}`,
      `$result = Invoke-PcwbManagedProcess -FilePath ${powerShellQuote(join(tempRoot, "missing-owned-target.exe"))} -TimeoutMilliseconds 5000 -CleanupTimeoutMilliseconds 6000`,
      "$result | ConvertTo-Json -Compress -Depth 6",
    ].join("\r\n") + "\r\n", "utf8");
    const missing = await runManagedPowerShellHarness(missingHarness);
    assert.equal(missing.CleanupStatus, "failed");
    assert.match(missing.CleanupError, /does not exist|missing-owned-target/u);
  }

  console.log("Process lifecycle regression: PASS");
} finally {
  for (const owned of trackedOwned) {
    try { await owned.terminateOwnedTree(); } catch {}
    try { await owned.waitForClose(); } catch {}
  }
  for (const child of trackedChildren) await stopDetachedSynthetic(child);
  rmSync(tempRoot, { recursive: true, force: true });
}
