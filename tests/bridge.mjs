// The Bridge page, driven through the view's own functions. What other apps can and can't
// make this app do goes through intents_module: tests/intents.mjs. No node is started, so the
// bridge's form is fed its inputs directly where a test needs a ready one.
// Run with `nix run .#ui-tests`.
import { resolve } from "node:path";

const root = process.env.LOGOS_QT_MCP || new URL("../result-mcp", import.meta.url).pathname;
const { test, run } = await import(resolve(root, "test-framework/framework.mjs"));

// This build's LEZ channel (metadata lez_channel_id).
const CHANNEL = "04".repeat(32);
// base58 of 01 00 00 + a 32-byte key commitment: a public LEZ account.
const DEPOSIT_CODE = "6nfWqVZUo1ur9fime3E12qnG6bkkhYGrodCKfwSmJYcNUv7";
const ACCOUNT = "ab".repeat(32);

// Evaluated in the context of the object, so that file's ids resolve. The view's root
// is found by its own property: it sets no objectName.
async function evalOn(app, property, value, expression) {
  const res0 = value === undefined ? await app.findByProperty(property)
                                   : await app.inspector.send("findByProperty", { property, value });
  const match = (res0.matches ?? [])[0];
  if (!match) throw new Error(`no object with ${property}${value === undefined ? "" : "=" + value}`);
  const res = await app.inspector.send("evaluate", { objectId: match.id, expression });
  if (res.error) throw new Error(res.error);
  return res.result;
}
const onView = (app, expression) => evalOn(app, "everReady", undefined, expression);
const onNamed = (app, name, expression) => evalOn(app, "objectName", name, expression);

function expectEqual(actual, expected, what) {
  if (actual !== expected) throw new Error(`${what}: expected ${JSON.stringify(expected)}, got ${JSON.stringify(actual)}`);
}

async function viewReady(app) {
  await app.waitFor(async () => {
    if (await onView(app, "root.backend !== null && bridge.channel.length === 64") !== true)
      throw new Error("backend not up yet");
  }, { timeout: 60000, interval: 500, description: "the view and its backend" });
  expectEqual(await onView(app, "bridge.channel"), CHANNEL, "this build's LEZ channel");
}

