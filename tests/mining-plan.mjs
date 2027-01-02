// The mining plan (#116) lives in the backend: it keeps the plan, decides, and starts
// or stops mining. These drive it the way the view does (miningController's
// planChangeRequested → changeMiningPlan) and check what it refuses and when it holds
// back. No node is started. Run with `nix run .#ui-tests`.
import { existsSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";

const root = process.env.LOGOS_QT_MCP || new URL("../result-mcp", import.meta.url).pathname;
const { test, run } = await import(resolve(root, "test-framework/framework.mjs"));

// The view's root is found by its own property: it sets no objectName.
async function onView(app, expression) {
  const match = ((await app.findByProperty("everReady")).matches ?? [])[0];
  if (!match) throw new Error("no view");
  const res = await app.inspector.send("evaluate", { objectId: match.id, expression });
  if (res.error) throw new Error(res.error);
  return res.result;
}

const plan = async (app) => JSON.parse(await onView(app, "JSON.stringify(root.backend.miningPlan)"));

async function planReady(app) {
  await app.waitFor(async () => {
    const p = await onView(app, "root.backend !== null && root.backend.miningPlan.phase !== undefined");
    if (p !== true) throw new Error("no plan yet");
  }, { timeout: 60000, interval: 500, description: "the backend's mining plan" });
}

// Sends a change the way the plan panel does and waits for the backend's answer: the
// refusal text, or "" once the plan shows the change.
async function change(app, changes) {
  await onView(app, `(function () { _d.miningError = ""; miningController.planChangeRequested(${JSON.stringify(changes)}) })()`);
  let error = "";
  await app.waitFor(async () => {
    error = await onView(app, "_d.miningError");
    if (error.length > 0) return;
    const p = await plan(app);
    for (const [k, v] of Object.entries(changes))
      if (p[k] !== v) throw new Error(`${k} not applied yet`);
  }, { timeout: 10000, interval: 250, description: `the backend to answer ${JSON.stringify(changes)}` });
  return error;
}

function expectEqual(actual, expected, what) {
  if (actual !== expected) throw new Error(`${what}: expected ${JSON.stringify(expected)}, got ${JSON.stringify(actual)}`);
}

test("mining plan: the backend keeps it and says what it decides", async (app) => {
  await planReady(app);
  const p = await plan(app);
  for (const k of ["wanted", "goalMode", "goalBalanceLepta", "scheduleMode", "fromHour", "toHour", "goalLepta", "phase", "failed"])
    if (!(k in p)) throw new Error(`miningPlan has no ${k}`);
});

test("mining plan: a change out of range is refused and changes nothing", async (app) => {
  await planReady(app);
  const before = await plan(app);
  const refused = [
    [{ goalMode: 2 }, /goalMode must be/],
    [{ goalBalanceLepta: "12abc" }, /goalBalanceLepta must be/],
    [{ goalBalanceLepta: "0" }, /goalBalanceLepta must be/],
    [{ scheduleMode: 2 }, /scheduleMode must be/],
    [{ fromHour: 24 }, /fromHour must be/],
    [{ toHour: 1.5 }, /toHour must be/],
    [{ wanted: "yes" }, /wanted must be/],
    [{ goalMode: "1" }, /goalMode must be/],
    [{ startNow: true }, /Unknown mining plan setting/],
    // All or none: the valid half of a refused call is not applied either.
    [{ goalMode: 1 - before.goalMode, fromHour: 99 }, /fromHour must be/],
  ];
  for (const [changes, why] of refused) {
    const error = await change(app, changes);
    if (!why.test(error)) throw new Error(`${JSON.stringify(changes)}: expected a refusal matching ${why}, got ${JSON.stringify(error)}`);
    const after = await plan(app);
    for (const k of ["wanted", "goalMode", "goalBalanceLepta", "scheduleMode", "fromHour", "toHour"])
      expectEqual(after[k], before[k], `${k} after ${JSON.stringify(changes)}`);
  }
});

test("mining plan: a valid change applies and sets the goal", async (app) => {
  await planReady(app);
  expectEqual(await change(app, { goalMode: 1, goalBalanceLepta: "7000000000" }), "", "the refusal");
  expectEqual((await plan(app)).goalLepta, "7000000000", "the balance goal");
  expectEqual(await change(app, { goalMode: 0, scheduleMode: 1, fromHour: 22, toHour: 7 }), "", "the refusal");
  expectEqual((await plan(app)).goalLepta, "", "no goal");
  expectEqual(await change(app, { scheduleMode: 0 }), "", "the refusal");
});

test("mining plan: with no node it holds back", async (app) => {
  await planReady(app);
  expectEqual(await onView(app, "root.backend.status === BlockchainBackend.Running"), false, "a running node");
  expectEqual(await change(app, { wanted: true }), "", "the refusal");
  const p = await plan(app);
  expectEqual(p.phase, "nodeOff", "the phase");
  // Its tick is 30 s; give it one and check it asked the node for nothing.
  await new Promise((r) => setTimeout(r, 31000));
  expectEqual(await onView(app, "root.backend.miningRequested"), false, "mining asked for");
  expectEqual(await onView(app, "root.backend.autoClaimRunning"), false, "auto-claim asked for");
  expectEqual(await change(app, { wanted: false }), "", "the refusal");
  expectEqual((await plan(app)).phase, "off", "the phase once turned off");
});

// Settings and the wizard switch nodes by setting userConfig.
async function useConfig(app, path) {
  await onView(app, `root.backend.userConfig = ${JSON.stringify(path)}; true`);
  await app.waitFor(async () => {
    if (await onView(app, "root.backend.userConfig") !== path) throw new Error("not switched yet");
  }, { timeout: 10000, interval: 200, description: `the config ${path}` });
}

async function waitForPlan(app, expected, what) {
  await app.waitFor(async () => {
    const p = await plan(app);
    for (const [k, v] of Object.entries(expected)) expectEqual(p[k], v, `${what}: ${k}`);
  }, { timeout: 5000, interval: 250, description: what });
}

test("mining plan: each node keeps its own, and a new node starts with mining off", async (app) => {
  await planReady(app);
  const dir = mkdtempSync(join(tmpdir(), "mining-plan-"));
  const before = await onView(app, "root.backend.userConfig");
  try {
    const [a, b] = ["a.yaml", "b.yaml"].map((f) => join(dir, f));
    for (const f of [a, b]) writeFileSync(f, "");
    await useConfig(app, a);
    const first = { wanted: true, goalMode: 1, goalBalanceLepta: "7000000000", scheduleMode: 1, fromHour: 3, toHour: 4 };
    expectEqual(await change(app, first), "", "the refusal");

    await useConfig(app, b);
    await waitForPlan(app, { wanted: false, goalMode: 0, scheduleMode: 0 }, "the second node's plan");
    expectEqual(await change(app, { goalMode: 1, goalBalanceLepta: "9000000000" }), "", "the refusal");

    await useConfig(app, a);
    await waitForPlan(app, first, "the first node's plan, back on it");

    // A new node in a place an older one had: its plan does not come back.
    const c = join(dir, "node", "user_config.yaml");
    await useConfig(app, c);
    expectEqual(await change(app, first), "", "the refusal");
    await onView(app, `(function () {
      logos.watch(root.backend.generateConfig(${JSON.stringify(c)}, [], 0, 0, "", "", true, 0, "", false),
                  function (r) { if (!r.success) console.warn("mining plan test: " + r.error) },
                  function (e) { console.warn("mining plan test: " + e) })
      return true
    })()`);
    await app.waitFor(async () => { if (!existsSync(c)) throw new Error("no config yet"); },
                      { timeout: 30000, interval: 250, description: "the new node's config" });
    await waitForPlan(app, { wanted: false, goalMode: 0, scheduleMode: 0 }, "the new node's plan");
  } finally {
    await useConfig(app, before);
    rmSync(dir, { recursive: true, force: true });
  }
});

// What the node refuses, the plan names and the Mining card says.
test("mining plan: a request the node refused shows on the Mining card", async (app) => {
  await planReady(app);
  try {
    for (const [failed, words] of [["claiming", /Claiming failed/], ["starting", /Start failed/], ["stopping", /Stop failed/]]) {
      await onView(app, `miningController.plan = { wanted: true, phase: "mining", failed: ${JSON.stringify(failed)} }; true`);
      const caption = await onView(app, "miningController.cardCaption");
      if (!words.test(caption)) throw new Error(`${failed}: the card says ${JSON.stringify(caption)}`);
    }
  } finally {
    await onView(app, "miningController.plan = Qt.binding(function () { return root.backend ? root.backend.miningPlan : ({}) }); true");
  }
});

run();
