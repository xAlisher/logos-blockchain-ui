// NoteLimit (how much one transfer can carry, Combine) and what it blocks, fed the backend's
// noteLimits and combineState directly: no node is started. Run with `nix run .#ui-tests`.
import { resolve } from "node:path";

const root = process.env.LOGOS_QT_MCP || new URL("../result-mcp", import.meta.url).pathname;
const { test, run } = await import(resolve(root, "test-framework/framework.mjs"));

const CHANNEL = "04".repeat(32);
const DEPOSIT_CODE = "6nfWqVZUo1ur9fime3E12qnG6bkkhYGrodCKfwSmJYcNUv7";
const ACCOUNT = "ab".repeat(32);
const OTHER = "cd".repeat(32);

// Evaluated in the context of the named object, so the ids of the file declaring it resolve.
async function onNamed(app, name, expression) {
  const match = ((await app.inspector.send("findByProperty", { property: "objectName", value: name })).matches ?? [])[0];
  if (!match) throw new Error(`no object named ${name}`);
  const res = await app.inspector.send("evaluate", { objectId: match.id, expression });
  if (res.error) throw new Error(res.error);
  return res.result;
}

function expectEqual(actual, expected, what) {
  if (actual !== expected) throw new Error(`${what}: expected ${JSON.stringify(expected)}, got ${JSON.stringify(actual)}`);
}

async function noteLimitReady(app) {
  await app.waitFor(async () => {
    if (await onNamed(app, "noteLimitPlan", "root.maxInputs === 32") !== true) throw new Error("no NoteLimit yet");
  }, { timeout: 60000, interval: 500, description: "a NoteLimit" });
}

// Feeds one NoteLimit (root, d: NoteLimit.qml's) and reads what it shows.
async function show(app, { limit, combine = {}, amountLepta, other = false }) {
  return JSON.parse(await onNamed(app, "noteLimitPlan", `(function () {
      root.limit = ${JSON.stringify(limit)}
      root.combine = ${JSON.stringify(combine)}
      root.amountLepta = "${amountLepta}"
      root.otherAccountCombining = ${other}
      const r = JSON.stringify({ plan: d.plan, message: d.message, roundsNeeded: root.roundsNeeded,
                                 mostEver: root.mostEverLepta })
      root.limit = ({}); root.combine = ({}); root.amountLepta = ""; root.otherAccountCombining = false
      return r
  })()`));
}

// 40 notes: one transfer carries 1000 now, 2000 with every note merged.
const COMPLETE = { limited: true, noteCount: 40, maxOneTxLepta: "1000", limitsByRound: ["1000", "2000"], planComplete: true };
// Cut short: 200 rounds simulated, not every note merged. ceilingLepta: the notes' total less
// the fee margin.
const CUT_SHORT = { limited: true, noteCount: 7000, maxOneTxLepta: "1000",
                    limitsByRound: Array.from({ length: 201 }, (_, k) => String(1000 + k)), planComplete: false,
                    ceilingLepta: "1000000" };

test("note limit: after a loop ends as cantfit, the sentence shows once", async (app) => {
  await noteLimitReady(app);
  const after = await show(app, { limit: COMPLETE, amountLepta: "5000", combine: { address: ACCOUNT, active: false, outcome: "cantfit", until: true } });
  expectEqual(after.plan, "", "the plan line after a cantfit loop");
  if (!/^Even with every note merged/.test(after.message)) throw new Error(`no cantfit message: ${after.message}`);
  // Without a loop's outcome, the plan line still says it.
  const before = await show(app, { limit: COMPLETE, amountLepta: "5000" });
  if (!/^Even with every note merged/.test(before.plan)) throw new Error(`no cantfit plan: ${before.plan}`);
  expectEqual(before.message, "", "the message before any combine");
});

test("note limit: a plan cut short says more than 200 rounds, not can't fit", async (app) => {
  await noteLimitReady(app);
  const r = await show(app, { limit: CUT_SHORT, amountLepta: "999999" });
  expectEqual(r.roundsNeeded, -2, "rounds needed");
  expectEqual(r.plan, "More than 200 rounds of Combine make this amount fit.", "the plan line");
  // The same amount on a complete plan can't fit.
  expectEqual((await show(app, { limit: COMPLETE, amountLepta: "999999" })).roundsNeeded, -1, "rounds needed, complete plan");
});

