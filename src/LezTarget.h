#pragma once

#include <QByteArray>
#include <QJsonValue>
#include <QString>
#include <QVariantMap>

// A LEZ account another app names for a deposit: the answer to lez.choose_deposit_account and
// the params of blockchain.bridge, one shape both ways:
//   { account_id, account_id_hex, key_commitment_hex, deposit_code, channel_id?, sequencer?, label? }
// Only the deposit code decides where the tokens go. The channel is never taken from it: a
// deposit goes into this build's LEZ channel (lez_channel_id), and one naming another is refused.
namespace lez {

// Base58 (Bitcoin alphabet) to bytes; *ok false, and nothing, on a character outside it.
QByteArray decodeBase58(const QString &input, bool *ok);

// What LEZ v0.4.1's bridge accepts as a deposit's metadata (borsh DepositMetadata): a public
// account by key commitment, 01 00 00 + 32 bytes, or a PDA, 01 01 + program + seed. Anything
// else is credited to nobody, so it is refused before it is sent.
bool isDepositMetadata(const QByteArray &bytes);

// A deposit code: the base58 of such metadata.
bool isDepositCode(const QString &code);

struct Target {
    // Empty when the account is taken; else why not: not_an_account, unknown_channel,
    // bad_deposit_code.
    QString refusal;
    QString accountId;
    QString accountIdHex;
    QString label;
    QString depositCode;

    // What the view shows: { accountId, accountIdHex, label, depositCode, source }.
    QVariantMap toMap(const QString &source) const;
};

// Checks what an app gave against this build's channel (lowercase hex, "" when it has none).
Target checkTarget(const QJsonValue &data, const QString &channel);

}  // namespace lez
