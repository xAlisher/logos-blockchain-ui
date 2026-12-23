// blockchain_module runs the node and outlives this app's backend: an app update or a reopen
// unloads the app and its backend, keeps the module, and loads them again. The new backend has
// to find the node running instead of offering Start (#139). Starts a real node with no peers,
// which stays up without syncing. Run with `nix run .#ui-tests`.
import { readdirSync, readFileSync } from "node:fs";
import { join, resolve } from "node:path";

const root = process.env.LOGOS_QT_MCP || new URL("../result-mcp", import.meta.url).pathname;
const { test, run } = await import(resolve(root, "test-framework/framework.mjs"));

const APP = "blockchain_ui";
const BACKEND = `${APP}_backend`;
// BlockchainBackend.rep's BlockchainStatus.
const STARTING = 1, RUNNING = 2, STOPPED = 4, ERROR = 5;
// ConfigState.ConfigOk: startBlockchain clears it, and only reaching the node sets it again.
const CONFIG_OK = 1;

function sessionLog() {
  const logs = join(process.env.BASECAMP_TEST_USER_DIR, "logs");
  const file = readdirSync(logs).filter((f) => /^basecamp_.*\.log$/.test(f)).sort().pop();
  if (!file) throw new Error(`no session log in ${logs}`);
  return readFileSync(join(logs, file), "utf8");
}
const logCount = (line) => sessionLog().split("\n").filter((l) => l.includes(line)).length;

// Evaluated in the context of the object, so that file's ids resolve.
async function evalOn(app, property, value, expression) {
  const res0 = value === undefined ? await app.findByProperty(property)
                                   : await app.inspector.send("findByProperty", { property, value });
  const match = (res0.matches ?? [])[0];
  if (!match) throw new Error(`no object with ${property}${value === undefined ? "" : "=" + value}`);
  const res = await app.inspector.send("evaluate", { objectId: match.id, expression });
  if (res.error) throw new Error(res.error);
  return res.result;
}
// The view's root sets no objectName; it is found by its own property.
const onView = (app, expression) => evalOn(app, "everReady", undefined, expression);
// Basecamp's sidebar, whose context holds Basecamp's backend.
const onShell = (app, expression) => evalOn(app, "objectName", "sidebar.logo", expression);
const statusLog = (app, expression) => evalOn(app, "objectName", "attachTest.statusLog", expression);

const backendState = async (app) => JSON.parse(await onView(app,
  "JSON.stringify({ status: root.backend.status, error: root.backend.lastErrorMessage, chainId: root.backend.chainId, config: root.backend.configState })"));

async function viewUp(app) {
  await app.waitFor(async () => {
    if (await onView(app, "root.backend !== null && root.backend.nodeModuleReachable === true") !== true)
      throw new Error("backend not up yet");
  }, { timeout: 60000, interval: 500, description: "the view and its backend" });
}

async function waitForStatus(app, wanted, timeout, description) {
  let last;
  await app.waitFor(async () => {
    last = await backendState(app);
    if (last.status !== wanted) throw new Error(JSON.stringify(last));
  }, { timeout, interval: 500, description });
  return last;
}

// Every status the backend goes through from now, until the view goes away.
async function recordStatuses(app) {
  await onView(app, `(function () {
      const c = Qt.createQmlObject('import QtQuick; Connections { objectName: "attachTest.statusLog"; '
          + 'property var seen: []; function onStatusChanged() { seen = seen.concat([target.status]) } }', root)
      c.target = root.backend
      return true
  })()`);
}

test("attach: a node started from the app runs", async (app) => {
  await viewUp(app);
  // Setup covers the tabs in a fresh user dir; a config with no peers keeps the node to itself.
  await onView(app, `(function () {
      root.closeSetup()
      logos.watch(root.backend.generateConfig("", [], 0, 0, "", "", true, 0, "", false),
          function (r) {
              if (!r.success) { console.warn("attach test: generateConfig: " + r.error); return }
              root.backend.userConfig = (r.value !== undefined && r.value !== "")
                  ? r.value : root.backend.generatedUserConfigPath
              root.backend.startBlockchain()
          },
          function (e) { console.warn("attach test: generateConfig: " + e) })
      return true
  })()`);
  await waitForStatus(app, RUNNING, 300000, "the node to start");
});

test("attach: reopened beside the running node, the app reads Running without Start (#139)", async (app) => {
  const unloadsBefore = logCount(`Module unloaded: ${BACKEND}`);
  const loadsBefore = logCount(`Module loaded: ${BACKEND}`);
  await onShell(app, `(backend.unloadUiModule("${APP}"), true)`);
  await app.waitFor(async () => {
    if (logCount(`Module unloaded: ${BACKEND}`) === unloadsBefore) throw new Error("backend still loaded");
  }, { timeout: 30000, interval: 500, description: "the app's backend to unload" });
  if (logCount("Module unloaded: blockchain_module") > 0)
    throw new Error("blockchain_module was unloaded with the app, so its node is gone");

  await onShell(app, `(backend.loadUiModule("${APP}"), true)`);
  await app.waitFor(async () => {
    if (logCount(`Module loaded: ${BACKEND}`) === loadsBefore) throw new Error("backend not loaded again");
  }, { timeout: 60000, interval: 500, description: "the app's backend to load again" });
  await viewUp(app);

  const state = await waitForStatus(app, RUNNING, 60000, "the new backend to find the node running");
  if (state.error) throw new Error(`an error is shown: ${state.error}`);
  // The status poll runs for it: a reading names the chain.
  await app.waitFor(async () => {
    const s = await backendState(app);
    if (s.status !== RUNNING || !s.chainId) throw new Error(JSON.stringify(s));
  }, { timeout: 60000, interval: 500, description: "the status poll to read the node" });
});

// Start from Running reaches the same "already running" answer as a Start pressed before the
// check at load has answered.
test("attach: Start on a node that is already running reads Running, not an error", async (app) => {
  await recordStatuses(app);
  await onView(app, "(root.backend.startBlockchain(), true)");
  let seen, s;
  await app.waitFor(async () => {
    seen = JSON.parse(await statusLog(app, "JSON.stringify(seen)"));
    s = await backendState(app);
    if (seen.includes(ERROR)) return;
    if (!seen.includes(STARTING) || s.status !== RUNNING || s.config !== CONFIG_OK)
      throw new Error(`statuses ${JSON.stringify(seen)}, ${JSON.stringify(s)}`);
  }, { timeout: 60000, interval: 300, description: "Start's answer" });
  if (seen.includes(ERROR))
    throw new Error(`statuses ${JSON.stringify(seen)}, error "${s.error}"`);
});

test("attach: stop the node", async (app) => {
  await onView(app, "(root.backend.stopBlockchain(), true)");
  await waitForStatus(app, STOPPED, 120000, "the node to stop");
});

run();
