//
//  stall_policy.cpp
//
//  Checks what the driver does about a Drobo that is slow to answer (protocol notes 11.28),
//  using the same function the driver calls (DroboProtocol.h). The case that matters is the
//  one seen on hardware: requests answered after 29.8 seconds must be waited for, not treated
//  as a dead device. Nothing is sent anywhere.
//
//    xcrun clang++ -std=gnu++17 -Wall -Werror -o /tmp/stall_policy tests/stall_policy.cpp
//    /tmp/stall_policy
//

#include <cstdio>
#include <cstdint>
#include <cstring>

#include "../DroboDriver/DroboProtocol.h"

static int failures = 0;

static void
Expect(const char * label, DroboStallAction got, DroboStallAction want)
{
    static const char * names[] = { "carry on", "hold back", "give up" };
    printf("%-58s %-9s %s\n", label, names[got], got == want ? "ok" : "WRONG");
    if (got != want) {
        failures++;
    }
}

int
main()
{
    Expect("nothing on the device, however old the clock says", DroboStallActionFor(999999, 0), kDroboStallCarryOn);
    Expect("a request 100 ms old", DroboStallActionFor(100, 4), kDroboStallCarryOn);
    Expect("exactly at the back-off threshold", DroboStallActionFor(kDroboBackoffMS, 1), kDroboStallCarryOn);
    Expect("just past the back-off threshold", DroboStallActionFor(kDroboBackoffMS + 1, 1), kDroboStallHoldBack);
    Expect("29.8 s, the pause seen on the 8D (2026-12-31)", DroboStallActionFor(29800, 32), kDroboStallHoldBack);
    Expect("31 s, past the old limit that killed the controller", DroboStallActionFor(31000, 32), kDroboStallHoldBack);
    Expect("exactly at the limit", DroboStallActionFor(kDroboTaskTimeoutMS, 32), kDroboStallHoldBack);
    Expect("just past the limit", DroboStallActionFor((uint64_t) kDroboTaskTimeoutMS + 1, 1), kDroboStallGiveUp);

    // The limit must leave real room above the pause that was observed, and holding back must
    // start well before giving up.
    if (kDroboTaskTimeoutMS < 2 * 30000 || kDroboBackoffMS * 4 > kDroboTaskTimeoutMS) {
        printf("the limits are too close to what the hardware does\n");
        failures++;
    }
    printf("%s\n", failures == 0 ? "all ok" : "FAILED");
    return failures == 0 ? 0 : 1;
}
