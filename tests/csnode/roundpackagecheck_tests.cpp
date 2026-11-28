#include "gtest/gtest.h"

#include <csnode/roundpackagecheck.hpp>

using cs::RoundPackageCheck;
using cs::roundPackageCheck;

TEST(RoundPackageCheck, VerifiedPackagesAreTaken) {
    EXPECT_EQ(roundPackageCheck(true, 100, 99), RoundPackageCheck::Verified);
    EXPECT_EQ(roundPackageCheck(true, 100, 100), RoundPackageCheck::Verified);
    EXPECT_EQ(roundPackageCheck(true, 100, 40), RoundPackageCheck::Verified);
}

// a node at the head (it holds the block of its own round) refuses a package that does not verify
TEST(RoundPackageCheck, AtTheHeadAFailedCheckRefuses) {
    EXPECT_EQ(roundPackageCheck(false, 100, 100), RoundPackageCheck::Refused);
}

// steady state (round R, last block R-1) and a node catching up: taken as the official node does
TEST(RoundPackageCheck, ElsewhereAFailedCheckIsTakenUnverified) {
    EXPECT_EQ(roundPackageCheck(false, 100, 99), RoundPackageCheck::Unverified);
    EXPECT_EQ(roundPackageCheck(false, 100, 40), RoundPackageCheck::Unverified);
    EXPECT_EQ(roundPackageCheck(false, 100, 0), RoundPackageCheck::Unverified);
}
