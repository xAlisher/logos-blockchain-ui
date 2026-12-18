// BlockchainIntents end to end against a fake intents_module (fake_port.h): the deliveries it
// answers (blockchain.bridge, blockchain.receive_address), the ask it makes
// (lez.choose_deposit_account), the close and intents_module restarting. An answer ends another
// app's request, so it has to arrive once, and the app's close has to wait for it.
#include <QtTest>

#include "BlockchainIntents.h"
#include "fake_port.h"

namespace {
const QString kTaken = QStringLiteral("{\"ok\":true}");
const QString kRefused = QStringLiteral("{\"ok\":false}");
const QString kChannel = QStringLiteral("04").repeated(32);
const QString kOtherChannel = QStringLiteral("01").repeated(32);
// base58 of 01 00 00 + a 32-byte key commitment: a public LEZ account.
const QString kCode = QStringLiteral("6nfWqVZUo1ur9fime3E12qnG6bkkhYGrodCKfwSmJYcNUv7");
// base58 of 01 00 + 32 bytes: the pre-key-rotation shape LEZ v0.4.1 no longer credits.
const QString kOldShapeCode = QStringLiteral("2K7GpVJfuEHRr9Xmr4QJt8c7CHtSux3vLeG6dCLfjTkbi4");
const QString kMine = QStringLiteral("cd").repeated(32);
const QString kNotMine = QStringLiteral("ef").repeated(32);

QString target(const QString &code, const QString &channel = QString())
{
    QJsonObject o{{"account_id", "acct"}, {"account_id_hex", QStringLiteral("AB").repeated(32)},
                  {"key_commitment_hex", QStringLiteral("11").repeated(32)}, {"deposit_code", code},
                  {"label", "Savings"}};
    if (!channel.isEmpty()) o.insert("channel_id", channel);
    return QString::fromUtf8(QJsonDocument(o).toJson(QJsonDocument::Compact));
}

QString settled(bool ok, const QString &dataOrError)
{
    const QString result = ok ? QStringLiteral("{\"ok\":true,\"data\":%1}").arg(dataOrError)
                              : QStringLiteral("{\"ok\":false,\"error\":\"%1\"}").arg(dataOrError);
    return QStringLiteral("{\"ok\":true,\"state\":\"settled\",\"result\":%1}").arg(result);
}
}  // namespace

class IntentsTest : public QObject {
    Q_OBJECT

    FakePort *port = nullptr;
    BlockchainIntents *in = nullptr;
    int finished = 0;

    int answers(const QString &dispatch) const { return port->of("respond", dispatch).size(); }
    FakePort::Call answer(const QString &dispatch) const {
        const auto a = port->of("respond", dispatch);
        return a.isEmpty() ? FakePort::Call{} : a.last();
    }
    QString shownRequest() const { return in->receiveAddressRequest().value("request").toString(); }
    QString askState() const { return in->lezAccountAsk().value("state").toString(); }
    // A receive-address request on screen, as delivered with `dispatch`.
    void onScreen(const QString &dispatch, const QString &requester = QStringLiteral("lez_wallet_ui_backend")) {
        QCOMPARE(in->deliver(dispatch, "blockchain.receive_address", "{}", requester), kTaken);
        QTRY_COMPARE_WITH_TIMEOUT(shownRequest(), dispatch, 2000);
    }

private slots:
    void init() {
        port = new FakePort;
        in = new BlockchainIntents(port);
        in->setLezChannel(kChannel);
        in->setAccounts({QVariantMap{{"address", kMine}, {"name", "Picked"}, {"roleLabel", "Funding"}},
                         QVariantMap{{"address", QStringLiteral("0x") + QStringLiteral("aa").repeated(32)},
                                     {"name", ""}, {"roleLabel", "Stake"}}});
        finished = 0;
        connect(in, &BlockchainIntents::unloadFinished, this, [this] { ++finished; });
    }
    void cleanup() {
        delete port;  // first: its replies still on their way go with it
        delete in;
    }

    // ---- blockchain.bridge ----

