// intents_module delivers this app's intents to its backend, blockchain_ui_backend. The fixture
// app blockchain_intent_probe (tests/fixtures/intent-probe) asks for each from its own backend;
// the chooser offers the Blockchain app, it is picked, and the probe reads the answer. The other
// way round, the backend asks for lez.choose_deposit_account, the probe answers it, and the
// Bridge page shows the account. ui-tests open the probe beside this app with
// --intents-attention immediate (see flake.nix), so a request opens without a click. No node is
// started. Run with `nix run .#ui-tests`.
import { execFileSync } from "node:child_process";
import { readdirSync, readFileSync } from "node:fs";
import { join, resolve } from "node:path";

const root = process.env.LOGOS_QT_MCP || new URL("../result-mcp", import.meta.url).pathname;
const { test, run } = await import(resolve(root, "test-framework/framework.mjs"));

const APP = "blockchain_ui";
const PROBE = "blockchain_intent_probe";
// This build's LEZ channel (metadata lez_channel_id) and one it doesn't know.
const CHANNEL = "04".repeat(32);
const OTHER_CHANNEL = "01".repeat(32);
// base58 of 01 00 00 + a 32-byte key commitment: a public LEZ account.
const DEPOSIT_CODE = "6nfWqVZUo1ur9fime3E12qnG6bkkhYGrodCKfwSmJYcNUv7";
// What the LEZ app answers lez.choose_deposit_account with, and sends as blockchain.bridge.
const TARGET = {
  account_id: "8xQzLEZaccount",
  account_id_hex: "ab".repeat(32),
  key_commitment_hex: "11".repeat(32),
  deposit_code: DEPOSIT_CODE,
  channel_id: CHANNEL,
};

function sessionLog() {
  const logs = join(process.env.BASECAMP_TEST_USER_DIR, "logs");
  const file = readdirSync(logs).filter((f) => /^basecamp_.*\.log$/.test(f)).sort().pop();
  if (!file) throw new Error(`no session log in ${logs}`);
  return readFileSync(join(logs, file), "utf8");
}

// This run's intents_module: among the processes under this test's own (it starts Basecamp, which
// starts the modules), the one whose command line names it or, on Linux, that loaded its plugin.
function intentsModulePid() {
  const rows = execFileSync("ps", ["-ww", "-A", "-o", "pid=", "-o", "ppid=", "-o", "command="], { encoding: "utf8" })
    .split("\n").map((line) => line.trim().match(/^(\d+)\s+(\d+)\s+(.*)$/)).filter(Boolean)
    .map(([, pid, ppid, command]) => ({ pid: Number(pid), ppid: Number(ppid), command }));
  const ours = new Set([process.pid]);
  for (let grew = true; grew;) {
    grew = false;
    for (const r of rows) if (!ours.has(r.pid) && ours.has(r.ppid)) { ours.add(r.pid); grew = true; }
  }
  const loaded = (pid) => {
    try { return readFileSync(`/proc/${pid}/maps`, "utf8").includes("intents_module_plugin"); } catch { return false; }
  };
  const found = rows.find((r) => r.pid !== process.pid && ours.has(r.pid)
    && (r.command.includes("intents_module") || loaded(r.pid)));
  return found ? found.pid : null;
}

// Evaluated in the context of the object, so the ids of its file resolve.
async function evalOn(app, property, value, expression) {
  const res0 = value === undefined ? await app.findByProperty(property)
                                   : await app.inspector.send("findByProperty", { property, value });
  const match = (res0.matches ?? [])[0];
  if (!match) throw new Error(`no object with ${property}${value === undefined ? "" : "=" + value}`);
  const res = await app.inspector.send("evaluate", { objectId: match.id, expression });
  if (res.error) throw new Error(res.error);
  return res.result;
}
const named = (app, name, expression) => evalOn(app, "objectName", name, expression);
const probe = (app, expression) => named(app, "probe.root", expression);
// The view's root is found by its own property: it sets no objectName.
const view = (app, expression) => evalOn(app, "everReady", undefined, expression);

// The chooser for `intent` offers `provider`, and it is picked.
async function choose(app, intent, provider) {
  await app.waitFor(async () => {
    const shown = await named(app, "intentChooserConfirm",
      `JSON.stringify({ visible: root.visible, intent: d.intentName, offered: d.providers.map(function (p) { return p.moduleName }) })`);
    const s = JSON.parse(shown);
    if (!s.visible || s.intent !== intent || !s.offered.includes(provider))
      throw new Error(`${shown}; the probe: ${await probe(app, "backend.outcome")}`);
  }, { timeout: 20000, interval: 250, description: `the chooser for ${intent} offering ${provider}` });
  await named(app, "intentChooserConfirm", `d.answer("${provider}")`);
}

