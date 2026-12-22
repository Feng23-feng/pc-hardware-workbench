import { spawn as nodeSpawn } from "node:child_process";
import { randomUUID } from "node:crypto";
import { dirname, isAbsolute, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const __dirname = dirname(fileURLToPath(import.meta.url));

export const JOB_SUPERVISOR_PATH = join(
  __dirname,
  "pcwb-job-supervisor.ps1",
);

const CLEANUP_EXIT_CODES = new Map([
  [125, "parent_channel_closed"],
  [126, "descendant_cleanup_required"],
  [127, "supervisor_failed"],
  [128, "owned_profile_cleanup_failed"],
  [129, "owned_output_drain_failed"],
]);

export class ProcessLifecycleError extends Error {
  constructor(code, message, { details = [], cause = null } = {}) {
    super(message, cause ? { cause } : undefined);
    this.name = "ProcessLifecycleError";
    this.code = code;
    this.details = details;
  }
}

function maxArgumentBytes() {
  return 16 * 1024;
}

function encodeSpec(specification) {
  const json = JSON.stringify(specification);
  if (Buffer.byteLength(json, "utf8") > maxArgumentBytes()) {
    throw new ProcessLifecycleError(
      "owned_process_spec_too_large",
      "Owned-process arguments exceed the bounded supervisor specification.",
    );
  }
  return Buffer.from(json, "utf8").toString("base64");
}

const systemClock = Object.freeze({
  setTimeout(callback, milliseconds) {
    return setTimeout(callback, milliseconds);
  },
  clearTimeout(timer) {
    clearTimeout(timer);
  },
});

function validateTimeout(name, value) {
  if (!Number.isFinite(value) || value < 0 || value > 3_600_000) {
    throw new ProcessLifecycleError(
      "invalid_cleanup_timeout",
      `${name} must be a finite number of milliseconds between 0 and 3600000.`,
    );
  }
  return value;
}

export class OwnedProcess {
  constructor(child, {
    jobId,
    metadataPath,
    cleanupTimeoutMs = 8_000,
    finalConfirmationTimeoutMs = cleanupTimeoutMs,
    clock = systemClock,
  }) {
    this.child = child;
    this.jobId = jobId;
    this.metadataPath = metadataPath;
    this.cleanupTimeoutMs = validateTimeout("cleanupTimeoutMs", cleanupTimeoutMs);
    this.finalConfirmationTimeoutMs = validateTimeout(
      "finalConfirmationTimeoutMs",
      finalConfirmationTimeoutMs,
    );
    this._clock = clock;
    this._closeState = null;
    this._closeObservers = new Set();
    this._exitState = null;
    this._lastChildError = null;
    this._terminationPromise = null;
    this._terminationResult = null;
    this._stdinCloseRequested = false;
    this._forceRequested = false;
    this._killAttempted = false;
    this._killError = null;
    this._exitChannelRelease = () => {
      try {
        if (!child.stdin.destroyed) child.stdin.end();
      } catch {
        // The OS closes inherited pipe handles when this process exits.
      }
    };
    this._onChildExit = (code, signal) => {
      if (!this._exitState) this._exitState = Object.freeze({ code, signal });
    };
    this._onChildError = (cause) => {
      this._lastChildError = cause;
    };
    this._onChildClose = (code, signal) => {
      if (this._closeState) return;
      this._closeState = Object.freeze({ code, signal });
      process.off("exit", this._exitChannelRelease);
      for (const observe of [...this._closeObservers]) observe(this._closeState);
      this._closeObservers.clear();
    };
    child.once("exit", this._onChildExit);
    child.once("error", this._onChildError);
    child.once("close", this._onChildClose);
    process.once("exit", this._exitChannelRelease);
  }

  get pid() {
    return this.child.pid;
  }

  get exitCode() {
    return this.child.exitCode;
  }

  get signalCode() {
    return this.child.signalCode;
  }

  get closed() {
    return this._closeState !== null;
  }

  get exited() {
    return this._exitState !== null || this.child.exitCode !== null || this.child.signalCode !== null;
  }

  get closeResult() {
    return this._closeState ? { ...this._closeState } : null;
  }

  _waitForCloseEvent(timeoutMs = null) {
    if (this._closeState) {
      return Promise.resolve({ exited: true, result: { ...this._closeState } });
    }
    return new Promise((resolvePromise) => {
      let settled = false;
      let timer = null;
      const observe = (state) => {
        if (settled) return;
        settled = true;
        if (timer !== null) this._clock.clearTimeout(timer);
        resolvePromise({ exited: true, result: { ...state } });
      };
      this._closeObservers.add(observe);
      if (timeoutMs !== null) {
        timer = this._clock.setTimeout(() => {
          if (settled) return;
          settled = true;
          this._closeObservers.delete(observe);
          resolvePromise({ exited: false });
        }, timeoutMs);
      }
    });
  }

  waitForClose() {
    return this._waitForCloseEvent().then((outcome) => outcome.result);
  }

  waitForCloseWithin(timeoutMs) {
    return this._waitForCloseEvent(validateTimeout("timeoutMs", timeoutMs));
  }

  terminateOwnedTree() {
    if (this._terminationResult) return Promise.resolve(this._terminationResult);
    if (this._terminationPromise) return this._terminationPromise;
    const attempt = this._terminateOwnedTree();
    this._terminationPromise = attempt.then(
      (result) => {
        this._terminationResult = result;
        return result;
      },
      (error) => {
        this._terminationPromise = null;
        throw error;
      },
    );
    return this._terminationPromise;
  }

  async _terminateOwnedTree() {
    if (this._closeState) {
      return { exited: true, forced: this._forceRequested };
    }

    if (!this._forceRequested) {
      // EOF on the private parent channel makes the supervisor terminate the
      // Job Object it owns. This is a graceful request, not a name-based kill.
      if (!this._stdinCloseRequested) {
        this._stdinCloseRequested = true;
        try {
          if (!this.child.stdin.destroyed) this.child.stdin.end();
        } catch {
          // The bounded cleanup deadline and owned-supervisor guard still apply.
        }
      }
      // The deadline begins at this cleanup request. A real close event can
      // arrive at any later time and is observed independently of this timer.
      const graceful = await this.waitForCloseWithin(this.cleanupTimeoutMs);
      if (graceful.exited) {
        return { exited: true, forced: false };
      }
      this._forceRequested = true;
    }

    if (!this._killAttempted) {
      this._killAttempted = true;
      try {
        this.child.kill();
      } catch (cause) {
        this._killError = cause;
      }
    }

    // Direct termination has its own bounded confirmation window. It never
    // reuses the graceful timer or a previously rejected promise.
    const confirmed = await this.waitForCloseWithin(this.finalConfirmationTimeoutMs);
    if (confirmed.exited) {
      return { exited: true, forced: true };
    }
    const details = ["close_confirmation_timeout"];
    if (this._killError) details.unshift("force_kill_failed");
    throw new ProcessLifecycleError(
      "cleanup_failed",
      `Owned process supervisor could not be confirmed closed after ${this.cleanupTimeoutMs} ms cleanup and ${this.finalConfirmationTimeoutMs} ms final confirmation.`,
      { details, cause: this._killError },
    );
  }
}

export function spawnInOwnedJob({
  command,
  args = [],
  cwd = undefined,
  metadataPath = "",
  cleanupDirectory = "",
  cleanupRoot = "",
  cleanupPrefix = "",
  cleanupTimeoutMs = 8_000,
  finalConfirmationTimeoutMs = cleanupTimeoutMs,
  clock = undefined,
  spawnImpl = nodeSpawn,
  platform = process.platform,
  supervisorPath = JOB_SUPERVISOR_PATH,
}) {
  if (platform !== "win32") {
    throw new ProcessLifecycleError(
      "unsupported_platform",
      "Owned process trees require Windows Job Objects.",
    );
  }
  if (typeof command !== "string" || command.length === 0) {
    throw new ProcessLifecycleError(
      "invalid_owned_process",
      "An executable path is required for an owned process.",
    );
  }
  if (!Array.isArray(args) || args.some((value) => typeof value !== "string")) {
    throw new ProcessLifecycleError(
      "invalid_owned_process",
      "Owned-process arguments must be an array of strings.",
    );
  }
  validateTimeout("cleanupTimeoutMs", cleanupTimeoutMs);
  validateTimeout("finalConfirmationTimeoutMs", finalConfirmationTimeoutMs);

  const jobId = randomUUID();
  const resolvedMetadata = metadataPath ? resolve(metadataPath) : "";
  const resolvedCleanup = cleanupDirectory ? resolve(cleanupDirectory) : "";
  const resolvedCleanupRoot = cleanupRoot ? resolve(cleanupRoot) : "";
  const executable = isAbsolute(command) || /[\\/]/u.test(command)
    ? resolve(command)
    : command;
  const spec = encodeSpec({
    File: executable,
    Arguments: args,
    WorkingDirectory: cwd ? resolve(cwd) : "",
    MetadataPath: resolvedMetadata,
    JobId: jobId,
    CleanupDirectory: resolvedCleanup,
    CleanupRoot: resolvedCleanupRoot,
    CleanupPrefix: cleanupPrefix,
    CleanupTimeoutMs: cleanupTimeoutMs,
  });
  const powershell = join(
    process.env.SystemRoot || "C:\\Windows",
    "System32",
    "WindowsPowerShell",
    "v1.0",
    "powershell.exe",
  );
  const child = spawnImpl(
    powershell,
    [
      "-NoLogo",
      "-NoProfile",
      "-NonInteractive",
      "-ExecutionPolicy",
      "Bypass",
      "-File",
      supervisorPath,
    ],
    {
      cwd: cwd || undefined,
      env: {
        ...process.env,
        PCWB_JOB_SPEC_B64: spec,
      },
      stdio: ["pipe", "pipe", "pipe"],
      windowsHide: true,
    },
  );
  if (!child?.stdin || !child?.stdout || !child?.stderr) {
    throw new ProcessLifecycleError(
      "owned_process_spawn_failed",
      "The owned-process supervisor did not expose the required pipes.",
    );
  }
  return new OwnedProcess(child, {
    jobId,
    metadataPath: resolvedMetadata,
    cleanupTimeoutMs,
    finalConfirmationTimeoutMs,
    ...(clock ? { clock } : {}),
  });
}

export function describeOwnedExit(result) {
  if (!result || result.code === null || result.code === undefined) return null;
  const code = Number(result.code);
  if (!CLEANUP_EXIT_CODES.has(code)) return null;
  return CLEANUP_EXIT_CODES.get(code);
}

export function createSpawnReadyPromise(owned, timeoutMs = 8_000) {
  const child = owned.child;
  return new Promise((resolvePromise, rejectPromise) => {
    let settled = false;
    const timer = setTimeout(() => {
      if (settled) return;
      settled = true;
      cleanupListeners();
      rejectPromise(
        new ProcessLifecycleError(
          "owned_process_spawn_timeout",
          `Owned process ${child.pid ?? "unknown"} did not report spawn within ${timeoutMs} ms.`,
        ),
      );
    }, timeoutMs);
    timer.unref?.();
    const cleanupListeners = () => {
      child.off("spawn", onSpawn);
      child.off("error", onError);
    };
    const onSpawn = () => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      cleanupListeners();
      resolvePromise();
    };
    const onError = (cause) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      cleanupListeners();
      rejectPromise(
        new ProcessLifecycleError(
          "owned_process_spawn_failed",
          `Owned process supervisor could not start: ${cause.message}`,
          { details: [cause.message], cause },
        ),
      );
    };
    child.once("spawn", onSpawn);
    child.once("error", onError);
    if (child.pid) onSpawn();
  });
}
