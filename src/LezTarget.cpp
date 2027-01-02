#include "LezTarget.h"

#include <QJsonObject>

#include <algorithm>

namespace lez {

QByteArray decodeBase58(const QString &input, bool *ok)
{
    static const QByteArray kAlphabet =
        "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz";

    const QByteArray s = input.trimmed().toLatin1();
    QByteArray bytes;  // little-endian while building, reversed at the end
    bytes.append('\0');

    for (const char c : s) {
        const int value = kAlphabet.indexOf(c);
        if (value < 0) {
            if (ok) *ok = false;
            return {};
        }
        int carry = value;
        for (int j = 0; j < bytes.size(); ++j) {
            carry += static_cast<unsigned char>(bytes[j]) * 58;
            bytes[j] = static_cast<char>(carry & 0xff);
            carry >>= 8;
        }
        while (carry > 0) {
            bytes.append(static_cast<char>(carry & 0xff));
            carry >>= 8;
        }
    }

    // Each leading '1' maps to a leading zero byte.
    for (int i = 0; i < s.size() && s[i] == '1'; ++i)
        bytes.append('\0');

    std::reverse(bytes.begin(), bytes.end());
    if (ok) *ok = true;
    return bytes;
}

bool isDepositMetadata(const QByteArray &bytes)
{
    if (bytes.size() == 35)
        return bytes.startsWith(QByteArray::fromHex("010000"));
    if (bytes.size() == 66)
        return bytes.startsWith(QByteArray::fromHex("0101"));
    return false;
}

bool isDepositCode(const QString &code)
{
    if (code.trimmed().isEmpty())
        return false;
    bool ok = false;
    const QByteArray bytes = decodeBase58(code, &ok);
    return ok && isDepositMetadata(bytes);
}

QVariantMap Target::toMap(const QString &source) const
{
    return {{QStringLiteral("accountId"), accountId},
            {QStringLiteral("accountIdHex"), accountIdHex},
            {QStringLiteral("label"), label},
            {QStringLiteral("depositCode"), depositCode},
            {QStringLiteral("source"), source}};
}

namespace {
// A field as text: a string as it is, nothing (absent, null, false, 0, "") as "", anything else
// as a value no channel or code matches.
QString text(const QJsonValue &v)
{
    if (v.isString())
        return v.toString();
    if (v.isUndefined() || v.isNull() || (v.isBool() && !v.toBool()) || (v.isDouble() && v.toDouble() == 0))
        return QString();
    return QStringLiteral("\x01");
}
}  // namespace

Target checkTarget(const QJsonValue &data, const QString &channel)
{
    Target t;
    if (!data.isObject()) {
        t.refusal = QStringLiteral("not_an_account");
        return t;
    }
    const QJsonObject o = data.toObject();
    const QString named = text(o.value(QStringLiteral("channel_id"))).toLower();
    if (!named.isEmpty() && named != channel.toLower()) {
        t.refusal = QStringLiteral("unknown_channel");
        return t;
    }
    const QString code = text(o.value(QStringLiteral("deposit_code"))).trimmed();
    if (!isDepositCode(code)) {
        t.refusal = QStringLiteral("bad_deposit_code");
        return t;
    }
    t.accountId = o.value(QStringLiteral("account_id")).toString();
    t.accountIdHex = o.value(QStringLiteral("account_id_hex")).toString().toLower();
    t.label = o.value(QStringLiteral("label")).toString();
    t.depositCode = code;
    return t;
}

}  // namespace lez
