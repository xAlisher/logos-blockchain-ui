#include "BlockchainIntents.h"

#include "LezTarget.h"

#include <QDebug>
#include <QJsonDocument>
#include <QJsonObject>
#include <QRegularExpression>

#include <utility>

namespace {

const QString kBridge = QStringLiteral("blockchain.bridge");
const QString kReceiveAddress = QStringLiteral("blockchain.receive_address");
const QString kAllowVoucherAccess = QStringLiteral("blockchain.node_access");
const QString kOpenNode = QStringLiteral("blockchain.open_node");
const QString kChooseDepositAccount = QStringLiteral("lez.choose_deposit_account");
const QString kTaken = QStringLiteral("{\"ok\":true}");
const QString kRefused = QStringLiteral("{\"ok\":false}");

// Each call to intents_module, which answers at once; a call while the app closes is shorter.
constexpr int kIntentsCallMs = 5000;
constexpr int kUnloadCallMs = 2000;
// An answer whose call got no reply is sent again, after 1 s, then 2 s.
constexpr int kAnswerAttempts = 3;
constexpr int kAnswerRetryMs = 1000;
// The open ask is read again this often, in case its settled event was lost.
constexpr int kAskRereadMs = 15000;

QJsonObject parse(const QString &json)
{
    return QJsonDocument::fromJson(json.toUtf8()).object();
}

QString compact(const QJsonObject &o)
{
    return QString::fromUtf8(QJsonDocument(o).toJson(QJsonDocument::Compact));
}

QString normalizeKey(const QString &key)
{
    QString k = key.trimmed().toLower();
    if (k.startsWith(QLatin1String("0x")))
        k = k.mid(2);
    return k;
}

}  // namespace

BlockchainIntents::BlockchainIntents(IntentsPort *port, QObject *parent)
    : QObject(parent), m_port(port)
{
    // intents_module has given up on the request on screen: nobody waits for its answer any more.
    m_pickExpiry.setSingleShot(true);
    m_pickExpiry.setTimerType(Qt::PreciseTimer);
    connect(&m_pickExpiry, &QTimer::timeout, this, [this] {
        const bool dropped = m_picks.expire(now());
        if (dropped)
            qInfo().noquote() << "blockchain_ui:" << kReceiveAddress << "dropped: intents_module gave up on it";
        answerPicks({});
        if (dropped)
            release();
    });
    m_askReread.setInterval(kAskRereadMs);
    connect(&m_askReread, &QTimer::timeout, this, [this] { fetchAskResult(m_ask.handle); });
}

QString BlockchainIntents::appName(const QString &requester)
{
    static const QString suffix = QStringLiteral("_backend");
    return requester.endsWith(suffix) ? requester.chopped(suffix.size()) : requester;
}

qint64 BlockchainIntents::now()
{
    // Only goes forward: the deadline is not moved by changes to the system time.
    if (!m_clock.isValid())
        m_clock.start();
    return m_clock.elapsed();
}

// ---- answers ---------------------------------------------------------------------------------

QString BlockchainIntents::deliver(const QString &dispatch, const QString &intent,
                                   const QString &paramsJson, const QString &requester)
{
    if (intent != kBridge && intent != kReceiveAddress && intent != kAllowVoucherAccess && intent != kOpenNode)
        return kRefused;
    // The close is done: the host may tear the backend down before an answer goes out, so it is
    // refused instead of taken.
    if (m_unloadDone) {
        qInfo().noquote() << "blockchain_ui: refused" << intent << "for" << requester << "as the app has closed";
        return kRefused;
    }
    // Held from here until its answer settles: the close waits for it.
    hold();
    if (m_unloading) {
        // Answered cancelled. Refused instead, intents_module wouldn't end the request, and its
        // asker would wait for the broker's deadline.
        qInfo().noquote() << "blockchain_ui:" << intent << "for" << requester << "answered cancelled: the app is closing";
        QTimer::singleShot(0, this, [this, dispatch] {
            respondIntent(dispatch, false, QStringLiteral("{}"), QStringLiteral("cancelled"));
        });
        return kTaken;
    }
    // Taken at once and handled after this call returns, unless the app closes first.
    m_arriving.insert(dispatch);
    const quint64 epoch = m_epoch;
    QTimer::singleShot(0, this, [this, dispatch, intent, paramsJson, requester, epoch] {
        if (m_arriving.remove(dispatch))
            take(dispatch, intent, paramsJson, requester, epoch);
    });
    return kTaken;
}

