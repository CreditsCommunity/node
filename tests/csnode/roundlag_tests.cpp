#include <gtest/gtest.h>

#include <csnode/roundlag.hpp>

#include <algorithm>
#include <string>
#include <vector>

using cs::roundlag::Monitor;
using cs::roundlag::Settings;

namespace {
// one confirmed lag episode a minute from `from`, at rounds from `round`, ticking every 5 s;
// returns the resets
size_t lagFor(Monitor& m, int64_t from, int64_t seconds, uint64_t round, std::vector<std::string>* lines = nullptr,
              bool confirmed = true) {
    size_t resets = 0;
    for (int64_t t = from; t < from + seconds; t += 5) {
        if ((t - from) % 60 == 0) {
            m.onLag(t, round++, "peer-a", confirmed);
        }
        const auto tick = m.tick(t);
        if (tick.reset) {
            ++resets;
        }
        if (lines != nullptr && !tick.text.empty()) {
            lines->push_back(tick.text);
        }
    }
    return resets;
}
}  // namespace

TEST(RoundLag, QuorumAhead) {
    size_t ahead = 0;
    // 16 neighbours, 9 two blocks ahead of 100: a majority, at least 3
    std::vector<uint64_t> seqs(16, 100);
    for (size_t i = 0; i < 9; ++i) {
        seqs[i] = 102;
    }
    EXPECT_TRUE(cs::roundlag::quorumAhead(100, seqs, &ahead));
    EXPECT_EQ(ahead, 9u);
    // one block ahead is the normal state of a node during a round
    EXPECT_FALSE(cs::roundlag::quorumAhead(101, seqs));
    // half is not a majority
    seqs[8] = 100;
    EXPECT_FALSE(cs::roundlag::quorumAhead(100, seqs, &ahead));
    EXPECT_EQ(ahead, 8u);
    // two neighbours are never a quorum, even all of them
    EXPECT_FALSE(cs::roundlag::quorumAhead(100, {500, 500}));
    EXPECT_TRUE(cs::roundlag::quorumAhead(100, {500, 500, 500}));
    EXPECT_FALSE(cs::roundlag::quorumAhead(100, {}));
}

TEST(RoundLag, CatchingUpFromFarBehind) {
    // an initial sync: the node at block 1,000,000, its round and its neighbours at 189,000,000
    std::vector<uint64_t> seqs(16, 189000000);
    EXPECT_TRUE(cs::roundlag::catchingUp(1000000, 189000000, seqs, 100));
    // its round alone says so, whatever the neighbours announced
    EXPECT_TRUE(cs::roundlag::catchingUp(1000000, 189000000, {}, 100));
    // the neighbours alone say so (a node whose round is still stale), a quorum of them
    EXPECT_TRUE(cs::roundlag::catchingUp(1000000, 1000001, seqs, 100));
    EXPECT_FALSE(cs::roundlag::catchingUp(1000000, 1000001, {189000000, 189000000}, 100));
    // a node that lags a few rounds at the head (2026-11-24: 2-10 rounds) is not catching up
    std::vector<uint64_t> near(16, 1000010);
    EXPECT_FALSE(cs::roundlag::catchingUp(1000000, 1000011, near, 100));
    EXPECT_TRUE(cs::roundlag::quorumAhead(1000000, near));
    // the limit: nearHead blocks behind is near, one more is far
    EXPECT_FALSE(cs::roundlag::catchingUp(1000000, 1000100, std::vector<uint64_t>(16, 1000100), 100));
    EXPECT_TRUE(cs::roundlag::catchingUp(1000000, 1000101, {}, 100));
    EXPECT_TRUE(cs::roundlag::catchingUp(1000000, 1000000, std::vector<uint64_t>(16, 1000101), 100));
    // a node ahead of its round or of its neighbours is not behind
    EXPECT_FALSE(cs::roundlag::catchingUp(1000000, 999000, std::vector<uint64_t>(16, 999000), 100));
}

TEST(RoundLag, SettingsAreReadBack) {
    Settings s;
    s.nearHead = 42;
    Monitor m(s);
    EXPECT_EQ(m.settings().nearHead, 42u);
    s.nearHead = 7;
    m.setSettings(s);
    EXPECT_EQ(m.settings().nearHead, 7u);
}

