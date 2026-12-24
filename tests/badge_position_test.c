#include "../tweak/VCBadgePosition.h"
#include <assert.h>
#include <stdio.h>

int main(void) {
    assert(VCBadgeMove(.5, -250, 120) == 0);
    assert(VCBadgeMove(.5, 250, 120) == 1);
    assert(VCBadgeMove(.5, 30, 120) == .75);
    assert(VCBadgeMove(.75, 10, 0) == .75);
    assert(VCBadgeMove(.75, -60, 240) == .5);
    assert(VCBadgeFraction(NAN) == .5);
    assert(VCBadgeFraction(-1) == 0 && VCBadgeFraction(2) == 1);
    puts("Badge positioning: passed");
    return 0;
}
