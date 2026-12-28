// ore_metal_core.m - Shared Apple Silicon Metal device, command queue,
// compiled shader library, and aliased private GPU scratch pool.
#include "ore_metal_core.h"

#if ORE_HAS_METAL

#if !__has_feature(objc_arc)
#error "ore_metal_core.m must be compiled with ARC (-fobjc-arc)"
#endif

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>

#include "ore_metal_shaders.h"
#if !ORE_IOS
#include "ore_ear_shaders.h"
#include "ore_scribe_shaders.h"
#include "ore_cleaner_shaders.h"
#include "ore_speaker_shaders.h"
#endif

enum { ORE_SCRATCH_SLOTS = 8 };

typedef struct {
    int            in_use;
    __strong id<MTLBuffer> buf0;
    size_t         cap0;
    __strong id<MTLBuffer> buf1;
    size_t         cap1;
} scratch_slot;

static pthread_mutex_t       k_core_mu = PTHREAD_MUTEX_INITIALIZER;
static int                   k_core_init = 0;
static id<MTLDevice>         k_device    = nil;
static id<MTLCommandQueue>   k_queue     = nil;
static id<MTLLibrary>        k_library   = nil;
static int                   k_lib_tried = 0;

static pthread_mutex_t       k_pool_mu   = PTHREAD_MUTEX_INITIALIZER;
static scratch_slot          k_slots[ORE_SCRATCH_SLOTS];

static size_t align_up_page(size_t n) {
    if (n == 0) return 0;
    return (n + 4095u) & ~(size_t) 4095u;
}

static int device_ok(id<MTLDevice> dev) {
    if (!dev) return 0;
#if TARGET_OS_SIMULATOR
    return 1;
#else
    return [dev supportsFamily:MTLGPUFamilyApple7] ? 1 : 0;
#endif
}

static void init_core_locked(void) {
    if (k_core_init) return;
    k_core_init = 1;
    @autoreleasepool {
        id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
        if (!device_ok(dev)) return;
        id<MTLCommandQueue> q = [dev newCommandQueue];
        if (!q) return;
        k_device = dev;
        k_queue  = q;
    }
}

id<MTLDevice> ore_metal_core_device(void) {
    pthread_mutex_lock(&k_core_mu);
    init_core_locked();
    id<MTLDevice> d = k_device;
    pthread_mutex_unlock(&k_core_mu);
    return d;
}

id<MTLCommandQueue> ore_metal_core_queue(void) {
    pthread_mutex_lock(&k_core_mu);
    init_core_locked();
    id<MTLCommandQueue> q = k_queue;
    pthread_mutex_unlock(&k_core_mu);
    return q;
}

id<MTLLibrary> ore_metal_core_library(void) {
    pthread_mutex_lock(&k_core_mu);
    init_core_locked();
    if (!k_lib_tried && k_device) {
        k_lib_tried = 1;
        @autoreleasepool {
            const size_t n1 = strlen(k_ore_metal_source);
#if !ORE_IOS
            const size_t n2 = strlen(k_ore_ear_source);
            const size_t n3 = strlen(k_ore_scribe_source);
            const size_t n4 = strlen(k_ore_cleaner_source);
            const size_t n5 = strlen(k_ore_speaker_source);
            char * text = (char *) malloc(n1 + n2 + n3 + n4 + n5 + 1);
            if (text) {
                memcpy(text, k_ore_metal_source, n1);
                memcpy(text + n1, k_ore_ear_source, n2);
                memcpy(text + n1 + n2, k_ore_scribe_source, n3);
                memcpy(text + n1 + n2 + n3, k_ore_cleaner_source, n4);
                memcpy(text + n1 + n2 + n3 + n4, k_ore_speaker_source, n5 + 1);
            }
#else
            char * text = (char *) malloc(n1 + 1);
            if (text) memcpy(text, k_ore_metal_source, n1 + 1);
#endif
            if (text) {
                MTLCompileOptions * opts = [[MTLCompileOptions alloc] init];
                if (@available(macOS 15.0, iOS 18.0, *)) {
                    opts.mathMode = MTLMathModeFast;
                } else {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
                    opts.fastMathEnabled = YES;
#pragma clang diagnostic pop
                }
                NSError * err = nil;
                NSString * src = [NSString stringWithUTF8String:text];
                free(text);
                k_library = [k_device newLibraryWithSource:src options:opts error:&err];
            }
        }
    }
    id<MTLLibrary> lib = k_library;
    pthread_mutex_unlock(&k_core_mu);
    return lib;
}