TEST(RoundLag, OneEpisodePerLocalRound) {
    Monitor m;
    EXPECT_TRUE(m.onLag(1000, 50, "a", true));
    EXPECT_FALSE(m.onLag(1000, 50, "b", true));
    EXPECT_FALSE(m.onLag(1001, 50, "a", false));
    EXPECT_TRUE(m.onLag(1002, 51, "a", true));
    EXPECT_EQ(m.episodesInWindow(1002), 2u);
}

TEST(RoundLag, UnconfirmedEpisodesDoNotCount) {
    Monitor m;
    m.onLag(1000, 50, "a", false);
    m.onLag(1001, 51, "a", false);
    EXPECT_EQ(m.episodesInWindow(1001), 0u);
    EXPECT_EQ(m.seenInWindow(1001), 2u);
    // confirmed later in the same round (a quorum ahead by then): it counts
    m.onLag(1002, 51, "b", true);
    EXPECT_EQ(m.episodesInWindow(1002), 1u);
}

TEST(RoundLag, InflatedRoundsFromOnePeerNeverReset) {
    // one peer sends messages with high round numbers in every round, for hours; the neighbours do
    // not announce blocks ahead of ours (no quorum): no lag, no warning, no reset
    Monitor m;
    std::vector<std::string> lines;
    uint64_t round = 1000;
    size_t resets = 0;
    for (int64_t t = 1000; t < 1000 + 6 * 3600; t += 1) {
        m.onLag(t, round++, "attacker", false);
        if (t % 5 == 0) {
            const auto tick = m.tick(t);
            resets += tick.reset ? 1 : 0;
            if (!tick.text.empty()) {
                lines.push_back(tick.text);
            }
        }
    }
    EXPECT_EQ(resets, 0u);
    EXPECT_FALSE(m.lagging());
    EXPECT_FALSE(m.persistent());
    EXPECT_TRUE(lines.empty());
    EXPECT_NE(m.statusJson(1764000000, 1000 + 6 * 3600).find("\"persistent\": \"false\""), std::string::npos);
}

TEST(RoundLag, EpisodesLeaveTheWindow) {
    Monitor m;
    for (uint64_t r = 0; r < 4; ++r) {
        m.onLag(1000 + static_cast<int64_t>(r), 100 + r, "a", true);
    }
    EXPECT_EQ(m.episodesInWindow(1100), 4u);
    EXPECT_EQ(m.episodesInWindow(1700), 0u);
}

TEST(RoundLag, AFewLagsAreNotALag) {
    // a healthy mainnet node sees ~20 episodes a day: never a lag
    Monitor m;
    std::vector<std::string> lines;
    for (int64_t t = 0; t < 86400; t += 5) {
        if (t % 4320 == 0) {
            m.onLag(1000 + t, static_cast<uint64_t>(t), "a", true);
        }
        const auto tick = m.tick(1000 + t);
        EXPECT_FALSE(tick.reset);
        if (!tick.text.empty()) {
            lines.push_back(tick.text);
        }
    }
    EXPECT_FALSE(m.lagging());
    EXPECT_TRUE(lines.empty());
}

TEST(RoundLag, PersistentLagWarnsAndResets) {
    // the incident: an episode every minute or so for hours
    Monitor m;
    std::vector<std::string> lines;
    // 5 episodes needed in the window: lagging from the 5th minute, persistent 10 min later
    EXPECT_EQ(lagFor(m, 1000, 14 * 60, 10, &lines), 0u);
    EXPECT_TRUE(m.lagging());
    EXPECT_FALSE(m.persistent());
    EXPECT_TRUE(lines.empty());

    lines.clear();
    EXPECT_EQ(lagFor(m, 1000 + 14 * 60, 2 * 60, 30, &lines), 1u);
    EXPECT_TRUE(m.persistent());
    ASSERT_EQ(lines.size(), 1u);
    EXPECT_NE(lines[0].find("ROUND LAG:"), std::string::npos);
    EXPECT_NE(lines[0].find("rebuilding the network sessions"), std::string::npos);
    EXPECT_NE(lines[0].find("reason:"), std::string::npos);

    // still lagging: a warning every 5 min, the next reset 15 min after the first
    lines.clear();
    EXPECT_EQ(lagFor(m, 1000 + 16 * 60, 14 * 60, 50, &lines), 1u);
    EXPECT_EQ(m.resets(), 2u);
    EXPECT_GE(lines.size(), 3u);
    bool sawNotYet = false;
    for (const auto& l : lines) {
        sawNotYet = sawNotYet || l.find("were rebuilt") != std::string::npos;
    }
    EXPECT_TRUE(sawNotYet);
}

