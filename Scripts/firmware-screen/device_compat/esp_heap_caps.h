#pragma once

/* Host shim for the device HostLink pipeline sources compiled into the Mac
 * mirror. PSRAM/internal capability bits have no meaning on the Mac. */
#include <stddef.h>
#include <stdlib.h>

#define MALLOC_CAP_SPIRAM 0x01U
#define MALLOC_CAP_INTERNAL 0x04U
#define MALLOC_CAP_8BIT 0x02U

static inline void *heap_caps_calloc(size_t count, size_t size, unsigned caps)
{
    (void)caps;
    return calloc(count, size);
}

static inline void *heap_caps_malloc(size_t size, unsigned caps)
{
    (void)caps;
    return malloc(size);
}

static inline void heap_caps_free(void *allocation)
{
    free(allocation);
}
