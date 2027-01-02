#pragma once

#include <cstddef>
#include <cstdint>
#include <string>
#include <vector>

// The blockchain.receive_address requests intents_module delivered to the backend, and who
// answers them. One waits on screen for the person to pick an account; a newer one takes its
// place, and the one it replaces is answered `cancelled`, so a pick made for one request never
// answers the next. Plain C++, so tests/pick_book_test.cpp drives it alone.
class PickBook {
public:
    struct Answer {
        std::string dispatch;
        std::string error;  // cancelled; the backend sends a pick's answer itself
        std::string why;    // for the log
    };
    using Answers = std::vector<Answer>;

    // intents_module gives up on a delivery it handed over after this long (backstopMs).
    static constexpr std::int64_t kBrokerDeadlineMs = 10 * 60 * 1000;

    // A request from `requester`, at `now` in ms: it goes on screen.
    Answers take(const std::string &dispatch, const std::string &requester, std::int64_t now) {
        Answers out = dropShown("superseded");
        m_shown = {dispatch, requester, now};
        return out;
    }

    // The person picked an account for `dispatch`: true when it is the request on screen, which
    // then leaves it for the backend to answer. A pick for one no longer shown answers nothing.
    bool pick(const std::string &dispatch) {
        if (dispatch.empty() || dispatch != m_shown.dispatch) return false;
        m_shown = {};
        return true;
    }

    // The person closed the dialog showing `dispatch`. A request it no longer shows stays.
    Answers decline(const std::string &dispatch) {
        if (dispatch.empty() || dispatch != m_shown.dispatch) return {};
        return dropShown("declined");
    }

    // Drops the request on screen once intents_module has given up on it: unanswered, since the
    // broker no longer waits. True when one was dropped.
    bool expire(std::int64_t now, std::int64_t deadlineMs = kBrokerDeadlineMs) {
        if (m_shown.dispatch.empty() || now < m_shown.since + deadlineMs) return false;
        m_shown = {};
        return true;
    }

    // The app closes: the request on screen is answered `cancelled`, as nothing here will answer
    // it later.
    Answers closeAll() { return dropShown("the app closed"); }

    // intents_module started over: the request it delivered went with it, so it is dropped
    // unanswered. Returns how many.
    std::size_t forget() {
        const std::size_t n = m_shown.dispatch.empty() ? 0 : 1;
        m_shown = {};
        return n;
    }

    // The request on screen, "" when none waits.
    const std::string &shownDispatch() const { return m_shown.dispatch; }
    const std::string &shownRequester() const { return m_shown.requester; }
    // When the one on screen expires, in ms; 0 when none waits.
    std::int64_t shownDeadline(std::int64_t deadlineMs = kBrokerDeadlineMs) const {
        return m_shown.dispatch.empty() ? 0 : m_shown.since + deadlineMs;
    }

private:
    struct Request {
        std::string dispatch;
        std::string requester;
        std::int64_t since = 0;
    };

    Answers dropShown(const std::string &why) {
        if (m_shown.dispatch.empty()) return {};
        Answers out{{m_shown.dispatch, "cancelled", why}};
        m_shown = {};
        return out;
    }

    Request m_shown;
};
