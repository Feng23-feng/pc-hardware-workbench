import { randomUUID } from "node:crypto";
import { existsSync as defaultExistsSync } from "node:fs";
import {
  lstat,
  mkdir,
  mkdtemp,
  readFile,
  rm,
} from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import {
  createSpawnReadyPromise,
  describeOwnedExit,
  ProcessLifecycleError,
  spawnInOwnedJob,
} from "../../skill/pc-hardware-workbench/scripts/process-lifecycle.mjs";

export const BROWSER_LIFECYCLE_DEFAULTS = Object.freeze({
  startupTimeoutMs: 20_000,
  commandTimeoutMs: 15_000,
  navigationTimeoutMs: 15_000,
  shutdownTimeoutMs: 10_000,
  profileCleanupTimeoutMs: 10_000,
  maximumStderrBytes: 64 * 1024,
  maximumPages: 4,
});

const SAFE_CLEANUP_MESSAGES = Object.freeze({
  cleanup_failed: "Browser resource cleanup was not confirmed.",
  owned_output_drain_failed: "Owned process output drain failed.",
  supervisor_failed: "Owned process supervisor failed.",
  owned_profile_cleanup_failed: "Owned profile cleanup failed.",
  parent_channel_closed: "Owned process parent channel closed unexpectedly.",
  unsafe_cleanup_path: "Owned cleanup path validation failed.",
});

const SAFE_CLEANUP_REASONS = new Set([
  "unsafe_cleanup_path",
  "invalid_cleanup_timeout",
  "cleanup_already_in_progress",
  "cleanup_deadline_exceeded",
  "directory_check_timeout",
  "directory_check_failed",
  "remove_operation_timeout",
  "remove_operation_failed",
  "removal_confirmation_pending",
  "directory_confirmation_timeout",
  "directory_confirmation_failed",
  "retry_delay_timeout",
  "retry_delay_failed",
  "retry_delay_exhausted",
  "cleanup_in_progress",
  "close_confirmation_timeout",
  "force_kill_failed",
]);

function normalizeCleanupError(error) {
  const rawCode = typeof error?.code === "string" ? error.code : "";
  const code = Object.hasOwn(SAFE_CLEANUP_MESSAGES, rawCode) ? rawCode : "cleanup_failed";
  const reason = Array.isArray(error?.details)
    ? error.details.find((value) => typeof value === "string" && SAFE_CLEANUP_REASONS.has(value)) || null
    : null;
  return {
    code,
    message: SAFE_CLEANUP_MESSAGES[code],
    ...(reason ? { reason } : {}),
  };
}

function cleanupFailureSummary(report) {
  return {
    ownedProcess: {
      exitCode: report.ownedProcess.exitCode,
      signal: report.ownedProcess.signal,
      forcedTreeTermination: report.ownedProcess.forcedTreeTermination,
    },
    profileRemoved: report.profileRemoved,
    errors: report.errors.map((error) => ({ ...error })),
  };
}

export class BrowserLifecycleError extends Error {
  constructor(code, message, { details = [], cause = null, cleanup = null } = {}) {
    super(message, cause ? { cause } : undefined);
    this.name = "BrowserLifecycleError";
    this.code = code;
    this.details = details;
    this.cleanup = cleanup;
  }
}

export function delay(milliseconds) {
  return new Promise((resolvePromise) => setTimeout(resolvePromise, milliseconds));
}

function boundedRemaining(deadline) {
  return Math.max(0, deadline - Date.now());
}

export function findBrowserExecutable({
  candidates = [],
  existsSync = defaultExistsSync,
} = {}) {
  const defaults = [
    process.env.EDGE_PATH,
    process.env.CHROME_PATH,
    "C:\\Program Files (x86)\\Microsoft\\Edge\\Application\\msedge.exe",
    "C:\\Program Files\\Microsoft\\Edge\\Application\\msedge.exe",
    "C:\\Program Files\\Google\\Chrome\\Application\\chrome.exe",
    "C:\\Program Files (x86)\\Google\\Chrome\\Application\\chrome.exe",
  ];
  const normalized = (candidates.length > 0 ? candidates : defaults)
    .filter((value) => typeof value === "string" && value.length > 0);
  const executable = normalized.find((candidate) => existsSync(candidate));
  if (!executable) {
    throw new BrowserLifecycleError(
      "browser_not_found",
      "No supported Chromium browser executable was found.",
      { details: normalized.map((value) => resolve(value)) },
    );
  }
  return executable;
}

export class CdpConnection {
  static async connect(
    url,
    { timeoutMs = BROWSER_LIFECYCLE_DEFAULTS.commandTimeoutMs, WebSocketImpl = globalThis.WebSocket } = {},
  ) {
    const connection = new CdpConnection(url, { WebSocketImpl });
    await connection.open(timeoutMs);
    return connection;
  }