int ore_metal_scratch_acquire(size_t need0, size_t need1, ore_metal_scratch * out) {
    out->slot = -1;
    out->buf0 = nil;
    out->buf1 = nil;
    id<MTLDevice> dev = ore_metal_core_device();
    if (!dev) return 0;

    const size_t req0 = align_up_page(need0);
    const size_t req1 = align_up_page(need1);

    pthread_mutex_lock(&k_pool_mu);
    int idx = -1;
    // Prefer an already-allocated idle slot with the largest existing capacity.
    size_t best_cap = 0;
    for (int i = 0; i < ORE_SCRATCH_SLOTS; ++i) {
        if (!k_slots[i].in_use && (k_slots[i].buf0 != nil || k_slots[i].buf1 != nil)) {
            const size_t tot = k_slots[i].cap0 + k_slots[i].cap1;
            if (idx < 0 || tot > best_cap) {
                idx = i;
                best_cap = tot;
            }
        }
    }
    if (idx < 0) {
        for (int i = 0; i < ORE_SCRATCH_SLOTS; ++i) {
            if (!k_slots[i].in_use) {
                idx = i;
                break;
            }
        }
    }
    if (idx >= 0) {
        k_slots[idx].in_use = 1;
        out->slot = idx;
        out->buf0 = k_slots[idx].buf0;
        out->buf1 = k_slots[idx].buf1;
        if (req0 > k_slots[idx].cap0 || (req0 > 0 && !out->buf0)) {
            k_slots[idx].buf0 = nil;
            k_slots[idx].cap0 = 0;
            out->buf0 = nil;
        }
        if (req1 > k_slots[idx].cap1 || (req1 > 0 && !out->buf1)) {
            k_slots[idx].buf1 = nil;
            k_slots[idx].cap1 = 0;
            out->buf1 = nil;
        }
    }
    pthread_mutex_unlock(&k_pool_mu);

    @autoreleasepool {
        if (req0 > 0 && !out->buf0) {
            out->buf0 = [dev newBufferWithLength:req0 options:MTLResourceStorageModePrivate];
            if (!out->buf0) goto fail;
        }
        if (req1 > 0 && !out->buf1) {
            out->buf1 = [dev newBufferWithLength:req1 options:MTLResourceStorageModePrivate];
            if (!out->buf1) goto fail;
        }
    }

    if (idx >= 0) {
        pthread_mutex_lock(&k_pool_mu);
        if (req0 > k_slots[idx].cap0) {
            k_slots[idx].buf0 = out->buf0;
            k_slots[idx].cap0 = req0;
        }
        if (req1 > k_slots[idx].cap1) {
            k_slots[idx].buf1 = out->buf1;
            k_slots[idx].cap1 = req1;
        }
        pthread_mutex_unlock(&k_pool_mu);
    }
    return 1;

fail:
    if (idx >= 0) {
        pthread_mutex_lock(&k_pool_mu);
        k_slots[idx].in_use = 0;
        pthread_mutex_unlock(&k_pool_mu);
    }
    out->slot = -1;
    out->buf0 = nil;
    out->buf1 = nil;
    return 0;
}

void ore_metal_scratch_release(ore_metal_scratch * s, int poisoned) {
    if (!s) return;
    if (s->slot >= 0 && s->slot < ORE_SCRATCH_SLOTS) {
        pthread_mutex_lock(&k_pool_mu);
        const size_t total      = k_slots[s->slot].cap0 + k_slots[s->slot].cap1;
        const size_t k_keep_max = (size_t) (24u * 1024u * 1024u);
        if (poisoned || s->slot > 0 || total > k_keep_max) {
            k_slots[s->slot].buf0 = nil;
            k_slots[s->slot].cap0 = 0;
            k_slots[s->slot].buf1 = nil;
            k_slots[s->slot].cap1 = 0;
        }
        k_slots[s->slot].in_use = 0;
        pthread_mutex_unlock(&k_pool_mu);
    }
    s->slot = -1;
    s->buf0 = nil;
    s->buf1 = nil;
}

void ore_metal_scratch_trim(void) {
    @autoreleasepool {
        pthread_mutex_lock(&k_pool_mu);
        for (int i = 0; i < ORE_SCRATCH_SLOTS; ++i) {
            if (!k_slots[i].in_use) {
                k_slots[i].buf0 = nil;
                k_slots[i].cap0 = 0;
                k_slots[i].buf1 = nil;
                k_slots[i].cap1 = 0;
            }
        }
        pthread_mutex_unlock(&k_pool_mu);
    }
}

#else
typedef int ore_metal_core_unused_t;
#endif  // ORE_HAS_METAL
