// ore_metal_core.h - Shared Apple Silicon Metal runtime for Voice, Ear, and Scribe.
//
// Provides one MTLDevice, one MTLCommandQueue (one GPU scheduler across all
// models), one compiled MTLLibrary (all shaders compiled once per process),
// and a thread-safe pool of aliased private GPU scratch buffers so sequential
// or pipelined models share the same private GPU memory instead of multiplying it.
#ifndef ORE_METAL_CORE_H
#define ORE_METAL_CORE_H

#include "ore_metal.h"

#if ORE_HAS_METAL

#ifdef __OBJC__
#import <Metal/Metal.h>

typedef struct {
    int            slot;
    id<MTLBuffer>  buf0;
    id<MTLBuffer>  buf1;
} ore_metal_scratch;

// Returns the shared Apple Silicon Metal device (Apple7+ / Simulator), or nil.
id<MTLDevice>       ore_metal_core_device(void);
// Returns the single shared command queue for all ore Metal models.
id<MTLCommandQueue> ore_metal_core_queue(void);
// Returns the single compiled Metal library containing Voice, Ear, and Scribe kernels.
id<MTLLibrary>      ore_metal_core_library(void);

// Acquires a private GPU scratch pair with at least (need0, need1) bytes.
// Reuses an idle pool slot when available; allocates a new slot only if
// another thread is concurrently executing on the GPU. Returns 1 on success.
int  ore_metal_scratch_acquire(size_t need0, size_t need1, ore_metal_scratch * out);
// Releases a scratch pair back to the pool. When `poisoned` is nonzero (e.g.
// after a GPU timeout where commands may still be in flight), detaches the
// buffers instead of reusing them.
void ore_metal_scratch_release(ore_metal_scratch * s, int poisoned);
// Releases all currently idle scratch buffers back to the OS.
void ore_metal_scratch_trim(void);

#endif  // __OBJC__
#endif  // ORE_HAS_METAL
#endif  // ORE_METAL_CORE_H