  constructor(url, { WebSocketImpl = globalThis.WebSocket } = {}) {
    if (typeof WebSocketImpl !== "function") {
      throw new BrowserLifecycleError(
        "cdp_transport_unavailable",
        "The current Node runtime does not provide WebSocket.",
      );
    }
    this.url = url;
    this.nextId = 1;
    this.pending = new Map();
    this.eventListeners = new Set();
    this.closedListeners = new Set();
    this.closed = false;
    this.openPromise = null;
    this.socket = new WebSocketImpl(url);

    this.socket.addEventListener("message", (event) => {
      let message;
      try {
        message = JSON.parse(String(event.data));
      } catch (cause) {
        this._finishClosed(
          new BrowserLifecycleError(
            "cdp_protocol_error",
            "CDP returned malformed JSON.",
            { cause },
          ),
        );
        return;
      }
      if (message.id && this.pending.has(message.id)) {
        const pending = this.pending.get(message.id);
        this.pending.delete(message.id);
        clearTimeout(pending.timer);
        if (message.error) {
          pending.reject(
            new BrowserLifecycleError(
              "cdp_command_failed",
              `${pending.method}: ${message.error.message || "CDP command failed"}`,
              { details: [JSON.stringify(message.error)] },
            ),
          );
        } else {
          pending.resolve(message.result);
        }
        return;
      }
      for (const listener of [...this.eventListeners]) {
        try {
          listener(message);
        } catch {
          // A consumer listener must not break transport cleanup.
        }
      }
    });
    this.socket.addEventListener("close", (event) => {
      this._finishClosed(
        new BrowserLifecycleError(
          "cdp_connection_closed",
          "CDP connection closed.",
          { details: [String(event?.code ?? ""), String(event?.reason ?? "")] },
        ),
      );
    });
    this.socket.addEventListener("error", () => {
      if (!this.closed) {
        this._finishClosed(
          new BrowserLifecycleError(
            "cdp_connection_failed",
            "CDP WebSocket reported an error.",
          ),
        );
      }
    });
  }

  open(timeoutMs = BROWSER_LIFECYCLE_DEFAULTS.commandTimeoutMs) {
    if (this.closed) {
      return Promise.reject(
        new BrowserLifecycleError("cdp_connection_closed", "CDP connection is already closed."),
      );
    }
    if (this.openPromise) return this.openPromise;
    this.openPromise = new Promise((resolvePromise, rejectPromise) => {
      let settled = false;
      const finish = (error) => {
        if (settled) return;
        settled = true;
        clearTimeout(timer);
        if (error) rejectPromise(error);
        else resolvePromise();
      };
      const timer = setTimeout(() => {
        finish(
          new BrowserLifecycleError(
            "cdp_connect_timeout",
            `CDP connection did not open within ${timeoutMs} ms.`,
          ),
        );
        try { this.socket.close(); } catch {}
      }, timeoutMs);
      this.socket.addEventListener("open", () => finish(), { once: true });
      this.socket.addEventListener("error", () => finish(
        new BrowserLifecycleError("cdp_connect_failed", "CDP WebSocket could not connect."),
      ), { once: true });
      this.socket.addEventListener("close", () => finish(
        new BrowserLifecycleError("cdp_connect_closed", "CDP WebSocket closed before opening."),
      ), { once: true });
      if (this.socket.readyState === this.socket.constructor?.OPEN) finish();
    });
    return this.openPromise;
  }

  onEvent(listener) {
    this.eventListeners.add(listener);
    return () => this.eventListeners.delete(listener);
  }

  onClosed(listener) {
    if (this.closed) {
      try { listener(new BrowserLifecycleError("cdp_connection_closed", "CDP connection closed.")); } catch {}
      return () => {};
    }
    this.closedListeners.add(listener);
    return () => this.closedListeners.delete(listener);
  }

  send(
    method,
    params = {},
    { sessionId = undefined, timeoutMs = BROWSER_LIFECYCLE_DEFAULTS.commandTimeoutMs } = {},
  ) {
    if (this.closed || this.socket.readyState !== this.socket.constructor?.OPEN) {
      return Promise.reject(
        new BrowserLifecycleError("cdp_connection_closed", `CDP ${method} cannot run because the connection is closed.`),
      );
    }
    const id = this.nextId++;
    return new Promise((resolvePromise, rejectPromise) => {
      const timer = setTimeout(() => {
        if (!this.pending.delete(id)) return;
        rejectPromise(
          new BrowserLifecycleError(
            "cdp_command_timeout",
            `CDP ${method} timed out after ${timeoutMs} ms.`,
            { details: [method] },
          ),
        );
      }, timeoutMs);
      this.pending.set(id, {
        method,
        resolve: resolvePromise,
        reject: rejectPromise,
        timer,
      });
      try {
        this.socket.send(JSON.stringify({ id, method, params, ...(sessionId ? { sessionId } : {}) }));
      } catch (cause) {
        if (this.pending.delete(id)) {
          clearTimeout(timer);
          rejectPromise(
            new BrowserLifecycleError(
              "cdp_send_failed",
              `CDP ${method} could not be sent.`,
              { cause },
            ),
          );
        }
      }
    });
  }

  close() {
    if (this.closed) return;
    try {
      this.socket.close();
    } catch (cause) {
      this._finishClosed(
        new BrowserLifecycleError("cdp_close_failed", "CDP socket close failed.", { cause }),
      );
      return;
    }
    const fallback = setTimeout(() => {
      this._finishClosed(
        new BrowserLifecycleError("cdp_connection_closed", "CDP connection closed."),
      );
    }, 500);
    fallback.unref?.();
  }

  _finishClosed(error) {
    if (this.closed) return;
    this.closed = true;
    for (const pending of this.pending.values()) {
      clearTimeout(pending.timer);
      pending.reject(error);
    }
    this.pending.clear();
    for (const listener of [...this.closedListeners]) {
      try { listener(error); } catch {}
    }
    this.closedListeners.clear();
  }
}

