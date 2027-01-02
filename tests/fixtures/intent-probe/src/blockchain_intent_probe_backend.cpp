#include "blockchain_intent_probe_backend.h"

#include "logos_sdk.h"

#include <QJsonDocument>
#include <QJsonObject>
#include <QTimer>

namespace {

const QString kIntents = QStringLiteral("intents_module");

QJsonObject parse(const QString& v)
{
    return QJsonDocument::fromJson(v.toUtf8()).object();
}

QString compact(const QJsonValue& v)
{
    return v.isObject() ? QString::fromUtf8(QJsonDocument(v.toObject()).toJson(QJsonDocument::Compact))
                        : QString();
}

} // namespace

void BlockchainIntentProbeBackend::onContextReady()
{
    modules().bind_intents(kIntents).onSettled([this](const QString& handle) {
        QTimer::singleShot(0, this, [this, handle] { fetchResult(handle); });
    });
}

void BlockchainIntentProbeBackend::ask(QString intent, QString paramsJson)
{
    m_handle.clear();
    m_receipt.clear();
    setOutcome(QStringLiteral("asking"));
    setResultJson(QString());
    if (!isContextReady()) {
        setOutcome(QStringLiteral("refused: no intents_module"));
        return;
    }
    modules().bind_intents(kIntents).requestAsyncResult(intent, paramsJson,
        [this](logos::AsyncResult<QString> reply) {
            QTimer::singleShot(0, this, [this, reply] {
                const QJsonObject r = parse(reply.value);
                if (!reply.ok() || !r.value(QStringLiteral("ok")).toBool()) {
                    const QString why = r.value(QStringLiteral("error")).toString();
                    setOutcome(QStringLiteral("refused: ") + (why.isEmpty() ? QStringLiteral("call failed") : why));
                    return;
                }
                m_handle = r.value(QStringLiteral("handle")).toString();
                m_receipt = r.value(QStringLiteral("receipt")).toString();
                setOutcome(QStringLiteral("waiting"));
                fetchResult(m_handle);   // it may have settled before this reply
            });
        },
        Timeout(10000));
}

void BlockchainIntentProbeBackend::fetchResult(const QString& handle)
{
    if (!isContextReady() || handle.isEmpty() || handle != m_handle) return;
    modules().bind_intents(kIntents).resultAsyncResult(handle, m_receipt,
        [this, handle](logos::AsyncResult<QString> reply) {
            QTimer::singleShot(0, this, [this, handle, reply] {
                const QJsonObject r = parse(reply.value);
                if (handle != m_handle || r.value(QStringLiteral("state")).toString() != QStringLiteral("settled")) return;
                const QJsonObject result = r.value(QStringLiteral("result")).toObject();
                setResultJson(compact(result.value(QStringLiteral("data"))));
                setOutcome(result.value(QStringLiteral("ok")).toBool()
                               ? QStringLiteral("ok")
                               : QStringLiteral("error: ") + result.value(QStringLiteral("error")).toString());
            });
        },
        Timeout(10000));
}

void BlockchainIntentProbeBackend::answerWith(QString error, QString dataJson)
{
    m_answer = error;
    m_answerData = dataJson.isEmpty() ? QStringLiteral("{}") : dataJson;
}

QString BlockchainIntentProbeBackend::deliver(const QString& dispatch, const QString& intent,
                                              const QString& paramsJson, const QString& requester)
{
    const QJsonObject delivered{{QStringLiteral("n"), ++m_delivered},
                                {QStringLiteral("intent"), intent},
                                {QStringLiteral("params"), parse(paramsJson)},
                                {QStringLiteral("requester"), requester}};
    const QString error = m_answer;
    const QString data = m_answerData;
    // Answered after this call returns, as a provider does; `hold` leaves it unanswered.
    QTimer::singleShot(0, this, [this, dispatch, delivered, error, data] {
        setDeliveredJson(QString::fromUtf8(QJsonDocument(delivered).toJson(QJsonDocument::Compact)));
        if (!isContextReady() || error == QLatin1String("hold")) return;
        modules().bind_intents(kIntents).respondAsync(dispatch, error.isEmpty(), error.isEmpty() ? data : QStringLiteral("{}"),
                                                      error, [](QString) {}, Timeout(10000));
    });
    return QStringLiteral("{\"ok\":true}");
}
