#ifndef VC_SEQUENCE_H
#define VC_SEQUENCE_H
#include <stddef.h>
static inline size_t VCSequenceIndex(size_t count, int hasSaved, size_t saved, size_t start) {
    return count ? (hasSaved ? saved : start) % count : 0;
}
static inline size_t VCSequenceNext(size_t count,size_t current) {
    return count ? (current % count + 1) % count : 0;
}
#endif
