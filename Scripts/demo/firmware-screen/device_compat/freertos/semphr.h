#pragma once

/* Host shim for the device HostLink task store compiled into the Mac mirror.
 * The store guards its cards with a mutex and takes it with a tick timeout
 * (xSemaphoreTake(mutex, 0) fails when the mutex is busy), so the shim is a real
 * pthread mutex rather than an always-succeeding no-op. */

#include <pthread.h>
#include <stdlib.h>

#include "FreeRTOS.h"

typedef pthread_mutex_t *SemaphoreHandle_t;

static inline SemaphoreHandle_t xSemaphoreCreateMutex(void)
{
    SemaphoreHandle_t mutex = calloc(1U, sizeof(*mutex));
    if(mutex == NULL) return NULL;
    if(pthread_mutex_init(mutex, NULL) != 0) {
        free(mutex);
        return NULL;
    }
    return mutex;
}

static inline BaseType_t xSemaphoreTake(SemaphoreHandle_t mutex,
                                        uint32_t ticks_to_wait)
{
    if(ticks_to_wait == 0U) {
        return mutex != NULL && pthread_mutex_trylock(mutex) == 0 ?
            pdTRUE : pdFALSE;
    }
    return mutex != NULL && pthread_mutex_lock(mutex) == 0 ? pdTRUE : pdFALSE;
}

static inline BaseType_t xSemaphoreGive(SemaphoreHandle_t mutex)
{
    return mutex != NULL && pthread_mutex_unlock(mutex) == 0 ? pdTRUE : pdFALSE;
}
