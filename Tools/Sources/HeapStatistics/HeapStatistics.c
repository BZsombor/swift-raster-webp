#include "HeapStatistics.h"

#ifdef __APPLE__
#include <malloc/malloc.h>

long long heap_bytes_in_use(void) {
    malloc_statistics_t statistics;
    malloc_zone_statistics(NULL, &statistics);
    return (long long)statistics.size_in_use;
}
#else
#include <malloc.h>

long long heap_bytes_in_use(void) {
    struct mallinfo2 info = mallinfo2();
    return (long long)(info.uordblks + info.hblkhd);
}
#endif
