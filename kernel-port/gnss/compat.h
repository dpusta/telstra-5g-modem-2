#include <linux/of.h>
#include <linux/timekeeping.h>
#include <linux/time64.h>
#include <linux/ktime.h>
#define ioremap_nocache ioremap
struct gps_timeval { s64 tv_sec; long tv_usec; };
static inline void gps_now(struct gps_timeval *out) {
 struct timespec64 t;
 ktime_get_real_ts64(&t);
 out->tv_sec=t.tv_sec;
 out->tv_usec=t.tv_nsec/1000;
}
#define dma_zalloc_coherent(dev, size, handle, flag) dma_alloc_coherent(dev, size, handle, (flag) | __GFP_ZERO)
