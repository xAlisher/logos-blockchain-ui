// The mining plan belongs to one node (#116). Two real nodes with no peers, run one after the
// other: picking the second one's config leaves the first one mining, the second one starts
// with mining off, and the first one's plan is there when it runs again. Run with
// `nix run .#ui-tests`.
import { appendFileSync, existsSync, mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";

const root = process.env.LOGOS_QT_MCP || new URL("../result-mcp", import.meta.url).pathname;
const { test, run } = await import(resolve(root, "test-framework/framework.mjs"));

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
async function onView(app, expression) {
  const match = ((await app.findByProperty("everReady")).matches ?? [])[0];
  if (!match) throw new Error("no view");
  const res = await app.inspector.send("evaluate", { objectId: match.id, expression });
  if (res.error) throw new Error(res.error);
  return res.result;
}
const state = async (app) => JSON.parse(await onView(app, `JSON.stringify({
  running: root.backend.status === BlockchainBackend.Running, config: root.backend.userConfig,
  mining: root.backend.miningActive, wanted: root.backend.miningPlan.wanted,
  phase: root.backend.miningPlan.phase, failed: root.backend.miningPlan.failed,
  error: root.backend.lastErrorMessage })`));
async function until(app, expected, what, timeout = 120000) {
  await app.waitFor(async () => {
    const s = await state(app);
    for (const [k, v] of Object.entries(expected))
      if (s[k] !== v) throw new Error(`${what}: ${JSON.stringify(s)}`);
  }, { timeout, interval: 500, description: what });
}
const call = (app, expression) => onView(app, `(function () {
  logos.watch(${expression}, function (r) { if (r && r.success === false) console.warn("nodes test: " + r.error) },
              function (e) { console.warn("nodes test: " + e) })
  return true
})()`);

const dir = mkdtempSync(join(tmpdir(), "mining-plan-nodes-"));
const [a, b] = ["a", "b"].map((n) => join(dir, n, "user_config.yaml"));
// No peers, and a start-up of 10 s instead of hours: online, and so able to mine, right away.
const ALONE = `
network:
  backend:
    initial_peers: []
cryptarchia:
  network:
    bootstrap:
      ibd:
        peers: []
  service:
    bootstrap:
      prolonged_bootstrap_period: 10s
pow:
  mining:
    max_threads: 1
    max_tickets_per_block: 1
`;

async function pick(app, config) {
  await onView(app, `root.backend.userConfig = ${JSON.stringify(config)}; true`);
  await until(app, { config }, `the config ${config}`, 10000);
}

test("plan nodes: two nodes set up, and the first one mines", async (app) => {
  await app.waitFor(async () => {
    if (await onView(app, "root.ready && root.backend.miningPlan.phase !== undefined") !== true) throw new Error("not yet");
  }, { timeout: 60000, interval: 500, description: "the view and its backend" });
  await onView(app, "root.closeSetup(); true");
  for (const config of [a, b]) {
    await call(app, `root.backend.generateConfig(${JSON.stringify(config)}, [], 0, 0, "", "", true, 0, "", false)`);
    await app.waitFor(async () => { if (!existsSync(config)) throw new Error("no config yet"); },
                      { timeout: 60000, interval: 500, description: config });
    appendFileSync(config, ALONE);
  }
  await pick(app, a);
  await onView(app, "root.backend.startBlockchain(); true");
  await until(app, { running: true }, "the first node to run", 300000);
  await call(app, "root.backend.changeMiningPlan({ wanted: true })");
  await until(app, { mining: true, phase: "mining", failed: "" }, "the first node to mine");
});

test("plan nodes: picking another config leaves the running node mining", async (app) => {
  await pick(app, b);
  // Longer than the plan's 30 s tick.
  await sleep(32000);
  await until(app, { running: true, mining: true, wanted: true }, "the first node, still mining", 2000);
});

test("plan nodes: the other node starts with mining off and stays off", async (app) => {
  await onView(app, "root.backend.restartBlockchain(); true");
  await until(app, { running: true, wanted: false, mining: false, phase: "off" }, "the second node to run, not mining");
  // A plan that says mine asks the node within seconds of it coming online.
  await sleep(15000);
  await until(app, { running: true, wanted: false, mining: false, phase: "off" }, "the second node, still not mining", 2000);
});

test("plan nodes: back on the first node, its plan mines again", async (app) => {
  await pick(app, a);
  await onView(app, "root.backend.restartBlockchain(); true");
  await until(app, { running: true, mining: true, wanted: true }, "the first node to mine again");
});

test("plan nodes: stop", async (app) => {
  await onView(app, "root.backend.stopBlockchain(); true");
  await until(app, { running: false, mining: false }, "the node to stop");
  rmSync(dir, { recursive: true, force: true });
});

run();
