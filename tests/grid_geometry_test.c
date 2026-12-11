#include "../app/VCGridGeometry.h"
#include <assert.h>
#include <stdio.h>
int main(void) {
    const double widths[]={1,100,184,288,343,398,700,1200};
    const size_t counts[]={0,1,2,6,30,10000};
    size_t cases=0;
    for(size_t w=0;w<sizeof(widths)/sizeof(widths[0]);w++)
        for(size_t c=0;c<sizeof(counts)/sizeof(counts[0]);c++) {
            VCGridGeometry g=VCGridGeometryForWidth(widths[w],counts[c]);
            assert(g.columns>=1 && g.side>=0);
            assert(g.columns*g.side+(g.columns-1)*8<=widths[w]+.01);
            assert(g.height<=3*g.side+16);
            assert((counts[c]==0)==(g.height==0));
            cases++;
        }
    VCGridGeometry se=VCGridGeometryForWidth(288,6);
    assert(se.columns==3 && se.side==90 && se.height==188);
    assert(VCGridGeometryForWidth(0,30).height==0);
    assert(VCGridGeometryForWidth(NAN,30).columns==0);
    puts("Grid geometry: 48 viewport/count cases and 3 edge checks passed");
    assert(cases==48);return 0;
}
