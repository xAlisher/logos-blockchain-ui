// The plan panel's goal field and share slider (#116): what the person is still typing or
// dragging never reaches the backend. A goal applies on Enter or when the field loses focus,
// the share when the slider is let go. The field shows the plan's goal whenever it isn't being
// edited, also after a change made elsewhere. No node is started.
// Run with `nix run .#ui-tests`.
import { resolve } from "node:path";

const root = process.env.LOGOS_QT_MCP || new URL("../result-mcp", import.meta.url).pathname;
const { test, run } = await import(resolve(root, "test-framework/framework.mjs"));

// Evaluated in the context of the object, so the ids of its file resolve.
async function evalOn(app, objectName, expression) {
  const match = ((await app.findByProperty("objectName", objectName)).matches ?? [])[0];
  if (!match) throw new Error(`no ${objectName}`);
  const res = await app.inspector.send("evaluate", { objectId: match.id, expression });
  if (res.error) throw new Error(`${objectName}: ${res.error}`);
  return res.result;
}
const view = (app, e) => evalOn(app, "blockchainRoot", e);       // BlockchainView.qml
const field = (app, e) => evalOn(app, "miningGoalBalance", e);   // the goal field itself
const plan = async (app) => JSON.parse(await view(app, "JSON.stringify(root.backend.miningPlan)"));
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

function expectEqual(actual, expected, what) {
  if (actual !== expected) throw new Error(`${what}: expected ${JSON.stringify(expected)}, got ${JSON.stringify(actual)}`);
}

// A change sent the way the panel sends one, applied once the backend's plan shows it.
async function change(app, changes) {
  await view(app, `(function () { miningController.planChangeRequested(${JSON.stringify(changes)}); return true })()`);
  await app.waitFor(async () => {
    const p = await plan(app);
    for (const [k, v] of Object.entries(changes))
      if (p[k] !== v) throw new Error(`${k} not applied yet`);
  }, { timeout: 10000, interval: 250, description: `the backend to apply ${JSON.stringify(changes)}` });
}

// The plan panel scrolled into view, so a click lands on what it names.
const scrollTo = (name) => `(function () {
  let it = null
  const find = (o) => { if (!o || it) return; if (o.objectName === "${name}") { it = o; return } for (const c of o.children) find(c) }
  find(root)
  let p = it.parent
  while (p && p.contentY === undefined) p = p.parent
  p.contentY = Math.max(0, Math.min(it.mapToItem(p.contentItem, 0, 0).y - 100, p.contentHeight - p.height))
  return true
})()`;

test("plan fields: the view is up, on the Mining tab", async (app) => {
  await app.waitFor(async () => {
    if (await view(app, "root.ready && root.backend.miningPlan.phase !== undefined") !== true) throw new Error("not yet");
  }, { timeout: 60000, interval: 500, description: "the view, its backend and the plan" });
  await view(app, `(function () {
    root.closeSetup()
    for (let i = 0; i < sectionTabs.count; ++i) { const t = sectionTabs.itemAt(i); if (t && t.objectName === "tabMining") sectionTabs.currentIndex = i }
    return true
  })()`);
});

// Typing "15" passes through "1". With 8 TestToken staked, a goal of 1 is reached, so a
// half-typed goal would stop mining and start it again a moment later.
test("plan fields: typing a goal sends only the finished amount", async (app) => {
  await change(app, { goalMode: 2, goalBalanceLepta: "12000000000" });
  await app.waitFor(async () => {
    if (await field(app, "visible") !== true) throw new Error("not shown");
  }, { timeout: 5000, interval: 200, description: "the goal field" });
  await field(app, `(function () { textInput.forceActiveFocus(); text = ""; textInput.insert(textInput.cursorPosition, "1"); return text })()`);
  await sleep(800);
  expectEqual((await plan(app)).goalBalanceLepta, "12000000000", "the goal while \"1\" is typed");
  await field(app, `(function () { textInput.insert(textInput.cursorPosition, "5"); return text })()`);
  await sleep(800);
  expectEqual((await plan(app)).goalBalanceLepta, "12000000000", "the goal while \"15\" is typed");
  // Done typing: the field loses focus.
  await view(app, "root.forceActiveFocus(); true");
  await app.waitFor(async () => {
    const g = (await plan(app)).goalBalanceLepta;
    if (g !== "15000000000") throw new Error(`goal ${g}`);
  }, { timeout: 5000, interval: 200, description: "the goal typed, once the field is left" });
  expectEqual(await field(app, "text"), "15", "the field after the goal applied");
});

test("plan fields: what isn't an amount is not sent, and an empty field shows the goal again", async (app) => {
  await field(app, `(function () { textInput.forceActiveFocus(); text = ""; for (const c of "1e3") textInput.insert(textInput.cursorPosition, c); return text })()`);
  await view(app, "root.forceActiveFocus(); true");
  await sleep(800);
  expectEqual((await plan(app)).goalBalanceLepta, "15000000000", "the goal after 1e3 was left");
  expectEqual(await field(app, "text"), "1e3", "the field keeps what was typed");
  expectEqual(await evalOn(app, "miningGoalBalanceError", "visible && text.length > 0"), true, "a word on why 1e3 isn't sent");
  await field(app, `(function () { textInput.forceActiveFocus(); text = ""; return text })()`);
  await view(app, "root.forceActiveFocus(); true");
  await sleep(800);
  expectEqual((await plan(app)).goalBalanceLepta, "15000000000", "the goal after an empty field was left");
  expectEqual(await field(app, "text"), "15", "the field after an empty field was left");
});

// A goal set while the field is hidden, or changed while it isn't being edited, shows there.
test("plan fields: the field shows the plan's goal after a change made elsewhere", async (app) => {
  await change(app, { goalMode: 0 });
  await change(app, { goalMode: 2, goalBalanceLepta: "7000000000" });
  await app.waitFor(async () => {
    const t = await field(app, "visible ? text : 'hidden'");
    if (t !== "7") throw new Error(`the field reads ${JSON.stringify(t)}`);
  }, { timeout: 5000, interval: 200, description: "the field to read 7" });
  expectEqual((await plan(app)).goalBalanceLepta, "7000000000", "the goal after the field was shown");
  await change(app, { goalBalanceLepta: "8500000000" });
  await app.waitFor(async () => {
    const t = await field(app, "text");
    if (t !== "8.5") throw new Error(`the field reads ${JSON.stringify(t)}`);
  }, { timeout: 5000, interval: 200, description: "the field to read 8.5" });
});

// A press and a release on the track: one change, the share under the thumb, rounded.
test("plan fields: the share applies when the slider is let go", async (app) => {
  await change(app, { goalMode: 1, sharePercent: 0.5 });
  await view(app, scrollTo("miningGoalShare"));
  await sleep(500);
  const match = ((await app.findByProperty("objectName", "miningGoalShare")).matches ?? [])[0];
  await app.inspector.send("click", { objectId: match.id });
  let p = {};
  await app.waitFor(async () => {
    p = await plan(app);
    if (p.sharePercent === 0.5) throw new Error("not applied");
  }, { timeout: 5000, interval: 200, description: "the share under the thumb" });
  const held = await evalOn(app, "miningGoalShare", "Math.round(value * 100) / 100");
  expectEqual(p.sharePercent, held, "the share applied");
  if (!(p.sharePercent > 0.9 && p.sharePercent < 1.1)) throw new Error(`a click mid-track set ${p.sharePercent}`);
});

run();
