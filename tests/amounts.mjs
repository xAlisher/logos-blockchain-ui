// Bridge's amount, Channel Deposit's max fee and the mining goal as their views wire
// them (#140): typed key by key, every key stays; "." and "," are both the decimal mark; what
// isn't an amount, a figure that reads either way included, is refused in words and can't be
// sent; and what is sent is the amount typed, in canonical tokens. Units.js itself is
// tests/units; Transfer's field is in tests/transfer.mjs. No node is started.
// Run with `nix run .#ui-tests`.
import { resolve } from "node:path";

const root = process.env.LOGOS_QT_MCP || new URL("../result-mcp", import.meta.url).pathname;
const { test, run } = await import(resolve(root, "test-framework/framework.mjs"));

// base58 of 01 00 00 + a 32-byte key commitment: a public LEZ account.
const DEPOSIT_CODE = "6nfWqVZUo1ur9fime3E12qnG6bkkhYGrodCKfwSmJYcNUv7";
const ACCOUNT = "ab".repeat(32);
const OTHER_ACCOUNT = "cd".repeat(32);
const CHANNEL = "04".repeat(32);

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

// A QML block that empties a LogosTextField and types `text` into it key by key. insert() goes
// through a validator as a keystroke does (the first test checks), so a field that drops a
// key holds less than was typed.
const typeInto = (field, text) => `{
    const input = ${field}.textInput
    ${field}.text = ""
    for (const c of ${JSON.stringify(text)}) input.insert(input.cursorPosition, c)
}`;

// The locale's decimal mark, and the other of "." and ",": the one that makes "1,000" (en) a
// question.
async function marks(app) {
  await app.waitFor(async () => {
    if (await onView(app, "root.backend !== null") !== true) throw new Error("backend not up yet");
  }, { timeout: 60000, interval: 500, description: "the view and its backend" });
  const point = await onView(app, "Qt.locale().decimalPoint");
  return { point, other: point === "," ? "." : "," };
}
const asked = (text, decimal, whole) => `${text} could be ${decimal} or ${whole}. Type the one you mean.`;
const GROUPING = "Use one decimal mark, with no digit grouping.";
const ONLY = "Only digits and one decimal mark.";
// No amount, and why, for this locale's marks.
const refused = ({ point, other }) => [
  [`1${other}000`, asked(`1${other}000`, "1", "1000")],
  [`1${other}000${point}5`, GROUPING],
  ["-1", ONLY],
  ["1e3", ONLY],
  ["1e-3", ONLY],
];

// Positive control for typeInto(): with a validator, a refused key is dropped.
test("amounts: typing key by key goes through a field's validator", async (app) => {
  await marks(app);
  const held = await onView(app, `(function () {
      const field = Qt.createQmlObject('import QtQuick; TextInput { validator: RegularExpressionValidator { regularExpression: /[0-9]*/ } }', root)
      for (const c of "1e3") field.insert(field.cursorPosition, c)
      const text = field.text
      field.destroy()
      return text
  })()`);
  expectEqual(held, "13", "a validated field after 1e3");
});

