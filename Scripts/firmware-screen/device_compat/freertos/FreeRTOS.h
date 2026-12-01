#pragma once

/* Host shim for the device HostLink task store compiled into the Mac mirror
 * (components/sv_hostlink_tasks/src/task_reader.c). One FreeRTOS tick is one
 * millisecond on the device, so a timeout in ticks keeps its meaning. */

#include <stdint.h>

typedef int BaseType_t;
typedef uint32_t TickType_t;

#define pdFALSE 0
#define pdTRUE 1
#define portMAX_DELAY UINT32_MAX
#define pdMS_TO_TICKS(ms) ((TickType_t)(ms))
