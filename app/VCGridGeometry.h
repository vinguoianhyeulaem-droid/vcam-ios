#ifndef VC_GRID_GEOMETRY_H
#define VC_GRID_GEOMETRY_H
#include <math.h>
#include <stddef.h>
typedef struct {size_t columns;double side;double height;} VCGridGeometry;
static inline VCGridGeometry VCGridGeometryForWidth(double width,size_t count) {
    if(!isfinite(width) || width<=0)return (VCGridGeometry){0,0,0};
    size_t columns=width<184?1:(size_t)floor((width+8)/96);
    if(columns<1)columns=1;
    double side=floor((width-8*(columns-1))/columns);
    size_t rows=count/columns+(count%columns!=0);
    if(rows>3)rows=3;
    return (VCGridGeometry){columns,side,rows?rows*side+(rows-1)*8:0};
}
#endif
