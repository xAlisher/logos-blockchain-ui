#pragma once

#include <QElapsedTimer>
#include <QHash>
#include <QObject>
#include <QSet>
#include <QString>
#include <QTimer>
#include <QUuid>
#include <QVariantList>
#include <QVariantMap>

#include <atomic>
#include <functional>
#include <QHash>

#include "PickBook.h"
#include "intent_replies.h"

// intents_module as the backend reaches it: the calls of contracts/intents.lidl, made through
// modules().bind_intents() in BlockchainBackend.cpp, and faked in tests/intents.
class IntentsPort {
public:
    virtual ~IntentsPort() = default;
    // `answered`: the call got a reply within its timeout; `reply` is that reply's JSON. Called
    // from the event loop of the thread BlockchainIntents lives in, never inside the call, and
    // not at all once BlockchainIntents is gone.
    using Done = std::function<void(bool answered, const QString &reply)>;
    // The module context is up: modules() can be called.
    virtual bool ready() const = 0;
    virtual void request(const QString &intent, const QString &paramsJson, int timeoutMs, Done done) = 0;
    virtual void result(const QString &handle, const QString &receipt, int timeoutMs, Done done) = 0;
    virtual void cancel(const QString &handle, const QString &receipt, int timeoutMs, Done done) = 0;
    virtual void respond(const QString &dispatch, bool ok, const QString &dataJson, const QString &error,
                         int timeoutMs, Done done) = 0;
};

// The intents this app answers and asks, all through intents_module; the view only shows them.
//
// Answers (deliver(), from the generated glue, which takes deliveries from intents_module only):
//   blockchain.bridge           a hand-off, answered on arrival: ok when the params name a LEZ
//                               account (src/LezTarget.h), else bad_request. Either way the view
//                               opens Wallet → Bridge (bridgeHandOff) with the account filled in,
//                               or says why nothing was.
//   blockchain.receive_address  waits for the person to pick an account (receiveAddressRequest);
//                               answered { address, label }, or cancelled.
//   blockchain.node_access      no params: the asking app's module (accessModuleOf, from the name
//                               intents_module attests) is to read the node's voucher secrets
//                               (blockchain_module.voucher_secrets). Waits for the person to say
//                               yes or no (voucherAccessRequest); on yes the backend grants it in
//                               blockchain_module, then it is answered { module, allowed: true };
//                               on no, cancelled; a grant that failed, failed; while the node isn't
//                               running, ok { allowed: false, reason: "node_not_running" },
//                               without asking (an error code other than cancelled, timeout,
//                               failed or bad_request reaches the asker as failed). The intent decides
//                               nothing by itself: only the person's yes grants.
//   blockchain.open_node        no params: a hand-off; Basecamp raises this app, answered ok.
// Asks (askLezAccount(), from the Bridge page's button):
//   lez.choose_deposit_account  the outcome in lezAccountAsk, the account checked as a hand-off is.
//
// Every delivery taken is answered or dropped once; the close answers what waits `cancelled`,
// withdraws the open ask, and is done once every answer and withdrawal has settled.
class BlockchainIntents : public QObject {
    Q_OBJECT

public:
    explicit BlockchainIntents(IntentsPort *port, QObject *parent = nullptr);

    // This build's LEZ channel (lez_channel_id), and the wallet's accounts as accountRows has them.
    void setLezChannel(const QString &channel) { m_channel = channel.trimmed().toLower(); }
    void setAccounts(const QVariantList &rows) { m_accounts = rows; }

    QString deliver(const QString &dispatch, const QString &intent, const QString &paramsJson,
                    const QString &requester);

    // The view's answers. A pick must be one of the wallet's accounts and for the request on
    // screen: false, and nothing answered, otherwise.
    bool answerReceiveAddress(const QString &request, const QString &address);
    void declineReceiveAddress(const QString &request);
    // The person's answer to the voucher access request on screen. A yes grants through `grant`
    // (set by the backend: blockchain_module.voucher_access_grant; "" or the reason it failed)
    // before it is answered. False, and nothing answered, for a request not on screen.
    bool answerVoucherAccess(const QString &request, bool allow);
    void setGrant(std::function<QString(const QString &module)> grant) { m_grant = std::move(grant); }
    // Why blockchain.node_access can't be asked now (the reason the asker is answered with
    // allowed: false, such as node_not_running), or "" to ask the person.
    void setAccessGate(std::function<QString()> gate) { m_accessGate = std::move(gate); }
    // The module an app's request grants: its core module, the app's name with "_ui" swapped for
    // "_module" (participation_ui → participation_module), or the app itself; "" if not a name.
    static QString accessModuleOf(const QString &app);
    // The view has shown hand-off `n`.
    void takeBridgeHandOff(int n);
    void askLezAccount();