void BlockchainIntents::take(const QString &dispatch, const QString &intent, const QString &paramsJson,
                             const QString &requester, quint64 epoch)
{
    // intents_module started over or went away since: nobody waits for the answer.
    if (epoch != m_epoch) {
        qInfo().noquote() << "blockchain_ui:" << intent << "for" << requester << "dropped: intents_module started over";
        release();
        return;
    }
    const QString app = appName(requester);
    if (intent == kBridge) {
        const QJsonDocument doc = QJsonDocument::fromJson(paramsJson.toUtf8());
        const lez::Target target =
            lez::checkTarget(doc.isObject() ? QJsonValue(doc.object()) : QJsonValue(), m_channel);
        QVariantMap handOff = target.refusal.isEmpty()
            ? target.toMap(app)
            : QVariantMap{{QStringLiteral("source"), app}, {QStringLiteral("refused"), target.refusal}};
        handOff.insert(QStringLiteral("n"), ++m_handOffs);
        if (!m_handOff.isEmpty())
            qInfo().noquote() << "blockchain_ui:" << kBridge << "from" << m_handOff.value(QStringLiteral("source")).toString()
                              << "replaced before the view showed it";
        m_handOff = handOff;
        emit bridgeHandOffChanged();
        qInfo().noquote() << "blockchain_ui:" << kBridge << "for" << requester
                          << (target.refusal.isEmpty() ? QStringLiteral("opens the Bridge")
                                                       : QStringLiteral("refused: ") + target.refusal);
        // A hand-off: arriving is the request, and the answer says "you are there", not "bridged".
        respondIntent(dispatch, target.refusal.isEmpty(), QStringLiteral("{}"),
                      target.refusal.isEmpty() ? QString() : QStringLiteral("bad_request"));
        return;
    }
    if (intent == kOpenNode) {
        // A hand-off: Basecamp raises this app as it delivers; arriving is the answer.
        qInfo().noquote() << "blockchain_ui:" << kOpenNode << "for" << requester << "opens the app";
        respondIntent(dispatch, true, QStringLiteral("{}"), QString());
        return;
    }
    if (intent == kAllowVoucherAccess) {
        // No params: the module is the asking app's own, from the name intents_module attests,
        // so no app can ask for another's. Nothing secret travels in the intent.
        const QString module = accessModuleOf(app);
        if (module.isEmpty()) {
            qInfo().noquote() << "blockchain_ui:" << kAllowVoucherAccess << "for" << requester << "refused: bad_request";
            respondIntent(dispatch, false, QStringLiteral("{}"), QStringLiteral("bad_request"));
            return;
        }
        // Not asked while the node can't serve vouchers: the asker says "start your node" instead
        // of a yes that reads nothing yet. Answered ok { allowed: false, reason }, not as an
        // error: intents_module turns any provider error but cancelled, timeout, failed and
        // bad_request into failed, which the asker can't tell from a grant that failed.
        if (const QString why = m_accessGate ? m_accessGate() : QString(); !why.isEmpty()) {
            qInfo().noquote() << "blockchain_ui:" << kAllowVoucherAccess << "for" << requester << "not allowed:" << why;
            respondIntent(dispatch, true,
                          compact({{QStringLiteral("allowed"), false}, {QStringLiteral("reason"), why}}), QString());
            return;
        }
        m_accessModule.insert(dispatch, module);
        answerAccess(m_access.take(dispatch.toStdString(), app.toStdString(), now()));
        qInfo().noquote() << "blockchain_ui:" << kAllowVoucherAccess << "for" << requester << "is on screen";
        return;
    }
    answerPicks(m_picks.take(dispatch.toStdString(), app.toStdString(), now()));
    qInfo().noquote() << "blockchain_ui:" << kReceiveAddress << "for" << requester << "is on screen";
}

QString BlockchainIntents::accessModuleOf(const QString &app)
{
    static const QRegularExpression name(QStringLiteral("^[a-z0-9_]{1,64}$"));
    static const QString ui = QStringLiteral("_ui");
    const QString module = app.endsWith(ui) ? app.chopped(ui.size()) + QStringLiteral("_module") : app;
    return name.match(app).hasMatch() && name.match(module).hasMatch() ? module : QString();
}

