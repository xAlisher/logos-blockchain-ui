// The blockchain.receive_address requests the backend holds (src/PickBook.h), without Qt or
// Basecamp. Built and run by `nix build .#checks.<system>.intent-units`.
#include "PickBook.h"

#include <cstdio>
#include <string>

static int failures = 0;
#define EXPECT(cond)                                                              \
    do {                                                                          \
        if (!(cond)) {                                                            \
            std::fprintf(stderr, "FAIL %s:%d: %s\n", __FILE__, __LINE__, #cond); \
            ++failures;                                                           \
        }                                                                         \
    } while (0)

using A = PickBook::Answers;

static bool cancelled(const A &a, const std::string &dispatch) {
    return a.size() == 1 && a[0].dispatch == dispatch && a[0].error == "cancelled";
}

// A newer request takes the screen; the one it replaces hears `cancelled`, and a pick made for it
// afterwards answers nothing.
static void a_newer_request_replaces_the_one_on_screen() {
    PickBook b;
    EXPECT(b.take("a", "lez_wallet_ui", 0).empty());
    EXPECT(b.shownDispatch() == "a" && b.shownRequester() == "lez_wallet_ui");
    EXPECT(cancelled(b.take("b", "other_app", 1), "a"));
    EXPECT(b.shownDispatch() == "b" && b.shownRequester() == "other_app");
    EXPECT(!b.pick("a"));
    EXPECT(b.shownDispatch() == "b");
    EXPECT(b.pick("b"));
    EXPECT(b.shownDispatch().empty());
    EXPECT(!b.pick("b"));  // answered once
}

// Closing the dialog declines only the request it shows.
static void a_decline_answers_only_its_own_request() {
    PickBook b;
    b.take("a", "x", 0);
    EXPECT(b.decline("other").empty());
    EXPECT(b.decline("").empty());
    EXPECT(b.shownDispatch() == "a");
    EXPECT(cancelled(b.decline("a"), "a"));
    EXPECT(b.shownDispatch().empty());
    EXPECT(b.decline("a").empty());
}

// At intents_module's deadline the request is dropped unanswered; not a moment before.
static void the_deadline_drops_it_unanswered() {
    PickBook b;
    EXPECT(b.shownDeadline() == 0);
    EXPECT(!b.expire(1000));
    b.take("a", "x", 100);
    EXPECT(b.shownDeadline() == 100 + PickBook::kBrokerDeadlineMs);
    EXPECT(!b.expire(100 + PickBook::kBrokerDeadlineMs - 1));
    EXPECT(b.shownDispatch() == "a");
    EXPECT(b.expire(100 + PickBook::kBrokerDeadlineMs));
    EXPECT(b.shownDispatch().empty());
    EXPECT(!b.pick("a"));
}

// The close answers what waits `cancelled`; a restart of intents_module drops it unanswered.
static void close_and_restart() {
    PickBook b;
    EXPECT(b.closeAll().empty());
    b.take("a", "x", 0);
    EXPECT(cancelled(b.closeAll(), "a"));
    EXPECT(b.shownDispatch().empty());
    b.take("b", "x", 0);
    EXPECT(b.forget() == 1);
    EXPECT(b.forget() == 0);
    EXPECT(b.closeAll().empty());
}

int main() {
    a_newer_request_replaces_the_one_on_screen();
    a_decline_answers_only_its_own_request();
    the_deadline_drops_it_unanswered();
    close_and_restart();
    if (failures) {
        std::fprintf(stderr, "%d failure(s)\n", failures);
        return 1;
    }
    std::puts("pick_book_test: all passed");
    return 0;
}