    // Named by the app that asked (its backend shown as the app), answered ok on arrival, and
    // there for the view until it has shown it.
    void aBridgeHandOffIsAnsweredOnArrival() {
        QCOMPARE(in->deliver("d1", "blockchain.bridge", target(kCode, kChannel.toUpper()), "lez_wallet_ui_backend"), kTaken);
        QTRY_COMPARE_WITH_TIMEOUT(answers("d1"), 1, 2000);
        QVERIFY(answer("d1").ok);
        QCOMPARE(answer("d1").second, QStringLiteral("{}"));
        const QVariantMap h = in->bridgeHandOff();
        QCOMPARE(h.value("source").toString(), QStringLiteral("lez_wallet_ui"));
        QCOMPARE(h.value("depositCode").toString(), kCode);
        QCOMPARE(h.value("accountId").toString(), QStringLiteral("acct"));
        QCOMPARE(h.value("label").toString(), QStringLiteral("Savings"));
        QVERIFY(!h.contains("refused"));
        const int n = h.value("n").toInt();
        in->takeBridgeHandOff(n + 1);
        QVERIFY(!in->bridgeHandOff().isEmpty());  // not the one shown
        in->takeBridgeHandOff(n);
        QVERIFY(in->bridgeHandOff().isEmpty());
    }

    // The channel is never taken from the request: one without a channel goes into this build's.
    void aBridgeWithoutAChannelIsTaken() {
        in->deliver("d2", "blockchain.bridge", target(kCode), "some_app");
        QTRY_COMPARE_WITH_TIMEOUT(answers("d2"), 1, 2000);
        QVERIFY(answer("d2").ok);
        QCOMPARE(in->bridgeHandOff().value("source").toString(), QStringLiteral("some_app"));
    }

    // Another channel, a code LEZ doesn't credit, or no account at all: bad_request, and the view
    // is told why, naming the app.
    void aBridgeTheBuildCantDepositIsABadRequest() {
        const QList<QPair<QString, QString>> cases{
            {target(kCode, kOtherChannel), "unknown_channel"},
            {target(kOldShapeCode), "bad_deposit_code"},
            {target("3QJmnh"), "bad_deposit_code"},
            {target("0OIl"), "bad_deposit_code"},
            {target(""), "bad_deposit_code"},
            {QStringLiteral("[1,2]"), "not_an_account"},
            {QStringLiteral("not json"), "not_an_account"},
        };
        int i = 0;
        for (const auto &c : cases) {
            const QString d = QStringLiteral("bad%1").arg(++i);
            in->deliver(d, "blockchain.bridge", c.first, "lez_wallet_ui_backend");
            QTRY_COMPARE_WITH_TIMEOUT(answers(d), 1, 2000);
            QVERIFY2(!answer(d).ok, qPrintable(c.first));
            QCOMPARE(answer(d).error, QStringLiteral("bad_request"));
            QCOMPARE(in->bridgeHandOff().value("refused").toString(), c.second);
            QCOMPARE(in->bridgeHandOff().value("source").toString(), QStringLiteral("lez_wallet_ui"));
            QVERIFY(!in->bridgeHandOff().contains("depositCode"));
        }
    }

    void anIntentThisAppDoesNotProvideIsRefused() {
        QCOMPARE(in->deliver("d3", "lez.choose_deposit_account", "{}", "x"), kRefused);
        QTest::qWait(50);
        QCOMPARE(answers("d3"), 0);
    }

    // Two before the view has taken either: both answered ok on arrival, and the view is given
    // the latest, as a Bridge page fills in one recipient.
    void theLatestBridgeHandOffWins() {
        QCOMPARE(in->deliver("b1", "blockchain.bridge", target(kCode), "lez_wallet_ui_backend"), kTaken);
        QCOMPARE(in->deliver("b2", "blockchain.bridge", target(kCode), "other_app"), kTaken);
        QTRY_COMPARE_WITH_TIMEOUT(answers("b2"), 1, 2000);
        QCOMPARE(answers("b1"), 1);
        QVERIFY(answer("b1").ok);
        QVERIFY(answer("b2").ok);
        QCOMPARE(in->bridgeHandOff().value("source").toString(), QStringLiteral("other_app"));
        const int n = in->bridgeHandOff().value("n").toInt();
        in->takeBridgeHandOff(n);
        QVERIFY(in->bridgeHandOff().isEmpty());
    }

    // ---- blockchain.node_access ----