export class BrowserPage {
  constructor(session, { targetId, sessionId }) {
    this.browserSession = session;
    this.targetId = targetId;
    this.sessionId = sessionId;
    this.closed = false;
    this.pageErrors = [];
    this.waiters = new Set();
    this.unsubscribe = session.connection.onEvent((message) => {
      if (message.sessionId !== this.sessionId) return;
      if (message.method === "Runtime.exceptionThrown") {
        const details = message.params.exceptionDetails;
        this.pageErrors.push(
          `${details.exception?.description || details.text}` +
          (details.url ? ` (${details.url}:${details.lineNumber || 0})` : ""),
        );
      }
      if (message.method === "Runtime.consoleAPICalled" && message.params.type === "error") {
        this.pageErrors.push(
          message.params.args.map((argument) => argument.value || argument.description || "").join(" "),
        );
      }
      for (const waiter of [...this.waiters]) {
        if (waiter.method !== message.method) continue;
        try {
          if (!waiter.predicate(message.params)) continue;
        } catch {
          continue;
        }
        this.waiters.delete(waiter);
        clearTimeout(waiter.timer);
        waiter.detach?.();
        waiter.resolve(message.params);
      }
    });
  }

  assertOpen() {
    if (this.closed || this.browserSession.state !== "open") {
      throw new BrowserLifecycleError("cdp_page_closed", "The CDP page is no longer open.");
    }
  }

  send(method, params = {}, timeoutMs = this.browserSession.options.commandTimeoutMs) {
    this.assertOpen();
    return this.browserSession.connection.send(method, params, {
      sessionId: this.sessionId,
      timeoutMs,
    });
  }

  waitForEvent(method, {
    predicate = () => true,
    timeoutMs = this.browserSession.options.navigationTimeoutMs,
    signal = undefined,
  } = {}) {
    this.assertOpen();
    return new Promise((resolvePromise, rejectPromise) => {
      const waiter = { method, predicate, resolve: resolvePromise, reject: rejectPromise };
      const detach = () => signal?.removeEventListener("abort", onAbort);
      const onAbort = () => {
        if (!this.waiters.delete(waiter)) return;
        clearTimeout(waiter.timer);
        detach();
        resolvePromise(undefined);
      };
      waiter.detach = detach;
      waiter.timer = setTimeout(() => {
        if (!this.waiters.delete(waiter)) return;
        detach();
        rejectPromise(
          new BrowserLifecycleError(
            "page_event_timeout",
            `Page event ${method} timed out after ${timeoutMs} ms.`,
            { details: [method] },
          ),
        );
      }, timeoutMs);
      this.waiters.add(waiter);
      if (signal?.aborted) onAbort();
      else signal?.addEventListener("abort", onAbort, { once: true });
    });
  }

  async navigate(url, { timeoutMs = this.browserSession.options.navigationTimeoutMs } = {}) {
    const cancellation = new AbortController();
    const loaded = this.waitForEvent("Page.loadEventFired", {
      timeoutMs,
      signal: cancellation.signal,
    });
    // Observe rejection immediately so a command failure cannot surface as an
    // unhandled rejection while the navigation timeout is still pending.
    void loaded.catch(() => {});
    try {
      const response = await this.send("Page.navigate", { url }, timeoutMs);
      if (response?.errorText) {
        throw new BrowserLifecycleError(
          "page_navigation_failed",
          `Page navigation failed: ${response.errorText}`,
          { details: [String(response.errorText), url] },
        );
      }
      await loaded;
      return response;
    } finally {
      cancellation.abort();
    }
  }

  async evaluate(
    expression,
    { timeoutMs = this.browserSession.options.commandTimeoutMs, awaitPromise = true } = {},
  ) {
    const response = await this.send(
      "Runtime.evaluate",
      { expression, awaitPromise, returnByValue: true, userGesture: true },
      timeoutMs,
    );
    if (response.exceptionDetails) {
      throw new BrowserLifecycleError(
        "page_evaluation_failed",
        response.exceptionDetails.exception?.description ||
          response.exceptionDetails.text ||
          "Page evaluation failed.",
      );
    }
    return response.result?.value;
  }

  async close({ timeoutMs = Math.min(5_000, this.browserSession.options.commandTimeoutMs) } = {}) {
    if (this.closed) return;
    this.closed = true;
    this.unsubscribe?.();
    for (const waiter of this.waiters) {
      clearTimeout(waiter.timer);
      waiter.detach?.();
      waiter.reject(new BrowserLifecycleError("cdp_page_closed", "Page closed while waiting for an event."));
    }
    this.waiters.clear();
    if (!this.browserSession.connection.closed) {
      try {
        await this.browserSession.connection.send(
          "Target.closeTarget",
          { targetId: this.targetId },
          { timeoutMs },
        );
      } catch (error) {
        if (!this.browserSession.connection.closed) {
          this.browserSession.warnings.push(`Target.closeTarget failed: ${error.message}`);
        }
      }
    }
    this.browserSession.pages.delete(this);
  }
}

export class ResourceLifecycleGuard {
  constructor({ maximumActiveSessions = 1 } = {}) {
    this.maximumActiveSessions = maximumActiveSessions;
    this.resources = new Set();
    this.cleanupFailure = null;
    this.signalHandlersInstalled = false;
    this._signalCleanup = null;
  }

