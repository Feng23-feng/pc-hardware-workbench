import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { once, EventEmitter } from "node:events";
import {
  existsSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  rmSync,
  statSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { PassThrough } from "node:stream";
import {
  BrowserLifecycleError,
  BrowserPage,
  CdpConnection,
  ManagedBrowserSession,
  ResourceLifecycleGuard,
  launchManagedBrowser,
  removeOwnedDirectory,
  validateBrowserOwnershipMetadata,
} from "../lib/browser-lifecycle.mjs";
import {
  createSpawnReadyPromise,
  spawnInOwnedJob,
} from "../../skill/pc-hardware-workbench/scripts/process-lifecycle.mjs";

const powershell = join(
  process.env.SystemRoot || "C:\\Windows",
  "System32",
  "WindowsPowerShell",
  "v1.0",
  "powershell.exe",
);
const testRoot = mkdtempSync(join(tmpdir(), "pchw-browser-lifecycle-tests-"));
const trackedSynthetic = new Set();
const trackedOwned = new Set();

class FakeWebSocket {
  static OPEN = 1;
  static CLOSED = 3;
  static sockets = [];
  static autoOpen = false;
  static onBrowserClose = null;

  constructor(url) {
    this.url = url;
    this.readyState = 0;
    this.listeners = new Map();
    this.sent = [];
    FakeWebSocket.sockets.push(this);
    if (FakeWebSocket.autoOpen) {
      this.readyState = FakeWebSocket.OPEN;
      queueMicrotask(() => this.emit("open"));
    }
  }

  addEventListener(type, listener) {
    const values = this.listeners.get(type) || [];
    values.push(listener);
    this.listeners.set(type, values);
  }

  emit(type, event = {}) {
    for (const listener of [...(this.listeners.get(type) || [])]) listener(event);
  }

  send(value) {
    if (this.readyState !== FakeWebSocket.OPEN) throw new Error("socket is not open");
    const message = JSON.parse(value);
    this.sent.push(message);
    if (message.method === "Browser.close" && FakeWebSocket.onBrowserClose) {
      const handler = FakeWebSocket.onBrowserClose;
      queueMicrotask(() => handler(this, message));
    }
  }

  close() {
    if (this.readyState === FakeWebSocket.CLOSED) return;
    this.readyState = FakeWebSocket.CLOSED;
    this.emit("close", { code: 1000, reason: "closed" });
  }
}

let nextFakePid = 490_000;

class FakeOwnedChild extends EventEmitter {
  constructor(specification, { writeMetadata }) {
    super();
    this.pid = nextFakePid += 1;
    this.jobId = specification.JobId;
    this.stdin = new PassThrough();
    this.stdout = new PassThrough();
    this.stderr = new PassThrough();
    this.exitCode = null;
    this.signalCode = null;
    this.stdin.on("finish", () => this.finish(125, null));

    const userDataArgument = specification.Arguments.find((value) => value.startsWith("--user-data-dir="));
    const userDataDirectory = userDataArgument?.slice("--user-data-dir=".length);
    if (!userDataDirectory) throw new Error("Fake browser did not receive an owned user-data-dir.");
    if (writeMetadata && specification.MetadataPath) {
      writeFileSync(specification.MetadataPath, JSON.stringify({
        schemaVersion: 1,
        jobId: specification.JobId,
        supervisorPid: this.pid,
        targetPid: this.pid + 10_000,
        executableName: "fake-browser.exe",
        startedAt: new Date().toISOString(),
        argumentCount: specification.Arguments.length,
      }) + "\n", "utf8");
    }
    // Emulate Chromium replacing the contents of its private user-data-dir.
    rmSync(userDataDirectory, { recursive: true, force: true });
    mkdirSync(userDataDirectory, { recursive: true });
    writeFileSync(join(userDataDirectory, "Local State"), "{}\n", "utf8");
    writeFileSync(join(userDataDirectory, "DevToolsActivePort"), "9222\n/devtools/browser/fake-owned-browser\n", "utf8");
    queueMicrotask(() => this.emit("spawn"));
  }

  kill() {
    this.finish(1, null);
  }

  finish(code, signal) {
    if (this.exitCode !== null || this.signalCode !== null) return;
    this.exitCode = code;
    this.signalCode = signal;
    this.emit("close", code, signal);
  }
}

function createFakeBrowserSpawn({ writeMetadata = true } = {}) {
  return (_command, _args, spawnOptions) => {
    const specification = JSON.parse(
      Buffer.from(spawnOptions.env.PCWB_JOB_SPEC_B64, "base64").toString("utf8"),
    );
    const child = new FakeOwnedChild(specification, { writeMetadata });
    FakeWebSocket.onBrowserClose = (socket, message) => {
      socket.emit("message", { data: JSON.stringify({ id: message.id, result: {} }) });
      socket.close();
      child.finish(0, null);
    };
    return child;
  };
}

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

function spawnPowerShell(scriptPath) {
  return spawn(powershell, ["-NoProfile", "-File", scriptPath], {
    stdio: "ignore",
    windowsHide: true,
  });
}

async function stopSynthetic(child) {
  if (!child || child.exitCode !== null || child.signalCode !== null) return;
  try { child.kill(); } catch {}
  await Promise.race([
    once(child, "close"),
    new Promise((resolvePromise) => setTimeout(resolvePromise, 5_000)),
  ]);
  trackedSynthetic.delete(child);
}

try {
  // CdpConnection: normal request/response, timeout, late response, close.
  {
    FakeWebSocket.sockets.length = 0;
    const normal = new CdpConnection("ws://fake/normal", { WebSocketImpl: FakeWebSocket });
    const opened = normal.open(200);
    const socket = FakeWebSocket.sockets.at(-1);
    socket.readyState = FakeWebSocket.OPEN;
    socket.emit("open");
    await opened;
    const pending = normal.send("Runtime.evaluate", { expression: "1+1" }, { timeoutMs: 500 });
    const request = socket.sent.at(-1);
    socket.emit("message", { data: JSON.stringify({ id: request.id, result: { result: { value: 2 } } }) });
    assert.equal((await pending).result.value, 2);
    normal.close();
    assert.equal(normal.closed, true);

    const timeoutSocket = new CdpConnection("ws://fake/none", { WebSocketImpl: FakeWebSocket });
    await assert.rejects(timeoutSocket.open(40), (error) => error.code === "cdp_connect_timeout");
    const timeoutConnection = new CdpConnection("ws://fake/send", { WebSocketImpl: FakeWebSocket });
    const timeoutOpen = timeoutConnection.open(200);
    const s = FakeWebSocket.sockets.at(-1);
    s.readyState = FakeWebSocket.OPEN;
    s.emit("open");
    await timeoutOpen;
    const slow = timeoutConnection.send("Runtime.evaluate", {}, { timeoutMs: 35 });
    await assert.rejects(slow, (error) => error.code === "cdp_command_timeout");
    const slowId = s.sent.at(-1).id;
    // A late response after timeout is ignored and cannot complete twice.
    s.emit("message", { data: JSON.stringify({ id: slowId, result: { late: true } }) });
    const closedPending = timeoutConnection.send("Page.enable", {}, { timeoutMs: 5_000 });
    s.close();
    await assert.rejects(closedPending, (error) => error.code === "cdp_connection_closed");
  }

  // Page load/event timeout and close behavior are bounded before any browser
  // transport can hang a caller indefinitely.
  {
    const fakeSession = {
      state: "open",
      options: { commandTimeoutMs: 100, navigationTimeoutMs: 45 },
      connection: {
        closed: false,
        onEvent: () => () => {},
        send: async () => ({}),
      },
    };
    const page = new BrowserPage(fakeSession, { targetId: "target", sessionId: "session" });
    const started = Date.now();
    await assert.rejects(page.navigate("http://example.invalid", { timeoutMs: 45 }), (error) => error.code === "page_event_timeout");
    assert.ok(Date.now() - started < 1_000);
    page.closed = true;
    await assert.rejects(async () => page.send("Runtime.evaluate", {}), (error) => error.code === "cdp_page_closed");

    const sendFailureSession = {
      state: "open",
      options: { commandTimeoutMs: 100, navigationTimeoutMs: 5_000 },
      connection: {
        closed: false,
        onEvent: () => () => {},
        send: async () => { throw new BrowserLifecycleError("cdp_send_failed", "simulated send failure"); },
      },
    };
    const failingPage = new BrowserPage(sendFailureSession, { targetId: "target-2", sessionId: "session-2" });
    await assert.rejects(failingPage.navigate("http://example.invalid"), (error) => error.code === "cdp_send_failed");
    assert.equal(failingPage.waiters.size, 0, "failed navigation must cancel its load-event waiter");
  }

  // The real supervisor writes ownership metadata while Chromium may freely
  // replace its user-data-dir. The metadata must live outside that directory,
  // identify this exact job and supervisor, and make cleanup auditable.
  {
    FakeWebSocket.autoOpen = true;
    const guard = new ResourceLifecycleGuard();
    const session = await launchManagedBrowser({
      executable: "C:\\fake-browser.exe",
      existsSync: () => true,
      tempRoot: testRoot,
      tempPrefix: "owned-simulated-",
      installSignalHandlers: false,
      guard,
      WebSocketImpl: FakeWebSocket,
      spawnImpl: createFakeBrowserSpawn(),
      startupTimeoutMs: 1_500,
      shutdownTimeoutMs: 1_000,
      profileCleanupTimeoutMs: 1_000,
    });
    const profileDirectory = session.profileDirectory;
    assert.equal(session.userDataDirectory, join(profileDirectory, "profile"));
    assert.equal(session.metadata.jobId, session.ownedProcess.jobId);
    assert.equal(session.metadata.supervisorPid, session.ownedProcess.pid);
    assert.equal(Number.isInteger(session.metadata.targetPid), true);
    assert.equal(existsSync(join(profileDirectory, "browser-owner.json")), true);
    assert.equal(existsSync(join(session.userDataDirectory, "browser-owner.json")), false);
    assert.equal(existsSync(join(session.userDataDirectory, "DevToolsActivePort")), true);
    const beforeConcurrent = readdirSync(testRoot).filter((name) => name.startsWith("owned-simulated-")).length;
    await assert.rejects(launchManagedBrowser({
      executable: "C:\\fake-browser.exe",
      existsSync: () => true,
      tempRoot: testRoot,
      tempPrefix: "owned-simulated-",
      installSignalHandlers: false,
      guard,
      WebSocketImpl: FakeWebSocket,
      spawnImpl: createFakeBrowserSpawn(),
    }), (error) => error.code === "concurrent_browser_session");
    assert.equal(
      readdirSync(testRoot).filter((name) => name.startsWith("owned-simulated-")).length,
      beforeConcurrent,
      "a rejected concurrent launch must remove its newly allocated container",
    );
    const report = await session.close({ timeoutMs: 1_000 });
    assert.equal(report.profileRemoved, true);
    assert.equal(report.userDataDirectory, join(profileDirectory, "profile"));
    assert.equal(report.ownedProcess.targetPid, session.metadata.targetPid);
    assert.equal(existsSync(profileDirectory), false);
    assert.equal(guard.resources.size, 0);
    assert.equal(guard.cleanupFailure, null);
    FakeWebSocket.autoOpen = false;
    FakeWebSocket.onBrowserClose = null;
  }

  // Missing or mismatched ownership metadata is a hard startup failure. The
  // owned fake process is terminated and its complete resource is removed.
  {
    FakeWebSocket.autoOpen = true;
    const guard = new ResourceLifecycleGuard();
    let missingError = null;
    try {
      await launchManagedBrowser({
        executable: "C:\\fake-browser.exe",
        existsSync: () => true,
        tempRoot: testRoot,
        tempPrefix: "owned-metadata-missing-",
        installSignalHandlers: false,
        guard,
        WebSocketImpl: FakeWebSocket,
        spawnImpl: createFakeBrowserSpawn({ writeMetadata: false }),
        startupTimeoutMs: 220,
        shutdownTimeoutMs: 250,
        profileCleanupTimeoutMs: 1_000,
      });
    } catch (error) {
      missingError = error;
    }
    assert.equal(missingError?.code, "browser_ownership_metadata_timeout");
    assert.equal(readdirSync(testRoot).filter((name) => name.startsWith("owned-metadata-missing-")).length, 0);
    assert.equal(guard.resources.size, 0);
    assert.equal(guard.cleanupFailure, null);

    const validMetadata = {
      schemaVersion: 1,
      jobId: "job-a",
      supervisorPid: 42,
      targetPid: 43,
      executableName: "browser.exe",
    };
    assert.equal(validateBrowserOwnershipMetadata(validMetadata, { jobId: "job-a", supervisorPid: 42 }), validMetadata);
    assert.throws(
      () => validateBrowserOwnershipMetadata(validMetadata, { jobId: "job-b", supervisorPid: 42 }),
      (error) => error.code === "browser_ownership_metadata_mismatch",
    );
    assert.throws(
      () => validateBrowserOwnershipMetadata(validMetadata, { jobId: "job-a", supervisorPid: 99 }),
      (error) => error.code === "browser_ownership_metadata_mismatch",
    );
    assert.throws(
      () => validateBrowserOwnershipMetadata({ ...validMetadata, targetPid: 0 }, { jobId: "job-a", supervisorPid: 42 }),
      (error) => error.code === "browser_ownership_metadata_invalid",
    );
    FakeWebSocket.autoOpen = false;
    FakeWebSocket.onBrowserClose = null;
  }

  // Startup failure uses a real PowerShell process only (no browser), exits
  // within a deadline and removes its owned profile directory.
  {
    const guard = new ResourceLifecycleGuard();
    let startupError = null;
    try {
      await launchManagedBrowser({
        executable: powershell,
        tempRoot: testRoot,
        tempPrefix: "owned-startup-",
        startupTimeoutMs: 4_000,
        shutdownTimeoutMs: 2_000,
        profileCleanupTimeoutMs: 3_000,
        installSignalHandlers: false,
        guard,
      });
    } catch (error) {
      startupError = error;
    }
    assert.ok(startupError instanceof BrowserLifecycleError);
    assert.ok(["browser_exited_during_startup", "browser_start_timeout", "browser_exit_during_startup"].includes(startupError.code));
    assert.equal(readdirSync(testRoot).filter((name) => name.startsWith("owned-startup-")).length, 0);
    assert.equal(guard.resources.size, 0);
    assert.equal(guard.cleanupFailure, null);

    await assert.rejects(launchManagedBrowser({
      executable: join(testRoot, "missing-browser.exe"),
      tempRoot: testRoot,
      tempPrefix: "owned-missing-",
      installSignalHandlers: false,
      guard,
    }), (error) => error.code === "browser_not_found");
    assert.equal(readdirSync(testRoot).filter((name) => name.startsWith("owned-missing-")).length, 0);
  }

  // Transport loss after startup triggers one background idempotent close,
  // terminates the owned synthetic process tree and removes its fixture profile.
  {
    const profileDirectory = mkdtempSync(join(testRoot, "owned-abnormal-"));
    const metadataPath = join(testRoot, "abnormal-owner.json");
    const targetScript = join(testRoot, "abnormal-target.ps1");
    writeFileSync(targetScript, "Start-Sleep -Seconds 120\r\n", "utf8");
    const owned = spawnInOwnedJob({
      command: powershell,
      args: ["-NoProfile", "-File", targetScript],
      cleanupDirectory: profileDirectory,
      cleanupRoot: testRoot,
      cleanupPrefix: "owned-abnormal-",
      metadataPath,
      cleanupTimeoutMs: 3_000,
    });
    trackedOwned.add(owned);
    await createSpawnReadyPromise(owned);
    await waitFor(() => existsSync(metadataPath), 5_000, "abnormal owner metadata");
    const metadata = JSON.parse(readFileSync(metadataPath, "utf8"));
    let onClosed = null;
    let closeCalls = 0;
    const connection = {
      closed: false,
      onClosed(listener) { onClosed = listener; return () => { onClosed = null; }; },
      async send() { return {}; },
      close() { closeCalls += 1; this.closed = true; },
    };
    const guard = new ResourceLifecycleGuard();
    const resource = guard.registerResource({ profileDirectory, ownedProcess: owned, session: null });
    const session = new ManagedBrowserSession({
      ownedProcess: owned,
      profileDirectory,
      cleanupRoot: testRoot,
      cleanupPrefix: "owned-abnormal-",
      connection,
      metadata,
      guard,
      resource,
      options: {
        commandTimeoutMs: 250,
        navigationTimeoutMs: 250,
        shutdownTimeoutMs: 350,
        profileCleanupTimeoutMs: 2_000,
        maximumPages: 2,
      },
    });
    resource.session = session;
    connection.closed = true;
    onClosed(new BrowserLifecycleError("cdp_connection_closed", "simulated transport loss"));
    const report = await session.close({ reason: "normal" });
    assert.equal(report.reason, "browser_connection_closed");
    assert.equal(report.profileRemoved, true);
    assert.equal(session.state, "closed");
    assert.equal(existsSync(profileDirectory), false);
    await waitFor(() => !processExists(metadata.targetPid), 5_000, "abnormal synthetic target exit");
    assert.ok(closeCalls >= 1);
    assert.equal(guard.resources.size, 0);
    trackedOwned.delete(owned);
  }

  // Occupied directory: cleanup failure is visible, the external lock holder is
  // untouched, and the guard blocks any subsequent browser launch.
  {
    const ready = join(testRoot, "browser-lock-ready.txt");
    const profileDirectory = mkdtempSync(join(testRoot, "owned-locked-browser-"));
    const held = join(profileDirectory, "held.txt");
    writeFileSync(held, "locked", "utf8");
    const lockScript = join(testRoot, "browser-lock.ps1");
    writeFileSync(lockScript, [
      `$stream = [IO.File]::Open('${held.replaceAll("'", "''")}','Open','ReadWrite','None')`,
      `[IO.File]::WriteAllText('${ready.replaceAll("'", "''")}','ready')`,
      "try { Start-Sleep -Seconds 120 } finally { $stream.Dispose() }",
    ].join("\r\n"), "utf8");
    const holder = spawnPowerShell(lockScript);
    trackedSynthetic.add(holder);
    await waitFor(() => existsSync(ready), 5_000, "browser lock holder ready");
    const emitter = new EventEmitter();
    const fakeOwned = {
      pid: 424242,
      jobId: "fixture-job",
      child: emitter,
      waitForCloseWithin: async () => ({ exited: true, result: { code: 0, signal: null } }),
      terminateOwnedTree: async () => ({ exited: true, forced: false }),
      waitForClose: async () => ({ code: 0, signal: null }),
    };
    const connection = {
      closed: true,
      onClosed: () => () => {},
      send: async () => ({}),
      close() { this.closed = true; },
    };
    const guard = new ResourceLifecycleGuard();
    const resource = guard.registerResource({ profileDirectory, ownedProcess: fakeOwned, session: null });
    const session = new ManagedBrowserSession({
      ownedProcess: fakeOwned,
      profileDirectory,
      cleanupRoot: testRoot,
      cleanupPrefix: "owned-locked-browser-",
      connection,
      metadata: null,
      guard,
      resource,
      options: {
        commandTimeoutMs: 100,
        navigationTimeoutMs: 100,
        shutdownTimeoutMs: 100,
        profileCleanupTimeoutMs: 250,
        maximumPages: 2,
      },
    });
    resource.session = session;
    let cleanupError = null;
    try { await session.close({ timeoutMs: 100 }); } catch (error) { cleanupError = error; }
    assert.equal(cleanupError?.code, "cleanup_failed");
    assert.equal(cleanupError.cleanup.profileRemoved, false);
    assert.equal(existsSync(profileDirectory), true);
    assert.equal(processExists(holder.pid), true);
    assert.ok(guard.cleanupFailure);
    const beforeCount = readdirSync(testRoot).filter((name) => name.startsWith("owned-blocked-")).length;
    await assert.rejects(launchManagedBrowser({
      executable: powershell,
      tempRoot: testRoot,
      tempPrefix: "owned-blocked-",
      installSignalHandlers: false,
      guard,
    }), (error) => error.code === "batch_blocked_by_cleanup_failure");
    assert.equal(readdirSync(testRoot).filter((name) => name.startsWith("owned-blocked-")).length, beforeCount);
    await stopSynthetic(holder);
    rmSync(profileDirectory, { recursive: true, force: true });
  }

  // Cleanup path validation protects a non-owned directory with a different
  // prefix, and the per-process lease prevents concurrent browser sessions.
  {
    const protectedDirectory = join(testRoot, "protected-not-owned-");
    mkdirSync(protectedDirectory);
    await assert.rejects(
      removeOwnedDirectory(protectedDirectory, testRoot, "owned-only-", 100),
      (error) => error.code === "unsafe_cleanup_path",
    );
    assert.equal(statSync(protectedDirectory).isDirectory(), true);
    const guard = new ResourceLifecycleGuard();
    const first = guard.registerResource({ profileDirectory: "one" });
    assert.throws(
      () => guard.registerResource({ profileDirectory: "two" }),
      (error) => error.code === "concurrent_browser_session",
    );
    guard.unregisterResource(first);
  }

  assert.equal(
    readdirSync(testRoot).filter((name) => name.startsWith("owned-")).length,
    0,
    "sequential fixture cleanup must not accumulate owned directories",
  );
  console.log("Browser lifecycle regression: PASS");
} finally {
  for (const owned of trackedOwned) {
    try { await owned.terminateOwnedTree(); } catch {}
    try { await owned.waitForClose(); } catch {}
  }
  for (const child of trackedSynthetic) await stopSynthetic(child);
  rmSync(testRoot, { recursive: true, force: true });
}
