// A model file is mapped, and the graphics chip reads it where it lies. The
// chip asks for pages it could write, so of a private mapping it gets a copy of
// every page: the whole model once more, as memory macOS can only press or
// swap. This counts such copies.
#ifndef ORE_TEST_MAPPED_PAGES_H
#define ORE_TEST_MAPPED_PAGES_H

#if defined(__APPLE__)
#include <sys/mman.h>
#include <unistd.h>

// How many pages of a mapped file this process holds as its own copy. -1 when
// the system does not say.
static inline long copied_pages(const void * base, size_t size) {
    const size_t page   = (size_t) getpagesize();
    long         copied = 0;
    for (size_t at = 0; at < size; at += page) {
        char is = 0;
        if (mincore((const char *) base + at, page, &is) != 0) return -1;
        copied += (is & (MINCORE_COPIED | MINCORE_ANONYMOUS)) != 0;
    }
    return copied;
}
#endif

#endif
