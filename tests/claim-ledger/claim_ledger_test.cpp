// ClaimLedger::perDay, which the mining plan's time estimate goes by: every claim of its
// kind, final or not, whatever the history on screen is filtered to, over the days covered.
#include "ClaimLedger.h"

#include <cstdio>

static int failures = 0;
static void expectEqual(const QString& actual, const char* expected, const char* what)
{
    if (actual == QLatin1String(expected))
        return;
    ++failures;
    std::printf("FAIL: %s: expected %s, got %s\n", what, expected, qPrintable(actual));
}

int main()
{
    using Kind = ClaimLedger::Kind;
    ClaimLedger ledger;
    const auto add = [&ledger](Kind kind, const char* id, const char* value, quint64 slot) {
        ClaimLedger::Record r;
        r.kind = kind;
        r.nullifier = QLatin1String(id);
        r.value = QLatin1String(value);
        r.slot = slot;
        ledger.add(r);
    };
    // Ten slots a day, a week at most.
    const auto perDay = [&ledger](quint64 now) { return ledger.perDay(Kind::Mining, now, 10, 7); };
    expectEqual(perDay(200), "0", "no claims");
    add(Kind::Staking, "01", "1000", 10); // another kind
    add(Kind::Mining, "02", "60", 200);
    expectEqual(perDay(205), "60", "half a day in: counted as a day, not scaled up");
    add(Kind::Mining, "03", "60", 225);   // not final at LIB 210
    expectEqual(perDay(230), "40", "three days in: over those three, pending included");
    expectEqual(ledger.confirmedTotal(Kind::Mining, 210), "60", "the confirmed total, for contrast");
    add(Kind::Mining, "04", "10", 280);
    expectEqual(perDay(290), "10", "past a week: the last seven days only");
    expectEqual(perDay(400), "0", "nothing for a week");
    if (failures == 0)
        std::puts("claim ledger: ok");
    return failures == 0 ? 0 : 1;
}
