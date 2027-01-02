#pragma once

// intents_module as tests/intents/intents_test.cpp plays it, behind the IntentsPort that
// BlockchainBackend gives BlockchainIntents. Every call is recorded. What each call gets back is
// set per method, in turn: taken, refused, no reply in time (Fail), or held until release()
// lets it through (Hold: taken; HoldFail: no reply). Once a method's list runs out, it is taken.
// Replies arrive from the event loop, as the real port's do.

#include <QHash>
#include <QList>
#include <QObject>
#include <QString>
#include <QTimer>

#include <functional>

#include "BlockchainIntents.h"

class FakePort : public IntentsPort {
public:
    enum Reply { Take, Refuse, Fail, Hold, HoldFail };
    struct Call {
        QString method;   // request, result, cancel, respond
        QString first;    // intent, handle or dispatch
        QString second;   // params, receipt or data
        bool ok = false;  // respond's
        QString error;    // respond's
        int timeoutMs = 0;
    };

    bool isReady = true;
    QList<Call> calls;
    QHash<QString, QList<Reply>> replies;
    // What result() answers for a handle; pending when unset.
    QHash<QString, QString> results;
    // What a refused request() says.
    QString requestRefusal = QStringLiteral("unavailable");
    QList<std::function<void()>> held;
    int handles = 0;
    QObject ctx;

    bool ready() const override { return isReady; }

    void request(const QString &intent, const QString &paramsJson, int timeoutMs, Done done) override {
        calls.push_back({QStringLiteral("request"), intent, paramsJson, false, {}, timeoutMs});
        const QString handle = QStringLiteral("h%1").arg(++handles);
        reply(QStringLiteral("request"), std::move(done),
              QStringLiteral("{\"ok\":true,\"handle\":\"%1\",\"receipt\":\"r-%1\"}").arg(handle),
              QStringLiteral("{\"ok\":false,\"error\":\"%1\"}").arg(requestRefusal));
    }
    void result(const QString &handle, const QString &receipt, int timeoutMs, Done done) override {
        calls.push_back({QStringLiteral("result"), handle, receipt, false, {}, timeoutMs});
        reply(QStringLiteral("result"), std::move(done),
              results.value(handle, QStringLiteral("{\"ok\":true,\"state\":\"pending\"}")),
              QStringLiteral("{\"ok\":false,\"error\":\"unknown_handle\"}"));
    }
    void cancel(const QString &handle, const QString &receipt, int timeoutMs, Done done) override {
        calls.push_back({QStringLiteral("cancel"), handle, receipt, false, {}, timeoutMs});
        reply(QStringLiteral("cancel"), std::move(done), QStringLiteral("{\"ok\":true}"),
              QStringLiteral("{\"ok\":false}"));
    }
    void respond(const QString &dispatch, bool ok, const QString &dataJson, const QString &error, int timeoutMs,
                 Done done) override {
        calls.push_back({QStringLiteral("respond"), dispatch, dataJson, ok, error, timeoutMs});
        reply(QStringLiteral("respond"), std::move(done), QStringLiteral("{\"ok\":true}"),
              QStringLiteral("{\"ok\":false}"));
    }

    void release() {
        const auto h = held;
        held.clear();
        for (const auto &f : h) f();
    }

    QList<Call> of(const QString &method, const QString &first = QString()) const {
        QList<Call> out;
        for (const Call &c : calls)
            if (c.method == method && (first.isEmpty() || c.first == first)) out.push_back(c);
        return out;
    }

private:
    void reply(const QString &method, Done done, const QString &taken, const QString &refused) {
        QList<Reply> &list = replies[method];
        const Reply r = list.isEmpty() ? Take : list.takeFirst();
        const bool answered = r == Take || r == Refuse || r == Hold;
        const QString value = r == Refuse ? refused : answered ? taken : QString();
        auto fire = [this, done = std::move(done), answered, value] {
            QTimer::singleShot(0, &ctx, [done, answered, value] { done(answered, value); });
        };
        if (r == Hold || r == HoldFail) {
            held.push_back(fire);
            return;
        }
        fire();
    }
};
