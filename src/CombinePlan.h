#pragma once
// Planning for Combine (merging an account's largest notes so one transfer can carry more).
// Plain C++ with no Qt, so it is unit-tested on its own (tests/combine_plan_test.cpp).
//
// One transfer spends at most `maxInputs` notes (MAX_ZK_SIGNING_KEYS = 32), so the most one
// transfer can carry is the sum of the 32 largest notes, less a margin kept for the fee. A
// combine round sends that much from the account to itself: the 32 largest notes become one.
// The 31 places it frees fill with the next-largest notes, so with many small notes each
// round adds little. These functions simulate the rounds on the actual note list instead of
// extrapolating from one.

#include <algorithm>
#include <cstdint>
#include <functional>
#include <string>
#include <vector>

namespace combine_plan {

// What one transfer can carry now (limits[0]) and after each further combine round
// (limits[k]), simulated on `notes`. Never empty. The simulation ends once every note fits in
// one transfer (no more rounds help; complete), or after `maxRounds` (cut short: the last
// entry is then not what every note merged can carry). `expectedFee` is what a round's
// transfer pays: the rest of the fee margin comes back as a change note.
struct Plan {
    std::vector<std::uint64_t> limits;
    bool complete = true;
    // The notes' total less the fee margin. No number of rounds makes one transfer carry
    // more, so above it an amount can't fit even when the plan is cut short.
    std::uint64_t ceiling = 0;
};

inline Plan limitsByRound(std::vector<std::uint64_t> notes, std::uint64_t feeMargin,
                          std::uint64_t expectedFee, int maxInputs = 32, int maxRounds = 200)
{
    std::sort(notes.begin(), notes.end(), std::greater<std::uint64_t>());
    Plan plan;
    std::uint64_t total = 0;
    for (const std::uint64_t note : notes)
        total += note;
    plan.ceiling = total > feeMargin ? total - feeMargin : 0;
    for (int round = 0;; ++round) {
        const std::size_t take = std::min<std::size_t>(notes.size(), std::size_t(maxInputs));
        std::uint64_t top = 0;
        for (std::size_t i = 0; i < take; ++i)
            top += notes[i];
        const std::uint64_t limit = top > feeMargin ? top - feeMargin : 0;
        plan.limits.push_back(limit);
        if (notes.size() <= std::size_t(maxInputs))
            break;
        if (round >= maxRounds) {
            plan.complete = false;
            break;
        }
        // The round's transfer: the `take` largest notes in; out, one note of `limit` and the
        // change, the fee margin less the fee (about 990,000 base units a round).
        notes.erase(notes.begin(), notes.begin() + std::ptrdiff_t(take));
        const std::uint64_t change = top - limit > expectedFee ? top - limit - expectedFee : 0;
        for (const std::uint64_t out : {limit, change})
            if (out > 0)
                notes.insert(std::upper_bound(notes.begin(), notes.end(), out, std::greater<std::uint64_t>()),
                             out);
    }
    return plan;
}

// roundsToFit when the amount doesn't fit in any round of the plan.
inline constexpr int kCantFit = -1;    // not even with every note merged
inline constexpr int kBeyondPlan = -2; // more rounds than the plan simulated (cut short)

// Rounds needed before one transfer can carry `amount`: 0 if it already can, else
// kCantFit or kBeyondPlan (cut short, and not above the ceiling).
inline int roundsToFit(const Plan& plan, std::uint64_t amount)
{
    for (std::size_t k = 0; k < plan.limits.size(); ++k)
        if (plan.limits[k] >= amount)
            return int(k);
    return !plan.complete && amount <= plan.ceiling ? kBeyondPlan : kCantFit;
}

// "Combine until it fits": what to do when a round has ended.
struct Decision {
    bool next = false;   // start another round
    std::string outcome; // when not: fits | cancelled | error | timeout | cantfit
};

// roundsLeft is roundsToFit on the notes as they are now: kBeyondPlan carries on, since each
// round re-plans and the plan completes once few enough rounds are left.
inline Decision afterRound(const std::string& roundResult, bool cancelRequested,
                           std::uint64_t limitNow, std::uint64_t target, int roundsLeft)
{
    if (roundResult != "combined")
        return {false, roundResult == "timeout" ? "timeout" : "error"}; // stop, never carry on blind
    if (limitNow >= target)
        return {false, "fits"};
    if (roundsLeft == kCantFit)
        return {false, "cantfit"};
    if (cancelRequested)
        return {false, "cancelled"};
    return {true, {}};
}

} // namespace combine_plan
