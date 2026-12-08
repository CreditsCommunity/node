#pragma once

#include <cstdint>
#include <deque>
#include <map>
#include <mutex>
#include <set>
#include <string>
#include <vector>

// Round lag that does not go away. A node that keeps missing round packages sees messages of rounds
// ahead of its own ("detect round lag") and catches up by SYNC, round after round; after a network
// outage this went on for hours on a mainnet node behind a NAT until it was restarted (2026-11-24).
// Log, status file and the decision to rebuild the network sessions only: nothing here is sent,
// signed, hashed or validated.
//
// - an episode is a local round in which the node saw a message two or more rounds ahead. The round
//   in a packet header is the sender's word only, so episodes count only when something the sender
//   cannot forge confirms them, one of two signals:
//   - quorum: when the episode was seen, a quorum of distinct neighbours (at least 3, and more than
//     half of them) announced a last block at least two above the node's own, and the node was not
//     catching up from far behind (see catchingUp: during an initial sync every neighbour is ahead,
//     and a node far behind gets its blocks by SYNC whatever its network does);
//   - own chain: over the whole window the node's own chain says it does not follow the rounds (the
//     2026-11-27 incident: a quarter of the round packages arrived, the head was kept by SYNC of a
//     few blocks every few seconds and the neighbours' announcements were too stale for a quorum).
//     All of: the window is covered by samples, the chain advanced at least window/10 blocks (not a
//     network-wide stall), the node was never more than `nearHead` blocks behind its round (not a
//     catch-up from far behind: start-up, downtime, snapshot), more than half of the blocks stored
//     came by SYNC and the node started a round for fewer than half of them. Blocks are stored only
//     with their signatures checked, so they are the real chain. A round number in a header alone
//     confirms nothing. Forged round tables can matter: Node::getRoundTable sets the conveyer round
//     before it checks the signatures and keeps it when the check fails unless the node was at the
//     head, so a peer feeding a node already a few blocks behind a forged table some rounds ahead
//     every few rounds keeps it syncing (an existing weakness of the official code, a denial of
//     service on its own); with lag episodes that also fires this signal, and the extra cost is
//     bounded by the reset limits below (2 an hour, backoff to 4 h). The own-chain path still needs
//     `episodes` lag episodes, i.e. that the node hears later rounds' messages (stage messages of
//     confidants without a direct connection); a partial reception that loses those too stays
//     unconfirmed.
//   One peer, or a few, sending inflated rounds in headers never make the node lag here, let alone
//   reset its network;
// - the node lags while the last `window` seconds hold at least `episodes` episodes confirmed by a
//   quorum, or at least `episodes` episodes while the own-chain signal holds; the lag persists once it
//   has lagged for `persistAfter` seconds. The lines and the status file say which signal it was;
// - while it persists: a ROUND LAG warning that says what the node does about it, every `warnEvery`
//   seconds, and a network reset (connections and peer table rebuilt, as a restart would), the first
//   one at once, then after `resetEvery` seconds, doubling up to `resetMaxInterval`, and never more
//   than `resetsPerHour` in an hour; every reset is logged with its reason; ROUND LAG over when it stops;
// - round-lag.json next to the db folder (like fork-held.json): the Docker healthcheck reports the
//   container unhealthy while "persistent" is "true";
// - no reset while the node holds a fork (FORK HELD): its neighbours are ahead on the chain it refuses.
//
// Settings can be shortened in a private test network build only (CREDITS_TESTNET, environment
// variable CS_TEST_ROUNDLAG, see settingsFromTestEnv), so that CI sees a real reset in minutes.
namespace cs::roundlag {

inline constexpr const char* kStatusFile = "round-lag.json";

struct Settings {
    int64_t window = 600;        // seconds of episodes counted
    size_t episodes = 5;         // that many in the window: the node lags
    int64_t persistAfter = 600;  // lagging this long: the lag persists
    int64_t warnEvery = 300;     // the warning while it persists
    int64_t resetEvery = 900;    // after a reset, the next one at the earliest; doubles after each
    int64_t resetMaxInterval = 4 * 3600;  // the doubling stops there
    size_t resetsPerHour = 2;    // never more in the last hour
    uint64_t nearHead = 100;     // never further behind than this (blocks): the node follows the head
};

// whether the node is really behind, from what it can check itself: its own last block against
// the last blocks its neighbours announced (distinct peers)
// CREDITS_TESTNET builds: "window,episodes,persistAfter,warnEvery,resetEvery[,nearHead]" (seconds,
// nearHead in blocks) from CS_TEST_ROUNDLAG; otherwise, or when malformed, the defaults
Settings settingsFromText(const char* text);

bool quorumAhead(uint64_t ownLastSeq, const std::vector<uint64_t>& neighbourLastSeqs, size_t* ahead = nullptr);

// whether the node is catching up from far behind (start-up, downtime, an initial sync from block 0):
// its round is more than `nearHead` above its last block, or a quorum of distinct neighbours (at least
// 3, and more than half of them) announced a last block more than `nearHead` above its own. A lag
// episode seen then is not confirmed by the quorum: a network reset does not bring blocks faster
// than SYNC, and the node is not missing rounds of a chain it follows
bool catchingUp(uint64_t ownLastSeq, uint64_t ownRound, const std::vector<uint64_t>& neighbourLastSeqs, uint64_t nearHead);

struct Tick {
    bool reset = false;          // rebuild the network sessions now
    bool warning = false;        // `text` is a warning (else information)
    std::string text;            // a line to log, empty for none
    bool statusChanged = false;  // the status file is to be written again
};

class Monitor {
public:
    explicit Monitor(Settings settings = Settings{});
    void setSettings(const Settings& settings);
    Settings settings() const;

