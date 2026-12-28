// ore_sync_internal.h - Internal bridge between ore_sync.c and ore_sync_offset.c.
#ifndef ORE_SYNC_INTERNAL_H
#define ORE_SYNC_INTERNAL_H

#include "ore_sync.h"
#include "ore_base.h"

// ---- Kernel dispatch table (plain C always present) -------------------------

typedef struct {
    const char * name;
    float (*dot_f32)(const float * a, const float * b, int n);
    void  (*matvec_add)(const float * W, const float * x, const float * bias,
                        float * y, int out_dim, int in_dim);
    void  (*rmsnorm)(const float * x, const float * g, float * y, int n);
} sync_kernels;

#if ORE_X86 && !defined(_MSC_VER)
#define ORE_SYNC_HAVE_AVX2 1
#else
#define ORE_SYNC_HAVE_AVX2 0
#endif

#if ORE_SYNC_HAVE_AVX2
extern const sync_kernels ore_sync_kernels_avx2;
#endif

#define ORE_SYNC_INTERNAL_NLAGS (2 * ORE_SYNC_MAX_LAG + 1)

typedef struct {
    float  curve[ORE_SYNC_INTERNAL_NLAGS];  // combined SyncTCN + 0.40 * CCA lag curve
    float  tcn_curve[ORE_SYNC_INTERNAL_NLAGS];
    float  cca_curve[ORE_SYNC_INTERNAL_NLAGS];
    double total_weight;
    int    total_frames;
    int    seen_frames;
    int    active_frames;
} ore_sync_lag_snapshot;

int  ore_sync_snapshot_lags(const ore_sync * sync, ore_sync_lag_snapshot * out);
void ore_sync_set_offset_fast_mode(ore_sync * sync, int enable);

#endif  // ORE_SYNC_INTERNAL_H
