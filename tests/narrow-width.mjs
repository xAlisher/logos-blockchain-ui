// At a phone's width nothing on Wallet → Transfer or Bridge, or in their dialogs and menu, reaches
// past the view's right edge or the bordered box it sits in, and no text runs past its own box;
// the dialogs are bottom sheets there and the menu one in a phone-wide window, and widened again
// they are not. No node is started: the pages are fed what a running, caught-up node gives them,
// with the states #121/#126 added (Bridge's account, combining notes, a bridge on its way and
// done). Every test file shares one window size, so this narrows the view itself.
// Run with `nix run .#ui-tests`.
import { resolve } from "node:path";

const root = process.env.LOGOS_QT_MCP || new URL("../result-mcp", import.meta.url).pathname;
const { test, run } = await import(resolve(root, "test-framework/framework.mjs"));

// What the app gets in a 390 px window beside Basecamp's sidebar.
const PHONE = 290;
const A1 = "aa".repeat(32), A2 = "bb".repeat(32), A3 = "cc".repeat(32);
const DEPOSIT_CODE = "6nfWqVZUo1ur9fime3E12qnG6bkkhYGrodCKfwSmJYcNUv7";
// A LEZ account id is base58 with no spaces: the longest word on these pages.
const LEZ_ACCOUNT = "8xQzLEZaccount1234567890abcdefGHJKLMNPQRSTUV";
const HASH = "de".repeat(32);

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

// The window's top item, as wide as the window: a sheet's edge.
const WINDOW = "(function (it) { while (it.parent) it = it.parent; return it; })(dialog.contentItem)";

// Laid out again after a change, then nothing past the edge. `on`: the object whose context the
// check runs in.
async function nothingPastTheEdge(app, what, on = "blockchainRoot", top, edge) {
  let past = [];
  await app.waitFor(async () => {
    past = JSON.parse(await evalOn(app, on, pastTheEdge(top, edge)));
    if (past.length) throw new Error(`${what}: ${past.join(", ")}`);
  }, { timeout: 5000, interval: 250, description: `${what} inside the view` });
}

async function narrow(app, width) {
  await view(app, width ? `root.anchors.fill = undefined; root.width = ${width}` : "root.anchors.fill = root.parent");
}

// The Wallet tab, its pages fed what a running, caught-up node gives them.
const seed = `(function () {
  root.closeSetup()
  for (let i = 0; i < sectionTabs.count; ++i) { const t = sectionTabs.itemAt(i); if (t && t.objectName === "tabWallet") sectionTabs.currentIndex = i }
  walletView.accountRows = [{ address: "${A1}", name: "Mining rewards", roleLabel: "PoW claim", label: "Mining rewards · aaaaaaaa" },
                            { address: "${A2}", name: "", roleLabel: "Funding", label: "Funding · bbbbbbbb" },
                            { address: "${A3}", name: "Savings", roleLabel: "", label: "Savings · cccccccc" }]
  walletView.accountBalances = ({ "${A1}": "6420000000", "${A2}": "120000000000", "${A3}": "5000000000" })
  walletView.nodeRunning = true
  walletView.nodeOffReason = ""
  walletView.noteLimits = ({ "${A1}": { noteCount: 920, maxOneTxLepta: "5920000000", limited: true,
      limitsByRound: ["5920000000", "6010000000", "6100000000", "6180000000", "6260000000", "6330000000", "6400000000", "6420000000"] } })
  walletView.combineState = ({})
  walletView.bridgeState = ({})
  return true
})()`;

test("narrow width: the Wallet tab is up", async (app) => {
  await app.waitFor(async () => {
    if (await view(app, "root.ready") !== true) throw new Error("not yet");
  }, { timeout: 60000, interval: 500, description: "the view and its backend" });
  await view(app, seed);
  await app.waitFor(async () => {
    if (await view(app, "root.setupOpen") !== false) throw new Error("setup still open");
  }, { timeout: 10000, interval: 250, description: "the main page" });
});