TEST(RoundLag, ResetsBackOffAndAreCapped) {
    // a lag that never ends: resets at once, then 15 min later, the third held back to 60 min after the
    // first (never more than 2 in an hour, its own interval was 30 min), then +60, +120, +240 and every
    // 240 min (resetMaxInterval)
    Monitor m;
    std::vector<int64_t> at;
    uint64_t round = 10;
    for (int64_t t = 1000; t < 1000 + 12 * 3600; t += 5) {
        if ((t - 1000) % 60 == 0) {
            m.onLag(t, round++, "peer-a", true);
        }
        if (m.tick(t).reset) {
            at.push_back(t);
        }
    }
    ASSERT_GE(at.size(), 6u);
    EXPECT_EQ(at[1] - at[0], 900);
    EXPECT_EQ(at[2] - at[0], 3600);
    EXPECT_EQ(at[3] - at[2], 3600);
    EXPECT_EQ(at[4] - at[3], 7200);
    EXPECT_EQ(at[5] - at[4], 14400);
    for (size_t i = 0; i + 2 < at.size(); ++i) {
        EXPECT_GE(at[i + 2] - at[i], 3600) << "more than 2 resets in an hour";
    }
    EXPECT_LE(at.size(), 8u);
}

TEST(RoundLag, ResetCapPerHourWithShortSettings) {
    Settings s;
    s.episodes = 1;
    s.persistAfter = 0;
    s.resetEvery = 60;
    s.resetMaxInterval = 60;
    s.resetsPerHour = 2;
    Monitor m(s);
    size_t resets = 0;
    uint64_t round = 1;
    for (int64_t t = 1000; t < 1000 + 3600; t += 5) {
        m.onLag(t, round++, "a", true);
        resets += m.tick(t).reset ? 1 : 0;
    }
    EXPECT_EQ(resets, 2u);
}

TEST(RoundLag, LagOverIsReported) {
    Monitor m;
    lagFor(m, 1000, 20 * 60, 10);
    ASSERT_TRUE(m.persistent());
    // no episode for 10 min: the window empties
    std::vector<std::string> lines;
    for (int64_t t = 1000 + 20 * 60; t < 1000 + 31 * 60; t += 5) {
        const auto tick = m.tick(t);
        EXPECT_FALSE(tick.reset);
        if (!tick.text.empty()) {
            lines.push_back(tick.text);
        }
    }
    EXPECT_FALSE(m.lagging());
    EXPECT_FALSE(m.persistent());
    // the episodes still in the window may bring one more warning first; then one line that it is over
    ASSERT_FALSE(lines.empty());
    EXPECT_NE(lines.back().find("ROUND LAG over"), std::string::npos);
    size_t over = 0;
    for (const auto& l : lines) {
        over += l.find("ROUND LAG over") != std::string::npos ? 1 : 0;
    }
    EXPECT_EQ(over, 1u);
    EXPECT_EQ(m.resets(), 0u);
}

TEST(RoundLag, StatusJson) {
    Monitor m;
    auto json = m.statusJson(1764000000, 1000);
    EXPECT_NE(json.find("\"lagging\": \"false\""), std::string::npos);
    EXPECT_NE(json.find("\"persistent\": \"false\""), std::string::npos);
    EXPECT_EQ(json.find("\"since\""), std::string::npos);

    lagFor(m, 1000, 16 * 60, 10);
    json = m.statusJson(1764000000, 1000 + 16 * 60);
    EXPECT_NE(json.find("\"persistent\": \"true\""), std::string::npos);
    EXPECT_NE(json.find("\"since\": \""), std::string::npos);
    EXPECT_NE(json.find(" UTC\""), std::string::npos);
    EXPECT_NE(json.find("\"resets\": \"1\""), std::string::npos);
    EXPECT_NE(json.find("\"window_minutes\": \"10\""), std::string::npos);
}