test("amounts: Channel Deposit's max fee keeps what's typed, refuses what isn't an amount, and deposits the amount typed", async (app) => {
  const m = await marks(app);
  const { point, other } = m;
  // Step 2 (keys and fee) filled in but for the fee, and on screen, so Next is its check.
  await onNamed(app, "depositMaxFeeField", `(function () {
      d.reset()
      // The key pickers keep only an account they list.
      root.accountRows = [{ address: "${ACCOUNT}", label: "Change" }, { address: "${OTHER_ACCOUNT}", label: "Funding" }]
      channelIdField.text = "${CHANNEL}"
      d.changeKey = "${ACCOUNT}"
      d.addFundingKey("${OTHER_ACCOUNT}", "Funding")
      d.step = 1
      return true
  })()`);
  const typed = async (text) => {
    const form = JSON.parse(await onNamed(app, "depositMaxFeeField", `(function () {
        ${typeInto("maxFeeField", text)}
        const line = d.summaryLines().filter(l => l.k === "Max tx fee")[0]
        return JSON.stringify({ held: maxFeeField.text, lepta: d.maxFeeLepta(), step: d.stepValid(1),
                                reviewed: line.v, written: Units.format(d.maxFeeLepta()) })
    })()`));
    form.error = await onNamed(app, "depositMaxFeeError", "text");
    form.next = await onNamed(app, "depositNextButton", "enabled");
    return form;
  };
  try {
    for (const text of ["0.5", "0,5"]) {
      const r = await typed(text);
      expectEqual(r.held, text, `the field after ${text}`);
      expectEqual(r.lepta, "500000000", `the fee for ${text}`);
      expectEqual(r.error, "", `the error for ${text}`);
      expectEqual(r.next, true, `Next for ${text}`);
      expectEqual(r.reviewed, r.written, `the review's fee for ${text}`);
    }
    const q = await typed(`2${other}500`);
    expectEqual(q.error, asked(`2${other}500`, `2${point}5`, "2500"), `the error for 2${other}500`);
    expectEqual(q.reviewed, "", `the review's fee for 2${other}500`);
    for (const [text, error] of refused(m)) {
      const r = await typed(text);
      expectEqual(r.held, text, `the field after ${text}`);
      expectEqual(r.error, error, `the error for ${text}`);
      expectEqual(r.lepta, "", `the fee for ${text}`);
      expectEqual(r.next, false, `Next for ${text}`);
    }
    const empty = await typed("");
    expectEqual(empty.error, "", "the error for an empty field");
    expectEqual(empty.next, false, "Next for an empty field");

    // What Confirm submits (d.submit() is its click), typed with the other mark.
    const sent = await onNamed(app, "depositMaxFeeField", `(function () {
        ${typeInto("maxFeeField", `0${other}25`)}
        if (!d.stepValid(1)) return "step 2 not valid"
        let fee = null
        const capture = function (channel, notes, metadata, change, funding, maxTxFee) { fee = maxTxFee }
        root.submitRequested.connect(capture)
        d.submit()
        root.submitRequested.disconnect(capture)
        return fee
    })()`);
    expectEqual(sent, "0.25", "the max fee Confirm submits");
  } finally {
    await onNamed(app, "depositMaxFeeField", "(function () { d.reset(); return true })()");
  }
});

test("amounts: the mining goal keeps what's typed, refuses what isn't an amount, sends the amount typed, and is prefilled so it reads back", async (app) => {
  const m = await marks(app);
  const { other } = m;
  const before = await onView(app, "root.backend.miningPlan.goalBalanceLepta");
  // Typed and left: what the panel asks the plan for.
  const at = async (text) => JSON.parse(await onNamed(app, "miningGoalBalance", `(function () {
      const sent = [], capture = function (changes) { sent.push(changes.goalBalanceLepta) }
      root.c.planChangeRequested.connect(capture)
      ${typeInto("goalBalanceField", text)}
      root.applyGoal(goalBalanceField.text)
      root.c.planChangeRequested.disconnect(capture)
      return JSON.stringify({ held: goalBalanceField.text, error: Units.inputError(goalBalanceField.text), sent: sent })
  })()`));
  try {
    // Three amounts: one the plan already has isn't sent again.
    for (const [text, lepta] of [["0.5", "500000000"], ["0,25", "250000000"], [`0${other}75`, "750000000"]]) {
      const r = await at(text);
      expectEqual(r.held, text, `the field after ${text}`);
      expectEqual(r.error, "", `the error for ${text}`);
      expectEqual(JSON.stringify(r.sent), JSON.stringify([lepta]), `the goal sent for ${text}`);
    }
    for (const [text, error] of refused(m)) {
      const r = await at(text);
      expectEqual(r.held, text, `the field after ${text}`);
      expectEqual(r.error, error, `the error for ${text}`);
      expectEqual(JSON.stringify(r.sent), "[]", `the goal sent for ${text}`);
    }
    // A goal of a thousand tokens and up is where a grouped prefill reads either way.
    const r = JSON.parse(await onNamed(app, "miningGoalBalance", `(function () {
        const text = Units.formatInput("1000000000000")
        return JSON.stringify({ text: text, error: Units.inputError(text), lepta: Units.toLepta(Units.normalizeInput(text)) })
    })()`));
    expectEqual(r.text, "1000", "the prefilled goal");
    expectEqual(r.error, "", "the error for the prefilled goal");
    expectEqual(r.lepta, "1000000000000", "the prefilled goal read back");
  } finally {
    await onNamed(app, "miningGoalBalance", `(function () {
        root.c.setGoalBalance("${before}"); goalBalanceField.text = ""; root.showGoal(); return true })()`);
  }
});

