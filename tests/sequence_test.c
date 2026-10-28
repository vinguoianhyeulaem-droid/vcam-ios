#include "../shared/VCSequence.h"
#include <assert.h>
#include <stdio.h>
int main(void) {
    assert(VCSequenceIndex(0,0,0,0)==0);
    assert(VCSequenceNext(0,0)==0);
    assert(VCSequenceIndex(3,0,0,0)==0);
    assert(VCSequenceIndex(3,0,0,1)==1);
    assert(VCSequenceIndex(3,1,2,1)==2);
    assert(VCSequenceNext(3,2)==0);
    assert(VCSequenceNext(1,0)==0);
    assert(VCSequenceIndex(3,1,100,0)==1);
    size_t cursor=0;
    const size_t expected[]={0,1,2,0,1,2,0};
    for(size_t i=0;i<7;i++) {assert(cursor==expected[i]);cursor=VCSequenceNext(3,cursor);}
    puts("Sequence: 15 assertions passed");return 0;
}
