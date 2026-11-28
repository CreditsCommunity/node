#include "gtest/gtest.h"

#include <csnode/roundpackagecheck.hpp>

using cs::RoundPackageCheck;
using cs::roundPackageCheck;

TEST(RoundPackageCheck, VerifiedPackagesAreTaken) {
    EXPECT_EQ(roundPackageCheck(true, 100, 99), RoundPackageCheck::Verified);
    EXPECT_EQ(roundPackageCheck(true, 100, 100), RoundPackageCheck::Verified);
    EXPECT_EQ(roundPackageCheck(true, 100, 40), RoundPackageCheck::Verified);
}

// a node at the head (every trusted node: it stores its deferred block during the round) refuses a
// package that does not verify
TEST(RoundPackageCheck, AtTheHeadAFailedCheckRefuses) {
    EXPECT_EQ(roundPackageCheck(false, 100, 100), RoundPackageCheck::Refused);
}

// a node that is not trusted (round R, last block R-1) and a node catching up: taken as the official node does
TEST(RoundPackageCheck, ElsewhereAFailedCheckIsTakenUnverified) {
    EXPECT_EQ(roundPackageCheck(false, 100, 99), RoundPackageCheck::Unverified);
    EXPECT_EQ(roundPackageCheck(false, 100, 40), RoundPackageCheck::Unverified);
    EXPECT_EQ(roundPackageCheck(false, 100, 0), RoundPackageCheck::Unverified);
}

// each neighbour relays the package: one line per refused round and reason
TEST(RoundPackageCheck, RefusalLoggedOncePerRoundAndReason) {
    cs::RefusalLog log;
    EXPECT_TRUE(log.first(100, 0));
    EXPECT_FALSE(log.first(100, 0));
    EXPECT_FALSE(log.first(100, 0));
    EXPECT_TRUE(log.first(100, 1));
    EXPECT_TRUE(log.first(101, 1));
    EXPECT_FALSE(log.first(101, 1));
    EXPECT_TRUE(log.first(100, 0));
}