test("narrow width: beside a wide page the dialogs and the menu are not sheets", async (app) => {
  if (await view(app, "root.width") < 840) throw new Error("the test window is not a desktop's");
  await view(app, "walletView.currentIndex = 2");
  await evalOn(app, "bridgeAmount", "reviewDialog.open()");
  await view(app, `receiveAddressDialog.accountRows = walletView.accountRows; receiveAddressDialog.ask("narrow-1", "lez_wallet_ui")`);
  try {
    await app.waitFor(async () => {
      if (await evalOn(app, "bridgeAmount", "reviewDialog.visible && !reviewDialog.sheet") !== true) throw new Error("the review is a sheet");
      if (await view(app, "receiveAddressDialog.visible && !receiveAddressDialog.sheet") !== true) throw new Error("the account dialog is a sheet");
    }, { timeout: 5000, interval: 100, description: "both dialogs as dialogs" });
  } finally {
    await evalOn(app, "bridgeAmount", "reviewDialog.close()");
    await view(app, "receiveAddressDialog.dismiss()");
  }
  await view(app, "walletView.currentIndex = 1");
  await evalOn(app, "transferTo", "ownAccountsMenu.popupUnder(transferToField)");
  try {
    await app.waitFor(async () => {
      if (await evalOn(app, "transferOwnAccountsMenu", "visible && !sheet") !== true) throw new Error("a sheet");
    }, { timeout: 5000, interval: 100, description: "My accounts as a dropdown" });
  } finally {
    await evalOn(app, "transferOwnAccountsMenu", "close()");
  }
});

// A menu measures its window's overlay, so that is what is narrowed.
test("narrow width: in a phone-wide window My accounts is a sheet", async (app) => {
  await view(app, "walletView.currentIndex = 1");
  const full = await evalOn(app, "transferTo", "Overlay.overlay.width");
  await evalOn(app, "transferTo", "Overlay.overlay.width = 360");
  try {
    await evalOn(app, "transferTo", "ownAccountsMenu.popupUnder(transferToField)");
    await app.waitFor(async () => {
      if (await evalOn(app, "transferOwnAccountsMenu", "visible && sheet && width === 360") !== true)
        throw new Error(`not a sheet across the window: ${await evalOn(app, "transferOwnAccountsMenu", "JSON.stringify({ sheet: sheet, width: width })")}`);
    }, { timeout: 5000, interval: 100, description: "My accounts as a sheet" });
  } finally {
    await evalOn(app, "transferOwnAccountsMenu", "close()");
    await evalOn(app, "transferTo", `Overlay.overlay.width = ${full}`);
  }
  // Back in a wide window it drops down under the field again, as wide as the field: the sheet
  // didn't leave its width behind.
  await new Promise((r) => setTimeout(r, 500));
  await evalOn(app, "transferTo", "ownAccountsMenu.popupUnder(transferToField)");
  try {
    await app.waitFor(async () => {
      const s = JSON.parse(await evalOn(app, "transferTo",
        "JSON.stringify({ visible: ownAccountsMenu.visible, sheet: ownAccountsMenu.sheet, width: ownAccountsMenu.width, field: transferToField.width })"));
      if (!s.visible || s.sheet || Math.abs(s.width - s.field) > 1) throw new Error(JSON.stringify(s));
    }, { timeout: 5000, interval: 100, description: "My accounts as a dropdown as wide as the field" });
  } finally {
    await evalOn(app, "transferOwnAccountsMenu", "close()");
  }
});

test("narrow width: at a phone's width Transfer fits, in each of its states", async (app) => {
  await narrow(app, PHONE);
  await view(app, "walletView.currentIndex = 1");
  await evalOn(app, "transferAmountField", `d.pickedFrom = "${A2}"; transferAmountField.text = "2.5"; true`);
  await nothingPastTheEdge(app, "Transfer, ready");
  await evalOn(app, "transferAmountField", `d.pickRecipient("${A3}", "Savings"); true`);
  await nothingPastTheEdge(app, "Transfer, with one of your accounts as the recipient");
  // More than one transfer can carry: the limit, Combine and its plan.
  await evalOn(app, "transferAmountField", `d.pickedFrom = "${A1}"; transferAmountField.text = "6.3"; true`);
  await nothingPastTheEdge(app, "Transfer, over the note limit");
  await view(app, `walletView.combineState = ({ address: "${A1}", active: true, until: true, round: 3, rounds: 5, startedAtMs: Date.now() - 95000 })`);
  await nothingPastTheEdge(app, "Transfer, combining until it fits");
  await view(app, `walletView.combineState = ({ address: "${A1}", active: false, until: true, outcome: "cancelled", round: 3, rounds: 5, limitBeforeLepta: "5920000000", limitAfterLepta: "6100000000" })`);
  await nothingPastTheEdge(app, "Transfer, combining stopped");
  await view(app, `walletView.combineState = ({}); walletView.setTransferHash("${HASH}")`);
  await nothingPastTheEdge(app, "Transfer, sent");
});

