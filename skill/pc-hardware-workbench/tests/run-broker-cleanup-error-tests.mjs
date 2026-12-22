import assert from "node:assert/strict";
import { EventEmitter } from "node:events";
import { mkdirSync, mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { PassThrough } from "node:stream";
import { TelemetryBroker } from "../telemetry-broker.mjs";

const testRoot = mkdtempSync(join(tmpdir(), "pchw-r3-broker-error-tests-"));

class FakeClock {
  constructor() { this.now = 0; this.nextId = 1; this.timers = new Map(); }
  setTimeout(callback, milliseconds) {
    const id = this.nextId++;
    this.timers.set(id, { id, at: this.now + Number(milliseconds), callback });
    return { id, unref() {} };
  }
  clearTimeout(handle) { if (handle && typeof handle.id === "number") this.timers.delete(handle.id); }
  async flush() { for (let index = 0; index < 12; index += 1) await Promise.resolve(); }
  async advance(milliseconds) {
    const target = this.now + milliseconds;
    for (;;) {
      let next = null;
      for (const timer of this.timers.values()) {
        if (timer.at <= target && (!next || timer.at < next.at || (timer.at === next.at && timer.id < next.id))) next = timer;
      }
      if (!next) break;
      this.now = next.at;
      this.timers.delete(next.id);
      next.callback();
      await this.flush();
    }
    this.now = target;
    await this.flush();
  }
}

let nextPid = 830_000;
class FakeChild extends EventEmitter {
  constructor({ onKill = null } = {}) {
    super();
    this.pid = nextPid += 1;
    this.exitCode = null;
    this.signalCode = null;
    this.killCalls = 0;
    this.onKill = onKill;
    this.stdin = { destroyed: false, endCalls: 0, end: () => { this.stdin.destroyed = true; this.stdin.endCalls += 1; } };
    this.stdout = new PassThrough();
    this.stderr = new PassThrough();
  }
  kill() { this.killCalls += 1; if (this.onKill) return this.onKill(this); return true; }
  emitExit(code = 0, signal = null) { this.exitCode = code; this.signalCode = signal; this.emit("exit", code, signal); }
  emitClose(code = this.exitCode ?? 0, signal = this.signalCode ?? null) {
    if (this.exitCode === null) { this.exitCode = code; this.signalCode = signal; }
    this.stdout.end();
    this.stderr.end();
    this.emit("close", code, signal);
  }
}

let caseIndex = 0;
function createBroker({ clock = new FakeClock(), timeoutMs = 1_000, onKill = null, exitCode = 0, stdout = "", stderr = "", emitClose = true } = {}) {
  caseIndex += 1;
  const root = join(testRoot, `case-${caseIndex}`);
  const attachmentRoot = join(root, "attachments");
  const artifactRoot = join(root, "artifacts");
  mkdirSync(attachmentRoot, { recursive: true });
  mkdirSync(artifactRoot, { recursive: true });
  let child = null;
  const spawnImpl = () => {
    child = new FakeChild({ onKill });
    queueMicrotask(() => {
      if (stdout) child.stdout.write(stdout);
      if (stderr) child.stderr.write(stderr);
      if (emitClose) {
        child.emitExit(exitCode);
        child.emitClose(exitCode);
      }
    });
    return child;
  };
  const broker = new TelemetryBroker({ attachmentRoot, artifactRoot, scriptsDir: join(root, "scripts"), timeoutMs, spawnImpl, clock });
  return { broker, clock, get child() { return child; } };
}

async function test(name, callback) {
  await callback();
  console.log(`PASS ${name}`);
}

const DIAG = "DIAG_SENTINEL";
const PARTIAL = '{"partial":true,"secret":"PARTIAL_SENTINEL"}';
const PRIVATE_PATH = "C:\\private\\customer\\profile\\secret.json";

try {
  await test("normal exit zero preserves full business stdout and stderr", async () => {
    const { broker } = createBroker({ stdout: '{"ok":true}', stderr: "diagnostic-only" });
    const result = await broker.runPowerShell("fixture.ps1", []);
    assert.deepEqual(result, { stdout: '{"ok":true}', stderr: "diagnostic-only" });
  });

  await test("126 with stderr private sentinel uses independent reclaimed-descendants boundary", async () => {
    const { broker } = createBroker({ exitCode: 126, stderr: `${DIAG} private-sentinel-value` });
    let error = null;
    try { await broker.runPowerShell("fixture.ps1", []); } catch (caught) { error = caught; }
    assert.equal(error?.code, "owned_process_descendants_reclaimed");
    assert.equal(error.message, "Workbench 子进程的后代已回收，本次分析输出未采用");
    assert.deepEqual(error.details, ["owned_process_descendant_cleanup", "descendants_reclaimed"]);
    assert.equal(error.code === "cleanup_failed", false);
    assert.equal(error.code === "analysis_failed", false);
    assert.doesNotMatch(JSON.stringify(error), /DIAG_SENTINEL|private-sentinel-value/u);
  });

  await test("126 with empty stderr and partial business JSON never becomes analysis_failed", async () => {
    const { broker } = createBroker({ exitCode: 126, stdout: '{"PARTIAL_SENTINEL":' });
    let error = null;
    try { await broker.runPowerShell("fixture.ps1", []); } catch (caught) { error = caught; }
    assert.equal(error?.code, "owned_process_descendants_reclaimed");
    assert.deepEqual(error.details, ["owned_process_descendant_cleanup", "descendants_reclaimed"]);
    assert.doesNotMatch(JSON.stringify(error), /PARTIAL_SENTINEL|partial/u);
  });

  await test("126 with absolute paths and sensitive input returns no raw stream text", async () => {
    const { broker } = createBroker({
      exitCode: 126,
      stdout: PARTIAL,
      stderr: `${PRIVATE_PATH} token=private-sensitive-input ${DIAG}`,
    });
    let error = null;
    try { await broker.runPowerShell("fixture.ps1", []); } catch (caught) { error = caught; }
    assert.equal(error?.code, "owned_process_descendants_reclaimed");
    assert.deepEqual(error.details, ["owned_process_descendant_cleanup", "descendants_reclaimed"]);
    assert.doesNotMatch(JSON.stringify(error), /DIAG_SENTINEL|PARTIAL_SENTINEL|private-sensitive-input|customer|secret\.json|C:\\\\|partial/u);
  });

  const cleanupCases = [
    [125, "parent_channel_closed"],
    [127, "supervisor_failed"],
    [128, "owned_profile_cleanup_failed"],
    [129, "owned_output_drain_failed"],
  ];
  for (const [exitCode, cleanupCode] of cleanupCases) {
    await test(`normal close code ${exitCode} returns only controlled cleanup classification`, async () => {
      const { broker } = createBroker({
        exitCode,
        stdout: PARTIAL,
        stderr: `${DIAG} ${PRIVATE_PATH} ${PARTIAL}`,
      });
      let error = null;
      try { await broker.runPowerShell("fixture.ps1", []); } catch (caught) { error = caught; }
      assert.equal(error?.code, "cleanup_failed");
      assert.deepEqual(error.details, ["owned_process_cleanup", cleanupCode]);
      assert.equal(error.message, "Workbench 子进程治理失败");
      const serialized = JSON.stringify(error);
      assert.doesNotMatch(serialized, /DIAG_SENTINEL|PARTIAL_SENTINEL|private|customer|partial/u);
    });
  }

  await test("normal business failure retains safe diagnostic text", async () => {
    const { broker } = createBroker({ exitCode: 1, stderr: "safe business diagnostic: column missing" });
    let error = null;
    try { await broker.runPowerShell("fixture.ps1", []); } catch (caught) { error = caught; }
    assert.equal(error?.code, "analysis_failed");
    assert.deepEqual(error.details, ["safe business diagnostic: column missing"]);
  });

  await test("timeout cleanup code turns raw streams into controlled status", async () => {
    const clock = new FakeClock();
    const target = createBroker({
      clock,
      timeoutMs: 1_000,
      stdout: PARTIAL,
      stderr: `${DIAG} ${PRIVATE_PATH}`,
      emitClose: false,
      onKill: (child) => { child.emitExit(129); child.emitClose(129); return true; },
    });
    const promise = target.broker.runPowerShell("fixture.ps1", []);
    const rejection = assert.rejects(promise, (error) => {
      assert.equal(error.code, "cleanup_failed");
      assert.deepEqual(error.details, ["owned_process_cleanup_after_timeout", "owned_output_drain_failed", "direct_supervisor_fallback"]);
      assert.doesNotMatch(JSON.stringify(error), /DIAG_SENTINEL|PARTIAL_SENTINEL|private|customer|partial/u);
      return true;
    });
    await clock.flush();
    await clock.advance(1_000);
    await clock.advance(8_000);
    await rejection;
    assert.equal(target.child.killCalls, 1);
  });

  await test("timeout followed by 126 keeps analysis_timeout and records reclaimed descendants", async () => {
    const clock = new FakeClock();
    const target = createBroker({
      clock,
      timeoutMs: 1_000,
      stdout: PARTIAL,
      stderr: `${DIAG} ${PRIVATE_PATH} private-sensitive-input`,
      emitClose: false,
      onKill: (child) => { child.emitExit(126); child.emitClose(126); return true; },
    });
    const promise = target.broker.runPowerShell("fixture.ps1", []);
    const rejection = assert.rejects(promise, (error) => {
      assert.equal(error.code, "analysis_timeout");
      assert.equal(error.message, "Workbench 分析超时，未生成图表");
      assert.deepEqual(error.details, [
        "owned_process_descendant_cleanup",
        "descendants_reclaimed",
        "direct_supervisor_fallback",
      ]);
      assert.doesNotMatch(JSON.stringify(error), /DIAG_SENTINEL|PARTIAL_SENTINEL|private-sensitive-input|customer|secret\.json|C:\\\\|partial/u);
      return true;
    });
    await clock.flush();
    await clock.advance(1_000);
    await clock.advance(8_000);
    await rejection;
    assert.equal(target.child.killCalls, 1);
  });

  await test("timeout with unconfirmed termination exposes stable lifecycle reasons only", async () => {
    const clock = new FakeClock();
    const target = createBroker({
      clock,
      timeoutMs: 1_000,
      stdout: PARTIAL,
      stderr: `${DIAG} ${PRIVATE_PATH}`,
      emitClose: false,
      onKill: () => true,
    });
    const promise = target.broker.runPowerShell("fixture.ps1", []);
    const rejection = assert.rejects(promise, (error) => {
      assert.equal(error.code, "cleanup_failed");
      assert.deepEqual(error.details, ["owned_process_cleanup_exception_after_timeout", "cleanup_failed", "close_confirmation_timeout"]);
      assert.equal(error.message, "Workbench 分析超时后的子进程清理失败");
      assert.doesNotMatch(JSON.stringify(error), /DIAG_SENTINEL|PARTIAL_SENTINEL|private|customer|partial|9000|8000/u);
      return true;
    });
    await clock.flush();
    await clock.advance(1_000);
    await clock.advance(16_000);
    await rejection;
    assert.equal(target.child.killCalls, 1);
    target.child.emitExit(137);
    target.child.emitClose(137);
  });

  console.log("Broker cleanup-error boundary regression: PASS");
} finally {
  rmSync(testRoot, { recursive: true, force: true });
}