  registerResource(resource) {
    if (this.cleanupFailure) {
      throw new BrowserLifecycleError(
        "batch_blocked_by_cleanup_failure",
        "A prior cleanup failed; further browser launches are blocked in this process.",
        { cause: this.cleanupFailure },
      );
    }
    if (this.resources.size >= this.maximumActiveSessions) {
      throw new BrowserLifecycleError(
        "concurrent_browser_session",
        "Only one controlled browser session may be active in this batch. Reuse it for all samples.",
      );
    }
    this.resources.add(resource);
    return resource;
  }

  unregisterResource(resource) {
    this.resources.delete(resource);
  }

  markCleanupFailure(error) {
    if (!this.cleanupFailure) this.cleanupFailure = error;
  }

  async cleanupActiveResources(reason = "process_exit") {
    const errors = [];
    for (const resource of [...this.resources]) {
      try {
        if (resource.session) await resource.session.close({ reason });
        else if (resource.ownedProcess) await resource.ownedProcess.terminateOwnedTree();
        else if (resource.profileDirectory) await removeOwnedDirectory(resource.profileDirectory, resource.cleanupRoot, resource.cleanupPrefix, 8_000);
      } catch (error) {
        errors.push(error);
        this.markCleanupFailure(error);
      }
    }
    return errors;
  }

  installSignalHandlers({ processObject = process, exitProcess = true } = {}) {
    if (this.signalHandlersInstalled) return;
    this.signalHandlersInstalled = true;
    const handlers = new Map();
    for (const signal of ["SIGINT", "SIGTERM", "SIGHUP"]) {
      const handler = async () => {
        if (this._signalCleanup) return this._signalCleanup;
        const exitCode = signal === "SIGINT" ? 130 : signal === "SIGTERM" ? 143 : 129;
        this._signalCleanup = (async () => {
          const errors = await this.cleanupActiveResources(signal);
          if (errors.length) {
            console.error(`Browser cleanup after ${signal} failed: ${errors.map((error) => error.message).join(" | ")}`);
          }
          if (exitProcess) processObject.exit(errors.length ? 1 : exitCode);
        })();
        return this._signalCleanup;
      };
      handlers.set(signal, handler);
      processObject.on(signal, handler);
    }
    processObject.once("exit", () => {
      for (const resource of this.resources) {
        try { resource.ownedProcess?.child?.stdin?.end?.(); } catch {}
      }
    });
    // A returned disposer is intentionally not exposed to production callers;
    // the handler remains installed for the process lifetime so the last
    // resource cannot race default signal termination.
  }
}

export const defaultLifecycleGuard = new ResourceLifecycleGuard();

function validateOwnedTemporaryDirectory(directory, root, prefix) {
  const resolvedRoot = resolve(root).replace(/[\\/]+$/u, "");
  const resolvedDirectory = resolve(directory).replace(/[\\/]+$/u, "");
  const parent = resolve(dirname(resolvedDirectory));
  const leaf = resolvedDirectory.split(/[\\/]/u).at(-1) || "";
  if (parent.toLowerCase() !== resolvedRoot.toLowerCase() || !leaf.startsWith(prefix)) {
    throw new BrowserLifecycleError(
      "unsafe_cleanup_path",
      "Refusing to clean a directory outside the owned temporary prefix.",
      { details: ["unsafe_cleanup_path"] },
    );
  }
}

async function directoryExists(directory) {
  try {
    await lstat(directory);
    return true;
  } catch (error) {
    if (error.code === "ENOENT") return false;
    throw error;
  }
}

const activeOwnedDirectoryCleanups = new Map();