bool BlockchainIntents::answerVoucherAccess(const QString &request, bool allow)
{
    if (!allow) {
        answerAccess(m_access.decline(request.toStdString()));
        return true;
    }
    if (!m_access.pick(request.toStdString()))
        return false;
    const QString module = m_accessModule.take(request);
    // Fail closed: no grantor, or a grant that failed, is not a yes.
    const QString failed = m_grant ? m_grant(module) : QStringLiteral("no way to blockchain_module");
    answerAccess({});
    if (!failed.isEmpty()) {
        qWarning().noquote() << "blockchain_ui:" << kAllowVoucherAccess << "grant failed:" << failed;
        respondIntent(request, false, QStringLiteral("{}"), QStringLiteral("failed"));
        return false;
    }
    qInfo().noquote() << "blockchain_ui:" << kAllowVoucherAccess << "granted" << module;
    respondIntent(request, true,
                  compact({{QStringLiteral("module"), module}, {QStringLiteral("allowed"), true}}), QString());
    return true;
}

// Sends each refusal, then shows the voucher access request that waits, if any.
void BlockchainIntents::answerAccess(const PickBook::Answers &answers)
{
    for (const auto &a : answers) {
        const QString dispatch = QString::fromStdString(a.dispatch);
        m_accessModule.remove(dispatch);
        qInfo().noquote() << "blockchain_ui:" << kAllowVoucherAccess << "answered" << QString::fromStdString(a.error)
                          << "(" + QString::fromStdString(a.why) + ")";
        respondIntent(dispatch, false, QStringLiteral("{}"), QString::fromStdString(a.error));
    }
    const QString shown = QString::fromStdString(m_access.shownDispatch());
    const QVariantMap next = shown.isEmpty()
        ? QVariantMap()
        : QVariantMap{{QStringLiteral("request"), shown},
                      {QStringLiteral("requester"), QString::fromStdString(m_access.shownRequester())},
                      {QStringLiteral("module"), m_accessModule.value(shown)}};
    if (next != m_accessShown) {
        m_accessShown = next;
        emit voucherAccessRequestChanged();
    }
}

bool BlockchainIntents::answerReceiveAddress(const QString &request, const QString &address)
{
    static const QRegularExpression hex64(QStringLiteral("^[0-9a-f]{64}$"));
    const QString key = normalizeKey(address);
    if (!hex64.match(key).hasMatch())
        return false;
    // Only one of this wallet's accounts, named as the wallet names it: the asking app shows the
    // key itself.
    QString label;
    bool mine = false;
    for (const QVariant &v : std::as_const(m_accounts)) {
        const QVariantMap row = v.toMap();
        if (normalizeKey(row.value(QStringLiteral("address")).toString()) != key)
            continue;
        mine = true;
        label = row.value(QStringLiteral("name")).toString();
        if (label.isEmpty())
            label = row.value(QStringLiteral("roleLabel")).toString();
        break;
    }
    if (!mine) {
        qInfo().noquote() << "blockchain_ui:" << kReceiveAddress << "pick refused: not one of this wallet's accounts";
        return false;
    }
    if (!m_picks.pick(request.toStdString()))
        return false;
    answerPicks({});
    qInfo().noquote() << "blockchain_ui:" << kReceiveAddress << "answered with an account";
    respondIntent(request, true,
                  compact({{QStringLiteral("address"), key}, {QStringLiteral("label"), label}}), QString());
    return true;
}

void BlockchainIntents::declineReceiveAddress(const QString &request)
{
    answerPicks(m_picks.decline(request.toStdString()));
}

void BlockchainIntents::takeBridgeHandOff(int n)
{
    if (m_handOff.isEmpty() || m_handOff.value(QStringLiteral("n")).toInt() != n)
        return;
    m_handOff.clear();
    emit bridgeHandOffChanged();
}

// Sends each answer, then shows what waits on screen, and when intents_module gives up on it.
void BlockchainIntents::answerPicks(const PickBook::Answers &answers)
{
    for (const auto &a : answers) {
        qInfo().noquote() << "blockchain_ui:" << kReceiveAddress << "answered" << QString::fromStdString(a.error)
                          << "(" + QString::fromStdString(a.why) + ")";
        respondIntent(QString::fromStdString(a.dispatch), false, QStringLiteral("{}"),
                      QString::fromStdString(a.error));
    }
    const QString shown = QString::fromStdString(m_picks.shownDispatch());
    const QVariantMap next = shown.isEmpty()
        ? QVariantMap()
        : QVariantMap{{QStringLiteral("request"), shown},
                      {QStringLiteral("requester"), QString::fromStdString(m_picks.shownRequester())}};
    if (next != m_pickShown) {
        m_pickShown = next;
        emit receiveAddressRequestChanged();
    }
    const qint64 due = m_picks.shownDeadline();
    if (due == 0 || m_unloading) {
        m_pickExpiry.stop();
        return;
    }
    m_pickExpiry.start(int(qMax<qint64>(0, due - now())));
}