    QString shownAccess() const { return in->voucherAccessRequest().value("request").toString(); }
    void accessOnScreen(const QString &dispatch, const QString &requester = QStringLiteral("participation_ui_backend")) {
        QCOMPARE(in->deliver(dispatch, "blockchain.node_access", "{}", requester), kTaken);
        QTRY_COMPARE_WITH_TIMEOUT(shownAccess(), dispatch, 2000);
    }

    // On screen with the asking app as intents_module names it and the module it names; a yes
    // grants that module, then answers { module, allowed: true }, once.
    void aVoucherAccessYesGrantsThenAnswers() {
        QStringList granted;
        in->setGrant([&granted](const QString &module) { granted << module; return QString(); });
        accessOnScreen("v1");
        QCOMPARE(in->voucherAccessRequest().value("requester").toString(), QStringLiteral("participation_ui"));
        QCOMPARE(in->voucherAccessRequest().value("module").toString(), QStringLiteral("participation_module"));
        QVERIFY(granted.isEmpty());                              // nothing before the yes
        QVERIFY(!in->answerVoucherAccess("other", true));        // not the request on screen
        QVERIFY(in->answerVoucherAccess("v1", true));
        QCOMPARE(granted, QStringList{"participation_module"});
        QVERIFY(in->voucherAccessRequest().isEmpty());
        QTRY_COMPARE_WITH_TIMEOUT(answers("v1"), 1, 2000);
        QVERIFY(answer("v1").ok);
        const QJsonObject data = QJsonDocument::fromJson(answer("v1").second.toUtf8()).object();
        QCOMPARE(data.value("module").toString(), QStringLiteral("participation_module"));
        QCOMPARE(data.value("allowed").toBool(), true);
        QVERIFY(!in->answerVoucherAccess("v1", true));           // answered once
        QCOMPARE(granted.size(), 1);
    }

    // A no grants nothing and answers cancelled.
    void aVoucherAccessNoGrantsNothing() {
        QStringList granted;
        in->setGrant([&granted](const QString &module) { granted << module; return QString(); });
        accessOnScreen("v2");
        QVERIFY(in->answerVoucherAccess("v2", false));
        QTRY_COMPARE_WITH_TIMEOUT(answers("v2"), 1, 2000);
        QCOMPARE(answer("v2").error, QStringLiteral("cancelled"));
        QVERIFY(granted.isEmpty());
        QVERIFY(in->voucherAccessRequest().isEmpty());
    }

    // While the node isn't running, nobody is asked and nothing is granted. Answered ok with
    // { allowed: false, reason: "node_not_running" }, not as an error: intents_module turns any
    // provider error but cancelled, timeout, failed and bad_request into failed, so the asker
    // could never tell "start your node" from a grant that failed.
    void aVoucherAccessWhileTheNodeIsDownIsAnsweredNotAllowedNodeNotRunning() {
        bool granted = false;
        in->setGrant([&granted](const QString &) { granted = true; return QString(); });
        in->setAccessGate([] { return QStringLiteral("node_not_running"); });
        QCOMPARE(in->deliver("v6", "blockchain.node_access", "{}", "participation_ui_backend"), kTaken);
        QTRY_COMPARE_WITH_TIMEOUT(answers("v6"), 1, 2000);
        QVERIFY(answer("v6").ok);
        QVERIFY(answer("v6").error.isEmpty());
        const QJsonObject data = QJsonDocument::fromJson(answer("v6").second.toUtf8()).object();
        QCOMPARE(data.value("allowed"), QJsonValue(false));
        QCOMPARE(data.value("reason").toString(), QStringLiteral("node_not_running"));
        QVERIFY(!data.contains("module"));
        QVERIFY(in->voucherAccessRequest().isEmpty());
        QVERIFY(!granted);
    }

    // blockchain.open_node is a hand-off: answered ok at once, nothing held.
    void openNodeIsAnsweredOk() {
        QCOMPARE(in->deliver("o1", "blockchain.open_node", "{}", "participation_ui_backend"), kTaken);
        QTRY_COMPARE_WITH_TIMEOUT(answers("o1"), 1, 2000);
        QVERIFY(answer("o1").ok);
    }

