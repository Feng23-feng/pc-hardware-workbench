import assert from "node:assert/strict";
import { EventEmitter } from "node:events";
import { existsSync, mkdtempSync, readdirSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { performance } from "node:perf_hooks";
import {
  BrowserLifecycleError,
  ManagedBrowserSession,
  ResourceLifecycleGuard,
  launchManagedBrowser,
  removeOwnedDirectory,
} from "../lib/browser-lifecycle.mjs";

const testRoot = mkdtempSync(join(tmpdir(), "pchw-r3-directory-tests-"));
const unhandled = [];
const onUnhandled = (reason) => unhandled.push(reason);
process.on("unhandledRejection", onUnhandled);

function deferred() {
  let resolvePromise;
  let rejectPromise;
  const promise = new Promise((resolve, reject) => {
    resolvePromise = resolve;
    rejectPromise = reject;
  });
  return { promise, resolve: resolvePromise, reject: rejectPromise };
}

async function expectCleanupFailure(promise, reason) {
  let caught = null;
  try {
    await promise;
  } catch (error) {
    caught = error;
  }
  assert.ok(caught instanceof BrowserLifecycleError);
  assert.equal(caught.code, "cleanup_failed");
  assert.deepEqual(caught.details, [reason]);
  return caught;
}

async function test(name, callback) {
  await callback();
  console.log(`PASS ${name}`);
}

try {
  await test("normal fast removal uses the owned directory path", async () => {
    const directory = mkdtempSync(join(testRoot, "owned-fast-"));
    assert.equal(existsSync(directory), true);
    assert.equal(await removeOwnedDirectory(directory, testRoot, "owned-fast-", 1_000), true);
    assert.equal(existsSync(directory), false);
  });

  await test("slow removal succeeding late cannot extend or overwrite timeout", async () => {
    const directory = join(testRoot, "owned-slow-success-");
    let removed = false;
    const started = performance.now();
    const error = await expectCleanupFailure(removeOwnedDirectory(
      directory,
      testRoot,
      "owned-slow-success-",
      50,
      {
        existsImpl: async () => !removed,
        removeImpl: () => new Promise((resolve) => {
          setTimeout(() => { removed = true; resolve(); }, 200);
        }),
      },
    ), "remove_operation_timeout");
    const elapsed = performance.now() - started;
    assert.equal(removed, false, "caller must return before the uncancellable removal completes");
    assert.ok(elapsed >= 30 && elapsed < 160, `expected bounded wait near 50 ms, got ${elapsed}`);
    await new Promise((resolve) => setTimeout(resolve, 240));
    assert.equal(removed, true);
    assert.deepEqual(error.details, ["remove_operation_timeout"], "late success must not mutate the published timeout error");
    assert.equal(error.message, "Owned temporary directory cleanup was not confirmed within its deadline.");
  });

  await test("removal that never settles reports timeout and blocks parallel retry", async () => {
    const directory = join(testRoot, "owned-never-");
    let removeCalls = 0;
    const pending = new Promise(() => {});
    await expectCleanupFailure(removeOwnedDirectory(directory, testRoot, "owned-never-", 40, {
      existsImpl: async () => true,
      removeImpl: () => { removeCalls += 1; return pending; },
    }), "remove_operation_timeout");
    const retry = await expectCleanupFailure(
      removeOwnedDirectory(directory, testRoot, "owned-never-", 1_000, { removeImpl: () => { removeCalls += 1; return Promise.resolve(); } }),
      "cleanup_already_in_progress",
    );
    assert.match(retry.message, /already awaiting completion/u);
    assert.equal(removeCalls, 1, "no second delete may start while the first is unresolved");
  });

  await test("late rejection stays handled and cannot replace the timeout error", async () => {
    const directory = join(testRoot, "owned-late-failure-");
    const started = performance.now();
    const error = await expectCleanupFailure(removeOwnedDirectory(directory, testRoot, "owned-late-failure-", 40, {
      existsImpl: async () => true,
      removeImpl: () => new Promise((_, reject) => {
        setTimeout(() => reject(new Error("DIAG_SENTINEL C:\\private\\owned-late-failure-")), 180);
      }),
    }), "remove_operation_timeout");
    assert.ok(performance.now() - started < 150);
    await new Promise((resolve) => setTimeout(resolve, 220));
    assert.deepEqual(error.details, ["remove_operation_timeout"]);
    assert.doesNotMatch(JSON.stringify(error), /DIAG_SENTINEL|private|owned-late-failure/iu);
    assert.equal(unhandled.length, 0, "late rejection must have an attached handler");
  });

  await test("directory existence check is bounded and late completion is ignored", async () => {
    const directory = join(testRoot, "owned-check-slow-");
    let checkFinished = false;
    const started = performance.now();
    const error = await expectCleanupFailure(removeOwnedDirectory(directory, testRoot, "owned-check-slow-", 50, {
      existsImpl: () => new Promise((resolve) => {
        setTimeout(() => { checkFinished = true; resolve(true); }, 200);
      }),
      removeImpl: async () => { throw new Error("remove must not start after check timeout"); },
    }), "directory_check_timeout");
    assert.equal(checkFinished, false);
    assert.ok(performance.now() - started < 160);
    await new Promise((resolve) => setTimeout(resolve, 180));
    assert.equal(checkFinished, true);
    assert.deepEqual(error.details, ["directory_check_timeout"]);
  });

  await test("retry delay is capped by remaining budget and bounded as an operation", async () => {
    const directory = join(testRoot, "owned-delay-");
    let removeCalls = 0;
    let requestedDelay = null;
    let delayFinished = false;
    const busy = Object.assign(new Error("locked DIAG_SENTINEL"), { code: "EBUSY" });
    const started = performance.now();
    const error = await expectCleanupFailure(removeOwnedDirectory(directory, testRoot, "owned-delay-", 60, {
      existsImpl: async () => true,
      removeImpl: async () => { removeCalls += 1; throw busy; },
      delayImpl: (milliseconds) => {
        requestedDelay = milliseconds;
        return new Promise((resolve) => setTimeout(() => { delayFinished = true; resolve(); }, 200));
      },
    }), "retry_delay_timeout");
    assert.equal(removeCalls, 1);
    assert.ok(requestedDelay > 0 && requestedDelay <= 60, `retry delay ${requestedDelay} exceeded remaining budget`);
    assert.equal(delayFinished, false);
    assert.ok(performance.now() - started < 170);
    await new Promise((resolve) => setTimeout(resolve, 180));
    assert.equal(delayFinished, true);
    assert.deepEqual(error.details, ["retry_delay_timeout"]);
    assert.doesNotMatch(JSON.stringify(error), /DIAG_SENTINEL|EBUSY/iu);
  });

  await test("timeout marks guard failed and blocks the next browser launch", async () => {
    const directory = join(testRoot, "owned-guard-block-");
    const guard = new ResourceLifecycleGuard();
    const error = await expectCleanupFailure(removeOwnedDirectory(directory, testRoot, "owned-guard-block-", 35, {
      existsImpl: async () => true,
      removeImpl: () => new Promise(() => {}),
    }), "remove_operation_timeout");
    guard.markCleanupFailure(error);
    const before = readdirSync(testRoot).length;
    await assert.rejects(launchManagedBrowser({
      executable: "C:\\must-not-launch.exe",
      existsSync: () => true,
      tempRoot: testRoot,
      tempPrefix: "owned-next-browser-",
      installSignalHandlers: false,
      guard,
    }), (nextError) => nextError.code === "batch_blocked_by_cleanup_failure");
    assert.equal(readdirSync(testRoot).length, before, "blocked launch must not allocate another profile directory");
    assert.equal(guard.cleanupFailure, error);
  });

  await test("Browser cleanup failure exposes controlled codes without paths or raw exceptions", async () => {
    const profileDirectory = mkdtempSync(join(testRoot, "owned-browser-error-"));
    const child = new EventEmitter();
    child.exitCode = null;
    child.signalCode = null;
    const rawFailure = new Error(`DIAG_SENTINEL ${profileDirectory}\\private\\secret.json`);
    const ownedProcess = {
      jobId: "fixture-job",
      pid: 123,
      child,
      waitForCloseWithin: async () => ({ exited: false }),
      terminateOwnedTree: async () => { throw rawFailure; },
      waitForClose: async () => ({ code: null, signal: null }),
    };
    const connection = { closed: true, onClosed: () => () => {}, send: async () => ({}), close() {} };
    const guard = new ResourceLifecycleGuard();
    const resource = guard.registerResource({ profileDirectory, ownedProcess, session: null });
    const session = new ManagedBrowserSession({
      ownedProcess,
      profileDirectory,
      userDataDirectory: join(profileDirectory, "profile"),
      cleanupRoot: testRoot,
      cleanupPrefix: "owned-browser-error-",
      connection,
      metadata: null,
      guard,
      resource,
      options: { commandTimeoutMs: 50, navigationTimeoutMs: 50, shutdownTimeoutMs: 50, profileCleanupTimeoutMs: 500, maximumPages: 1 },
    });
    resource.session = session;
    let error = null;
    try { await session.close({ timeoutMs: 10 }); } catch (caught) { error = caught; }
    assert.equal(error?.code, "cleanup_failed");
    assert.equal(error.message, "Controlled browser cleanup failed.");
    assert.deepEqual(error.details, ["cleanup_failed"]);
    assert.deepEqual(error.cleanup.errors, [{ code: "cleanup_failed", message: "Browser resource cleanup was not confirmed." }]);
    assert.equal(Object.hasOwn(error.cleanup, "profileDirectory"), false);
    assert.equal(Object.hasOwn(error.cleanup, "userDataDirectory"), false);
    assert.equal(error.cleanup.profileRemoved, true);
    assert.equal(existsSync(profileDirectory), false);
    assert.equal(guard.cleanupFailure, error);
    assert.doesNotMatch(JSON.stringify(error), /DIAG_SENTINEL|private|secret\.json|pchw-r3-directory-tests/iu);
  });

  await new Promise((resolve) => setTimeout(resolve, 20));
  assert.equal(unhandled.length, 0);
  console.log("Owned-directory cleanup deadline regression: PASS");
} finally {
  process.removeListener("unhandledRejection", onUnhandled);
  rmSync(testRoot, { recursive: true, force: true });
}
