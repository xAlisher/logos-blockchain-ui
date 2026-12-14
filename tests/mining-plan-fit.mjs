// The Mining tab's plan fits the window with a filled plan: a share of the stake or a balance
// to stop at, a payout account with a long name, and hours set. At the width a 390 px window
// leaves the app beside Basecamp's sidebar, and at a tablet's and a desktop's, nothing reaches
// past the page's right edge or the bordered box it sits in, and no text runs past its own box.
// No node is started: the plan is fed what a running node's backend reports.
// Run with `nix run .#ui-tests`.
import { resolve } from "node:path";

const root = process.env.LOGOS_QT_MCP || new URL("../result-mcp", import.meta.url).pathname;
const { test, run } = await import(resolve(root, "test-framework/framework.mjs"));

// What the app gets beside Basecamp's sidebar in a 390, a 700 and a 1280 px window.
const WIDTHS = [290, 600, 1180];
const PAYEE = "ab".repeat(32);

// Evaluated in the context of the object, so the ids of its file resolve.
async function evalOn(app, objectName, expression) {
  const match = ((await app.findByProperty("objectName", objectName)).matches ?? [])[0];
  if (!match) throw new Error(`no ${objectName}`);
  const res = await app.inspector.send("evaluate", { objectId: match.id, expression });
  if (res.error) throw new Error(res.error);
  return res.result;
}
const view = (app, expression) => evalOn(app, "blockchainRoot", expression);

// The outermost visible items under `top` whose right edge passes `edge`'s (the view, or for a
// dialog the window), or the right edge of the bordered box they sit in, and any text wider than
// its own box (a word too long to wrap). A sideways scroller's content is its own, and so are a
// tab bar's tabs. Both are expressions in the context `pastTheEdge` is evaluated in.
const pastTheEdge = (top = "root", edge = "root") => `(function () {
  var out = [], edgeItem = ${edge};
  function name(it) { return (it.objectName ? it.objectName + " " : "") + String(it).replace(/\\(0x.*$/, "").replace(/_QMLTYPE_\\d+/, ""); }
  function isText(it) { return it.textFormat !== undefined && it.contentWidth !== undefined && it.flickableDirection === undefined; }
  function walk(it, limit, box) {
    if (!it || !it.visible || it.width <= 0 || it.opacity === 0) return;
    if (String(it).indexOf("QQuickItem(") === 0 && it.children.length === 0) return;
    var right = it.mapToItem(edgeItem, 0, 0).x + it.width;
    if (right > limit + 1) { out.push(name(it) + " to " + Math.round(right) + " past " + box + " at " + Math.round(limit)); return; }
    // Unless it elides: 3 is Text.ElideNone.
    if (isText(it) && it.text.length > 0 && (it.elide === undefined || it.elide === 3) && it.contentWidth > it.width + 1) {
      out.push(name(it) + " " + JSON.stringify(String(it.text).slice(0, 40)) + " runs " + Math.round(it.contentWidth - it.width) + " px past its box");
      return;
    }
    if (it.contentWidth !== undefined && it.flickableDirection !== undefined && it.contentWidth > it.width + 1) return;
    if (String(it).indexOf("LogosTabBar") === 0) return;
    var bordered = it.border !== undefined && it.border.width > 0;
    for (var i = 0; i < it.children.length; i++)
      walk(it.children[i], bordered ? right : limit, bordered ? name(it) : box);
  }
  walk(${top}, edgeItem.width, "the edge");
  return JSON.stringify(out);
})()`;

// The plan as the backend reports it once a node runs, and the account it pays into.
const feed = (plan) => `(function () {
  const account = { address: "${PAYEE}", name: "Mining rewards for the community node", roleLabel: "PoW claim",
                    label: "Mining rewards for the community node · abababab…abab" }
  miningView.accounts = [account]
  miningView.nodeRunning = true
  miningController.accounts = [account]
  miningController.powStatusKnown = true
  miningController.claimTargets = [{ address: "${PAYEE}", thresholdLepta: "18446744073709551615", noCap: true,
                                     balanceLepta: "8186737975", balanceKnown: true, reached: false }]
  miningController.plan = ${JSON.stringify(plan)}
  return true
})()`;

const PLAN = { wanted: true, goalMode: 1, sharePercent: 0.7, goalBalanceLepta: "123456789123456789", scheduleMode: 1,
               fromHour: 23, toHour: 7, networkStakeLepta: "25200000000000", goalLepta: "176400000000", phase: "outsideHours" };

async function nothingPastTheEdge(app, what) {
  let past = [];
  await app.waitFor(async () => {
    past = JSON.parse(await view(app, pastTheEdge("miningView", "miningScroll")));
    if (past.length) throw new Error(`${what}: ${past.join(", ")}`);
  }, { timeout: 5000, interval: 250, description: `${what} inside the page` });
}

test("plan fits: the Mining tab is up, with a plan", async (app) => {
  await app.waitFor(async () => {
    if (await view(app, "root.ready") !== true) throw new Error("not yet");
  }, { timeout: 60000, interval: 500, description: "the view and its backend" });
  await view(app, `(function () {
    root.closeSetup()
    for (let i = 0; i < sectionTabs.count; ++i) { const t = sectionTabs.itemAt(i); if (t && t.objectName === "tabMining") sectionTabs.currentIndex = i }
    return true
  })()`);
  await view(app, feed(PLAN));
  if (await evalOn(app, "miningGoalShare", "visible") !== true) throw new Error("the share slider isn't shown");
  if (await evalOn(app, "miningScheduleFrom", "visible") !== true) throw new Error("the hours aren't shown");
});

test("plan fits: a share of the stake, a long account and hours, at each width", async (app) => {
  const failed = [];
  try {
    for (const width of WIDTHS) {
      await view(app, `root.anchors.fill = undefined; root.width = ${width}; true`);
      try { await nothingPastTheEdge(app, `at ${width} px`); } catch (e) { failed.push(e.message); }
    }
  } finally {
    await view(app, "root.anchors.fill = root.parent; true");
  }
  if (failed.length) throw new Error(failed.join("\n    "));
});

test("plan fits: a balance with every digit, at each width", async (app) => {
  await view(app, feed({ ...PLAN, goalMode: 2, goalLepta: PLAN.goalBalanceLepta }));
  if (await evalOn(app, "miningGoalBalance", "visible") !== true) throw new Error("the goal field isn't shown");
  const failed = [];
  try {
    for (const width of WIDTHS) {
      await view(app, `root.anchors.fill = undefined; root.width = ${width}; true`);
      try { await nothingPastTheEdge(app, `at ${width} px`); } catch (e) { failed.push(e.message); }
    }
  } finally {
    await view(app, "root.anchors.fill = root.parent; true");
  }
  if (failed.length) throw new Error(failed.join("\n    "));
});

run();