// Last: its Confirm really asks the backend, which with no node answers later with an error.
test("amounts: Bridge keeps what's typed, refuses what isn't an amount, reviews it as the app writes amounts, and bridges the amount typed", async (app) => {
  const m = await marks(app);
  const { other } = m;
  const typed = async (text) => {
    const form = JSON.parse(await onNamed(app, "bridgeAmount", `(function () {
        root.nodeRunning = true
        root.nodeOffReason = ""
        root.accountRows = [{ address: "${ACCOUNT}", label: "Test" }]
        root.accountBalances = ({ "${ACCOUNT}": "5000000000000" })
        root.target = { accountId: "acct", label: "", depositCode: "${DEPOSIT_CODE}", source: "test_app" }
        root.targetNote = ""
        root.channelCheck = "ok"
        d.pickedFrom = "${ACCOUNT}"
        ${typeInto("amountField", text)}
        return JSON.stringify({ held: amountField.text, lepta: d.amountLepta, review: d.canReview,
                                written: Units.format(d.amountLepta) })
    })()`));
    form.error = await onNamed(app, "bridgeAmountBlock", "error");
    const rows = JSON.parse(await onNamed(app, "bridgeReviewBody",
      "JSON.stringify(children.filter(c => c.modelData !== undefined).map(c => c.modelData))"));
    form.reviewed = (rows.find((r) => r[0] === "Amount") ?? [])[1];
    return form;
  };

  for (const text of ["0.01", "0,01"]) {
    const r = await typed(text);
    expectEqual(r.held, text, `the field after ${text}`);
    expectEqual(r.lepta, "10000000", `the amount for ${text}`);
    expectEqual(r.error, "", `the error for ${text}`);
    expectEqual(r.review, true, `Review for ${text}`);
  }
  for (const [text, error] of refused(m)) {
    const r = await typed(text);
    expectEqual(r.held, text, `the field after ${text}`);
    expectEqual(r.error, error, `the error for ${text}`);
    expectEqual(r.lepta, "", `the amount for ${text}`);
    expectEqual(r.review, false, `Review for ${text}`);
  }

  // The review writes it as balances are written, not as the backend gets it.
  const w = await typed(`1234${other}5`);
  expectEqual(w.lepta, "1234500000000", `the amount for 1234${other}5`);
  if (w.written === "1234.5 TestToken") throw new Error("this locale writes amounts as the backend gets them: nothing to tell apart");
  expectEqual(w.reviewed, w.written, "the review's amount");

  // What Confirm & bridge sends.
  const sent = await onNamed(app, "bridgeConfirm", `(function () {
      if (!enabled) return "Confirm is off"
      let amount = null
      const capture = function (from, a, code, label) { amount = a }
      root.bridgeRequested.connect(capture)
      clicked()
      root.bridgeRequested.disconnect(capture)
      return amount
  })()`);
  expectEqual(sent, "1234.5", "the amount Confirm & bridge sends");
});

await run();