void BlockchainIntents::respondIntent(const QString &dispatch, bool ok, const QString &dataJson,
                                      const QString &error)
{
    sendIntentAnswer(dispatch, ok, dataJson, ok ? QString() : error, 1, false);
}

// Each try is short once the app closes, and the one after a failure then goes at once, as the
// last: the close waits for it.
void BlockchainIntents::sendIntentAnswer(const QString &dispatch, bool ok, const QString &dataJson,
                                         const QString &error, int attempt, bool last)
{
    if (dispatch.isEmpty() || !m_port->ready()) {
        qWarning().noquote() << "blockchain_ui: no intents_module to answer" << dispatch;
        release();
        return;
    }
    m_port->respond(dispatch, ok, dataJson, error, m_unloading ? kUnloadCallMs : kIntentsCallMs,
        [this, dispatch, ok, dataJson, error, attempt, last](bool answered, const QString &reply) {
            // A reply either way is final. Refused means intents_module no longer waits for this
            // answer (answered already, withdrawn by its asker, or past its deadline).
            if (answered) {
                if (!parse(reply).value(QStringLiteral("ok")).toBool())
                    qInfo().noquote() << "blockchain_ui: intents_module did not take the answer to" << dispatch;
                release();
                return;
            }
            // No reply: the answer may not have arrived. Sending it again is safe, because a
            // second copy of one that did arrive is refused.
            if (last || attempt >= kAnswerAttempts) {
                qWarning().noquote() << "blockchain_ui: could not answer" << dispatch << "after" << attempt << "tries";
                release();
                return;
            }
            if (m_unloading) {
                sendIntentAnswer(dispatch, ok, dataJson, error, attempt + 1, true);
                return;
            }
            // Kept until then, so a close in the meantime sends it at once.
            m_answersDue.insert(dispatch, {ok, dataJson, error, attempt});
            QTimer::singleShot(kAnswerRetryMs * attempt, this, [this, dispatch] {
                if (!m_answersDue.contains(dispatch))
                    return;
                const DueAnswer due = m_answersDue.take(dispatch);
                sendIntentAnswer(dispatch, due.ok, due.dataJson, due.error, due.attempt + 1, false);
            });
        });
}

// ---- intents_module's events -----------------------------------------------------------------

void BlockchainIntents::settled(const QString &handle)
{
    fetchAskResult(handle);
}

// What intents_module delivered goes with it, once per restart: at the loss, or, when no loss was
// seen, at the arm under a new generation. The epoch moves here, on the event's thread, so a
// delivery the new instance makes before the subscription is armed again is taken under the new
// epoch and stays; the drop is queued ahead of it.
void BlockchainIntents::subscriptionChanged(Subscription status, quint64 generation)
{
    if (status == Subscription::Abandoned) {
        m_down = true;
        ++m_epoch;
        QTimer::singleShot(0, this, [this] { abandoned(); });
        return;
    }
    if (status == Subscription::Lost) {
        if (!m_down) {
            ++m_epoch;
            QTimer::singleShot(0, this, [this] { restarted(); });
        }
        m_down = true;
        return;
    }
    const bool renewed = m_generation != 0 && generation != m_generation;
    m_generation = generation;
    if (renewed && !m_down) {
        ++m_epoch;
        QTimer::singleShot(0, this, [this] { restarted(); });
    }
    m_down = false;
    QTimer::singleShot(0, this, [this] { armed(); });
}

void BlockchainIntents::armed()
{
    if (m_unloading)
        return;
    // A settled event sent before now never came: read the open ask again. One intents_module
    // doesn't hold any more (it started over) answers unknown_handle and ends as failed.
    fetchAskResult(m_ask.handle);
}

void BlockchainIntents::restarted()
{
    if (!m_unloading)
        intentsRestarted(false);
}

void BlockchainIntents::abandoned()
{
    if (!m_unloading)
        intentsRestarted(true);
}