TEST(RoundLag, Settings) {
    Settings s;
    s.episodes = 2;
    s.persistAfter = 60;
    s.window = 120;
    Monitor m(s);
    m.onLag(1000, 1, "a", true);
    m.onLag(1001, 2, "a", true);
    EXPECT_FALSE(m.tick(1001).reset);
    EXPECT_TRUE(m.lagging());
    m.onLag(1050, 3, "a", true);
    const auto tick = m.tick(1062);
    EXPECT_TRUE(tick.reset);
    EXPECT_TRUE(m.persistent());
}

TEST(RoundLag, NoResetWhileForkHeld) {
    // FORK HELD: the neighbours are ahead on the chain the node refuses; hours of confirmed lag give
    // warnings that say so, never a reset, and nothing counted towards the backoff or the hourly cap
    Monitor m;
    std::vector<std::string> lines;
    size_t resets = 0;
    uint64_t round = 10;
    for (int64_t t = 1000; t < 1000 + 3 * 3600; t += 5) {
        if ((t - 1000) % 60 == 0) {
            m.onLag(t, round++, "peer-a", true);
        }
        const auto tick = m.tick(t, false);
        resets += tick.reset ? 1 : 0;
        if (!tick.text.empty()) {
            lines.push_back(tick.text);
        }
    }
    EXPECT_EQ(resets, 0u);
    EXPECT_EQ(m.resets(), 0u);
    EXPECT_TRUE(m.persistent());
    ASSERT_FALSE(lines.empty());
    for (const auto& l : lines) {
        EXPECT_NE(l.find("FORK HELD"), std::string::npos) << l;
        EXPECT_EQ(l.find("rebuilding"), std::string::npos) << l;
    }
    // the fork resolved, the lag goes on: the first reset at once
    const auto tick = m.tick(1000 + 3 * 3600, true);
    EXPECT_TRUE(tick.reset);
}

TEST(RoundLag, TestSettingsFromText) {
    const auto s = cs::roundlag::settingsFromText("60,3,30,20,45");
    EXPECT_EQ(s.window, 60);
    EXPECT_EQ(s.episodes, 3u);
    EXPECT_EQ(s.persistAfter, 30);
    EXPECT_EQ(s.warnEvery, 20);
    EXPECT_EQ(s.resetEvery, 45);
    const Settings defaults;
    EXPECT_EQ(s.nearHead, defaults.nearHead);
    EXPECT_EQ(cs::roundlag::settingsFromText("60,3,30,20,45,30").nearHead, 30u);
    EXPECT_EQ(cs::roundlag::settingsFromText("60,3,30,20,45,0").nearHead, defaults.nearHead);
    for (const char* bad : {"", "60,3,30", "60,0,30,20,45", "a,b,c,d,e", "-1,3,30,20,45"}) {
        const auto d = cs::roundlag::settingsFromText(bad);
        EXPECT_EQ(d.window, defaults.window) << bad;
        EXPECT_EQ(d.episodes, defaults.episodes) << bad;
    }
    EXPECT_EQ(cs::roundlag::settingsFromText(nullptr).resetEvery, defaults.resetEvery);
}

// the own-chain signal (incident of 2026-11-27: a quarter of the round packages arrive, the head is kept
// by SYNC of a few blocks every few seconds, the neighbours' announcements too stale for a quorum)
namespace {
struct Chain {
    uint64_t seq = 188900000;
    uint64_t round = 188900001;
    uint64_t synced = 0;
    uint64_t rounds = 0;
    size_t step = 0;
    // one 5 s tick: `blocks` new blocks, of which `bySync` came by SYNC, `started` rounds started,
    // the node `behind` blocks behind its round
    void advance(uint64_t blocks, uint64_t bySync, uint64_t started, uint64_t behind = 1) {
        seq += blocks;
        synced += bySync;
        rounds += started;
        round = seq + behind;
    }
};

struct LagRun {
    size_t resets = 0;
    std::vector<std::string> lines;
};

// every 5 s: 4 blocks; `syncedOf4` of them by SYNC, `startedOf4` rounds started; an unconfirmed lag
// episode every `episodeEvery` seconds (0: none)
LagRun follow(Monitor& m, Chain& c, int64_t from, int64_t seconds, uint64_t syncedOf4, uint64_t startedOf4, int64_t episodeEvery,
           uint64_t behind = 1, bool resetAllowed = true) {
    LagRun r;
    for (int64_t t = from; t < from + seconds; t += 5) {
        c.advance(4, syncedOf4, startedOf4, behind);
        if (episodeEvery > 0 && (t - from) % episodeEvery == 0) {
            m.onLag(t, c.round, "peer-" + std::to_string(t % 7), false);
        }
        m.onChain(t, c.seq, c.round, c.synced, c.rounds);
        const auto tick = m.tick(t, resetAllowed);
        r.resets += tick.reset ? 1 : 0;
        if (!tick.text.empty()) {
            r.lines.push_back(tick.text);
        }
    }
    return r;
}
}  // namespace