export async function removeOwnedDirectory(
  directory,
  root,
  prefix,
  timeoutMs = BROWSER_LIFECYCLE_DEFAULTS.profileCleanupTimeoutMs,
  { removeImpl = rm, existsImpl = directoryExists, delayImpl = delay, nowImpl = Date.now } = {},
) {
  validateOwnedTemporaryDirectory(directory, root, prefix);
  if (!Number.isFinite(timeoutMs) || timeoutMs < 0) {
    throw new BrowserLifecycleError(
      "cleanup_failed",
      "Owned temporary directory cleanup timeout is invalid.",
      { details: ["invalid_cleanup_timeout"] },
    );
  }
  const key = resolve(directory).toLowerCase();
  if (activeOwnedDirectoryCleanups.has(key)) {
    throw new BrowserLifecycleError(
      "cleanup_failed",
      "An owned temporary directory cleanup is already awaiting completion.",
      { details: ["cleanup_already_in_progress"] },
    );
  }

  const deadline = nowImpl() + timeoutMs;
  const token = { callActive: true, pending: null };
  activeOwnedDirectoryCleanups.set(key, token);
  const releaseIfIdle = () => {
    if (!token.callActive && token.pending === null && activeOwnedDirectoryCleanups.get(key) === token) {
      activeOwnedDirectoryCleanups.delete(key);
    }
  };
  const observeWithinDeadline = (operation) => {
    const pending = Promise.resolve(operation);
    token.pending = pending;
    pending.then(
      () => { token.pending = null; releaseIfIdle(); },
      () => { token.pending = null; releaseIfIdle(); },
    );
    return new Promise((resolvePromise) => {
      let settled = false;
      const finish = (outcome) => {
        if (settled) return;
        settled = true;
        clearTimeout(timer);
        resolvePromise(outcome);
      };
      const timer = setTimeout(
        () => finish({ state: "timed_out" }),
        Math.max(0, deadline - nowImpl()),
      );
      pending.then(
        (value) => finish(nowImpl() < deadline ? { state: "fulfilled", value } : { state: "timed_out" }),
        (reason) => finish(nowImpl() < deadline ? { state: "rejected", reason } : { state: "timed_out" }),
      );
    });
  };

  let lastFailure = "cleanup_deadline_exceeded";
  try {
    while (nowImpl() < deadline) {
      const exists = await observeWithinDeadline(Promise.resolve().then(() => existsImpl(directory)));
      if (exists.state === "timed_out") {
        lastFailure = "directory_check_timeout";
        break;
      }
      if (exists.state === "rejected") {
        if (exists.reason?.code === "ENOENT") return true;
        lastFailure = "directory_check_failed";
        break;
      }
      if (!exists.value) return true;
      if (nowImpl() >= deadline) {
        lastFailure = "cleanup_deadline_exceeded";
        break;
      }

      const removed = await observeWithinDeadline(Promise.resolve().then(() => removeImpl(directory, {
        recursive: true,
        force: true,
        maxRetries: 2,
        retryDelay: 100,
      })));
      if (removed.state === "timed_out") {
        lastFailure = "remove_operation_timeout";
        break;
      }
      lastFailure = removed.state === "rejected" ? "remove_operation_failed" : "removal_confirmation_pending";
      if (nowImpl() >= deadline) break;

      const confirmed = await observeWithinDeadline(Promise.resolve().then(() => existsImpl(directory)));
      if (confirmed.state === "timed_out") {
        lastFailure = "directory_confirmation_timeout";
        break;
      }
      if (confirmed.state === "rejected") {
        lastFailure = confirmed.reason?.code === "ENOENT" ? "removal_confirmed" : "directory_confirmation_failed";
        if (lastFailure === "removal_confirmed") return true;
        break;
      }
      if (!confirmed.value) return true;

      const remaining = deadline - nowImpl();
      if (remaining <= 0) {
        lastFailure = removed.state === "rejected" ? "remove_operation_failed" : "removal_confirmation_pending";
        break;
      }
      const retry = await observeWithinDeadline(Promise.resolve().then(() => delayImpl(Math.min(150, remaining))));
      if (retry.state === "timed_out") {
        lastFailure = "retry_delay_timeout";
        break;
      }
      if (retry.state === "rejected") {
        lastFailure = "retry_delay_failed";
        break;
      }
      if (nowImpl() >= deadline) lastFailure = "retry_delay_exhausted";
    }
  } finally {
    token.callActive = false;
    releaseIfIdle();
  }
  throw new BrowserLifecycleError(
    "cleanup_failed",
    "Owned temporary directory cleanup was not confirmed within its deadline.",
    { details: [lastFailure] },
  );
}

export class ManagedBrowserSession {
  constructor({
    ownedProcess,
    profileDirectory,
    userDataDirectory,
    cleanupRoot,
    cleanupPrefix,
    connection,
    metadata,
    guard,
    resource,
    options,
  }) {
    this.ownedProcess = ownedProcess;
    this.profileDirectory = profileDirectory;
    this.userDataDirectory = userDataDirectory;
    this.cleanupRoot = cleanupRoot;
    this.cleanupPrefix = cleanupPrefix;
    this.connection = connection;
    this.metadata = metadata;
    this.guard = guard;
    this.resource = resource;
    this.options = options;
    this.pages = new Set();
    this.warnings = [];
    this.stderr = "";
    this.state = "open";
    this.closePromise = null;
    this.closedReason = null;
    this.cleanupReport = null;
    this.backgroundCleanupError = null;

    this._unsubscribeClosed = this.connection.onClosed(() => {
      if (this.state === "open") {
        this._backgroundClose("browser_connection_closed");
      }
    });
    this._onOwnedClose = () => {
      if (this.state === "open") this._backgroundClose("browser_process_exited");
    };
    this.ownedProcess.child.once("close", this._onOwnedClose);
  }

  _backgroundClose(reason) {
    if (reason && !this.closedReason) this.closedReason = reason;
    void this.close({ reason }).catch((error) => {
      this.backgroundCleanupError = error;
    });
  }

  assertHealthy() {
    if (this.state !== "open") {
      throw new BrowserLifecycleError(
        "browser_session_unavailable",
        `The controlled browser session is ${this.state}.`,
        { details: this.closedReason ? [this.closedReason] : [], cause: this.backgroundCleanupError },
      );
    }
    if (this.backgroundCleanupError) throw this.backgroundCleanupError;
  }