    // The module is the asking app's own, from the attested name: a param naming another app's
    // module changes nothing, and a requester with no name is bad_request, never shown.
    void aVoucherAccessIsOnlyEverForTheAskersOwnModule() {
        QStringList granted;
        in->setGrant([&granted](const QString &module) { granted << module; return QString(); });
        QCOMPARE(in->deliver("v3", "blockchain.node_access", R"({"module":"wallet_module"})", "participation_ui_backend"), kTaken);
        QTRY_COMPARE_WITH_TIMEOUT(shownAccess(), QStringLiteral("v3"), 2000);
        QCOMPARE(in->voucherAccessRequest().value("module").toString(), QStringLiteral("participation_module"));
        QVERIFY(in->answerVoucherAccess("v3", true));
        QCOMPARE(granted, QStringList{"participation_module"});
        QCOMPARE(in->deliver("v4", "blockchain.node_access", "{}", ""), kTaken);
        QTRY_COMPARE_WITH_TIMEOUT(answers("v4"), 1, 2000);
        QCOMPARE(answer("v4").error, QStringLiteral("bad_request"));
        QCOMPARE(BlockchainIntents::accessModuleOf("participation_ui"), QStringLiteral("participation_module"));
        QCOMPARE(BlockchainIntents::accessModuleOf("scanner"), QStringLiteral("scanner"));
        QCOMPARE(BlockchainIntents::accessModuleOf("Not A Name"), QString());
    }

    // A grant that fails is not a yes: answered failed.
    void aFailedGrantIsAnsweredFailed() {
        in->setGrant([](const QString &) { return QStringLiteral("not_allowed: only the Blockchain app"); });
        accessOnScreen("v6");
        QVERIFY(!in->answerVoucherAccess("v6", true));
        QTRY_COMPARE_WITH_TIMEOUT(answers("v6"), 1, 2000);
        QCOMPARE(answer("v6").error, QStringLiteral("failed"));
    }

    // The close answers the request on screen cancelled.
    void theCloseCancelsAVoucherAccessRequest() {
        accessOnScreen("v7");
        in->beginUnload();
        QTRY_COMPARE_WITH_TIMEOUT(answers("v7"), 1, 2000);
        QCOMPARE(answer("v7").error, QStringLiteral("cancelled"));
    }

    // ---- blockchain.receive_address ----

    // On screen for the person, named by the asking app; the pick answers { address, label },
    // once, with the wallet's own name for the account.
    void aReceiveAddressIsAnsweredWithThePick() {
        onScreen("r1");
        QCOMPARE(in->receiveAddressRequest().value("requester").toString(), QStringLiteral("lez_wallet_ui"));
        QCOMPARE(answers("r1"), 0);
        QVERIFY(!in->answerReceiveAddress("r1", kNotMine));     // not this wallet's
        QVERIFY(!in->answerReceiveAddress("r1", "nothex"));
        QVERIFY(!in->answerReceiveAddress("other", kMine));     // not the request on screen
        QTest::qWait(50);
        QCOMPARE(answers("r1"), 0);
        QCOMPARE(shownRequest(), QStringLiteral("r1"));
        QVERIFY(in->answerReceiveAddress("r1", kMine.toUpper()));
        QVERIFY(in->receiveAddressRequest().isEmpty());
        QTRY_COMPARE_WITH_TIMEOUT(answers("r1"), 1, 2000);
        QVERIFY(answer("r1").ok);
        const QJsonObject data = QJsonDocument::fromJson(answer("r1").second.toUtf8()).object();
        QCOMPARE(data.value("address").toString(), kMine);
        QCOMPARE(data.value("label").toString(), QStringLiteral("Picked"));
        QVERIFY(!in->answerReceiveAddress("r1", kMine));  // answered once
        QTest::qWait(50);
        QCOMPARE(answers("r1"), 1);
    }

    // An account the keystore doesn't name is labelled by its role; a 0x-prefixed row matches.
    void anUnnamedAccountIsLabelledByItsRole() {
        onScreen("r2");
        QVERIFY(in->answerReceiveAddress("r2", QStringLiteral("aa").repeated(32)));
        QTRY_COMPARE_WITH_TIMEOUT(answers("r2"), 1, 2000);
        const QJsonObject data = QJsonDocument::fromJson(answer("r2").second.toUtf8()).object();
        QCOMPARE(data.value("label").toString(), QStringLiteral("Stake"));
    }

