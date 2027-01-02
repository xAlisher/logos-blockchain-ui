// Unit tests for src/CombinePlan.h. Run: tests/run-unit.sh
#include "CombinePlan.h"

#include <cstdio>
#include <cstdlib>
#include <string>
#include <utility>
#include <vector>

using namespace combine_plan;

static int failures = 0;
#define CHECK(cond)                                                              \
    do {                                                                         \
        if (!(cond)) {                                                           \
            std::fprintf(stderr, "FAIL %s:%d: %s\n", __FILE__, __LINE__, #cond); \
            ++failures;                                                          \
        }                                                                        \
    } while (0)

int main()
{
    const std::uint64_t fee = 1000000;

    // Few notes: everything already fits; no rounds.
    {
        const std::vector<std::uint64_t> notes{500000000, 300000000};
        const auto plan = limitsByRound(notes, fee, 0);
        const auto& limits = plan.limits;
        CHECK(limits.size() == 1);
        CHECK(limits[0] == 800000000 - fee);
        CHECK(roundsToFit(plan, 700000000) == 0);
        CHECK(roundsToFit(plan, 900000000) == kCantFit); // more than the whole balance: can't fit
    }

    // 100 equal notes of 1000: limit grows by the next notes each round, exact count.
    {
        const std::vector<std::uint64_t> notes(100, 1000);
        const auto plan = limitsByRound(notes, 0, 0);
        const auto& limits = plan.limits;
        // round 0: 32 notes = 32000. After round 1: one 32000 + 31 x 1000 = 63000, 69 notes left.
        CHECK(limits[0] == 32000);
        CHECK(limits[1] == 63000);
        CHECK(limits[2] == 94000);
        // Round 3 leaves 7 notes (one 94000 + 6 x 1000): all fit, 100000 in one transfer.
        CHECK(limits.back() == 100000);
        CHECK(limits.size() == 4);
        CHECK(roundsToFit(plan, 32000) == 0);
        CHECK(roundsToFit(plan, 60000) == 1);
        CHECK(roundsToFit(plan, 95000) == 3);
        CHECK(roundsToFit(plan, 100001) == kCantFit); // can't fit even with every note merged
    }

    // The fee margin comes off each round's limit and the merged note carries it forward.
    {
        const std::vector<std::uint64_t> notes(64, 1000);
        const auto plan = limitsByRound(notes, 100, 0);
        const auto& limits = plan.limits;
        CHECK(limits[0] == 32000 - 100);
        CHECK(limits[1] == (31900 + 31 * 1000) - 100);
    }

    // The fee margin less the fee comes back as change, and the plan carries it: with every
    // note merged, one transfer carries the whole balance less each round's fee and the
    // margin. Without the change, the last entry undershot by ~990,000 per round.
    {
        const std::uint64_t margin = 1000000, roundFee = 10000;
        for (const auto& [count, value] : {std::pair<std::size_t, std::uint64_t>{950, 200000000},
                                           std::pair<std::size_t, std::uint64_t>{1000, 200000}}) {
            const std::vector<std::uint64_t> notes(count, value);
            const auto plan = limitsByRound(notes, margin, roundFee);
            const auto& limits = plan.limits;
            const std::uint64_t rounds = limits.size() - 1;
            CHECK(limits.back() == count * value - rounds * roundFee - margin);
        }
        // A round's change note is the margin less the fee; the next round can spend it.
        const auto plan = limitsByRound(std::vector<std::uint64_t>(64, 1000000), 100000, 10000);
        const auto& limits = plan.limits;
        CHECK(limits[1] == (32000000 - 100000) + 31 * 1000000 - 100000);
        CHECK(limits.back() == 64000000 - (limits.size() - 1) * 10000 - 100000);
    }

    // Cut short at maxRounds: the last entry isn't every note merged, so an amount above it
    // needs more rounds (kBeyondPlan), not "can't fit". 7000 notes of 0.002 hold 14; after 200
    // rounds one transfer carries ~12.26.
    {
        const auto plan = limitsByRound(std::vector<std::uint64_t>(7000, 2000000), 1000000, 10000);
        CHECK(!plan.complete);
        CHECK(plan.limits.size() == 201);
        CHECK(plan.limits.back() < 13000000000ULL);
        CHECK(roundsToFit(plan, 13000000000ULL) == kBeyondPlan);
        CHECK(roundsToFit(plan, plan.limits[5]) == 5);
        // Above the notes' total less the margin no number of rounds helps: can't fit, even
        // cut short. 20 entered on an account holding 14 used to start the loop, which ran
        // 33 rounds before its plan completed and it stopped as cantfit.
        CHECK(plan.ceiling == 14000000000ULL - 1000000);
        CHECK(roundsToFit(plan, 20000000000ULL) == kCantFit);
        CHECK(roundsToFit(plan, plan.ceiling + 1) == kCantFit);
        CHECK(roundsToFit(plan, plan.ceiling) == kBeyondPlan);
        CHECK(afterRound("combined", false, plan.limits[0], 20000000000ULL,
                         roundsToFit(plan, 20000000000ULL)).outcome == "cantfit");
        // A complete plan says can't fit only above everything merged.
        const auto done = limitsByRound(std::vector<std::uint64_t>(100, 1000), 0, 0);
        CHECK(done.complete);
        CHECK(roundsToFit(done, 100000) == 3);
        CHECK(roundsToFit(done, 100001) == kCantFit);
        // Nothing read: no plan, and it fails closed as can't fit.
        CHECK(roundsToFit(Plan{}, 1) == kCantFit);
    }

    // Unsorted input gives the same plan as sorted.
    {
        std::vector<std::uint64_t> a{5, 900, 3, 40000, 7, 12};
        std::vector<std::uint64_t> b{40000, 900, 12, 7, 5, 3};
        CHECK(limitsByRound(a, 0, 0, 2).limits == limitsByRound(b, 0, 0, 2).limits);
    }

    // The loop: a round error or timeout stops it, whatever else holds.
    CHECK(!afterRound("error", false, 0, 10, 3).next);
    CHECK(afterRound("error", false, 0, 10, 3).outcome == "error");
    CHECK(afterRound("timeout", false, 0, 10, 3).outcome == "timeout");
    // Fits: stops with fits, even if cancel was asked meanwhile.
    CHECK(afterRound("combined", true, 10, 10, 0).outcome == "fits");
    // Cancel between rounds stops it.
    CHECK(!afterRound("combined", true, 5, 10, 2).next);
    CHECK(afterRound("combined", true, 5, 10, 2).outcome == "cancelled");
    // Can't fit any more: stops and says so.
    CHECK(afterRound("combined", false, 5, 10, kCantFit).outcome == "cantfit");
    // More rounds than the plan simulated: carries on (each round re-plans), never cantfit.
    CHECK(afterRound("combined", false, 5, 10, kBeyondPlan).next);
    CHECK(afterRound("combined", true, 5, 10, kBeyondPlan).outcome == "cancelled");
    CHECK(afterRound("timeout", false, 5, 10, kBeyondPlan).outcome == "timeout");
    // Otherwise it carries on.
    CHECK(afterRound("combined", false, 5, 10, 2).next);

    if (failures) {
        std::fprintf(stderr, "%d failure(s)\n", failures);
        return EXIT_FAILURE;
    }
    std::puts("combine_plan: all tests passed");
    return EXIT_SUCCESS;
}