// More than the notes hold, on an account with thousands of notes, read as "more than 200 rounds"
// and Combine until it fits was offered: no number of rounds fits it.
test("note limit: above what every note merged could carry, a plan cut short says can't fit", async (app) => {
  await noteLimitReady(app);
  const over = await show(app, { limit: CUT_SHORT, amountLepta: "1000001" });
  expectEqual(over.roundsNeeded, -1, "rounds needed above the ceiling");
  expectEqual(over.mostEver, "1000000", "what every note merged can carry at most");
  if (!/^Even with every note merged/.test(over.plan)) throw new Error(`no can't-fit line: ${over.plan}`);
  // At the ceiling more rounds may still make it fit.
  expectEqual((await show(app, { limit: CUT_SHORT, amountLepta: "1000000" })).roundsNeeded, -2, "rounds needed at the ceiling");
  // A backend that doesn't publish the ceiling: as before, more rounds.
  const { ceilingLepta, ...noCeiling } = CUT_SHORT;
  const old = await show(app, { limit: noCeiling, amountLepta: "1000001" });
  expectEqual(old.roundsNeeded, -2, "rounds needed without a ceiling");
  expectEqual(old.mostEver, "1200", "the most-ever figure without a ceiling");
});

test("note limit: Combine is greyed while another account combines", async (app) => {
  await noteLimitReady(app);
  // Evaluated on an item declared in BridgeView.qml (root, d, noteLimit: BridgeView's), with the
  // form made ready, so the button's enabled is NoteLimit's own say.
  const r = JSON.parse(await onNamed(app, "bridgeAmount", `(function () {
      root.nodeRunning = true
      root.nodeOffReason = ""
      function find(item, name) {
          if (item.objectName === name) return item
          for (let i = 0; i < item.children.length; ++i) {
              const hit = find(item.children[i], name)
              if (hit) return hit
          }
          return null
      }
      const button = find(noteLimit, "noteLimitCombine")
      noteLimit.limit = ${JSON.stringify(COMPLETE)}
      const out = {}
      for (const [k, state] of [["none", {}], ["other", { address: "${OTHER}", active: true }]]) {
          root.combineState = state
          out[k] = { enabled: button.enabled, other: noteLimit.otherAccountCombining }
      }
      root.combineState = ({})
      noteLimit.limit = ({}) // leaves Review's tests below without a note limit
      return JSON.stringify(out)
  })()`));
  expectEqual(r.none.enabled, true, "Combine with no combine running");
  expectEqual(r.other.other, true, "another account combining, as NoteLimit sees it");
  expectEqual(r.other.enabled, false, "Combine while another account combines");
});

test("bridge: Review waits while this account combines, not another", async (app) => {
  await noteLimitReady(app);
  // Evaluated on an item declared in BridgeView.qml, so root and d are BridgeView's.
  const r = JSON.parse(await onNamed(app, "bridgeAmount", `(function () {
      root.nodeRunning = true
      root.nodeOffReason = ""
      root.accountRows = [{ address: "${ACCOUNT}", label: "Test" }]
      root.accountBalances = ({ "${ACCOUNT}": "5000000000" })
      root.target = { accountId: "acct", label: "", depositCode: "${DEPOSIT_CODE}", source: "test_app" }
      root.targetNote = ""
      root.channelCheck = "ok"
      d.pickedFrom = "${ACCOUNT}"
      amountField.text = "1"
      const out = {}
      for (const [k, state] of [["none", {}], ["this", { address: "${ACCOUNT}", active: true }],
                                ["other", { address: "${OTHER}", active: true }]]) {
          root.combineState = state
          out[k] = d.canReview
      }
      root.combineState = ({})
      return JSON.stringify(out)
  })()`));
  expectEqual(r.none, true, "Review with no combine");
  expectEqual(r.this, false, "Review while this account combines");
  expectEqual(r.other, true, "Review while another account combines");
});

// The backend itself, with no node: an account's notes can't be read, so Combine refuses
// and says so for that account, and nothing is left running.
test("combine: refused for an account whose notes can't be read", async (app) => {
  const view = async (expression) => {
    const match = ((await app.findByProperty("everReady")).matches ?? [])[0];
    if (!match) throw new Error("no view");
    const res = await app.inspector.send("evaluate", { objectId: match.id, expression });
    if (res.error) throw new Error(res.error);
    return res.result;
  };
  await app.waitFor(async () => {
    if (await view("root.backend !== null && root.backend.nodeModuleReachable === true") !== true) throw new Error("backend not up");
  }, { timeout: 60000, interval: 500, description: "the backend" });

  await view(`(function () { root.backend.combineNotes("${OTHER}"); return true })()`);
  let state;
  await app.waitFor(async () => {
    state = JSON.parse(await view("JSON.stringify(root.backend.combineState)"));
    if (state.outcome !== "error") throw new Error(`combineState: ${JSON.stringify(state)}`);
  }, { timeout: 30000, interval: 500, description: "Combine to refuse" });
  expectEqual(state.address, OTHER, "the account the refusal is about");
  expectEqual(state.active, false, "a combine left running");
  expectEqual(state.error, "Couldn't read this account's notes.", "the reason");

  await view(`(function () { root.backend.combineUntilFits("${ACCOUNT}", "5000"); return true })()`);
  await new Promise((r) => setTimeout(r, 2000));
  state = JSON.parse(await view("JSON.stringify(root.backend.combineState)"));
  if (state.active || state.address === ACCOUNT) throw new Error(`Combine until it fits started: ${JSON.stringify(state)}`);
});

run();
