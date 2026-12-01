import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import {
  mkdir,
  mkdtemp,
  readFile,
  rm,
} from "node:fs/promises";
import { createServer } from "node:net";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import {
  runtimeBindingHintCookieName,
} from "../public/runtime-binding.js";

const root = resolve(import.meta.dirname, "..");
const tempRoot = await mkdtemp(join(tmpdir(), "skilldock-binding-cookie-"));
const children = new Set();

async function freePort() {
  return new Promise((resolvePromise, rejectPromise) => {
    const server = createServer();
    server.once("error", rejectPromise);
    server.listen(0, "127.0.0.1", () => {
      const address = server.address();
      server.close((error) => {
        if (error) rejectPromise(error);
        else resolvePromise(address.port);
      });
    });
  });
}

async function startRuntime(name) {
  const port = await freePort();
  const runtimeDir = join(tempRoot, name, "runtime");
  const workspace = join(tempRoot, name, "workspace");
  const launchId = `runtime-${name}-${Date.now()}-fixture`;
  await mkdir(workspace, { recursive: true });
  const child = spawn(process.execPath, ["server.mjs"], {
    cwd: root,
    windowsHide: true,
    env: {
      ...process.env,
      PANEL_AGENT_DRIVER: "mock",
      PANEL_LAUNCH_ID: launchId,
      PANEL_PORT: String(port),
      PANEL_RUNTIME_DIR: runtimeDir,
      PANEL_AGENT_WORKSPACE: workspace,
    },
    stdio: ["ignore", "pipe", "pipe"],
  });
  children.add(child);
  let stderr = "";
  child.stderr.on("data", (chunk) => {
    stderr += chunk.toString();
  });
  const baseUrl = `http://127.0.0.1:${port}`;
  for (let attempt = 0; attempt < 150; attempt += 1) {
    if (child.exitCode !== null) {
      throw new Error(`server exited before readiness: ${stderr}`);
    }
    try {
      const response = await fetch(`${baseUrl}/api/health`, {
        cache: "no-store",
      });
      if (response.ok) {
        return {
          baseUrl,
          child,
          launchId,
          runtimeDir,
        };
      }
    } catch {
      // Server is still starting.
    }
    await new Promise((resolvePromise) =>
      setTimeout(resolvePromise, 100)
    );
  }
  throw new Error(`server readiness timeout: ${stderr}`);
}

async function stopRuntime(runtime) {
  if (runtime.child.exitCode !== null) return;
  const masterToken = (
    await readFile(join(runtime.runtimeDir, "capability-token"), "utf8")
  ).trim();
  await fetch(`${runtime.baseUrl}/api/shutdown`, {
    method: "POST",
    headers: {
      Authorization: `Bearer ${masterToken}`,
      "Content-Type": "application/json",
    },
    body: "{}",
  }).catch(() => {});
  await Promise.race([
    new Promise((resolvePromise) =>
      runtime.child.once("exit", resolvePromise)
    ),
    new Promise((resolvePromise) =>
      setTimeout(resolvePromise, 5_000)
    ),
  ]);
  if (runtime.child.exitCode === null) runtime.child.kill();
}

try {
  const [first, second] = await Promise.all([
    startRuntime("first"),
    startRuntime("second"),
  ]);

  const [firstPage, secondPage] = await Promise.all([
    fetch(`${first.baseUrl}/`),
    fetch(`${second.baseUrl}/`),
  ]);
  assert.equal(firstPage.status, 200);
  assert.equal(secondPage.status, 200);

  const firstCookies = firstPage.headers.getSetCookie();
  const secondCookies = secondPage.headers.getSetCookie();
  const firstHintName = runtimeBindingHintCookieName(first.launchId);
  const secondHintName = runtimeBindingHintCookieName(second.launchId);
  assert.ok(firstHintName);
  assert.ok(secondHintName);
  assert.notEqual(firstHintName, secondHintName);
  assert.ok(firstCookies.some((value) => value.startsWith(`${firstHintName}=`)));
  assert.ok(secondCookies.some((value) => value.startsWith(`${secondHintName}=`)));
  assert.ok(
    firstCookies.some((value) =>
      /^runtime_binding_hint=;.*Max-Age=0/u.test(value)
    ),
  );
  assert.ok(
    secondCookies.some((value) =>
      /^runtime_binding_hint=;.*Max-Age=0/u.test(value)
    ),
  );

  const [firstHealth, secondHealth] = await Promise.all([
    fetch(`${first.baseUrl}/api/health`).then((response) => response.json()),
    fetch(`${second.baseUrl}/api/health`).then((response) => response.json()),
  ]);
  assert.equal(firstHealth.runtime_binding.launch_id, first.launchId);
  assert.equal(secondHealth.runtime_binding.launch_id, second.launchId);
  assert.notEqual(
    firstHealth.runtime_binding.port,
    secondHealth.runtime_binding.port,
  );

  await Promise.all([stopRuntime(first), stopRuntime(second)]);
  console.log("Runtime binding cookie isolation across ports: PASS");
} finally {
  const runtimes = [];
  for (const child of children) {
    runtimes.push({ child });
  }
  await Promise.all(
    runtimes.map((runtime) =>
      runtime.child.exitCode === null
        ? new Promise((resolvePromise) => {
            runtime.child.once("exit", resolvePromise);
            runtime.child.kill();
          })
        : Promise.resolve()
    ),
  );
  await rm(tempRoot, { recursive: true, force: true });
}