    // intents_module's events. settled(): on this object's thread.
    void settled(const QString &handle);
    // The subscription to intents_module's events, on the event's own thread: armed (the first
    // time, or again after intents_module started over), lost (it went away and may come back)
    // or abandoned (gone for good).
    enum class Subscription { Armed, Lost, Abandoned };
    void subscriptionChanged(Subscription status, quint64 generation);

    // The app is closing. True: wait for unloadFinished(); false: done already.
    bool beginUnload();

    // { request, requester } while one waits for the person, else empty.
    QVariantMap receiveAddressRequest() const { return m_pickShown; }
    // { request, requester, module } while a voucher access request waits for the person, else
    // empty. `requester` is the asking app's name as intents_module names it, not a claim of its.
    QVariantMap voucherAccessRequest() const { return m_accessShown; }
    // { n, source, accountId, accountIdHex, label, depositCode } or { n, source, refused }, until
    // the view has taken it; else empty. The latest wins: one the view hasn't taken yet is
    // replaced by the next (a Bridge page fills in one recipient), though both were answered ok.
    QVariantMap bridgeHandOff() const { return m_handOff; }
    // { instance, n, state: asking|ok|refused|error, target?, refused?, error? }; empty before the
    // first ask. `instance` is this backend's: one that came back counts `n` from 1 again.
    // `error` is intents_module's code (unavailable, not_declared, bad_request, cancelled, timeout,
    // failed), or unreachable when intents_module didn't answer the ask itself.
    QVariantMap lezAccountAsk() const { return m_askState; }

    // The name a requester shows as: an app's backend is shown as its app.
    static QString appName(const QString &requester);

signals:
    void receiveAddressRequestChanged();
    void voucherAccessRequestChanged();
    void bridgeHandOffChanged();
    void lezAccountAskChanged();
    void unloadFinished();

private:
    void take(const QString &dispatch, const QString &intent, const QString &paramsJson,
              const QString &requester, quint64 epoch);
    void answerPicks(const PickBook::Answers &answers);
    void answerAccess(const PickBook::Answers &answers);
    void respondIntent(const QString &dispatch, bool ok, const QString &dataJson, const QString &error);
    void sendIntentAnswer(const QString &dispatch, bool ok, const QString &dataJson, const QString &error,
                          int attempt, bool last);
    void armed();
    void restarted();
    void abandoned();
    void intentsRestarted(bool gone);
    void asked(int number, bool answered, const QString &reply);
    void fetchAskResult(const QString &handle, int attempt = 1);
    void finishAsk(const QVariantMap &state);
    void publishAsk(const QVariantMap &state);
    void withdraw(const QString &handle, const QString &receipt);
    void hold() { ++m_held; }
    void release();
    qint64 now();

    IntentsPort *m_port;
    QString m_channel;
    QVariantList m_accounts;

    // Deliveries taken and not handled yet: they are handled on the next turn of the event loop.
    QSet<QString> m_arriving;
    // Answers whose last try got no reply, until they are sent again.
    struct DueAnswer { bool ok = false; QString dataJson; QString error; int attempt = 1; };
    QHash<QString, DueAnswer> m_answersDue;

    PickBook m_picks;
    QVariantMap m_pickShown;
    // blockchain.allow_voucher_access: the request on screen, and the module each names.
    PickBook m_access;
    QVariantMap m_accessShown;
    QHash<QString, QString> m_accessModule;
    std::function<QString(const QString &module)> m_grant;
    std::function<QString()> m_accessGate;
    QTimer m_pickExpiry;
    QElapsedTimer m_clock;

    // Identifies this backend in lezAccountAsk, so the view tells a backend that came back from
    // the one it was connected to.
    const QString m_instance = QUuid::createUuid().toString(QUuid::WithoutBraces);

    int m_handOffs = 0;
    QVariantMap m_handOff;

    // The one ask this app makes; `number` tells a replaced one's replies apart.
    struct Ask { int number = 0; QString handle; QString receipt; Asking asking; };
    Ask m_ask;
    QVariantMap m_askState;
    // Reads the open ask's result again, against a settled event that never came.
    QTimer m_askReread;

    // Every delivery taken, until its answer settles or it is dropped unanswered; every
    // withdrawal; and, from the close, every ask whose request() reply is still to come. The
    // close is done once m_held is 0, and from then (m_unloadDone) deliver() refuses.
    int m_held = 0;
    bool m_unloading = false;
    bool m_unloadDone = false;
    std::atomic<quint64> m_epoch{0};
    // The subscription's last generation, and whether it is lost or abandoned: on the event's
    // thread only.
    quint64 m_generation = 0;
    bool m_down = false;
};
