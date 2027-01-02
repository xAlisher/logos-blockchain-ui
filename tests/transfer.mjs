// Transfer's form, driven through the view's own functions. No node is started, so the form is
// fed what a running, caught-up node gives it. Run with `nix run .#ui-tests`.
import { resolve } from "node:path";

const root = process.env.LOGOS_QT_MCP || new URL("../result-mcp", import.meta.url).pathname;
const { test, run } = await import(resolve(root, "test-framework/framework.mjs"));

const FIRST = "ab".repeat(32);
const SECOND = "cd".repeat(32);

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
// An item declared in TransferView.qml, so root and d are TransferView's.
const onTransfer = (app, expression) => evalOn(app, "objectName", "transferAmountField", expression);

function expectEqual(actual, expected, what) {
  if (actual !== expected) throw new Error(`${what}: expected ${JSON.stringify(expected)}, got ${JSON.stringify(actual)}`);
}

// The Wallet tab's Transfer section on screen, its form filled as a ready node would.
async function transferShown(app) {
  await app.waitFor(async () => {
    if (await onView(app, "root.backend !== null") !== true) throw new Error("backend not up yet");
  }, { timeout: 60000, interval: 500, description: "the view and its backend" });
  // A fresh user dir has no node config, so setup covers the tabs: closed as its Exit does.
  await onView(app, `(function () {
      root.closeSetup()
      for (let i = 0; i < sectionTabs.count; ++i) {
          const tab = sectionTabs.itemAt(i)
          if (tab && tab.objectName === "tabWallet") { sectionTabs.currentIndex = i; break }
      }
      walletView.currentIndex = 1
      return true
  })()`);
  await app.waitFor(async () => {
    if (await evalOn(app, "objectName", "transferView", "visible") !== true) throw new Error("Transfer not on screen yet");
  }, { timeout: 30000, interval: 300, description: "the Transfer section on screen" });
  await onTransfer(app, `(function () {
      root.nodeRunning = true
      root.nodeOffReason = ""
      root.accountRows = [{ address: "${FIRST}", name: "First", label: "First" },
                          { address: "${SECOND}", name: "Second", label: "Second" }]
      root.accountBalances = ({ "${FIRST}": "5000000000", "${SECOND}": "5000000000" })
      d.pickedFrom = "${FIRST}"
      transferToField.text = "${SECOND}"
      transferAmountField.text = "1"
      return true
  })()`);
}

// The highlight used to cover one line of a two-line account (LogosItemDelegate is 36 px
// high), so hovering an account's lower half highlighted the next one.
test("transfer: a From account's row is as tall as the account it shows", async (app) => {
  await transferShown(app);
  // A row as the popup makes one, measured on its own. Evaluated on it, `row` is the
  // delegate and `root` the picker (FromAccountPicker.qml).
  await onTransfer(app, `(function () {
      transferFromCombo.delegate.createObject(transferFromCombo, { objectName: "transferTestRow",
          modelData: { address: "${FIRST}", name: "First", roleLabel: "" }, index: 0 })
      return true
  })()`);
  const onRow = (expression) => evalOn(app, "objectName", "transferTestRow", expression);
  try {
    await app.waitFor(async () => {
      if (!(await onRow("row.contentItem.implicitHeight > 0"))) throw new Error("not laid out");
    }, { timeout: 10000, interval: 200, description: "the row laid out" });
    const r = JSON.parse(await onRow(`JSON.stringify({ height: row.height,
        needs: row.contentItem.implicitHeight + row.topPadding + row.bottomPadding,
        background: row.background.height })`));
    // The account's two lines need more than the delegate's one, or this case proves nothing.
    if (!(r.needs > 36)) throw new Error(`a two-line account needs only ${r.needs} px`);
    if (r.height < r.needs) throw new Error(`row ${r.height} px, its account ${r.needs} px`);
    expectEqual(r.background, r.height, "the highlight's height");
  } finally {
    await onRow("(function () { row.destroy(); return true })()");
  }
});

// A QML block that empties the amount field and types `text` into it key by key. insert() goes through
// a validator as a keystroke does (tests/amounts.mjs checks), so a field that drops a key
// holds less than was typed.
const typeAmount = (text) => `{
    const input = transferAmountField.textInput
    transferAmountField.text = ""
    for (const c of ${JSON.stringify(text)}) input.insert(input.cursorPosition, c)
}`;