void BlockchainIntents::intentsRestarted(bool gone)
{
    qInfo() << "blockchain_ui: intents_module started over; its requests are gone";
    // Delivered: no asker is left to answer, so the request on screen comes down unanswered,
    // and answers waiting to be sent again go nowhere.
    const std::size_t dropped = m_picks.forget() + m_access.forget();
    m_accessModule.clear();
    answerPicks({});
    answerAccess({});
    for (std::size_t i = 0; i < dropped; ++i)
        release();
    for (auto it = m_answersDue.cbegin(); it != m_answersDue.cend(); ++it)
        release();
    m_answersDue.clear();
    // Asked: gone for good, nothing it held settles, nor does an ask whose request() reply is
    // still to come. Started over, the open ask is read again (armed()) and ends as failed.
    if (gone && (!m_ask.handle.isEmpty() || m_ask.asking.waiting(m_ask.number))) {
        if (m_ask.handle.isEmpty())
            ++m_ask.number;
        finishAsk({{QStringLiteral("state"), QStringLiteral("error")},
                   {QStringLiteral("error"), QStringLiteral("failed")}});
    }
}

// ---- the ask: lez.choose_deposit_account -----------------------------------------------------

void BlockchainIntents::askLezAccount()
{
    // The request this one replaces is withdrawn: now if it is open, else when its reply comes.
    withdraw(m_ask.handle, m_ask.receipt);
    m_askReread.stop();
    const int number = ++m_ask.number;
    m_ask.handle.clear();
    m_ask.receipt.clear();
    if (m_unloading || !m_port->ready()) {
        finishAsk({{QStringLiteral("state"), QStringLiteral("error")},
                   {QStringLiteral("error"), QStringLiteral("unreachable")}});
        return;
    }
    publishAsk({{QStringLiteral("state"), QStringLiteral("asking")}});
    m_ask.asking.sent(number);
    m_port->request(kChooseDepositAccount, QStringLiteral("{}"), kIntentsCallMs,
                    [this, number](bool answered, const QString &reply) { asked(number, answered, reply); });
}

// request()'s reply to ask `number`.
void BlockchainIntents::asked(int number, bool answered, const QString &reply)
{
    const QJsonObject r = parse(reply);
    const QString handle = r.value(QStringLiteral("handle")).toString();
    const QString receipt = r.value(QStringLiteral("receipt")).toString();
    const bool awaited = m_ask.asking.replied(number);  // by the close
    switch (requestReply(number, m_ask.number, answered, r.value(QStringLiteral("ok")).toBool(), !handle.isEmpty())) {
    case RequestReply::Withdraw:
        withdraw(handle, receipt);
        break;
    case RequestReply::Ignore:
        break;
    case RequestReply::Ended: {
        const QString why = answered ? r.value(QStringLiteral("error")).toString() : QStringLiteral("unreachable");
        qInfo().noquote() << "blockchain_ui:" << kChooseDepositAccount << "not taken:" << (why.isEmpty() ? QStringLiteral("failed") : why);
        finishAsk({{QStringLiteral("state"), QStringLiteral("error")},
                   {QStringLiteral("error"), why.isEmpty() ? QStringLiteral("failed") : why}});
        break;
    }
    case RequestReply::Waiting:
        m_ask.handle = handle;
        m_ask.receipt = receipt;
        m_askReread.start();
        fetchAskResult(handle);  // it may have settled before this reply
        break;
    }
    if (awaited)
        release();
}