    // A newer request takes the screen and the older one hears cancelled; a pick for the older
    // one answers nothing.
    void aNewerRequestCancelsTheOneOnScreen() {
        onScreen("r3", "app_one_backend");
        onScreen("r4", "app_two");
        QTRY_COMPARE_WITH_TIMEOUT(answers("r3"), 1, 2000);
        QCOMPARE(answer("r3").error, QStringLiteral("cancelled"));
        QCOMPARE(in->receiveAddressRequest().value("requester").toString(), QStringLiteral("app_two"));
        QVERIFY(!in->answerReceiveAddress("r3", kMine));
        QVERIFY(in->answerReceiveAddress("r4", kMine));
        QTRY_COMPARE_WITH_TIMEOUT(answers("r4"), 1, 2000);
        QVERIFY(answer("r4").ok);
        QCOMPARE(answers("r3"), 1);
    }

    // Closing the dialog answers cancelled, only for the request it shows.
    void aDeclineAnswersOnlyItsRequest() {
        onScreen("r5");
        in->declineReceiveAddress("an-earlier-request");
        QTest::qWait(50);
        QCOMPARE(answers("r5"), 0);
        in->declineReceiveAddress("r5");
        QTRY_COMPARE_WITH_TIMEOUT(answers("r5"), 1, 2000);
        QCOMPARE(answer("r5").error, QStringLiteral("cancelled"));
        QVERIFY(in->receiveAddressRequest().isEmpty());
    }

    // ---- answers reach intents_module ----

    // An answer whose call got no reply is sent again; one intents_module refused is not.
    void anAnswerIsSentAgainOnlyWhenItsCallFailed() {
        port->replies["respond"] = {FakePort::Fail};
        in->deliver("a1", "blockchain.bridge", target(kCode), "x");
        QTRY_COMPARE_WITH_TIMEOUT(answers("a1"), 2, 4000);
        port->replies["respond"] = {FakePort::Refuse};
        in->deliver("a2", "blockchain.bridge", target(kCode), "x");
        QTRY_COMPARE_WITH_TIMEOUT(answers("a2"), 1, 2000);
        QTest::qWait(2500);
        QCOMPARE(answers("a2"), 1);
        QCOMPARE(answers("a1"), 2);
    }

    // ---- the close ----

    // Nothing held: the close is done at once.
    void aCloseWithNothingHeldIsDoneAtOnce() {
        QVERIFY(!in->beginUnload());
        QCOMPARE(finished, 1);
        QCOMPARE(in->deliver("late", "blockchain.bridge", target(kCode), "x"), kRefused);
    }

    // Taken, its turn not come yet: answered cancelled, and the close waits for that answer.
    void aCloseRightAfterADeliveryWaitsForItsAnswer() {
        QCOMPARE(in->deliver("c1", "blockchain.receive_address", "{}", "x"), kTaken);
        port->replies["respond"] = {FakePort::Hold};
        QVERIFY(in->beginUnload());
        QTRY_COMPARE_WITH_TIMEOUT(answers("c1"), 1, 2000);
        QCOMPARE(answer("c1").error, QStringLiteral("cancelled"));
        QTest::qWait(100);
        QCOMPARE(finished, 0);
        port->release();
        QTRY_COMPARE_WITH_TIMEOUT(finished, 1, 2000);
        QTest::qWait(100);
        QCOMPARE(answers("c1"), 1);
        QVERIFY(in->receiveAddressRequest().isEmpty());
    }

    // On screen at the close: answered cancelled, with a short call, and the dialog comes down.
    void theCloseCancelsTheRequestOnScreen() {
        onScreen("c2");
        QVERIFY(in->beginUnload());
        QVERIFY(in->receiveAddressRequest().isEmpty());
        QTRY_COMPARE_WITH_TIMEOUT(finished, 1, 2000);
        QCOMPARE(answer("c2").error, QStringLiteral("cancelled"));
        QVERIFY(answer("c2").timeoutMs <= 2000);
    }

