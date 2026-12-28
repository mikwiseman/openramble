// graphics.h - how a program hands its graphics card to the engine.
#ifndef ORE_TOOLS_GRAPHICS_H
#define ORE_TOOLS_GRAPHICS_H

#include "ore.h"
#include "tools.h"

#if defined(ORE_VULKAN) && !defined(_WIN32)
#include <dlfcn.h>
#endif

// Opens the system's Vulkan library and gives the engine its first function.
// Drivers that run on the processor count only with ORE_GRAPHICS_SOFTWARE=1.
// Returns 1 when a usable card was found.
static inline int graphics_open(void) {
    void * entry = NULL;
#if defined(ORE_VULKAN) && defined(_WIN32)
    HMODULE lib = LoadLibraryA("vulkan-1.dll");
    if (lib) entry = (void *) GetProcAddress(lib, "vkGetInstanceProcAddr");
#elif defined(ORE_VULKAN)
    static const char * const names[] = { "libvulkan.so.1", "libvulkan.1.dylib", "libMoltenVK.dylib" };
    for (size_t i = 0; i < sizeof names / sizeof *names && !entry; ++i) {
        void * lib = dlopen(names[i], RTLD_NOW | RTLD_LOCAL);
        if (lib) entry = dlsym(lib, "vkGetInstanceProcAddr");
    }
#endif
    const char * soft = getenv("ORE_GRAPHICS_SOFTWARE");
    return ore_graphics_attach(entry, soft && *soft == '1');
}

#endif  // ORE_TOOLS_GRAPHICS_H