test("narrow width: at a phone's width Bridge fits, in each of its states", async (app) => {
  await view(app, "walletView.currentIndex = 2");
  await evalOn(app, "bridgeAmount", `d.pickedFrom = "${A2}"; true`);
  await nothingPastTheEdge(app, "Bridge, no account yet");
  await view(app, `bridge.target = { accountId: "${LEZ_ACCOUNT}", label: "", depositCode: "${DEPOSIT_CODE}", source: "lez_wallet_ui" }; bridge.note = ""; bridge.channelCheck = "ok"`);
  await evalOn(app, "bridgeAmount", `amountField.text = "1.25"; true`);
  await nothingPastTheEdge(app, "Bridge, with an account named by another app");
  await view(app, `bridge.channelCheck = "error"; bridge.channelCheckDetail = "no answer"`);
  await nothingPastTheEdge(app, "Bridge, the channel check failed");
  await view(app, `bridge.channelCheck = "ok"`);
  await evalOn(app, "bridgeAmount", `d.pickedFrom = "${A1}"; amountField.text = "6.3"; true`);
  await nothingPastTheEdge(app, "Bridge, over the note limit");
  await evalOn(app, "bridgeAmount", `d.pickedFrom = "${A2}"; amountField.text = "1.25"; true`);
  await view(app, `walletView.bridgeState = ({ active: true, step: "waiting", amountLepta: "1250000000", to: "${LEZ_ACCOUNT}", splitHash: "${HASH}" })`);
  await nothingPastTheEdge(app, "Bridge, on its way");
  await view(app, `walletView.bridgeState = ({ active: false, step: "done", amountLepta: "1250000000", to: "${LEZ_ACCOUNT}", hash: "${HASH}" })`);
  await nothingPastTheEdge(app, "Bridge, deposited");
  await view(app, `walletView.bridgeState = ({}); bridge.refuse("lez_wallet_ui asked to deposit into a channel this version doesn't know. Nothing was filled in.")`);
  await nothingPastTheEdge(app, "Bridge, a refused account");
});

test("narrow width: at a phone's width the dialogs are bottom sheets, and fit", async (app) => {
  await view(app, `bridge.target = { accountId: "${LEZ_ACCOUNT}", label: "", depositCode: "${DEPOSIT_CODE}", source: "" }; bridge.note = ""; bridge.channelCheck = "ok"`);
  await evalOn(app, "bridgeAmount", "reviewDialog.open()");
  try {
    await app.waitFor(async () => {
      if (await evalOn(app, "bridgeAmount", "reviewDialog.visible && reviewDialog.sheet") !== true) throw new Error("not a sheet");
    }, { timeout: 5000, interval: 100, description: "the review as a sheet" });
    await nothingPastTheEdge(app, "the review", "bridgeReviewBody", "dialog.contentItem.parent", WINDOW);
  } finally {
    await evalOn(app, "bridgeAmount", "reviewDialog.close()");
  }
  for (const rows of ["walletView.accountRows", "[]"]) {
    await view(app, `receiveAddressDialog.accountRows = ${rows}; receiveAddressDialog.ask("narrow-2", "lez_wallet_ui")`);
    try {
      await app.waitFor(async () => {
        if (await view(app, "receiveAddressDialog.visible && receiveAddressDialog.sheet") !== true) throw new Error("not a sheet");
      }, { timeout: 5000, interval: 100, description: "the account dialog as a sheet" });
      await nothingPastTheEdge(app, "the account dialog", "receiveAddressBody", "dialog.contentItem.parent", WINDOW);
    } finally {
      await view(app, "receiveAddressDialog.dismiss()");
    }
  }
});

// A sheet slides in. The request it shows can go (answered elsewhere, intents_module started
// over) before the slide ends: the sheet goes with it, not left up for a request nobody waits for.
test("narrow width: the account sheet closes when its request goes while it slides in", async (app) => {
  const sliding = await view(app, `(function () {
      receiveAddressDialog.ask("narrow-gone", "lez_wallet_ui")
      const sliding = receiveAddressDialog.visible && !receiveAddressDialog.opened
      root.showReceiveAddress()
      return sliding
  })()`);
  try {
    if (sliding !== true) throw new Error("the sheet didn't slide in: this case proves nothing");
    await app.waitFor(async () => {
      if (await view(app, "receiveAddressDialog.visible") !== false) throw new Error("still up");
    }, { timeout: 3000, interval: 100, description: "the sheet to close" });
  } finally {
    await view(app, "receiveAddressDialog.dismiss()");
  }
});

test("narrow width: widened again, the dialogs are not sheets", async (app) => {
  await narrow(app, 0);
  await view(app, `receiveAddressDialog.ask("narrow-3", "lez_wallet_ui")`);
  try {
    await app.waitFor(async () => {
      if (await view(app, "receiveAddressDialog.visible && !receiveAddressDialog.sheet") !== true) throw new Error("still a sheet");
    }, { timeout: 5000, interval: 100, description: "the account dialog as a dialog" });
  } finally {
    await view(app, "receiveAddressDialog.dismiss()");
  }
});

run();