  async createPage(url = "about:blank", { timeoutMs = this.options.commandTimeoutMs } = {}) {
    this.assertHealthy();
    if (this.pages.size >= this.options.maximumPages) {
      throw new BrowserLifecycleError(
        "browser_page_limit",
        `A controlled browser may have at most ${this.options.maximumPages} open pages.`,
      );
    }
    const created = await this.connection.send("Target.createTarget", { url }, { timeoutMs });
    if (!created?.targetId) {
      throw new BrowserLifecycleError("cdp_target_failed", "Chromium did not return a page target ID.");
    }
    let attached;
    try {
      attached = await this.connection.send(
        "Target.attachToTarget",
        { targetId: created.targetId, flatten: true },
        { timeoutMs },
      );
      if (!attached?.sessionId) throw new Error("Missing flattened CDP session ID.");
    } catch (cause) {
      try {
        await this.connection.send(
          "Target.closeTarget",
          { targetId: created.targetId },
          { timeoutMs: Math.min(3_000, timeoutMs) },
        );
      } catch {}
      throw new BrowserLifecycleError(
        "cdp_attach_failed",
        "Chromium page target could not be attached.",
        { cause, details: [created.targetId] },
      );
    }
    const page = new BrowserPage(this, {
      targetId: created.targetId,
      sessionId: attached.sessionId,
    });
    this.pages.add(page);
    try {
      await Promise.all([
        page.send("Page.enable", {}, timeoutMs),
        page.send("Runtime.enable", {}, timeoutMs),
      ]);
    } catch (cause) {
      await page.close({ timeoutMs: Math.min(3_000, timeoutMs) });
      throw new BrowserLifecycleError(
        "cdp_page_enable_failed",
        "Chromium page domains could not be enabled.",
        { cause },
      );
    }
    return page;
  }

  async close({ reason = "normal", timeoutMs = this.options.shutdownTimeoutMs } = {}) {
    if (this.closePromise) return this.closePromise;
    this.closePromise = this._closeInternal({ reason, timeoutMs });
    return this.closePromise;
  }

  async _closeInternal({ reason, timeoutMs }) {
    this.state = "closing";
    if (!this.closedReason) this.closedReason = reason;
    this._unsubscribeClosed?.();
    this.ownedProcess.child.off("close", this._onOwnedClose);
    const cleanupErrors = [];
    let forcedTreeTermination = false;
    let terminationRequested = false;
    let ownedExit = null;
    let profileRemoved = false;

    for (const page of [...this.pages]) {
      try {
        await page.close({ timeoutMs: Math.min(5_000, timeoutMs) });
      } catch (error) {
        cleanupErrors.push(error);
      }
    }

    if (!this.connection.closed) {
      try {
        await this.connection.send(
          "Browser.close",
          {},
          { timeoutMs: Math.min(5_000, timeoutMs) },
        );
      } catch (error) {
        if (!this.connection.closed) {
          this.warnings.push(`Browser.close failed: ${error.message}`);
        }
      }
    }
    this.connection.close();

    const graceful = await this.ownedProcess.waitForCloseWithin(timeoutMs);
    if (graceful.exited) {
      ownedExit = graceful.result;
    } else {
      try {
        terminationRequested = true;
        const termination = await this.ownedProcess.terminateOwnedTree();
        forcedTreeTermination = Boolean(termination.forced);
        ownedExit = await this.ownedProcess.waitForClose();
      } catch (error) {
        cleanupErrors.push(error);
      }
    }

    const cleanupCode = describeOwnedExit(ownedExit);
    if (
      cleanupCode &&
      cleanupCode !== "descendant_cleanup_required" &&
      !(terminationRequested && cleanupCode === "parent_channel_closed")
    ) {
      cleanupErrors.push(
        new BrowserLifecycleError(
          cleanupCode,
          `Owned process supervisor reported ${cleanupCode}.`,
          { details: [this.stderr].filter(Boolean) },
        ),
      );
    }

    try {
      await removeOwnedDirectory(
        this.profileDirectory,
        this.cleanupRoot,
        this.cleanupPrefix,
        this.options.profileCleanupTimeoutMs,
      );
      profileRemoved = true;
    } catch (error) {
      cleanupErrors.push(error);
    }

    const normalizedCleanupErrors = cleanupErrors.map(normalizeCleanupError);
    this.state = cleanupErrors.length ? "cleanup-failed" : "closed";
    this.cleanupReport = {
      reason: this.closedReason,
      ownedProcess: {
        jobId: this.ownedProcess.jobId,
        supervisorPid: this.ownedProcess.pid ?? null,
        targetPid: this.metadata?.targetPid ?? null,
        executableName: this.metadata?.executableName ?? null,
        exitCode: ownedExit?.code ?? null,
        signal: ownedExit?.signal ?? null,
        forcedTreeTermination,
      },
      profileDirectory: this.profileDirectory,
      userDataDirectory: this.userDataDirectory,
      profileRemoved,
      warnings: [...this.warnings],
      errors: normalizedCleanupErrors,
    };
    this.guard.unregisterResource(this.resource);
    if (cleanupErrors.length) {
      const failure = new BrowserLifecycleError(
        "cleanup_failed",
        "Controlled browser cleanup failed.",
        {
          details: normalizedCleanupErrors.map((entry) => entry.reason ? `${entry.code}:${entry.reason}` : entry.code),
          cleanup: cleanupFailureSummary(this.cleanupReport),
        },
      );
      this.guard.markCleanupFailure(failure);
      throw failure;
    }
    return this.cleanupReport;
  }
}

