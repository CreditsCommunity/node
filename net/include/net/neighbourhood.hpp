#ifndef NEIGHBOURHOOD_HPP
#define NEIGHBOURHOOD_HPP

#include <functional>
#include <mutex>
#include <unordered_map>
#include <unordered_set>
#include <set>

#include <networkcommands.hpp>
#include <packet.hpp>

#include <lib/system/signals.hpp>

class Node;
class Transport;

class Neighbourhood {
public:
    using NeighboursCallback = std::function<void(const cs::PublicKey&, cs::Sequence, cs::RoundNumber)>;
    using NeighbourPingSignal = cs::Signal<void(cs::Sequence, const cs::PublicKey&)>;

    constexpr static uint32_t kMaxNeighbours = 16;
    constexpr static uint32_t kMinNeighbours = 1;

    constexpr static std::chrono::seconds kPingInterval{2};
    // how often the routing-table peers that are not neighbours are asked for their version again,
    // and how many at most each time
    constexpr static std::chrono::seconds kHandshakeRetryInterval{60};
    constexpr static size_t kMaxHandshakeRetries = 16;

    Neighbourhood(Transport*, Node*);

    void setPermanentNeighbours(const std::set<cs::PublicKey>&);
    
    void processNeighbourMessage(const cs::PublicKey& sender, const Packet&);
    void newPeerDiscovered(const cs::PublicKey&);
    void peerDisconnected(const cs::PublicKey&);

    void pingNeighbours();
    // pings these peers of the routing table (a node behind a NAT, see Transport::keepReachable):
    // only if they are still in its k-buckets: no queue for an unknown id, no lookup
    void pingKnown(const std::vector<cs::PublicKey>& peers);
    // A peer becomes a neighbour through a version request sent when it enters the routing table, and
    // only then: lost (a cut, a link that worked one way only), it is never repeated, and the peer
    // stays out of the neighbours, so of block requests and fork detection, for good. While below the
    // limit, these routing-table peers (k-buckets only) that are neither neighbours nor waiting in the
    // compatible pool are asked again: at most kMaxHandshakeRetries a call, in turn, no queue for an
    // unknown id and no lookup (Transport::sendDirectIfKnown).
    void retryHandshakes(const std::vector<cs::PublicKey>& tablePeers);

    void forEachNeighbour(NeighboursCallback);
    uint32_t getNeighboursCount() const;
    bool contains(const cs::PublicKey& neighbour) const;
    void add(const std::set<cs::PublicKey>&);

    // CS_TEST_DROP_ROUNDS (test network builds only, see Node::onRoundLagTick): the pongs of most
    // neighbours are lost while the fault lasts, so their announced last blocks go stale as on the
    // mainnet node of 2026-11-27 (16 neighbours, at most 3 of them announcing blocks ahead); the next
    // network reset lifts it. Declared in every build (this class is a member of Transport, whose
    // header targets without CREDITS_TESTNET include too: one layout for all); does nothing elsewhere
    void testLiftFault();

public signals:
    NeighbourPingSignal neighbourPingReceived;

private:
    template<class... Args>
    static Packet formPacket(BaseFlags flags, NetworkCommand cmd, Args&&... args);

    struct PeerInfo {
        cs::Version nodeVersion = 0;
        uint64_t uuid = 0;
        cs::Sequence lastSeq = 0;
        cs::RoundNumber roundNumber = 0;
        bool permanent = false;
    };

    void sendVersionRequest(const cs::PublicKey& receiver);
    void sendVersionReply(const cs::PublicKey& receiver);
    void sendPing(const cs::PublicKey& receiver);
    void sendPong(const cs::PublicKey& receiver);

    void gotVersionReply(const cs::PublicKey&, const Packet&);
    void gotPong(const cs::PublicKey&, const Packet&);
    bool testPongLost(const cs::PublicKey&);

    bool isLimitReached() const;
    bool isCompatible(const PeerInfo&) const;
    bool isPermanent(const cs::PublicKey&) const;

    void addToCompatiblePool(const cs::PublicKey&);
    void removeFromCompatiblePool(const cs::PublicKey&);
    void addFromCompatiblePool();

    void tryToAddNew(const cs::PublicKey&, const PeerInfo&);
    bool remove(const cs::PublicKey&);

    Transport* transport_;
    Node* node_;

    mutable std::mutex neighbourMutex_;
    std::unordered_map<cs::PublicKey, PeerInfo> neighbours_;

    std::mutex testMutex_;
    int testPct_ = -1;            // -1: CS_TEST_DROP_ROUNDS not read yet, 0: no fault
    uint64_t testFrom_ = 0;
    bool testChosen_ = false;
    std::set<cs::PublicKey> testLive_;  // the neighbours whose pongs still arrive

    mutable std::mutex peersMux_;
    std::unordered_set<cs::PublicKey> compatiblePeers_;

    mutable std::mutex permNeighbourMux_;
    std::unordered_set<cs::PublicKey> permanentNeighbours_;

    // where the next retryHandshakes round starts among the candidates (transport's run thread)
    size_t handshakeOffset_ = 0;
};
#endif  // NEIGHBOURHOOD_HPP