    // During the close, a delivery is answered cancelled and held; after it, refused.
    void aDeliveryDuringTheCloseIsCancelledAndAfterItRefused() {
        onScreen("c3");
        port->replies["respond"] = {FakePort::Hold};
        QVERIFY(in->beginUnload());
        QCOMPARE(in->deliver("c4", "blockchain.bridge", target(kCode), "x"), kTaken);
        QTRY_COMPARE_WITH_TIMEOUT(answers("c4"), 1, 2000);
        QCOMPARE(answer("c4").error, QStringLiteral("cancelled"));
        QCOMPARE(finished, 0);
        port->release();
        QTRY_COMPARE_WITH_TIMEOUT(finished, 1, 2000);
        QCOMPARE(in->deliver("c5", "blockchain.bridge", target(kCode), "x"), kRefused);
    }

    // An answer that got no reply before the close gets one last, short try at once.
    void anAnswerDueAgainGetsALastTryAtTheClose() {
        port->replies["respond"] = {FakePort::Fail};
        in->deliver("c6", "blockchain.bridge", target(kCode), "x");
        QTRY_COMPARE_WITH_TIMEOUT(answers("c6"), 1, 2000);
        QTest::qWait(50);  // its retry is waiting
        QVERIFY(in->beginUnload());
        QTRY_COMPARE_WITH_TIMEOUT(answers("c6"), 2, 500);
        QVERIFY(answer("c6").timeoutMs <= 2000);
        QTRY_COMPARE_WITH_TIMEOUT(finished, 1, 2000);
        QTest::qWait(1500);
        QCOMPARE(answers("c6"), 2);
    }

    // An open ask is withdrawn at the close, and the close waits for the withdrawal.
    void theCloseWithdrawsTheOpenAsk() {
        in->askLezAccount();
        QTRY_VERIFY_WITH_TIMEOUT(port->of("result").size() >= 1, 2000);  // taken, h1
        port->replies["cancel"] = {FakePort::Hold};
        QVERIFY(in->beginUnload());
        QCOMPARE(port->of("cancel", "h1").size(), 1);
        QTest::qWait(100);
        QCOMPARE(finished, 0);
        port->release();
        QTRY_COMPARE_WITH_TIMEOUT(finished, 1, 2000);
    }

    // An ask whose request() reply is still out at the close: the close waits for it, and
    // withdraws what intents_module took.
    void theCloseWaitsForAnAsksReply() {
        port->replies["request"] = {FakePort::Hold};
        in->askLezAccount();
        QVERIFY(in->beginUnload());
        QTest::qWait(100);
        QCOMPARE(finished, 0);
        port->release();
        QTRY_COMPARE_WITH_TIMEOUT(port->of("cancel", "h1").size(), 1, 2000);
        QTRY_COMPARE_WITH_TIMEOUT(finished, 1, 2000);
    }

    // ---- intents_module starting over ----

    // The request on screen is gone with it: dropped unanswered, and the dialog comes down.
    void aRestartDropsTheRequestOnScreenUnanswered() {
        in->subscriptionChanged(BlockchainIntents::Subscription::Armed, 1);
        onScreen("s1");
        in->subscriptionChanged(BlockchainIntents::Subscription::Armed, 2);
        QTRY_VERIFY_WITH_TIMEOUT(in->receiveAddressRequest().isEmpty(), 2000);
        QTest::qWait(100);
        QCOMPARE(answers("s1"), 0);
        // Nothing holds the close.
        QVERIFY(!in->beginUnload());
    }

    // Taken before the restart, handled after: nobody is left to answer.
    void aDeliveryTakenBeforeARestartIsDropped() {
        in->subscriptionChanged(BlockchainIntents::Subscription::Armed, 1);
        in->deliver("s2", "blockchain.bridge", target(kCode), "x");
        in->subscriptionChanged(BlockchainIntents::Subscription::Armed, 2);
        QTest::qWait(100);
        QCOMPARE(answers("s2"), 0);
        QVERIFY(in->bridgeHandOff().isEmpty());
        QVERIFY(!in->beginUnload());
    }