// The probe asks; the chooser offers the Blockchain app, and it is picked.
async function ask(app, intent, params) {
  await probe(app, `backend.ask(${JSON.stringify(intent)}, ${JSON.stringify(JSON.stringify(params))})`);
  await choose(app, intent, APP);
}

// The probe's answer, once it has one.
async function answer(app, intent) {
  let outcome = "";
  await app.waitFor(async () => {
    outcome = await probe(app, "backend.outcome");
    if (outcome === "asking" || outcome === "waiting") throw new Error(outcome);
  }, { timeout: 20000, interval: 250, description: `the answer to ${intent}` });
  return outcome;
}

async function bridgeState(app) {
  return JSON.parse(await view(app, `JSON.stringify({ target: bridge.target, note: bridge.note,
      walletTab: sectionTabs.itemAt(sectionTabs.currentIndex).objectName, section: walletView.currentIndex,
      handOff: root.backend.bridgeHandOff })`));
}

// The Bridge page asks its backend; the probe is picked and answers `error` ("" is ok, with `data`).
async function viewAsks(app, error, data) {
  await probe(app, `backend.answerWith(${JSON.stringify(error)}, ${JSON.stringify(JSON.stringify(data ?? {}))})`);
  await view(app, "bridge.choose()");
  await choose(app, "lez.choose_deposit_account", PROBE);
}

async function delivered(app, intent, after) {
  let d = {};
  await app.waitFor(async () => {
    d = JSON.parse((await probe(app, "backend.deliveredJson")) || "{}");
    if (d.intent !== intent || !(d.n > after)) throw new Error(JSON.stringify(d));
  }, { timeout: 20000, interval: 250, description: `${intent} delivered to the probe` });
  return d;
}
const deliveredCount = async (app) => JSON.parse((await probe(app, "backend.deliveredJson")) || "{}").n ?? 0;

test("intents: the app and the probe are up", async (app) => {
  await app.waitFor(async () => {
    if (await view(app, "root.ready && bridge.channel.length === 64") !== true) throw new Error("the app");
    if (await probe(app, "ready") !== true) throw new Error("the probe");
  }, { timeout: 60000, interval: 500, description: "both views and their backends" });
  const channel = await view(app, "bridge.channel");
  if (channel !== CHANNEL) throw new Error(`this build's LEZ channel is ${channel}`);
});

test("intents: blockchain.bridge opens Wallet → Bridge with the account, named by the asking app", async (app) => {
  await ask(app, "blockchain.bridge", TARGET);
  const outcome = await answer(app, "blockchain.bridge");
  if (outcome !== "ok") throw new Error(`the probe got ${outcome}`);
  let s = {};
  await app.waitFor(async () => {
    s = await bridgeState(app);
    if (!s.target || s.target.depositCode !== DEPOSIT_CODE) throw new Error(JSON.stringify(s));
  }, { timeout: 10000, interval: 250, description: "the Bridge page to show the account" });
  if (s.target.source !== PROBE) throw new Error(`named by ${s.target.source}`);
  if (s.target.accountId !== TARGET.account_id) throw new Error(`account ${s.target.accountId}`);
  if (s.note !== "") throw new Error(`note: ${s.note}`);
  if (s.walletTab !== "tabWallet" || s.section !== 2) throw new Error(`on ${s.walletTab}, section ${s.section}`);
  if (s.handOff && s.handOff.n !== undefined) throw new Error("the backend still holds the hand-off");
  const help = await named(app, "bridgeToField", "help");
  if (!help.startsWith(`Named by ${PROBE}.`)) throw new Error(`To help: ${help}`);
  if (!sessionLog().includes(`${APP}: blockchain.bridge for ${PROBE}_backend opens the Bridge`))
    throw new Error("the backend did not log the hand-off");
});

test("intents: blockchain.bridge naming another channel is a bad request, and the page says so", async (app) => {
  await ask(app, "blockchain.bridge", { ...TARGET, channel_id: OTHER_CHANNEL });
  const outcome = await answer(app, "blockchain.bridge");
  if (outcome !== "error: bad_request") throw new Error(`the probe got ${outcome}`);
  await app.waitFor(async () => {
    const s = await bridgeState(app);
    if (s.target !== null || !s.note.startsWith(`${PROBE} asked to deposit into a channel this version doesn't know`))
      throw new Error(JSON.stringify(s));
  }, { timeout: 10000, interval: 250, description: "the refusal on the Bridge page" });
});