TEST(RoundLagOwnChain, PartialReceptionIsConfirmedAndResets) {
    // 3 of 4 blocks by SYNC, one round started in 4, an episode every 15 s with no neighbour ahead:
    // no quorum ever, the own chain confirms; lagging once the window is covered, persistent and a
    // reset 10 min later
    Monitor m;
    Chain c;
    auto r = follow(m, c, 1000, 9 * 60, 3, 1, 15, 5);
    EXPECT_FALSE(m.lagging());  // the window is not covered yet
    EXPECT_EQ(r.resets, 0u);
    r = follow(m, c, 1000 + 9 * 60, 2 * 60, 3, 1, 15, 5);
    EXPECT_TRUE(m.lagging());
    EXPECT_FALSE(m.persistent());
    const auto own = m.ownChain(1000 + 11 * 60);
    EXPECT_TRUE(own.holds);
    EXPECT_EQ(own.blocks, 476u);  // 119 ticks of 4 blocks in the window
    EXPECT_EQ(own.synced, 357u);
    EXPECT_EQ(own.rounds, 119u);
    EXPECT_GT(m.episodesInWindow(1000 + 11 * 60), 5u);
    r = follow(m, c, 1000 + 11 * 60, 10 * 60, 3, 1, 15, 5);
    EXPECT_TRUE(m.persistent());
    EXPECT_EQ(r.resets, 1u);
    ASSERT_FALSE(r.lines.empty());
    EXPECT_NE(r.lines[0].find("ROUND LAG:"), std::string::npos) << r.lines[0];
    EXPECT_NE(r.lines[0].find("confirmed by the node's own chain"), std::string::npos) << r.lines[0];
    EXPECT_NE(r.lines[0].find("blocks came by SYNC"), std::string::npos) << r.lines[0];
    EXPECT_NE(r.lines[0].find("rebuilding the network sessions"), std::string::npos) << r.lines[0];
    EXPECT_NE(r.lines[0].find("signal: own-chain"), std::string::npos) << r.lines[0];
    const auto json = m.statusJson(1764000000, 1000 + 21 * 60);
    EXPECT_NE(json.find("\"persistent\": \"true\""), std::string::npos);
    EXPECT_NE(json.find("\"signal\": \"own-chain\""), std::string::npos) << json;

    // the reset worked: every round followed again; once the window holds no more SYNC, it is over
    r = follow(m, c, 1000 + 21 * 60, 12 * 60, 0, 4, 0);
    EXPECT_FALSE(m.lagging());
    EXPECT_FALSE(m.persistent());
    EXPECT_EQ(r.resets, 0u);
    ASSERT_FALSE(r.lines.empty());
    EXPECT_NE(r.lines.back().find("ROUND LAG over"), std::string::npos) << r.lines.back();
    EXPECT_NE(r.lines.back().find("signal: own-chain"), std::string::npos) << r.lines.back();
}

TEST(RoundLagOwnChain, KeepsTheLimits) {
    // a partial reception that never ends: the same backoff and hourly cap as with a quorum
    Monitor m;
    Chain c;
    std::vector<int64_t> at;
    for (int64_t t = 1000; t < 1000 + 6 * 3600; t += 5) {
        if (follow(m, c, t, 5, 3, 1, 15, 5).resets > 0) {
            at.push_back(t);
        }
    }
    ASSERT_GE(at.size(), 4u);
    EXPECT_EQ(at[1] - at[0], 900);
    for (size_t i = 0; i + 2 < at.size(); ++i) {
        EXPECT_GE(at[i + 2] - at[i], 3600) << "more than 2 resets in an hour";
    }
}

