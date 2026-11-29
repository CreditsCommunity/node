#ifndef ROUNDPACKAGECHECK_HPP
#define ROUNDPACKAGECHECK_HPP

#include <lib/system/common.hpp>

namespace cs {

// What Node::getRoundTable does with a round package after checking its signatures against the
// confidants of the previous round (the official rule, kept as it is):
//
// - the node's round equals its last block: it is at the head and refuses a package that does not
//   verify. That is the state of every trusted node each round: a confidant stores the block of
//   round R as its deferred block during round R (SolverCore::addSignaturesToDeferredBlock), before
//   the writer's package of R+1 arrives; and of a node whose sync brought it the block of its round;
// - otherwise the package is taken although it does not verify. That is the steady state of a node
//   that is not trusted (round R, last block R-1: the block of round R comes with the package of
//   R+1), and of a node catching up, whose confirmation of the previous round may be missing or stale
//   (it came from a package of another sub-round or table, or the node missed rounds). Refusing there
//   would refuse genuine packages and leave such a node behind.
//
// A refused package leaves the round where the official node leaves it (at the package's round): the
// next round's package then passes the gate of Node::getRoundTable for packages ahead of the round;
// with no confirmation of the refused round and no block of it there is nothing to check it against,
// it moves the round and leaves its confirmation, and the package after it is checked against that
// confirmation and performed, so the node is back within about two rounds. Taking the round back would make a node that is not
// syncing drop every package two or more rounds ahead until its round has lasted
// Consensus::PostConsensusTimeout. What a refused package must not leave is its entry in the round
// package cache and the confirmation of its round: getRoundTable takes those back.
enum class RoundPackageCheck {
    Verified,    // the signatures verify
    Unverified,  // they do not, and the node takes the package (official)
    Refused,     // they do not and the node is at the head: refused
};

inline RoundPackageCheck roundPackageCheck(bool signaturesVerify, cs::RoundNumber nodeRound, cs::Sequence lastSeq) {
    if (signaturesVerify) {
        return RoundPackageCheck::Verified;
    }
    return nodeRound == lastSeq ? RoundPackageCheck::Refused : RoundPackageCheck::Unverified;
}

// Every neighbour relays the round package, so a refused round is refused once per copy: the first
// refusal of a round for a reason is logged, the copies after it only at debug level
class RefusalLog {
public:
    // true for the first (round, reason) since the last different one
    bool first(cs::RoundNumber round, int reason) {
        if (round == round_ && reason == reason_) {
            return false;
        }
        round_ = round;
        reason_ = reason;
        return true;
    }

private:
    cs::RoundNumber round_ = 0;
    int reason_ = -1;
};

}  // namespace cs

#endif  // ROUNDPACKAGECHECK_HPP