    // a message two or more rounds ahead seen at local round `round` from `sender` (any stable id of
    // the peer); confirmed: quorumAhead held at that moment. nowSeconds: a monotonic clock.
    // Returns true for the first message of that round (the one to log)
    bool onLag(int64_t nowSeconds, uint64_t round, const std::string& sender, bool confirmed);

    // every tick, before tick(): the node's own chain (own-chain signal). lastSeq: its last block;
    // round: its current round; synced: blocks stored by SYNC since the start; roundsStarted: rounds
    // it started (round tables taken) since the start
    void onChain(int64_t nowSeconds, uint64_t lastSeq, uint64_t round, uint64_t synced, uint64_t roundsStarted);

    // the own-chain signal over the window
    struct OwnChain {
        bool holds = false;
        bool covered = false;     // samples over the whole window
        uint64_t blocks = 0;      // the chain advanced by
        uint64_t synced = 0;      // of them stored by SYNC
        uint64_t rounds = 0;      // rounds started
        uint64_t maxBehind = 0;   // the most the node was behind its round
    };
    OwnChain ownChain(int64_t nowSeconds) const;

    // every few seconds: what to log and whether to reset the network sessions. resetAllowed false
    // (FORK HELD: the node refuses the chain its neighbours are on, so it "lags" by design): the lag is
    // reported, the status kept, but no reset is made or counted
    Tick tick(int64_t nowSeconds, bool resetAllowed = true);

    bool lagging() const;
    bool persistent() const;
    size_t resets() const;
    // confirmed episodes in the window (the ones that count)
    size_t episodesInWindow(int64_t nowSeconds) const;
    // every episode in the window, confirmed or not
    size_t seenInWindow(int64_t nowSeconds) const;

    // the status file's JSON text; wallUnix: the time now, nowSeconds: the monotonic clock
    std::string statusJson(int64_t wallUnix, int64_t nowSeconds) const;

private:
    void pruneLocked(int64_t nowSeconds) const;
    OwnChain ownChainLocked() const;
    // the episodes that count now and which signal confirmed them ("" when none)
    size_t countingLocked(const OwnChain& own, std::string* signal) const;
    std::string confirmationLocked(size_t count, const std::string& signal, const OwnChain& own) const;

    Settings settings_;
    mutable std::mutex mutex_;
    struct Episode {
        int64_t time = 0;
        std::set<std::string> senders;
        bool confirmed = false;
    };
    size_t confirmedLocked() const;
    mutable std::map<uint64_t, Episode> episodes_;  // by local round
    std::deque<int64_t> resetTimes_;                // the resets of the last hour
    struct ChainSample {
        int64_t time = 0;
        uint64_t lastSeq = 0;
        uint64_t round = 0;
        uint64_t synced = 0;
        uint64_t rounds = 0;
    };
    mutable std::deque<ChainSample> chain_;          // the window's samples, oldest first
    std::string signal_;                            // the signal of the current lag
    int64_t lagSince_ = 0;       // monotonic, 0: not lagging
    bool persistent_ = false;
    int64_t lastWarning_ = 0;
    int64_t lastReset_ = 0;
    size_t resets_ = 0;          // network resets in this persistent lag
    size_t totalResets_ = 0;     // since the start
};

}  // namespace cs::roundlag
