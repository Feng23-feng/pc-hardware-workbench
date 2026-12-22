import assert from "node:assert/strict";
import { EventEmitter } from "node:events";
import {
  mkdirSync,
  mkdtempSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { PassThrough } from "node:stream";
import {
  OwnedProcess,
  ProcessLifecycleError,
  spawnInOwnedJob,
} from "../scripts/process-lifecycle.mjs";
import { TelemetryBroker } from "../telemetry-broker.mjs";
import {
  launchManagedBrowser,
} from "../../../tools/lib/browser-lifecycle.mjs";

const testRoot = mkdtempSync(join(tmpdir(), "pchw-r2-clock-tests-"));

class FakeClock {
  constructor() {
    this.now = 0;
    this.nextId = 1;
    this.timers = new Map();
  }

  setTimeout(callback, milliseconds) {
    const id = this.nextId++;
    this.timers.set(id, { id, at: this.now + Number(milliseconds), callback });
    return { id, unref() {} };
  }

  clearTimeout(handle) {
    if (handle && typeof handle.id === "number") this.timers.delete(handle.id);
  }

  async flush() {
    for (let index = 0; index < 8; index += 1) await Promise.resolve();
  }

  async advance(milliseconds) {
    const target = this.now + milliseconds;
    for (;;) {
      let next = null;
      for (const timer of this.timers.values()) {
        if (timer.at <= target && (!next || timer.at < next.at || (timer.at === next.at && timer.id < next.id))) {
          next = timer;
        }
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

let nextPid = 610_000;

class FakeOwnedChild extends EventEmitter {
  constructor(clock, { onKill = null } = {}) {
    super();
    this.pid = nextPid += 1;
    this.exitCode = null;
    this.signalCode = null;
    this.killCalls = 0;
    this.clock = clock;
    this.onKill = onKill;
    this.stdin = {
      destroyed: false,
      endCalls: 0,
      end: () => {
        if (this.stdin.destroyed) return;
        this.stdin.destroyed = true;
        this.stdin.endCalls += 1;
      },
    };
    this.stdout = new PassThrough();
    this.stderr = new PassThrough();
  }

  kill() {
    this.killCalls += 1;
    if (this.onKill) return this.onKill(this);
    return true;
  }

  emitExit(code = 0, signal = null) {
    if (this.exitCode !== null || this.signalCode !== null) return;
    this.exitCode = code;
    this.signalCode = signal;
    this.emit("exit", code, signal);
  }

  emitClose(code = this.exitCode ?? 0, signal = this.signalCode ?? null) {
    if (this.exitCode === null && this.signalCode === null) {
      this.exitCode = code;
      this.signalCode = signal;
    }
    this.stdout.end();
    this.stderr.end();
    this.emit("close", code, signal);
  }
}

function newOwned(options = {}) {
  const clock = new FakeClock();
  const child = new FakeOwnedChild(clock, options.childOptions);
  const owned = new OwnedProcess(child, {
    jobId: "clock-fixture",
    metadataPath: "",
    cleanupTimeoutMs: options.cleanupTimeoutMs ?? 8_000,
    finalConfirmationTimeoutMs: options.finalConfirmationTimeoutMs ?? options.cleanupTimeoutMs ?? 8_000,
    clock,
  });
  return { clock, child, owned };
}

async function test(name, callback) {
  await callback();
  console.log(`PASS ${name}`);
}

try {
  await test("normal fast exit and close", async () => {
    const { clock, child, owned } = newOwned();
    const waiting = owned.waitForCloseWithin(2_000);
    child.emitExit(0);
    child.emitClose(0);
    assert.deepEqual(await waiting, { exited: true, result: { code: 0, signal: null } });
    assert.equal(owned.closed, true);
    assert.deepEqual(await owned.terminateOwnedTree(), { exited: true, forced: false });
    assert.equal(child.stdin.endCalls, 0);
    assert.equal(clock.timers.size, 0);
  });

  await test("EOF normal recovery uses a deadline that starts on request", async () => {
    const { clock, child, owned } = newOwned({ cleanupTimeoutMs: 5_000 });
    const termination = owned.terminateOwnedTree();
    assert.equal(child.stdin.endCalls, 1);
    await clock.advance(4_999);
    assert.equal(child.killCalls, 0);
    child.emitExit(125);
    child.emitClose(125);
    const result = await termination;
    assert.equal(result.exited, true);
    assert.equal(result.forced, false);
    assert.equal(owned.closeResult.code, 125);
    assert.equal(child.killCalls, 0);
  });

  await test("configured cleanupTimeoutMs expires instead of a fixed ten-minute timer", async () => {
    const { clock, child, owned } = newOwned({ cleanupTimeoutMs: 1_234, finalConfirmationTimeoutMs: 2_000 });
    child.onKill = () => true;
    let settled = false;
    const termination = owned.terminateOwnedTree().then(
      (value) => { settled = true; return value; },
      (error) => { settled = true; throw error; },
    );
    void termination.catch(() => {});
    await clock.advance(1_233);
    assert.equal(child.killCalls, 0);
    assert.equal(settled, false);
    await clock.advance(1);
    assert.equal(child.killCalls, 1);
    assert.equal(settled, false, "force kill must await independent close confirmation");
    await clock.advance(1_999);
    assert.equal(settled, false);
    await clock.advance(1);
    await assert.rejects(termination, (error) => error instanceof ProcessLifecycleError && error.code === "cleanup_failed");
    child.emitClose(137);
    await clock.flush();
  });

  await test("unresponsive supervisor is forced at the cleanup deadline", async () => {
    const { clock, child, owned } = newOwned({ cleanupTimeoutMs: 8_000, finalConfirmationTimeoutMs: 1_000 });
    child.onKill = () => true;
    const termination = owned.terminateOwnedTree();
    const rejection = assert.rejects(termination, (error) => error.details.includes("close_confirmation_timeout"));
    await clock.advance(7_999);
    assert.equal(child.killCalls, 0);
    await clock.advance(1);
    assert.equal(child.killCalls, 1);
    await clock.advance(1_000);
    await rejection;
    child.emitExit(137);
    child.emitClose(137);
    assert.equal(owned.closed, true);
  });

  await test("force kill followed by immediate close", async () => {
    const { clock, child, owned } = newOwned({ cleanupTimeoutMs: 500 });
    child.onKill = () => {
      child.emitExit(137);
      child.emitClose(137);
      return true;
    };
    const termination = owned.terminateOwnedTree();
    await clock.advance(500);
    const result = await termination;
    assert.deepEqual(result, { exited: true, forced: true });
    assert.deepEqual(owned.closeResult, { code: 137, signal: null });
    assert.equal(child.killCalls, 1);
    assert.equal(clock.timers.size, 0);
  });

  await test("force kill followed by delayed close within final confirmation", async () => {
    const { clock, child, owned } = newOwned({ cleanupTimeoutMs: 500, finalConfirmationTimeoutMs: 2_000 });
    child.onKill = () => {
      clock.setTimeout(() => {
        child.emitExit(137);
        child.emitClose(137);
      }, 1_500);
      return true;
    };
    let settled = false;
    const termination = owned.terminateOwnedTree().then((value) => { settled = true; return value; });
    await clock.advance(500);
    assert.equal(child.killCalls, 1);
    assert.equal(settled, false);
    await clock.advance(1_499);
    assert.equal(settled, false);
    await clock.advance(1);
    const result = await termination;
    assert.equal(result.forced, true);
    assert.equal(owned.closeResult.code, 137);
  });

  await test("force kill followed by no close fails explicitly and keeps observing late close", async () => {
    const { clock, child, owned } = newOwned({ cleanupTimeoutMs: 500, finalConfirmationTimeoutMs: 750 });
    child.onKill = () => true;
    const termination = owned.terminateOwnedTree();
    const rejection = assert.rejects(termination, (error) => error.code === "cleanup_failed");
    await clock.advance(1_250);
    await rejection;
    assert.equal(child.killCalls, 1);
    const late = owned.waitForCloseWithin(1_000);
    child.emitExit(137);
    await clock.advance(10);
    child.emitClose(137);
    assert.deepEqual(await late, { exited: true, result: { code: 137, signal: null } });
    assert.equal((await owned.terminateOwnedTree()).forced, true);
    assert.equal(child.killCalls, 1, "a late confirmed close must not trigger another kill");
  });

  await test("exit before close never bypasses the caller wait timeout", async () => {
    const { clock, child, owned } = newOwned();
    child.emitExit(0);
    assert.equal(owned.exited, true);
    assert.equal(owned.closed, false);
    let settled = false;
    const bounded = owned.waitForCloseWithin(100).then((value) => { settled = true; return value; });
    await clock.advance(99);
    assert.equal(settled, false);
    await clock.advance(1);
    assert.deepEqual(await bounded, { exited: false });
    assert.equal(owned.closed, false);
    const late = owned.waitForClose();
    child.emitClose(0);
    assert.deepEqual(await late, { code: 0, signal: null });
  });

  await test("normal task running longer than ten simulated minutes has no cleanup timer", async () => {
    const { clock, child, owned } = newOwned({ cleanupTimeoutMs: 8_000 });
    assert.equal(clock.timers.size, 0);
    await clock.advance(10 * 60 * 1000 + 123_456);
    assert.equal(child.stdin.endCalls, 0);
    assert.equal(child.killCalls, 0);
    assert.equal(owned.closed, false);
    assert.equal(clock.timers.size, 0);
    const close = owned.waitForClose();
    child.emitExit(0);
    child.emitClose(0);
    assert.deepEqual(await close, { code: 0, signal: null });
  });

  await test("repeated and concurrent cleanup calls share one in-flight request", async () => {
    const { clock, child, owned } = newOwned({ cleanupTimeoutMs: 500 });
    child.onKill = () => {
      child.emitExit(137);
      child.emitClose(137);
      return true;
    };
    const first = owned.terminateOwnedTree();
    const second = owned.terminateOwnedTree();
    const third = owned.terminateOwnedTree();
    assert.equal(first, second);
    assert.equal(second, third);
    assert.equal(child.stdin.endCalls, 1);
    await clock.advance(500);
    const results = await Promise.all([first, second, third]);
    assert.equal(child.killCalls, 1);
    assert.equal(results[0], results[1]);
    assert.equal(results[1], results[2]);
    const after = await owned.terminateOwnedTree();
    assert.equal(after, results[0]);
    assert.equal(child.stdin.endCalls, 1);
    assert.equal(child.killCalls, 1);
  });

  await test("Browser close path applies cleanupTimeoutMs and final close confirmation", async () => {
    const clock = new FakeClock();
    let fakeChild = null;
    class FakeWebSocket {
      static OPEN = 1;
      static CLOSED = 3;
      constructor() {
        this.readyState = 0;
        this.listeners = new Map();
        queueMicrotask(() => {
          this.readyState = FakeWebSocket.OPEN;
          this.emit("open", {});
        });
      }
      addEventListener(type, listener) {
        const list = this.listeners.get(type) || [];
        list.push(listener);
        this.listeners.set(type, list);
      }
      emit(type, event) {
        for (const listener of [...(this.listeners.get(type) || [])]) listener(event);
      }
      send(value) {
        const message = JSON.parse(value);
        queueMicrotask(() => this.emit("message", {
          data: JSON.stringify({ id: message.id, error: { message: "simulated browser close hang" } }),
        }));
      }
      close() {
        if (this.readyState === FakeWebSocket.CLOSED) return;
        this.readyState = FakeWebSocket.CLOSED;
        this.emit("close", { code: 1000, reason: "closed" });
      }
    }
    const fakeSpawn = (_command, _args, options) => {
      const specification = JSON.parse(Buffer.from(options.env.PCWB_JOB_SPEC_B64, "base64").toString("utf8"));
      const child = new FakeOwnedChild(clock, {
        onKill: (value) => {
          clock.setTimeout(() => {
            value.emitExit(137);
            value.emitClose(137);
          }, 750);
          return true;
        },
      });
      const userData = specification.Arguments.find((value) => value.startsWith("--user-data-dir=")).slice("--user-data-dir=".length);
      mkdirSync(userData, { recursive: true });
      writeFileSync(join(userData, "DevToolsActivePort"), "9222\n/devtools/browser/clock-fixture\n", "utf8");
      writeFileSync(specification.MetadataPath, JSON.stringify({
        schemaVersion: 1,
        jobId: specification.JobId,
        supervisorPid: child.pid,
        targetPid: child.pid + 10_000,
        executableName: "fake-browser.exe",
      }), "utf8");
      fakeChild = child;
      queueMicrotask(() => child.emit("spawn"));
      return child;
    };
    const guard = { resources: new Set(), cleanupFailure: null, registerResource(resource) { this.resources.add(resource); return resource; }, unregisterResource(resource) { this.resources.delete(resource); }, markCleanupFailure(error) { this.cleanupFailure = error; }, installSignalHandlers() {} };
    const session = await launchManagedBrowser({
      executable: "C:\\fake-browser.exe",
      existsSync: () => true,
      tempRoot: testRoot,
      tempPrefix: "r2-browser-",
      installSignalHandlers: false,
      guard,
      WebSocketImpl: FakeWebSocket,
      spawnImpl: fakeSpawn,
      shutdownTimeoutMs: 4_000,
      finalConfirmationTimeoutMs: 2_000,
      startupTimeoutMs: 20_000,
      profileCleanupTimeoutMs: 1_000,
      clock,
    });
    const closing = session.close();
    await clock.flush();
    await clock.advance(3_999);
    assert.equal(fakeChild.stdin.endCalls, 0);
    await clock.advance(1);
    assert.equal(fakeChild.stdin.endCalls, 1, "pre-close wait timeout reached");
    await clock.advance(3_999);
    assert.equal(fakeChild.killCalls, 0);
    await clock.advance(1);
    assert.equal(fakeChild.killCalls, 1);
    await clock.advance(750);
    const report = await closing;
    assert.equal(report.ownedProcess.forcedTreeTermination, true);
    assert.equal(report.profileRemoved, true);
    assert.equal(guard.cleanupFailure, null);
  });

  await test("Broker timeout path uses the owned cleanup deadline and force confirmation", async () => {
    const clock = new FakeClock();
    const brokerRoot = join(testRoot, "broker-clock");
    const attachmentRoot = join(brokerRoot, "attachments");
    const artifactRoot = join(brokerRoot, "artifacts");
    mkdirSync(attachmentRoot, { recursive: true });
    mkdirSync(artifactRoot, { recursive: true });
    let fakeChild = null;
    const fakeSpawn = () => {
      const child = new FakeOwnedChild(clock, {
        onKill: (value) => {
          value.emitExit(125);
          value.emitClose(125);
          return true;
        },
      });
      fakeChild = child;
      queueMicrotask(() => child.emit("spawn"));
      return child;
    };
    const broker = new TelemetryBroker({
      attachmentRoot,
      artifactRoot,
      scriptsDir: join(testRoot, "scripts"),
      timeoutMs: 1_000,
      spawnImpl: fakeSpawn,
      clock,
    });
    const result = broker.runPowerShell("clock-fixture.ps1", []);
    const rejection = assert.rejects(result, (error) => error.code === "analysis_timeout");
    await clock.flush();
    await clock.advance(999);
    assert.equal(fakeChild.stdin.endCalls, 0);
    await clock.advance(1);
    assert.equal(fakeChild.stdin.endCalls, 1);
    await clock.advance(7_999);
    assert.equal(fakeChild.killCalls, 0);
    await clock.advance(1);
    assert.equal(fakeChild.killCalls, 1);
    await rejection;
    assert.equal(clock.timers.size, 0);
  });

  console.log("Owned-process deterministic clock regression: PASS");
} finally {
  rmSync(testRoot, { recursive: true, force: true });
}