test("intents: blockchain.receive_address waits for the person, and Cancel answers cancelled", async (app) => {
  await ask(app, "blockchain.receive_address", {});
  await app.waitFor(async () => {
    if (await view(app, "receiveAddressDialog.opened") !== true) throw new Error("not open");
  }, { timeout: 10000, interval: 250, description: "the dialog" });
  const line = await named(app, "receiveAddressRequester", "text");
  if (!line.startsWith(`${PROBE} asks for one of your Logos Blockchain accounts`)) throw new Error(`requester line: ${line}`);
  if (await probe(app, "backend.outcome") !== "waiting") throw new Error("answered before the person decided");
  await named(app, "receiveAddressCancel", "(function () { clicked(); return true })()");
  const outcome = await answer(app, "blockchain.receive_address");
  if (outcome !== "error: cancelled") throw new Error(`the probe got ${outcome}`);
  await app.waitFor(async () => {
    if (await view(app, "receiveAddressDialog.opened") !== false) throw new Error("still open");
    if (await view(app, "root.backend.receiveAddressRequest.request !== undefined") !== false) throw new Error("still held");
  }, { timeout: 5000, interval: 100, description: "the dialog to close and the backend to let go" });
});

test("intents: a newer blockchain.receive_address takes the dialog over; the older hears cancelled", async (app) => {
  await ask(app, "blockchain.receive_address", {});
  await app.waitFor(async () => {
    if (await view(app, "receiveAddressDialog.opened") !== true) throw new Error("not open");
  }, { timeout: 10000, interval: 250, description: "the dialog" });
  const first = await view(app, "root.backend.receiveAddressRequest.request");
  await ask(app, "blockchain.receive_address", {});
  await app.waitFor(async () => {
    const now = await view(app, "root.backend.receiveAddressRequest.request");
    if (!now || now === first) throw new Error(`on screen: ${now}`);
    if (await view(app, "receiveAddressDialog.opened") !== true) throw new Error("closed");
  }, { timeout: 10000, interval: 250, description: "the newer request on screen" });
  await app.waitFor(async () => {
    if (!sessionLog().includes(`${APP}: blockchain.receive_address answered cancelled (superseded)`)) throw new Error("not in the log");
  }, { timeout: 10000, interval: 250, description: "the older request answered cancelled" });
  // A pick that isn't one of this wallet's accounts answers nothing.
  if (await view(app, `root.backend.answerReceiveAddress(root.backend.receiveAddressRequest.request, "${"ef".repeat(32)}")`) === true)
    throw new Error("a key that isn't the wallet's was accepted");
  await view(app, "receiveAddressDialog.close()");
  const outcome = await answer(app, "blockchain.receive_address");
  if (outcome !== "error: cancelled") throw new Error(`the probe got ${outcome}`);
});

test("intents: Choose LEZ account asks lez.choose_deposit_account from the backend, and the account fills To", async (app) => {
  await view(app, "bridge.target = null; bridge.note = ''");
  const before = await deliveredCount(app);
  await viewAsks(app, "", TARGET);
  const d = await delivered(app, "lez.choose_deposit_account", before);
  if (!String(d.requester).startsWith(APP)) throw new Error(`asked by ${d.requester}`);
  await app.waitFor(async () => {
    const s = await bridgeState(app);
    if (!s.target || s.target.depositCode !== DEPOSIT_CODE || s.target.source !== "") throw new Error(JSON.stringify(s));
  }, { timeout: 20000, interval: 250, description: "the account on the Bridge page" });
  const help = await named(app, "bridgeToField", "help");
  if (!help.startsWith("Named by the app you picked.")) throw new Error(`To help: ${help}`);
});

test("intents: an answer naming another channel fills nothing in, and says so", async (app) => {
  await view(app, "bridge.target = null; bridge.note = ''");
  await viewAsks(app, "", { ...TARGET, channel_id: OTHER_CHANNEL });
  await app.waitFor(async () => {
    const s = await bridgeState(app);
    if (s.target !== null || !s.note.startsWith("That app asked to deposit into a channel this version doesn't know"))
      throw new Error(JSON.stringify(s));
  }, { timeout: 20000, interval: 250, description: "the refusal" });
});