// Unsettled, it waits for the settled event; settled twice (event and reply), it ends once.
void BlockchainIntents::fetchAskResult(const QString &handle, int attempt)
{
    if (handle.isEmpty() || handle != m_ask.handle || !m_port->ready())
        return;
    m_port->result(handle, m_ask.receipt, kIntentsCallMs,
        [this, handle, attempt](bool answered, const QString &reply) {
            if (m_ask.handle != handle)
                return;
            const QJsonObject r = parse(reply);
            switch (resultReply(answered, r.value(QStringLiteral("ok")).toBool(),
                                r.value(QStringLiteral("state")).toString().toStdString(), attempt, kAnswerAttempts)) {
            case ResultReply::Pending:
                return;
            case ResultReply::ReadAgain:
                QTimer::singleShot(kAnswerRetryMs * attempt, this,
                                   [this, handle, attempt] { fetchAskResult(handle, attempt + 1); });
                return;
            case ResultReply::Failed:
                // It may still be open in intents_module, and nothing will read it now.
                withdraw(handle, m_ask.receipt);
                qInfo().noquote() << "blockchain_ui:" << kChooseDepositAccount << "asked: failed (its result can't be read)";
                finishAsk({{QStringLiteral("state"), QStringLiteral("error")},
                           {QStringLiteral("error"), QStringLiteral("failed")}});
                return;
            case ResultReply::Settled:
                break;
            }
            const QJsonObject result = r.value(QStringLiteral("result")).toObject();
            if (!result.value(QStringLiteral("ok")).toBool()) {
                const QString error = result.value(QStringLiteral("error")).toString();
                qInfo().noquote() << "blockchain_ui:" << kChooseDepositAccount << "asked:" << (error.isEmpty() ? QStringLiteral("failed") : error);
                finishAsk({{QStringLiteral("state"), QStringLiteral("error")},
                           {QStringLiteral("error"), error.isEmpty() ? QStringLiteral("failed") : error}});
                return;
            }
            // The app that answered is the one the person picked; Basecamp doesn't name it.
            const lez::Target target = lez::checkTarget(result.value(QStringLiteral("data")), m_channel);
            qInfo().noquote() << "blockchain_ui:" << kChooseDepositAccount << "asked: ok"
                              << (target.refusal.isEmpty() ? QString() : QStringLiteral("but refused: ") + target.refusal);
            if (!target.refusal.isEmpty()) {
                finishAsk({{QStringLiteral("state"), QStringLiteral("refused")},
                           {QStringLiteral("refused"), target.refusal}});
                return;
            }
            finishAsk({{QStringLiteral("state"), QStringLiteral("ok")},
                       {QStringLiteral("target"), target.toMap(QString())}});
        });
}

void BlockchainIntents::finishAsk(const QVariantMap &state)
{
    m_ask.handle.clear();
    m_ask.receipt.clear();
    m_askReread.stop();
    publishAsk(state);
}

void BlockchainIntents::publishAsk(const QVariantMap &state)
{
    QVariantMap s = state;
    s.insert(QStringLiteral("instance"), m_instance);
    s.insert(QStringLiteral("n"), m_ask.number);
    m_askState = s;
    emit lezAccountAskChanged();
}

// A request intents_module took that nobody waits for any more. The close waits for the reply.
void BlockchainIntents::withdraw(const QString &handle, const QString &receipt)
{
    if (handle.isEmpty() || !m_port->ready())
        return;
    hold();
    m_port->cancel(handle, receipt, m_unloading ? kUnloadCallMs : kIntentsCallMs,
                   [this](bool, const QString &) { release(); });
}

// ---- the close --------------------------------------------------------------------------------

// Every delivery taken is answered, or waits for an answer already sent; each answer's last try
// is short. Done once all of them, and the withdrawals, have settled.
bool BlockchainIntents::beginUnload()
{
    m_unloading = true;
    // Held until this returns, so no reply can finish the close before then.
    hold();
    m_pickExpiry.stop();
    m_askReread.stop();
    // Taken, not handled yet: nothing here will handle them now.
    for (const QString &dispatch : std::exchange(m_arriving, QSet<QString>()))
        respondIntent(dispatch, false, QStringLiteral("{}"), QStringLiteral("cancelled"));
    // Waiting to be sent again: a last try now.
    const QHash<QString, DueAnswer> due = std::exchange(m_answersDue, {});
    for (auto it = due.cbegin(); it != due.cend(); ++it)
        sendIntentAnswer(it.key(), it->ok, it->dataJson, it->error, it->attempt + 1, true);
    answerPicks(m_picks.closeAll());
    answerAccess(m_access.closeAll());
    // A reply still to come, replaced or not, is waited for and withdraws what intents_module took
    // (asked()); an open request is withdrawn now.
    m_held += m_ask.asking.close();
    withdraw(m_ask.handle, m_ask.receipt);
    ++m_ask.number;
    m_ask.handle.clear();
    m_ask.receipt.clear();
    release();
    return !m_unloadDone;
}

void BlockchainIntents::release()
{
    if (m_held > 0)
        --m_held;
    if (!m_unloading || m_held > 0 || m_unloadDone)
        return;
    m_unloadDone = true;
    qInfo() << "blockchain_ui: every intent answered or withdrawn; the close is done";
    emit unloadFinished();
}
