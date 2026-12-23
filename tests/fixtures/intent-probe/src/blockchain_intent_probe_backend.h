#pragma once

#include "rep_blockchain_intent_probe_source.h"
#include "logos_module_context.h"

#include <QString>

// Asks intents_module for one intent at a time, as itself, and publishes the outcome; answers
// lez.choose_deposit_account as the test says.
class BlockchainIntentProbeBackend : public BlockchainIntentProbeSimpleSource,
                                     public LogosModuleContext
{
public:
    void ask(QString intent, QString paramsJson) override;
    void answerWith(QString error, QString dataJson) override;

    // intents_module's delivery of lez.choose_deposit_account, through the generated glue.
    QString deliver(const QString& dispatch, const QString& intent, const QString& paramsJson,
                    const QString& requester);

protected:
    void onContextReady() override;

private:
    void fetchResult(const QString& handle);

    QString m_handle;
    QString m_receipt;
    QString m_answer;
    QString m_answerData = QStringLiteral("{}");
    int m_delivered = 0;
};