async function readDevToolsActivePort(profileDirectory, deadline, ownedProcess) {
  const activePortPath = join(profileDirectory, "DevToolsActivePort");
  let lastError = null;
  while (Date.now() < deadline) {
    if (ownedProcess.exitCode !== null || ownedProcess.signalCode !== null) {
      throw new BrowserLifecycleError(
        "browser_exited_during_startup",
        `Browser exited before DevTools was ready (code ${ownedProcess.exitCode ?? ownedProcess.signalCode}).`,
      );
    }
    try {
      const lines = (await readFile(activePortPath, "utf8")).split(/\r?\n/u);
      const port = Number.parseInt(lines[0], 10);
      const path = lines[1]?.trim() || "";
      if (
        Number.isInteger(port) && port > 0 && port <= 65535 &&
        /^\/devtools\/browser\/[A-Za-z0-9-]+$/u.test(path)
      ) {
        return { port, path };
      }
      lastError = new Error("DevToolsActivePort has an invalid format.");
    } catch (error) {
      lastError = error;
    }
    await delay(Math.min(100, boundedRemaining(deadline)));
  }
  throw new BrowserLifecycleError(
    "browser_start_timeout",
    "Chromium did not publish a private DevToolsActivePort before the startup deadline.",
    { details: [lastError?.message || "DevToolsActivePort missing"] },
  );
}

export function validateBrowserOwnershipMetadata(metadata, { jobId, supervisorPid }) {
  if (!metadata || typeof metadata !== "object" || Array.isArray(metadata)) {
    throw new BrowserLifecycleError(
      "browser_ownership_metadata_invalid",
      "Browser ownership metadata must be a JSON object.",
    );
  }
  if (metadata.schemaVersion !== 1) {
    throw new BrowserLifecycleError(
      "browser_ownership_metadata_invalid",
      "Browser ownership metadata has an unsupported schema version.",
      { details: [String(metadata.schemaVersion)] },
    );
  }
  if (metadata.jobId !== jobId) {
    throw new BrowserLifecycleError(
      "browser_ownership_metadata_mismatch",
      "Browser ownership metadata belongs to a different owned job.",
    );
  }
  if (metadata.supervisorPid !== supervisorPid) {
    throw new BrowserLifecycleError(
      "browser_ownership_metadata_mismatch",
      "Browser ownership metadata names a different supervisor process.",
    );
  }
  if (!Number.isInteger(metadata.targetPid) || metadata.targetPid <= 0) {
    throw new BrowserLifecycleError(
      "browser_ownership_metadata_invalid",
      "Browser ownership metadata does not contain a valid target process ID.",
    );
  }
  if (typeof metadata.executableName !== "string" || metadata.executableName.length === 0) {
    throw new BrowserLifecycleError(
      "browser_ownership_metadata_invalid",
      "Browser ownership metadata does not name the owned executable.",
    );
  }
  return metadata;
}

async function readMetadataWhenReady(metadataPath, waitMs, expectedIdentity) {
  const deadline = Date.now() + waitMs;
  let lastError = null;
  while (Date.now() < deadline) {
    try {
      const parsed = JSON.parse(await readFile(metadataPath, "utf8"));
      return validateBrowserOwnershipMetadata(parsed, expectedIdentity);
    } catch (error) {
      lastError = error;
      await delay(Math.min(50, boundedRemaining(deadline)));
    }
  }
  throw new BrowserLifecycleError(
    "browser_ownership_metadata_timeout",
    "Chromium started without verifiable ownership metadata before the startup deadline.",
    {
      details: [lastError?.message || "browser-owner.json missing", metadataPath],
      cause: lastError,
    },
  );
}