TEST(RoundLagOwnChain, HealthyNodeNeverLags) {
    // every round followed, a block by SYNC now and then and a lag episode every few minutes
    Monitor m;
    Chain c;
    size_t resets = 0;
    std::vector<std::string> lines;
    for (int64_t t = 1000; t < 1000 + 6 * 3600; t += 5) {
        const bool missed = (t % 300) == 0;
        auto r = follow(m, c, t, 5, missed ? 1 : 0, missed ? 3 : 4, missed ? 5 : 0);
        resets += r.resets;
        lines.insert(lines.end(), r.lines.begin(), r.lines.end());
    }
    EXPECT_EQ(resets, 0u);
    EXPECT_TRUE(lines.empty());
    EXPECT_FALSE(m.lagging());
    EXPECT_FALSE(m.ownChain(1000 + 6 * 3600).holds);
}

TEST(RoundLagOwnChain, CatchUpFromFarBehindDoesNotCount) {
    // start-up after a day down: 70,000 blocks by SYNC in 20 min while the rounds go on (the round
    // far ahead of the last block), many lag episodes; then the node follows its rounds
    Monitor m;
    Chain c;
    size_t resets = 0;
    std::vector<std::string> lines;
    const uint64_t target = c.seq + 70000;
    for (int64_t t = 1000; t < 1000 + 20 * 60; t += 5) {
        const uint64_t step = std::min<uint64_t>(300, target - c.seq);
        c.seq += step;
        c.synced += step;
        c.round = target + static_cast<uint64_t>((t - 1000) / 5) * 4;
        m.onLag(t, c.round, "a", false);
        m.onChain(t, c.seq, c.round, c.synced, c.rounds);
        const auto tick = m.tick(t);
        resets += tick.reset ? 1 : 0;
        if (!tick.text.empty()) {
            lines.push_back(tick.text);
        }
    }
    // the last blocks of the catch-up, a few hundred, then rounds followed
    auto r = follow(m, c, 1000 + 20 * 60, 30 * 60, 0, 4, 0);
    resets += r.resets;
    lines.insert(lines.end(), r.lines.begin(), r.lines.end());
    EXPECT_EQ(resets, 0u);
    EXPECT_TRUE(lines.empty()) << lines.front();
    EXPECT_FALSE(m.lagging());
}

TEST(RoundLagOwnChain, ShortCatchUpAfterARestartDoesNotCount) {
    // down for 3 min: ~150 blocks by SYNC at once (within nearHead), then every round followed
    Monitor m;
    Chain c;
    c.round = c.seq + 150;
    m.onChain(1000, c.seq, c.round, c.synced, c.rounds);
    c.advance(150, 150, 0, 1);
    size_t resets = 0;
    for (int64_t t = 1005; t < 1005 + 30 * 60; t += 5) {
        // the lag episodes seen while it caught up
        if (t < 1060) {
            m.onLag(t, c.round + static_cast<uint64_t>(t), "a", false);
        }
        resets += follow(m, c, t, 5, 0, 4, 0).resets;
        EXPECT_FALSE(m.lagging()) << t;
    }
    EXPECT_EQ(resets, 0u);
}

TEST(RoundLagOwnChain, NetworkStallDoesNotCount) {
    // no block anywhere for 30 min (the network waits for trusted nodes): nothing to follow, no lag
    Monitor m;
    Chain c;
    size_t resets = 0;
    for (int64_t t = 1000; t < 1000 + 30 * 60; t += 5) {
        if (t % 15 == 0) {
            m.onLag(t, c.round + static_cast<uint64_t>(t), "a", false);
        }
        m.onChain(t, c.seq, c.round, c.synced, c.rounds);
        resets += m.tick(t).reset ? 1 : 0;
    }
    // a stall that ends with a few blocks by SYNC
    c.advance(5, 5, 0);
    m.onChain(1000 + 30 * 60, c.seq, c.round, c.synced, c.rounds);
    resets += m.tick(1000 + 30 * 60).reset ? 1 : 0;
    EXPECT_EQ(resets, 0u);
    EXPECT_FALSE(m.lagging());
}