    // intents_module went away and came back. The new one can deliver before the subscription is
    // armed again: what it delivers then stays, on screen or still to be handled, and is
    // answered. What the old one delivered is dropped unanswered, once.
    void aDeliveryFromTheNewIntentsModuleOutlivesTheReArm() {
        in->subscriptionChanged(BlockchainIntents::Subscription::Armed, 1);
        onScreen("old");
        in->subscriptionChanged(BlockchainIntents::Subscription::Lost, 1);
        QTRY_VERIFY_WITH_TIMEOUT(in->receiveAddressRequest().isEmpty(), 2000);
        onScreen("new");
        QCOMPARE(in->deliver("hand", "blockchain.bridge", target(kCode), "x"), kTaken);
        in->subscriptionChanged(BlockchainIntents::Subscription::Armed, 2);
        QTest::qWait(100);
        QCOMPARE(shownRequest(), QStringLiteral("new"));
        QVERIFY(in->answerReceiveAddress("new", kMine));
        QTRY_COMPARE_WITH_TIMEOUT(answers("new"), 1, 2000);
        QVERIFY(answer("new").ok);
        QTRY_COMPARE_WITH_TIMEOUT(answers("hand"), 1, 2000);
        QVERIFY(answer("hand").ok);
        QVERIFY(!in->bridgeHandOff().isEmpty());
        QCOMPARE(answers("old"), 0);
    }

    // ---- lez.choose_deposit_account ----

    // Every ask's state names this backend, so the view tells one that came back, counting its
    // asks from 1 again, from the one it was connected to.
    void anAsksStateNamesThisBackend() {
        in->askLezAccount();
        const QString mine = in->lezAccountAsk().value("instance").toString();
        QVERIFY(!mine.isEmpty());
        auto *otherPort = new FakePort;
        auto *other = new BlockchainIntents(otherPort);
        other->askLezAccount();
        QCOMPARE(other->lezAccountAsk().value("n").toInt(), in->lezAccountAsk().value("n").toInt());
        QVERIFY(other->lezAccountAsk().value("instance").toString() != mine);
        delete otherPort;  // first, as in cleanup()
        delete other;
    }

    // Asked from the backend; the answer, checked as a hand-off is, reaches the view.
    void anAskReturnsTheAccount() {
        QSignalSpy changed(in, &BlockchainIntents::lezAccountAskChanged);
        in->askLezAccount();
        QCOMPARE(askState(), QStringLiteral("asking"));
        const int n = in->lezAccountAsk().value("n").toInt();
        QCOMPARE(port->of("request").size(), 1);
        QCOMPARE(port->of("request").first().first, QStringLiteral("lez.choose_deposit_account"));
        QTRY_VERIFY_WITH_TIMEOUT(port->of("result", "h1").size() >= 1, 2000);
        QCOMPARE(askState(), QStringLiteral("asking"));
        port->results["h1"] = settled(true, target(kCode, kChannel));
        in->settled("h1");
        QTRY_COMPARE_WITH_TIMEOUT(askState(), QStringLiteral("ok"), 2000);
        const QVariantMap t = in->lezAccountAsk().value("target").toMap();
        QCOMPARE(t.value("depositCode").toString(), kCode);
        QCOMPARE(t.value("source").toString(), QString());
        QCOMPARE(in->lezAccountAsk().value("n").toInt(), n);
        // A second settled for the same request ends nothing again.
        const int before = changed.count();
        in->settled("h1");
        QTest::qWait(100);
        QCOMPARE(changed.count(), before);
    }

    void anAnswerThatIsNoLezAccountIsRefused() {
        in->askLezAccount();
        port->results["h1"] = settled(true, target(kCode, kOtherChannel));
        QTRY_COMPARE_WITH_TIMEOUT(askState(), QStringLiteral("refused"), 2000);
        QCOMPARE(in->lezAccountAsk().value("refused").toString(), QStringLiteral("unknown_channel"));
    }

    void aProvidersErrorReachesTheView() {
        in->askLezAccount();
        port->results["h1"] = settled(false, "cancelled");
        QTRY_COMPARE_WITH_TIMEOUT(askState(), QStringLiteral("error"), 2000);
        QCOMPARE(in->lezAccountAsk().value("error").toString(), QStringLiteral("cancelled"));
    }

    // request() refused (nothing declared, over the rate), or unanswered: the ask ends.
    void anAskIntentsModuleDidNotTakeEnds() {
        port->requestRefusal = QStringLiteral("not_declared");
        port->replies["request"] = {FakePort::Refuse, FakePort::Fail};
        in->askLezAccount();
        QTRY_COMPARE_WITH_TIMEOUT(askState(), QStringLiteral("error"), 2000);
        QCOMPARE(in->lezAccountAsk().value("error").toString(), QStringLiteral("not_declared"));
        in->askLezAccount();
        QTRY_COMPARE_WITH_TIMEOUT(askState(), QStringLiteral("error"), 2000);
        QCOMPARE(in->lezAccountAsk().value("error").toString(), QStringLiteral("unreachable"));
    }