// What the Bridge page says about an ask's outcome (backend.lezAccountAsk), once per ask.
// tests/intents.mjs asks through the real intents_module; this covers each outcome's words.
test("bridge: each lez.choose_deposit_account outcome shows once, in words", async (app) => {
  await viewReady(app);
  const r = JSON.parse(await onView(app, `(function () {
      const out = {}
      bridge.askShown = 1000
      bridge.target = null; bridge.note = ""
      bridge.showAsk({ n: 1001, state: "error", error: "unavailable" })
      out.unavailable = bridge.note
      bridge.note = ""
      bridge.showAsk({ n: 1001, state: "error", error: "unavailable" })
      out.again = bridge.note
      bridge.showAsk({ n: 1002, state: "asking" })
      out.asking = bridge.note
      bridge.showAsk({ n: 1002, state: "error", error: "cancelled" })
      out.cancelled = bridge.note
      bridge.showAsk({ n: 1003, state: "error", error: "unreachable" })
      out.unreachable = bridge.note
      bridge.showAsk({ n: 1004, state: "refused", refused: "bad_deposit_code" })
      out.refused = bridge.note
      bridge.showAsk({ n: 1005, state: "ok", target: { accountId: "acct", label: "", depositCode: "${DEPOSIT_CODE}", source: "" } })
      out.target = bridge.target
      out.okNote = bridge.note
      return JSON.stringify(out)
  })()`));
  expectEqual(r.unavailable, "No installed app can give a LEZ account. Install the LEZ App from Package Manager, then try again.", "no app gives a LEZ account");
  expectEqual(r.again, "", "the same outcome again");
  expectEqual(r.asking, "", "while asking");
  expectEqual(r.cancelled, "", "a cancel");
  if (!/^Couldn't ask the other apps/.test(r.unreachable)) throw new Error(`unreachable: ${r.unreachable}`);
  expectEqual(r.refused, "That app gave a code that isn't a LEZ deposit code. Nothing was filled in.", "a refused account");
  expectEqual(r.target && r.target.depositCode, DEPOSIT_CODE, "the account taken");
  expectEqual(r.okNote, "", "no note once taken");
});

// The view outlives a connection to the backend. Connected again, to a backend that came back
// and counts its asks from 1 again, its outcomes show; to the same one, an outcome that settled
// meanwhile shows. One from before the view was first connected doesn't.
test("bridge: ask outcomes show after the view is connected again", async (app) => {
  await viewReady(app);
  // This view has shown ask 1000 of a backend; the one it is connected to again has asked nothing.
  const restarted = await onView(app, `(function () {
      bridge.target = null; bridge.note = ""
      bridge.showAsk({ instance: "the-backend-before", n: 1000, state: "error", error: "cancelled" })
      root.showIntentsHeld()
      bridge.showAsk({ n: 1, state: "error", error: "unreachable" })
      return bridge.note
  })()`);
  if (!/^Couldn't ask the other apps/.test(restarted)) throw new Error(`after the backend came back: "${restarted}"`);
  // A backend that came back and has asked once already.
  const asked = await onView(app, `(function () {
      bridge.note = ""
      bridge.showAsk({ instance: "the-backend-before", n: 1000, state: "error", error: "cancelled" })
      bridge.showAsk({ instance: "the-backend-now", n: 1, state: "error", error: "unreachable" })
      return bridge.note
  })()`);
  if (!/^Couldn't ask the other apps/.test(asked)) throw new Error(`the first ask of a backend that came back: "${asked}"`);
  const r = JSON.parse(await onView(app, `(function () {
      const out = {}
      // The same backend: ask 2 settled while the view wasn't connected.
      bridge.note = ""
      bridge.showHeldAsk({ instance: "the-backend-now", n: 2, state: "error", error: "unreachable" })
      out.meanwhile = bridge.note
      // A view connected for the first time: what the backend holds from before isn't shown.
      bridge.note = ""; bridge.connectedBefore = false
      bridge.showHeldAsk({ instance: "the-backend-now", n: 3, state: "error", error: "unreachable" })
      out.first = bridge.note
      out.firstShown = bridge.askShown
      bridge.connectedBefore = true
      return JSON.stringify(out)
  })()`));
  if (!/^Couldn't ask the other apps/.test(r.meanwhile)) throw new Error(`settled meanwhile: "${r.meanwhile}"`);
  expectEqual(r.first, "", "an outcome from before the view");
  expectEqual(r.firstShown, 3, "the ask counted as shown");
});

// The form fed what a running, caught-up node gives it, so only the channel check differs.
test("bridge: Review waits for the channel check", async (app) => {
  await viewReady(app);
  // Evaluated on an item declared in BridgeView.qml, so root and d are BridgeView's.
  const states = JSON.parse(await onNamed(app, "bridgeAmount", `(function () {
      root.nodeRunning = true
      root.nodeOffReason = ""
      root.accountRows = [{ address: "${ACCOUNT}", label: "Test" }]
      root.accountBalances = ({ "${ACCOUNT}": "5000000000" })
      root.target = { accountId: "acct", label: "", depositCode: "${DEPOSIT_CODE}", source: "test_app" }
      root.targetNote = ""
      d.pickedFrom = "${ACCOUNT}"
      amountField.text = "1"
      const out = {}
      for (const check of ["", "checking", "error", "missing", "ok"]) {
          root.channelCheck = check
          out[check || "none"] = d.canReview
      }
      return JSON.stringify(out)
  })()`));
  expectEqual(states.none, false, "Review before any check");
  expectEqual(states.checking, false, "Review while checking");
  expectEqual(states.error, false, "Review after a failed check");
  expectEqual(states.missing, false, "Review when the channel isn't on this network");
  expectEqual(states.ok, true, "Review once the channel is found");
});

// A LEZ account sent without a label shows as its id: one long word, which word wrap can't
// break. Beside Retry (a failed channel check) it used to run on under the button.
test("bridge: an unnamed LEZ account's id wraps beside Retry", async (app) => {
  await viewReady(app);
  // On screen: the Wallet tab's Bridge section, as a hand-off opens it. A fresh user dir has
  // no node config, so setup covers the tabs: closed as its Exit does.
  await onView(app, `(function () {
      root.closeSetup()
      for (let i = 0; i < sectionTabs.count; ++i) { const t = sectionTabs.itemAt(i); if (t && t.objectName === "tabWallet") sectionTabs.currentIndex = i }
      walletView.showBridge()
      return true
  })()`);
  await app.waitFor(async () => {
    if (await onNamed(app, "bridgeView", "visible") !== true) throw new Error("Bridge not on screen yet");
  }, { timeout: 30000, interval: 300, description: "the Bridge section on screen" });
  await onNamed(app, "bridgeAmount", `(function () {
      root.nodeRunning = true
      root.nodeOffReason = ""
      root.target = { accountId: "${"ef".repeat(48)}", label: "", depositCode: "${DEPOSIT_CODE}", source: "test_app" }
      root.targetNote = ""
      root.channelCheck = "error"
      return true
  })()`);
  await app.waitFor(async () => {
    if (await onNamed(app, "bridgeRecheckChannel", "visible && width > 0") !== true) throw new Error("no Retry yet");
  }, { timeout: 10000, interval: 200, description: "Retry beside the account" });
  const name = JSON.parse(await onNamed(app, "bridgeToName", `JSON.stringify({ width: width,
      natural: implicitWidth, painted: contentWidth, right: mapToItem(null, width, 0).x,
      bottom: mapToItem(null, 0, height).y })`));
  const retry = JSON.parse(await onNamed(app, "bridgeRecheckChannel",
      "JSON.stringify({ left: mapToItem(null, 0, 0).x, top: mapToItem(null, 0, 0).y })"));
  // The id must not fit on one line here, or this case proves nothing.
  if (!(name.natural > name.width)) throw new Error(`the id fits on one line (${name.natural} of ${name.width} px)`);
  if (name.painted > name.width + 0.5) throw new Error(`the id runs ${name.painted - name.width} px past its slot`);
  // Retry sits beside the id or, where there's no room, under it: never over it.
  if (name.right > retry.left + 0.5 && name.bottom > retry.top + 0.5)
    throw new Error(`the id's slot (right ${name.right}, bottom ${name.bottom}) overlaps Retry at (${retry.left}, ${retry.top})`);
});

// A running bridge on a short page: the progress under the form used to sit past the page's
// bottom edge, out of reach, in a 1280x800 Basecamp window (#134).
test("bridge: the progress stays on the page when the form is taller than it", async (app) => {
  await viewReady(app);
  await onView(app, `(function () {
      root.closeSetup()
      for (let i = 0; i < sectionTabs.count; ++i) { const t = sectionTabs.itemAt(i); if (t && t.objectName === "tabWallet") sectionTabs.currentIndex = i }
      walletView.showBridge()
      return true
  })()`);
  await app.waitFor(async () => {
    if (await onNamed(app, "bridgeView", "visible") !== true) throw new Error("Bridge not on screen yet");
  }, { timeout: 30000, interval: 300, description: "the Bridge section on screen" });
  // The test host can't resize its window, so the section is made as short as the page in
  // a 1280x800 Basecamp window: 460 px.
  const margin = await onNamed(app, "bridgeView", `(function () {
      const before = parent.anchors.bottomMargin
      parent.anchors.bottomMargin += parent.height - 460
      return before
  })()`);
  // What the page showed there: a balance in many small notes (the limit line and Combine)
  // and a LEZ account named by its id.
  const LEZ_ID = "FjTMPsBPsV5J82mDf3XJQizFAcvb7mJz6qdfRGXZbj9e";
  await onNamed(app, "bridgeAmount", `(function () {
      root.nodeRunning = true
      root.nodeOffReason = ""
      root.accountRows = [{ address: "${ACCOUNT}", label: "Test" }]
      root.accountBalances = ({ "${ACCOUNT}": "6686692654" })
      root.noteLimits = ({ "${ACCOUNT}": { limited: true, noteCount: 645, maxOneTxLepta: "5472444612",
                                         limitsByRound: ["5472444612", "6686692654"], planComplete: true } })
      root.target = { accountId: "${LEZ_ID}", label: "", depositCode: "${DEPOSIT_CODE}", source: "" }
      root.targetNote = ""
      root.channelCheck = "ok"
      d.pickedFrom = "${ACCOUNT}"
      amountField.text = "0.01"
      root.bridgeState = { active: true, step: "waiting", amountLepta: "10000000", to: "${LEZ_ID}" }
      return true
  })()`);
  await app.waitFor(async () => {
    if (await onNamed(app, "bridgeProgress", "visible && height > 0") !== true) throw new Error("no progress yet");
  }, { timeout: 10000, interval: 200, description: "the progress notice" });
  await new Promise((r) => setTimeout(r, 500)); // a frame for the layout to settle
  const page = JSON.parse(await onNamed(app, "bridgeView", `JSON.stringify({ top: parent.mapToItem(null, 0, 0).y,
      bottom: parent.mapToItem(null, 0, parent.height).y, content: implicitHeight })`));
  const p = JSON.parse(await onNamed(app, "bridgeProgress", `JSON.stringify({ top: mapToItem(null, 0, 0).y,
      bottom: mapToItem(null, 0, height).y, message: message })`));
  await onNamed(app, "bridgeView", `(function () { parent.anchors.bottomMargin = ${margin}; return true })()`);
  // The page's content must not fit, or this case proves nothing.
  if (!(page.content > page.bottom - page.top)) throw new Error(`the content fits the ${page.bottom - page.top} px page`);
  if (!/^Step 1 of 2: waiting for that note to reach a block/.test(p.message)) throw new Error(`progress: ${p.message}`);
  if (p.top < page.top - 0.5 || p.bottom > page.bottom + 0.5)
    throw new Error(`the progress spans ${p.top}..${p.bottom} px, the page ${page.top}..${page.bottom} px`);
});

// After a deposit on a short page, the outcome under the form took the form's height: Review bridge
// sat past the form's clipped edge and the note-limit line ran into the outcome, in a 1280x800
// Basecamp window and at a phone's width (RC test 2026-12-16, item 6). Now the outcome scrolls with
// the form, under Review bridge, and is scrolled into view when it arrives.
test("bridge: after a deposit on a short page, Review bridge and the outcome are both in view", async (app) => {
  await viewReady(app);
  await onView(app, `(function () {
      root.closeSetup()
      for (let i = 0; i < sectionTabs.count; ++i) { const t = sectionTabs.itemAt(i); if (t && t.objectName === "tabWallet") sectionTabs.currentIndex = i }
      walletView.showBridge()
      return true
  })()`);
  await app.waitFor(async () => {
    if (await onNamed(app, "bridgeView", "visible") !== true) throw new Error("Bridge not on screen yet");
  }, { timeout: 30000, interval: 300, description: "the Bridge section on screen" });
  // As short as the page in a 1280x800 Basecamp window, as above.
  const margin = await onNamed(app, "bridgeView", `(function () {
      const before = parent.anchors.bottomMargin
      parent.anchors.bottomMargin += parent.height - 460
      return before
  })()`);
  const LEZ_ID = "FjTMPsBPsV5J82mDf3XJQizFAcvb7mJz6qdfRGXZbj9e";
  const DONE = `{ active: false, step: "done", amountLepta: "10000000", to: "${LEZ_ID}", hash: "${"12".repeat(32)}" }`;
  try {
    await onNamed(app, "bridgeAmount", `(function () {
        root.nodeRunning = true
        root.nodeOffReason = ""
        root.accountRows = [{ address: "${ACCOUNT}", label: "Test" }]
        root.accountBalances = ({ "${ACCOUNT}": "6686692654" })
        root.noteLimits = ({ "${ACCOUNT}": { limited: true, noteCount: 645, maxOneTxLepta: "5472444612",
                                           limitsByRound: ["5472444612", "6686692654"], planComplete: true } })
        root.target = { accountId: "${LEZ_ID}", label: "", depositCode: "${DEPOSIT_CODE}", source: "" }
        root.targetNote = ""
        root.channelCheck = "ok"
        d.pickedFrom = "${ACCOUNT}"
        amountField.text = "0.01"
        return true
    })()`);
    // The app's width in a desktop window, then in a 390 px one beside Basecamp's sidebar.
    for (const width of [0, 290]) {
      const where = width ? `${width} px wide` : "full width";
      await onView(app, width ? `root.anchors.fill = undefined; root.width = ${width}; true` : "root.anchors.fill = root.parent; true");
      await onNamed(app, "bridgeAmount", `(function () { root.bridgeState = ({}); root.bridgeState = ${DONE}; return true })()`);
      let g = null;
      await app.waitFor(async () => {
        g = JSON.parse(await onNamed(app, "bridgeAmount", `(function () {
            function r(it) { const p = it.mapToItem(null, 0, 0); return { top: p.y, bottom: p.y + it.height } }
            let review = null
            for (let i = 0; i < form.children.length; ++i) if (form.children[i].objectName === "reviewBridge") review = form.children[i]
            return JSON.stringify({ view: r(formScroll), review: r(review), result: r(resultNotice),
                shown: resultNotice.visible, content: formScroll.contentItem.contentHeight })
        })()`));
        if (!g.shown) throw new Error(`${where}: no outcome yet`);
        if (g.result.top < g.review.bottom - 0.5)
          throw new Error(`${where}: the outcome starts at ${g.result.top} px, above Review bridge's bottom (${g.review.bottom} px)`);
        if (g.review.top < g.view.top - 0.5 || g.result.bottom > g.view.bottom + 0.5)
          throw new Error(`${where}: Review bridge ${g.review.top}..${g.review.bottom} and the outcome ..${g.result.bottom} px, the form's view ${g.view.top}..${g.view.bottom} px`);
      }, { timeout: 5000, interval: 250, description: `Review bridge and the outcome in view, ${where}` });
      // The form and its outcome must not fit, or this case proves nothing.
      if (!(g.content > g.view.bottom - g.view.top)) throw new Error(`${where}: it all fits the ${g.view.bottom - g.view.top} px view`);
    }
  } finally {
    await onView(app, "root.anchors.fill = root.parent; true");
    await onNamed(app, "bridgeView", `(function () { parent.anchors.bottomMargin = ${margin}; return true })()`);
  }
});

// LEZ credits a deposit once it sees it in a block, before L1 finality (logos-docs#753), so
// the outcome doesn't promise a 10-hour wait (#134).
test("bridge: a submitted deposit says LEZ usually credits it within minutes", async (app) => {
  await viewReady(app);
  const title = await onNamed(app, "bridgeAmount", `(function () {
      root.bridgeState = { active: false, step: "done", amountLepta: "10000000", to: "acct", hash: "${"12".repeat(32)}" }
      return resultNotice.title
  })()`);
  if (!/LEZ usually credits it within minutes; it's final after about 10 hours\./.test(title)) throw new Error(`outcome: ${title}`);
});

run();