test("intents: a provider's failure shows, a cancel says nothing", async (app) => {
  await view(app, "bridge.target = null; bridge.note = ''");
  await viewAsks(app, "failed");
  await app.waitFor(async () => {
    const note = await view(app, "bridge.note");
    if (note !== "That app didn't return a LEZ account (failed).") throw new Error(JSON.stringify(note));
  }, { timeout: 20000, interval: 250, description: "the failure on the Bridge page" });
  await viewAsks(app, "cancelled");
  await app.waitFor(async () => {
    if (!sessionLog().includes(`${APP}: lez.choose_deposit_account asked: cancelled`)) throw new Error("not settled");
  }, { timeout: 20000, interval: 250, description: "the backend to see it cancelled" });
  if (await view(app, "bridge.note") !== "") throw new Error(`the page says ${await view(app, "bridge.note")}`);
});

// With a config, the wallet has accounts: the pick answers the requester with one of them.
test("intents: picking an account answers blockchain.receive_address with its address and label", async (app) => {
  await view(app, `(function () {
      var rec = Qt.createQmlObject('import QtQuick; QtObject { objectName: "genProbe"; property string result: "" }', root);
      logos.watch(root.backend.generateConfig("", root.backend.bootstrapPeers, 0, 0, "", "", false, 0, "", false),
          function (r) { rec.result = JSON.stringify(r) }, function (e) { rec.result = JSON.stringify({ error: String(e) }) });
      return true
  })()`);
  let generated = {};
  await app.waitFor(async () => {
    const r = await named(app, "genProbe", "result");
    if (!r) throw new Error("not yet");
    generated = JSON.parse(r);
  }, { timeout: 60000, interval: 500, description: "a config generated" });
  if (!generated.success) throw new Error(`generateConfig: ${JSON.stringify(generated)}`);
  await view(app, `root.backend.userConfig = ${JSON.stringify(generated.value || "")} || root.backend.generatedUserConfigPath`);
  let account = "";
  await app.waitFor(async () => {
    account = await view(app, "root.backend.accountRows.length > 0 ? root.backend.accountRows[0].address : ''");
    if (!account) throw new Error("no accounts");
  }, { timeout: 30000, interval: 500, description: "the wallet's accounts" });
  await ask(app, "blockchain.receive_address", {});
  await app.waitFor(async () => {
    if (await view(app, "receiveAddressDialog.opened") !== true) throw new Error("not open");
  }, { timeout: 10000, interval: 250, description: "the dialog" });
  await named(app, "receiveAddressAccount", `(function () { picked("${account}"); return true })()`);
  await named(app, "receiveAddressChoose", "(function () { clicked(); return true })()");
  const outcome = await answer(app, "blockchain.receive_address");
  if (outcome !== "ok") throw new Error(`the probe got ${outcome}`);
  const data = JSON.parse(await probe(app, "backend.resultJson"));
  const want = account.toLowerCase().replace(/^0x/, "");
  if (data.address !== want) throw new Error(`answered ${JSON.stringify(data)}, picked ${want}`);
  if (typeof data.label !== "string") throw new Error(`no label: ${JSON.stringify(data)}`);
  await app.waitFor(async () => {
    if (await view(app, "receiveAddressDialog.opened") !== false) throw new Error("still open");
  }, { timeout: 5000, interval: 100, description: "the dialog to close" });
});

// Last: intents_module does not come back with what it held.
test("intents: an ask intents_module held ends as failed when it starts over", async (app) => {
  await view(app, "bridge.target = null; bridge.note = ''");
  const before = await deliveredCount(app);
  await viewAsks(app, "hold");
  await delivered(app, "lez.choose_deposit_account", before);
  if (await view(app, "bridge.note") !== "") throw new Error("ended before intents_module went");
  const pid = intentsModulePid();
  if (!pid) throw new Error("no intents_module process under this test");
  process.kill(pid, "SIGKILL");
  await app.waitFor(async () => {
    const note = await view(app, "bridge.note");
    if (note !== "That app didn't return a LEZ account (failed).") throw new Error(JSON.stringify(note));
  }, { timeout: 30000, interval: 500, description: "the held ask to end as failed" });
  await app.waitFor(async () => {
    if (!sessionLog().includes(`${APP}: intents_module started over`)) throw new Error("not in the log");
  }, { timeout: 10000, interval: 250, description: "the backend to say intents_module started over" });
});

run();
