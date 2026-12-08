#include <csnode/roundlag.hpp>

#include <algorithm>
#include <cstdio>
#include <ctime>
#include <iterator>
#include <sstream>

namespace cs::roundlag {

namespace {
std::string utc(int64_t unixSeconds) {
    std::time_t t = static_cast<std::time_t>(unixSeconds);
    std::tm tm{};
#ifdef _WIN32
    gmtime_s(&tm, &t);
#else
    gmtime_r(&t, &tm);
#endif
    char buf[32];
    std::strftime(buf, sizeof(buf), "%Y-%m-%d %H:%M:%S UTC", &tm);
    return buf;
}

std::string minutes(int64_t seconds) {
    return std::to_string((seconds + 30) / 60) + " min";
}
}  // namespace

bool quorumAhead(uint64_t ownLastSeq, const std::vector<uint64_t>& neighbourLastSeqs, size_t* ahead) {
    size_t count = 0;
    for (const auto seq : neighbourLastSeqs) {
        if (seq >= ownLastSeq + 2) {
            ++count;
        }
    }
    if (ahead != nullptr) {
        *ahead = count;
    }
    return count >= 3 && 2 * count > neighbourLastSeqs.size();
}

bool catchingUp(uint64_t ownLastSeq, uint64_t ownRound, const std::vector<uint64_t>& neighbourLastSeqs, uint64_t nearHead) {
    if (ownRound > ownLastSeq && ownRound - ownLastSeq > nearHead) {
        return true;
    }
    size_t far = 0;
    for (const auto seq : neighbourLastSeqs) {
        if (seq > ownLastSeq && seq - ownLastSeq > nearHead) {
            ++far;
        }
    }
    return far >= 3 && 2 * far > neighbourLastSeqs.size();
}

Monitor::Monitor(Settings settings)
: settings_(settings) {
}

void Monitor::setSettings(const Settings& settings) {
    std::lock_guard<std::mutex> lock(mutex_);
    settings_ = settings;
}

Settings Monitor::settings() const {
    std::lock_guard<std::mutex> lock(mutex_);
    return settings_;
}

void Monitor::pruneLocked(int64_t nowSeconds) const {
    for (auto it = episodes_.begin(); it != episodes_.end();) {
        it = nowSeconds - it->second.time > settings_.window ? episodes_.erase(it) : std::next(it);
    }
    while (!chain_.empty() && nowSeconds - chain_.front().time > settings_.window) {
        chain_.pop_front();
    }
}

void Monitor::onChain(int64_t nowSeconds, uint64_t lastSeq, uint64_t round, uint64_t synced, uint64_t roundsStarted) {
    std::lock_guard<std::mutex> lock(mutex_);
    if (!chain_.empty() && nowSeconds < chain_.back().time) {
        return;
    }
    chain_.push_back(ChainSample{nowSeconds, lastSeq, round, synced, roundsStarted});
    pruneLocked(nowSeconds);
}

Monitor::OwnChain Monitor::ownChainLocked() const {
    OwnChain own;
    if (chain_.size() < 2) {
        return own;
    }
    const auto& first = chain_.front();
    const auto& last = chain_.back();
    // the samples span the window, one tick of slack or two (they are taken every 5 s)
    own.covered = last.time - first.time >= settings_.window - 15;
    own.blocks = last.lastSeq > first.lastSeq ? last.lastSeq - first.lastSeq : 0;
    own.synced = last.synced >= first.synced ? last.synced - first.synced : 0;
    own.rounds = last.rounds >= first.rounds ? last.rounds - first.rounds : 0;
    for (const auto& c : chain_) {
        own.maxBehind = std::max(own.maxBehind, c.round > c.lastSeq ? c.round - c.lastSeq : uint64_t{0});
    }
    const uint64_t minBlocks = std::max<uint64_t>(10, static_cast<uint64_t>(settings_.window) / 10);
    own.holds = own.covered && own.blocks >= minBlocks && own.maxBehind <= settings_.nearHead && 2 * own.synced > own.blocks &&
                2 * own.rounds < own.blocks;
    return own;
}

Monitor::OwnChain Monitor::ownChain(int64_t nowSeconds) const {
    std::lock_guard<std::mutex> lock(mutex_);
    pruneLocked(nowSeconds);
    return ownChainLocked();
}

size_t Monitor::countingLocked(const OwnChain& own, std::string* signal) const {
    const size_t quorum = confirmedLocked();
    const bool byOwn = own.holds && episodes_.size() >= settings_.episodes;
    if (quorum >= settings_.episodes) {
        *signal = byOwn ? "quorum+own-chain" : "quorum";
        return byOwn ? episodes_.size() : quorum;
    }
    if (byOwn) {
        *signal = "own-chain";
        return episodes_.size();
    }
    signal->clear();
    return quorum;
}

std::string Monitor::confirmationLocked(size_t count, const std::string& signal, const OwnChain& own) const {
    std::ostringstream os;
    os << count << " lag episodes in the last " << minutes(settings_.window) << " confirmed by ";
    if (signal == "quorum") {
        os << "a quorum of neighbours (ahead by 2 blocks or more)";
    }
    else {
        os << (signal == "own-chain" ? "" : "a quorum of neighbours and by ") << "the node's own chain ("
           << own.synced << " of " << own.blocks << " blocks came by SYNC, " << own.rounds << " rounds followed)";
    }
    return os.str();
}

size_t Monitor::confirmedLocked() const {
    size_t n = 0;
    for (const auto& [round, e] : episodes_) {
        n += e.confirmed ? 1 : 0;
    }
    return n;
}

bool Monitor::onLag(int64_t nowSeconds, uint64_t round, const std::string& sender, bool confirmed) {
    std::lock_guard<std::mutex> lock(mutex_);
    pruneLocked(nowSeconds);
    auto res = episodes_.try_emplace(round);
    auto& e = res.first->second;
    if (res.second) {
        e.time = nowSeconds;
    }
    // a bounded set: the senders of one round are at most the network
    if (e.senders.size() < 64) {
        e.senders.insert(sender);
    }
    e.confirmed = e.confirmed || confirmed;
    return res.second;
}

Settings settingsFromText(const char* text) {
    Settings s;
    if (text == nullptr) {
        return s;
    }
    long long v[6] = {0, 0, 0, 0, 0, static_cast<long long>(s.nearHead)};
    const int n = std::sscanf(text, "%lld,%lld,%lld,%lld,%lld,%lld", &v[0], &v[1], &v[2], &v[3], &v[4], &v[5]);
    if (n != 5 && n != 6) {
        return s;
    }
    for (const auto x : v) {
        if (x <= 0) {
            return Settings{};
        }
    }
    s.nearHead = static_cast<uint64_t>(v[5]);
    s.window = v[0];
    s.episodes = static_cast<size_t>(v[1]);
    s.persistAfter = v[2];
    s.warnEvery = v[3];
    s.resetEvery = v[4];
    return s;
}

Tick Monitor::tick(int64_t nowSeconds, bool resetAllowed) {
    std::lock_guard<std::mutex> lock(mutex_);
    pruneLocked(nowSeconds);
    while (!resetTimes_.empty() && nowSeconds - resetTimes_.front() >= 3600) {
        resetTimes_.pop_front();
    }
    Tick result;
    const OwnChain own = ownChainLocked();
    std::string signal;
    const size_t count = countingLocked(own, &signal);
    const bool lagNow = !signal.empty();

    if (!lagNow) {
        if (persistent_) {
            std::ostringstream os;
            os << "ROUND LAG over: " << count << " confirmed lag episode(s) in the last " << minutes(settings_.window);
            if (own.blocks > 0) {
                os << ", " << own.synced << " of " << own.blocks << " blocks by SYNC";
            }
            os << " after " << minutes(nowSeconds - lagSince_) << " of lag (signal: " << signal_ << ")";
            if (resets_ > 0) {
                os << " and " << resets_ << " network reset(s)";
            }
            result.text = os.str();
            result.statusChanged = true;
        }
        else if (lagSince_ != 0) {
            result.statusChanged = true;
        }
        lagSince_ = 0;
        persistent_ = false;
        resets_ = 0;
        signal_.clear();
        return result;
    }

    if (lagSince_ == 0) {
        lagSince_ = nowSeconds;
        result.statusChanged = true;
    }
    if (signal != signal_) {
        signal_ = signal;
        result.statusChanged = true;
    }
    if (nowSeconds - lagSince_ < settings_.persistAfter) {
        return result;
    }

    if (!persistent_) {
        persistent_ = true;
        result.statusChanged = true;
    }

    // the first reset of a persistent lag at once; then resetEvery, doubled after each reset of this
    // lag up to resetMaxInterval; never more than resetsPerHour in the last hour
    int64_t interval = settings_.resetEvery;
    for (size_t i = 1; i < resets_ && interval < settings_.resetMaxInterval; ++i) {
        interval *= 2;
    }
    interval = std::min(interval, settings_.resetMaxInterval);
    const bool resetDue = (resets_ == 0 ? (lastReset_ == 0 || nowSeconds - lastReset_ >= settings_.resetEvery)
                                        : nowSeconds - lastReset_ >= interval) &&
                          resetTimes_.size() < settings_.resetsPerHour && resetAllowed;
    const bool warnDue = lastWarning_ == 0 || nowSeconds - lastWarning_ >= settings_.warnEvery;
    if (!resetAllowed) {
        if (!warnDue) {
            return result;
        }
        std::ostringstream held;
        held << "ROUND LAG: " << confirmationLocked(count, signal, own) << ", for " << minutes(nowSeconds - lagSince_) << ", while the node holds a fork (FORK HELD): no network reset, "
             << "its neighbours are on the chain it refuses";
        lastWarning_ = nowSeconds;
        result.warning = true;
        result.text = held.str();
        return result;
    }
    if (!resetDue && !warnDue) {
        return result;
    }

    std::ostringstream os;
    os << "ROUND LAG: " << confirmationLocked(count, signal, own) << ", for " << minutes(nowSeconds - lagSince_)
       << " (round packages arrive late or not at all, blocks come by SYNC): ";
    if (resetDue) {
        lastReset_ = nowSeconds;
        ++resets_;
        ++totalResets_;
        resetTimes_.push_back(nowSeconds);
        result.reset = true;
        os << "rebuilding the network sessions, as a restart would (connections dropped, peers looked up again; reset "
           << resets_ << "; reason: " << (signal == "own-chain" ? "the node's own chain shows it does not follow the rounds"
                                         : signal == "quorum" ? "rounds confirmed behind by a quorum of neighbours"
                                                              : "rounds confirmed behind by a quorum of neighbours and by the node's own chain")
           << "; signal: " << signal << ")";
    }
    else {
        int64_t next = settings_.resetEvery;
        for (size_t i = 1; i < resets_ && next < settings_.resetMaxInterval; ++i) {
            next *= 2;
        }
        next = std::min(next, settings_.resetMaxInterval) - (nowSeconds - lastReset_);
        os << "the network sessions were rebuilt " << minutes(nowSeconds - lastReset_) << " ago (" << resets_
           << " reset(s))";
        if (next > 0) {
            os << ", next in " << minutes(next) << " at the earliest";
        }
        os << "; if this goes on, restart the node and check its network";
    }
    lastWarning_ = nowSeconds;
    result.warning = true;
    result.text = os.str();
    result.statusChanged = true;
    return result;
}

bool Monitor::lagging() const {
    std::lock_guard<std::mutex> lock(mutex_);
    return lagSince_ != 0;
}

bool Monitor::persistent() const {
    std::lock_guard<std::mutex> lock(mutex_);
    return persistent_;
}

size_t Monitor::resets() const {
    std::lock_guard<std::mutex> lock(mutex_);
    return resets_;
}

size_t Monitor::episodesInWindow(int64_t nowSeconds) const {
    std::lock_guard<std::mutex> lock(mutex_);
    pruneLocked(nowSeconds);
    std::string signal;
    return countingLocked(ownChainLocked(), &signal);
}

size_t Monitor::seenInWindow(int64_t nowSeconds) const {
    std::lock_guard<std::mutex> lock(mutex_);
    pruneLocked(nowSeconds);
    return episodes_.size();
}

std::string Monitor::statusJson(int64_t wallUnix, int64_t nowSeconds) const {
    std::lock_guard<std::mutex> lock(mutex_);
    pruneLocked(nowSeconds);
    std::ostringstream os;
    os << "{\n";
    os << "    \"lagging\": \"" << (lagSince_ != 0 ? "true" : "false") << "\",\n";
    os << "    \"persistent\": \"" << (persistent_ ? "true" : "false") << "\",\n";
    if (lagSince_ != 0) {
        os << "    \"since\": \"" << utc(wallUnix - (nowSeconds - lagSince_)) << "\",\n";
    }
    const OwnChain own = ownChainLocked();
    std::string signal;
    const size_t counting = countingLocked(own, &signal);
    os << "    \"episodes\": \"" << counting << "\",\n";
    os << "    \"unconfirmed\": \"" << episodes_.size() - counting << "\",\n";
    os << "    \"signal\": \"" << signal << "\",\n";
    os << "    \"blocks\": \"" << own.blocks << "\",\n";
    os << "    \"blocks_by_sync\": \"" << own.synced << "\",\n";
    os << "    \"rounds_followed\": \"" << own.rounds << "\",\n";
    os << "    \"window_minutes\": \"" << settings_.window / 60 << "\",\n";
    os << "    \"resets\": \"" << resets_ << "\",\n";
    os << "    \"resets_total\": \"" << totalResets_ << "\"";
    if (lastReset_ != 0) {
        os << ",\n    \"last_reset\": \"" << utc(wallUnix - (nowSeconds - lastReset_)) << "\"";
    }
    os << "\n}\n";
    return os.str();
}

}  // namespace cs::roundlag
