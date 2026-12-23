// A dialog shown over the app's window stays inside it, however tall its content: its body
// scrolls, and its title and buttons stay on screen. Rewards' Ready to claim lists every voucher,
// so with many it is taller than any window; the others are opened in a window made short.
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
const view = (app, e) => evalOn(app, "resetDatabaseDialog", e);   // BlockchainView.qml
const rewards = (app, e) => evalOn(app, "readyToClaimCard", e);   // LeaderRewardsView.qml
const mining = (app, e) => evalOn(app, "claimableTicketsCard", e); // MiningView.qml

// `dialog` (an id in the context of `on`) inside the window it is shown over, and where its
// buttons are.
const placement = (dialog) => `JSON.stringify({ visible: ${dialog}.visible, y: ${dialog}.y, height: ${dialog}.height,
  window: ${dialog}.parent.height, footer: ${dialog}.footer ? ${dialog}.footer.mapToItem(${dialog}.parent, 0, 0).y + ${dialog}.footer.height : 0,
  body: ${dialog}.contentItem.height, content: ${dialog}.contentItem.contentHeight })`;

async function fits(app, on, dialog, what, scrolls = false) {
  let p = {};
  await app.waitFor(async () => {
    p = JSON.parse(await evalOn(app, on, placement(dialog)));
    if (!p.visible) throw new Error("not shown");
    if (p.y < -1 || p.y + p.height > p.window + 1) throw new Error(`${what} runs past the window: ${JSON.stringify(p)}`);
    if (p.footer > p.window + 1) throw new Error(`${what}'s buttons are past the window: ${JSON.stringify(p)}`);
    if (scrolls && !(p.content > p.body + 1)) throw new Error(`${what}'s body doesn't scroll: ${JSON.stringify(p)}`);
  }, { timeout: 5000, interval: 200, description: `${what} inside the window` });
}

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

test("dialogs fit: the view is up", async (app) => {
  await app.waitFor(async () => {
    if (await view(app, "root.ready") !== true) throw new Error("not yet");
  }, { timeout: 60000, interval: 500, description: "the view and its backend" });
  await view(app, "root.closeSetup(); true");
});

test("dialogs fit: Ready to claim with many vouchers stays inside the window, and its list scrolls", async (app) => {
  const vouchers = Array.from({ length: 40 }, (_, i) => ({
    commitment: (16 + i).toString(16).repeat(32), nullifier: (100 + i).toString(16).repeat(32) }));
  const json = JSON.stringify({ reward_amount: "1000000", total_claimable: "40000000", tip: "ab".repeat(32), vouchers });
  await rewards(app, `(function () { root.vouchersJson = ${JSON.stringify(json)}; voucherDialog.open(); return true })()`);
  try {
    await fits(app, "readyToClaimCard", "voucherDialog", "Ready to claim", true);
  } finally {
    await rewards(app, "voucherDialog.close(); true");
    await view(app, "leaderRewardsView.vouchersJson = Qt.binding(function () { return root.claimableVouchersJson }); true");
  }
});

// The window's overlay, where these dialogs are shown, made shorter than each of them (the
// shortest is 175), then given its height back.
test("dialogs fit: in a short window every dialog stays inside it", async (app) => {
  const full = await view(app, "Overlay.overlay.height");
  await view(app, "Overlay.overlay.height = 160; true");
  const failed = [];
  try {
    for (const [what, on, dialog, open, close] of [
      ["Reset the database", "resetDatabaseDialog", "resetDatabaseDialog", `resetDatabaseDialog.ask("/home/someone/.local/share/logos/blockchain/db")`, "resetDatabaseDialog.close()"],
      ["Set up auto-claim", "claimableTicketsCard", "autoClaimSetupDialog", "autoClaimSetupDialog.begin()", "autoClaimSetupDialog.close()"],
      ["The node's config", "resetDatabaseDialog", "configUpgradeDialog", "configUpgradeDialog.configState = BlockchainBackend.ConfigStale",
       "configUpgradeDialog.configState = Qt.binding(function () { return root.backend ? root.backend.configState : BlockchainBackend.ConfigUnknown })"],
    ]) {
      await evalOn(app, on, `(function () { ${open}; return true })()`);
      try {
        await fits(app, on, dialog, what);
      } catch (e) {
        failed.push(e.message);
      } finally {
        await evalOn(app, on, `(function () { ${close}; return true })()`);
        await sleep(300);
      }
    }
  } finally {
    await view(app, `Overlay.overlay.height = ${full}; true`);
  }
  if (failed.length) throw new Error(failed.join("\n    "));
});

run();