export async function launchManagedBrowser({
  executable = null,
  executableCandidates = [],
  tempRoot = tmpdir(),
  tempPrefix = "pchw-browser-",
  browserArguments = [],
  startupTimeoutMs = BROWSER_LIFECYCLE_DEFAULTS.startupTimeoutMs,
  commandTimeoutMs = BROWSER_LIFECYCLE_DEFAULTS.commandTimeoutMs,
  navigationTimeoutMs = BROWSER_LIFECYCLE_DEFAULTS.navigationTimeoutMs,
  shutdownTimeoutMs = BROWSER_LIFECYCLE_DEFAULTS.shutdownTimeoutMs,
  profileCleanupTimeoutMs = BROWSER_LIFECYCLE_DEFAULTS.profileCleanupTimeoutMs,
  maximumStderrBytes = BROWSER_LIFECYCLE_DEFAULTS.maximumStderrBytes,
  maximumPages = BROWSER_LIFECYCLE_DEFAULTS.maximumPages,
  guard = defaultLifecycleGuard,
  installSignalHandlers = true,
  WebSocketImpl = globalThis.WebSocket,
  existsSync = defaultExistsSync,
  spawnImpl = undefined,
  processObject = process,
  clock = undefined,
  finalConfirmationTimeoutMs = undefined,
} = {}) {
  guard.cleanupFailure && (() => {
    throw new BrowserLifecycleError(
      "batch_blocked_by_cleanup_failure",
      "A prior browser cleanup failed; launch is blocked to prevent resource accumulation.",
      { cause: guard.cleanupFailure },
    );
  })();
  if (installSignalHandlers) guard.installSignalHandlers({ processObject });

  const browserExecutable = executable || findBrowserExecutable({
    candidates: executableCandidates,
    existsSync,
  });
  if (!existsSync(browserExecutable)) {
    throw new BrowserLifecycleError("browser_not_found", `Browser executable does not exist: ${browserExecutable}`);
  }

  const resolvedTempRoot = resolve(tempRoot);
  const profileDirectory = await mkdtemp(join(resolvedTempRoot, tempPrefix));
  // Chromium owns and may replace everything below --user-data-dir. Keep the
  // ownership record one level above it so browser startup cannot erase the
  // only durable mapping from this job to its owned root process.
  const userDataDirectory = join(profileDirectory, "profile");
  const metadataPath = join(profileDirectory, "browser-owner.json");
  const options = {
    startupTimeoutMs,
    commandTimeoutMs,
    navigationTimeoutMs,
    shutdownTimeoutMs,
    profileCleanupTimeoutMs,
    maximumPages,
  };
  const resource = {
    profileDirectory,
    cleanupRoot: resolvedTempRoot,
    cleanupPrefix: tempPrefix,
    ownedProcess: null,
    session: null,
  };
  const deadline = Date.now() + startupTimeoutMs;
  let ownedProcess = null;
  let connection = null;
  let metadata = null;
  let stderr = "";

  try {
    guard.registerResource(resource);
    await mkdir(userDataDirectory);
    const defaults = [
      "--headless=new",
      "--disable-gpu",
      "--disable-extensions",
      "--disable-background-networking",
      "--disable-component-update",
      "--disable-sync",
      "--disable-breakpad",
      "--disable-crash-reporter",
      "--no-first-run",
      "--no-default-browser-check",
      "--disable-dev-shm-usage",
      "--remote-debugging-port=0",
      `--user-data-dir=${userDataDirectory}`,
    ];
    ownedProcess = spawnInOwnedJob({
      command: browserExecutable,
      args: [...defaults, ...browserArguments, "about:blank"],
      metadataPath,
      cleanupDirectory: profileDirectory,
      cleanupRoot: resolvedTempRoot,
      cleanupPrefix: tempPrefix,
      cleanupTimeoutMs: shutdownTimeoutMs,
      ...(finalConfirmationTimeoutMs !== undefined ? { finalConfirmationTimeoutMs } : {}),
      ...(clock ? { clock } : {}),
      ...(spawnImpl ? { spawnImpl } : {}),
    });
    resource.ownedProcess = ownedProcess;
    const appendBounded = (chunk, target) => {
      const next = target + chunk.toString("utf8");
      return next.length > maximumStderrBytes
        ? next.slice(next.length - maximumStderrBytes)
        : next;
    };
    ownedProcess.child.stderr.on("data", (chunk) => {
      stderr = appendBounded(chunk, stderr);
    });
    ownedProcess.child.stdout.on("data", () => {});
    await createSpawnReadyPromise(ownedProcess);

    const { port, path: browserPath } = await readDevToolsActivePort(
      userDataDirectory,
      deadline,
      ownedProcess,
    );
    connection = new CdpConnection(
      `ws://127.0.0.1:${port}${browserPath}`,
      { WebSocketImpl },
    );
    await connection.open(Math.max(1, boundedRemaining(deadline)));
    metadata = await readMetadataWhenReady(
      metadataPath,
      Math.max(100, boundedRemaining(deadline)),
      { jobId: ownedProcess.jobId, supervisorPid: ownedProcess.pid },
    );
    const session = new ManagedBrowserSession({
      ownedProcess,
      profileDirectory,
      userDataDirectory,
      cleanupRoot: resolvedTempRoot,
      cleanupPrefix: tempPrefix,
      connection,
      metadata,
      guard,
      resource,
      options,
    });
    session.stderr = stderr;
    resource.session = session;
    return session;
  } catch (cause) {
    let cleanup = null;
    let cleanupError = null;
    try {
      if (connection && !connection.closed) connection.close();
      if (ownedProcess) {
        const alreadyClosed = await ownedProcess.waitForCloseWithin(Math.min(2_000, shutdownTimeoutMs));
        let terminationRequested = false;
        if (!alreadyClosed.exited) {
          terminationRequested = true;
          await ownedProcess.terminateOwnedTree();
        }
        const exit = await ownedProcess.waitForClose();
        const cleanupCode = describeOwnedExit(exit);
        if (
          cleanupCode &&
          cleanupCode !== "descendant_cleanup_required" &&
          !(terminationRequested && cleanupCode === "parent_channel_closed")
        ) {
          throw new BrowserLifecycleError(cleanupCode, `Startup cleanup reported ${cleanupCode}.`);
        }
      }
      await removeOwnedDirectory(
        profileDirectory,
        resolvedTempRoot,
        tempPrefix,
        profileCleanupTimeoutMs,
      );
      guard.unregisterResource(resource);
      cleanup = { profileRemoved: true, targetPid: metadata?.targetPid ?? null };
    } catch (error) {
      cleanupError = error;
      cleanup = { profileRemoved: false, errors: [normalizeCleanupError(error)] };
      guard.unregisterResource(resource);
    }
    const primary = cause instanceof BrowserLifecycleError
      ? cause
      : new BrowserLifecycleError("browser_start_failed", cause.message, { cause });
    if (cleanupError) {
      const normalized = normalizeCleanupError(cleanupError);
      const failure = new BrowserLifecycleError(
        "cleanup_failed",
        "Browser startup failed and cleanup could not be confirmed.",
        {
          details: [normalized.reason ? `${normalized.code}:${normalized.reason}` : normalized.code],
          cleanup,
        },
      );
      guard.markCleanupFailure(failure);
      throw failure;
    }
    throw new BrowserLifecycleError(primary.code, primary.message, {
      details: [...primary.details, ...(stderr ? [stderr] : [])],
      cause: primary,
      cleanup,
    });
  }
}

export function _resetDefaultLifecycleGuardForTests() {
  defaultLifecycleGuard.resources.clear();
  defaultLifecycleGuard.cleanupFailure = null;
}