// #140: "0.01" sent 1 TestToken on a system whose decimal mark is ",": the field dropped the
// ".". Every key typed stays now, "." and "," are both the decimal mark, and what isn't an
// amount, a figure that reads either way included, is refused in words and Send waits.
test("transfer: the field keeps what's typed, takes '.' and ',' as the decimal mark, and refuses what isn't an amount", async (app) => {
  await transferShown(app);
  const typed = async (text) => {
    const form = JSON.parse(await onTransfer(app, `(function () {
        ${typeAmount(text)}
        return JSON.stringify({ held: transferAmountField.text, lepta: d.amountLepta, send: transferButton.enabled })
    })()`));
    form.error = await evalOn(app, "objectName", "transferAmountBlock", "error");
    return form;
  };
  // Positive control: the form takes a send at all.
  expectEqual((await typed("1")).send, true, "Send for 1");

  for (const text of ["0.01", "0,01"]) {
    const r = await typed(text);
    expectEqual(r.held, text, `the field after ${text}`);
    expectEqual(r.lepta, "10000000", `the amount for ${text}`);
    expectEqual(r.error, "", `the error for ${text}`);
    expectEqual(r.send, true, `Send for ${text}`);
  }

  const point = await onTransfer(app, "Qt.locale().decimalPoint");
  const other = point === "," ? "." : ",";
  const only = "Only digits and one decimal mark.";
  const cases = [
    [`1${other}000`, `1${other}000 could be 1 or 1000. Type the one you mean.`],
    [`1${other}000${point}5`, "Use one decimal mark, with no digit grouping."],
    ["-1", only],
    ["1e3", only],
    ["1e-3", only],
  ];
  for (const [text, error] of cases) {
    const r = await typed(text);
    expectEqual(r.held, text, `the field after ${text}`);
    expectEqual(r.lepta, "", `the amount for ${text}`);
    expectEqual(r.error, error, `the error for ${text}`);
    expectEqual(r.send, false, `Send for ${text}`);
  }

  // Written without the mark, it's a thousand, which this account doesn't hold.
  expectEqual((await typed("1000")).error, "More than this account holds.", "the error for 1000");
});

// "Transfer failed: …" (and "Transaction sent") used to stay until the next successful send,
// through any edit of the form.
test("transfer: the last send's outcome clears when the form changes or a new send starts", async (app) => {
  await transferShown(app);
  const after = (change) => onTransfer(app, `(function () {
      ${change}
      return JSON.stringify({ shown: resultNotice.shown, hash: root.resultHash, error: root.resultError })
  })()`).then(JSON.parse);
  const cleared = (r, what) => {
    expectEqual(r.shown, false, `the notice after ${what}`);
    expectEqual(r.hash + r.error, "", `the outcome after ${what}`);
  };

  const failed = await after(`root.setTransferError("boom")`);
  expectEqual(failed.shown, true, "the failure notice");
  cleared(await after(`transferAmountField.text = "2"`), "a new amount");

  expectEqual((await after(`root.setTransferHash("0123")`)).shown, true, "the sent notice");
  cleared(await after(`transferToField.text = "${FIRST}"`), "a new recipient");

  await after(`root.setTransferError("boom")`);
  cleared(await after(`d.pickedFrom = "${SECOND}"`), "another From account");

  // Same form, a new send: the old outcome goes before the new one comes back. This really
  // sends; with no node its reply is an error, landing after this check: keep the sends last.
  await after(`root.setTransferError("boom")`);
  cleared(await after(`transferButton.clicked()`), "Send");
});

// What Send passes on (#140): the amount typed, key by key with the other mark, as canonical
// tokens. This really sends too.
test("transfer: Send passes on the amount typed", async (app) => {
  await transferShown(app);
  const point = await onTransfer(app, "Qt.locale().decimalPoint");
  const other = point === "," ? "." : ",";
  const sent = await onTransfer(app, `(function () {
      ${typeAmount(`0${other}01`)}
      if (!transferButton.enabled) return "Send is off"
      let amount = null
      const capture = function (from, to, a) { amount = a }
      root.transferRequested.connect(capture)
      transferButton.clicked()
      root.transferRequested.disconnect(capture)
      return amount
  })()`);
  expectEqual(sent, "0.01", "the amount Send passes on");
});

await run();
