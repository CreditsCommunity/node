#ifndef ROUNDPACKAGECHECK_HPP
#define ROUNDPACKAGECHECK_HPP

#include <lib/system/common.hpp>

namespace cs {

// What Node::getRoundTable does with a round package after checking its signatures against the
// confidants of the previous round (the official rule, kept as it is):
//
// - the node's round equals its last block (it holds the block of its own round, e.g. caught up by
//   sync): it is at the head and refuses a package that does not verify;
// - otherwise the package is taken although it does not verify. That is the state of every node in
//   steady state (round R, last block R-1: the block of round R comes with the package of R+1), and of
//   a node catching up, whose confirmation of the previous round may be missing or stale (it came
//   from a package of another sub-round or branch, or the node missed rounds). Refusing there would
//   leave such a node at its round: the next packages are two or more rounds ahead and a node that
//   is not syncing drops them until its round has lasted Consensus::PostConsensusTimeout.
//
// A refused package must leave no trace: getRoundTable takes the round, the round package cache
// and the confirmation back to what they were before it.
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

}  // namespace cs

#endif  // ROUNDPACKAGECHECK_HPP