    // Asked twice before intents_module replies to the first: the first is withdrawn once its
    // handle arrives, and only the second is waited for.
    void aSecondAskWithdrawsTheFirst() {
        port->replies["request"] = {FakePort::Hold, FakePort::Take};
        in->askLezAccount();
        in->askLezAccount();
        QTRY_VERIFY_WITH_TIMEOUT(port->of("result", "h2").size() >= 1, 2000);
        QCOMPARE(port->of("cancel").size(), 0);
        port->release();
        QTRY_COMPARE_WITH_TIMEOUT(port->of("cancel", "h1").size(), 1, 2000);
        QCOMPARE(port->of("result", "h1").size(), 0);
        // A second ask once the first is open withdraws it at once.
        in->askLezAccount();
        QCOMPARE(port->of("cancel", "h2").size(), 1);
    }

    // intents_module went away for good: the open ask ends as failed.
    void anAskEndsFailedWhenIntentsModuleIsGone() {
        in->askLezAccount();
        QTRY_VERIFY_WITH_TIMEOUT(port->of("result", "h1").size() >= 1, 2000);
        in->subscriptionChanged(BlockchainIntents::Subscription::Abandoned, 1);
        QTRY_COMPARE_WITH_TIMEOUT(askState(), QStringLiteral("error"), 2000);
        QCOMPARE(in->lezAccountAsk().value("error").toString(), QStringLiteral("failed"));
    }

    // Started over: the open ask is read again, the new one doesn't know it, and it ends failed.
    void anAskEndsFailedWhenIntentsModuleStartsOver() {
        in->subscriptionChanged(BlockchainIntents::Subscription::Armed, 1);
        in->askLezAccount();
        QTRY_VERIFY_WITH_TIMEOUT(port->of("result", "h1").size() >= 1, 2000);
        port->replies["result"] = {FakePort::Refuse};
        in->subscriptionChanged(BlockchainIntents::Subscription::Armed, 2);
        QTRY_COMPARE_WITH_TIMEOUT(askState(), QStringLiteral("error"), 2000);
        QCOMPARE(in->lezAccountAsk().value("error").toString(), QStringLiteral("failed"));
    }

    // Armed the first time: a settled event sent before then is caught by reading again.
    void theFirstArmReadsTheOpenAskAgain() {
        in->askLezAccount();
        QTRY_VERIFY_WITH_TIMEOUT(port->of("result", "h1").size() >= 1, 2000);
        port->results["h1"] = settled(false, "unavailable");
        in->subscriptionChanged(BlockchainIntents::Subscription::Armed, 1);
        QTRY_COMPARE_WITH_TIMEOUT(askState(), QStringLiteral("error"), 2000);
        QCOMPARE(in->lezAccountAsk().value("error").toString(), QStringLiteral("unavailable"));
    }

    // A result read with no reply is read again, a few times, before the ask ends as failed.
    void aResultReadWithNoReplyIsReadAgain() {
        port->replies["result"] = {FakePort::Fail, FakePort::Fail, FakePort::Fail};
        in->askLezAccount();
        QTRY_COMPARE_WITH_TIMEOUT(askState(), QStringLiteral("error"), 6000);
        QCOMPARE(port->of("result", "h1").size(), 3);
        QCOMPARE(in->lezAccountAsk().value("error").toString(), QStringLiteral("failed"));
        QCOMPARE(port->of("cancel", "h1").size(), 1);
    }

    // No module context yet: the ask can't go out.
    void anAskWithNoIntentsModuleIsUnreachable() {
        port->isReady = false;
        in->askLezAccount();
        QCOMPARE(askState(), QStringLiteral("error"));
        QCOMPARE(in->lezAccountAsk().value("error").toString(), QStringLiteral("unreachable"));
        QCOMPARE(port->of("request").size(), 0);
    }
};

QTEST_GUILESS_MAIN(IntentsTest)
#include "intents_test.moc"