TEST(RoundLagOwnChain, FakeHeadersAloneNeverReset) {
    // a peer sends inflated rounds in every round for hours, the node keeps following its rounds:
    // the own chain does not confirm, no quorum either
    Monitor m;
    Chain c;
    size_t resets = 0;
    std::vector<std::string> lines;
    for (int64_t t = 1000; t < 1000 + 6 * 3600; t += 5) {
        m.onLag(t, c.round, "attacker", false);
        auto r = follow(m, c, t, 5, 0, 4, 0);
        resets += r.resets;
        lines.insert(lines.end(), r.lines.begin(), r.lines.end());
    }
    EXPECT_EQ(resets, 0u);
    EXPECT_TRUE(lines.empty());
}

TEST(RoundLagOwnChain, RoundFarAheadDoesNotCount) {
    // the round moved far ahead of the chain (a catch-up, or a round table with a forged round
    // number): blocks by SYNC are what the node has to do, not a partial reception
    Monitor m;
    Chain c;
    const auto r = follow(m, c, 1000, 60 * 60, 4, 0, 5, 5000);
    EXPECT_EQ(r.resets, 0u);
    EXPECT_FALSE(m.lagging());
    EXPECT_FALSE(m.ownChain(1000 + 60 * 60).holds);
    EXPECT_GE(m.ownChain(1000 + 60 * 60).maxBehind, 5000u);
}

TEST(RoundLagOwnChain, NeedsLagEpisodesAndBothCounts) {
    Monitor m;
    Chain c;
    // most blocks by SYNC, but no lag episode: no lag
    auto r = follow(m, c, 1000, 30 * 60, 3, 1, 0);
    EXPECT_TRUE(m.ownChain(1000 + 30 * 60).holds);
    EXPECT_FALSE(m.lagging());
    EXPECT_EQ(r.resets, 0u);

    // blocks by SYNC while the node started a round for each (it got the round tables): no lag
    Monitor m2;
    Chain c2;
    r = follow(m2, c2, 1000, 30 * 60, 3, 4, 15);
    EXPECT_FALSE(m2.ownChain(1000 + 30 * 60).holds);
    EXPECT_FALSE(m2.lagging());

    // half the blocks by SYNC is not most
    Monitor m3;
    Chain c3;
    r = follow(m3, c3, 1000, 30 * 60, 2, 1, 15);
    EXPECT_FALSE(m3.ownChain(1000 + 30 * 60).holds);
    EXPECT_FALSE(m3.lagging());
}

TEST(RoundLagOwnChain, NoResetWhileForkHeld) {
    Monitor m;
    Chain c;
    const auto r = follow(m, c, 1000, 2 * 3600, 3, 1, 15, 5, false);
    EXPECT_EQ(r.resets, 0u);
    EXPECT_EQ(m.resets(), 0u);
    EXPECT_TRUE(m.persistent());
    ASSERT_FALSE(r.lines.empty());
    for (const auto& l : r.lines) {
        EXPECT_NE(l.find("FORK HELD"), std::string::npos) << l;
        EXPECT_NE(l.find("own chain"), std::string::npos) << l;
    }
}

TEST(RoundLagOwnChain, QuorumStillWorksAndBothAreNamed) {
    // the quorum alone: as before, the line names it
    Monitor m;
    std::vector<std::string> lines;
    lagFor(m, 1000, 16 * 60, 10, &lines);
    ASSERT_FALSE(lines.empty());
    EXPECT_NE(lines[0].find("confirmed by a quorum of neighbours"), std::string::npos) << lines[0];
    EXPECT_NE(lines[0].find("signal: quorum"), std::string::npos) << lines[0];

    // both signals at once
    Monitor b;
    Chain c;
    LagRun r;
    for (int64_t t = 1000; t < 1000 + 25 * 60; t += 5) {
        c.advance(4, 3, 1, 5);
        if ((t - 1000) % 15 == 0) {
            b.onLag(t, c.round, "a", true);
        }
        b.onChain(t, c.seq, c.round, c.synced, c.rounds);
        const auto tick = b.tick(t);
        r.resets += tick.reset ? 1 : 0;
        if (!tick.text.empty()) {
            r.lines.push_back(tick.text);
        }
    }
    EXPECT_EQ(r.resets, 1u);
    ASSERT_FALSE(r.lines.empty());
    EXPECT_NE(r.lines[0].find("signal: quorum+own-chain"), std::string::npos) << r.lines[0];
}
